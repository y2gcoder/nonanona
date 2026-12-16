"""Register shared local virtual devices and reset the dedicated iOS review device."""

import argparse
import json
import os
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys


@dataclass(frozen=True)
class Profile:
    name: str
    hardware: str
    runtime: str


ANDROID_IMAGE = "system-images;android-36;google_apis;arm64-v8a"
IOS_RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
IOS_HARDWARE = "com.apple.CoreSimulator.SimDeviceType."
PROFILES = {
    "android-phone": Profile("Nonanona_Phone", "pixel_9", ANDROID_IMAGE),
    "android-fold": Profile("Nonanona_Fold", "pixel_9_pro_fold", ANDROID_IMAGE),
    "ios-phone": Profile("Nonanona Phone", IOS_HARDWARE + "iPhone-18-Pro", IOS_RUNTIME),
    "ios-review": Profile("Nonanona Review E2E", IOS_HARDWARE + "iPhone-18-Pro-Max", IOS_RUNTIME),
    "ios-duo": Profile("Nonanona Duo", IOS_HARDWARE + "iPhone-Duo", IOS_RUNTIME + "-iPhone19-4"),
}


def run(*command, capture=False, **kwargs):
    return subprocess.run(
        command,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else sys.stderr,
        **kwargs,
    ).stdout


def android_config(manager, profile):
    listing = run(manager, "list", "avd", capture=True)
    named = re.split(r"(?m)^\s*Name: ([^\n]+)\n", listing)
    matches = [
        (name.strip(), details)
        for name, details in zip(named[1::2], named[2::2])
        if name.strip().casefold() == profile.name.casefold()
    ]
    if not matches:
        return None
    if len(matches) != 1 or matches[0][0] != profile.name:
        raise ValueError(f"{profile.name}: 같은 이름 또는 대소문자만 다른 AVD 이름이 이미 사용 중입니다.")
    path = re.search(r"(?m)^\s*Path: (.+)$", matches[0][1])
    if not path:
        raise ValueError(f"{profile.name}: AVD 등록에서 데이터 폴더를 찾지 못했습니다.")
    config = {}
    for line in (Path(path[1].strip()) / "config.ini").read_text().splitlines():
        key, delimiter, value = line.partition("=")
        if delimiter:
            config[key.strip()] = value.strip()
    return config


def register_android(profile):
    sdk = Path(
        os.environ.get("ANDROID_HOME")
        or os.environ.get("ANDROID_SDK_ROOT")
        or Path.home() / "Library/Android/sdk"
    )
    manager = sdk / "cmdline-tools/latest/bin/avdmanager"
    if not os.access(manager, os.X_OK):
        raise ValueError("Android SDK Command-line Tools (latest)를 설치하고 ANDROID_HOME을 확인하세요.")
    expected_image = (sdk / Path(*profile.runtime.split(";"))).resolve()
    config = android_config(manager, profile)
    if not (expected_image / "system.img").is_file():
        raise ValueError(f"Android SDK Manager에서 {profile.runtime} 이미지를 설치하세요.")
    if config is None:
        devices = run(manager, "list", "device", "-c", capture=True).splitlines()
        if profile.hardware not in devices:
            raise ValueError(f"AVD 하드웨어 {profile.hardware}를 찾지 못했습니다. Android SDK 도구를 확인하세요.")
        run(
            manager, "create", "avd", "-n", profile.name, "-k", profile.runtime,
            "-d", profile.hardware, input="no\n",
        )
        config = android_config(manager, profile)
        if config is None:
            raise ValueError(f"{profile.name}: avdmanager 실행 후 AVD 등록을 찾지 못했습니다.")
    image = (sdk / config.get("image.sysdir.1", "")).resolve()
    if config.get("hw.device.name") != profile.hardware or image != expected_image:
        raise ValueError(f"{profile.name}: 같은 이름의 AVD에 다른 하드웨어 또는 이미지가 등록돼 있습니다.")
    return profile.name


def simctl(*args, **kwargs):
    return run("xcrun", "simctl", *args, **kwargs)


def ios_device(inventory, profile):
    matches = [
        (runtime, device)
        for runtime, devices in inventory["devices"].items()
        for device in devices
        if device["name"] == profile.name
    ]
    if not matches:
        return None
    if len(matches) != 1:
        raise ValueError(f"{profile.name}: 같은 이름의 시뮬레이터가 여러 개 있습니다.")
    runtime, device = matches[0]
    if (
        runtime != profile.runtime
        or device.get("deviceTypeIdentifier") != profile.hardware
        or not device["isAvailable"]
    ):
        raise ValueError(f"{profile.name}: 같은 이름의 시뮬레이터가 지정된 하드웨어·런타임에서 사용 가능하지 않습니다.")
    return device


def register_ios(profile):
    inventory = json.loads(simctl("list", "-j", capture=True))
    device = ios_device(inventory, profile)
    if device is not None:
        return device["udid"]
    if not any(
        runtime["identifier"] == profile.runtime and runtime["isAvailable"]
        for runtime in inventory["runtimes"]
    ):
        runtime_name = profile.runtime.removeprefix("com.apple.CoreSimulator.SimRuntime.")
        raise ValueError(f"Xcode Settings → Components에서 {runtime_name} 시뮬레이터 런타임을 확인하세요.")
    if not any(hardware["identifier"] == profile.hardware for hardware in inventory["devicetypes"]):
        hardware_name = profile.hardware.removeprefix(IOS_HARDWARE)
        raise ValueError(f"Xcode에서 시뮬레이터 하드웨어 {hardware_name}을 찾지 못했습니다. 선택한 Xcode를 확인하세요.")
    return simctl("create", profile.name, profile.hardware, profile.runtime, capture=True).strip()


def reset_review(udid):
    if not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", udid):
        raise ValueError("검토용 시뮬레이터의 UDID를 직접 지정하세요.")
    profile = PROFILES["ios-review"]
    inventory = json.loads(simctl("list", "devices", "-j", capture=True))
    device = ios_device(inventory, profile)
    if device is None or device["udid"].upper() != udid.upper():
        raise ValueError(f"{profile.name} 전용 시뮬레이터의 UDID만 사용할 수 있습니다.")
    if device["state"] != "Shutdown":
        raise ValueError(f"{profile.name} 시뮬레이터를 종료한 뒤 다시 실행하세요.")
    udid = device["udid"]
    simctl("erase", udid)
    simctl("boot", udid)
    simctl("bootstatus", udid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="action", required=True)
    subparsers.add_parser("register").add_argument("profile", choices=PROFILES)
    subparsers.add_parser("review-reset").add_argument("udid")
    args = parser.parse_args()
    try:
        if args.action == "review-reset":
            reset_review(args.udid)
        else:
            register = register_android if args.profile.startswith("android-") else register_ios
            print(register(PROFILES[args.profile]))
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        parser.exit(1, f"mobile-device: {error}\n")


if __name__ == "__main__":
    main()
