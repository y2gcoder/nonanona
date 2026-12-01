import Darwin
import SwiftUI
import Testing
import UIKit

@testable import Nonanona

/// 흰 바탕 목록은 `Section` 머리를 쓰지 않는다. 화면 읽기가 실제로 받는 접근성 요소에서
/// 섹션 제목이 제목 특성을 갖는지, 합쳐 읽는 지출 행이 제목 → 금액·상태 → 근거 순서인지 본다.
@Suite(.serialized)
@MainActor
struct ListAccessibilityTests {
  private static let host = LedgerMember(id: MemberID(value: "h"), displayName: "다라", isHost: true)
  private static let member = LedgerMember(id: MemberID(value: "m"), displayName: "가나", isHost: false)

  private static let ledger = RoomLedger(
    tripID: TripID(value: "t"), name: "가상 여행", isFinalized: false, revision: 1, isHost: false, me: member.id,
    members: [host, member],
    expenses: [
      LedgerExpense(
        id: "e", version: 1, isManual: true, uploadedBy: member.id, date: "2026-11-08", amountMinor: 3500,
        currency: "JPY", merchant: "가상 라멘", status: .included, payer: host.id, krwAmount: 31500,
        krwBasis: .verifiedCharge,
        shares: [ShareLine(member: host.id, krw: 15750), ShareLine(member: member.id, krw: 15750)])
    ])

  @Test func ledgerSectionTitlesAreHeaders() async throws {
    let nodes = try await accessibilityNodes(until: { nodes in
      let labels = nodes.map(\.label)
      return labels.contains("일행") && labels.contains("지출")
    }) {
      NavigationStack {
        RoomLedgerView(
          ledger: Self.ledger, localDraftCount: 0, loading: false, failure: nil, onReview: { _ in },
          onSettlement: {}, onRefresh: {})
      }
    }
    let headers = nodes.filter { $0.traits.contains(.header) }.map(\.label)
    #expect(headers.contains("일행"), "\(headers)")
    #expect(headers.contains("지출"), "\(headers)")
  }

  @Test func tripListTitleIsHeader() async throws {
    let trip = TripSummary(id: TripID(value: "t"), name: "가상 여행", isHost: true, isFinalized: false)
    let nodes = try await accessibilityNodes(until: { $0.contains { $0.label == "여행방" } }) {
      List { TripListSection(trips: [trip], failure: nil, onOpen: { _ in }) }.plainDesignList()
    }
    #expect(nodes.contains { $0.label == "여행방" && $0.traits.contains(.header) }, "\(nodes.map(\.label))")
  }

  @Test func expenseRowReadsAmountAndStatusBeforePayerAndShares() async throws {
    let title = "가상 라멘"
    let nodes = try await accessibilityNodes(until: { $0.contains { $0.label.hasPrefix(title) } }) {
      NavigationStack {
        RoomLedgerView(
          ledger: Self.ledger, localDraftCount: 0, loading: false, failure: nil, onReview: { _ in },
          onSettlement: {}, onRefresh: {})
      }
    }
    let row = try #require(nodes.first { $0.label.hasPrefix(title) }, "\(nodes.map(\.label))").label
    let amount = 3500.formatted(.number.grouping(.automatic))
    let order = [title, "\(amount) JPY", "포함", "2026-11-08", "결제 다라", "부담 다라"].map {
      row.range(of: $0)?.lowerBound
    }
    #expect(!order.contains(nil), "\(row)")
    #expect(order.compactMap { $0 } == order.compactMap { $0 }.sorted(), "\(row)")
  }

