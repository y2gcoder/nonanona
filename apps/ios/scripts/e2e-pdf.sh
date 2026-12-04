#!/usr/bin/env bash
# iOS 시뮬레이터 E2E(PDF 가져오기, 테스트 구현체). 두 앱 공통 가상 PDF(apps/fixtures/pdf)를 쓴다.
#   P1 파일 앱에서 사진 6장 + 스캔형·텍스트형·암호·깨진 PDF + 글 파일 공유 → 암호·깨진 PDF와 글 파일만 알리고 12장을 [10, 2]로 담음
#      → 초안 폴더에 PDF·글자 층·문서 정보 흔적 없음
#   P2 사진과 쪽이 같은 OCR로 읽히고 개발용 확인으로 모두 가린 사본 → 사본 검사
#   P3 사진만 14장 공유 → [10, 4]
#   P4 앱 안 "PDF 파일 고르기"로 30쪽 PDF → 초안 3개(10쪽씩), 담기·읽기 시간과 앱·공유 확장의 최대 메모리 기록.
# 로컬 Supabase를 쓰지 않는다. 사용: apps/ios/scripts/e2e-pdf.sh <simulator-udid> [증거 폴더]
set -euo pipefail
UDID="$1"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$HERE/../fixtures"
OUT="${2:-$(mktemp -d)}"
WORK="${WORK:-$(mktemp -d)}"
mkdir -p "$WORK" "$OUT/screens"
rm -f "$WORK"/*-peak
APP_ID=app.nonanona
GROUP=group.app.nonanona
SAMPLER=""
trap 'kill "$SAMPLER" 2> /dev/null || true' EXIT
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/ios-e2e-pdf.log"; }
: > "$OUT/ios-e2e-pdf.log"
cd "$HERE"

log "build-for-testing (Debug, test backend)"
xcodebuild build-for-testing -project Nonanona.xcodeproj -scheme Nonanona \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$WORK/dd" NONANONA_BACKEND=test > "$WORK/build.log" 2>&1
xcrun simctl uninstall "$UDID" "$APP_ID" || true
xcrun simctl install "$UDID" "$WORK/dd/Build/Products/Debug-iphonesimulator/Nonanona.app"

# 이 시뮬레이터의 파일 앱 "On My iPhone"을 시험 자료로만 채운다.
LOCAL="$(xcrun simctl get_app_container "$UDID" com.apple.DocumentsApp groups | awk '/FileProvider.LocalStorage/ {print $2}')/File Provider Storage"
rm -rf "$LOCAL" && mkdir -p "$LOCAL/mixed" "$LOCAL/photos"
cp "$FIXTURES"/pdf/{scanned-receipts,text-receipts,encrypted,broken}.pdf "$LOCAL/mixed/"
cp "$FIXTURES"/receipts/receipt-r0{1,2,3,4,5,6}.png "$LOCAL/mixed/"
printf "synthetic note, not a receipt\n" > "$LOCAL/mixed/note.txt"
cp "$FIXTURES"/receipts/receipt-r*.png "$FIXTURES"/korean/input-k0{1,2,3,4}.png "$LOCAL/photos/"
cp "$FIXTURES/pdf/long-30.pdf" "$LOCAL/"
for _ in $(seq 1 30); do
  xcrun simctl spawn "$UDID" pluginkit -mA -p com.apple.share-services 2>/dev/null | grep -q "$APP_ID.share" && break
  sleep 1
done

run_test() {  # $1 = 시험 이름
  log "test $1"
  rm -rf "$WORK/$1.xcresult" "$WORK/attachments/$1" && mkdir -p "$WORK/attachments/$1"
  xcodebuild test-without-building -project Nonanona.xcodeproj -scheme Nonanona \
    -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$WORK/dd" \
    -resultBundlePath "$WORK/$1.xcresult" -only-testing:"NonanonaUITests/PDFImportUITests/$1" \
    > "$WORK/$1.log" 2>&1 || { grep -E "error:|Test Case" "$WORK/$1.log" | tail -20; exit 1; }
  grep -E "Test Case .*(passed|failed)" "$WORK/$1.log" | tee -a "$OUT/ios-e2e-pdf.log"
  xcrun xcresulttool export attachments --path "$WORK/$1.xcresult" --output-path "$WORK/attachments/$1" > /dev/null
}

attachment() {  # $1 = 시험 이름, $2 = 첨부 이름
  python3 -I - "$WORK/attachments/$1" "$2" <<'PY'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
for test in json.loads((d / "manifest.json").read_text()):
    for a in test.get("attachments", []):
        if a.get("suggestedHumanReadableName", "").startswith(sys.argv[2]):
            print((d / a["exportedFileName"]).read_text().strip())
PY
}

# 시뮬레이터 프로세스의 최대 물리 사용량(phys_footprint, 시스템이 메모리 한도에 쓰는 값)을 호스트의 vmmap으로 잰다.
# vmmap의 "(peak)"는 프로세스가 생긴 뒤의 최댓값이라, 프로세스가 끝나기 전에 마지막으로 읽은 값까지 가장 큰 것을 남긴다.
# RSS는 시뮬레이터가 올린 공유 프레임워크까지 세어(대기 중인 앱도 수백 MB) 쓰지 않는다. $1 = 실행 파일 이름, $2 = 기록 파일(MB).
sample_footprint() {
  local peak=0 pid value
  while :; do
    for pid in $(pgrep -f "/$1\.app(ex)?/$1( |\$)"); do
      value="$(vmmap --summary "$pid" 2> /dev/null | awk '/Physical footprint \(peak\)/ {
        v = $4; u = substr(v, length(v)); n = substr(v, 1, length(v) - 1)
        print int(u == "G" ? n * 1024 : u == "K" ? n / 1024 : n)}')"
      [[ -n $value ]] && (( value > peak )) && peak=$value && echo "$peak" > "$2"
    done
    sleep 0.5
  done
}

stop_sampler() { kill "$SAMPLER"; wait "$SAMPLER" 2> /dev/null || true; }

GROUP_DIR="$(xcrun simctl get_app_container "$UDID" "$APP_ID" "$GROUP")"
DRAFTS="$GROUP_DIR/receipt-import/drafts"

# 초안 폴더의 어떤 파일에도 PDF 머리·글자 층 표지·문서 정보 표지가 없어야 한다(UTF-8, UTF-16 모두).
check_no_pdf_traces() {
  python3 -I - "$GROUP_DIR/receipt-import" <<'PY' | tee -a "$OUT/ios-e2e-pdf.log"
import pathlib, sys
root = pathlib.Path(sys.argv[1])
needles = [t.encode(e) for t in ("%PDF", "SYNTHETIC-PDF-TEXT-LAYER", "SYNTHETIC-PDF-METADATA") for e in ("utf-8", "utf-16-be", "utf-16-le")]
files = [p for p in root.rglob("*") if p.is_file()]
hits = [str(p.relative_to(root)) for p in files if p.suffix.lower() == ".pdf" or any(n in p.read_bytes() for n in needles)]
print(f"draft files scanned={len(files)} pdf-traces={hits}")
sys.exit(1 if hits or not files else 0)
PY
}

# 공유 확장은 받은 파일의 복사본(PDF 원본 포함)을 완료를 알리기 전에 지운다.
check_no_share_copies() {
  local left
  left="$(find "${LOCAL%%/Containers/*}/Containers/Data/PluginKitPlugin" -path "*/tmp/shared/*" -type f 2> /dev/null | wc -l | tr -d ' ')"
  log "share extension copies left: $left"
  [[ $left == 0 ]]
}

# 가리기 전 PDF 쪽 그림은 백업에서 뺀 초안 폴더 안(.incoming)에만 두고, 담기가 끝나면 지운다.
check_incoming() {
  local left excluded
  left="$(find "$DRAFTS/.incoming" -type f 2> /dev/null | wc -l | tr -d ' ')"
  excluded="$(xattr -l "$DRAFTS" | grep -c com_apple_backup_excludeItem || true)"
  log "incoming pages left: $left, drafts excluded from backup: $excluded"
  [[ $left == 0 && $excluded == 1 ]]
}

draft_sizes() {  # 초안별 사진 수(작은 것부터). 한 번에 만든 초안은 만든 시각(초 단위)이 같을 수 있어 순서로 비교하지 않는다.
  python3 -I -c '
import json, pathlib, sys
ds = [json.loads(p.read_text()) for p in pathlib.Path(sys.argv[1]).glob("*/draft.json")]
print(" ".join(str(n) for n in sorted(len(d["photoFileNames"]) for d in ds)))' "$DRAFTS"
}

