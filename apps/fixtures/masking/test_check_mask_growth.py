"""check_mask_growth 비교기 자체 시험. 실행: python3 -m unittest discover -s apps/fixtures/masking -p 'test_*.py'"""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from check_mask_growth import allowed, compare, judge

BASE = {"case": {"boxes": [[0, 0, 2, 2], [4, 0, 6, 2]], "pixels": ["1100", "0000"], "reasons": ["unpairedLabel"]}}


def head(**change):
    case = {"boxes": [[0, 0, 2, 2], [4, 0, 6, 2]], "pixels": ["1100", "0000"], "reasons": ["unpairedLabel"]}
    case.update(change)
    return {"case": case}


class CompareTest(unittest.TestCase):
    def test_same_and_grown_pass(self):
        self.assertEqual(compare(BASE, head()), ([], 0))
        self.assertEqual(compare(BASE, head(pixels=["1110", "0001"])), ([], 2))

    def test_empty_head_fails(self):
        self.assertTrue(compare(BASE, {})[0])
        self.assertTrue(compare(BASE, {"case": {}})[0])

    def test_empty_base_fails(self):
        self.assertTrue(compare({}, head())[0])

    def test_missing_box_fails(self):
        self.assertTrue(compare(BASE, head(boxes=[[0, 0, 2, 2]], pixels=["1100"]))[0])

    def test_moved_box_fails(self):
        self.assertTrue(compare(BASE, head(boxes=[[1, 0, 3, 2], [4, 0, 6, 2]]))[0])

    def test_same_count_other_position_fails(self):
        self.assertTrue(compare(BASE, head(pixels=["0011", "0000"]))[0])

    def test_empty_base_pixels_fail(self):
        broken = {"case": {"boxes": [[0, 0, 2, 2]], "pixels": [], "reasons": []}}
        self.assertTrue(compare(broken, head())[0])

    def test_empty_base_record_cannot_cover_some_head_lines(self):
        empty = {"case": {"boxes": [], "pixels": [], "reasons": []}}
        self.assertEqual(compare(empty, empty), ([], 0))
        problems, _ = compare(empty, head())
        self.assertTrue(problems)
        self.assertTrue(all(key is None for key, _ in problems))

    def test_common_fixture_requires_all_case_ids(self):
        expected = {"case": 2, "omitted": 1}
        problems, _ = compare(BASE, head(), expected)
        self.assertEqual(len(problems), 2)
        self.assertTrue(all(key is None and "omitted" in message for key, message in problems))

    def test_common_fixture_rejects_an_unknown_case(self):
        problems, _ = compare(BASE, {**head(), "unknown": BASE["case"]}, {"case": 2})
        self.assertEqual(len(problems), 1)
        self.assertIsNone(problems[0][0])
        self.assertIn("unknown", problems[0][1])

    def test_common_fixture_requires_all_boxes_even_if_reports_match(self):
        for count in (0, 1):
            with self.subTest(count=count):
                report = head(boxes=BASE["case"]["boxes"][:count], pixels=BASE["case"]["pixels"][:count])
                problems, _ = compare(report, report, {"case": 2})
                self.assertEqual(len(problems), 2)
                self.assertTrue(all(key is None and "상자" in message for key, message in problems))

    def test_malformed_records_are_non_waivable(self):
        for report in (
            [],
            {"case": None},
            head(boxes=[[0, 0], [4, 0, 6, 2]]),
            head(boxes=[[0, 0, "2", 2], [4, 0, 6, 2]]),
            head(pixels=[1100, "0000"]),
            head(reasons="unpairedLabel"),
            head(reasons=[{}]),
        ):
            with self.subTest(report=report):
                problems, _ = compare(BASE, report)
                self.assertTrue(problems)
                self.assertTrue(all(key is None for key, _ in problems))

    def test_truncated_pixels_fail(self):
        cut = {"case": {"boxes": [[0, 0, 2, 2]], "pixels": ["1"], "reasons": []}}
        self.assertTrue(compare(cut, cut)[0])
        self.assertTrue(compare(BASE, head(pixels=["110", "0000"]))[0])

    def test_missing_reason_fails(self):
        self.assertTrue(compare(BASE, head(reasons=[]))[0])


class AllowTest(unittest.TestCase):
    LOST = head(pixels=["0000", "0000"], reasons=[])

    def test_without_allow_every_problem_fails(self):
        failures, unseen = judge(compare(BASE, self.LOST)[0], None)
        self.assertEqual(len(failures), 2)
        self.assertEqual(unseen, [])

    def test_exact_allow_passes(self):
        allow = allowed(["# 의도한 감소", "ios case 줄 0", "ios case 안내 unpairedLabel", "android case 줄 1"], "ios")
        self.assertEqual(judge(compare(BASE, self.LOST)[0], allow), ([], []))

    def test_unlisted_loss_fails(self):
        failures, _ = judge(compare(BASE, self.LOST)[0], allowed(["ios case 줄 0"], "ios"))
        self.assertEqual(failures, ["case: 안내가 사라진다 unpairedLabel"])

    def test_listed_but_unseen_fails(self):
        allow = allowed(["ios case 줄 0", "ios case 줄 1", "ios case 안내 unpairedLabel"], "ios")
        self.assertEqual(judge(compare(BASE, self.LOST)[0], allow), ([], ["case 줄 1"]))

    def test_damage_is_never_allowed(self):
        problems = compare(BASE, {})[0]
        self.assertEqual(judge(problems, {problems[0][1]})[0], ["case: HEAD에 사례가 없다"])
        self.assertTrue(judge(compare(BASE, head(boxes=[[0, 0, 2, 2]], pixels=["1100"]))[0], {"case 줄 1"})[0])


class CliTest(unittest.TestCase):
    def test_fixture_and_exact_allow(self):
        with TemporaryDirectory() as directory:
            folder = Path(directory)
            fixture, base, after, allow = (folder / name for name in ("fixture.json", "base.json", "head.json", "allow.txt"))
            cases = [{"id": "case", "lines": [{"text": "number", "box": [4, 0, 6, 2]}]}]
            table = {"header": [{"text": "title", "box": [0, 0, 2, 2]}], "cases": cases}
            fixture.write_text(json.dumps(table), encoding="utf-8")
            base.write_text(json.dumps(BASE), encoding="utf-8")
            after.write_text(json.dumps(AllowTest.LOST), encoding="utf-8")
            allow.write_text("ios case 줄 0 # pixel loss\nios case 안내 unpairedLabel\nandroid case 줄 1\n", encoding="utf-8")
            command = [
                sys.executable, "-I", Path(__file__).with_name("check_mask_growth.py"),
                base, after, "--fixtures", fixture, "--allow", allow, "--app", "ios",
            ]
            result = subprocess.run(command, text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("허용한 감소 2", result.stdout)

            cases.append({"id": "omitted", "lines": []})
            fixture.write_text(json.dumps(table), encoding="utf-8")
            result = subprocess.run(command, text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("omitted: 기준에 사례가 없다", result.stdout)
            self.assertIn("omitted: HEAD에 사례가 없다", result.stdout)


if __name__ == "__main__":
    unittest.main()
