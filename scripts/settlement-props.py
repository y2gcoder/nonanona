#!/usr/bin/env python3
"""정산 성질 시험과 원화 환산 차분 시험(SQL). 로컬 Supabase에 실제 HTTP로 요청한다. 표준 라이브러리만 쓴다.

사용(저장소 루트, local:up 또는 local:reset 뒤): python3 -I scripts/settlement-props.py [--seed S] [--rooms N]

1) 고정 시드로 무작위 가상 여행방 N개(구성원 2~6명, 직접 입력 원화 지출 1~8건: 공동·개인·보류·확인 필요)를 만들고
   preview_settlement 결과가 다음을 지키는지 본다.
   - balances의 net_krw 합이 0이고, 지출 입력만으로 따로 계산한 잔액과 같다.
   - transfers 수 ≤ (잔액이 0이 아닌 사람 수 − 1), 송금액은 모두 양수.
   - 사람마다 보낸 합 − 받은 합 = −net_krw, 한 사람이 보내기와 받기를 함께 하지 않는다.
   - 같은 지출을 다른 순서·created_at으로 넣은 쌍둥이 방의 balances·transfers가 같다.
2) apps/fixtures/settlement/krw-generated.json의 사례를 SQL private.acq_krw·private.fx_krw로 계산해 기준값과 비교한다.

실패하면 시드·방 번호·입력·서버 응답을 출력하고 1로 끝난다. 실행마다 새 가상 계정·여행방을 만들므로 DB를 지우지 않는다.
토큰·비밀번호·키는 출력하지 않는다.
"""

import argparse
import importlib.util
import json
import random
import secrets
import subprocess
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("local_backend", ROOT / "scripts" / "local-backend.py")
lb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lb)

KRW_CASES = ROOT / "apps" / "fixtures" / "settlement" / "krw-generated.json"
DB_CONTAINER = f"supabase_db_{lb.PROJECT_ID}"
POOL = 6
NAMES = ["가나", "다라", "마바", "사아", "자차", "카타"]
failures = []