  /// 사람 칩은 화면 읽기에 켜고 끄는 단추로 읽히고, 고름이 값으로 간다(색과 체크만으로 알리지 않는다).
  /// 화면 읽기의 두 번 탭(접근성 활성화)으로 켜고 끈다.
  @Test func personChipReadsAsToggleWithState() async throws {
    final class Picked { var names: Set<String> = ["다라"] }
    let picked = Picked()
    func binding(_ name: String) -> Binding<Bool> {
      Binding(
        get: { picked.names.contains(name) },
        set: { if $0 { picked.names.insert(name) } else { picked.names.remove(name) } })
    }
    let nodes = try await accessibilityNodes(until: { $0.contains { $0.label == "다라" } }) {
      HStack {
        PersonChip("가나", isOn: binding("가나"))
        PersonChip("다라", isOn: binding("다라"))
      }
    }
    let off = try #require(nodes.first { $0.label == "가나" }, "\(nodes.map(\.label))")
    let on = try #require(nodes.first { $0.label == "다라" }, "\(nodes.map(\.label))")
    #expect(off.traits.contains(.toggleButton) && on.traits.contains(.toggleButton))
    #expect(off.value == "0" && on.value == "1", "\(String(describing: off.value)) \(String(describing: on.value))")
    #expect(off.object.accessibilityActivate())
    #expect(on.object.accessibilityActivate())
    #expect(picked.names == ["가나"], "activation switches each chip: \(picked.names)")
  }

  private static let third = LedgerMember(id: MemberID(value: "x"), displayName: "마바", isHost: false)

  /// 송금표 화면. 서버 값(송금·합계·예상액)은 시험이 정한 그대로 그린다.
  private static func settlement(
    me: LedgerMember, transfers: [Transfer], estimatedKRW: Int = 0, pendingCount: Int = 0,
    fxCorrectionIDs: [String] = [], finalized: Bool = false
  ) -> some View {
    let ledger = RoomLedger(
      tripID: TripID(value: "t"), name: "가상 여행", isFinalized: finalized, revision: 1, isHost: me.isHost, me: me.id,
      members: [host, member, third], expenses: [])
    let preview = SettlementPreview(
      revision: 1, isFinalized: false, ready: pendingCount == 0 && fxCorrectionIDs.isEmpty, pendingCount: pendingCount,
      includedTotalKRW: 51_377, transfers: transfers, excluded: [], estimatedTotalKRW: estimatedKRW,
      fxCorrectionIDs: fxCorrectionIDs)
    let final = FinalSettlement(
      id: "f0000000-0000-0000-0000-000000000000", version: 1, finalizedAt: "2026-11-30T06:00:00Z", reviewedRevision: 1,
      ruleVersion: "v2", snapshotSHA256: "abcdef0123456789", members: [host, member, third], expenses: [],
      includedTotalKRW: 51_377, transfers: transfers, excluded: [], estimatedTotalKRW: estimatedKRW)
    return NavigationStack {
      SettlementView(
        ledger: ledger, preview: finalized ? nil : preview, final: finalized ? final : nil, state: nil,
        refreshed: false, onFinalize: {}, onRefresh: {})
    }
  }

  private static func settlementNodes(_ view: some View) async throws -> [AccessibilityNode] {
    try await accessibilityNodes(until: { $0.contains { $0.label.hasPrefix("함께 쓴 돈") } }) { view }
  }

  /// 다라가 실제 원화(다라·가나)와 기준환율 예상 원화(다라·마바)를 냈다. 가나의 송금은 예상이 아닌데,
  /// 서버 송금에는 사람마다의 예상 여부가 없으므로 카드 이름표에 "예상 포함"을 붙이지 않는다. 방 전체 예상액은 요약 행에 남는다.
  @Test func settlementPassDoesNotCallMySendEstimatedFromRoomEstimate() async throws {
    let transfers = [
      Transfer(from: Self.member.id, to: Self.host.id, krw: 19_000),
      Transfer(from: Self.third.id, to: Self.host.id, krw: 5_776),
    ]
    let labels = try await Self.settlementNodes(
      Self.settlement(me: Self.member, transfers: transfers, estimatedKRW: 11_551)
    ).map(\.label)
    #expect(labels.contains("미리보기 · 아직 확정 전"), "\(labels)")
    #expect(labels.contains("내가 보낼 돈, 19,000원"), "\(labels)")
    #expect(!labels.contains { $0.contains("예상 포함") }, "\(labels)")
    #expect(labels.contains("이 중 예상 금액(기준환율), 11,551원"), "\(labels)")
    #expect(labels.contains("가나 → 다라, 19,000원"), "\(labels)")
  }

