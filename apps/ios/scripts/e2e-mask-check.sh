#!/usr/bin/env bash
# iOS 시뮬레이터 E2E(가림 적용 픽셀 검증 #129, 테스트 구현체): 사진 앱에서 가상 영수증 3장 공유 → Vision OCR
#   → 검토 화면에서 정상 가림·가림 0곳 확인, 가림을 칠하지 않게 한 장은 확인에서 막히고 알림(사본 없음)
#   → 호스트에서 정상 사본의 민감 글자 픽셀 검정·가림 0곳 사본 픽셀이 원본과 같은지 검사
#   → 1·2번을 이전 판(main)이 남긴 확인(픽셀 검증 표시 없음)으로 바꾸고 앱을 다시 열면 가림을 칠한 1번은 같은 사본 그대로
#     확인돼 있고, 원본과 픽셀이 같은 2번만 확인 전으로 돌아가 "다시 확인할 사진 1장"이 보이는지 → 2번 다시 확인 → 최종 확인 2장·올림 2장.
# 사용: apps/ios/scripts/e2e-mask-check.sh <simulator-udid> [증거 폴더]
set -euo pipefail
UDID="$1"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$HERE/../fixtures/receipts"
OUT="${2:-$(mktemp -d)}"
WORK="${WORK:-$(mktemp -d)}"
mkdir -p "$WORK" "$OUT/screens"
APP_ID=app.nonanona
GROUP=group.app.nonanona
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/ios-e2e-mask-check.log"; }
: > "$OUT/ios-e2e-mask-check.log"
cd "$HERE"

log "build-for-testing (Debug, test backend)"
xcodebuild build-for-testing -project Nonanona.xcodeproj -scheme Nonanona \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$WORK/dd" NONANONA_BACKEND=test > "$WORK/build.log" 2>&1
xcrun simctl uninstall "$UDID" "$APP_ID" || true
xcrun simctl install "$UDID" "$WORK/dd/Build/Products/Debug-iphonesimulator/Nonanona.app"
xcrun simctl addmedia "$UDID" "$FIXTURES"/receipt-r0[123].png
for _ in $(seq 1 30); do
  xcrun simctl spawn "$UDID" pluginkit -mA -p com.apple.share-services 2>/dev/null | grep -q "$APP_ID.share" && break
  sleep 1
done

run_test() {
  log "test $1"
  rm -rf "$WORK/$1.xcresult" "$WORK/attachments/$1" && mkdir -p "$WORK/attachments/$1"
  xcodebuild test-without-building -project Nonanona.xcodeproj -scheme Nonanona \
    -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$WORK/dd" \
    -resultBundlePath "$WORK/$1.xcresult" -only-testing:"NonanonaUITests/MaskCheckUITests/$1" \
    > "$WORK/$1.log" 2>&1 || { grep -E "error:|Test Case" "$WORK/$1.log" | tail -20; exit 1; }
  grep -E "Test Case .*(passed|failed)" "$WORK/$1.log" | tee -a "$OUT/ios-e2e-mask-check.log"
  xcrun xcresulttool export attachments --path "$WORK/$1.xcresult" --output-path "$WORK/attachments/$1" > /dev/null
}

draft_dir() { ls -d "$(xcrun simctl get_app_container "$UDID" "$APP_ID" "$GROUP")"/receipt-import/drafts/*/ | head -1; }

run_test testM1_ShareThreePhotos
run_test testM2_ReviewRefusesTheUnpaintedMask
DIR="$(draft_dir)"
MASKED="$(python3 -I - "$DIR" "$HERE/../fixtures" "$WORK" <<'PY' | tee -a "$OUT/ios-e2e-mask-check.log" | tail -1
import json, pathlib, sys
d, fixtures, work = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
sys.path.insert(0, str(fixtures))
import check_artifact as c
items = sorted(json.load(open(d / "processing.json"))["items"], key=lambda i: i["position"])
states = [i["state"] for i in items]
print(json.dumps({"states": states, "artifacts": sorted(p.name for p in (d / "confirmed").iterdir())}))
assert states == ["confirmed", "confirmed", "ready"], states
assert not (d / "confirmed" / f"{items[2]['id']}.png").exists(), "unpainted copy is not written"
for item, label in ((items[0], "masked"), (items[1], "no masks")):
    (work / f"{label}-original.png").write_bytes((d / item["photoFileName"]).read_bytes())
    (work / f"{label}-artifact.png").write_bytes((d / "confirmed" / item["confirmed"]["artifactFileName"]).read_bytes())
w, h, src = c.decode((work / "no masks-original.png").read_bytes())
aw, ah, art = c.decode((work / "no masks-artifact.png").read_bytes())
changed = sum(src(x, y) != art(x, y) for y in range(h) for x in range(w))
print(json.dumps({"no_masks_size": [w, h, aw, ah], "no_masks_pixels_changed": changed}))
assert (w, h) == (aw, ah) and changed == 0
print(d / "confirmed" / items[0]["confirmed"]["artifactFileName"])
PY
)"
python3 -I "$HERE/../fixtures/check_artifact.py" "$WORK/masked-original.png" "$WORK/masked-artifact.png" \
  | tee "$OUT/ios-mask-artifact-check.json" | tee -a "$OUT/ios-e2e-mask-check.log"

log "photos 1-2 -> earlier-version confirmations: no maskVerified (1 painted copy, 2 copy with the original pixels)"
PAINTED_SHA="$(python3 -I - "$DIR" <<'PY' | tee -a "$OUT/ios-e2e-mask-check.log" | tail -1
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
m = json.loads((d / "processing.json").read_text())
items = sorted(m["items"], key=lambda i: i["position"])
for item in items[:2]:
    assert item["confirmed"].pop("maskVerified") is True, "confirm records the pixel check"
    item.pop("needsReconfirm", None)
(d / "processing.json").write_text(json.dumps(m))
print(json.dumps({"planted": [i["id"] for i in items[:2]]}))
print(items[0]["confirmed"]["artifactSHA256"])
PY
)"
run_test testM3_ReconfirmsTheEarlierConfirmation
python3 -I - "$DIR" "$PAINTED_SHA" <<'PY' | tee -a "$OUT/ios-e2e-mask-check.log"
import hashlib, json, pathlib, sys
d, painted_sha = pathlib.Path(sys.argv[1]), sys.argv[2]
items = sorted(json.loads((d / "processing.json").read_text())["items"], key=lambda i: i["position"])
kept, again = items[0]["confirmed"], items[1]["confirmed"]
copy = (d / "confirmed" / kept["artifactFileName"]).read_bytes()
print(json.dumps({"states": [i["state"] for i in items], "photo1_differsFromOriginal": kept.get("differsFromOriginal"),
                  "photo1_same_copy": hashlib.sha256(copy).hexdigest() == kept["artifactSHA256"] == painted_sha,
                  "photo2_maskVerified": again["maskVerified"], "needsReconfirm": [i.get("needsReconfirm") for i in items]}))
assert [i["state"] for i in items] == ["confirmed", "confirmed", "ready"]
assert kept.get("differsFromOriginal") is True and hashlib.sha256(copy).hexdigest() == kept["artifactSHA256"] == painted_sha
assert again["maskVerified"] is True and not any(i.get("needsReconfirm") for i in items)
PY
run_test testM4_UploadsTheTwoConfirmedReceipts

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
