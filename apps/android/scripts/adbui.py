"""adb + UI Automator 도우미(Python 표준 라이브러리만). native-batch-import 실험의 도우미를 줄여 옮겼다."""

import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

ADB = os.path.join(os.environ.get("ANDROID_HOME", os.path.expanduser("~/Library/Android/sdk")), "platform-tools", "adb")


def adb(*args, check=True, binary=False):
    r = subprocess.run([ADB, *args], capture_output=True, check=check)
    return r.stdout if binary else r.stdout.decode("utf-8", "replace")


def sh(cmd, check=True):
    return adb("shell", cmd, check=check)


class Node:
    def __init__(self, e):
        self.text = e.get("text", "")
        self.id = e.get("resource-id", "")
        self.desc = e.get("content-desc", "")
        self.class_name = e.get("class", "")
        self.enabled = e.get("enabled") == "true"
        self.focused = e.get("focused") == "true"
        self.checkable = e.get("checkable") == "true"
        self.checked = e.get("checked") == "true"
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", e.get("bounds", "[0,0][0,0]")))
        self.bounds = (x1, y1, x2, y2)
        self.center = ((x1 + x2) // 2, (y1 + y2) // 2)

    def __repr__(self):
        return f"<id={self.id!r} text={self.text[:40]!r} desc={self.desc[:40]!r} {self.bounds}>"


def dump():
    for _ in range(6):
        out = sh("uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; cat /sdcard/ui.xml", check=False)
        if out.startswith("<?xml"):
            return [Node(e) for e in ET.fromstring(out).iter("node")]
        time.sleep(0.5)
    raise RuntimeError("uiautomator dump failed")


def dump_windows():
    """모든 창(입력기 포함)의 노드. 화면 자판의 키는 content-desc로 나온다."""
    for _ in range(6):
        out = sh("uiautomator dump --windows /sdcard/uiw.xml >/dev/null 2>&1; cat /sdcard/uiw.xml", check=False)
        if out.startswith("<?xml"):
            return [Node(e) for e in ET.fromstring(out).iter("node")]
        time.sleep(0.5)
    raise RuntimeError("uiautomator dump --windows failed")


def ime_type(text):
    """화면 자판(Gboard)의 키를 눌러 입력한다. adb input text와 달리 실제 입력기를 거친다."""
    for ch in text:
        key = None
        for _ in range(6):
            key = next((n for n in dump_windows() if n.desc == ch), None)
            if key:
                break
            time.sleep(0.5)
        if key is None:
            raise TimeoutError(f"no onscreen key {ch!r}")
        sh(f"input tap {key.center[0]} {key.center[1]}")
        time.sleep(0.3)


def find(nodes=None, *, id=None, text=None, contains=None, desc=None, child_text=None, class_name=None):
    nodes = dump() if nodes is None else nodes
    for n in nodes:
        if id and not (n.id == id or n.id.endswith("/" + id)):
            continue
        if text is not None and n.text != text:
            continue
        if contains is not None and contains not in n.text:
            continue
        if desc is not None and n.desc != desc:
            continue
        if class_name is not None and n.class_name != class_name:
            continue
        if child_text is not None and child_text not in texts_in_bounds(nodes, n):
            continue
        return n
    return None


def wait(timeout=30, **query):
    deadline = time.time() + timeout
    while time.time() < deadline:
        n = find(**query)
        if n:
            return n
        time.sleep(0.5)
    raise TimeoutError(f"not found: {query}")


def gone(timeout=15, **query):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if not find(**query):
            return
        time.sleep(0.5)
    raise TimeoutError(f"still visible: {query}")


def tap(node):
    sh(f"input tap {node.center[0]} {node.center[1]}")
    time.sleep(0.5)


def long_press(node):
    x, y = node.center
    sh(f"input swipe {x} {y} {x} {y} 900")
    time.sleep(0.6)


def back():
    sh("input keyevent KEYCODE_BACK")
    time.sleep(0.8)


def hide_keyboard():
    if "mInputShown=true" in sh("dumpsys input_method | grep mInputShown", check=False):
        back()


def _physical_displays():
    return re.findall(
        r'DisplayDeviceInfo\{"[^"]*": uniqueId="local:(\d+)", (\d+) x (\d+).*?state (\w+),',
        sh("dumpsys display"),
    )


def _on_display(displays):
    active = [display for display in displays if display[3] == "ON"]
    if len(active) != 1:
        states = ", ".join(f"{display_id}={state}" for display_id, _, _, state in displays)
        raise RuntimeError(f"Expected exactly one ON physical display; found: {states or 'no physical displays'}")
    display_id, width, height, _ = active[0]
    return display_id, int(width), int(height)


def active_display():
    """켜진 물리 화면의 ID와 크기. 접으면 바깥 화면, 펴면 안쪽 화면이 켜진다."""
    return _on_display(_physical_displays())


def screenshot(path):
    displays = _physical_displays()
    # 단일 화면은 screencap 기본값을 쓴다. Fold는 자세마다 물리 화면이 바뀐다.
    args = [ADB, "shell", "-T", "screencap", "-p"]
    if len(displays) > 1:
        display_id, _, _ = _on_display(displays)
        args.extend(["-d", display_id])
    # shell -T는 PNG 바이트, 기기 stderr, 기기 종료 상태를 따로 돌려준다.
    capture = subprocess.run(args, capture_output=True)
    if capture.returncode or capture.stderr or not capture.stdout.startswith(b"\x89PNG\r\n\x1a\n"):
        diagnostic = capture.stderr.decode("utf-8", "replace").strip() or "expected PNG output"
        raise RuntimeError(f"{' '.join(args[3:])} failed (exit {capture.returncode}): {diagnostic}")
    with open(path, "wb") as f:
        f.write(capture.stdout)


def scroll_to(timeout=30, **query):
    """화면을 넘겨 상단 막대와 화면 끝에 가리지 않는 항목을 찾는다."""
    deadline = time.time() + timeout
    for attempt in range(18):
        nodes = dump()
        if not nodes:
            if time.time() > deadline:
                break
            time.sleep(0.6)
            continue
        left, top, right, bottom = nodes[0].bounds
        height = bottom - top
        top_limit = top + height // 8
        bottom_limit = bottom - height // 16
        n = find(nodes, **query)
        if n and top_limit < n.center[1] < bottom_limit:
            return n
        if time.time() > deadline:
            break
        # 잘린 항목이 보이면 그 자리에서 화면 안으로 옮긴다.
        scroll_down = n.center[1] > top_limit if n else attempt < 6
        x = (left + right) // 2
        upper = top + height * 3 // 8
        lower = top + height * 7 // 10
        start, end = (lower, upper) if scroll_down else (upper, lower)
        sh(f"input swipe {x} {start} {x} {end} 300")
        time.sleep(0.6)
    raise TimeoutError(f"not found while scrolling: {query}")


def texts_within(id):
    """Compose의 testTag 노드 안쪽에 그려진 글자들(상태 라벨처럼 글자가 자식 노드에 있는 경우)."""
    nodes = dump()
    box = find(nodes, id=id)
    return texts_in_bounds(nodes, box) if box else []


def texts_in_bounds(nodes, box):
    x1, y1, x2, y2 = box.bounds
    return [n.text for n in nodes if n.text and x1 <= n.bounds[0] and n.bounds[2] <= x2 and y1 <= n.bounds[1] and n.bounds[3] <= y2]
