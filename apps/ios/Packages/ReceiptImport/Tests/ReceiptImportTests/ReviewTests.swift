import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import ReceiptImport

private let fixtures = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appending(path: "fixtures/receipts")

private func fixture(_ name: String) throws -> IncomingPhoto {
  IncomingPhoto(fileExtension: "png", content: .data(try Data(contentsOf: fixtures.appending(path: name))))
}

private func tempRoot() -> URL {
  FileManager.default.temporaryDirectory.appending(path: "review-\(UUID().uuidString)")
}

/// 이 파일의 테스트는 실제 Vision OCR(macOS)로 r01(읽힘)과 r10(초점 나감, 읽지 못함)을 쓴다.
private func processed(_ names: [String], hooks: ProcessingHooks = ProcessingHooks()) async throws -> (
  ReceiptDraftStore, ReceiptDraft, ReceiptProcessor
) {
  let store = ReceiptDraftStore(root: tempRoot())
  let draft = try store.create(source: .share, photos: names.map(fixture))
  let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer(), hooks: hooks)
  await processor.run()
  return (store, draft, processor)
}

private func item(_ manifest: ProcessingManifest, _ state: ProcessingItem.State, _ position: Int? = nil)
  -> ProcessingItem
{
  manifest.items.first { $0.state == state && (position == nil || $0.position == position) }!
}

struct ReviewFormTests {
  @Test func acceptsOnlyServerCompatibleFields() throws {
    #expect(
      try ReviewForm.validate(date: "2026-11-03", amount: "1,408", currency: "JPY", merchant: " さくら食堂 ").get()
        == AllowedReceiptFields(date: "2026-11-03", amountMinor: 1408, currency: "JPY", merchant: "さくら食堂"))
    #expect(
      try ReviewForm.validate(date: "2026-11-03", amount: "12.5", currency: "USD", merchant: "").get()
        == AllowedReceiptFields(date: "2026-11-03", amountMinor: 1250, currency: "USD", merchant: nil))
    func problems(_ d: String, _ a: String, _ c: String, _ m: String = "") -> Set<FieldProblem> {
      guard case .failure(let p) = ReviewForm.validate(date: d, amount: a, currency: c, merchant: m) else { return [] }
      return p.fields
    }
    #expect(problems("2026-02-30", "100", "JPY") == [.date])
    #expect(problems("2026_11_03", "100", "JPY") == [.date])
    #expect(problems("2026-11-03", "0", "JPY") == [.amount])
    #expect(problems("2026-11-03", "1.5", "JPY") == [.amount], "엔은 소수가 없다")
    #expect(problems("2026-11-03", "100000000", "JPY") == [.amount])
    #expect(problems("2026-11-03", "100", "XYZ") == [.currency])
    #expect(problems("2026-11-03", "100", "JPY", "a\tb") == [.merchant])
    #expect(problems("2026-11-03", "100", "JPY", String(repeating: "가", count: 81)) == [.merchant])
    #expect(ReviewForm.amountText(minor: 1250, currency: "USD") == "12.50")
    #expect(ReviewForm.amountText(minor: 1408, currency: "JPY") == "1408")
  }

  @Test func maskRegionStaysInsidePhoto() {
    let region = MaskRegion(id: "a")
    #expect(region.topPercent == 47 && region.heightPercent == 6)
    #expect(region.moved(by: -100).topPercent == 0)
    #expect(region.moved(by: 100).topPercent == 94)
    #expect(region.resized(by: -10).heightPercent == MaskRegion.minHeight)
    let low = MaskRegion(id: "b", topPercent: 94, heightPercent: 6).resized(by: 3)
    #expect(low.topPercent == 91 && low.bottomPercent == 100)
    // 정수 퍼센트 → 픽셀: 위는 내림, 아래는 올림. 746px 사진의 79–85%는 589–635px.
    let rect = Masking.rects(for: [MaskRegion(id: "c", topPercent: 79, heightPercent: 6)], width: 720, height: 746)[0]
    #expect(rect == CGRect(x: 0, y: 589, width: 720, height: 46))
  }

  /// 목록 순서대로 다음 ready, 없으면 앞쪽, 그래도 없으면 nil. 읽는 중·실패·확인한 사진은 건너뛰지 않고 고르지 않는다.
  @Test func nextToReviewFollowsStableOrder() {
    func m(_ states: [ProcessingItem.State]) -> ProcessingManifest {
      ProcessingManifest(
        draftID: "d",
        items: states.enumerated().map {
          ProcessingItem(
            id: "p\($0.offset + 1)", position: $0.offset + 1, photoFileName: "", state: $0.element, attempts: 1,
            failure: nil, confirmed: nil)
        }, recoveredCount: 0)
    }
    let manifest = m([.ready, .confirmed, .failed, .processing, .ready, .queued, .ready])
    #expect(manifest.nextToReview(after: "p1")?.id == "p5")
    #expect(manifest.nextToReview(after: "p5")?.id == "p7")
    #expect(manifest.nextToReview(after: "p7")?.id == "p1", "뒤에 없으면 앞쪽")
    #expect(manifest.nextToReview(after: nil)?.id == "p1")
    #expect(m([.confirmed, .ready]).nextToReview(after: "p2") == nil, "남은 ready가 없으면 목록으로")
  }
}

