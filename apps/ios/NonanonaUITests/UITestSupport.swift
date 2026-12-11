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

  /// 화면 아래에 고정한 하단 막대(`BottomBar`)들의 실제 프레임. 막대 바탕 전체가 `bottom-bar` 묶음이다. 목록 끝 행으로 둔
  /// 막대(`bottom-bar-inline`)는 목록 내용이라 여기 없다. 넓은 창에서는 목록 열과 상세 열에 막대가 하나씩 있을 수 있다.
  func pinnedBottomBars() -> [XCUIElement] {
    nonanona.descendants(matching: .any).matching(identifier: "bottom-bar").allElementsBoundByIndex
  }

  /// 요소가 속한 목록. 넓은 창에서는 목록 열과 상세 열에 목록이 하나씩 있다. 요소의 가로 가운데를 품은 목록을 고르고(`ids`의
  /// 목록을 먼저 본다), 요소를 아직 모르면(목록이 행을 만들기 전) `ids` 중 있는 목록, 없으면 첫 목록이다.
  func list(containing element: XCUIElement, preferring ids: [String]) -> XCUIElement {
    let preferred = ids.map { nonanona.collectionViews[$0] }.filter(\.exists)
    if element.exists {
      let mid = element.frame.midX
      let lists = preferred + nonanona.collectionViews.allElementsBoundByIndex
      if let owner = lists.first(where: { $0.frame.minX <= mid && mid <= $0.frame.maxX }) { return owner }
    }
    return preferred.first ?? nonanona.collectionViews.firstMatch
  }

  /// `list`가 내용을 보이는 영역(창 좌표): 그 목록의 프레임 안에서 상단 막대 아래부터 고정 하단 막대 위까지. 막대는 대상
  /// `element`와 가로로 겹치는 것만 따진다(요소를 모르면 목록과 겹치는 것). 넓은 창에서는 상세 목록이 창 폭 전체이고 목록 열이
  /// 그 위에 떠 있어, 목록 열의 막대("사진 고르기")는 상세 열의 요소를 가리지 않는다. `list`가 없으면 창 전체를 목록으로 본다.
  /// 요소를 모를 때(목록이 그 행을 아직 만들기 전) 막대는 그 막대를 가로로 품은 가장 좁은 목록(막대의 열)이 `list`를 품을 때만
  /// 센다. 창 폭 전체인 상세 목록에 목록 열의 막대를 세면 넘길 영역이 상단 막대와 그 막대 사이로 줄어든다(가장 큰 글자·가로 넓은
  /// 창에서 36pt라 한 번에 21pt씩만 넘겨 금액 칸에 닿지 못했다, #140).
  func visibleArea(of list: XCUIElement? = nil, for element: XCUIElement? = nil) -> CGRect {
    let window = nonanona.windows.firstMatch.frame
    let area = (list.flatMap { $0.exists ? $0.frame : nil } ?? window).intersection(window)
    let target = element.flatMap { $0.exists ? $0.frame : nil }
    let column = target ?? area
    func overlaps(_ frame: CGRect) -> Bool { frame.minX < column.maxX && frame.maxX > column.minX }
    func within(_ inner: CGRect, _ outer: CGRect) -> Bool {
      outer.minX <= inner.minX + 0.5 && inner.maxX <= outer.maxX + 0.5
    }
    func covers(_ bar: CGRect) -> Bool {
      guard overlaps(bar) else { return false }
      let lists = nonanona.collectionViews.allElementsBoundByIndex.map(\.frame)
      guard target == nil, let owner = lists.filter({ within(bar, $0) }).min(by: { $0.width < $1.width }) else {
        return true
      }
      return within(area, owner)
    }
    let navBottom = nonanona.navigationBars.allElementsBoundByIndex.map(\.frame).filter(overlaps).map(\.maxY).max()
    let barTop = pinnedBottomBars().map(\.frame).filter(covers).map(\.minY).min()
    let top = max(area.minY, navBottom ?? area.minY)
    let bottom = min(area.maxY, barTop ?? area.maxY)
    return CGRect(x: area.minX, y: top, width: area.width, height: max(0, bottom - top))
  }

  /// 상단 막대와 고정 하단 막대에 가리지 않고 눌 수 있는지. XCUI는 막대 밑에 깔린 요소도 눌린다고 보는데, 그 자리를 누르면
  /// 막대가 눌린다(위쪽은 상태 막대를 눌러 목록이 맨 위로 가고, 아래쪽은 막대의 단추가 눌린다).
  /// 고정 막대 묶음 안의 안내·단추는 그 막대가 창 안에 다 있을 때 누를 수 있다(막대 밑에 깔린 목록 행은 막대 프레임 안에 있어도
  /// 막대의 자식이 아니다). 나머지는 `list`가 보이는 영역 안에 다 들어와야 한다.
  func isClearOfBars(_ element: XCUIElement, in list: XCUIElement? = nil) -> Bool {
    guard element.exists, element.isHittable else { return false }
    let frame = element.frame
    let window = nonanona.windows.firstMatch.frame.insetBy(dx: -0.5, dy: -0.5)
    let id = element.identifier
    if !id.isEmpty, let bar = pinnedBottomBars().first(where: { $0.descendants(matching: .any)[id].exists }) {
      return window.contains(bar.frame) && bar.frame.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }
    return visibleArea(of: list, for: element).insetBy(dx: -0.5, dy: -0.5).contains(frame)
  }

  /// `list`를 끄는 손가락의 가로 자리. 가로 화면의 왼쪽 끝은 안전 영역 밖(센서 자리)이라 거기서 시작한 끌기는 목록을
  /// 움직이지 않는다(부품 모음 가로 실험: x 6·39는 0pt, 70·100·437은 90pt). 가로는 그 목록 영역의 가운데, 세로는 목록 왼쪽
  /// 여백(행 내용 바깥)을 끈다.
  private func dragX(in area: CGRect) -> CGFloat {
    let window = nonanona.windows.firstMatch.frame
    return window.width > window.height ? area.midX : area.minX + 6
  }

  /// 요소가 막대 밑에 있으면 모자란 만큼 끌고 놓는다(놓을 때 멈춰 있어 더 미끄러지지 않는다).
  /// 큰 글자에서는 한 번 넘기는 거리가 요소가 들어갈 틈(두 막대 사이 − 요소 높이)보다 길어 건너뛸 수 있다.
  /// 끌어서 요소가 움직였으면 true, 자리를 모르거나(목록이 아직 만들지 않은 행) 이미 보이거나 움직이지 않았으면 false. 손가락은 보이는 영역의 위아래 10% 안쪽에
  /// 두어 상태 막대·홈 표시 막대 자리에서 시작하지 않는다.
  func drag(toward element: XCUIElement, in list: XCUIElement) -> Bool {
    guard element.exists, list.exists else { return false }
    let area = visibleArea(of: list, for: element)
    let frame = element.frame
    guard frame.height <= area.height else { return false }
    let margin = area.height * 0.1
    let room = area.height - 2 * margin
    guard room > 0 else { return false }
    let shift: CGFloat
    if frame.maxY > area.maxY {
      shift = -min(frame.maxY - area.maxY + 12, room)
    } else if frame.minY < area.minY {
      shift = min(area.minY - frame.minY + 12, room)
    } else {
      return false
    }
    let start = nonanona.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: dragX(in: area), dy: area.midY - shift / 2))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: shift)), withVelocity: .slow,
      thenHoldForDuration: 0.4)
    // 큰 제목 화면은 짧은 끌기를 제목 접기로 쓰고 놓으면 되돌아가 목록이 그대로다(홈의 초안 행, 37pt). 움직이지 않았으면
    // false를 돌려 부른 쪽이 넘기기(`scrollStep`)를 하게 한다.
    return element.exists && abs(element.frame.minY - frame.minY) >= 1
  }

  /// 목록을 한 번 넘긴다(`up`이면 아래 내용으로). 세로 화면은 목록의 swipe를 쓴다. 가로 화면은 목록의 swipe가 목록을 움직이지
  /// 않아(부품 모음 가로 실험: 0pt) 보이는 영역의 60%만큼 손가락으로 튕긴다(관성으로 더 넘기고, 자리를 알면 `drag`가 맞춘다).
  func scrollStep(_ list: XCUIElement, up: Bool) {
    let window = nonanona.windows.firstMatch.frame
    guard window.width > window.height else {
      if up { list.swipeUp(velocity: .slow) } else { list.swipeDown(velocity: .slow) }
      return
    }
    let area = visibleArea(of: list)
    let distance = area.height * 0.6
    guard distance > 0 else { return }
    let start = nonanona.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: dragX(in: area), dy: area.midY + (up ? distance : -distance) / 2))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: up ? -distance : distance)),
      withVelocity: .fast, thenHoldForDuration: 0)
  }

  @discardableResult
  func scrollTo(
    _ element: XCUIElement, preferring lists: [String], attempts: (up: Int, down: Int) = (30, 50),
    settleDelay: TimeInterval = 0.8, dismissKeyboardWhenScrolling: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    for direction in Array(repeating: true, count: attempts.up) + Array(repeating: false, count: attempts.down) {
      let list = self.list(containing: element, preferring: lists)
      if isClearOfBars(element, in: list) { return element }
      if dismissKeyboardWhenScrolling, nonanona.keyboards.firstMatch.exists,
        nonanona.buttons["keyboard-done"].firstMatch.exists
      {
        nonanona.buttons["keyboard-done"].firstMatch.tap()
        continue
      }
      if !drag(toward: element, in: list) {
        scrollStep(list, up: direction)
      }
      // 목록이 멈춘 뒤에 누른다(움직이는 목록의 첫 탭은 스크롤만 멈춘다).
      Thread.sleep(forTimeInterval: settleDelay)
    }
    let list = self.list(containing: element, preferring: lists)
    XCTAssertTrue(
      isClearOfBars(element, in: list),
      "\(element) not reachable: \(element.exists ? element.frame.debugDescription : "not in accessibility tree")"
        + " in \(visibleArea(of: list, for: element))", file: file, line: line)
    return element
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
