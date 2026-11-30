#!/usr/bin/env python3
"""로컬 Supabase 모드 기기 E2E의 앱을 기기를 켜기 전에 만든다(표준 라이브러리만).

정산·엔화 기준환율·품목 E2E(e2e-settlement.py, e2e-fx.py, e2e-fx-correction.py, e2e-items.py)는 같은 Debug 빌드를 쓴다.
앱은 빌드할 때 local-backend.py가 쓴 설정 파일(가상 계정 비밀번호 포함)을 박아 넣는다.

  python3 -I scripts/e2e-prebuild.py <iOS 시뮬레이터 UDID> <산출물 폴더>

산출물 폴더에 iOS derivedData(dd/), Android APK(app-debug.apk), 빌드할 때의 설정 파일 해시(manifest.json)를 둔다.
시뮬레이터는 꺼져 있어도 된다. E2E를 E2E_PREBUILT=<산출물 폴더>로 실행하면 빌드하지 않고 이 산출물을 설치하고,
DB를 다시 만들 때 비밀번호를 바꾸지 않는다(reset --keep-accounts). E2E_PREBUILT가 없으면 E2E가 지금처럼 직접 빌드한다.
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps" / "ios"
ANDROID = ROOT / "apps" / "android"
APK = ANDROID / "app" / "build" / "outputs" / "apk" / "debug" / "app-debug.apk"
CONFIGS = [ANDROID / "local-backend.properties", IOS / "Config" / "Local.xcconfig"]
DIR = Path(os.environ["E2E_PREBUILT"]).resolve() if os.environ.get("E2E_PREBUILT") else None


def configs_sha256():
    missing = [p.name for p in CONFIGS if not p.exists()]
    if missing:
        sys.exit(f"app configs missing ({', '.join(missing)}): run mise run local:up first")
    return hashlib.sha256(b"".join(p.read_bytes() for p in CONFIGS)).hexdigest()


def build_ios(udid, dd, log_path):
    with open(log_path, "w") as f:
        subprocess.run(["xcodebuild", "build-for-testing", "-project", "Nonanona.xcodeproj", "-scheme", "Nonanona",
                        "-destination", f"platform=iOS Simulator,id={udid}", "-derivedDataPath", str(dd)],
                       cwd=IOS, stdout=f, stderr=subprocess.STDOUT, check=True)


def build_android(log_path):
    with open(log_path, "w") as f:
        subprocess.run([str(ROOT / "scripts" / "slot.sh"), "gradle-build", "2", "--", "./gradlew", ":app:assembleDebug"],
                       cwd=ANDROID, stdout=f, stderr=subprocess.STDOUT, check=True)


def reset_args():
    return ["reset", "--keep-accounts"] if DIR else ["reset"]


def derived_data(work):
    return DIR / "dd" if DIR else work / "dd"


def check_prebuilt():
    """reset 뒤에 부른다. 앱에 박힌 설정과 지금 설정이 다르면 로그인이 실패하므로 먼저 멈춘다."""
    manifest = DIR / "manifest.json"
    if not manifest.exists():
        sys.exit(f"E2E_PREBUILT has no manifest.json: run mise run e2e:prebuild -- <UDID> {DIR}")
    if json.loads(manifest.read_text())["configs_sha256"] != configs_sha256():
        sys.exit("app configs changed since e2e:prebuild (another local:reset?): build again")


def ios_build(udid, dd, work, log):
    if DIR:
        check_prebuilt()
        log(f"iOS prebuilt derivedData, no build: {dd}")
        return
    log("iOS build-for-testing (Debug, local backend mode)")
    build_ios(udid, dd, work / "ios-build.log")


def android_apk(work, log):
    if DIR:
        check_prebuilt()
        log(f"Android prebuilt APK, no Gradle: {DIR / 'app-debug.apk'}")
        return DIR / "app-debug.apk"
    log("Android assembleDebug (local backend mode)")
    build_android(work / "android-build.log")
    return APK


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    udid, out = sys.argv[1], Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    configs = configs_sha256()
    print("iOS build-for-testing (Debug, local backend mode)", flush=True)
    build_ios(udid, out / "dd", out / "ios-build.log")
    print("Android assembleDebug (local backend mode)", flush=True)
    build_android(out / "android-build.log")
    shutil.copy2(APK, out / "app-debug.apk")
    if configs != configs_sha256():
        sys.exit("app configs changed during the build (another local:reset?): build again")
    (out / "manifest.json").write_text(json.dumps({"configs_sha256": configs}) + "\n")
    print(f"prebuilt: {out} (run E2E with E2E_PREBUILT={out})", flush=True)


if __name__ == "__main__":
    main()