struct ReviewProcessorTests {
  /// 제안이 놓친 민감한 줄(전화·카드)을 사용자가 고친다: 전화 줄은 OCR 줄로, 카드 줄은 직접 더한 띠로 가린다.
  /// 미리보기와 확인한 사본이 같은 픽셀이고, 두 줄 모두 검정이다.
  @Test func correctedMissedMasksAreBakedLikeThePreview() async throws {
    let (store, draft, processor) = try await processed(
      ["receipt-r01.png"], hooks: ProcessingHooks(dropSuggestionsAtPosition: 1))
    let id = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(id)
    #expect(proposal.suggestedMaskLineIDs.isEmpty)
    #expect(proposal.needsMaskReview == true, "가리지 않고 구운 사본의 번호를 재OCR에서 감지한다")
    let tel = try #require(proposal.ocr.lines.first { $0.text.contains("TEL") })
    let region = MaskRegion(id: "card", topPercent: 79, heightPercent: 6)

    let preview = try await processor.preview(id, maskLineIDs: [tel.id], regions: [region])
    #expect(preview.maskCount == 2)
    #expect(try store.loadProcessing(draft.id)?.items.first?.state == .ready, "미리보기는 확인이 아니다")
    #expect(
      !FileManager.default.fileExists(atPath: store.artifactURL(draft.id, id + ".png").path), "미리보기는 디스크에 쓰지 않는다")

