"""공통 가림 표에서 기준 대비 가림·안내가 줄지 않았는지 픽셀 위치로 비교한다(표준 라이브러리만).

사용: python3 check_mask_growth.py BASE.json HEAD.json [--fixtures 공통시험표] [--allow 허용목록 --app ios|android]
두 파일은 공통 가림 시험이 `MASK_COVERAGE_OUT`에 쓴 결과다.
{사례: {"boxes": [[x0, y0, x1, y1], ...], "pixels": ["0110…", ...], "reasons": [안내]}}
`pixels`는 줄 상자마다 상자 안 픽셀(행 우선)이 덮였으면 "1"이다.
기준의 사례·줄 상자·안내가 HEAD에 없거나, 상자 좌표가 다르거나, 기준에서 덮인 픽셀이 HEAD에서 덮이지 않으면 실패한다.
--fixtures를 주면 두 결과 모두 시험표의 전체 사례와 사례별 줄 상자 수가 맞아야 한다.
상자와 픽셀 문자열 수가 다르거나 픽셀 문자열 길이가 상자 넓이와 달라도 실패한다.
허용 목록을 주면 그 앱의 감소(`<앱> <사례> 줄 <번호>`)·안내 소실(`<앱> <사례> 안내 <이유>`)이 목록과 정확히 같아야 통과한다.
목록 밖의 감소도, 목록에 있는데 일어나지 않은 감소도 실패다. `#` 뒤와 빈 줄은 무시한다.
"""
import argparse
import json
import sys


def broken(record, expected_count):
    if not isinstance(record, dict):
        return ["사례 기록이 객체가 아니다"]
    boxes, pixels, reasons = record.get("boxes"), record.get("pixels"), record.get("reasons")
    if not isinstance(boxes, list) or not isinstance(pixels, list):
        return ["boxes와 pixels는 배열이어야 한다"]
    if not isinstance(reasons, list) or any(not isinstance(reason, str) for reason in reasons):
        return ["reasons는 문자열 배열이어야 한다"]
    if len(boxes) != len(pixels):
        return [f"상자 {len(boxes)}개와 픽셀 문자열 {len(pixels)}개가 다르다"]
    if expected_count is not None and len(boxes) != expected_count:
        return [f"시험표의 줄 상자 {expected_count}개 중 {len(boxes)}개를 기록했다"]
    issues = []
    for line, (box, bits) in enumerate(zip(boxes, pixels)):
        if not isinstance(box, list) or len(box) != 4 or any(type(coord) is not int for coord in box):
            issues.append(f"줄 {line}: 상자는 정수 좌표 4개여야 한다")
            continue
        x0, y0, x1, y1 = box
        if x0 > x1 or y0 > y1:
            issues.append(f"줄 {line}: 상자의 끝 좌표가 시작 좌표보다 작다")
            continue
        if not isinstance(bits, str):
            issues.append(f"줄 {line}: pixels 항목이 문자열이 아니다")
            continue
        area = (x1 - x0) * (y1 - y0)
        if len(bits) != area or set(bits) - {"0", "1"}:
            issues.append(f"줄 {line}: 픽셀 문자열은 상자 넓이 {area}와 같은 길이의 0·1이어야 한다")
    return issues


