import SwiftUI

/// 흰 바탕 목록(`plainDesignList`)의 섹션 제목. `Section` 머리를 쓰지 않으므로 제목 특성을 직접 달아
/// 화면 읽기의 제목 탐색(로터)으로 섹션 사이를 건너뛸 수 있게 한다.
struct SectionTitle: View {
  let title: String

  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).textRole(.sectionTitle).foregroundStyle(Palette.content).accessibilityAddTraits(.isHeader)
  }
}