expect_sizes() {  # $1 = 기대하는 초안 크기 목록(작은 것부터)
  local sizes
  sizes="$(draft_sizes)"
  log "drafts: [$sizes]"
  [[ $sizes == "$1" ]] || { log "expected drafts [$1]"; exit 1; }
}

sample_footprint NonanonaShare "$WORK/share-peak" &
SAMPLER=$!
run_test testP1_ShareMixedFromFiles
stop_sampler
log "share notice: $(attachment testP1_ShareMixedFromFiles share-notice)"
log "share extension peak footprint (mixed 12): $(cat "$WORK/share-peak" 2> /dev/null || echo "?") MB"
expect_sizes "2 10"
check_no_pdf_traces
check_no_share_copies
check_incoming
# 가져오기 도중 강제로 끝난 것처럼 그리던 쪽(잠금 없음)을 남겨 두면, P2가 앱을 띄울 때 지운다.
mkdir -p "$DRAFTS/.incoming/stopped" && cp "$FIXTURES/receipts/receipt-r01.png" "$DRAFTS/.incoming/stopped/page.png"

run_test testP2_PagesAreReadAndConfirmedLikePhotos
python3 -I - "$DRAFTS" <<'PY' | tee "$OUT/ios-pdf-artifacts.json" | tee -a "$OUT/ios-e2e-pdf.log"
import json, pathlib, struct, sys
allowed = {b"IHDR", b"PLTE", b"tRNS", b"sRGB", b"IDAT", b"IEND"}
def chunks(data):
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    i, names = 8, []
    while i < len(data):
        n = struct.unpack(">I", data[i:i + 4])[0]
        names.append(data[i + 4:i + 8]); i += 12 + n
    return names
