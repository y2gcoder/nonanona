import XCTest

/// 여러 UI 테스트가 함께 쓰는 실제 기기 진입 경로: 사진 앱 공유, 시스템 링크 열기, 화면 기록.
@MainActor
extension XCTestCase {
  var nonanona: XCUIApplication { XCUIApplication() }

  func shareFromPhotos(matching label: String) {
    shareFromPhotos(matchingEach: [label])
  }

  /// 사진 앱에서 여러 장을 골라 공유한다. 사진 앱은 고른 순서가 아니라 보관함 격자 순서로 넘긴다.
  func shareFromPhotos(matchingEach labels: [String]) {
    let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
    photos.launch()
    if photos.buttons["Continue"].waitForExistence(timeout: 3) { photos.buttons["Continue"].tap() }
    if photos.buttons["Cancel"].exists { photos.buttons["Cancel"].tap() }
    let first = photos.images.matching(NSPredicate(format: "label CONTAINS %@", labels[0])).firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 10), "가상 영수증이 사진 앱에 있어야 한다")
    photos.buttons["Select"].tap()
    for label in labels {
      // 낮은 창(예: iPhone Duo 바깥 화면)에서는 사진이 하단 선택 막대 아래에 있을 수 있다. 눌릴 때까지 격자를 올린다.
      let image = photos.images.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
      for _ in 0..<3 where !image.isHittable { photos.swipeUp(velocity: .slow) }
      image.tap()
    }
    photos.buttons["Share"].tap()
    let ours = photos.cells.matching(NSPredicate(format: "label == '노나노나'")).firstMatch
    XCTAssertTrue(ours.waitForExistence(timeout: 10), "공유 메뉴에 노나노나가 보여야 한다")
    ours.tap()
    let save = photos.buttons["share-save"]
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    XCTAssertTrue(photos.staticTexts["share-status"].label.contains("사진 \(labels.count)장"))
    snapshot("ios-share-extension")
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 20), "공유 확장이 끝나야 한다")
    if photos.buttons["Cancel"].exists { photos.buttons["Cancel"].tap() }
  }

  /// 메신저의 초대 링크를 누른 것과 같은 시스템 경로로 연다.
  func openLink(_ link: String) {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    XCUIDevice.shared.system.open(URL(string: link)!)
    let open = springboard.buttons["열기"].exists ? springboard.buttons["열기"] : springboard.buttons["Open"]
    if open.waitForExistence(timeout: 3) { open.tap() }
    XCTAssertTrue(nonanona.staticTexts["여행방에 초대받았어요"].waitForExistence(timeout: 15))
  }

  /// 상단 막대와 하단 막대(`BottomBar`)에 가리지 않았는지. XCUI는 막대 밑에 깔린 요소도 눌린다고 보는데,
  /// 그 자리를 누르면 막대가 눌린다(위쪽은 상태 막대를 눌러 목록이 맨 위로 가고, 아래쪽은 막대의 단추가 눌린다).
  /// 하단 막대는 그 안의 단추·안내로 찾는다. 막대 안의 요소 자신은 그대로 누를 수 있다.
  func isClearOfBars(_ element: XCUIElement) -> Bool {
    guard element.exists, element.isHittable else { return false }
    let frame = element.frame
    let nav = nonanona.navigationBars.firstMatch
    if nav.exists, frame.minY < nav.frame.maxY { return false }
    let bar = ["pick-photos", "open-settlement", "items-apply", "items-propose", "items-problem"]
      .map { nonanona.descendants(matching: .any)[$0] }.filter(\.exists)
    if bar.contains(where: { $0.frame == frame }) { return true }
    return bar.allSatisfy { frame.maxY <= $0.frame.minY - 4 }
  }

  /// 글자 칸의 오른쪽 끝을 눌러 커서를 글자 끝에 둔다. 금액 칸은 오른쪽 정렬이라, 가운데를 누르면 커서가 글자 앞에 가서
  /// 지우기가 아무것도 지우지 못한다.
  func tapAtTextEnd(_ field: XCUIElement) {
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
  }

  func failureText(contains text: String) -> XCUIElement {
    nonanona.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  func snapshot(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}
