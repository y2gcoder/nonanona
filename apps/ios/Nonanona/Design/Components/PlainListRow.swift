import SwiftUI

extension View {
  /// 흰 바탕 목록(`List`)을 디자인 모양으로 둔다: 구분선·카드 없이 `background` 바탕, 섹션은 `SectionBand`로 나눈다.
  /// 고른 행 강조와 당겨서 새로 고침처럼 `List`가 주는 동작은 그대로 쓴다.
  /// 행 최소 높이는 없앤다. 8pt 띠 행이 시스템 최소 높이로 부풀지 않고 위아래 간격이 행 여백(`vertical`)대로 남는다.
  /// 누르는 행은 각자 `rowMin`·`touchMin`을 지킨다.
  func plainDesignList() -> some View {
    listStyle(.plain)
      .environment(\.defaultMinListRowHeight, 0)
      .scrollContentBackground(.hidden)
      .background(Palette.background)
  }

  /// `plainDesignList` 안의 한 행. 화면 좌우 여백은 `space-m`이고, `SectionBand`처럼 끝까지 닿는 행은 `edgeToEdge`로 둔다.
  /// 행 바탕을 정하면 시스템의 고른 행 강조가 가려지므로, 고를 수 있는 행은 `selected`로 강조를 대신 그린다.
  func plainListRow(edgeToEdge: Bool = false, vertical: CGFloat = 0, selected: Bool = false) -> some View {
    listRowInsets(
      EdgeInsets(
        top: vertical, leading: edgeToEdge ? 0 : Spacing.m, bottom: vertical, trailing: edgeToEdge ? 0 : Spacing.m)
    )
    .listRowSeparator(.hidden)
    .listRowBackground(selected ? Palette.container : Palette.background)
  }
}

extension View {
  /// 가로 휴대폰(높이 compact)에서 키보드가 다 뜨거나, 키보드가 뜬 채 다른 칸으로 옮기거나, 입력으로 화면이 바뀌면 초점이 있는 글자 칸 자체를 키보드와
  /// 그 위 "완료" 줄 위로 넘긴다. 시스템은 칸이 조금이라도 보이면 더 넘기지 않고(보통 글자 가로의 금액 칸), 행 맨 위를 맞추면
  /// 행 위쪽 내용(원문, 큰 글자에서 위로 쌓인 이름 칸)이 칸을 다시 키보드 밑으로 밀었다(가로 AX5 품목 줄).
  /// 칸이 남은 높이보다 크면 칸 위쪽을 보이는 영역 맨 위에 맞춘다.
  func revealsFocusedField() -> some View { modifier(RevealFocusedField()) }
}

private struct RevealFocusedField: ViewModifier {
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @State private var focus = FocusedField()

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
        focus.field = note.object as? UITextField
        reveal()
      }
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
        focus.keyboard = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        reveal()
      }
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
        focus.keyboard = nil
      }
      // 입력으로 칸 위쪽 행이 바뀌면(품목 합이 맞아 차이 안내가 사라짐) 목록 위치는 그대로라 칸이 밀려 올라간다. 화면이 바뀐 뒤 다시 맞춘다.
      .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { _ in
        DispatchQueue.main.async { reveal() }
      }
  }

  private func reveal() {
    guard verticalSizeClass == .compact, let field = focus.field, field.isFirstResponder, let window = field.window
    else { return }
    var ancestor = field.superview
    while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
    guard let list = ancestor as? UIScrollView else { return }
    // 넘기면 새로 보이는 행의 높이를 실제로 재며 칸의 자리가 바뀔 수 있다. 다시 재서 맞추기를 몇 번 한다.
    for _ in 0..<3 {
      guard let y = Self.offset(revealing: field, in: list, window: window, keyboard: focus.keyboard) else { return }
      // 움직이며 넘기지 않는다. 칸을 옮기면 초점 시작과 키보드 바뀜이 잇달아 와서, 움직이는 중의 위치로 다시 재면 두 번 넘겼다.
      list.setContentOffset(CGPoint(x: list.contentOffset.x, y: y), animated: false)
      list.layoutIfNeeded()
    }
  }

  /// 칸이 보이는 영역(상단 막대 아래, 키보드와 "완료" 줄 위) 안에 들어오는 목록 위치. 이미 들어와 있으면 nil.
  private static func offset(revealing field: UITextField, in list: UIScrollView, window: UIWindow, keyboard: CGRect?)
    -> CGFloat?
  {
    // 글자 칸(UITextField)은 글자 한 줄 높이이고, 보이는 입력 상자는 그 가운데에 두고 위아래로 늘린 `Size.inputHeight` 이상이다
    // (`InputFrame`). 상자 전체를 맞춘다.
    let text = field.convert(field.bounds, to: list)
    let rect = text.insetBy(dx: 0, dy: -max(0, Size.inputHeight - text.height) / 2)
    let inset = list.adjustedContentInset
    let top = list.contentOffset.y + inset.top
    var bottom = list.contentOffset.y + list.bounds.height - inset.bottom
    if let keyboard {
      // 키보드 프레임(화면 좌표)에는 그 위 "완료" 줄이 들어 있다.
      bottom = min(bottom, window.screen.coordinateSpace.convert(keyboard, to: list).minY)
    }
    let shift: CGFloat
    if rect.height > bottom - top || rect.minY < top - 0.5 {
      shift = rect.minY - top
    } else if rect.maxY > bottom + 0.5 {
      shift = rect.maxY - bottom
    } else {
      return nil
    }
    guard abs(shift) >= 0.5 else { return nil }
    let lowest = max(-inset.top, list.contentSize.height + inset.bottom - list.bounds.height)
    let y = min(max(list.contentOffset.y + shift, -inset.top), lowest)
    #if DEBUG
      debugLayoutLog.debug(
        "reveal field \(rect.debugDescription, privacy: .public) visible \(top)-\(bottom) offset \(list.contentOffset.y) -> \(y) content \(list.contentSize.height)"
      )
    #endif
    return y
  }
}

/// 초점이 있는 글자 칸과 떠 있는 키보드의 프레임. 칸은 화면이 붙잡지 않는다.
@MainActor
private final class FocusedField {
  weak var field: UITextField?
  var keyboard: CGRect?
}
