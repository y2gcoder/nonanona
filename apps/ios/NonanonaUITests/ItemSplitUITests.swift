import XCTest

/// 로컬 Supabase 모드의 품목별 나누기(방장 기기 하나). `scripts/e2e-items.py`가 앱을 띄우고(번역 제공자 선택 포함)
/// 단계 사이에 서버 행(지출 상태·몫)과 서버 전체에 품목 글자가 없는지 확인한다. 테스트는 떠 있는 앱에 붙기만 한다.
@MainActor
final class ItemSplitUITests: XCTestCase {
  private let app = XCUIApplication()
  private let env = ProcessInfo.processInfo.environment
  private let trip = "가상 후쿠오카 정산"

  override func setUp() async throws {
    continueAfterFailure = false
    guard env["EXPECT_LOCAL_BACKEND"] == "1" else { throw XCTSkip("로컬 Supabase 모드로 빌드했을 때만 실행한다") }
  }

  func testI1_ShareItemReceipts() throws {
    shareFromPhotos(matchingEach: ["SYNTHETIC-ITEMS-METADATA i01,", "SYNTHETIC-ITEMS-METADATA i02,"])
  }

  /// 두 장을 제안 그대로 확인하고, 방장으로 로그인해 정산 여행방에 사본 2장을 올린다.
  func testI2_ConfirmLoginUpload() throws {
    app.activate()
    app.buttons["draft-row"].firstMatch.tap()
    let summary = app.staticTexts["processing-summary"]
    waitFor(timeout: 90) { summary.exists && summary.label == "읽음 2/2" }
    for position in 1...2 {
      let confirm = app.buttons["item-\(position)-debug-confirm"]
      scrollTo(confirm).tap()
      waitFor(timeout: 20) { self.app.staticTexts["item-\(position)-status"].label == "확인함" }
    }
    goHome()
    loginFromHome()
    openTrip()
    goHome()
    scrollTo(app.buttons["draft-row"].firstMatch).tap()
    XCTAssertTrue(scrollTo(app.staticTexts["올릴 곳: \(trip)"]).exists)
    scrollTo(app.buttons["upload-start"]).tap()
    let final = app.alerts.buttons["올리기"].firstMatch
    XCTAssertTrue(final.waitForExistence(timeout: 10))
    final.tap()
    let status = app.staticTexts["upload-status"]
    waitFor(timeout: 45) { status.exists && status.label == "올림 2장(이미 올린 0장 포함)" }
  }

  /// 실제 기기 번역 제공자(Apple Translation)의 상태만 기록한다. 시뮬레이터는 번역하지 않으므로 기대값을 두지 않는다.
  func testI3a_RealTranslatorStatus() throws {
    app.activate()
    openItemSplit(amount: "3,500 JPY", krw: "31500")
    let status = app.staticTexts["items-translation-status"]
    waitFor(timeout: 20) { status.exists && !status.label.contains("확인 중") }
    XCTAssertFalse(status.label.contains("미리보기"), "실제 제공자 상태: \(status.label)")
    let note = XCTAttachment(string: status.label)
    note.name = "ios-real-translator-status"
    note.lifetime = .keepAlways
    add(note)
    if app.buttons["items-translate"].exists {
      app.buttons["items-translate"].tap()
      waitFor(timeout: 30) { !status.label.contains("번역하는 중") }
      let after = XCTAttachment(string: status.label)
      after.name = "ios-real-translator-after-translate"
      after.lifetime = .keepAlways
      add(after)
    }
    snapshot("ios-items-real-translator")
  }

