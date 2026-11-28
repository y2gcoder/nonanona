#!/bin/bash
# scripts/slot.sh(slot.py)의 동작을 임시 자리 폴더에서 확인한다. 실제 자리 폴더는 건드리지 않는다.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SLOT="$HERE/slot.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/slot-test.XXXXXX")"
export AGENT_SLOT_ROOT="$T/slots"
unset CI AGENT_SLOT_DISABLE
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
trap 'pkill -P $$ 2>/dev/null; rm -r "$T"' EXIT

# 1. 상한 1이면 두 번째 요청은 첫 번째가 끝날 때까지 기다리고, status는 쓰는 작업을 보여 준다.
# shellcheck disable=SC2034  # start·end는 아래 check의 eval 문자열에서 쓴다
start=$(date +%s)
"$SLOT" t 1 -- sleep 3 & a=$!
sleep 1
"$SLOT" status > "$T/status"
"$SLOT" t 1 -- true 2> "$T/wait.err"
# shellcheck disable=SC2034
end=$(date +%s); wait "$a"
check "상한을 넘으면 기다린다" "[ \$((end - start)) -ge 3 ] && grep -q '모두 사용 중' '$T/wait.err'"
check "status가 쓰는 작업을 보여 준다" "grep -q '^t 1: sleep (pid $a' '$T/status'"
"$SLOT" status > "$T/status2"
check "명령이 끝나면 자리가 풀린다" "grep -q '자리 쓰는 작업 없음' '$T/status2'"

# 2. 종료 코드를 그대로 돌려준다.
"$SLOT" t 1 -- sh -c 'exit 7'; rc=$?
check "명령의 종료 코드를 돌려준다" "[ $rc = 7 ]"

# 3. 시간대가 달라도 살아 있는 자리를 빼앗지 않는다.
TZ=UTC "$SLOT" t 1 -- sleep 4 & b=$!
sleep 1
TZ=Asia/Seoul AGENT_SLOT_WAIT_S=2 "$SLOT" t 1 -- true 2>/dev/null; rc=$?
wait "$b"
check "시간대가 다른 요청도 살아 있는 자리를 빼앗지 않는다(대기 시간이 지나면 75)" "[ $rc = 75 ]"

# 4. 잠금은 래퍼가 아니라 명령이 쥔다: 명령의 부모를 SIGKILL해도 잠금을 물려받은 자식이 살아 있으면 자리가 남는다.
"$SLOT" t 1 -- sh -c 'sleep 30 & echo $! > "$0"; wait' "$T/child.pid" & c=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/child.pid" ] && break; sleep 0.3; done
kill -9 "$c"; sleep 0.5
AGENT_SLOT_WAIT_S=2 "$SLOT" t 1 -- true 2>/dev/null; rc_held=$?
kill "$(cat "$T/child.pid")"; sleep 0.5
AGENT_SLOT_WAIT_S=2 "$SLOT" t 1 -- true 2>/dev/null; rc_free=$?
check "SIGKILL로 부모가 죽어도 자식이 살아 있는 동안 자리를 지키고, 자식이 끝나면 푼다" "[ $rc_held = 75 ] && [ $rc_free = 0 ]"

# 5. 명령 인자(비밀이 들어 있을 수 있다)는 status와 대기 메시지에 남기지 않는다.
"$SLOT" t 1 -- sh -c 'sleep 3' -http-proxy user:TOPSECRET@proxy & d=$!
sleep 1
"$SLOT" status > "$T/status3"
AGENT_SLOT_WAIT_S=1 "$SLOT" t 1 -- true 2> "$T/wait3.err"
wait "$d"
check "명령 인자는 status·대기 메시지·자리 파일에 남지 않는다" "! grep -rq TOPSECRET '$T/status3' '$T/wait3.err' '$AGENT_SLOT_ROOT' && grep -q '^t 1: sh (pid' '$T/status3'"

# 6. CI에서는 자리 없이 실행한다.
CI=true "$SLOT" ci 1 -- true
check "CI에서는 자리를 만들지 않는다" "[ ! -d '$AGENT_SLOT_ROOT/ci' ]"

# 7. 잘못된 인자는 거부한다.
"$SLOT" 'bad/kind' 1 -- true 2>/dev/null; r1=$?; "$SLOT" t 0 -- true 2>/dev/null; r2=$?; "$SLOT" t 1 true 2>/dev/null; r3=$?
check "잘못된 종류·상한·형식은 거부한다" "[ $r1 = 2 ] && [ $r2 = 2 ] && [ $r3 = 2 ]"

# 8. 자리 폴더는 현재 사용자 소유의 700 디렉터리여야 한다. 심볼릭 링크면 거부하고 링크 대상을 건드리지 않는다.
check "자리 폴더 권한을 700으로 맞춘다" "[ \"\$(stat -f %Lp '$AGENT_SLOT_ROOT')\" = 700 ] && [ \"\$(stat -f %Lp '$AGENT_SLOT_ROOT/t')\" = 700 ]"
mkdir "$T/elsewhere"; chmod 755 "$T/elsewhere"; ln -s "$T/elsewhere" "$T/linkroot"
AGENT_SLOT_ROOT="$T/linkroot" "$SLOT" t 1 -- true 2>/dev/null; rl=$?
AGENT_SLOT_ROOT="$T/linkroot" "$SLOT" status >/dev/null 2>&1; rs=$?
check "자리 폴더가 심볼릭 링크면 거부하고 링크 대상에 아무것도 만들지 않는다" "[ $rl != 0 ] && [ $rs != 0 ] && [ -z \"\$(ls -A '$T/elsewhere')\" ]"

AGENT_SLOT_ROOT="$T/linkroot/" "$SLOT" t 1 -- true 2>/dev/null; rt=$?
check "끝에 /가 붙은 링크 자리 폴더도 거부하고 대상의 권한을 바꾸지 않는다" "[ $rt != 0 ] && [ -z \"\$(ls -A '$T/elsewhere')\" ] && [ \"\$(stat -f %Lp '$T/elsewhere')\" = 755 ]"
(cd "$T" && AGENT_SLOT_ROOT=relslots "$SLOT" t 1 -- true); rr=$?
check "한 단계 상대 경로 자리 폴더도 동작한다" "[ $rr = 0 ] && [ -d '$T/relslots/t' ]"

if [ "$fails" -ne 0 ]; then echo "$fails failed"; exit 1; fi
echo "all passed"
