"""slot: 한 맥에서 여러 작업자가 무거운 작업(Gradle 빌드, Android 에뮬레이터)을 동시에 너무 많이 돌리지 않게 자리를 나눈다.

  scripts/slot.sh <종류> <상한> -- <명령…>   자리를 잡고 명령을 실행한다.
  scripts/slot.sh status                     지금 자리를 쓰는 작업을 보여 준다.

자리 i는 공용 폴더의 파일 <종류>/<i>.lock이고, 커널 파일 잠금(flock)으로 잡는다. 잠금을 쥔 채 명령으로 exec하므로
명령 프로세스가 직접 잠금을 쥐고, 명령(과 잠금 파일을 물려받은 자식)이 모두 끝나면 커널이 잠금을 푼다.
그래서 주인이 죽었는지 추측하거나 자리를 회수할 필요가 없다. 자리 폴더는 같은 사용자의 모든 저장소·워크트리가
공유한다($AGENT_SLOT_ROOT, 기본 ~/Library/Caches/agent-slots). 자리 폴더는 현재 사용자 소유의 실제 디렉터리(심볼릭 링크
아님)여야 하고 권한을 700으로 맞춘다. 잠금·정보 파일은 심볼릭 링크를 따라가지 않는다. 자리가 없으면 기다린다(기본 1시간,
$AGENT_SLOT_WAIT_S, 지나면 75로 끝남). CI(환경 변수 CI)이거나 AGENT_SLOT_DISABLE=1이면 자리 없이 실행한다.
상태 표시에는 명령 인자를 남기지 않는다(비밀이 들어 있을 수 있다). 프로그램 이름·PID·워크트리만 남긴다.
"""

import fcntl
import os
import re
import stat
import sys
import time

USAGE = "사용법: slot.sh <종류> <상한> -- <명령…> | slot.sh status"


def root():
    # 정규화한다: 끝의 /를 없애야 lstat이 링크 자체를 보고, 상대 경로도 부모를 가진 절대 경로가 된다.
    raw = os.environ.get("AGENT_SLOT_ROOT") or os.path.join(os.path.expanduser("~"), "Library", "Caches", "agent-slots")
    return os.path.abspath(raw)


def private_dir(path):
    """path를 현재 사용자 소유의 700 디렉터리로 만든다. 심볼릭 링크이거나 남의 것이면 멈춘다."""
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    st = os.lstat(path)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        sys.exit(f"slot: 자리 폴더가 현재 사용자 소유의 디렉터리가 아니다(심볼릭 링크이거나 다른 소유자): {path}")
    if stat.S_IMODE(st.st_mode) != 0o700:
        os.chmod(path, 0o700)


def try_lock(path):
    """잠금을 잡으면 열린 fd를, 이미 잠겨 있으면 None을 돌려준다."""
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd
    except BlockingIOError:
        os.close(fd)
        return None


def info_path(lock):
    return lock[: -len(".lock")] + ".info"


def read_info(lock):
    try:
        fd = os.open(info_path(lock), os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return "정보 없음"


def slot_files(kind_dir):
    try:
        names = sorted(n for n in os.listdir(kind_dir) if n.endswith(".lock"))
    except FileNotFoundError:
        return []
    return [os.path.join(kind_dir, n) for n in names]


def status():
    base = root()
    busy = []
    try:
        st = os.lstat(base)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
            print(f"slot: 자리 폴더가 현재 사용자 소유의 디렉터리가 아니다: {base}", file=sys.stderr)
            return 1
    except FileNotFoundError:
        print("자리 쓰는 작업 없음")
        return 0
    try:
        kinds = sorted(os.listdir(base))
    except FileNotFoundError:
        kinds = []
    for kind in kinds:
        for lock in slot_files(os.path.join(base, kind)):
            fd = try_lock(lock)
            if fd is None:
                busy.append(f"{kind} {os.path.basename(lock)[:-5]}: {read_info(lock)}")
            else:
                os.close(fd)
    print("\n".join(busy) if busy else "자리 쓰는 작업 없음")
    return 0


def main(argv):
    if argv[:1] == ["status"]:
        return status()
    if len(argv) < 4 or argv[2] != "--":
        print(USAGE, file=sys.stderr)
        return 2
    kind, limit_s, cmd = argv[0], argv[1], argv[3:]
    if not re.fullmatch(r"[a-z0-9-]+", kind):
        print(f"종류는 영문 소문자·숫자·-만 쓴다: {kind}", file=sys.stderr)
        return 2
    if not re.fullmatch(r"[1-9][0-9]*", limit_s):
        print(f"상한은 1 이상의 정수다: {limit_s}", file=sys.stderr)
        return 2
    limit = int(limit_s)

    if os.environ.get("CI") or os.environ.get("AGENT_SLOT_DISABLE") == "1":
        os.execvp(cmd[0], cmd)

    base = root()
    os.makedirs(os.path.dirname(base), exist_ok=True)
    private_dir(base)
    kind_dir = os.path.join(base, kind)
    private_dir(kind_dir)
    wait_s = int(os.environ.get("AGENT_SLOT_WAIT_S", "3600"))
    deadline = time.time() + wait_s
    next_note = 0.0
    locks = [os.path.join(kind_dir, f"{i}.lock") for i in range(1, limit + 1)]
    while True:
        for lock in locks:
            fd = try_lock(lock)
            if fd is None:
                continue
            where = os.environ.get("ORCA_WORKTREE_ID") or os.getcwd()
            info_fd = os.open(info_path(lock), os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
            with os.fdopen(info_fd, "w", encoding="utf-8") as f:
                f.write(f"{os.path.basename(cmd[0])} (pid {os.getpid()}, {where}, {time.strftime('%H:%M:%S')}부터)")
            os.set_inheritable(fd, True)
            os.execvp(cmd[0], cmd)
        now = time.time()
        if now >= deadline:
            print(f"slot: {kind} 자리를 {wait_s}초 동안 얻지 못했다. scripts/slot.sh status로 쓰는 작업을 확인한다.", file=sys.stderr)
            return 75
        if now >= next_note:
            print(f"slot: {kind} 자리 {limit}개가 모두 사용 중이라 기다린다:", file=sys.stderr)
            for lock in locks:
                print(f"  {os.path.basename(lock)[:-5]}: {read_info(lock)}", file=sys.stderr)
            next_note = now + 60
        time.sleep(2)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
