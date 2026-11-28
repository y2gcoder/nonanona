import SwiftUI

struct LoginSheet: View {
  let state: LoginState
  let providers: [SignInProvider]
  let testOnlyNotice: String?
  let onSignIn: (SignInProvider) -> Void
  let onCancel: () -> Void

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Spacing.m) {
          Text("여행방을 만들거나 초대를 수락하려면 로그인해요.").textRole(.bodyStrong)
          if let testOnlyNotice {
            StatusLabel(testOnlyNotice, role: .neutral)
              .accessibilityIdentifier("login-test-notice")
          }
          if providers.isEmpty {
            Text("지금은 로그인할 수 없어요.")
              .textRole(.body)
              .accessibilityIdentifier("login-unavailable")
          }
          VStack(spacing: Spacing.s) {
            ForEach(providers, id: \.self) { provider in
              providerButton(provider)
            }
          }
          .padding(.top, Spacing.s)
          switch state {
          case .signingIn:
            HStack(spacing: Spacing.s) {
              ProgressView()
              Text("로그인하는 중…").textRole(.supporting).foregroundStyle(Palette.contentSecondary)
            }
          // 다시 시도는 같은 제공자 버튼으로 한다. 제공자 원문은 보여 주지 않는다.
          case .failed(let failure):
            Text(failure.message)
              .textRole(.supporting)
              .foregroundStyle(Palette.error)
              .accessibilityIdentifier("login-failed")
          case .hidden, .choosing:
            EmptyView()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.m)
      }
      .background(Palette.background)
      .adaptiveContentMargins()
      .navigationTitle("로그인")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("취소", action: onCancel).disabled(state == .signingIn)
        }
      }
    }
    // 시트는 루트의 tint를 물려받지 않으므로 중립 팔레트를 다시 지정한다.
    .tint(Palette.ink)
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled(state == .signingIn)
  }

  /// 제공자 버튼은 각 제공자 모양을 따른다(Apple은 HIG의 검정/흰색, Google은 흰 바탕 테두리). 실제 연결 때 `SignInWithAppleButton`으로 바꾼다.
  @ViewBuilder
  private func providerButton(_ provider: SignInProvider) -> some View {
    switch provider {
    case .apple:
      Button(action: { onSignIn(.apple) }) {
        Label("Apple로 계속하기", systemImage: "apple.logo")
      }
      .buttonStyle(ProviderButtonStyle(provider: .apple))
      .disabled(state == .signingIn)
      .accessibilityIdentifier("login-apple")
    case .google:
      Button("Google로 계속하기") { onSignIn(.google) }
        .buttonStyle(ProviderButtonStyle(provider: .google))
        .disabled(state == .signingIn)
        .accessibilityIdentifier("login-google")
    }
  }
}

private struct ProviderButtonStyle: ButtonStyle {
  let provider: SignInProvider
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorScheme) private var colorScheme

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: Radius.radiusL)
    let (fill, text, edge): (Color, Color, Color) =
      switch (provider, colorScheme) {
      case (.apple, .dark): (.white, .black, .clear)
      case (.apple, _): (.black, .white, .clear)
      case (.google, _): (Palette.background, Palette.content, Palette.line)
      }
    configuration.label
      .textRole(.button)
      .foregroundStyle(text)
      .padding(.horizontal, Spacing.m)
      .frame(maxWidth: .infinity, minHeight: Size.buttonHeight)
      .background(fill, in: shape)
      .overlay { shape.strokeBorder(edge, lineWidth: 1) }
      .contentShape(shape)
      .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
  }
}

extension SignInFailure {
  fileprivate var message: String {
    switch self {
    case .network: "인터넷에 연결할 수 없어요. 연결을 확인하고 다시 시도해 주세요."
    case .unavailable: "지금은 로그인할 수 없어요. 잠시 후 다시 시도해 주세요."
    case .cancelled, .unknown: "로그인하지 못했어요. 다시 시도해 주세요."
    }
  }
}
