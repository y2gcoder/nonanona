#!/usr/bin/env python3
"""Android 에뮬레이터 E2E(가림 적용 픽셀 검증 #129, 테스트 구현체, adb + UI Automator, 표준 라이브러리만).

가상 영수증 3장 공유 → ML Kit OCR → 테스트 로그인·참여 → 검토 화면 "확인하고 다음"으로
1장(제안 가림 그대로, 실제 Canvas 굽기) · 2장(가림 제안을 비워 가림 0곳) 확인 → 3장(확인할 때 가림을 칠하지 않게 한 debug 훅)은
"가림이 사본에 칠해지지 않아…" 알림, 확인 전 그대로, 사본 없음 → 호스트에서 1장 사본의 민감 글자 픽셀이 검정인지,
2장 사본 픽셀이 원본과 같은지 → 1·2장을 이전 판(main)이 남긴 확인(픽셀 검증 표시 없음)으로 바꾸고 앱을 다시 열면
가림을 칠한 1장은 같은 사본 그대로 확인돼 있고, 원본과 픽셀이 같은 2장만 확인 전으로 돌아가(사본 삭제)
"다시 확인할 사진 1장"과 검토 화면 안내가 보인다 → 2장을 다시 확인하면 알림이 사라지고 올리기 최종 확인이 2장이고 올림 2장.
고정하는 조건: 실제 Canvas·Skia PNG 사본이 픽셀 검증을 지난다(기울어진 띠·되돌림 포함), 가림 0곳 장은 정상 장과 함께 올라간다,
칠하지 않은 사본은 확인에서 막히고 올라가지 않는다, 표시 없는 이전 확인분은 칠한 사본이면 그대로 올라가고 원본과 같으면 다시 확인해야 올라간다(ADR-0019).
사용: python3 -I apps/android/scripts/e2e_mask_check.py <debug.apk> [증거 폴더]  (실행 중인 에뮬레이터 하나)
"""

import hashlib
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "fixtures"))
import adbui as u  # noqa: E402
import check_artifact  # noqa: E402
import e2e as base  # noqa: E402  (같은 인자 순서: <apk> [증거 폴더])

PKG = base.PKG
OUT = base.OUT
FIXTURES = Path(__file__).resolve().parents[2] / "fixtures" / "receipts"
NAMES = ["receipt-r01.png", "receipt-r02.png", "receipt-r03.png"]
FOLDER = "NonanonaMask"
LOG = []


def log(msg):
    line = time.strftime("[%H:%M:%S] ") + msg
    print(line, flush=True)
    LOG.append(line)
    (OUT / "android-e2e-mask-check.log").write_text("\n".join(LOG) + "\n", encoding="utf-8")


def until(fn, timeout=30, what=""):
    deadline = time.time() + timeout
    while time.time() < deadline:
        v = fn()
        if v:
            return v
        time.sleep(0.5)
    base.shot(f"android-mask-timeout-{what.replace(' ', '-')}")
    raise AssertionError(f"timed out: {what}")


def manifest():
    (draft,) = base.run_as("ls files/receipt-import/drafts").split()
    m = json.loads(base.run_as(f"cat files/receipt-import/drafts/{draft}/processing.json"))
    return draft, sorted(m["items"], key=lambda i: i["position"])


def pull(remote, local):
    local.write_bytes(u.adb("exec-out", "run-as", PKG, "cat", remote, binary=True))
    return local


def put(data, remote):
    subprocess.run([u.ADB, "exec-in", f"run-as {PKG} sh -c 'cat > {remote}'"], input=data, check=True)
    assert u.adb("exec-out", "run-as", PKG, "cat", remote, binary=True) == data, f"wrote {remote}"


def reopen_draft():
    u.sh(f"am force-stop {PKG}")
    u.sh(f"am start -n {PKG}/.MainActivity")
    base.open_invite("SYNTHINVITE01")
    u.tap(u.wait(id="invite_primary"))
    until(lambda: u.find(id="login_google") or u.find(text="참여함"), 20, "invite screen")
    if u.find(id="login_google"):
        u.tap(u.find(id="login_google"))
    u.wait(text="참여함", timeout=20)
    u.back()
    u.tap(u.wait(id="draft_row", timeout=15))


def title():
    n = u.find(id="review_title")
    return n.text if n else None


