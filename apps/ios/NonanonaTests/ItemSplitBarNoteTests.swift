import ReceiptImport
import Testing

@testable import Nonanona

/// 품목 나누기 하단 막대의 안내. 막대에는 길이가 정해진 문장만 두고, 사용자가 적은 이름이 들어가는 계산 문제 전문은 목록에 둔다.
/// 올린 사람의 제안은 지금 상태(동의 뒤 값이 바뀜, 보내지 못함, 보냄)와 할 일을 단추 바로 위에서 말한다.
@MainActor
struct ItemSplitBarNoteTests {
  private static func content(
    allocation: Result<ItemAllocation, ItemAllocationProblem>?, proposal: ItemProposalPanel? = nil
  ) -> ItemSplitContent {
    ItemSplitContent(
      plan: nil, people: [], krw: 31500, allocation: allocation, translation: nil, translatorLabel: "",
      translatorIsPreview: false, saveFailed: false, loadFailure: nil, proposal: proposal)
  }

  private static func proposal(
    request: ShareProposalRequest? = nil, sendState: ProposalSendState? = nil, consentChanged: Bool = false
  ) -> ItemProposalPanel {
    ItemProposalPanel(
      basis: .ready(basis: .krwOriginal, krw: 6000, quote: nil), remainderChoice: nil, request: request, sent: nil,
      sendState: sendState, consentChanged: consentChanged)
  }

  private static let request = ShareProposalRequest(
    expenseID: "e", expectedVersion: 1, basis: .krwOriginal, krwTotal: 6000, fxQuoteID: nil,
    shares: [ShareLine(member: MemberID(value: "h"), krw: 3000), ShareLine(member: MemberID(value: "m"), krw: 3000)])

  @Test func hostBarSaysWhatToDoWithoutTheUnboundedName() throws {
    let content = Self.content(allocation: .failure(.unassigned(lineID: "ocr-2")))
    let note = try #require(ItemSplitView.barNote(content))
    #expect(note == .fixToFill)
    #expect(note.text == "채우려면 위에서 표시한 문제를 고쳐 주세요.")
    #expect(ItemSplitView.problem(content) == .unassigned(lineID: "ocr-2"), "the full problem stays in the list")
    #expect(ItemSplitView.barNote(Self.content(allocation: .success(.exact([])))) == nil)
  }

  @Test func memberBarShowsTheCurrentSendStateNextToTheButton() {
    let ready = Self.content(allocation: .success(.exact([])), proposal: Self.proposal(request: Self.request))
    #expect(ItemSplitView.barNote(ready) == nil, "nothing to say before sending")
    let sending = Self.content(
      allocation: .success(.exact([])), proposal: Self.proposal(request: Self.request, sendState: .sending))
    #expect(ItemSplitView.barNote(sending) == nil, "the button itself reads 보내는 중…")
    let failed = Self.content(
      allocation: .success(.exact([])), proposal: Self.proposal(request: Self.request, sendState: .failed(.network)))
    #expect(ItemSplitView.barNote(failed) == .sendFailed(.network))
    #expect(ItemSplitView.barNote(failed)?.text == SettlementFailure.network.message, "the whole failure message")
    let sent = Self.content(
      allocation: .success(.exact([])),
      proposal: Self.proposal(request: Self.request, sendState: .sent(replayed: false)))
    #expect(ItemSplitView.barNote(sent) == .sent)
    let changed = Self.content(
      allocation: .success(.exact([])),
      proposal: Self.proposal(request: Self.request, sendState: .sent(replayed: false), consentChanged: true))
    #expect(ItemSplitView.barNote(changed) == .consentChanged, "a changed consent outranks an older result")
    let blocked = Self.content(allocation: .failure(.unassigned(lineID: "ocr-2")), proposal: Self.proposal())
    #expect(ItemSplitView.barNote(blocked) == .checkToSend)
  }
}
