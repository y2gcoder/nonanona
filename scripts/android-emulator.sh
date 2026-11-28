#!/bin/bash
# Android 에뮬레이터를 에뮬레이터 자리(scripts/slot.sh emulator 2)를 잡은 채 띄운다. 에뮬레이터가 꺼지면 자리를 푼다.
#   mise run android:emulator <AVD 이름> [emulator 옵션…]   예: mise run android:emulator Nonanona_Fold -no-window
# 포그라운드로 돈다. 다른 일을 하려면 백그라운드로 띄우고, 끝나면 adb -s <serial> emu kill로 끈다.
set -eu
[ $# -ge 1 ] || { echo "사용법: $0 <AVD 이름> [emulator 옵션…]" >&2; exit 2; }
avd="$1"; shift
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
emu="$sdk/emulator/emulator"
[ -x "$emu" ] || { echo "에뮬레이터를 찾지 못했다: $emu (ANDROID_HOME 확인)" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
exec "$here/slot.sh" emulator 2 -- "$emu" -avd "$avd" "$@"
