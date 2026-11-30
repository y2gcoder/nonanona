"""공통 가림 표에서 기준 대비 가림이 줄지 않았는지 비교한다(표준 라이브러리만).

사용: python3 check_mask_growth.py BASE.json HEAD.json
두 파일은 공통 가림 시험이 `MASK_COVERAGE_OUT`에 쓴 결과다({사례: {"covered": [줄마다 덮인 픽셀 수], "reasons": [안내]}}).
줄 상자의 덮인 픽셀이 줄었거나 기준의 안내가 사라진 사례가 하나라도 있으면 실패한다.
"""
import json
import sys

base, head = (json.load(open(path, encoding="utf-8")) for path in sys.argv[1:3])
lost_pixels = []
lost_reasons = []
for case, before in sorted(base.items()):
    after = head.get(case)
    if after is None:
        continue
    for line, (old, new) in enumerate(zip(before["covered"], after["covered"])):
        if new < old:
            lost_pixels.append(f"{case} 줄 {line}: {old} → {new}")
    missing = sorted(set(before["reasons"]) - set(after["reasons"]))
    if missing:
        lost_reasons.append(f"{case}: {', '.join(missing)}")
compared = sum(1 for case in base if case in head)
boxes = sum(len(base[case]["covered"]) for case in base if case in head)
grown = sum(
    1
    for case in base
    if case in head
    for old, new in zip(base[case]["covered"], head[case]["covered"])
    if new > old
)
print(f"사례 {compared}개, 줄 상자 {boxes}개: 가림 감소 {len(lost_pixels)}, 안내 감소 {len(lost_reasons)}, 가림 증가 {grown}")
for item in lost_pixels + lost_reasons:
    print("  " + item)
sys.exit(1 if lost_pixels or lost_reasons else 0)
