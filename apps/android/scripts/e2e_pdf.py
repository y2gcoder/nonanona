#!/usr/bin/env python3
"""Android 에뮬레이터 E2E(PDF 가져오기, adb + UI Automator, 표준 라이브러리만).

파일 앱에서 가상 PDF 4개(스캔형 4쪽, 텍스트형 2쪽, 암호, 깨짐)를 공유 → 초안 하나에 6장, 암호·깨진 PDF 알림 → ML Kit OCR
→ 쪽마다 제안이 정답과 같은지 → 스캔형·텍스트형 쪽 하나씩 개발용 확인 → 호스트에서 가림 픽셀·표지 검사
→ 앱 저장소 어디에도 PDF 바이트·글자 층 표지가 없는지. 사진·PDF·다른 파일을 섞어 공유하면(인텐트 형식 */*) 합쳐서 10장씩
초안에 나눠 담고 30장을 넘기는 PDF와 다른 파일은 알리는지 본다. 이어서 2쪽·30쪽 PDF를 각각 새 상태에서 공유해
최대 메모리(dumpsys meminfo의 TOTAL PSS)와 담기·처리 시간을 잰다.
사용: python3 -I apps/android/scripts/e2e_pdf.py <debug.apk> [증거 폴더]   (테스트 구현체로 빌드한 debug APK)
"""

import json
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adbui as u  # noqa: E402
import e2e as base  # noqa: E402  (같은 인자 순서: <apk> [증거 폴더])

PKG = base.PKG
OUT = base.OUT
PDFS = Path(__file__).resolve().parents[2] / "fixtures" / "pdf"
CHECKER = PDFS / "check_pdf_artifact.py"
FOLDER = "NonanonaPdf"
SHARED = ["scanned-receipts.pdf", "text-receipts.pdf", "encrypted.pdf", "broken.pdf"]
LOG = []


def log(msg):
    line = time.strftime("[%H:%M:%S] ") + msg
    print(line, flush=True)
    LOG.append(line)
    (OUT / "android-e2e-pdf.log").write_text("\n".join(LOG) + "\n", encoding="utf-8")


def drafts():
    return base.run_as("ls files/receipt-import/drafts").split()


def manifests():
    out = []
    for d in drafts():
        text = base.run_as(f"cat files/receipt-import/drafts/{d}/processing.json 2>/dev/null")
        if text.strip().startswith("{"):
            out.append((d, json.loads(text)))
    return out


def processed():
    return sum(i["state"] in ("Ready", "Failed", "Confirmed") for _, m in manifests() for i in m["items"])


def fresh_install(apk):
    u.adb("uninstall", PKG, check=False)
    u.adb("install", "-r", apk)


def push(names):
    u.sh(f"rm -rf /sdcard/Pictures/{FOLDER} && mkdir -p /sdcard/Pictures/{FOLDER}")
    for name in names:
        path = name if isinstance(name, Path) else PDFS / name
        u.adb("push", str(path), f"/sdcard/Pictures/{FOLDER}/")
        u.sh(f"am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/{FOLDER}/{path.name}")


