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

  /// 하단 막대(`BottomBar`) 안에 있는 단추와 안내. 막대 바탕은 접근성 요소가 아니라 프레임을 직접 읽을 수 없다.
  static let bottomBarElements = [
    "bottom-bar-note", "pick-photos", "open-settlement", "settlement-finalize", "invite-primary",
    "review-confirm-error", "review-save-error",
    "review-save-retry", "review-confirm-hint", "review-confirm-next", "items-bar-note",
    "items-proposal-consent-changed", "items-proposal-failed", "items-proposal-sent", "items-apply", "items-propose",
  ]
  /// `BottomBar`의 위 여백(`Spacing.m`). 막대 바탕은 맨 위 요소보다 이만큼 위에서 시작한다.
  static let bottomBarTopPadding: CGFloat = 16
  /// 맨 위 요소가 글자일 때 더 올리는 거리. 글자 역할은 첫 줄 위에 행간 절반을 접근성 프레임 밖에 더한다(`TextRoleModifier`).
  /// 가장 큰 글자의 안내 문장에서 4pt였다(가로 AX5: 안내 프레임 윗변 187.3, 화면 기록의 막대 바탕 윗변 167.3). 넉넉히 6으로 둔다.
  static let bottomBarTextLeading: CGFloat = 6

  /// 하단 막대 바탕의 윗변(창 좌표). 막대가 없으면(키보드에 밀려 내려갔을 때 포함) nil.
  func bottomBarTop() -> CGFloat? {
    let bar = nonanona.descendants(matching: .any).matching(
      NSPredicate(format: "identifier IN %@", Self.bottomBarElements))
    let tops = bar.allElementsBoundByIndex.map {
      $0.frame.minY - Self.bottomBarTopPadding - ($0.elementType == .staticText ? Self.bottomBarTextLeading : 0)
    }
    return tops.min()
  }

  /// 상단 막대 아래부터 하단 막대 바탕 위까지(창 좌표). 막대가 없는 쪽은 창 끝까지. 넓은 창처럼 상단 막대가 여럿이면
  /// 그 화면의 막대를 `nav`로 넘긴다.
  func visibleBand(nav: XCUIElement? = nil) -> (top: CGFloat, bottom: CGFloat) {
    let window = nonanona.windows.firstMatch.frame
    let nav = nav ?? nonanona.navigationBars.firstMatch
    // 막대가 목록 끝 행이면(가로·큰 글자) 화면 밖에 있을 때도 프레임이 있다. 창 끝보다 아래면 막대가 없는 것과 같다.
    return (nav.exists ? nav.frame.maxY : window.minY, min(bottomBarTop() ?? window.maxY, window.maxY))
  }

  /// 상단 막대와 하단 막대에 가리지 않았는지. XCUI는 막대 밑에 깔린 요소도 눌린다고 보는데, 그 자리를 누르면 막대가 눌린다
  /// (위쪽은 상태 막대를 눌러 목록이 맨 위로 가고, 아래쪽은 막대의 단추가 눌린다). 막대 안의 요소 자신은 그대로 누를 수 있다.
  func isClearOfBars(_ element: XCUIElement, nav: XCUIElement? = nil) -> Bool {
    guard element.exists, element.isHittable else { return false }
    if Self.bottomBarElements.contains(element.identifier) { return true }
    let band = visibleBand(nav: nav)
    return element.frame.minY >= band.top - 0.5 && element.frame.maxY <= band.bottom + 0.5
  }

  /// 요소가 막대 밑에 있으면 행 왼쪽 여백을 눌러 모자란 만큼 끌고 놓는다(놓을 때 멈춰 있어 더 미끄러지지 않는다).
  /// 큰 글자에서는 한 번 넘기는 거리가 요소가 들어갈 틈(두 막대 사이 − 요소 높이)보다 길어 건너뛸 수 있다.
  /// 끌었으면 true, 자리를 모르거나(목록이 아직 만들지 않은 행) 이미 보이면 false.
  func drag(toward element: XCUIElement, in list: XCUIElement, nav: XCUIElement? = nil) -> Bool {
    guard element.exists, list.exists else { return false }
    let band = visibleBand(nav: nav)
    let frame = element.frame
    guard frame.height <= band.bottom - band.top else { return false }
    // 끄는 손가락은 창 아래 34pt(홈 표시 막대 자리) 위에 둔다. 거기서 시작한 끌기는 시스템이 가져가 목록이 움직이지 않는다
    // (막대가 목록 끝에 있는 가로·큰 글자에서는 두 막대 사이가 창 끝까지 내려온다).
    let lower = min(band.bottom, nonanona.windows.firstMatch.frame.maxY - 34)
    let room = lower - band.top - 24
    guard room > 0 else { return false }
    let shift: CGFloat
    if frame.maxY > band.bottom {
      shift = -min(frame.maxY - band.bottom + 12, room)
    } else if frame.minY < band.top {
      shift = min(band.top - frame.minY + 12, room)
    } else {
      return false
    }
    // 가로 화면의 왼쪽 끝은 안전 영역 밖(센서 자리)이라 거기서 시작한 끌기는 목록에 닿지 않는다(x 6, 39에서 움직이지 않았다).
    // 가로는 `scrollStep`과 같이 창 폭의 10%를 끈다.
    let window = nonanona.windows.firstMatch.frame
    let x = window.width > window.height ? window.width * 0.1 : list.frame.minX + 6
    let origin = nonanona.coordinate(withNormalizedOffset: .zero)
    let start = origin.withOffset(CGVector(dx: x, dy: (band.top + lower - shift) / 2))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: shift)), withVelocity: .slow,
      thenHoldForDuration: 0.4)
    return true
  }

  /// 목록을 한 번 넘긴다(`up`이면 아래 내용으로). 세로 화면은 목록의 swipe를 쓴다. 가로 화면은 swipe를 거듭해도 요소가 두 막대
  /// 사이로 오지 않은 실패가 있어(가로 AX5의 영수증 검토·품목 나누기), 두 막대 사이의 60%만큼 손가락으로 튕긴다. 손가락은 창 폭의
  /// 10%(안전 영역 안 행 왼쪽 여백)에 둔다.
  func scrollStep(_ list: XCUIElement, up: Bool, nav: XCUIElement? = nil) {
    let window = nonanona.windows.firstMatch.frame
    guard window.width > window.height else {
      if up { list.swipeUp(velocity: .slow) } else { list.swipeDown(velocity: .slow) }
      return
    }
    let band = visibleBand(nav: nav)
    let lower = min(band.bottom, window.maxY - 34)
    let distance = (lower - band.top) * 0.6
    guard distance > 0 else { return }
    let mid = (band.top + lower) / 2
    let start = nonanona.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: window.width * 0.1, dy: mid + (up ? distance : -distance) / 2))
    // 멈추지 않고 놓아 관성으로 더 넘긴다(긴 목록의 아래쪽 행은 만들어져야 자리를 알고, 자리를 알면 `drag`가 맞춘다).
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: up ? -distance : distance)),
      withVelocity: .fast, thenHoldForDuration: 0)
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