  /// i01(3,500엔, 내세): 직접 적은 이름은 번역이 덮지 않고, 첫 번역 실패 뒤 다시 번역한다(미리보기 대역).
  /// 공유 셋·한 사람 둘. 31,500원은 나눠떨어지지 않아 남은 1원이 보이고, 채우기는 서버에 아무것도 보내지 않는다.
  func testI3b_MixedSplitRemainderFillsExactWithoutSending() throws {
    app.activate()
    openItemSplit(amount: "3,500 JPY", krw: "31500")
    XCTAssertTrue(app.staticTexts["items-privacy"].exists)
    let status = app.staticTexts["items-translation-status"]
    waitFor(timeout: 10) { status.label.contains("미리보기 대역 · 실제 번역 아님") }
    replaceText(app.textFields["item-ocr-4-name"], "풋콩 직접")
    scrollTo(app.buttons["items-translate"]).tap()
    waitFor(timeout: 10) { status.label == "번역하지 못했어요. 다시 시도하거나 이름을 직접 적어 주세요." }
    scrollTo(app.buttons["items-translate"]).tap()
    waitFor(timeout: 10) { status.label.hasPrefix("4개 이름을 채웠어요") }
    XCTAssertEqual(scrollTo(app.textFields["item-ocr-6-name"]).value as? String, "닭튀김(미리보기)")
    XCTAssertEqual(app.staticTexts["item-ocr-6-source"].label, "미리보기 대역 · 실제 번역 아님")
    XCTAssertEqual(scrollTo(app.textFields["item-ocr-4-name"]).value as? String, "풋콩 직접")
    XCTAssertTrue(scrollTo(app.staticTexts["item-ocr-8-original"]).label.contains("生ビール 2杯"))
    snapshot("ios-items-translated")

    XCTAssertEqual(scrollTo(app.staticTexts["items-problem"]).label, "'풋콩 직접'을(를) 낼 사람을 골라 주세요.")
    for line in ["ocr-4", "ocr-6", "ocr-12"] {
      person(line, "가나")
      person(line, "다라")
    }
    person("ocr-8", "다라")
    XCTAssertTrue(scrollTo(app.staticTexts["items-problem"]).label.contains("확인이 필요해요"))
    tapUntil(app.buttons["item-ocr-8-check"]) { !self.app.buttons["item-ocr-8-check"].exists }
    person("ocr-10", "가나")
    let remainder = scrollTo(app.staticTexts["items-remainder"])
    XCTAssertEqual(remainder.label, "원 단위로 나눠떨어지지 않아 1원이 남아요. 채운 뒤 \"직접 나누기\"에서 누가 낼지 정해 주세요.")
    XCTAssertTrue(shareRow(containing: "19,957원").exists, "다라 2,217.5엔 × 9 = 19,957.5원 → 내림")
    XCTAssertTrue(shareRow(containing: "11,542원").exists, "가나 1,282.5엔 × 9 = 11,542.5원 → 내림")
    snapshot("ios-items-remainder")
    scrollTo(app.buttons["items-apply"]).tap()

    XCTAssertTrue(app.collectionViews["expense-review-screen"].waitForExistence(timeout: 10))
    XCTAssertEqual(scrollTo(app.staticTexts["review-share-problem"]).label, "1원이 남았어요. 합계가 원화와 같아야 해요.")
    XCTAssertFalse(scrollTo(app.buttons["review-include"]).isEnabled)
    snapshot("ios-items-filled-exact-remainder")
    // 여기서 멈춘다. 스크립트가 서버에 몫이 없는지(아직 확인 필요) 본다.
  }

  /// 방장이 남은 1원을 직접 정해(결제자 다라 19,958원) 포함한다. 몫만 서버에 간다.
  func testI4_HostDecidesRemainderAndIncludes() throws {
    app.activate()
    let fields = (1...2).map { app.textFields["review-exact-\($0)"] }
    let field = try XCTUnwrap(
      fields.first { scrollTo($0).label.contains("다라") }, "다라의 직접 나누기 칸: \(fields.map(\.label))")
    replaceText(field, "19958")
    dismissKeyboard()
    XCTAssertFalse(app.staticTexts["review-share-problem"].exists)
    scrollTo(app.buttons["review-include"]).tap()
    XCTAssertTrue(app.descendants(matching: .any)["room-screen"].waitForExistence(timeout: 15))
  }

  /// i02(699엔)를 보통 글자에서 연다. 다음 단계는 스크립트가 가장 큰 글자(AX5)로 바꾼 뒤 이 화면에서 이어 간다.
  func testI5a_OpenI02() throws {
    app.activate()
    openItemSplit(amount: "699 JPY", krw: "6990")
    // 보통 글자·가로: 금액 칸을 누르면 자판과 "완료" 줄이 다 뜬 뒤 그 칸 전체가 그 위에 보인다(값은 바꾸지 않는다).
    rotate(.landscapeLeft)
    let amount = scrollTo(app.textFields["item-ocr-6-amount"])
    tapAtTextEnd(amount)
    expectFocusedFieldVisible(amount, "normal-landscape-ocr-6-amount")
    snapshot("ios-items-landscape-amount-keyboard")
    dismissKeyboard()
    rotate(.portrait)
  }