report = []
for draft in sorted(d for d in pathlib.Path(sys.argv[1]).iterdir() if not d.name.startswith(".")):
    m = json.loads((draft / "processing.json").read_text())
    for item in sorted(m["items"], key=lambda i: i["position"]):
        c = item["confirmed"]
        art = (draft / "confirmed" / c["artifactFileName"]).read_bytes()
        report.append({
            "fields": {k: c["fields"].get(k) for k in ("date", "amountMinor", "currency")},
            "chunksAllowed": set(chunks(art)) <= allowed,
            "differsFromOriginal": art != (draft / item["photoFileName"]).read_bytes(),
        })
print(json.dumps(report, ensure_ascii=False))
sys.exit(0 if len(report) == 12 and all(r["chunksAllowed"] and r["differsFromOriginal"] for r in report) else 1)
PY
check_no_pdf_traces
check_incoming

sample_footprint NonanonaShare "$WORK/share-photos-peak" &
SAMPLER=$!
run_test testP3_SharePhotosOnlyOverTen
stop_sampler
log "share extension peak footprint (photos 14): $(cat "$WORK/share-photos-peak" 2> /dev/null || echo "?") MB"
expect_sizes "2 4 10 10"
check_no_share_copies

sample_footprint Nonanona "$WORK/app-peak" &
SAMPLER=$!
run_test testP4_ImportLongPDFInApp
started="$(attachment testP4_ImportLongPDFInApp import-started)"
finished="$(attachment testP4_ImportLongPDFInApp import-finished)"
expect_sizes "2 4 10 10 10 10 10"
check_incoming
# 시험이 끝나면 앱이 내려간다. 다시 띄워 새 초안 3개의 30쪽이 모두 읽힐 때까지 기다린다(앱은 모든 초안을 함께 읽는다).
xcrun simctl launch "$UDID" "$APP_ID" > /dev/null
python3 -I - "$DRAFTS" "$started" "$finished" "$WORK/app-peak" <<'PY' | tee "$OUT/ios-pdf-long.json" | tee -a "$OUT/ios-e2e-pdf.log"
import collections, json, pathlib, sys, time
root, started, finished, peak_file = pathlib.Path(sys.argv[1]), float(sys.argv[2]), float(sys.argv[3]), pathlib.Path(sys.argv[4])
def long_drafts():
    # 30쪽에서 나온 초안 3개: 가장 늦게 만든 시각의 초안들(같은 초에 만들어질 수 있다).
    ds = [json.loads(p.read_text()) for p in root.glob("*/draft.json")]
    ds = sorted(ds, key=lambda d: d["createdAt"])[-3:]
    return [json.loads((root / d["id"] / "processing.json").read_text()) for d in ds if (root / d["id"] / "processing.json").exists()]
deadline = time.time() + 900
while time.time() < deadline:
    ms = long_drafts()
    states = collections.Counter(i["state"] for m in ms for i in m["items"])
    if len(ms) == 3 and states.get("queued", 0) + states.get("processing", 0) == 0:
        break
    time.sleep(0.5)
done = time.time()
print(json.dumps({
    "states": dict(states), "importSeconds": round(finished - started, 1),
    "importAndReadSeconds": round(done - started, 1), "appPeakFootprintMB": int(peak_file.read_text()),
}))
sys.exit(0 if len(ms) == 3 and sum(states.values()) == 30 and states.get("queued", 0) + states.get("processing", 0) == 0 else 1)
PY
stop_sampler
check_no_pdf_traces
xcrun simctl terminate "$UDID" "$APP_ID" || true

python3 -I - "$WORK/attachments" "$OUT/screens" <<'PY'
import json, pathlib, subprocess, sys
src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
for manifest in src.glob("*/manifest.json"):
    for test in json.loads(manifest.read_text()):
        for a in test.get("attachments", []):
            f = manifest.parent / a["exportedFileName"]
            name = a.get("suggestedHumanReadableName", f.stem).split("_0_")[0]
            if f.suffix == ".png":
                subprocess.run(["sips", "-Z", "1000", str(f), "--out", str(dst / f"{name}.png")], check=True, capture_output=True)
PY
log "PASS"
