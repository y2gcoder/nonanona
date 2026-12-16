# nonanona

노나노나는 여행 뒤 영수증 사진과 결제 화면 캡처를 올리면 지출을 정리하고, 일행끼리 누가 누구에게 얼마를 보낼지 원화로 계산하는 서비스다. 제품 개요와 범위는 `docs/00-brief.md`에 있다.

이 파일은 Codex와 Claude Code가 둘 다 직접 읽는다. `CLAUDE.md`는 만들지 않는다.

## 시작

- 처음 한 번 `mise run setup`, 작업을 시작할 때마다 `mise run doctor`를 실행한다.
- 비밀값이 필요한 명령은 `op run --env-file=.env.tpl -- <명령>`으로 실행한다. 값은 1Password `nonanona` vault에만 둔다.

## 변경 흐름

- main은 보호돼 있다. 모든 변경은 브랜치와 PR로 넣고, 병합은 squash로 한다.
- 작업 브랜치는 별도 Git 워크트리에서 사용한다. Claude Code 서브에이전트 격리 워크트리는 그 세션 안에서 PR로 내거나 지운다.
- 커밋은 lefthook 훅(gitleaks)을 통과시켜서 한다.
- 작업 보고(한 일, 검증, 남은 일)는 PR 본문에 쓴다.
- `apps/ios/**`를 바꾼 PR은 로컬 `mise run ios:test` 결과를 PR 본문의 검증에 적는다. CI의 `ios-package`는 Vision을 부르는 묶음을 빼고 돌고, `ios-simulator`는 필수 검사가 아니다(#190).
- 작업은 이슈로 시작한다. 작업자를 배정하기 전에 이슈를 만들고, 브랜치·PR은 그 이슈 하나를 다루며 PR 본문에 `Closes #N`(일부만 하면 `Refs #N`)을 쓴다. 이슈를 만들 때 담당자를 지정한다: `gh issue create --assignee @me`. 맡은 일이 사람 계정으로 남아, 작업 기록과 회고에서 "내가 한 일"을 찾는 기준이 된다. 담당자 없이 만든 이슈는 같은 세션에서 `gh issue edit <N> --add-assignee @me`로 채운다.

## 작업자

- Claude Code 작업자는 mstack의 moonpa-mode(`/mstack:moonpa-mode`)로 일한다. Codex 작업자는 해당 없다.
- 코디네이터는 빌드나 기기 검증을 맡길 작업자를 새로 띄우기 전에 메모리 압박 단계(`sysctl -n kern.memorystatus_vm_pressure_level`, 1 정상·2 경고·4 위험)를 보고, 스왑(`sysctl vm.swapusage`)의 used를 기록한다. 압박 단계가 2 이상이거나 used가 직전 기록보다 1GB 넘게 늘었으면 진행 중인 작업자가 끝날 때까지 새로 띄우지 않는다. 스왑은 절대량이 아니라 증가를 본다. macOS는 여유가 생겨도 디스크로 옮긴 스왑을 바로 되가져오지 않아 누수 뒤에도 큰 값이 남는다. 자리 현황(`scripts/slot.sh status`)도 함께 본다.
- 작업자는 완료 보고에 자기가 띄운 에뮬레이터 serial·부팅한 iOS 시뮬레이터 UDID와 각각을 껐는지 적는다. 코디네이터는 보고를 받은 뒤 `adb devices`와 `xcrun simctl list devices booted`로 남은 기기를 확인한다.

## 스킬

- 먼저 호출 범위를 정한다. 이 저장소에 의존하는 스킬은 여기에 둔다. 여러 개인 저장소에서 같은 작업을 직접 호출해야 하면 mstack 또는 dotfiles에서 원본을 관리하고 실제로 쓰는 에이전트의 사용자 경로에 설치한다.
- Claude Code용 스킬은 `.claude/skills/<name>/`, Codex용 스킬은 `.agents/skills/<name>/`에 둔다. 맥의 사용자 경로는 각각 `~/.claude/skills/`, `~/.agents/skills/`다. 호출 조건, 작업 절차, 완료 기준을 두 에이전트에서 같이 쓸 수 있으면 원본 경로 한 곳을 정하고 다른 쪽에서 원본을 가리키는 상대 심볼릭 링크를 둘 수 있다. 기존 원본이 있으면 그 위치를 우선한다.
- 한 에이전트에서만 필요한 절차는 해당 경로에 둔다. 두 에이전트의 도구·훅·권한이나 결과를 만드는 절차가 달라지면 각 경로에 독립적인 `SKILL.md`를 두고 공통 스크립트나 자료는 공유한다. 같은 결과를 여는 방식만 다르면 공통 스킬 안에 도구별 안내를 둔다.

## Android 화면 조사

- Android 앱에서 키보드에 가린 입력칸, 눌리지 않는 버튼처럼 화면과 조작 상태를 함께 봐야 하는 문제는 테스트 에뮬레이터와 가상 자료로 재현하고 로컬 Mobile MCP로 스크린샷과 UI 요소를 확인한다. MCP를 쓸 수 없는 환경이거나 기기 자세·활성 화면·시스템 키보드 상태를 확인할 때는 ADB를 쓴다.
- 같은 에뮬레이터에서 ADB UI Automator로 전환하기 전에 MCP에 사용한 `MOBILECLI_HOME`으로 `mobilecli daemon stop`을 실행한다. macOS에서는 소켓 경로가 길어지지 않도록 `MOBILECLI_HOME`에 짧은 임시 경로를 쓴다. [비교 실험과 재현 순서](https://github.com/y2gcoder/nonanona/issues/24#issuecomment-7227247606)
- 반복 회귀와 기기·서버 산출물의 통과 판정은 변경에 맞는 기존 Android E2E로 검증한다. 영수증 검토 흐름은 `mise run android:e2e-review`를 쓴다.

## 빌드와 기기 자원

여러 작업자가 한 맥의 메모리를 나눠 쓴다. Android 빌드 하나에 Gradle·Kotlin 데몬이 합쳐 4GB 안팎을 쓰고(2026-11-29 측정), 에뮬레이터는 한 대에 게스트 RAM만 2GB다(AVD `hw.ramSize`).

- Gradle은 mise가 설치한 JDK로 실행한다(`mise run`, `mise exec`). 임시 디렉터리에 설치한 JDK(`mktemp`, 세션 scratchpad, 임시 `MISE_DATA_DIR`)로 Gradle을 실행할 때는 `env GRADLE_OPTS=-Dorg.gradle.daemon=false 'ORG_GRADLE_PROJECT_kotlin.compiler.execution.strategy=in-process' <명령>`으로 실행한다. 환경 변수라서 mise 태스크 안의 `gradlew`에도 전달되고, 빌드가 끝날 때 Gradle·Kotlin 데몬이 함께 내려간다. JDK 디렉터리를 지운 뒤 남은 Gradle 데몬은 유휴 종료 검사가 계속 실패해서 힙을 쥔 채 남는다(Gradle 9.7.0에서 확인).
- 이 맥은 `~/.gradle/gradle.properties`에서 Gradle 데몬 유휴 시간을 15분으로 정해 두어, mise JDK로 띄운 Gradle 데몬은 쓰지 않으면 스스로 내려간다(Kotlin 데몬은 자기 유휴 시간을 따로 따른다). 다른 작업자의 빌드도 같은 데몬을 쓰므로 그대로 둔다. `gradlew --stop`은 같은 Gradle 버전·같은 Gradle 사용자 홈을 쓰는 모든 작업자의 데몬을 끈다.
- Android 빌드·테스트·E2E는 mise 태스크(`android:*`, `e2e:*`)로 돌린다. 태스크 안의 Gradle 호출은 `scripts/slot.sh`로 `gradle-build` 자리를 잡는다. 자리는 같은 자리 폴더를 쓰는 모든 워크트리(지금은 이 저장소)가 함께 쓰는 동시 2개이고, 모두 사용 중이면 쓰는 작업을 알려 주며 기다린다(기본 1시간, 지나면 75로 끝남). `./gradlew`를 직접 부르면 자리를 거치지 않는다.
- Android 에뮬레이터는 `mise run android:emulator <AVD 이름> [emulator 옵션]`으로 띄운다. `emulator` 자리(동시 2대)를 잡은 채 포그라운드로 돌고, 에뮬레이터가 꺼지면 자리를 푼다. 다른 일을 하려면 백그라운드로 띄운다. 폰과 접히는 기기를 둘 다 검증할 때는 한 대씩 차례로 띄운다.
- 자리 현황은 `scripts/slot.sh status`로 본다.
- 직접 띄운 에뮬레이터의 serial과 부팅한 iOS 시뮬레이터의 UDID를 기록해 두고, 명령은 `ANDROID_SERIAL`이나 UDID로 그 기기를 지정해 실행한다. 검증이 끝나면 그 기기만 `adb -s <serial> emu kill`, `xcrun simctl shutdown <UDID>`로 끈다. 다른 작업자의 기기는 그대로 둔다.

## 기록

- 되돌리기 어렵고, 맥락 없이 보면 의아하고, 실제 트레이드오프가 있었던 결정은 `docs/adr/NNNN-slug.md`에 짧게 남긴다.
- 그 결정이 걸린 부분을 바꾸기 전에 관련 ADR을 읽는다. 결정을 바꾸면 새 ADR을 쓰고 기존 것은 `superseded by ADR-NNNN`으로 표시한다.

## 의존성과 도구

- 게시 후 7일이 지난 버전만 쓴다. 알려진 취약점을 고친 판은 예외로 바로 올리고, 고정한 줄 옆에 CVE나 이슈 번호를 남긴다.
- 도구 버전은 `mise.toml`에 정확히 고정한다. 호환성 때문에 고른 버전은 근거 URL과 확인일을 주석으로 남긴다.

## 위임 (사용자 확인 없이 해도 되는 것)

이 저장소의 기본값은 push·PR 생성·외부 게시 전에 사용자에게 먼저 묻는 것이다. 아래 항목만 그 확인 없이 해도 된다. 이 절과 "사용자 결정이 필요한 것", "하지 말 것" 절을 바꾸는 PR은 사용자가 직접 병합한다.

- 작업자 브랜치 `y2gcoder/*`에 커밋·push, `gh pr create`(초안 포함), `gh pr checks --watch`.
- 이 저장소 GitHub 이슈의 생성·댓글·라벨·닫기(닫을 때는 요약 댓글과 함께).
- 병합은 오케스트레이터 세션만 한다. CI가 초록이고 아래 "사용자 결정이 필요한 것"에 해당하지 않으면 사용자 확인 없이 squash로 병합한다. 동작이 바뀌는 코드는 다른 계열 모델(Codex↔Claude)의 독립 검토에서 막는 지적이 없어야 한다.
- Dependabot PR은 CI가 초록이면 병합한다(7일 숙성은 Dependabot cooldown이 지킨다). 메이저 버전 업은 사용자 결정으로 넘긴다.

## 사용자 결정이 필요한 것

- 사용자와 합의하지 않은 제품 결정: `docs/00-brief.md`의 범위 변경, 새 ADR, ADR 상태 변경. 대화에서 합의한 내용을 기록하는 PR은 위임 범위다.
- 기술 스택 선택처럼 되돌리기 어려운 결정.
- 비용이 생기는 일, 외부 계정·권한·공개 범위·저장소 보안 설정을 바꾸는 일.
- 배포를 처음 붙이는 일과 운영 데이터를 다루는 일.

## 하지 말 것

- main에 직접 커밋·push(오케스트레이터 포함. 병합은 PR로).
- main이나 다른 세션의 브랜치에 강제 push, 병합된 이력 다시 쓰기. 자기 작업 브랜치를 rebase한 뒤 `git push --force-with-lease`는 된다.
- 공개 저장소이므로 커밋·PR·이슈에 절대 경로, 로컬 사용자명, 메일, 실제 여행 거래 내역 같은 개인 정보를 넣지 않는다.