  /// i02(699엔, 외세·할인)를 가장 큰 글자(AX5)·가로에서 고친다. 막대는 화면을 덮지 않게 목록 끝에 있고, 막대 안내는 짧은
  /// 문장이며 이름이 든 문제 전문은 목록에 있다. 키보드로 긴 이름을 적고, 사람을 고르고, 조정 줄을 더한다. 품목 합 698엔은
  /// 저절로 나누지 않는다. 할인(-50, 다라)·세금(51, 둘) 조정 줄을 더하면 6,990원이 3,345 / 3,645원으로 정확히 나뉜다. 채우지 않고 멈춘다.
  func testI5_AdjustmentsMakeExactThenStop() throws {
    app.activate()
    XCTAssertTrue(app.collectionViews["item-split-screen"].waitForExistence(timeout: 10))
    rotate(.landscapeLeft)
    replaceText(app.textFields["item-ocr-2-name"], Self.longName)
    expectFocusedFieldVisible(app.textFields["item-ocr-2-name"], "ax5-landscape-ocr-2-name")
    snapshot("ios-items-landscape-keyboard")
    dismissKeyboard()
    XCTAssertEqual(scrollTo(app.staticTexts["items-bar-note"]).label, "채우려면 위에서 표시한 문제를 고쳐 주세요.")
    XCTAssertFalse(scrollTo(app.buttons["items-apply"]).isEnabled)
    XCTAssertEqual(scrollTo(app.staticTexts["items-problem"]).label, "'\(Self.longName)'을(를) 낼 사람을 골라 주세요.")
    snapshot("ios-items-landscape-largest-problem")
    person("ocr-2", "다라")
    person("ocr-4", "가나")
    person("ocr-6", "가나")
    person("ocr-6", "다라")
    XCTAssertEqual(scrollTo(app.staticTexts["items-problem"]).label, "줄 합계가 영수증 합계와 1 JPY 달라요. 저절로 나누지 않아요.")
    XCTAssertTrue(scrollTo(app.staticTexts["items-difference"]).exists)
    XCTAssertTrue(scrollTo(app.descendants(matching: .any)["items-summary-ocr-8"]).exists, "할인 줄은 요약에만 있다")
    snapshot("ios-items-mismatch")
    scrollTo(app.buttons["items-add-adjustment"]).tap()
    replaceText(app.textFields["item-manual-1-name"], "할인")
    replaceText(app.textFields["item-manual-1-amount"], "-50")
    expectFocusedFieldVisible(app.textFields["item-manual-1-amount"], "ax5-landscape-manual-1-amount")
    snapshot("ios-items-landscape-amount-keyboard-ax5")
    person("manual-1", "다라")
    scrollTo(app.buttons["items-add-adjustment"]).tap()
    replaceText(app.textFields["item-manual-2-name"], "소비세")
    replaceText(app.textFields["item-manual-2-amount"], "51")
    expectFocusedFieldVisible(app.textFields["item-manual-2-amount"], "ax5-landscape-manual-2-amount")
    dismissKeyboard()
    person("manual-2", "가나")
    person("manual-2", "다라")
    XCTAssertTrue(shareRow(containing: "3,345원").exists)
    XCTAssertTrue(shareRow(containing: "3,645원").exists)
    XCTAssertFalse(app.staticTexts["items-remainder"].exists)
    XCTAssertTrue(scrollTo(app.buttons["items-apply"]).isEnabled)
    XCTAssertFalse(app.staticTexts["items-bar-note"].exists, "채울 수 있으면 막대 안내가 없다")
    snapshot("ios-items-exact")
    rotate(.portrait)
  }

  /// 앱을 죽였다 다시 연 뒤 i02를 보통 글자에서 연다(검토 입력인 원화·결제자는 다시 적는다).
  func testI6a_ReopenI02() throws {
    app.activate()
    openItemSplit(amount: "699 JPY", krw: "6990")
  }