    let receipt = try await processor.confirm(
      id, fields: proposal.fields.allowed!, maskLineIDs: [tel.id], regions: [region])
    let artifact = try Data(contentsOf: store.artifactURL(draft.id, try #require(receipt.artifactFileName)))
    #expect(artifact == preview.pngData, "보여 준 미리보기와 같은 사본")
    let pixels = try blackRows(artifact)
    for y in 166..<188 { #expect(pixels.contains(y), "TEL \(y)") }
    for y in 597..<621 { #expect(pixels.contains(y), "card \(y)") }
    #expect(!pixels.contains(400), "다른 줄은 그대로")
  }

  /// 읽지 못한 사진: 다시 읽어도 실패 → 직접 입력 값이 다시 읽기를 지나도 남고 → 사본 없이 확인 → 경계는 내보내지 않는다.
  @Test func manualEntrySurvivesRetryAndNeverLeavesDevice() async throws {
    let (store, draft, processor) = try await processed(["receipt-r01.png", "receipt-r10.png"])
    let failed = item(await processor.snapshot(), .failed).id
    try await processor.saveReview(failed, ReviewDraft(date: "2026-11-08", amount: "1760", merchant: "かもめ寿司"))
    try await processor.retry(failed)
    #expect(try await processor.review(failed)?.amount == "1760", "다시 읽는 중에도 직접 입력이 남는다")
    await processor.run()
    #expect(item(await processor.snapshot(), .failed).attempts == 2)
    let resolved = try #require(try await processor.review(failed)).resolved(with: nil)
    #expect(resolved.date == "2026-11-08" && resolved.currency == "JPY")

    let fields = try ReviewForm.validate(
      date: resolved.date, amount: resolved.amount, currency: resolved.currency, merchant: resolved.merchant
    ).get()
    let manual = try await processor.confirmManual(failed, fields: fields)
    #expect(manual.isManualEntry)
    #expect(try store.loadProcessing(draft.id)?.items.first { $0.id == failed }?.state == .confirmed)
    #expect(!FileManager.default.fileExists(atPath: store.reviewURL(draft.id, failed).path), "확인하면 검토 입력을 지운다")
    #expect(try await processor.outboundReceipts().isEmpty, "직접 입력(사본 없음)은 사본 경계로 내보내지 않는다")
    let entries = await processor.outboundManualEntries()
    #expect(entries == [OutboundManualEntry(itemID: failed, fields: fields)], "직접 입력은 허용 필드만 따로 내보낸다")

    let ready = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(ready)
    try await processor.confirm(
      ready, fields: proposal.fields.allowed!, maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    let outbound = try await processor.outboundReceipts()
    #expect(outbound.map(\.receipt.itemID) == [ready], "가린 사본이 있는 한 장만")
    #expect(await processor.outboundManualEntries().map(\.itemID) == [failed], "사본을 확인한 사진은 직접 입력이 아니다")
  }

  @Test func reviewDraftIsDurableAndOverridesOnlyWhatUserChanged() async throws {
    let (store, draft, processor) = try await processed(["receipt-r01.png"])
    let id = item(await processor.snapshot(), .ready).id
    try await processor.saveReview(id, ReviewDraft(amount: "1500", regions: [MaskRegion(id: "r", topPercent: 10)]))
    // 처리기를 새로 만든다(앱 종료 뒤 다시 열기와 같다).
    let reopened = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    let review = try #require(try await reopened.review(id))
    let resolved = review.resolved(with: try await reopened.proposal(id))
    #expect(resolved.amount == "1500")
    #expect(resolved.date == "2026-11-03", "고치지 않은 값은 제안 그대로")
    #expect(resolved.regions.map(\.topPercent) == [10])
    #expect(resolved.maskLineIDs == Set(try await reopened.proposal(id).suggestedMaskLineIDs))

    let fields = try ReviewForm.validate(
      date: resolved.date, amount: resolved.amount, currency: resolved.currency, merchant: resolved.merchant
    ).get()
    try await reopened.confirm(id, fields: fields, maskLineIDs: resolved.maskLineIDs, regions: resolved.regions)
    await #expect(throws: ProcessorError.wrongState) { try await reopened.saveReview(id, ReviewDraft()) }
    await #expect(throws: ProcessorError.wrongState) { try await reopened.confirmManual(id, fields: fields) }
  }
}

/// 한 줄 전체(가로 가운데 10px 표본)가 검정인 y 좌표.
private func blackRows(_ png: Data) throws -> Set<Int> {
  let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let ctx = try #require(
    CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  var rows: Set<Int> = []
  for y in 0..<image.height {
    let black = stride(from: 0, to: image.width, by: max(1, image.width / 10)).allSatisfy { x in
      let o = (y * image.width + x) * 4
      return bytes[o] == 0 && bytes[o + 1] == 0 && bytes[o + 2] == 0
    }
    if black { rows.insert(y) }
  }
  return rows
}

/// 쓰기 실패를 켜고 끌 수 있는 주입기. 경로 조각(processing.json, reviews/, confirmed/)으로 고른다.
private final class WriteFaults: @unchecked Sendable {
  private let lock = NSLock()
  private var failing: Set<String> = []
  func set(_ parts: Set<String>) { lock.withLock { failing = parts } }
  func shouldFail(_ url: URL) -> Bool { lock.withLock { failing.contains { url.path.contains($0) } } }
}

struct LocalizedInputTests {
  /// 일본어·아랍어 자판에서 붙여넣은 날짜·금액: 숫자와 구분자를 ASCII로 맞추고, 읽지 못하면 거절한다(멈추지 않는다).
  @Test func pastedLocalizedDigitsAreNormalizedOrRejectedSafely() throws {
    #expect(ReviewForm.validDate("２０２６－１１－０８") == "2026-11-08")
    #expect(ReviewForm.validDate("٢٠٢٦-١١-٠٨") == "2026-11-08")
    #expect(ReviewForm.validDate(" 2026/11/8 ") == "2026-11-08")
    #expect(ReviewForm.validDate("20261108") == "2026-11-08")
    #expect(ReviewForm.validDate("2026‐11‐08") == "2026-11-08")
    // 예전에는 \d가 유니코드 숫자를 통과시키고 Int()가 nil이라 parts[2]에서 멈출 수 있었다.
    for bad in [
      "２０２６-１１", "2026-11-", "-2026-11-08", "2026--08", "２０２６年１１月８日", "2026-1１-0x", "", "----", "𝟐𝟎𝟐𝟔-𝟏𝟏-𝟎𝟖x",
    ] {
      #expect(ReviewForm.validDate(bad) == nil, "\(bad)")
    }
    #expect(ReviewForm.amountMinor("１，７６０", minorDigits: 0) == 1760)
    #expect(ReviewForm.amountMinor("١٧٦٠", minorDigits: 0) == 1760)
    #expect(ReviewForm.amountMinor("１２．５", minorDigits: 2) == 1250)
    #expect(ReviewForm.amountMinor("1760円", minorDigits: 0) == nil)
    #expect(
      try ReviewForm.validate(date: "２０２６－１１－０８", amount: "１７６０", currency: "JPY", merchant: "ゆきみ茶屋").get()
        == AllowedReceiptFields(date: "2026-11-08", amountMinor: 1760, currency: "JPY", merchant: "ゆきみ茶屋"))
  }
}

struct DurableCommitTests {
  /// 확인 상태를 디스크에 쓰지 못하면 확인되지 않은 것으로 남는다: 알림도 없고, 사본·검토 입력도 그대로(사본은 지움),
  /// 처리기를 다시 만들어도(앱 재시작) 확인 전이다. 쓰기가 돌아오면 같은 입력으로 확인된다.
  @Test func confirmThatCannotBeWrittenLeavesReceiptUnconfirmedAcrossRestart() async throws {
    let faults = WriteFaults()
    let root = tempRoot()
    let store = ReceiptDraftStore(root: root, writeFault: { faults.shouldFail($0) })
    let draft = try store.create(
      source: .share, photos: [try fixture("receipt-r01.png"), try fixture("receipt-r10.png")])
    let changes = ChangeLog()
    let processor = try ReceiptProcessor(
      store: store, draft: draft, recognizer: VisionReceiptRecognizer(), onChange: { changes.add($0) })
    await processor.run()
    let ready = item(await processor.snapshot(), .ready).id
    let failed = item(await processor.snapshot(), .failed).id
    let proposal = try await processor.proposal(ready)
    try await processor.saveReview(ready, ReviewDraft(amount: "1500"))
    try await processor.saveReview(failed, ReviewDraft(date: "2026-11-08", amount: "1760"))

    faults.set(["processing.json"])
    let fields = AllowedReceiptFields(date: "2026-11-03", amountMinor: 1500, currency: "JPY", merchant: "さくら食堂")
    let before = changes.count
    await #expect(throws: ReceiptStorageError.writeFailed) {
      try await processor.confirm(ready, fields: fields, maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    }
    let manual = AllowedReceiptFields(date: "2026-11-08", amountMinor: 1760, currency: "JPY", merchant: nil)
    await #expect(throws: ReceiptStorageError.writeFailed) { try await processor.confirmManual(failed, fields: manual) }
    #expect(changes.count == before, "확인 상태를 알리지 않는다")
    #expect(await processor.snapshot().items.map(\.state) == [.ready, .failed])
    #expect(try await processor.review(ready)?.amount == "1500", "검토 입력이 남는다")
    #expect(try await processor.review(failed)?.amount == "1760")
    #expect(!FileManager.default.fileExists(atPath: store.artifactURL(draft.id, ready + ".png").path), "사본을 남기지 않는다")
    #expect(try await processor.outboundReceipts().isEmpty)

    // 앱 재시작과 같다.
    faults.set([])
    let reopened = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    #expect(await reopened.snapshot().items.map(\.state) == [.ready, .failed])
    #expect(try await reopened.review(ready)?.amount == "1500")
    try await reopened.confirm(ready, fields: fields, maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    try await reopened.confirmManual(failed, fields: manual)
    #expect(await reopened.snapshot().items.map(\.state) == [.confirmed, .confirmed])
    #expect(!FileManager.default.fileExists(atPath: store.reviewURL(draft.id, ready).path), "확인이 남은 뒤에 지운다")
  }

  /// 검토 입력을 쓰지 못하면 던지고, 디스크에는 마지막으로 쓴 입력이 남는다. 늦게 도착한 오래된 입력은 쓰지 않는다.
  @Test func draftSaveFailureKeepsLastDurableDraftAndOrderIsByRevision() async throws {
    let faults = WriteFaults()
    let store = ReceiptDraftStore(root: tempRoot(), writeFault: { faults.shouldFail($0) })
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    await processor.run()
    let id = item(await processor.snapshot(), .ready).id
    try await processor.saveReview(id, ReviewDraft(amount: "100"), revision: 1)
    faults.set(["reviews/"])
    await #expect(throws: ReceiptStorageError.writeFailed) {
      try await processor.saveReview(id, ReviewDraft(amount: "200"), revision: 2)
    }
    #expect(try await processor.review(id)?.amount == "100")
    faults.set([])
    try await processor.saveReview(id, ReviewDraft(amount: "300"), revision: 4)
    try await processor.saveReview(id, ReviewDraft(amount: "250"), revision: 3)
    #expect(try await processor.review(id)?.amount == "300", "오래된 입력이 새 입력을 덮지 않는다")
  }
}

private final class ChangeLog: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func add(_: ProcessingManifest) { lock.withLock { n += 1 } }
  var count: Int { lock.withLock { n } }
}

/// 실제 Vision으로 읽되 날짜 줄을 빼고 넘긴다. 합계는 있고 날짜가 없는 사진(결제일 없는 캡처, 날짜가 잘린 영수증)과 같다.
private struct DatelessRecognizer: ReceiptRecognizer {
  let base = VisionReceiptRecognizer()

  func recognize(_ url: URL) throws -> OCRResult { try recognize(url, cancellation: OCRCancellation()) }

  func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult {
    let ocr = try base.recognize(url, cancellation: cancellation)
    let lines = ocr.lines.filter { $0.text.range(of: "[0-9]{4}年", options: .regularExpression) == nil }
    return OCRResult(pixelWidth: ocr.pixelWidth, pixelHeight: ocr.pixelHeight, lines: lines)
  }
}

/// 고정한 가상 OCR(720×1560)을 돌려준다.
private struct FixedLinesRecognizer: ReceiptRecognizer {
  let lines: [OCRLine]

  func recognize(_ url: URL) throws -> OCRResult { OCRResult(pixelWidth: 720, pixelHeight: 1560, lines: lines) }

  func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult { try recognize(url) }
}

struct DatelessProposalTests {
  private static func line(_ id: Int, _ text: String, x: Double, y: Double, width: Double) -> OCRLine {
    OCRLine(id: id, text: text, x: x / 720, y: y / 1560, width: width / 720, height: 23.0 / 1560)
  }

  /// 상단이 잘린 날짜 없는 캡처의 `승인번호 | 번호`(따로 읽힌 상자): 날짜만 넣고 확인해도 경계를 지나는 값에 번호가 없다(#141).
  @Test func maskedNumberNeverLeavesAsMerchant() async throws {
    let recognizer = FixedLinesRecognizer(lines: [
      Self.line(0, "승인번호", x: 30, y: 50, width: 56), Self.line(1, "47382615", x: 240, y: 50, width: 112),
      Self.line(2, "합계 12,300원", x: 30, y: 200, width: 154),
    ])
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: recognizer)
    await processor.run()
    let id = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(id)
    #expect(proposal.suggestedMaskLineIDs == [0, 1])
    let review = ReviewDraft(date: "20261202").resolved(with: proposal)
    let fields = try ReviewForm.validate(
      date: review.date, amount: review.amount, currency: review.currency, merchant: review.merchant
    ).get()
    #expect(try await processor.confirm(id, fields: fields, maskLineIDs: review.maskLineIDs).maskVerified)
    let outbound = try #require(try await processor.outboundReceipts().first).receipt.fields
    #expect(outbound == AllowedReceiptFields(date: "2026-12-02", amountMinor: 12_300, currency: "KRW", merchant: nil))
  }

  /// 같은 배치의 영숫자 번호(`예약번호 | AB12CD` 등): 두 상자를 가림 후보로 고르고, 날짜만 넣고 확인해도 번호가 가게명으로 나가지 않는다(#141).
  @Test(arguments: ["예약번호", "승인번호", "承認番号", "회원번호", "AUTH CODE"])
  func maskedCodeNeverLeavesAsMerchant(label: String) async throws {
    let recognizer = FixedLinesRecognizer(lines: [
      Self.line(0, label, x: 30, y: 30, width: 130), Self.line(1, "AB12CD", x: 240, y: 30, width: 120),
      Self.line(2, "합계 26,510원", x: 30, y: 200, width: 180),
    ])
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: recognizer)
    await processor.run()
    let id = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(id)
    #expect(proposal.suggestedMaskLineIDs == [0, 1])
    let review = ReviewDraft(date: "20261202").resolved(with: proposal)
    let fields = try ReviewForm.validate(
      date: review.date, amount: review.amount, currency: review.currency, merchant: review.merchant
    ).get()
    #expect(try await processor.confirm(id, fields: fields, maskLineIDs: review.maskLineIDs).maskVerified)
    let outbound = try #require(try await processor.outboundReceipts().first).receipt.fields
    #expect(outbound == AllowedReceiptFields(date: "2026-12-02", amountMinor: 26_510, currency: "KRW", merchant: nil))
  }

