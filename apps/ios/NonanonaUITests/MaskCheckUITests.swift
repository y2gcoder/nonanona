import XCTest

/// 가림 적용 픽셀 검증(#129). 사진 앱에서 가상 영수증 3장 공유 → 2번 사진은 가림 제안을 비우고(가림 0곳), 3번 사진은 확인할 때
/// 가림을 칠하지 않게 한 debug 훅으로 띄운다 → 검토 화면에서 1·2번은 확인되고 3번은 "가림이 사본에 칠해지지 않아…"로 막힌다
/// → (스크립트: 1·2번을 픽셀 검증 표시가 없는 이전 판 확인으로 바꿈) → 앱을 다시 열면 가림을 칠한 1번은 확인된 채이고,
/// 원본과 픽셀이 같은 2번만 확인 전으로 돌아가 "다시 확인할 사진 1장"이 보인다. 다시 확인하면 알림이 사라진다 → 최종 확인 2장, 올림 2장. `scripts/e2e-mask-check.sh`가 단계 사이에 사본을 바꾸고 호스트에서 픽셀을 검사한다.
@MainActor
final class MaskCheckUITests: XCTestCase {
  private let app = XCUIApplication()

  override func setUp() async throws {
    continueAfterFailure = false
  }

  func testM1_ShareThreePhotos() throws {
    shareFromPhotos(matchingEach: ["METADATA r01,", "METADATA r02,", "METADATA r03,"])
  }

  func testM2_ReviewRefusesTheUnpaintedMask() throws {
    app.launchEnvironment = ["NONANONA_DROP_SUGGESTIONS_POSITION": "2", "NONANONA_UNPAINTED_MASK_POSITION": "3"]
    app.launch()
    joinRoom()

    let row = app.buttons["draft-row"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    let summary = app.staticTexts["processing-summary"]
    waitFor(timeout: 120) { summary.exists && summary.label == "읽음 3/3" }

    scrollTo(app.buttons["item-1-open"]).tap()
    XCTAssertTrue(app.navigationBars["사진 1"].waitForExistence(timeout: 10))
    confirmNext()
    XCTAssertTrue(app.navigationBars["사진 2"].waitForExistence(timeout: 15), "1번은 확인되고 2번이 열린다")
    XCTAssertEqual(scrollTo(app.staticTexts["mask-count"]).label, "가림 0곳")
    confirmNext()
    XCTAssertTrue(app.navigationBars["사진 3"].waitForExistence(timeout: 15), "가림 0곳인 2번도 확인된다")
    confirmNext()
    let error = app.staticTexts["review-confirm-error"]
    XCTAssertTrue(error.waitForExistence(timeout: 15))
    XCTAssertTrue(error.label.hasPrefix("가림이 사본에 칠해지지 않아 확인하지 않았어요."), error.label)
    XCTAssertTrue(app.navigationBars["사진 3"].exists, "다음 사진으로 가지 않는다")
    snapshot("ios-mask-not-painted")
  }

  /// 스크립트가 1·2번을 이전 판 확인(픽셀 검증 표시 없음)으로 바꿔 둔 상태: 칠한 사본인 1번은 그대로 확인돼 있고, 원본과 같은 2번만
  /// 확인 전으로 돌아와 알린다. 검토 화면도 가림을 다시 확인하라고 안내하고, 다시 확인할 수 있다.
  func testM3_ReconfirmsTheEarlierConfirmation() throws {
    openDraft()
    let notice = app.staticTexts["processing-reconfirm"]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    XCTAssertEqual(notice.label, "가림이 사본에 적용되지 않았을 수 있어 다시 확인할 사진 1장")
    XCTAssertEqual(app.staticTexts["review-summary"].label, "확인 1/3")
    snapshot("ios-mask-reconfirm-notice")

    scrollTo(app.buttons["item-2-open"]).tap()
    XCTAssertTrue(app.navigationBars["사진 2"].waitForExistence(timeout: 10))
    let hint = scrollTo(app.staticTexts["review-mask-reconfirm"])
    XCTAssertEqual(hint.label, "전에 가린 곳이 사본에 적용되지 않았을 수 있어요. 가림을 다시 확인해 주세요.")
    snapshot("ios-mask-reconfirm-review")
    confirmNext()
    XCTAssertTrue(app.navigationBars["사진 3"].waitForExistence(timeout: 15), "2번이 다시 확인된다")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let summary = app.staticTexts["review-summary"]
    XCTAssertTrue(scrollTo(summary).exists)
    XCTAssertEqual(summary.label, "확인 2/3")
    XCTAssertFalse(app.staticTexts["processing-reconfirm"].exists, "다시 확인하면 알림이 사라진다")
  }

  /// 2번을 다시 확인한 상태: 최종 확인은 확인한 2장이고, 2장이 올라간다.
  func testM4_UploadsTheTwoConfirmedReceipts() throws {
    openDraft()
    scrollTo(app.buttons["upload-start"]).tap()
    let title = app.staticTexts["‘가상 도쿄 여행’에 영수증 2장을 올릴까요?"]
    let final = app.buttons.matching(identifier: "upload-final").firstMatch
    XCTAssertTrue(final.waitForExistence(timeout: 10))
    XCTAssertTrue(title.exists)
    snapshot("ios-mask-upload-confirmation")
    final.tap()
    let status = app.staticTexts["upload-status"]
    waitFor(timeout: 30) { status.exists && status.label == "올림 2장(이미 올린 0장 포함)" }
    snapshot("ios-mask-uploaded")
  }

  /// 테스트 구현체의 여행방은 앱을 다시 열면 비므로 실행마다 같은 초대로 참여한다.
  private func joinRoom() {
    openLink("nonanona://invite/SYNTHINVITE01")
    app.buttons["invite-primary"].tap()
    let apple = app.buttons["login-apple"]
    if apple.waitForExistence(timeout: 5) { apple.tap() }
    XCTAssertTrue(app.staticTexts["참여함"].waitForExistence(timeout: 15))
    app.navigationBars.buttons.element(boundBy: 0).tap()
  }

  private func openDraft() {
    app.launchEnvironment = [:]
    app.launch()
    joinRoom()
    let row = app.buttons["draft-row"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    XCTAssertTrue(app.staticTexts["processing-summary"].waitForExistence(timeout: 10))
  }

  private func confirmNext() {
    let confirm = app.buttons["review-confirm-next"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    waitFor(timeout: 10) { confirm.isEnabled }
    confirm.tap()
  }

  /// 목록의 행은 화면 밖이면 접근성 트리에 없다. 보일 때까지 넘긴다.
  @discardableResult
  private func scrollTo(_ element: XCUIElement) -> XCUIElement {
    for direction in [true, false] {
      for _ in 0..<6 {
        if element.exists && element.isHittable { return element }
        let list = app.collectionViews.firstMatch
        direction ? list.swipeUp(velocity: .slow) : list.swipeDown(velocity: .slow)
      }
    }
    return element
  }

  private func waitFor(timeout: TimeInterval, _ condition: @escaping () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      Thread.sleep(forTimeInterval: 0.3)
    }
    XCTFail("condition not met in \(timeout)s")
  }
}
