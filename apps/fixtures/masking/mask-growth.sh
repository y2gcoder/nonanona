#!/bin/bash
# 공통 가림 표 전체에서 두 앱의 가림·안내가 기준 커밋보다 줄지 않았는지 확인한다.
#   apps/fixtures/masking/mask-growth.sh [기준 커밋, 기본 origin/main] [허용 목록]
# 허용 목록(저장소에 추적하는 파일, HEAD의 내용을 쓴다)을 주면 두 앱의 감소·안내 소실이 그 목록과 정확히 같아야 통과한다
# (형식은 check_mask_growth.py).
# 커밋한 HEAD와, 그 트리에서 가림 소스·iOS 시험만 기준 커밋 것으로 바꾼 트리를 각각 임시 폴더에 풀어 그 안에서만 돌린다.
# 저장소의 인덱스와 작업 파일은 읽기만 한다. mise는 저장소의 설정으로만 부르므로(`mise -C`) 임시 사본의 설정을 신뢰하거나
# 추적하는 기록이 남지 않는다. 두 단계 모두 HEAD의 공통 가림 시험·표를 쓴다. 두 앱의 시험 대상은 한꺼번에 컴파일되므로,
# 기준 단계에서는 공통 가림 시험 밖의 시험과 Android debug 소스도 기준 커밋 것을 쓴다(소스의 API가 바뀐 변경도 비교한다).
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
base=${1:-origin/main}
allow=
if [[ -n ${2:-} ]]; then
  allow=$(git ls-files --full-name --error-unmatch -- "$2")
fi
root=$(git rev-parse --show-toplevel)
cd "$root"
head=$(git rev-parse --verify "HEAD^{commit}")
base=$(git rev-parse --verify "$base^{commit}")
sources=(apps/ios/Packages/ReceiptImport/Sources apps/android/app/src/main/java/app/nonanona/feature/receiptimport)
tests=apps/ios/Packages/ReceiptImport/Tests
common=$tests/ReceiptImportTests/CommonMaskPolicyTests.swift
android_tests=(apps/android/app/src/test apps/android/app/src/debug)
android_common=apps/android/app/src/test/java/app/nonanona/CommonMaskPolicyTest.kt
# 비교 대상은 커밋한 HEAD다. 인덱스나 작업 파일이 HEAD와 다르면(스테이징만 한 변경, 둘이 상쇄된 변경, 미추적 파일 포함) 멈춘다.
pending=$(git --no-optional-locks status --porcelain --untracked-files=all -- "${sources[@]}" "$tests" apps/fixtures/masking \
  "${android_tests[@]}")
if [[ -n $pending ]]; then
  echo "가림 소스·시험·표에 커밋하지 않은 변경이 있다. 커밋한 HEAD만 비교하므로 커밋하거나 치운 뒤 다시 실행한다." >&2
  echo "$pending" >&2
  exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/mask-growth.XXXXXX")
trap 'rm -rf "$work"' EXIT

# 기준 단계의 트리를 Git 안에서 만든다: HEAD 트리에서 가림 소스·두 앱의 시험(공통 가림 시험 제외)·Android debug 소스를
# 기준 커밋의 항목으로 바꾼다.
# 파일·링크·디렉터리 유형이 Git 항목 그대로 옮겨지고, 두 사본은 빈 폴더에 archive로만 풀린다(사본 밖을 쓰지 않는다).
# Git 명령이 실패하면(기준 트리·블롭 누락 등) 그 종료 상태로 시험 전에 멈춘다.
export GIT_INDEX_FILE=$work/index
git read-tree "$head"
git ls-files -z -- "${sources[@]}" "$tests" "${android_tests[@]}" | git update-index -z --force-remove --stdin
git ls-tree -r -z "$base" -- "${sources[@]}" "$tests" "${android_tests[@]}" | git update-index -z --index-info
git update-index --force-remove -- "$common" "$android_common"
git ls-tree -z "$head" -- "$common" "$android_common" | git update-index -z --index-info
based=$(git write-tree)
unset GIT_INDEX_FILE
for tree in "$head" "$based"; do
  git ls-tree -r "$tree" >"$work/entries"
  if grep -q '^160000 ' "$work/entries"; then
    echo "하위 모듈(gitlink)은 archive에 내용이 없어 비교할 수 없다: $(grep '^160000 ' "$work/entries" | cut -f2 | head -3)" >&2
    exit 1
  fi
done
mkdir "$work/head" "$work/base"
git archive "$head" | tar -x -C "$work/head"
git archive "$based" | tar -x -C "$work/base"

