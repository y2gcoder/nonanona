import SwiftUI

/// 송금표 맨 위의 탑승권 요약 카드: 위에 상태 칩, 이름표와 핵심 금액, 뜯는 선(점선과 양쪽 홈), 그 아래 한 줄.
/// 바탕은 송금표 전용 하늘색(ADR-0017)이다. 송금표에만 쓰고, 다른 화면에서 뜯는 선을 흉내 내지 않는다.
/// 상태 칩은 따로 읽고(상태는 글자로 전달), 이름표와 금액은 합쳐 읽는다.
struct TransferPass<Artwork: View>: View {
  /// "미리보기 · 아직 확정 전", "정산 확정됨".
  let status: String
  /// "내가 보낼 돈".
  let label: String
  /// 서버 값을 그대로 쓴 문자열: "136,030원".
  let amount: String
  /// 뜯는 선 아래 한 줄: "받는 사람 다라", "다라에게 보내면 끝나요".
  let detail: String
  var statusIdentifier: String?
  var amountIdentifier: String?
  /// 오른쪽 위 그림 자리(비행기 친구). 꾸밈이라 화면 읽기에서 숨기고, 아주 큰 글자이거나 금액이 그림 옆 한 줄에 들어가지 않으면 뺀다.
  @ViewBuilder var artwork: Artwork

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private static var notch: CGFloat { 16 }

  var body: some View {
    VStack(alignment: .leading, spacing: Spacing.xs) {
      Text(status)
        .textRole(.status)
        .foregroundStyle(Palette.onSettlementSummary)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xs)
        .background(Palette.settlementSummaryChip, in: .rect(cornerRadius: Radius.radiusS))
        .accessibilityIdentifier(statusIdentifier ?? "")
      if dynamicTypeSize.isAccessibilitySize {
        amountBlock
      } else {
        // 금액이 그림 옆에 한 줄로 들어갈 때만 그림을 둔다. 그림 때문에 금액이 숫자 중간에서 줄을 바꾸지 않는다.
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: Spacing.s) {
            amountBlock.layoutPriority(1)
            Spacer(minLength: 0)
            artwork.frame(maxWidth: 96).accessibilityHidden(true)
          }
          amountBlock
        }
      }
      tear
      Text(detail).textRole(.bodyStrong).foregroundStyle(Palette.onSettlementSummary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Spacing.m)
    .background(Palette.settlementSummary)
    .clipShape(.rect(cornerRadius: Radius.radiusXl))
    .accessibilityElement(children: .contain)
  }

  private var amountBlock: some View {
    VStack(alignment: .leading, spacing: Spacing.xs) {
      Text(label).textRole(.supporting).foregroundStyle(Palette.onSettlementSummarySoft)
      Text(amount).textRole(.amountHero).foregroundStyle(Palette.onSettlementSummary)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.top, Spacing.s)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(amountIdentifier ?? "")
  }

  /// 카드 좌우 끝까지 긋는 점선과, 양 끝에서 화면 바탕색으로 뚫은 반원 홈. 카드 모서리 밖 절반은 잘린다.
  private var tear: some View {
    Rectangle()
      .fill(.clear)
      .frame(height: 2)
      .overlay {
        Line().stroke(Palette.onSettlementSummarySoft, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
      }
      .overlay(alignment: .leading) { notchCircle.offset(x: -Self.notch / 2) }
      .overlay(alignment: .trailing) { notchCircle.offset(x: Self.notch / 2) }
      .padding(.horizontal, -Spacing.m)
      .padding(.vertical, Spacing.s)
      .accessibilityHidden(true)
  }

  private var notchCircle: some View {
    Circle().fill(Palette.background).frame(width: Self.notch, height: Self.notch)
  }

  private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
      Path { path in
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
      }
    }
  }
}

#if DEBUG
  struct TransferPassSamples: View {
    var body: some View {
      VStack(spacing: Spacing.m) {
        TransferPass(
          status: "미리보기 · 아직 확정 전", label: "내가 보낼 돈", amount: "136,030원", detail: "받는 사람 다라"
        ) {
          PlaneFriend(art: .base, size: 72)
        }
        TransferPass(status: "정산 확정됨", label: "내가 보낼 돈", amount: "0원", detail: "보낼 돈이 없어요") {
          PlaneFriend(art: .lift, size: 72)
        }
      }
      .padding(Spacing.m)
    }
  }

  #Preview("라이트") { TransferPassSamples() }
  #Preview("다크") { TransferPassSamples().background(Palette.background).preferredColorScheme(.dark) }
  #Preview("큰 글자") { TransferPassSamples().dynamicTypeSize(.accessibility3) }
#endif
