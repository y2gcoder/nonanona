# y2gcoder/nonanona 프로젝트 어댑터

## Verification surface

모바일 앱과 로컬 서버는 `apps/README.md`의 명령과 `mise.toml`에서 변경에 해당하는 E2E를 사용한다. 영수증 검토는 `mise run android:e2e-review` 또는 `mise run ios:e2e-review`로 검증한다. Android 화면 조사와 기기 관리는 `AGENTS.md`의 `Android 화면 조사`와 `빌드와 기기 자원`을 따른다.

## Opening a PR

`AGENTS.md`의 `변경 흐름`을 따른다. PR은 이슈 하나를 다루며 본문에 한 일, 검증, 남은 일과 `Closes #N`을 쓴다. 이슈의 일부만 완료했으면 `Refs #N`을 쓴다. 커밋은 lefthook 훅을 통과시킨다.

## Shipping and merge

`AGENTS.md`의 `위임`과 `사용자 결정이 필요한 것`을 따른다. 병합 준비를 보고하기 전에 PR head의 CI 통과를 확인한다. `main`의 필수 체크는 `gitleaks`다. 동작이 바뀌는 코드는 Codex와 Claude 사이의 독립 검토에서 병합을 막는 지적이 없어야 한다. 위임 범위에 속하는 PR은 오케스트레이터 세션이 squash로 병합한다.

## Plan unit

이슈 하나를 작업 단위로 삼고, 브랜치와 PR은 그 이슈 하나를 다룬다.

## Worker prohibitions

작업 지시서에 `AGENTS.md`의 `빌드와 기기 자원`, `사용자 결정이 필요한 것`, `하지 말 것`에서 해당하는 제한을 포함한다.

## Worktree setup

- `mise trust`
- `mise run setup`
- `mise run doctor`

## Task tracker

`github`