def psql(sql):
    r = subprocess.run(["docker", "exec", "-i", DB_CONTAINER, "psql", "-U", "postgres", "-tAq", "-v", "ON_ERROR_STOP=1"],
                       input=sql, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr[-300:]
    return r.stdout.strip()


class Client:
    def __init__(self, env, name):
        email = f"props.{secrets.token_hex(4)}@example.com"
        password = secrets.token_urlsafe(24)
        lb.admin_create_user(env, email, name, password)
        st, raw = lb.http(env, "POST", "/auth/v1/token?grant_type=password", {"email": email, "password": password})
        assert st == 200, f"login failed for a synthetic account: HTTP {st}"
        body = json.loads(raw)
        self.env, self.token, self.uid = env, body["access_token"], body["user"]["id"]

    def rpc(self, name, **params):
        st, raw = lb.http(self.env, "POST", f"/rest/v1/rpc/{name}", params, token=self.token)
        assert st == 200, f"{name}: HTTP {st} {lb.code_of(raw)}"
        return json.loads(raw)


def random_room(rng):
    """구성원 자리(0 = 방장)와 지출 목록. 지출: 결제자·원화·몫(자리 → 원)·결정(include | hold | pending)."""
    size = rng.randint(2, POOL)
    seats = [0] + rng.sample(range(1, POOL), size - 1)
    expenses = []
    for _ in range(rng.randint(1, 8)):
        payer = rng.choice(seats)
        decision = rng.choices(["include", "hold", "pending"], weights=[8, 1, 1])[0]
        if rng.random() < 0.15:
            people = [payer]  # 개인 지출: 결제자 혼자 부담 → 제외
        else:
            people = rng.sample(seats, rng.randint(1, size))
        krw = rng.choice([rng.randint(len(people), 999), rng.randint(1_000, 300_000), rng.randint(300_000, 5_000_000)])
        krw = max(krw, len(people))
        cuts = sorted(rng.sample(range(1, krw), len(people) - 1)) if len(people) > 1 else []
        parts = [b - a for a, b in zip([0, *cuts], [*cuts, krw])]
        expenses.append({"payer": payer, "krw": krw, "shares": dict(zip(people, parts)), "decision": decision})
    return seats, expenses


def make_trip(users, seats):
    name = "가상 성질 시험 " + secrets.token_hex(3)
    members = ",".join(
        f"((select id from t), '{users[s].uid}'::uuid, '{'host' if s == 0 else 'member'}', '{NAMES[s]}', "
        f"now() - interval '{len(seats) - i} minutes')"
        for i, s in enumerate(seats))
    return psql(f"""with t as (insert into public.trips (name, host_id) values ('{name}', '{users[0].uid}') returning id),
        m as (insert into public.trip_members (trip_id, user_id, role, display_name, joined_at) values {members} returning trip_id)
        select (select id from t) from (select count(*) from m) x""")


def fill(trip, users, seats, expenses, order):
    host = users[0]
    for i in order:
        e = expenses[i]
        submitter = users[seats[(i * 7) % len(seats)]]
        made = submitter.rpc("submit_manual_expense", p_trip=trip, p_request_id=str(uuid.uuid4()),
                             p_expense_date=f"2026-11-{1 + i % 9:02d}", p_amount_minor=e["krw"], p_currency="KRW",
                             p_merchant=f"가상 지출 {i}")
        if e["decision"] == "pending":
            continue
        params = dict(p_expense=made["expense_id"], p_expected_version=1, p_request_id=str(uuid.uuid4()),
                      p_decision=e["decision"])
        if e["decision"] == "include":
            params.update(p_payer=users[e["payer"]].uid, p_krw_amount=e["krw"],
                          p_shares=[{"user_id": users[s].uid, "krw": k} for s, k in e["shares"].items()])
        else:
            params["p_hold_reason"] = "가상 보류"
        host.rpc("review_expense", **params)
    return host.rpc("preview_settlement", p_trip=trip)


def expected_net(users, seats, expenses):
    net = {users[s].uid: 0 for s in seats}
    for e in expenses:
        personal = list(e["shares"]) == [e["payer"]]
        if e["decision"] != "include" or personal:
            continue
        net[users[e["payer"]].uid] += e["krw"]
        for s, k in e["shares"].items():
            net[users[s].uid] -= k
    return net


def properties(preview, want_net):
    """어긴 성질 이름 목록."""
    broken = []
    net = {b["user_id"]: b["net_krw"] for b in preview["balances"]}
    transfers = preview["transfers"]
    if sum(net.values()) != 0:
        broken.append("net_krw sum is not 0")
    if net != want_net:
        broken.append("balances differ from an independent recomputation")
    nonzero = sum(1 for v in net.values() if v != 0)
    if len(transfers) > max(nonzero - 1, 0):
        broken.append(f"{len(transfers)} transfers > nonzero balances - 1 ({nonzero - 1})")
    if any(t["krw"] <= 0 for t in transfers):
        broken.append("a transfer is not positive")
    flow = {uid: 0 for uid in net}
    for t in transfers:
        flow[t["from"]] = flow.get(t["from"], 0) + t["krw"]
        flow[t["to"]] = flow.get(t["to"], 0) - t["krw"]
    if any(flow[uid] != -v for uid, v in net.items()) or set(flow) != set(net):
        broken.append("sent - received != -net_krw for someone")
    if {t["from"] for t in transfers} & {t["to"] for t in transfers}:
        broken.append("someone both sends and receives")
    return broken


def settlement_properties(env, seed, rooms):
    users = [Client(env, NAMES[i]) for i in range(POOL)]
    checked, broken_rooms = 0, 0
    for r in range(rooms):
        rng = random.Random(f"{seed}:{r}")
        seats, expenses = random_room(rng)
        order = list(range(len(expenses)))
        shuffled = order[:]
        rng.shuffle(shuffled)
        if shuffled == order:
            shuffled.reverse()
        first = fill(make_trip(users, seats), users, seats, expenses, order)
        twin = fill(make_trip(users, seats), users, seats, expenses, shuffled)
        broken = properties(first, expected_net(users, seats, expenses))
        if (first["balances"], first["transfers"]) != (twin["balances"], twin["transfers"]):
            broken.append("a twin room with the same expenses in another order differs")
        checked += 1
        if broken:
            broken_rooms += 1
            seat_of = {users[s].uid: s for s in seats}
            failures.append(f"settlement room {r}")
            print(f"FAIL seed={seed} room={r}: {broken}")
            print("  seats:", seats)
            print("  expenses (seat-keyed):", json.dumps(expenses, ensure_ascii=False))
            print("  insert order of the twin:", shuffled)
            for label, p in (("first", first), ("twin", twin)):
                print(f"  {label} balances:", [(seat_of[b["user_id"]], b["net_krw"]) for b in p["balances"]])
                print(f"  {label} transfers:", [(seat_of[t["from"]], seat_of[t["to"]], t["krw"]) for t in p["transfers"]])
    print(f"settlement properties: {checked - broken_rooms}/{checked} rooms (and their twins) passed, seed {seed}")


def krw_differential():
    cases = json.loads(KRW_CASES.read_text(encoding="utf-8"))
    for kind, fn, cols in (("acquisition", "acq_krw", ("amount_minor", "krw_paid", "foreign_minor")),
                           ("reference_rate", "fx_krw", ("amount_minor", "rate", "quote_unit"))):
        rows = cases[kind]
        values = ",".join(
            f"({i}, {c[cols[0]]}::bigint, '{c[cols[1]]}'::numeric, {c[cols[2]]})" if fn == "fx_krw"
            else f"({i}, {c[cols[0]]}::bigint, {c[cols[1]]}::bigint, {c[cols[2]]}::bigint)"
            for i, c in enumerate(rows))
        # json_agg는 NULL도 자리에 남긴다(string_agg는 버린다). 건수가 다르거나 NULL이면 실패다.
        got = json.loads(psql(f"select json_agg(private.{fn}(a, b, c) order by i) from (values {values}) v(i, a, b, c)"))
        problems = compare_krw(rows, got)
        print(f"krw differential {kind} (private.{fn}): {len(rows) - len(problems)}/{len(rows)} match")
        for p in problems[:10]:
            print(f"  FAIL {p}")
        if problems:
            failures.append(f"krw {kind}")


def compare_krw(rows, got):
    """사례와 SQL 결과를 비교해 문제 목록을 돌려준다. 결과 수가 다르면 그것부터 문제다(짧은 쪽에서 비교를 멈추지 않는다)."""
    if not isinstance(got, list) or len(got) != len(rows):
        return [f"SQL returned {len(got) if isinstance(got, list) else got!r} results for {len(rows)} cases"]
    return [f"{json.dumps(c)} sql={g}" for c, g in zip(rows, got, strict=True) if g is None or g != c["krw"]]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=190)
    ap.add_argument("--rooms", type=int, default=30)
    args = ap.parse_args()
    env = lb.status()
    krw_differential()
    settlement_properties(env, args.seed, args.rooms)
    if failures:
        sys.exit(f"FAILED: {failures} (seed {args.seed}; rerun with --seed {args.seed} to reproduce)")
    print("all properties held")


if __name__ == "__main__":
    main()
