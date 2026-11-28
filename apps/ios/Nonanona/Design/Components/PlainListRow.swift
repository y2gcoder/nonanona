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
