#!/bin/bash
# slot: 한 맥에서 여러 작업자가 무거운 작업(Gradle 빌드, Android 에뮬레이터)을 동시에 너무 많이 돌리지 않게 자리를 나눈다.
#   scripts/slot.sh <종류> <상한> -- <명령…>   자리를 잡고 명령을 실행한다. 명령이 끝나면 자리를 푼다.
#   scripts/slot.sh status                     지금 자리를 쓰는 작업을 보여 준다.
# 자리는 같은 사용자의 모든 저장소·워크트리가 공유한다($AGENT_SLOT_ROOT, 기본 /private/tmp/agent-slots-<uid>).
# 자리가 없으면 기다리고(기본 1시간, $AGENT_SLOT_WAIT_S), 주인이 죽은 자리는 회수한다.
# CI(환경 변수 CI)이거나 AGENT_SLOT_DISABLE=1이면 자리 없이 명령만 실행한다.
set -u

ROOT="${AGENT_SLOT_ROOT:-/private/tmp/agent-slots-$(id -u)}"
WAIT_S="${AGENT_SLOT_WAIT_S:-3600}"

holder_alive() { # <자리 디렉터리>  주인이 같은 프로세스로 살아 있으면 0
  local pid start
  # 방금 만들어 아직 주인 정보를 쓰는 중인 자리는 30초 동안 사용 중으로 본다.
  if [ ! -s "$1/start" ]; then [ $(( $(date +%s) - $(stat -f %m "$1" 2>/dev/null || echo 0) )) -lt 30 ]; return; fi
  pid="$(cat "$1/pid" 2>/dev/null)" || return 1
  start="$(cat "$1/start" 2>/dev/null)" || return 1
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 1
  # PID가 재사용됐으면 시작 시각이 다르다.
  [ "$(ps -o lstart= -p "$pid" 2>/dev/null)" = "$start" ]
}

describe() { # <자리 디렉터리>
  printf '%s (pid %s, %s, %s)' "$(basename "$1")" "$(cat "$1/pid" 2>/dev/null)" "$(cat "$1/where" 2>/dev/null)" "$(cat "$1/cmd" 2>/dev/null)"
}

if [ "${1:-}" = status ]; then
  [ -d "$ROOT" ] || { echo "자리 쓰는 작업 없음"; exit 0; }
  found=0
  for d in "$ROOT"/*/*; do
    [ -d "$d" ] || continue
    found=1
    if holder_alive "$d"; then state="사용 중"; else state="주인 없음(다음 요청 때 회수)"; fi
    echo "$(basename "$(dirname "$d")") $(describe "$d") — $state"
  done
  [ "$found" = 1 ] || echo "자리 쓰는 작업 없음"
  exit 0
fi

[ $# -ge 4 ] && [ "$3" = -- ] || { echo "사용법: $0 <종류> <상한> -- <명령…> | $0 status" >&2; exit 2; }
kind="$1" limit="$2"
shift 3
case "$kind" in *[!a-z0-9-]*|'') echo "종류는 영문 소문자·숫자·-만 쓴다: $kind" >&2; exit 2 ;; esac
case "$limit" in *[!0-9]*|''|0) echo "상한은 1 이상의 정수다: $limit" >&2; exit 2 ;; esac

if [ -n "${CI:-}" ] || [ "${AGENT_SLOT_DISABLE:-0}" = 1 ]; then exec "$@"; fi

mkdir -p "$ROOT/$kind" || { echo "자리 폴더를 만들 수 없다: $ROOT/$kind" >&2; exit 1; }
deadline=$(( $(date +%s) + WAIT_S ))
next_note=0
slot=""
while :; do
  reclaimed=0
  for i in $(seq 1 "$limit"); do
    d="$ROOT/$kind/$i"
    if mkdir "$d" 2>/dev/null; then
      printf '%s' "$$" > "$d/pid"
      ps -o lstart= -p "$$" > "$d/start.tmp" && tr -d '\n' < "$d/start.tmp" > "$d/start" && rm -f "$d/start.tmp"
      printf '%s' "${ORCA_WORKTREE_ID:-$PWD}" > "$d/where"
      printf '%s' "$*" | cut -c1-120 > "$d/cmd"
      slot="$d"
      break 2
    fi
    # 주인이 없는 자리는 이름을 바꿔 한 프로세스만 회수하게 한 뒤 지운다.
    if ! holder_alive "$d"; then
      stale="$d.stale.$$"
      if mv "$d" "$stale" 2>/dev/null; then rm -r "$stale"; reclaimed=1; fi
    fi
  done
  # 자리를 회수했으면 기다리지 않고 바로 다시 잡는다.
  [ "$reclaimed" = 1 ] && continue
  now=$(date +%s)
  if [ "$now" -ge "$deadline" ]; then
    echo "slot: $kind 자리를 ${WAIT_S}초 동안 얻지 못했다. scripts/slot.sh status로 쓰는 작업을 확인한다." >&2
    exit 75
  fi
  if [ "$now" -ge "$next_note" ]; then
    echo "slot: $kind 자리 ${limit}개가 모두 사용 중이라 기다린다:" >&2
    for d in "$ROOT/$kind"/*; do [ -d "$d" ] && echo "  $(describe "$d")" >&2; done
    next_note=$(( now + 60 ))
  fi
  sleep 5
done

# 명령을 포그라운드로 실행하고, 이 스크립트가 끝날 때(명령 종료, Ctrl-C, SIGTERM) 자리를 푼다.
# 명령이 살아 있는 동안은 신호를 받아도 bash가 명령이 끝날 때까지 기다리므로 자리도 그동안 잡혀 있다.
# 이 스크립트가 SIGKILL로 죽으면 다음 요청이 주인 없는 자리로 보고 회수한다.
release() { if [ -n "$slot" ] && [ "$(cat "$slot/pid" 2>/dev/null)" = "$$" ]; then rm -r "$slot"; fi; }
trap release EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"$@"
