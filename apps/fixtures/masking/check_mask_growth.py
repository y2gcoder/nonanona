"""공통 가림 표에서 기준 대비 가림·안내가 줄지 않았는지 픽셀 위치로 비교한다(표준 라이브러리만).

사용: python3 check_mask_growth.py BASE.json HEAD.json
두 파일은 공통 가림 시험이 `MASK_COVERAGE_OUT`에 쓴 결과다.
{사례: {"boxes": [[x0, y0, x1, y1], ...], "pixels": ["0110…", ...], "reasons": [안내]}}
`pixels`는 줄 상자마다 상자 안 픽셀(행 우선)이 덮였으면 "1"이다.
기준의 사례·줄 상자·안내가 HEAD에 없거나, 상자 좌표가 다르거나, 기준에서 덮인 픽셀이 HEAD에서 덮이지 않으면 실패한다.
기록이 스스로 맞지 않아도(상자와 픽셀 문자열 수가 다르거나 픽셀 문자열 길이가 상자 넓이와 다름) 실패한다.
"""
import json
import sys


def broken(record):
    """기록이 스스로 맞지 않는 곳(상자와 픽셀 문자열 수, 픽셀 문자열 길이와 상자 넓이, 0·1 밖 글자)."""
    boxes, pixels = record.get("boxes"), record.get("pixels")
    if not isinstance(boxes, list) or not isinstance(pixels, list) or "reasons" not in record:
        return ["boxes·pixels·reasons가 없다"]
    if len(boxes) != len(pixels):
        return [f"상자 {len(boxes)}개와 픽셀 문자열 {len(pixels)}개가 다르다"]
    issues = []
    for line, (box, bits) in enumerate(zip(boxes, pixels)):
        area = max(0, box[2] - box[0]) * max(0, box[3] - box[1])
        if len(bits) != area or set(bits) - {"0", "1"}:
            issues.append(f"줄 {line}: 픽셀 문자열 {len(bits)}자, 상자 넓이 {area}")
    return issues


def compare(base, head):
    """(문제 목록, 덮인 픽셀이 는 줄 상자 수)."""
    problems = []
    grown = 0
    if not base:
        problems.append("기준 결과가 비어 있다")
    for case, before in sorted(base.items()):
        after = head.get(case)
        if after is None:
            problems.append(f"{case}: HEAD에 사례가 없다")
            continue
        damaged = [f"{case} 기준 {issue}" for issue in broken(before)] + [
            f"{case} HEAD {issue}" for issue in broken(after)
        ]
        if damaged:
            problems += damaged
            continue
        old_boxes, new_boxes = before["boxes"], after.get("boxes", [])
        old_pixels, new_pixels = before["pixels"], after.get("pixels", [])
        for line, (box, old) in enumerate(zip(old_boxes, old_pixels)):
            if line >= len(new_boxes) or line >= len(new_pixels):
                problems.append(f"{case} 줄 {line}: HEAD에 줄 상자가 없다")
                continue
            if new_boxes[line] != box or len(new_pixels[line]) != len(old):
                problems.append(f"{case} 줄 {line}: 상자가 다르다 {box} → {new_boxes[line]}")
                continue
            new = new_pixels[line]
            lost = sum(1 for a, b in zip(old, new) if a == "1" and b != "1")
            if lost:
                problems.append(f"{case} 줄 {line}: 기준에서 덮인 픽셀 {lost}개가 드러난다")
            elif any(a != "1" and b == "1" for a, b in zip(old, new)):
                grown += 1
        missing = sorted(set(before["reasons"]) - set(after.get("reasons", [])))
        if missing:
            problems.append(f"{case}: 안내가 사라진다 {', '.join(missing)}")
    return problems, grown


def main(argv):
    base, head = (json.load(open(path, encoding="utf-8")) for path in argv[1:3])
    problems, grown = compare(base, head)
    boxes = sum(len(v["boxes"]) for v in base.values())
    print(f"사례 {len(base)}개, 줄 상자 {boxes}개: 문제 {len(problems)}, 가림이 는 줄 상자 {grown}")
    for item in problems:
        print("  " + item)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