  /// 위가 잘린 날짜 없는 캡처의 예약·확인 코드(`예약번호 | KXJQZB`, `예약 코드 | AB12CD`, 반각 가타카나 `予約ｺｰﾄﾞ： | KXJQZB`): 코드
  /// 상자를 가림 후보로 골라 사진에서 가리고, 날짜만 넣고 확인해도 코드가 가게명으로 나가지 않는다(#142).
  @Test(arguments: zip(["예약번호", "예약 코드", "予約ｺｰﾄﾞ："], ["KXJQZB", "AB12CD", "KXJQZB"]))
  func bookingCodeNeverLeavesAsMerchant(label: String, code: String) async throws {
    let recognizer = FixedLinesRecognizer(lines: [
      Self.line(0, label, x: 30, y: 30, width: 130), Self.line(1, code, x: 240, y: 30, width: 120),
      Self.line(2, "합계 26,510원", x: 30, y: 200, width: 180),
    ])
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: recognizer)
    await processor.run()
    let id = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(id)
    #expect(proposal.suggestedMaskLineIDs.contains(1))
    #expect(proposal.fields.merchant == nil)
    let review = ReviewDraft(date: "20261202").resolved(with: proposal)
    #expect(review.maskLineIDs.contains(1))
    let fields = try ReviewForm.validate(
      date: review.date, amount: review.amount, currency: review.currency, merchant: review.merchant
    ).get()
    #expect(try await processor.confirm(id, fields: fields, maskLineIDs: review.maskLineIDs).maskVerified)
    let outbound = try #require(try await processor.outboundReceipts().first).receipt.fields
    #expect(outbound == AllowedReceiptFields(date: "2026-12-02", amountMinor: 26_510, currency: "KRW", merchant: nil))
  }

  /// `합계 승인번호 W1234` 한 상자: 승인 코드를 금액으로 제안하지 않아 합계 없음 실패이고 경계를 지나는 것이 없다(#141).
  @Test func maskedNumberNeverLeavesAsAmount() async throws {
    let recognizer = FixedLinesRecognizer(lines: [
      Self.line(0, "가상샵", x: 30, y: 35, width: 42), Self.line(1, "합계 승인번호 W1234", x: 30, y: 87, width: 182),
    ])
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: recognizer)
    await processor.run()
    let failed = item(await processor.snapshot(), .failed)
    #expect(failed.failure == .missingTotal)
    #expect(try await processor.outboundReceipts().isEmpty)
  }

  /// 합계가 있고 날짜가 없는 사진은 실패가 아니라 날짜가 빈 제안과 가림 후보로 검토 화면에 온다(#139). 날짜를 넣기 전에는
  /// 확인할 값이 없고, 넣은 날짜로 확인한 사본은 가림 검증을 거쳐 경계를 지난다.
  @Test func blankDateProposalConfirmsOnlyWithTypedDate() async throws {
    let (_, _, withDate) = try await processed(["receipt-r01.png"])
    let dated = try await withDate.proposal(item(await withDate.snapshot(), .ready).id)

    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try fixture("receipt-r01.png")])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: DatelessRecognizer())
    await processor.run()
    let id = item(await processor.snapshot(), .ready).id
    let proposal = try await processor.proposal(id)
    #expect(proposal.fields.date == nil)
    #expect(proposal.fields.allowed == nil, "날짜가 없으면 제안 그대로 확인할 수 없다")
    #expect(
      proposal.fields.amountMinor == dated.fields.amountMinor && proposal.fields.currency == dated.fields.currency)
    let maskedTexts = { (p: OCRProposal) in
      Set(p.suggestedMaskLineIDs.compactMap { id in p.ocr.lines.first { $0.id == id }?.text })
    }
    #expect(!proposal.suggestedMaskLineIDs.isEmpty && maskedTexts(proposal) == maskedTexts(dated), "가림 후보는 날짜와 관계없다")

    let blank = ReviewDraft().resolved(with: proposal)
    #expect(blank.date == "")
    #expect(throws: ReviewForm.Problems([.date])) {
      try ReviewForm.validate(
        date: blank.date, amount: blank.amount, currency: blank.currency, merchant: blank.merchant
      ).get()
    }

    try await processor.saveReview(id, ReviewDraft(date: "20261109"))
    let reopened = try ReceiptProcessor(store: store, draft: draft, recognizer: DatelessRecognizer())
    #expect(try await reopened.proposal(id).fields.date == nil, "날짜가 빈 제안이 디스크에서 그대로 열린다")
    let typed = try #require(try await reopened.review(id)).resolved(with: try await reopened.proposal(id))
    let fields = try ReviewForm.validate(
      date: typed.date, amount: typed.amount, currency: typed.currency, merchant: typed.merchant
    ).get()
    #expect(fields.date == "2026-11-09")
    let receipt = try await reopened.confirm(id, fields: fields, maskLineIDs: typed.maskLineIDs)
    #expect(receipt.maskVerified)
    let outbound = try await reopened.outboundReceipts()
    #expect(outbound.map(\.receipt.fields.date) == ["2026-11-09"], "경계를 지나는 값에는 언제나 날짜가 있다")
  }

  /// 날짜가 늘 있던 이전 판의 제안 파일(이 판 전의 저장 형식 그대로)이 같은 값으로 열리고, 그 값으로 확인된다.
  @Test func earlierProposalFileStillOpens() async throws {
    let (store, draft, processor) = try await processed(["receipt-r01.png"])
    let id = item(await processor.snapshot(), .ready).id
    let earlier = """
      {"ocr":{"pixelWidth":600,"pixelHeight":746,"lines":[
      {"id":0,"text":"さくら食堂","x":0.08,"y":0.06,"width":0.33,"height":0.05},
      {"id":1,"text":"TEL 03-5550-0101","x":0.08,"y":0.22,"width":0.4,"height":0.03}]},
      "fields":{"date":"2026-11-03","amountMinor":1408,"currency":"JPY","merchant":"さくら食堂"},
      "suggestedMaskLineIDs":[1],"needsMaskReview":false}
      """
    try Data(earlier.utf8).write(to: store.proposalURL(draft.id, id))
    let reopened = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    let proposal = try await reopened.proposal(id)
    #expect(
      proposal.fields == ProposedFields(date: "2026-11-03", amountMinor: 1408, currency: "JPY", merchant: "さくら食堂"))
    let resolved = ReviewDraft().resolved(with: proposal)
    #expect(resolved.date == "2026-11-03" && resolved.amount == "1408" && resolved.maskLineIDs == [1])
    let fields = try ReviewForm.validate(
      date: resolved.date, amount: resolved.amount, currency: resolved.currency, merchant: resolved.merchant
    ).get()
    #expect(fields == proposal.fields.allowed)
    #expect(try await reopened.confirm(id, fields: fields, maskLineIDs: resolved.maskLineIDs).maskVerified)
  }

  /// 저장 형식: 날짜가 있으면 이전과 같은 키, 없으면 `date` 키가 빠진다.
  @Test func storedFieldsKeepEarlierShape() throws {
    let dated =
      try JSONSerialization.jsonObject(
        with: JSONEncoder().encode(ProposedFields(date: "2026-11-03", amountMinor: 1, currency: "JPY", merchant: nil)))
      as? [String: Any]
    #expect(dated?["date"] as? String == "2026-11-03")
    let blank = try JSONEncoder().encode(ProposedFields(date: nil, amountMinor: 1, currency: "KRW", merchant: "가상"))
    #expect((try JSONSerialization.jsonObject(with: blank) as? [String: Any])?["date"] == nil)
    #expect(try JSONDecoder().decode(ProposedFields.self, from: blank).date == nil)
  }
}
