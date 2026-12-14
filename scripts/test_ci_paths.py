"""scripts/ci-paths.py와 settlement-props.py의 원화 차분 비교 시험. 표준 라이브러리만 쓴다.

python3 -I -m unittest discover -s scripts -p 'test_ci_paths.py' -v
"""

import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ci = load("ci_paths", "ci-paths.py")
props = load("settlement_props", "settlement-props.py")


def git(repo, *args):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args], cwd=repo,
                          capture_output=True, check=True, text=True).stdout.strip()


class ChangedFilesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name)
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "core.quotePath", "true")  # Git 기본값: 표시용 출력은 한글 경로를 따옴표로 감싼다
        (self.repo / "apps/fixtures/settlement").mkdir(parents=True)
        (self.repo / "apps/fixtures/settlement/krw-generated.json").write_text("{" + '"x": 1,' * 200 + '"y": 2}\n')
        (self.repo / "docs").mkdir()
        (self.repo / "docs/a.md").write_text("a\n")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "base")
        self.base = git(self.repo, "rev-parse", "HEAD")

    def tearDown(self):
        self.tmp.cleanup()

    def commit(self):
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "change")
        return git(self.repo, "rev-parse", "HEAD")

    def test_korean_ios_path_is_seen(self):
        (self.repo / "apps/ios/가나").mkdir(parents=True)
        (self.repo / "apps/ios/가나/영수증.swift").write_text("let a = 1\n")
        files = ci.changed_files(self.base, self.commit(), cwd=self.repo)
        self.assertEqual(files, ["apps/ios/가나/영수증.swift"])
        self.assertEqual(ci.decide(files), {"android": False, "ios": True, "contract": False})

    def test_rename_out_of_a_filtered_folder_keeps_the_source_path(self):
        git(self.repo, "mv", "apps/fixtures/settlement/krw-generated.json", "docs/krw-generated.json")
        files = ci.changed_files(self.base, self.commit(), cwd=self.repo)
        self.assertIn("apps/fixtures/settlement/krw-generated.json", files)
        self.assertEqual(ci.decide(files), {"android": True, "ios": True, "contract": True})

    def test_docs_only_runs_nothing(self):
        (self.repo / "docs/a.md").write_text("b\n")
        self.assertEqual(ci.decide(ci.changed_files(self.base, self.commit(), cwd=self.repo)),
                         {"android": False, "ios": False, "contract": False})

    def test_unknown_base_runs_everything(self):
        self.assertEqual(ci.decide(ci.changed_files("0" * 40, "HEAD", cwd=self.repo)),
                         {"android": True, "ios": True, "contract": True})
        self.assertEqual(ci.decide(ci.changed_files("", "HEAD", cwd=self.repo)),
                         {"android": True, "ios": True, "contract": True})


class LogOutputTest(unittest.TestCase):
    def test_newline_in_a_path_cannot_start_a_workflow_command(self):
        path = "docs/a\n::add-mask::secret\n::stop-commands::x.md"
        text = ci.describe_changed([path, "apps/ios/가나.swift"])
        self.assertFalse([line for line in text.splitlines() if line.lstrip().startswith("::")], text)
        self.assertIn('"apps/ios/가나.swift"', text)

    def test_committed_newline_path_is_listed_escaped(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            git(repo, "init", "-q", "-b", "main")
            (repo / "a").write_text("a\n")
            git(repo, "add", "-A")
            git(repo, "commit", "-qm", "base")
            base = git(repo, "rev-parse", "HEAD")
            (repo / "docs").mkdir()
            (repo / "docs/x\n::warning::y.md").write_text("b\n")
            git(repo, "add", "-A")
            git(repo, "commit", "-qm", "change")
            files = ci.changed_files(base, git(repo, "rev-parse", "HEAD"), cwd=repo)
            self.assertEqual(files, ["docs/x\n::warning::y.md"])
            text = ci.describe_changed(files)
            self.assertFalse([line for line in text.splitlines() if line.lstrip().startswith("::")], text)


class FilterCoverageTest(unittest.TestCase):
    def test_current_filters_cover_every_script_a_job_runs(self):
        self.assertEqual(ci.check(), [])

    def test_a_filter_without_a_script_it_runs_is_reported(self):
        narrowed = {
            **ci.FILTERS,
            "android": [p for p in ci.FILTERS["android"] if "slot" not in p],
            "contract": [p.replace("|ecos-fx", "") for p in ci.FILTERS["contract"]],
        }
        missing = "\n".join(ci.check(filters=narrowed))
        for path in ("scripts/slot.sh", "scripts/slot.py", "scripts/ecos-fx.py"):
            self.assertIn(path, missing)

    def test_each_script_alone_triggers_its_job(self):
        self.assertTrue(ci.decide(["scripts/slot.sh"])["android"])
        self.assertTrue(ci.decide(["scripts/slot.py"])["android"])
        self.assertTrue(ci.decide(["scripts/ecos-fx.py"])["contract"])
        self.assertTrue(ci.decide(["scripts/local-backend.py"])["contract"])

    def test_dependencies_come_from_code_not_comments(self):
        self.assertEqual(ci.scripts_in_python('"""see e2e-fx.py"""\nx = ROOT / "scripts" / "ecos-fx.py"\n'), {"ecos-fx.py"})
        self.assertEqual(ci.scripts_in_command('# slot.py\nexec python3 "$(dirname "$0")/slot.py"'), {"slot.py"})


class KrwCompareTest(unittest.TestCase):
    rows = [{"krw": 1}, {"krw": 2}, {"krw": 3}]

    def test_equal_results_pass(self):
        self.assertEqual(props.compare_krw(self.rows, [1, 2, 3]), [])

    def test_missing_results_fail(self):
        self.assertTrue(props.compare_krw(self.rows, [1, 2]))
        self.assertTrue(props.compare_krw(self.rows, None))

    def test_null_result_fails(self):
        self.assertTrue(props.compare_krw(self.rows, [1, 2, None]))

    def test_wrong_value_fails(self):
        self.assertTrue(props.compare_krw(self.rows, [1, 2, 4]))


if __name__ == "__main__":
    unittest.main()
