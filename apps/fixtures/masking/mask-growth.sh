#!/bin/bash
# 공통 가림 표 전체에서 두 앱의 가림·안내가 기준 커밋보다 줄지 않았는지 확인한다.
#   apps/fixtures/masking/mask-growth.sh [기준 커밋, 기본 origin/main]
# 현재 커밋의 공통 가림 시험으로 기준 커밋의 가림 소스를 잠깐 돌린다. 끝나면(실패해도) 소스를 현재 커밋으로 되돌린다.
# iOS 시험 대상은 한꺼번에 컴파일되므로, 기준 커밋 소스와 컴파일되도록 공통 가림 시험 밖의 iOS 시험은 기준 커밋 것을 쓴다.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
base=${1:-origin/main}
root=$(git rev-parse --show-toplevel)
cd "$root"
sources=(apps/ios/Packages/ReceiptImport/Sources apps/android/app/src/main/java/app/nonanona/feature/receiptimport)
tests=apps/ios/Packages/ReceiptImport/Tests
common=$tests/ReceiptImportTests/CommonMaskPolicyTests.swift
if ! git diff --quiet HEAD -- "${sources[@]}" "$tests" || [[ -n $(git ls-files --others --exclude-standard -- "$tests") ]]; then
  echo "가림 소스나 iOS 시험에 커밋하지 않은 변경이 있다. 커밋하거나 치운 뒤 다시 실행한다." >&2
  exit 2
fi
out=$(mktemp -d)
changed=$(git diff --name-only "$base" HEAD -- "${sources[@]}" "$tests" ":(exclude)$common")

# 기준 커밋의 소스는 현재 시험표의 기대와 다를 수 있어 시험 실패를 무시한다. HEAD 시험이 실패하면 비교 결과와 함께 실패한다.
failed=()
dump() {
  local name=$1
  rm -f "$out/ios-$name.json" "$out/android-$name.json"
  (cd apps/ios && MASK_COVERAGE_OUT="$out/ios-$name.json" swift test --package-path Packages/ReceiptImport \
    --filter CommonMaskPolicyTests >"$out/ios-$name.log" 2>&1) || { [[ $name == base ]] || failed+=("ios"); }
  MASK_COVERAGE_OUT="$out/android-$name.json" mise run android:test -- --tests app.nonanona.CommonMaskPolicyTest --rerun \
    >"$out/android-$name.log" 2>&1 || { [[ $name == base ]] || failed+=("android"); }
  for app in ios android; do
    [[ -s "$out/$app-$name.json" ]] || { echo "$app $name 결과가 없다: $out/$app-$name.log" >&2; exit 1; }
  done
}

restore() { [[ -z "$changed" ]] || git checkout HEAD -- $changed; }
trap restore EXIT

dump head
for file in $changed; do
  if git cat-file -e "$base:$file" 2>/dev/null; then git show "$base:$file" >"$file"; else rm -f "$file"; fi
done
dump base
restore
trap - EXIT

echo "결과 폴더: $out"
(cd apps/fixtures/masking && python3 -m unittest -q test_check_mask_growth)
status=0
for app in ios android; do
  printf '%s: ' "$app"
  python3 -I apps/fixtures/masking/check_mask_growth.py "$out/$app-base.json" "$out/$app-head.json" || status=1
done
for app in ${failed[@]+"${failed[@]}"}; do
  echo "$app HEAD 공통 가림 시험이 실패했다: $out/$app-head.log" >&2
  status=1
done
exit $status
