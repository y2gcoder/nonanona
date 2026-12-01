import SwiftUI

struct PendingInviteCard: View {
  let onOpen: () -> Void

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let large = dynamicTypeSize.isAccessibilitySize
    HStack(alignment: .top, spacing: Spacing.m) {
      CategoryIcon(.other, systemImage: "envelope.fill")
      VStack(alignment: .leading, spacing: Spacing.xs) {
        if large { status }
        Text("초대받은 여행방이 있어요").textRole(.rowTitle).foregroundStyle(Palette.content)
        Text("로그인하면 바로 참여할 수 있어요.").textRole(.supporting).foregroundStyle(Palette.contentSecondary)
        Button("초대 보기", action: onOpen)
          .buttonStyle(.textAction)
          .accessibilityIdentifier("pending-invite-open")
      }
      if !large {
        Spacer(minLength: Spacing.s)
        status
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, Spacing.s)
  }

  private var status: some View { StatusLabel("초대 대기 중", role: .attention) }
}

struct InviteView: View {
  let signedIn: Bool
  let join: JoinState
  let onLogin: () -> Void
  let onJoin: () -> Void

  @Environment(\.verticalSizeClass) private var verticalSizeClass

  var body: some View {
    ScrollView {
      VStack(spacing: Spacing.l) {
        MessageHeader(
          title: "여행방에 초대받았어요",
          message: signedIn ? "참여하면 일행과 지출을 함께 정리할 수 있어요." : "참여하려면 로그인해 주세요. 공유한 영수증 초안은 그대로 남아요."
        ) {
          // 낮은 가로 창에서는 장식을 접어 제목·안내·상태를 고정 막대 위 첫 화면에 남긴다.
          if verticalSizeClass != .compact {
            PlaneFriend(art: .page, size: 112)
          }
        }
        status
        switch join {
        case .joining:
          HStack(spacing: Spacing.s) {
            ProgressView()
            Text("참여하는 중…").textRole(.supporting).foregroundStyle(Palette.contentSecondary)
          }
        case .failed(let failure):
          Text(failure.message)
            .textRole(.supporting)
            .foregroundStyle(Palette.error)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("invite-failed")
        case .idle:
          EmptyView()
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, Spacing.m)
      .padding(.vertical, Spacing.xl)
    }
    .background(Palette.background)
    .adaptiveContentMargins()
    .navigationTitle("여행방 초대")
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier("invite-screen")
    // 만료되거나 쓸 수 없는 초대는 다시 시도해도 소용없으므로 막대를 두지 않는다.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if let action = primaryAction {
        BottomBar(note: nil) {
          Button(action.label, action: action.run)
            .disabled(join == .joining)
            .accessibilityIdentifier("invite-primary")
        }
      }
    }
  }

  @ViewBuilder private var status: some View {
    switch failure {
    case .inviteExpired: StatusLabel("초대 만료됨", role: .error)
    case .inviteInvalid: StatusLabel("쓸 수 없는 초대", role: .error)
    case .roomFinalized: StatusLabel("정산 확정된 여행방", role: .error)
    default: StatusLabel("초대 대기 중", role: .attention)
    }
  }

  private var failure: InviteAcceptFailure? {
    if case .failed(let failure) = join { failure } else { nil }
  }

  private var primaryAction: (label: String, run: () -> Void)? {
    switch (signedIn, failure) {
    case (_, .inviteExpired), (_, .inviteInvalid), (_, .roomFinalized): nil
    case (false, .sessionExpired): ("다시 로그인하기", onLogin)
    case (false, _): ("로그인하고 참여하기", onLogin)
    case (true, .some): ("다시 시도", onJoin)
    case (true, nil): ("참여하기", onJoin)
    }
  }
}

extension InviteAcceptFailure {
  fileprivate var message: String {
    switch self {
    case .sessionExpired: "로그인이 만료됐어요. 다시 로그인하면 이어서 참여해요."
    case .inviteExpired: "초대 링크가 만료됐어요. 방장에게 새 링크를 요청해 주세요."
    case .inviteInvalid: "이 초대 링크는 쓸 수 없어요. 방장에게 새 링크를 요청해 주세요."
    case .roomFinalized: "정산이 이미 확정된 여행방이라 새로 참여할 수 없어요. 방장에게 확인해 주세요."
    case .network: "인터넷에 연결할 수 없어요. 연결을 확인하고 다시 시도해 주세요."
    case .unavailable: "지금은 여행방에 참여할 수 없어요. 잠시 후 다시 시도해 주세요."
    case .unknown: "참여하지 못했어요. 다시 시도해 주세요."
    }
  }
}

struct TripRoomView: View {
  let room: TripRoom
  let localDraftCount: Int

  var body: some View {
    List {
      StatusLabel("참여함", role: .positive)
        .accessibilityIdentifier("room-status")
        .plainListRow(vertical: Spacing.s)
      MemberLine(
        members: room.members.enumerated().map { index, member in
          .init(id: "\(index)", name: member.displayName, isHost: member.isHost, isMe: !member.isHost && member.isMe)
        }
      )
      .plainListRow(vertical: Spacing.s)
      if localDraftCount > 0 {
        SectionBand().plainListRow(edgeToEdge: true, vertical: Spacing.s)
        Text("영수증 초안 \(localDraftCount)장은 아직 이 기기에만 있어요.")
          .textRole(.supporting).foregroundStyle(Palette.contentSecondary)
          .plainListRow(vertical: Spacing.s)
      }
    }
    .plainDesignList()
    .adaptiveContentMargins()
    .navigationTitle(room.name)
    .accessibilityIdentifier("room-screen")
  }
}
