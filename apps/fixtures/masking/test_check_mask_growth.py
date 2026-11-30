"""check_mask_growth 비교기 자체 시험. 실행: python3 -m unittest discover -s apps/fixtures/masking -p 'test_*.py'"""
import unittest

from check_mask_growth import compare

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

    def test_truncated_pixels_fail(self):
        cut = {"case": {"boxes": [[0, 0, 2, 2]], "pixels": ["1"], "reasons": []}}
        self.assertTrue(compare(cut, cut)[0])
        self.assertTrue(compare(BASE, head(pixels=["110", "0000"]))[0])

    def test_missing_reason_fails(self):
        self.assertTrue(compare(BASE, head(reasons=[]))[0])


if __name__ == "__main__":
    unittest.main()