  /// 확정이 막힌 미리보기(확인 필요·환율 정정)는 받는 사람만 알리고 보내라고 하지 않는다. 받는 사람이 여럿이면 모두 적는다.
  @Test func blockedPreviewNamesRecipientsWithoutAskingToSend() async throws {
    let transfers = [
      Transfer(from: Self.member.id, to: Self.host.id, krw: 10_000),
      Transfer(from: Self.member.id, to: Self.third.id, krw: 2_500),
    ]
    let labels = try await Self.settlementNodes(
      Self.settlement(me: Self.member, transfers: transfers, pendingCount: 1, fxCorrectionIDs: ["e"])
    ).map(\.label)
    #expect(labels.contains("내가 보낼 돈, 12,500원"), "\(labels)")
    #expect(labels.contains("받는 사람 다라·마바"), "\(labels)")
    #expect(!labels.contains { $0.contains("보내면 끝나요") }, "\(labels)")
    #expect(labels.contains { $0.hasPrefix("확인 필요 지출 1건") }, "\(labels)")
    #expect(labels.contains("기준환율이 정정된 예상 금액 1건이 있어 확정할 수 없어요."), "\(labels)")
  }

  /// 확정본은 보낼 사람에게 송금을 안내한다.
  @Test func finalPassTellsWhoToSendTo() async throws {
    let transfer = Transfer(from: Self.member.id, to: Self.host.id, krw: 25_688)
    let labels = try await Self.settlementNodes(
      Self.settlement(me: Self.member, transfers: [transfer], finalized: true)
    ).map(\.label)
    #expect(labels.contains("정산 확정됨"), "\(labels)")
    #expect(labels.contains("내가 보낼 돈, 25,688원"), "\(labels)")
    #expect(labels.contains("다라에게 보내면 끝나요"), "\(labels)")
  }

  /// 탑승권 아래 송금 목록은 보이는 "송금" 제목(화면 읽기 제목)으로 시작하고, 행은 제목 뒤에 기존 문구로 읽힌다.
  @Test func transfersStartWithHeaderThenRows() async throws {
    let transfer = Transfer(from: Self.member.id, to: Self.host.id, krw: 25_688)
    let nodes = try await Self.settlementNodes(Self.settlement(me: Self.host, transfers: [transfer]))
    let labels = nodes.map(\.label)
    let header = try #require(nodes.firstIndex { $0.label == "송금" }, "\(labels)")
    #expect(nodes[header].traits.contains(.header))
    let row = try #require(labels.firstIndex(of: "가나 → 다라, 25,688원"), "\(labels)")
    let total = try #require(labels.firstIndex(of: "함께 쓴 돈, 51,377원"), "\(labels)")
    #expect(header < row && row < total, "\(labels)")
    #expect(labels.contains("내가 보낼 돈, 0원") && labels.contains("보낼 돈이 없어요"), "\(labels)")
  }

  /// 비행기 친구는 꾸밈이다. 송금표 미리보기·확정본과 초대 화면에서 화면 읽기가 그림 요소를 받지 않는다.
  @Test(arguments: [false, true])
  func settlementFriendIsHiddenFromVoiceOver(finalized: Bool) async throws {
    let transfer = Transfer(from: Self.member.id, to: Self.host.id, krw: 25_688)
    let nodes = try await Self.settlementNodes(
      Self.settlement(me: Self.member, transfers: [transfer], finalized: finalized))
    #expect(nodes.contains { $0.label == "내가 보낼 돈, 25,688원" }, "\(nodes.map(\.label))")
    #expect(!nodes.contains { $0.traits.contains(.image) || $0.label.contains("Friend") }, "\(nodes.map(\.label))")
  }

  @Test func inviteFriendIsHiddenFromVoiceOver() async throws {
    let nodes = try await accessibilityNodes(until: { $0.contains { $0.label == "여행방에 초대받았어요" } }) {
      NavigationStack { InviteView(signedIn: true, join: .idle, onLogin: {}, onJoin: {}) }
    }
    #expect(!nodes.contains { $0.traits.contains(.image) || $0.label.contains("Friend") }, "\(nodes.map(\.label))")
  }

