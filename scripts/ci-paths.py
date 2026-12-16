#!/usr/bin/env python3
"""CI(.github/workflows/ci.yml)의 경로 판정. 표준 라이브러리만 쓴다.

  python3 -I scripts/ci-paths.py decide <BASE> <HEAD>   바뀐 경로로 돌릴 작업을 정한다(GITHUB_OUTPUT이 있으면 거기에도 쓴다)
  python3 -I scripts/ci-paths.py check                  각 작업이 실제로 실행하는 scripts/ 파일이 그 작업의 경로 필터에 있는지 본다

decide는 현재 폴더의 저장소에서 `git diff -z --name-only --no-renames`로 경로를 받는다. 로그에는 경로 글자를 찍지 않는다. 따옴표로 감싼 표시용 이름(한글 경로)이나 rename의
원래 경로 누락 없이 바뀐 경로를 모두 본다. 기준점이 없으면(새 브랜치 push 등) 모든 작업을 돌린다.

check는 ci.yml에서 작업마다 부르는 `mise run <태스크>`를 읽는다. 그 태스크의 mise.toml run 글자에 나온 scripts/ 파일과,
그 파일들이 이름으로 부르는 scripts/ 파일을 끝까지 따라가 모은다. 그 가운데 그 작업의 경로 필터에 걸리지 않는 파일이 있으면
1로 끝난다. CI의 changes 작업이 먼저 실행하므로, 필터에서 빠진 스크립트가 있으면 PR이 빨갛게 된다.
"""

import ast
import os
import re
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"

# 이 경로가 바뀌면 모든 작업을 돌린다.
ALL = [r"^\.github/workflows/ci\.yml$", r"^mise\.(toml|lock)$", r"^scripts/(ci-paths|test_ci_paths)\.py$"]

# 출력 이름 → 경로 필터. ci.yml의 작업 이름 → 출력 이름은 JOB_OUTPUT.
FILTERS = {
    "android": [r"^apps/android/", r"^apps/fixtures/", r"^scripts/slot\.(sh|py)$"],
    # ios-package의 Packages/KRWConversion 코드와 fixtures/settlement의 공통 원화 사례를 포함한다(#205).
    "ios": [r"^apps/ios/", r"^apps/fixtures/"],
    "contract": [
        r"^supabase/",
        r"^scripts/[^/]*contract[^/]*\.py$",
        r"^scripts/(settlement-props|gen-krw-cases|local-backend|ecos-fx)\.py$",
        r"^apps/fixtures/settlement/",
    ],
}
JOB_OUTPUT = {"android": "android", "ios-package": "ios", "ios-simulator": "ios", "contract": "contract"}


def matches(path, patterns):
    return any(re.search(p, path) for p in patterns)


def decide(files):
    """files가 None이면 모두 돌린다."""
    if files is None or any(matches(f, ALL) for f in files):
        return {name: True for name in FILTERS}
    return {name: any(matches(f, pats) for f in files) for name, pats in FILTERS.items()}


def changed_files(base, head, cwd=ROOT):
    if not base or subprocess.run(["git", "cat-file", "-e", f"{base}^{{commit}}"], cwd=cwd,
                                  capture_output=True).returncode != 0:
        return None
    out = subprocess.run(["git", "-c", "core.quotePath=false", "diff", "-z", "--name-only", "--no-renames",
                          f"{base}...{head}"], cwd=cwd, capture_output=True, check=True).stdout
    return [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]


def workflow_tasks(text):
    """ci.yml의 작업 이름 → 그 작업이 부르는 mise 태스크 목록."""
    jobs, current, inside = {}, None, False
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        if line.startswith("jobs:"):
            inside = True
            continue
        if not inside:
            continue
        m = re.match(r"^  ([\w-]+):\s*$", line)
        if m:
            current = m.group(1)
            jobs[current] = []
        elif current:
            jobs[current] += re.findall(r"mise run ([\w:-]+)", line)
    return jobs


def script_names():
    return {p.name for p in SCRIPTS.iterdir() if p.is_file()}


def scripts_in_command(text):
    """셸 명령 글자(mise run, .sh)에서 실행하는 scripts/ 파일. 주석 줄은 뺀다."""
    code = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    return {n for n in script_names() if re.search(r"(^|[\s/\"'])" + re.escape(n) + r"($|[\s\"'])", code, re.M)}


def scripts_in_python(text):
    """파이썬 파일이 실행하거나 불러오는 scripts/ 파일: 설명문을 뺀 문자열 상수 중 파일 이름과 같거나 /이름으로 끝나는 것."""
    tree = ast.parse(text)
    docstrings = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and node.body:
            first = node.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant):
                docstrings.add(id(first.value))
    consts = {n.value for n in ast.walk(tree)
              if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in docstrings}
    return {name for name in script_names() for c in consts if c == name or c.endswith("/" + name)}


def scripts_in_file(name):
    text = (SCRIPTS / name).read_text(encoding="utf-8")
    return scripts_in_python(text) if name.endswith(".py") else scripts_in_command(text)


def scripts_run_by(tasks, mise):
    todo = set()
    for t in tasks:
        run = mise["tasks"][t]["run"]
        todo |= scripts_in_command(run if isinstance(run, str) else "\n".join(run))
    seen = set()
    while todo:
        name = todo.pop()
        if name in seen:
            continue
        seen.add(name)
        todo |= scripts_in_file(name) - seen
    return seen


def check(workflow=ROOT / ".github" / "workflows" / "ci.yml", filters=FILTERS):
    mise = tomllib.loads((ROOT / "mise.toml").read_text(encoding="utf-8"))
    missing = []
    for job, tasks in workflow_tasks(workflow.read_text(encoding="utf-8")).items():
        if job not in JOB_OUTPUT:
            if tasks:
                missing.append(f"job {job} runs mise tasks {tasks} but has no path filter")
            continue
        for name in sorted(scripts_run_by(tasks, mise)):
            path = f"scripts/{name}"
            if not (matches(path, filters[JOB_OUTPUT[job]]) or matches(path, ALL)):
                shown = path if re.fullmatch(r"[\w.-]+", name) else "a scripts/ file with an unusual name"  # 로그에 명령 글자를 넣지 않는다
                missing.append(f"job {job} runs {shown} (via {tasks}) but its filter '{JOB_OUTPUT[job]}' does not cover it")
    return missing


def describe(files):
    """로그용 요약. 변경 경로 글자는 찍지 않는다(파일 이름 속 ##[·:: 같은 워크플로 명령이 로그에 들어가지 않게).
    변경 파일 수, 작업별 판정, 판정을 켠 필터(이 파일에 적힌 정규식)만 찍는다."""
    if files is None:
        return "\n".join(["changed files: unknown (no base, run everything)", *output_lines(files)])
    lines = [f"changed files: {len(files)}"]
    for name, pats in [("all", ALL), *FILTERS.items()]:
        hit = [p for p in pats if any(matches(f, [p]) for f in files)]
        lines.append(f"filter {name}: " + (", ".join(hit) if hit else "-"))
    return "\n".join(lines + output_lines(files))


def output_lines(files):
    return [f"{k}={'true' if v else 'false'}" for k, v in decide(files).items()]


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "decide" and len(sys.argv) == 4:
        files = changed_files(sys.argv[2], sys.argv[3], cwd=Path.cwd())
        print(describe(files))
        lines = output_lines(files)
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
    elif cmd == "check":
        missing = check()
        for m in missing:
            print("MISSING " + m)
        if missing:
            sys.exit(1)
        print("every script a CI job runs is covered by that job's path filter")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
