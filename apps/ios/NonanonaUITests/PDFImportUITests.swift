import XCTest

/// 파일 앱 공유와 앱 안 "PDF 파일 고르기"로 사진·가상 PDF를 담아, 쪽마다 사진과 같은 처리를 받고 10장씩 초안에 나뉘는지 본다.
/// `scripts/e2e-pdf.sh`가 파일 앱 저장소에 `mixed/`(사진 6장 + PDF 4개 + 글 파일), `photos/`(사진 14장), 30쪽 PDF를 넣고,
/// 단계 사이에서 초안 폴더·가린 사본·시간·메모리를 기록한다.
@MainActor
final class PDFImportUITests: XCTestCase {
  private let app = XCUIApplication()
  private let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")

  override func setUp() async throws {
    continueAfterFailure = false
  }

  /// 사진 6장, 스캔형·텍스트형·암호·깨진 PDF, 글 파일 하나를 함께 공유한다. 암호·깨진 PDF와 글 파일만 알리고 사진 6장 + 쪽 6장을 [10, 2]로 담는다.
  func testP1_ShareMixedFromFiles() throws {
    let save = shareFolder("mixed")
    let status = files.staticTexts["share-status"]
    XCTAssertTrue(status.label.contains("사진 6장과 PDF 4개"), status.label)
    snapshot("ios-pdf-share-before")
    save.tap()
    let notice = NSPredicate(format: "label CONTAINS '담지 못했어요'")
    XCTAssertTrue(files.staticTexts.matching(notice).firstMatch.waitForExistence(timeout: 60), "담지 못한 PDF를 알린다")
    let label = status.label
    XCTAssertTrue(label.hasPrefix("사진 12장을 초안에 담았어요."), label)
    XCTAssertTrue(label.contains("암호가 걸린 PDF 1개는 담지 못했어요."), label)
    XCTAssertTrue(label.contains("열 수 없는 PDF 1개는 담지 못했어요."), label)
    XCTAssertTrue(label.contains("사진이나 PDF가 아닌 파일 1개는 담지 못했어요."), label)
    attach("share-notice", label)
    snapshot("ios-pdf-share-notice")
    XCTAssertEqual(save.label, "닫기")
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10), "공유 확장이 닫혀야 한다")
  }

  /// 담긴 초안마다 사진과 쪽이 같은 처리로 읽히고, 개발용 확인으로 모두 가린 사본을 만든다.
  func testP2_PagesAreReadAndConfirmedLikePhotos() throws {
    app.launch()
    let rows = app.buttons.matching(identifier: "draft-row")
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
    for index in 0..<rows.count {
      rows.element(boundBy: index).tap()
      let summary = app.staticTexts["processing-summary"]
      XCTAssertTrue(summary.waitForExistence(timeout: 15))
      let total = try XCTUnwrap(Int(summary.label.split(separator: "/")[1].prefix { $0.isNumber }))
      waitFor(timeout: 300) { summary.label.hasPrefix("읽음 \(total)/\(total)") }
      for position in 1...total {
        XCTAssertEqual(
          scrollTo(app.staticTexts["item-\(position)-status"]).label, "확인 필요", "초안 \(index) 사진 \(position)")
      }
      snapshot("ios-pdf-draft-\(index)-ready")
      for position in 1...total {
        scrollTo(app.buttons["item-\(position)-debug-confirm"]).tap()
        waitFor(timeout: 30) { self.scrollTo(self.app.staticTexts["item-\(position)-status"]).label == "확인함" }
      }
      app.navigationBars.buttons.firstMatch.tap()
    }
  }

  /// 사진만 14장 공유해도 거절하지 않고 [10, 4]로 담는다.
  func testP3_SharePhotosOnlyOverTen() throws {
    let save = shareFolder("photos")
    XCTAssertTrue(files.staticTexts["share-status"].label.contains("사진 14장을"))
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 60), "담지 못한 파일이 없으면 공유 확장이 바로 닫힌다")
  }

  /// 앱 안 "PDF 파일 고르기"로 30쪽 PDF를 담는다. 초안 3개(10쪽씩)가 생긴다. 시간·메모리는 스크립트가 잰다.
  func testP4_ImportLongPDFInApp() throws {
    app.launch()
    // 목록은 보이는 행만 접근성 트리에 있으므로 요약 카드의 "초안 N개"로 센다.
    let summary = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '· 초안 '")).firstMatch
    XCTAssertTrue(summary.waitForExistence(timeout: 10))
    let before = draftCount(summary)
    app.buttons["pick-pdfs"].tap()
    openOnMyIPhone(app)
    app.cells.matching(NSPredicate(format: "label BEGINSWITH 'long-30,'")).firstMatch.tap()
    if app.buttons["Open"].waitForExistence(timeout: 3) { app.buttons["Open"].tap() }
    attach("import-started", "\(Date().timeIntervalSince1970)")
    waitFor(timeout: 120) { self.draftCount(summary) == before + 3 }
    attach("import-finished", "\(Date().timeIntervalSince1970)")
    snapshot("ios-pdf-long-imported")
  }

  private func draftCount(_ summary: XCUIElement) -> Int {
    guard let r = summary.label.range(of: #"초안 (\d+)개"#, options: .regularExpression) else { return -1 }
    return Int(summary.label[r].filter(\.isNumber)) ?? -1
  }

  /// 파일 앱에서 폴더의 파일을 모두 골라 노나노나로 공유하고, 공유 확장의 담기 단추를 돌려준다.
  private func shareFolder(_ folder: String) -> XCUIElement {
    files.launch()
    openOnMyIPhone(files)
    files.cells.matching(NSPredicate(format: "label BEGINSWITH %@", folder + ",")).firstMatch.tap()
    // 폴더 안에는 맨 위의 30쪽 PDF가 없다.
    let top = files.cells.matching(NSPredicate(format: "label BEGINSWITH 'long-30,'")).firstMatch
    XCTAssertTrue(top.waitForNonExistence(timeout: 10), "\(folder) 폴더를 연다")
    files.buttons["More"].tap()
    let select = files.buttons["Select"].exists ? files.buttons["Select"] : files.menuItems["Select"]
    XCTAssertTrue(select.waitForExistence(timeout: 5))
    select.tap()
    files.buttons["Select All"].tap()
    files.buttons["Share"].firstMatch.tap()
    let ours = files.cells.matching(NSPredicate(format: "label == '노나노나'")).firstMatch
    XCTAssertTrue(ours.waitForExistence(timeout: 10), "공유 메뉴에 노나노나가 보여야 한다")
    ours.tap()
    let save = files.buttons["share-save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    return save
  }

  /// 파일 앱(또는 앱 안 문서 고르기)의 "Browse"에서 "On My iPhone" 맨 위 폴더를 연다.
  private func openOnMyIPhone(_ target: XCUIApplication) {
    let browse = target.buttons["Browse"]
    if browse.waitForExistence(timeout: 10) { browse.tap() }
    // 지난번에 연 폴더가 남아 있으면 "On My iPhone"까지 되돌아간다.
    for _ in 0..<3 where !target.staticTexts["On My iPhone"].waitForExistence(timeout: 2) {
      target.buttons["Back"].tap()
    }
    let local = target.staticTexts["On My iPhone"]
    XCTAssertTrue(local.waitForExistence(timeout: 10))
    if !target.cells.matching(NSPredicate(format: "label BEGINSWITH 'long-30,'")).firstMatch.exists {
      local.firstMatch.tap()
    }
    XCTAssertTrue(
      target.cells.matching(NSPredicate(format: "label BEGINSWITH 'long-30,'")).firstMatch.waitForExistence(timeout: 10)
    )
  }

  private func attach(_ name: String, _ text: String) {
    let record = XCTAttachment(string: text)
    record.name = name
    record.lifetime = .keepAlways
    add(record)
  }

  @discardableResult
  private func scrollTo(_ element: XCUIElement) -> XCUIElement {
    for direction in [true, false] {
      for _ in 0..<8 {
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
