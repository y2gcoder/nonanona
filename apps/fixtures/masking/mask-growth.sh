#!/bin/bash
# 공통 가림 표 전체에서 두 앱의 가림·안내가 기준 커밋보다 줄지 않았는지 확인한다.
#   apps/fixtures/masking/mask-growth.sh [기준 커밋, 기본 origin/main]
# 커밋한 HEAD를 임시 폴더에 풀어 그 안에서만 돌린다. 저장소의 인덱스와 작업 파일은 읽기만 한다. mise는 저장소의 설정으로만
# 부르므로(`mise -C`) 임시 사본의 설정을 신뢰하거나 추적하는 기록이 남지 않는다.
# HEAD의 공통 가림 시험·표로 HEAD 소스와 기준 커밋의 가림 소스를 차례로 돌린다. iOS 시험 대상은 한꺼번에 컴파일되므로,
# 기준 단계에서는 공통 가림 시험 밖의 iOS 시험도 기준 커밋 것을 쓴다.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
base=${1:-origin/main}
root=$(git rev-parse --show-toplevel)
cd "$root"
head=$(git rev-parse --verify "HEAD^{commit}")
base=$(git rev-parse --verify "$base^{commit}")
sources=(apps/ios/Packages/ReceiptImport/Sources apps/android/app/src/main/java/app/nonanona/feature/receiptimport)
tests=apps/ios/Packages/ReceiptImport/Tests
common=$tests/ReceiptImportTests/CommonMaskPolicyTests.swift
# 비교 대상은 커밋한 HEAD다. 인덱스나 작업 파일이 HEAD와 다르면(스테이징만 한 변경, 둘이 상쇄된 변경, 미추적 파일 포함) 멈춘다.
pending=$(git --no-optional-locks status --porcelain --untracked-files=all -- "${sources[@]}" "$tests" apps/fixtures/masking \
  apps/android/app/src/test)
if [[ -n $pending ]]; then
  echo "가림 소스·시험·표에 커밋하지 않은 변경이 있다. 커밋한 HEAD만 비교하므로 커밋하거나 치운 뒤 다시 실행한다." >&2
  echo "$pending" >&2
  exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/mask-growth.XXXXXX")
trap 'rm -rf "$work"' EXIT
copy=$work/repo
mkdir "$copy"
git archive "$head" | tar -x -C "$copy"

# 기준 단계에서 바꿀 파일을 HEAD 단계 전에 모두 꺼낸다. Git 명령이 실패하면(기준 트리·객체 누락 등) 그 종료 상태로 멈춘다.
# 변경 종류로 구별한다: A는 HEAD에만 있어 기준 단계에서 지우고, D·M·T는 기준 커밋의 파일을 쓴다.
git diff -z --no-renames --name-status "$base" "$head" -- "${sources[@]}" "$tests" ":(exclude)$common" >"$work/changes" ||
  exit
mkdir "$work/base"
while IFS= read -r -d '' change && IFS= read -r -d '' file; do
  case $change in
    A) ;;
    D | M | T)
      mkdir -p "$work/base/$(dirname "$file")"
      git show "$base:$file" >"$work/base/$file" || exit
      ;;
    *)
      echo "예상하지 못한 변경 종류 $change: $file" >&2
      exit 1
      ;;
  esac
done <"$work/changes"

# local.properties는 저장소에 없어 사본에 풀리지 않는다. SDK 위치(sdk.dir)만 원래 문법 그대로 사본에 옮겨 Android Gradle의
# 우선순위(local.properties의 sdk.dir, 그다음 ANDROID_HOME·ANDROID_SDK_ROOT)를 지킨다. 다른 설정은 옮기지 않고 출력하지 않는다.
if [[ -f apps/android/local.properties ]]; then
  python3 -I - apps/android/local.properties "$copy/apps/android/local.properties" <<'PY'
import re
import sys

source, target = sys.argv[1:3]
physical = open(source, "rb").read().splitlines()
found = None
index = 0
while index < len(physical):
    start = index
    line = physical[index]
    # 논리 줄: 홀수 개의 역슬래시로 끝나면 다음 줄로 이어진다(주석 줄은 잇지 않는다).
    comment = line.lstrip(b" \t\f").startswith((b"#", b"!"))
    while not comment and (len(line) - len(line.rstrip(b"\\"))) % 2 == 1 and index + 1 < len(physical):
        index += 1
        line = physical[index]
    index += 1
    if comment:
        continue
    text = physical[start].lstrip(b" \t\f")
    key = re.match(rb"(?:\\.|[^=:\s\\])*", text).group(0)
    if re.sub(rb"\\(.)", rb"\1", key) == b"sdk.dir":
        found = physical[start:index]
if found is not None:
    with open(target, "wb") as handle:
        handle.write(b"\n".join(found) + b"\n")
PY
fi
out=$(mktemp -d "${TMPDIR:-/tmp}/mask-growth-out.XXXXXX")

# 기준 커밋의 소스는 현재 시험표의 기대와 다를 수 있어 시험 실패를 무시한다. HEAD 시험이 실패하면 비교 결과와 함께 실패한다.
failed=()
dump() {
  local name=$1
  (cd "$copy/apps/ios" && MASK_COVERAGE_OUT="$out/ios-$name.json" swift test --package-path Packages/ReceiptImport \
    --filter CommonMaskPolicyTests >"$out/ios-$name.log" 2>&1) || { [[ $name == base ]] || failed+=("ios"); }
  # `android:test` 태스크와 같은 명령을 사본에서 돌린다(Gradle 자리 포함). JDK는 저장소의 mise 설정으로 고른다.
  MASK_COVERAGE_OUT="$out/android-$name.json" mise -C "$root" exec -- bash -c \
    'cd "$1/apps/android" && ../../scripts/slot.sh gradle-build 2 -- ./gradlew :app:testDebugUnitTest \
      --tests app.nonanona.CommonMaskPolicyTest --rerun' _ "$copy" >"$out/android-$name.log" 2>&1 ||
    { [[ $name == base ]] || failed+=("android"); }
  for app in ios android; do
    [[ -s "$out/$app-$name.json" ]] || { echo "$app $name 결과가 없다: $out/$app-$name.log" >&2; exit 1; }
  done
}

dump head
while IFS= read -r -d '' change && IFS= read -r -d '' file; do
  if [[ $change == A ]]; then
    rm -f "$copy/$file"
  else
    mkdir -p "$copy/$(dirname "$file")"
    cp "$work/base/$file" "$copy/$file"
  fi
done <"$work/changes"
dump base

echo "결과 폴더: $out"
(cd "$copy/apps/fixtures/masking" && python3 -m unittest -q test_check_mask_growth)
status=0
for app in ios android; do
  printf '%s: ' "$app"
  python3 -I "$copy/apps/fixtures/masking/check_mask_growth.py" "$out/$app-base.json" "$out/$app-head.json" || status=1
done
for app in ${failed[@]+"${failed[@]}"}; do
  echo "$app HEAD 공통 가림 시험이 실패했다: $out/$app-head.log" >&2
  status=1
done
exit $status
