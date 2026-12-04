#!/usr/bin/env python3
"""실행 중인 에뮬레이터에서 PDF 가져오기를 실제 PdfRenderer·ML Kit으로 확인한다(PdfImportInstrumentation).

가상 PDF와 스캔 페이지의 원본 사진을 앱 전용 폴더에 넣고 계측을 돌린다. `--sweep 100,150,200`을 주면 해상도마다
페이지를 그려 OCR 제안을 정답·원본 사진과 비교한 결과를 증거 폴더의 pdf-sweep.jsonl에 남긴다.
사용: python3 -I apps/android/scripts/pdf_check.py [--sweep DPI,…] [증거 폴더]   (assembleDebug·assembleDebugAndroidTest 뒤)
"""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adbui as u  # noqa: E402

PKG = "app.nonanona"
APP = Path(__file__).resolve().parents[1]
FIXTURES = APP.parent / "fixtures"
FILES = [FIXTURES / "pdf" / n for n in ("scanned-receipts.pdf", "text-receipts.pdf", "encrypted.pdf", "broken.pdf", "ground-truth.json")]
FILES += [FIXTURES / "receipts" / f"receipt-r0{i}.png" for i in (1, 2)] + [FIXTURES / "korean" / f"input-k0{i}.png" for i in (2, 3)]


def main():
    args = sys.argv[1:]
    sweep = ""
    if args[:1] == ["--sweep"]:
        sweep, args = args[1], args[2:]
    out = Path(args[0]) if args else Path("build/pdf-check")
    out.mkdir(parents=True, exist_ok=True)
    u.adb("install", "-r", str(APP / "app/build/outputs/apk/debug/app-debug.apk"))
    u.adb("install", "-r", str(APP / "app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"))
    u.sh(f"run-as {PKG} sh -c 'rm -rf files/pdf-fixtures && mkdir -p files/pdf-fixtures'")
    for f in FILES:
        u.adb("push", str(f), f"/data/local/tmp/{f.name}")
        u.sh(f"run-as {PKG} cp /data/local/tmp/{f.name} files/pdf-fixtures/{f.name}")
        u.sh(f"rm /data/local/tmp/{f.name}")
    extra = f"-e sweep {sweep} " if sweep else ""
    result = u.sh(f"am instrument -w {extra}{PKG}.test/{PKG}.PdfImportInstrumentation")
    u.sh(f"run-as {PKG} rm -rf files/pdf-fixtures")
    (out / "pdf-check.log").write_text(result, encoding="utf-8")
    rows = [json.loads(line.split(" ", 1)[1]) | {"kind": line.split(" ", 1)[0]} for line in result.splitlines() if line.startswith(("SWEEP ", "PHOTO "))]
    if rows:
        (out / "pdf-sweep.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    print("\n".join(line for line in result.splitlines() if not line.startswith(("SWEEP ", "PHOTO "))))
    if "PASS pdf import\n" not in result:
        sys.exit(1)


if __name__ == "__main__":
    main()
