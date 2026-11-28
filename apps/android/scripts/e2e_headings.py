"""실행 중인 Android 에뮬레이터에서 섹션 제목의 접근성 속성을 검사한다."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adbui as u  # noqa: E402

u.adb("install", "-r", "app/build/outputs/apk/debug/app-debug.apk")
u.adb("install", "-r", "app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk")
result = u.sh("am instrument -w app.nonanona.test/app.nonanona.SectionHeadingsInstrumentation")
print(result, end="")
if "PASS section headings\n" not in result:
    sys.exit(1)
