"""공통 가림 표에서 기준 대비 가림·안내가 줄지 않았는지 픽셀 위치로 비교한다(표준 라이브러리만).

사용: python3 check_mask_growth.py BASE.json HEAD.json [--allow 허용목록 --app ios|android]
두 파일은 공통 가림 시험이 `MASK_COVERAGE_OUT`에 쓴 결과다.
{사례: {"boxes": [[x0, y0, x1, y1], ...], "pixels": ["0110…", ...], "reasons": [안내]}}
`pixels`는 줄 상자마다 상자 안 픽셀(행 우선)이 덮였으면 "1"이다.
기준의 사례·줄 상자·안내가 HEAD에 없거나, 상자 좌표가 다르거나, 기준에서 덮인 픽셀이 HEAD에서 덮이지 않으면 실패한다.
기록이 스스로 맞지 않아도(상자와 픽셀 문자열 수가 다르거나 픽셀 문자열 길이가 상자 넓이와 다름) 실패한다.
허용 목록을 주면 그 앱의 감소(`<앱> <사례> 줄 <번호>`)·안내 소실(`<앱> <사례> 안내 <이유>`)이 목록과 정확히 같아야 통과한다.
목록 밖의 감소도, 목록에 있는데 일어나지 않은 감소도 실패다. `#` 뒤와 빈 줄은 무시한다.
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
    """(문제 목록, 덮인 픽셀이 는 줄 상자 수). 문제는 (허용 목록 키, 설명)이다. 키는 감소면 `<사례> 줄 <번호>`,
    안내 소실이면 `<사례> 안내 <이유>`이고, 허용할 수 없는 문제(사례·상자 누락, 기록 손상)는 None이다."""
    problems = []
    grown = 0
    if not base:
        problems.append((None, "기준 결과가 비어 있다"))
    for case, before in sorted(base.items()):
        after = head.get(case)
        if after is None:
            problems.append((None, f"{case}: HEAD에 사례가 없다"))
            continue
        damaged = [f"{case} 기준 {issue}" for issue in broken(before)] + [
            f"{case} HEAD {issue}" for issue in broken(after)
        ]
        if damaged:
            problems += [(None, item) for item in damaged]
            continue
        old_boxes, new_boxes = before["boxes"], after.get("boxes", [])
        old_pixels, new_pixels = before["pixels"], after.get("pixels", [])
        for line, (box, old) in enumerate(zip(old_boxes, old_pixels)):
            if line >= len(new_boxes) or line >= len(new_pixels):
                problems.append((None, f"{case} 줄 {line}: HEAD에 줄 상자가 없다"))
                continue
            if new_boxes[line] != box or len(new_pixels[line]) != len(old):
                problems.append((None, f"{case} 줄 {line}: 상자가 다르다 {box} → {new_boxes[line]}"))
                continue
            new = new_pixels[line]
            lost = sum(1 for a, b in zip(old, new) if a == "1" and b != "1")
            if lost:
                problems.append((f"{case} 줄 {line}", f"{case} 줄 {line}: 기준에서 덮인 픽셀 {lost}개가 드러난다"))
            elif any(a != "1" and b == "1" for a, b in zip(old, new)):
                grown += 1
        missing = sorted(set(before["reasons"]) - set(after.get("reasons", [])))
        problems += [(f"{case} 안내 {reason}", f"{case}: 안내가 사라진다 {reason}") for reason in missing]
    return problems, grown


def allowed(lines, app):
    """허용 목록 글줄에서 그 앱의 키."""
    keys = set()
    for raw in lines:
        entry = raw.split("#", 1)[0].strip()
        if entry:
            name, _, key = entry.partition(" ")
            if name == app:
                keys.add(key.strip())
    return keys


def judge(problems, allow):
    """(허용 목록 밖의 문제 설명, 허용 목록에 있는데 일어나지 않은 키). allow가 None이면 모든 문제가 실패다."""
    if allow is None:
        return [message for _, message in problems], []
    seen = {key for key, _ in problems}
    return [message for key, message in problems if key is None or key not in allow], sorted(allow - seen)


def main(argv):
    args = argv[1:]
    allow = None
    if "--allow" in args:
        index = args.index("--allow")
        path, app = args[index + 1], args[args.index("--app") + 1]
        allow = allowed(open(path, encoding="utf-8").read().splitlines(), app)
        args = args[:index]
    base, head = (json.load(open(path, encoding="utf-8")) for path in args[:2])
    problems, grown = compare(base, head)
    failures, unseen = judge(problems, allow)
    boxes = sum(len(v["boxes"]) for v in base.values())
    print(f"사례 {len(base)}개, 줄 상자 {boxes}개: 문제 {len(failures) + len(unseen)}, 허용한 감소 {len(problems) - len(failures)}, 가림이 는 줄 상자 {grown}")
    for item in failures:
        print("  " + item)
    for key in unseen:
        print(f"  허용 목록에 있는데 일어나지 않았다: {key}")
    return 1 if failures or unseen else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
