#!/bin/sh
# 무거운 작업의 동시 실행 자리. 동작과 사용법은 scripts/slot.py 맨 위 설명을 본다.
exec python3 -I "$(dirname "$0")/slot.py" "$@"