def snackbar(contains, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        node = u.find(contains=contains)
        if node:
            return node.text
        time.sleep(0.2)
    return None


def share_and_read_notice(names, contains):
    """파일 앱에서 골라 공유하고 알림을 읽는다. 처리를 늦춰 알림이 떠 있는 동안 화면이 멈춰 있게 한다(UI Automator가 읽을 수 있게)."""
    u.sh(f"run-as {PKG} sh -c 'mkdir -p files && printf \"delayMillisPerItem=3000\\n\" > files/debug-processing.properties'")
    u.sh("logcat -c")
    base.share_from_files([n if isinstance(n, str) else n.name for n in names], folder=FOLDER)
    notice = snackbar(contains)
    u.sh(f"run-as {PKG} rm -f files/debug-processing.properties")
    start = next((line for line in u.sh("logcat -d -s ActivityTaskManager:I", check=False).splitlines() if "app.nonanona" in line and "SEND" in line), "")
    intent_type = (re.search(r"typ=(\S+)", start) or [None, None])[1]
    return notice, intent_type


def draft_sizes():
    sizes = []
    for d in drafts():
        props = base.run_as(f"cat files/receipt-import/drafts/{d}/draft.properties")
        photos = next(line.split("=", 1)[1] for line in props.splitlines() if line.startswith("photos="))
        sizes.append(len(photos.split(",")))
    return sorted(sizes, reverse=True)


def mixed_shares(apk, scratch):
    receipts = PDFS.parent / "receipts"
    photos = [receipts / f"receipt-r{i:02d}.png" for i in range(1, 11)] + [PDFS.parent / "korean" / "input-k02.png"]
    note = scratch / "trip-note.txt"
    note.write_text("synthetic note, not a receipt\n", encoding="utf-8")
    cases = [
        (
            "사진 11장 + PDF 2쪽",
            photos + ["text-receipts.pdf"],
            [10, 3],
            "사진 13장을 초안에 담았어요",
        ),
        (
            "사진 6장 + PDF 4쪽 + PDF 2쪽 + 30쪽 PDF + 다른 파일",
            photos[:6] + ["scanned-receipts.pdf", "text-receipts.pdf", "long-30.pdf", note],
            [10, 2],
            "사진 12장을 초안에 담았어요. PDF 1개는 쪽이 너무 많아 담지 못했어요(30쪽까지). 사진이나 PDF가 아닌 파일 1개는 담지 못했어요.",
        ),
    ]
    for label, names, sizes, expected in cases:
        fresh_install(apk)
        push(names)
        u.sh(f"am start -n {PKG}/.MainActivity")
        u.wait(id="home_screen", timeout=30)
        notice, intent_type = share_and_read_notice(names, "초안에 담았어요")
        got = draft_sizes()
        log(f"mixed share [{label}]: intent type {intent_type}, drafts {got}, notice: {notice}")
        assert notice == expected, notice
        assert got == sizes, got
    base.shot("android-pdf-mixed-share")


def import_and_review():
    push(SHARED)
    # debug 빌드만 읽는 검증 설정: 처리를 늦춰 알림이 떠 있는 동안 화면이 멈춰 있게 한다(UI Automator가 읽을 수 있게).
    u.sh(f"run-as {PKG} sh -c 'mkdir -p files && printf \"delayMillisPerItem=3000\\n\" > files/debug-processing.properties'")
    base.share_from_files(SHARED, folder=FOLDER)
    notice = snackbar("담지 못했어요")
    log(f"notice: {notice}")
    base.shot("android-pdf-notice")
    u.sh(f"run-as {PKG} rm -f files/debug-processing.properties")
    assert notice == "사진 6장을 초안에 담았어요. 암호가 걸린 PDF 1개는 담지 못했어요. 열 수 없는 PDF 1개는 담지 못했어요.", notice
    u.wait(id="draft_row", timeout=30)
    assert len(drafts()) == 1, drafts()
    for _ in range(240):
        if processed() == 6:
            break
        time.sleep(0.5)
    ((draft, m),) = manifests()
    items = sorted(m["items"], key=lambda i: i["position"])
    assert [i["state"] for i in items] == ["Ready"] * 6, [i["state"] for i in items]
    truth = {p["total"]: p for name in SHARED[:2] for p in json.loads((PDFS / "ground-truth.json").read_text())[name]}
    refs = {}
    for item in items:
        proposal = json.loads(base.run_as(f"cat files/receipt-import/drafts/{draft}/proposals/{item['id']}.json"))
        fields = proposal["fields"]
        page = truth[fields["amountMinor"]]
        assert (fields["date"], fields["currency"]) == (page["date"], page["currency"]), (item["position"], fields, page["ref"])
        assert "SYNTHETIC-PDF" not in json.dumps(proposal, ensure_ascii=False), "OCR read the hidden text layer"
        refs[item["position"]] = page["ref"]
    assert sorted(refs.values()) == sorted(p["ref"] for p in truth.values()), refs
    log(f"proposals match ground truth for every page: {refs}")
    base.shot("android-pdf-draft")

    u.tap(u.wait(id="draft_row"))
    work = OUT / "artifacts"
    work.mkdir(exist_ok=True)
    for ref in ("r01", "t01"):
        position = next(p for p, r in refs.items() if r == ref)
        u.tap(u.scroll_to(id=f"item_{position}_debug_confirm"))
        for _ in range(60):
            if u.texts_within(f"item_{position}_status") == ["확인함"]:
                break
            time.sleep(0.5)
        item = next(i for _, m in manifests() for i in m["items"] if i["position"] == position)
        d = f"files/receipt-import/drafts/{draft}"
        for remote, local in [(f"{d}/{item['photoFileName']}", work / f"{ref}-page.png"), (f"{d}/confirmed/{item['confirmed']['artifactFileName']}", work / f"{ref}-artifact.png")]:
            local.write_bytes(u.adb("exec-out", "run-as", PKG, "cat", remote, binary=True))
        r = subprocess.run([sys.executable, "-I", str(CHECKER), ref, str(work / f"{ref}-page.png"), str(work / f"{ref}-artifact.png")], capture_output=True, text=True)
        (OUT / f"android-pdf-artifact-{ref}.json").write_text(r.stdout)
        log(r.stdout.strip() or r.stderr)
        assert r.returncode == 0, f"artifact check failed for {ref}"
    base.shot("android-pdf-confirmed")
    leaks = base.run_as("grep -rl -e %PDF -e SYNTHETIC-PDF files cache no_backup 2>/dev/null").split()
    stored = base.run_as("find files cache -type f").split()
    log(f"app storage: {len(stored)} files, PDF bytes or text-layer markers found in {leaks}")
    assert not leaks, leaks
    assert not base.run_as("ls cache/pdf-import 2>/dev/null").split(), "PDF copy left in cache"


class Sampler(threading.Thread):
    """앱 프로세스의 TOTAL PSS(kB)를 계속 잰다."""

    def __init__(self):
        super().__init__(daemon=True)
        self.samples = []
        self.running = True

    def run(self):
        start = time.time()
        while self.running:
            text = u.sh(f"dumpsys meminfo {PKG}", check=False)
            m = re.search(r"TOTAL PSS:\s+(\d+)", text)
            native = re.search(r"Native Heap\s+(\d+)", text)
            if m:
                self.samples.append((round(time.time() - start, 2), int(m.group(1)), int(native.group(1)) if native else None))
            time.sleep(0.3)

    def peak(self, since=0.0, until=1e9):
        window = [s for s in self.samples if since <= s[0] <= until]
        return max(window, key=lambda s: s[1]) if window else None


def measure(apk, name, pages):
    fresh_install(apk)
    push([name])
    u.sh(f"am start -n {PKG}/.MainActivity")
    u.wait(id="home_screen", timeout=30)
    time.sleep(3)
    sampler = Sampler()
    sampler.start()
    time.sleep(2)
    idle = sampler.peak()
    base.share_from_files(name, folder=FOLDER)
    shared = time.time()
    started = sampler.samples[-1][0] if sampler.samples else 0
    want = -(-pages // 10)
    for _ in range(600):
        if len([d for d in drafts() if not d.startswith(".")]) == want and len(manifests()) == want:
            break
        time.sleep(0.2)
    imported = time.time()
    for _ in range(1200):
        if processed() == pages:
            break
        time.sleep(0.5)
    done = time.time()
    assert processed() == pages, (processed(), pages)
    time.sleep(1)
    sampler.running = False
    sampler.join()
    import_end = started + (imported - shared)
    result = {
        "pdf": name,
        "pages": pages,
        "drafts": want,
        "idle_pss_kb": idle[1] if idle else None,
        "peak_pss_kb_while_importing": sampler.peak(started, import_end + 1),
        "peak_pss_kb_overall": sampler.peak(started),
        "import_seconds": round(imported - shared, 1),
        "share_to_all_read_seconds": round(done - shared, 1),
        "states": dict(__import__("collections").Counter(i["state"] for _, m in manifests() for i in m["items"])),
        "samples": len(sampler.samples),
    }
    (OUT / f"android-pdf-measure-{pages}.json").write_text(json.dumps(result | {"pss_timeline": sampler.samples}, ensure_ascii=False) + "\n")
    log(json.dumps(result, ensure_ascii=False))
    return result


def main():
    apk = sys.argv[1]
    (OUT / "screens").mkdir(parents=True, exist_ok=True)
    fresh_install(apk)
    import_and_review()
    mixed_shares(apk, OUT)
    small = measure(apk, "text-receipts.pdf", 2)
    large = measure(apk, "long-30.pdf", 30)
    growth = large["peak_pss_kb_while_importing"][1] - small["peak_pss_kb_while_importing"][1]
    log(f"import peak PSS 30 pages vs 2 pages: +{growth} kB")
    u.sh(f"rm -rf /sdcard/Pictures/{FOLDER}")
    log("PASS")


if __name__ == "__main__":
    main()
