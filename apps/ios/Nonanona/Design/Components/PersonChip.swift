import SwiftUI

/// 낼 사람을 고르는 알약 칩. 고르면 네이비 바탕에 체크를 붙여, 색만으로 고름을 알리지 않는다.
/// 켜고 끄는 `Toggle`이라 화면 읽기와 UI 테스트가 켬·끔 값을 그대로 받는다.
/// 여러 칩은 `FlowLayout`으로 잇고, 묶음에 "○○을 낼 사람" 이름을 붙인다.
struct PersonChip: View {
  let name: String
  @Binding var isOn: Bool

  init(_ name: String, isOn: Binding<Bool>) {
    self.name = name
    self._isOn = isOn
  }

  var body: some View {
    Toggle(name, isOn: $isOn).toggleStyle(PersonChipStyle())
  }
}

private struct PersonChipStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    let on = configuration.isOn
    HStack(spacing: Spacing.xs) {
      if on {
        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).accessibilityHidden(true)
      }
      configuration.label.textRole(.chip)
    }
    .foregroundStyle(on ? Palette.onInk : Palette.content)
    .padding(.horizontal, Spacing.m)
    .frame(minHeight: Size.touchMin)
    .background(on ? Palette.ink : Palette.container, in: .capsule)
    .contentShape(.capsule)
    .onTapGesture { configuration.isOn.toggle() }
  }
}

#if DEBUG
  struct PersonChipSamples: View {
    @State private var selected: Set<String> = ["다라"]

    var body: some View {
      VStack(alignment: .leading, spacing: Spacing.s) {
        Text("명란 우동을 낼 사람").textRole(.supporting).foregroundStyle(Palette.contentSecondary)
        FlowLayout {
          ForEach(["가나", "다라", "마바", "사아"], id: \.self) { name in
            PersonChip(
              name,
              isOn: Binding(
                get: { selected.contains(name) },
                set: { if $0 { selected.insert(name) } else { selected.remove(name) } }))
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("명란 우동을 낼 사람")
      }
      .padding(Spacing.m)
    }
  }

  #Preview("라이트") { PersonChipSamples() }
  #Preview("다크") { PersonChipSamples().background(Palette.background).preferredColorScheme(.dark) }
  #Preview("큰 글자") { PersonChipSamples().dynamicTypeSize(.accessibility3) }
#endif