  /// 가장 큰 글자(AX5)·가로: 품목 계획(이름·조정 줄·사람)은 기기에 남아 있고, 막대의 채우기로 지출 검토에 채운다.
  func testI6_ReopenKeepsPlanAndApply() throws {
    app.activate()
    XCTAssertTrue(app.collectionViews["item-split-screen"].waitForExistence(timeout: 10))
    rotate(.landscapeLeft)
    XCTAssertEqual(scrollTo(app.textFields["item-ocr-2-name"]).value as? String, Self.longName)
    XCTAssertEqual(scrollTo(app.textFields["item-manual-1-name"]).value as? String, "할인")
    XCTAssertEqual(scrollTo(app.textFields["item-manual-2-amount"]).value as? String, "51")
    XCTAssertTrue(shareRow(containing: "3,345원").exists)
    XCTAssertTrue(shareRow(containing: "3,645원").exists)
    snapshot("ios-items-reopened")
    scrollTo(app.buttons["items-apply"]).tap()
    XCTAssertTrue(app.collectionViews["expense-review-screen"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["review-share-problem"].exists)
    rotate(.portrait)
  }

  /// 보통 글자로 돌아와 채운 몫 그대로 포함한다.
  func testI6b_Include() throws {
    app.activate()
    scrollTo(app.buttons["review-include"]).tap()
    XCTAssertTrue(app.descendants(matching: .any)["room-screen"].waitForExistence(timeout: 15))
  }

  // MARK: - 도우미

  /// 자판과 그 위 "완료" 줄이 다 뜬 뒤 초점 칸 전체가 상단 막대 아래·자판과 "완료" 줄 위에 보이는지. 잰 좌표를 기록으로 남긴다.
  /// 두 막대 사이가 칸보다 낮으면(가로 AX5: "완료" 줄 윗변 134, 상단 막대 아랫변 78, 칸 57) 칸 위쪽이 상단 막대 바로 아래에
  /// 있어야 한다(넘겨서 보일 수 있는 가장 많은 부분).
  private func expectFocusedFieldVisible(_ field: XCUIElement, _ label: String) {
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    var note = ""
    var visible = false
    let deadline = Date().addingTimeInterval(5)
    repeat {
      let keyboard = app.keyboards.firstMatch.frame
      let done = app.buttons["keyboard-done"].firstMatch
      let doneTop = done.exists ? done.frame.minY : keyboard.minY
      let navBottom = app.navigationBars.firstMatch.frame.maxY
      let frame = field.frame
      note =
        "\(label): field y \(frame.minY)-\(frame.maxY) (h \(frame.height)), nav bottom \(navBottom), "
        + "keyboard top \(keyboard.minY), done top \(doneTop), window \(app.windows.firstMatch.frame.size)"
      let room = min(keyboard.minY, doneTop) - navBottom
      note += ", room \(room)"
      visible =
        field.isHittable && frame.minY >= navBottom - 0.5
        && (frame.height <= room ? frame.maxY <= navBottom + room + 0.5 : frame.minY <= navBottom + 0.5)
      if !visible { Thread.sleep(forTimeInterval: 0.3) }
    } while !visible && Date() < deadline
    let attachment = XCTAttachment(string: note)
    attachment.name = "focused-\(label)"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertTrue(visible, note)
  }

  /// 막대에 넣으면 막대가 끝없이 커질 만큼 긴 이름(가상).
  private static let longName = String(repeating: "가상긴품목이름", count: 6)

  private func rotate(_ orientation: UIDeviceOrientation) {
    XCUIDevice.shared.orientation = orientation
    waitFor(timeout: 10) {
      let window = self.app.windows.firstMatch.frame
      return (window.width > window.height) == orientation.isLandscape
    }
  }

  private func openItemSplit(amount: String, krw: String) {
    goHome()
    loginFromHome()
    openTrip()
    app.buttons["room-refresh"].tap()
    Thread.sleep(forTimeInterval: 1.5)
    let row = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'expense-' AND label CONTAINS %@", amount)
    )
    .firstMatch
    scrollTo(row).tap()
    XCTAssertTrue(app.descendants(matching: .any)["expense-review-screen"].waitForExistence(timeout: 10))
    scrollTo(app.buttons["review-payer"]).tap()
    app.buttons["다라"].firstMatch.tap()
    replaceText(app.textFields["review-krw"], krw)
    dismissKeyboard()
    scrollTo(app.buttons["review-item-split"]).tap()
    XCTAssertTrue(app.descendants(matching: .any)["item-split-screen"].waitForExistence(timeout: 10))
  }