def press_confirm():
    if "mInputShown=true" in u.sh("dumpsys input_method | grep mInputShown", check=False):
        u.back()
    button = u.wait(id="review_confirm_next", timeout=10)
    assert button.enabled, f"{title()}: 확인하고 다음을 누를 수 있어야 한다"
    u.tap(button)


def main():
    apk = sys.argv[1]
    (OUT / "screens").mkdir(parents=True, exist_ok=True)
    u.sh("svc power stayon true")
    u.sh("input keyevent KEYCODE_WAKEUP")
    log("fresh install, synthetic receipts r01-r03; debug hooks: no mask suggestion at 2, unpainted mask at 3")
    u.adb("uninstall", PKG, check=False)
    u.adb("install", "-r", apk)
    u.sh(f"rm -rf /sdcard/Pictures/{FOLDER} && mkdir -p /sdcard/Pictures/{FOLDER}")
    for name in NAMES:
        u.adb("push", str(FIXTURES / name), f"/sdcard/Pictures/{FOLDER}/")
        u.sh(f"am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/{FOLDER}/{name}")
    u.sh(f"am start -n {PKG}/.MainActivity")
    time.sleep(2)
    base.run_as('printf "dropSuggestionsAtPosition=2\\nunpaintedMaskAtPosition=3\\n" > files/debug-processing.properties')
    u.sh(f"am force-stop {PKG}")

    base.share_from_files(NAMES, folder=FOLDER)
    u.wait(id="draft_row", timeout=30)
    until(lambda: all(i["state"] == "Ready" for i in manifest()[1]), 180, "all three read")
    log(f"states after OCR: {[i['state'] for i in manifest()[1]]}")

    base.open_invite("SYNTHINVITE01")
    u.tap(u.wait(id="invite_primary"))
    u.tap(u.wait(id="login_google", timeout=15))
    u.wait(text="참여함", timeout=20)
    u.back()
    u.tap(u.wait(id="draft_row", timeout=15))
    u.tap(u.scroll_to(id="item_1_open"))
    until(lambda: title() == "사진 1", 15, "open photo 1")

    press_confirm()
    until(lambda: title() == "사진 2", 15, "photo 1 confirmed, photo 2 opens")
    masks = u.find(id="mask_count") or u.scroll_to(id="mask_count")
    log(f"photo 2 mask count: {masks.text}")
    assert "0" in masks.text, masks.text
    press_confirm()
    until(lambda: title() == "사진 3", 15, "photo 2 confirmed, photo 3 opens")
    press_confirm()
    error = until(lambda: u.find(id="review_confirm_error"), 15, "mask error on photo 3")
    log(f"photo 3 notice: {error.text}")
    assert error.text.startswith("가림이 사본에 칠해지지 않아 확인하지 않았어요."), error.text
    assert title() == "사진 3", "다음 사진으로 가지 않는다"
    base.shot("android-mask-not-painted")

    draft, items = manifest()
    states = [i["state"] for i in items]
    log(f"states after review: {states}")
    assert states == ["Confirmed", "Confirmed", "Ready"], states
    confirmed = base.run_as(f"ls files/receipt-import/drafts/{draft}/confirmed").split()
    log(f"artifacts on device: {confirmed}")
    assert f"{items[2]['id']}.png" not in confirmed, "unpainted copy is not written"

    work = OUT / "artifacts"
    work.mkdir(exist_ok=True)
    d = f"files/receipt-import/drafts/{draft}"
    pairs = []
    for item in items[:2]:
        original = pull(f"{d}/{item['photoFileName']}", work / f"photo-{item['position']}-original.png")
        artifact = pull(f"{d}/confirmed/{item['confirmed']['artifactFileName']}", work / f"photo-{item['position']}-artifact.png")
        pairs.append((original.read_bytes(), artifact.read_bytes()))

    original, artifact = pairs[0]
    _, _, src = check_artifact.decode(original)
    _, _, art = check_artifact.decode(artifact)
    truth = json.loads((FIXTURES / "ground-truth.json").read_text())[0]
    ink = black = 0
    for s in truth["sensitive"]:
        x0, y0, x1, y1 = s["rect"]
        for y in range(y0, y1):
            for x in range(x0, x1):
                if all(v < 128 for v in src(x, y)):
                    ink += 1
                    black += art(x, y) == (0, 0, 0)
    log(f"photo 1 (masked): sensitive ink pixels {ink}, black in copy {black}, chunks {check_artifact.chunks_of(artifact)}")
    assert ink > 0 and ink == black

    original, artifact = pairs[1]
    w, h, src = check_artifact.decode(original)
    aw, ah, art = check_artifact.decode(artifact)
    changed = sum(src(x, y) != art(x, y) for y in range(h) for x in range(w))
    log(
        f"photo 2 (no masks): bytes equal {original == artifact}, size {w}x{h} vs {aw}x{ah}, pixels changed {changed}, "
        f"copy chunks {check_artifact.chunks_of(artifact)}"
    )
    assert (w, h) == (aw, ah) and changed == 0

    path = f"{d}/processing.json"
    legacy = json.loads(u.adb("exec-out", "run-as", PKG, "cat", path, binary=True))
    planted = {}
    for item in legacy["items"]:
        if item["id"] in (items[0]["id"], items[1]["id"]):
            assert item["confirmed"].pop("maskVerified") is True, "확인할 때 픽셀 검증 표시를 남긴다"
            item.pop("needsReconfirm", None)
            planted[item["id"]] = item["confirmed"]
    painted, bare = planted[items[0]["id"]], planted[items[1]["id"]]
    painted_copy = pull(f"{d}/confirmed/{painted['artifactFileName']}", work / "photo-1-earlier.png").read_bytes()
    log("photos 1-2 -> earlier-version confirmations: no maskVerified (1 painted copy, 2 copy with the original pixels)")
    u.sh(f"am force-stop {PKG}")
    put(json.dumps(legacy).encode(), path)
    reopen_draft()
    notice = until(lambda: u.find(id="processing_reconfirm"), 15, "reconfirm notice")
    draft, items = manifest()
    log(f"after reopening: notice {notice.text!r}, states {[i['state'] for i in items]}")
    assert notice.text == "가림이 사본에 적용되지 않았을 수 있어 다시 확인할 사진 1장", notice.text
    assert [i["state"] for i in items] == ["Confirmed", "Ready", "Ready"]
    kept = items[0]["confirmed"]
    assert kept["differsFromOriginal"] is True and kept["artifactSha256"] == painted["artifactSha256"]
    assert pull(f"{d}/confirmed/{kept['artifactFileName']}", work / "photo-1-kept.png").read_bytes() == painted_copy, "칠한 사본은 그대로"
    assert bare["artifactFileName"] not in base.run_as(f"ls {d}/confirmed").split(), "원본과 같은 사본은 버린다"
    base.shot("android-mask-reconfirm-notice")

    u.tap(u.scroll_to(id="item_2_open"))
    until(lambda: title() == "사진 2", 15, "reopen photo 2")
    hint = until(lambda: u.find(id="mask_reconfirm_notice"), 10, "review reconfirm hint")
    log(f"photo 2 review hint: {hint.text!r}")
    assert hint.text == "전에 가린 곳이 사본에 적용되지 않았을 수 있어요. 가림을 다시 확인해 주세요.", hint.text
    base.shot("android-mask-reconfirm-review")
    press_confirm()
    until(lambda: title() == "사진 3", 15, "photo 2 reconfirmed, photo 3 opens")
    u.back()
    u.scroll_to(id="review_summary")
    assert not u.find(id="processing_reconfirm"), "다시 확인하면 알림이 사라진다"
    draft, items = manifest()
    assert not any(i.get("needsReconfirm") for i in items)
    log(f"photo 2 reconfirmed: states {[i['state'] for i in items]}, maskVerified {items[1]['confirmed'].get('maskVerified')}")
    assert [i["state"] for i in items] == ["Confirmed", "Confirmed", "Ready"] and items[1]["confirmed"]["maskVerified"] is True

    u.tap(u.scroll_to(id="upload_start"))
    confirmation = u.wait(contains="에 영수증 2장을 올릴까요?", timeout=10)
    log(f"upload confirmation: {confirmation.text}")
    base.shot("android-mask-upload-confirmation")
    u.tap(u.wait(id="upload_final"))
    until(lambda: u.texts_within("upload_status") == ["올림 2장(이미 올린 0장 포함)"], 20, "uploaded two")
    base.shot("android-mask-uploaded")
    log(f"upload status: {u.texts_within('upload_status')}")
    base.run_as("rm -f files/debug-processing.properties")
    log("PASS")


if __name__ == "__main__":
    main()
