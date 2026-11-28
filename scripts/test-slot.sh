#!/bin/bash
# scripts/slot.sh의 동작을 임시 자리 폴더에서 확인한다. 실제 자리 폴더는 건드리지 않는다.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SLOT="$HERE/slot.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/slot-test.XXXXXX")"
export AGENT_SLOT_ROOT="$T/slots"
unset CI AGENT_SLOT_DISABLE
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
trap 'rm -r "$T"' EXIT

# 1. 상한 1이면 두 번째 요청은 첫 번째가 끝날 때까지 기다린다.
# shellcheck disable=SC2034  # start·end는 아래 check의 eval 문자열에서 쓴다
start=$(date +%s)
"$SLOT" t 1 -- sleep 3 & a=$!
sleep 1
"$SLOT" status > "$T/status"
"$SLOT" t 1 -- true 2> "$T/wait.err"
# shellcheck disable=SC2034
end=$(date +%s); wait "$a"
check "상한을 넘으면 기다린다" "[ \$((end - start)) -ge 3 ] && grep -q '모두 사용 중' '$T/wait.err'"
check "status가 쓰는 작업을 보여 준다" "grep -q 't 1 (pid $a' '$T/status' && grep -q '사용 중' '$T/status'"
check "끝나면 자리를 푼다" "[ -z \"\$(ls -A '$AGENT_SLOT_ROOT/t')\" ]"

# 2. 종료 코드를 그대로 돌려준다.
"$SLOT" t 1 -- sh -c 'exit 7'; rc=$?
check "명령의 종료 코드를 돌려준다" "[ $rc = 7 ]"

# 3. 주인이 죽은 자리는 회수한다.
sh -c 'exit 0' & dead=$!; wait "$dead"
mkdir -p "$AGENT_SLOT_ROOT/t/1"; printf '%s' "$dead" > "$AGENT_SLOT_ROOT/t/1/pid"; printf 'x' > "$AGENT_SLOT_ROOT/t/1/start"
AGENT_SLOT_WAIT_S=10 "$SLOT" t 1 -- true; rc=$?
check "주인이 죽은 자리는 회수한다" "[ $rc = 0 ]"

# 4. PID가 살아 있어도 시작 시각이 다르면(PID 재사용) 회수한다.
mkdir -p "$AGENT_SLOT_ROOT/t/1"; printf '%s' "$$" > "$AGENT_SLOT_ROOT/t/1/pid"; printf 'Thu Jan  1 00:00:00 1970' > "$AGENT_SLOT_ROOT/t/1/start"
AGENT_SLOT_WAIT_S=10 "$SLOT" t 1 -- true; rc=$?
check "PID 재사용으로 보이는 자리는 회수한다" "[ $rc = 0 ]"

# 5. 방금 만든(주인 정보를 아직 안 쓴) 자리는 빼앗지 않고, 기다리다 시간이 다 되면 75로 끝난다.
mkdir -p "$AGENT_SLOT_ROOT/t/1"
AGENT_SLOT_WAIT_S=2 "$SLOT" t 1 -- true 2>/dev/null; rc=$?
check "만드는 중인 자리는 빼앗지 않고 대기 시간이 지나면 75로 끝난다" "[ $rc = 75 ] && [ -d '$AGENT_SLOT_ROOT/t/1' ]"
rmdir "$AGENT_SLOT_ROOT/t/1"

# 6. 실행 중에 SIGTERM을 받아도 명령이 끝날 때까지 자리를 잡고 있고, 그 뒤에 푼다.
"$SLOT" t 1 -- sleep 2 & b=$!
sleep 0.5; kill -TERM "$b"; sleep 0.5
held=$([ -d "$AGENT_SLOT_ROOT/t/1" ] && echo yes || echo no)
wait "$b"
check "SIGTERM을 받아도 명령이 끝날 때까지 자리를 지키고, 끝나면 푼다" "[ $held = yes ] && [ ! -d '$AGENT_SLOT_ROOT/t/1' ]"

# 7. CI에서는 자리 없이 실행한다.
CI=true "$SLOT" ci 1 -- true
check "CI에서는 자리를 만들지 않는다" "[ ! -d '$AGENT_SLOT_ROOT/ci' ]"

# 8. 잘못된 인자는 거부한다.
"$SLOT" 'bad/kind' 1 -- true 2>/dev/null; r1=$?; "$SLOT" t 0 -- true 2>/dev/null; r2=$?
check "잘못된 종류·상한은 거부한다" "[ $r1 = 2 ] && [ $r2 = 2 ]"

if [ "$fails" -ne 0 ]; then echo "$fails failed"; exit 1; fi
echo "all passed"
