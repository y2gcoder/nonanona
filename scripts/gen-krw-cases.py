#!/usr/bin/env python3
"""원화 환산 차분 사례 파일(apps/fixtures/settlement/krw-generated.json)을 만든다. 표준 라이브러리만 쓴다.

사용(저장소 루트): python3 -I scripts/gen-krw-cases.py [--check]

고정 시드로 엔 금액·환전 원가·고시값을 무작위로 고르고, 기대 원화를 Python 정수 연산(양수 .5는 올림, ADR-0008)으로
계산한다. SQL(private.acq_krw·private.fx_krw, scripts/settlement-props.py), Kotlin(SharePlan.acquisitionKrw·referenceKrw),
Swift(SharePlan.acquisitionKRW·referenceKRW)가 같은 파일을 읽어 같은 값을 내는지 본다. --check는 파일이 이 생성기의
출력과 같은지만 본다(다르면 1로 끝남).
"""

import json
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "apps" / "fixtures" / "settlement" / "krw-generated.json"
SEED = 190
COUNT = 200  # 종류마다

# 앱이 받는 입력 범위(SharePlan과 같다). 기대 원화가 [1, MAX_KRW)를 벗어나는 사례는 만들지 않는다.
MAX_AMOUNT = 100_000_000
MAX_PAID = 10_000_000_000
MAX_FOREIGN = 1_000_000_000
MAX_KRW = 100_000_000_000


def half_up(n, d):
    """floor(n/d + 1/2), n ≥ 0, d > 0."""
    return (2 * n + d) // (2 * d)


def log_uniform(rng, lo, hi):
    """[lo, hi) 정수를 자릿수가 고르게 나오도록 고른다."""
    while True:
        digits = rng.randint(len(str(lo)), len(str(hi - 1)))
        v = rng.randint(10 ** (digits - 1), 10 ** digits - 1)
        if lo <= v < hi:
            return v


def acquisition(rng, tie):
    while True:
        amount = log_uniform(rng, 1, MAX_AMOUNT)
        if tie:
            # 받은 엔 2k, 쓴 원화 k, 엔 홀수 → 엔 × k ÷ 2k = 엔/2, 정확히 .5.
            k = log_uniform(rng, 1, MAX_FOREIGN // 2)
            amount |= 1
            paid, foreign = k, 2 * k
        else:
            foreign = log_uniform(rng, 1, MAX_FOREIGN)
            paid = log_uniform(rng, 1, MAX_PAID)
        if amount >= MAX_AMOUNT or paid >= MAX_PAID:
            continue
        krw = half_up(amount * paid, foreign)
        if 1 <= krw < MAX_KRW:
            return {"amount_minor": amount, "krw_paid": paid, "foreign_minor": foreign, "krw": krw}


def rate_text(whole, fraction, places):
    return str(whole) if places == 0 else f"{whole}.{fraction:04d}"[: len(str(whole)) + 1 + places]


def reference(rng, tie):
    while True:
        amount = log_uniform(rng, 1, MAX_AMOUNT)
        unit = rng.choice([100, 100, 100, 1])
        if tie:
            # 단위 100, 고시값 100X+50, 엔 홀수 → 엔 × X + 엔/2, 정확히 .5.
            unit, whole, fraction, places = 100, 100 * rng.randint(0, 9_998) + 50, 0, rng.choice([0, 2, 4])
            amount |= 1
        else:
            whole = log_uniform(rng, 1, 1_000_000) if rng.random() < 0.9 else 0
            places = rng.randint(0, 4)
            fraction = rng.randint(0, 9_999) // 10 ** (4 - places) * 10 ** (4 - places) if places else 0
        if amount >= MAX_AMOUNT:
            continue
        text = rate_text(whole, fraction, places)
        scaled = whole * 10_000 + fraction
        if scaled <= 0:
            continue
        krw = half_up(amount * scaled, unit * 10_000)
        if 1 <= krw < MAX_KRW:
            return {"amount_minor": amount, "rate": text, "quote_unit": unit, "krw": krw}


def generate():
    rng = random.Random(SEED)
    return {
        "_comment": "원화 환산 차분 사례(가상 값, scripts/gen-krw-cases.py가 고정 시드로 만든다. 손으로 고치지 않는다). "
                    "krw는 Python 정수 연산 기준값(정확한 분수 뒤 원 단위 반올림, 양수 .5는 올림, ADR-0008)이다. "
                    "약 1/5은 정확히 .5인 사례다. SQL private.acq_krw·fx_krw, Kotlin·Swift SharePlan이 모두 같은 값을 내야 한다.",
        "seed": SEED,
        "acquisition": [acquisition(rng, i % 5 == 0) for i in range(COUNT)],
        "reference_rate": [reference(rng, i % 5 == 0) for i in range(COUNT)],
    }


def render(data):
    lines = ["{"]
    lines.append(f' "_comment": {json.dumps(data["_comment"], ensure_ascii=False)},')
    lines.append(f' "seed": {data["seed"]},')
    for key in ("acquisition", "reference_rate"):
        rows = [f"  {json.dumps(c, ensure_ascii=False)}" for c in data[key]]
        lines.append(f' "{key}": [')
        lines.append(",\n".join(rows))
        lines.append(" ]," if key == "acquisition" else " ]")
    lines.append("}")
    return "\n".join(lines) + "\n"


def main():
    text = render(generate())
    if "--check" in sys.argv[1:]:
        if OUT.read_text(encoding="utf-8") != text:
            sys.exit(f"{OUT.relative_to(ROOT)} differs from the generator output: run python3 -I scripts/gen-krw-cases.py")
        print(f"{OUT.relative_to(ROOT)} matches the generator (seed {SEED})")
        return
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)} (seed {SEED}, {COUNT} acquisition + {COUNT} reference cases)")


if __name__ == "__main__":
    main()
