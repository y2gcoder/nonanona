# Android 품목 이름은 ML Kit로 기기에서 번역한다

상태: 채택 (2026-12-03, [#6 사용자 승인](https://github.com/y2gcoder/nonanona/issues/6#issuecomment-7353340480)). [ADR-0010](0010-on-device-item-split.md)의 Android 번역 제공자와 언어 받기 방식을 이 결정으로 대체한다.

## 결정

- Android 기본 품목 번역은 Google ML Kit Translate 17.0.3이다. Galaxy A24의 플랫폼 번역 서비스는 지원 언어 쌍을 0개 반환했다. 같은 기기의 별도 ML Kit 실험 앱에서는 Wi-Fi 모델 다운로드와 비행기 모드에서 앱을 다시 연 뒤 일본어→한국어 번역이 됐다. 17.0.3은 2024-08-07에 게시됐으며 Android 공식 가이드의 버전이다. [Android 가이드](https://developers.google.com/ml-kit/language/translation/android), [버전 기록](https://developers.google.com/ml-kit/release-notes)
- ‘언어 받기’를 눌렀을 때만 설치되지 않은 일본어·한국어 모델을 Wi-Fi 조건으로 요청한다. 준비 상태는 각 모델의 설치 여부로 확인한다. 번역은 두 모델이 기기에 있을 때 실행한다. 앱이 모델을 요청하는 버튼과 별도로 ML Kit SDK는 모델·호환성 업데이트 및 사용량·성능 지표 통신을 할 수 있다. Google 문서상 입력과 결과는 기기에서 처리된다. [ML Kit 개인정보 안내](https://developers.google.com/ml-kit/terms)
- 엔화 영수증에서 읽은 품목 이름을 한국어로 제안한다. 원문과 금액 곁에 표시하고 ML Kit 제안에는 Google 번역 배지를 붙인다. 이름을 직접 적을 수 있고, 번역이나 다운로드가 실패해도 금액 확인과 품목 나누기를 계속한다. [ML Kit 번역 사용 지침](https://developers.google.com/ml-kit/language/translation/translation-terms)
- Release APK에 `INTERNET`과 `ACCESS_NETWORK_STATE`를 허용하고 평문 HTTP를 금지한다. 로컬 서버의 평문 예외와 미리보기 대역은 debug 전용이다. iOS 기기 번역과 기존 정산·공유 계약은 ADR-0010·0011을 따른다.

## 대가

- 모델을 처음 받으려면 Wi-Fi와 저장 공간이 필요하다. 일본어→한국어 모델은 영어를 거치므로 짧은 메뉴명, 약어와 OCR 오독을 그대로 잘못 옮길 수 있다. 영수증 원문을 대조할 수 있게 하고, 결과를 고칠 수 있는 제안으로 둔다. [ML Kit 번역 개요](https://developers.google.com/ml-kit/language/translation)
