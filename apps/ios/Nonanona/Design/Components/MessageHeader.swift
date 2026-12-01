import SwiftUI

/// 화면 가운데 큰 문장과 설명. 초대, 빈 화면, 완료 화면의 머리에 쓴다.
/// `artwork`는 문장 위 그림 자리(비행기 친구)다. 비우면 자리도 남기지 않고, 아주 큰 글자에서는 빼서 문장을 먼저 보인다.
struct MessageHeader<Artwork: View>: View {
  let title: String
  var message: String?
  @ViewBuilder var artwork: Artwork

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(spacing: Spacing.m) {
      if !dynamicTypeSize.isAccessibilitySize {
        artwork.accessibilityHidden(true)
      }
      VStack(spacing: Spacing.s) {
        Text(title).textRole(.heading).foregroundStyle(Palette.content)
        if let message {
          Text(message).textRole(.body).foregroundStyle(Palette.contentSecondary)
        }
      }
      .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
  }
}

extension MessageHeader where Artwork == EmptyView {
  init(title: String, message: String? = nil) {
    self.init(title: title, message: message) { EmptyView() }
  }
}

#if DEBUG
  struct MessageHeaderSamples: View {
    var body: some View {
      VStack(spacing: Spacing.l) {
        MessageHeader(title: "여행방에 초대받았어요", message: "참여하면 일행과 지출을 함께 정리할 수 있어요.") {
          PlaneFriend(art: .page, size: 112)
        }
        MessageHeader(title: "아직 초안이 없어요", message: "사진 앱에서 영수증을 공유하거나 사진을 골라 주세요.")
      }
      .padding(Spacing.m)
    }
  }

  #Preview("라이트") { MessageHeaderSamples() }
  #Preview("다크") { MessageHeaderSamples().background(Palette.background).preferredColorScheme(.dark) }
  #Preview("큰 글자") { MessageHeaderSamples().dynamicTypeSize(.accessibility3) }
#endif
