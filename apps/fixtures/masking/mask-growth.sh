#!/bin/bash
# 공통 가림 표 전체에서 두 앱의 가림·안내가 기준 커밋보다 줄지 않았는지 확인한다.
#   apps/fixtures/masking/mask-growth.sh [기준 커밋, 기본 origin/main]
# 커밋한 HEAD를 임시 폴더에 풀어 그 안에서만 돌린다. 저장소의 인덱스와 작업 파일은 읽기만 한다.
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
out=$(mktemp -d "${TMPDIR:-/tmp}/mask-growth-out.XXXXXX")
export MISE_TRUSTED_CONFIG_PATHS="$copy${MISE_TRUSTED_CONFIG_PATHS:+:$MISE_TRUSTED_CONFIG_PATHS}"

# 기준 커밋의 소스는 현재 시험표의 기대와 다를 수 있어 시험 실패를 무시한다. HEAD 시험이 실패하면 비교 결과와 함께 실패한다.
failed=()
dump() {
  local name=$1
  (cd "$copy/apps/ios" && MASK_COVERAGE_OUT="$out/ios-$name.json" swift test --package-path Packages/ReceiptImport \
    --filter CommonMaskPolicyTests >"$out/ios-$name.log" 2>&1) || { [[ $name == base ]] || failed+=("ios"); }
  (cd "$copy" && MASK_COVERAGE_OUT="$out/android-$name.json" mise run android:test -- \
    --tests app.nonanona.CommonMaskPolicyTest --rerun >"$out/android-$name.log" 2>&1) ||
    { [[ $name == base ]] || failed+=("android"); }
  for app in ios android; do
    [[ -s "$out/$app-$name.json" ]] || { echo "$app $name 결과가 없다: $out/$app-$name.log" >&2; exit 1; }
  done
}

dump head
while IFS= read -r file; do
  if git cat-file -e "$base:$file" 2>/dev/null; then
    mkdir -p "$copy/$(dirname "$file")"
    git show "$base:$file" >"$copy/$file"
  else
    rm -f "$copy/$file"
  fi
done < <(git diff --name-only "$base" "$head" -- "${sources[@]}" "$tests" ":(exclude)$common")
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
