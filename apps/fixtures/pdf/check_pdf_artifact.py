#!/usr/bin/env python3
"""PDF 쪽에서 만든 가림 사본(PNG)을 쪽 원본 이미지·정답과 비교한다. Python 표준 라이브러리만 쓴다(E2E 호스트 검사용).

사용: python3 -I apps/fixtures/pdf/check_pdf_artifact.py <쪽 ref> <기기에서 꺼낸 쪽 원본 PNG> <기기에서 꺼낸 가림 사본>
정답(ground-truth.json)의 상자는 페이지 비율이라 렌더 해상도와 상관없이 쓴다. 다음을 확인해 JSON 한 줄로 낸다.
- 두 파일이 PNG이고 사본의 청크가 그리기에 필요한 것뿐인지, 어느 쪽에도 PDF 바이트·글자 층·문서 정보 표지가 없는지
- 민감 상자 안 글자 픽셀이 모두 검정인지, 보호 상자(금액·날짜) 안 글자 픽셀이 그대로 남았는지
"""
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from check_artifact import ALLOWED, chunks, decode  # noqa: E402

MARKERS = [b"%PDF", b"SYNTHETIC-PDF-TEXT-LAYER", b"SYNTHETIC-PDF-METADATA"]


def ink_pixels(src, w, h, box):
    left, top, right, bottom = box
    for y in range(int(top * h), min(h, int(bottom * h) + 1)):
        for x in range(int(left * w), min(w, int(right * w) + 1)):
            if all(v < 128 for v in src(x, y)):
                yield x, y


def main():
    ref, original, artifact = sys.argv[1], Path(sys.argv[2]).read_bytes(), Path(sys.argv[3]).read_bytes()
    truth = next(p for pages in json.loads((HERE / "ground-truth.json").read_text()).values() for p in pages if p["ref"] == ref)
    names = [n for n, _ in chunks(artifact)]
    ow, oh, src = decode(original)
    aw, ah, art = decode(artifact)
    sensitive = black = 0
    for s in truth["sensitive"]:
        for x, y in ink_pixels(src, ow, oh, s["box"]):
            sensitive += 1
            black += art(x, y) == (0, 0, 0)
    protected = kept = 0
    for s in truth["protected"]:
        for x, y in ink_pixels(src, ow, oh, s["box"]):
            protected += 1
            kept += art(x, y) == src(x, y)
    result = {
        "ref": ref,
        "size": [aw, ah],
        "size_matches": (ow, oh) == (aw, ah),
        "chunks": names,
        "only_allowed_chunks": set(names) <= ALLOWED,
        "markers_in_original": [m.decode() for m in MARKERS if m in original],
        "markers_in_artifact": [m.decode() for m in MARKERS if m in artifact],
        "sensitive_ink_pixels": sensitive,
        "sensitive_ink_pixels_black": black,
        "protected_ink_pixels": protected,
        "protected_ink_pixels_kept": kept,
    }
    result["pass"] = (
        original != artifact and result["size_matches"] and result["only_allowed_chunks"]
        and not result["markers_in_original"] and not result["markers_in_artifact"]
        and sensitive > 0 and black == sensitive and (protected == 0 or kept >= 0.95 * protected)
    )
    print(json.dumps(result, ensure_ascii=False))
    sys.exit(0 if result["pass"] else 1)


if __name__ == "__main__":
    main()