# 시험 도구가 쓰는 곳도 사본 안이어야 한다. 도구를 부르기 전에 두 사본에서 Swift 패키지와 Gradle 프로젝트까지의 폴더가 링크가
# 아닌 실제 폴더인지 확인한다. Gradle은 프로젝트 안 어디에 쓸지(build, .gradle의 잠금 파일 등) 미리 알 수 없으므로 프로젝트
# 안의 링크는 대상의 유형이나 존재와 관계없이 거절한다. Swift 빌드 출력은 작업 폴더 안의 지정 경로로 보내므로, Swift 소스·시험
# 안의 링크는 읽기만 하고 그대로 둔다. 원래 local.properties의 SDK 링크는 아래 Java 단계가 원래 위치에서 읽을 뿐이다.
package=apps/ios/Packages/ReceiptImport
refuse() {
  echo "시험 전에 멈춘다($1 사본): $2" >&2
  exit 1
}
for name in head base; do
  for dir in "$package" apps/android; do
    path=$work/$name
    IFS=/ read -ra parts <<<"$dir"
    for part in "${parts[@]}"; do
      path=$path/$part
      [[ -d $path && ! -L $path ]] || refuse "$name" "${path#"$work/$name/"}가 실제 폴더가 아니다"
    done
  done
  for entry in .build .swiftpm Package.resolved; do
    [[ ! -L $work/$name/$package/$entry ]] || refuse "$name" "$package/${entry}가 링크다"
  done
  find "$work/$name/apps/android" -type l -print0 >"$work/links"
  while IFS= read -r -d '' link; do
    refuse "$name" "Gradle 프로젝트 안의 ${link#"$work/$name/"}가 링크다"
  done <"$work/links"
done

# local.properties는 저장소에 없어 사본에 풀리지 않는다. Android Gradle 플러그인처럼 UTF-8 Java Properties로 읽고, 상대 경로를
# 원래 apps/android 기준으로 풀어 정규 경로로 바꾼 SDK 위치(sdk.dir, android.dir)만 각 사본에 쓴다. 환경 변수는 그대로 두므로
# 플러그인의 우선순위(sdk.dir, android.dir, ANDROID_HOME·ANDROID_SDK_ROOT)도 같다. 값은 출력하지 않는다.
if [[ -f apps/android/local.properties ]]; then
  cat >"$work/SdkLocation.java" <<'JAVA'
import java.io.File;
import java.io.OutputStream;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Properties;

public class SdkLocation {
  public static void main(String[] args) throws Exception {
    File android = new File(args[0]);
    Properties original = new Properties();
    // 플러그인처럼 UTF-8로 읽고 잘못된 바이트는 대체 문자로 바꾼다(Kotlin readText와 같다).
    byte[] bytes = Files.readAllBytes(new File(android, "local.properties").toPath());
    original.load(new StringReader(new String(bytes, StandardCharsets.UTF_8)));
    Properties copied = new Properties();
    for (String key : new String[] {"sdk.dir", "android.dir"}) {
      String value = original.getProperty(key);
      if (value == null) continue;
      File file = new File(value);
      copied.setProperty(key, (file.isAbsolute() ? file : new File(android, value)).getCanonicalPath());
    }
    if (copied.isEmpty()) return;
    for (int i = 1; i < args.length; i++) {
      Path root = Path.of(args[i]);
      Path target = root.resolve("apps/android/local.properties");
      for (Path dir = target.getParent(); !dir.equals(root); dir = dir.getParent()) {
        if (!Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS)) throw new IllegalStateException("사본의 apps/android가 실제 폴더가 아니다");
      }
      try (OutputStream out = Files.newOutputStream(target, StandardOpenOption.CREATE_NEW, LinkOption.NOFOLLOW_LINKS)) {
        copied.store(out, null);
      }
    }
  }
}
JAVA
  # Java·JVM 출력은 설정값이나 경로를 담을 수 있어 버린다. 실패는 고정 문구와 종료 상태로만 알린다.
  sdk=0
  mise -C "$root" exec -- java "$work/SdkLocation.java" "$root/apps/android" "$work/head" "$work/base" >/dev/null 2>&1 || sdk=$?
  if ((sdk != 0)); then
    echo "apps/android/local.properties의 SDK 위치를 읽거나 사본에 쓰지 못했다(종료 상태 $sdk). 설정값은 출력하지 않는다." >&2
    exit 1
  fi
fi
out=$(mktemp -d "${TMPDIR:-/tmp}/mask-growth-out.XXXXXX")

# 기준 커밋의 소스는 현재 시험표의 기대와 다를 수 있어 시험 실패를 무시한다. HEAD 시험이 실패하면 비교 결과와 함께 실패한다.
failed=()
dump() {
  local name=$1 copy=$work/$1
  (cd "$copy/apps/ios" && MASK_COVERAGE_OUT="$out/ios-$name.json" swift test --package-path Packages/ReceiptImport \
    --scratch-path "$work/$name-swift" --filter CommonMaskPolicyTests >"$out/ios-$name.log" 2>&1) || { [[ $name == base ]] || failed+=("ios"); }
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
dump base

echo "결과 폴더: $out"
(cd "$work/head/apps/fixtures/masking" && python3 -m unittest -q test_check_mask_growth)
status=0
for app in ios android; do
  printf '%s: ' "$app"
  python3 -I "$work/head/apps/fixtures/masking/check_mask_growth.py" "$out/$app-base.json" "$out/$app-head.json" \
    --fixtures "$work/head/apps/fixtures/masking/common-policy.json" \
    ${allow:+--allow "$work/head/$allow" --app "$app"} || status=1
done
for app in ${failed[@]+"${failed[@]}"}; do
  echo "$app HEAD 공통 가림 시험이 실패했다: $out/$app-head.log" >&2
  status=1
done
exit $status