  /// 송금이 하나도 없으면 제목 아래 빈 목록 문구가 그대로 보인다.
  @Test func emptyTransfersKeepHeaderAndEmptyText() async throws {
    let nodes = try await Self.settlementNodes(Self.settlement(me: Self.member, transfers: []))
    let labels = nodes.map(\.label)
    let header = try #require(nodes.firstIndex { $0.label == "송금" && $0.traits.contains(.header) }, "\(labels)")
    let empty = try #require(labels.firstIndex(of: "보낼 돈이 없어요."), "\(labels)")
    #expect(header < empty, "\(labels)")
  }

  @Test func myTransfersSumsOnlyMyServerTransfersAndNamesEachRecipientOnce() {
    let names = ["h": "다라", "m": "가나", "x": "마바"]
    let me = MemberID(value: "m")
    let transfers = [
      Transfer(from: me, to: MemberID(value: "h"), krw: 10_000),
      Transfer(from: MemberID(value: "x"), to: MemberID(value: "h"), krw: 7_000),
      Transfer(from: me, to: MemberID(value: "x"), krw: 2_500),
      Transfer(from: me, to: MemberID(value: "h"), krw: 500),
    ]
    let mine = MyTransfers(transfers, me: me) { names[$0.value] ?? "" }
    #expect(mine.totalKRW == 13_000)
    #expect(mine.detail(finalized: false) == "받는 사람 다라·마바")
    #expect(mine.detail(finalized: true) == "다라·마바에게 보내면 끝나요")
    let none = MyTransfers(transfers, me: MemberID(value: "h")) { names[$0.value] ?? "" }
    #expect(none.totalKRW == 0)
    #expect(none.detail(finalized: false) == "보낼 돈이 없어요" && none.detail(finalized: true) == "보낼 돈이 없어요")
  }
}

struct AccessibilityNode {
  let label: String
  let traits: UIAccessibilityTraits
  var value: String? = nil
  let object: NSObject
}

/// 창에 띄운 SwiftUI 화면에서 화면 읽기가 받는 접근성 요소를 모은다.
/// SwiftUI는 보조 기술이 켜졌을 때만 접근성 요소를 만든다. 테스트 프로세스에서 앱 접근성을 켠다.
@MainActor
private func accessibilityNodes(
  until isReady: ([AccessibilityNode]) -> Bool,
  @ViewBuilder _ content: () -> some View
) async throws -> [AccessibilityNode] {
  try enableApplicationAccessibility()
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
  window.rootViewController = UIHostingController(rootView: content().nonanonaTheme())
  window.makeKeyAndVisible()
  defer { window.isHidden = true }
  var nodes: [AccessibilityNode] = []
  for _ in 0..<50 {
    try await Task.sleep(for: .milliseconds(100))
    window.layoutIfNeeded()
    nodes = collect(window)
    if isReady(nodes) { break }
  }
  return nodes
}

@MainActor
private func collect(_ root: NSObject) -> [AccessibilityNode] {
  var seen: Set<ObjectIdentifier> = []
  var nodes: [AccessibilityNode] = []
  func visit(_ object: NSObject) {
    guard seen.insert(ObjectIdentifier(object)).inserted else { return }
    if object.isAccessibilityElement {
      nodes.append(
        AccessibilityNode(
          label: object.accessibilityLabel ?? "", traits: object.accessibilityTraits, value: object.accessibilityValue,
          object: object))
    }
    if let elements = object.accessibilityElements as? [NSObject] {
      elements.forEach(visit)
    } else if object.accessibilityElementCount() != NSNotFound {
      for index in 0..<object.accessibilityElementCount() {
        if let element = object.accessibilityElement(at: index) as? NSObject { visit(element) }
      }
    }
    if let view = object as? UIView { view.subviews.forEach(visit) }
  }
  visit(root)
  return nodes
}

private struct AccessibilityUnavailable: Error {}

private func enableApplicationAccessibility() throws {
  guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
    let symbol = dlsym(library, "_AXSApplicationAccessibilitySetEnabled")
  else { throw AccessibilityUnavailable() }
  unsafeBitCast(symbol, to: (@convention(c) (Bool) -> Void).self)(true)
}