  /// 그 줄의 사람 단추를 눌러 켜고 꺼짐이 실제로 바뀌었는지 본다(목록이 아직 움직일 때 누르면 빗나간다).
  @discardableResult
  private func person(_ line: String, _ name: String) -> XCUIElement {
    let element = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "item-\(line)-person-", name)
    ).firstMatch
    let before = scrollTo(element).value as? String
    tapUntil(element) { (element.value as? String) != before }
    return element
  }

  private func tapUntil(_ element: XCUIElement, _ changed: @escaping () -> Bool) {
    for _ in 0..<3 {
      scrollTo(element).tap()
      let deadline = Date().addingTimeInterval(3)
      while Date() < deadline {
        if changed() { return }
        Thread.sleep(forTimeInterval: 0.2)
      }
    }
    XCTFail("\(element) tap had no effect (value \(String(describing: element.value)))")
  }

  private func shareRow(containing text: String) -> XCUIElement {
    let element = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'items-share-' AND label CONTAINS %@", text)
    ).firstMatch
    return scrollTo(element)
  }

  private func goHome() {
    for _ in 0..<5 where !app.descendants(matching: .any)["home-screen"].exists {
      let back = app.navigationBars.buttons.element(boundBy: 0)
      if back.exists { back.tap() } else { break }
    }
    XCTAssertTrue(app.descendants(matching: .any)["home-screen"].waitForExistence(timeout: 10))
  }

  private func loginFromHome() {
    if app.buttons["home-login"].exists {
      app.buttons["home-login"].tap()
      app.buttons["login-apple"].firstMatch.tap()
    }
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '로그인됨'")).firstMatch
        .waitForExistence(timeout: 20))
  }

  private func openTrip() {
    let row = app.buttons.matching(NSPredicate(format: "identifier == 'trip-row' AND label CONTAINS %@", trip))
      .firstMatch
    XCTAssertTrue(scrollTo(row).exists)
    row.tap()
    XCTAssertTrue(app.descendants(matching: .any)["room-screen"].waitForExistence(timeout: 20))
  }

  @discardableResult
  private func scrollTo(_ element: XCUIElement) -> XCUIElement {
    let ids = ["item-split-screen", "expense-review-screen"]
    for direction in Array(repeating: true, count: 30) + Array(repeating: false, count: 50) {
      let list = self.list(containing: element, preferring: ids)
      if isClearOfBars(element, in: list) { return element }
      // 자판이 목록 아래를 가리면 닫고 다시 본다.
      if app.keyboards.firstMatch.exists, app.buttons["keyboard-done"].firstMatch.exists {
        app.buttons["keyboard-done"].firstMatch.tap()
        continue
      }
      if !drag(toward: element, in: list) {
        scrollStep(list, up: direction)
      }
      Thread.sleep(forTimeInterval: 0.8)
    }
    let list = self.list(containing: element, preferring: ids)
    XCTAssertTrue(
      isClearOfBars(element, in: list),
      "\(element) not reachable: \(element.frame) in \(visibleArea(of: list, for: element))")
    return element
  }

  private func replaceText(_ field: XCUIElement, _ text: String) {
    tapAtTextEnd(scrollTo(field))
    let current = field.value as? String ?? ""
    let placeholder = field.placeholderValue ?? ""
    if !current.isEmpty && current != placeholder {
      field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
    }
    field.typeText(text)
    waitFor(timeout: 5) { field.value as? String == text }
  }

  private func dismissKeyboard() {
    if app.keyboards.firstMatch.exists {
      let done =
        app.buttons["keyboard-done"].firstMatch.exists
        ? app.buttons["keyboard-done"].firstMatch : app.buttons["완료"].firstMatch
      if done.exists { done.tap() }
    }
    waitFor(timeout: 5) { !self.app.keyboards.firstMatch.exists }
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