def compare(base, head, expected_boxes=None):
    """(문제 목록, 덮인 픽셀이 는 줄 상자 수). 문제는 (허용 목록 키, 설명)이다. 키는 감소면 `<사례> 줄 <번호>`,
    안내 소실이면 `<사례> 안내 <이유>`이고, 허용할 수 없는 문제(사례·상자 누락, 기록 손상)는 None이다."""
    reports = (("기준", base), ("HEAD", head))
    problems = [(None, f"{label} 결과가 사례 객체가 아니다") for label, report in reports if not isinstance(report, dict)]
    if problems:
        return problems, 0
    if not base and expected_boxes is None:
        return [(None, "기준 결과가 비어 있다")], 0

    grown = 0
    cases = base.keys() if expected_boxes is None else expected_boxes.keys()
    if expected_boxes is not None:
        for label, report in reports:
            problems.extend((None, f"{case}: {label}에 시험표 밖 사례가 있다") for case in sorted(report.keys() - cases))
    for case in sorted(cases):
        expected_count = None if expected_boxes is None else expected_boxes[case]
        damaged = []
        for label, report in reports:
            if case not in report:
                damaged.append(f"{case}: {label}에 사례가 없다")
            else:
                damaged.extend(f"{case} {label} {issue}" for issue in broken(report[case], expected_count))
        if damaged:
            problems.extend((None, item) for item in damaged)
            continue

        before, after = base[case], head[case]
        old_boxes, new_boxes = before["boxes"], after["boxes"]
        old_pixels, new_pixels = before["pixels"], after["pixels"]
        if not old_boxes and new_boxes:
            problems.append((None, f"{case}: 기준에 줄 상자가 없다"))
            continue
        for line, (box, old) in enumerate(zip(old_boxes, old_pixels)):
            if line >= len(new_boxes):
                problems.append((None, f"{case} 줄 {line}: HEAD에 줄 상자가 없다"))
                continue
            if new_boxes[line] != box:
                problems.append((None, f"{case} 줄 {line}: 상자가 다르다 {box} → {new_boxes[line]}"))
                continue
            new = new_pixels[line]
            lost = sum(1 for a, b in zip(old, new) if a == "1" and b != "1")
            if lost:
                problems.append((f"{case} 줄 {line}", f"{case} 줄 {line}: 기준에서 덮인 픽셀 {lost}개가 드러난다"))
            elif any(a != "1" and b == "1" for a, b in zip(old, new)):
                grown += 1
        missing = sorted(set(before["reasons"]) - set(after["reasons"]))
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


def fixture_box_counts(fixture):
    if not isinstance(fixture, dict) or not isinstance(fixture.get("header"), list):
        raise ValueError("공통 시험표의 header가 배열이어야 한다")
    cases = fixture.get("cases")
    if not isinstance(cases, list) or not cases:
        raise ValueError("공통 시험표의 cases가 비어 있거나 배열이 아니다")
    counts = {}
    for case in cases:
        if not isinstance(case, dict) or not isinstance(case.get("id"), str) or not case["id"]:
            raise ValueError("공통 시험표의 사례에 id가 없다")
        name = case["id"]
        if name in counts or not isinstance(case.get("lines"), list):
            raise ValueError(f"{name}: 공통 시험표의 id가 중복되었거나 lines가 배열이 아니다")
        counts[name] = len(fixture["header"]) + len(case["lines"])
    return counts


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("base")
    parser.add_argument("head")
    parser.add_argument("--fixtures", help="사례와 줄 상자 수를 확인할 공통 시험표")
    parser.add_argument("--allow")
    parser.add_argument("--app")
    args = parser.parse_args(argv[1:])
    if args.allow and not args.app:
        parser.error("--allow를 쓰려면 --app을 지정해야 한다")

    def read_json(path):
        with open(path, encoding="utf-8") as file:
            return json.load(file)

    allow = None
    try:
        if args.allow:
            with open(args.allow, encoding="utf-8") as file:
                allow = allowed(file, args.app)
        base, head = read_json(args.base), read_json(args.head)
        expected_boxes = fixture_box_counts(read_json(args.fixtures)) if args.fixtures else None
    except (OSError, ValueError) as error:
        parser.error(str(error))

    problems, grown = compare(base, head, expected_boxes)
    failures, unseen = judge(problems, allow)
    boxes = 0
    if isinstance(base, dict):
        for record in base.values():
            if isinstance(record, dict) and isinstance(record.get("boxes"), list):
                boxes += len(record["boxes"])
    cases = len(base) if isinstance(base, dict) else 0
    print(f"사례 {cases}개, 줄 상자 {boxes}개: 문제 {len(failures) + len(unseen)}, 허용한 감소 {len(problems) - len(failures)}, 가림이 는 줄 상자 {grown}")
    for item in failures:
        print("  " + item)
    for key in unseen:
        print(f"  허용 목록에 있는데 일어나지 않았다: {key}")
    return 1 if failures or unseen else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
