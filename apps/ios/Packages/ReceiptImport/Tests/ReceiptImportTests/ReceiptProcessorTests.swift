import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import ReceiptImport

/// 가상 영수증 10장(apps/fixtures/receipts, 생성기 출력)과 정답. 앱 번들에는 들어가지 않는다.
private let fixtures = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appending(path: "fixtures/receipts")

private struct Truth: Decodable {
  struct Line: Decodable {
    let text: String
    let rect: [Int]
  }
  let file: String
  let ref: String
  let date: String
  let total: Int
  let unreadable: Bool
  let width: Int
  let height: Int
  let lines: [Line]
  let sensitive: [Line]
}

private let truths: [Truth] = try! JSONDecoder().decode(
  [Truth].self, from: Data(contentsOf: fixtures.appending(path: "ground-truth.json")))

private func photo(_ t: Truth) throws -> IncomingPhoto {
  IncomingPhoto(fileExtension: "png", content: .data(try Data(contentsOf: fixtures.appending(path: t.file))))
}

private func tempRoot() -> URL {
  FileManager.default.temporaryDirectory.appending(path: "receipts-\(UUID().uuidString)")
}

private let blurredReceipt = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appending(path: "Fixtures/mask-blur-r03.png")

/// iOS Vision의 흐린 가상 영수증 관측값. macOS Vision은 같은 사진에서 승인 줄 자체를 놓치기도 한다.
private struct BlurredReceiptVisionCapture: ReceiptRecognizer {
  func recognize(_ url: URL) throws -> OCRResult {
    let observations: [(String, Double, Double, Double, Double)] = [
      ("つばめ書店", 0.0666, 0.0571, 0.2835, 0.0582),
      ("TEL 06-6650-0803", 0.0639, 0.2025, 0.3500, 0.0425),
      ("2026年11月4日 1015", 0.0611, 0.2675, 0.4333, 0.0450),
      ("合計3,025円", 0.0637, 0.7316, 0.3310, 0.0618),
      ("※65083912", 0.0639, 0.8100, 0.3111, 0.0425),
    ]
    let lines = observations.enumerated().map { id, entry in
      let (text, x, y, width, height) = entry
      return OCRLine(
        id: id, text: text, x: x, y: y, width: width, height: height,
        corners: [
          CGPoint(x: x, y: y), CGPoint(x: x + width, y: y),
          CGPoint(x: x + width, y: y + height), CGPoint(x: x, y: y + height),
        ])
    }
    return OCRResult(pixelWidth: 720, pixelHeight: 800, lines: lines)
  }
}

/// 가맹점 번호 상자(보존)와 겹친 숫자 없는 이름 줄(공통 예제 `user-selected-line-overlapping-store-number`). 1000×1000.
private struct OverlappingNameRecognizer: ReceiptRecognizer {
  func recognize(_ url: URL) throws -> OCRResult {
    let boxes: [(String, [Double])] = [
      ("架空商店", [40, 20, 140, 40]), ("2026/11/08", [40, 80, 145, 100]), ("合計 ¥3,280", [40, 120, 168, 140]),
      ("가맹점 번호 1384", [40, 600, 220, 620]), ("가상 이름", [190, 600, 275, 620]),
    ]
    let lines = boxes.enumerated().map { id, entry in
      let b = entry.1.map { $0 / 1000 }
      return OCRLine(
        id: id, text: entry.0, x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1],
        corners: [
          CGPoint(x: b[0], y: b[1]), CGPoint(x: b[2], y: b[1]), CGPoint(x: b[2], y: b[3]), CGPoint(x: b[0], y: b[3]),
        ])
    }
    return OCRResult(pixelWidth: 1000, pixelHeight: 1000, lines: lines)
  }
}

/// 흰 1000×1000에 빨간 칸(겹친 부분 [192,603,218,617])을 그린 PNG.
private func overlappingNamePNG() throws -> Data {
  let ctx = try #require(
    CGContext(
      data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
  ctx.setFillColor(CGColor(red: 0.86, green: 0.12, blue: 0.12, alpha: 1))
  // CoreGraphics 원점은 왼쪽 아래.
  ctx.fill(CGRect(x: 192, y: 1000 - 617, width: 26, height: 14))
  let data = NSMutableData()
  let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(encoder, try #require(ctx.makeImage()), nil)
  #expect(CGImageDestinationFinalize(encoder))
  return data as Data
}

/// 정답의 줄 위치로 만든 결정적 OCR 대역. 호출을 세고, 지정한 사진을 풀어 줄 때까지 붙잡아 둘 수 있다.
private final class TruthRecognizer: ReceiptRecognizer, @unchecked Sendable {
  private let lock = NSLock()
  private let heldPhotos: Set<String>
  private var released = false
  private(set) var calls: [String] = []

  init(heldPhotos: Set<String> = []) { self.heldPhotos = heldPhotos }

  func release() { lock.withLock { released = true } }

  func recognize(_ url: URL) throws -> OCRResult {
    let file = url.lastPathComponent
    lock.withLock { calls.append(file) }
    if heldPhotos.contains(file) {
      while !lock.withLock({ released }) { Thread.sleep(forTimeInterval: 0.01) }
      throw ProcessingFailure.recognitionError
    }
    let data = try Data(contentsOf: url)
    let t = truths.first { (try? Data(contentsOf: fixtures.appending(path: $0.file))) == data }!
    if t.unreadable { return OCRResult(pixelWidth: t.width, pixelHeight: t.height, lines: []) }
    let lines = t.lines.enumerated().map { i, line in
      let w = Double(t.width)
      let h = Double(t.height)
      return OCRLine(
        id: i, text: line.text, x: Double(line.rect[0]) / w, y: Double(line.rect[1]) / h,
        width: Double(line.rect[2] - line.rect[0]) / w, height: Double(line.rect[3] - line.rect[1]) / h)
    }
    // 값 없는 번호 라벨은 검토 필요로 분류된다. 대기열 복구·전송 경계 시험에서 사본의 실제 Vision 재검사를 피한다.
    let unpairedLabel = OCRLine(id: lines.count, text: "承認番号", x: 0.85, y: 0.02, width: 0.12, height: 0.01)
    return OCRResult(pixelWidth: t.width, pixelHeight: t.height, lines: lines + [unpairedLabel])
  }
}

/// 취소 신호가 올 때까지 읽기를 붙잡는 대역. 받은 사진을 센다.
private final class CancellableRecognizer: ReceiptRecognizer, @unchecked Sendable {
  private let lock = NSLock()
  private var started: [String] = []

  /// 시작한 읽기 수. 대역은 GCD 스레드에서 바꾸므로 락 안에서 읽는다.
  var startedCount: Int { lock.withLock { started.count } }

  func recognize(_ url: URL) throws -> OCRResult { try recognize(url, cancellation: .none) }

  func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult {
    lock.withLock { started.append(url.lastPathComponent) }
    while !cancellation.isCancelled { Thread.sleep(forTimeInterval: 0.01) }
    throw CancellationError()
  }
}

private func waitUntil(_ timeout: Duration = .seconds(60), _ condition: () async -> Bool) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now + timeout
  while clock.now < deadline {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(20))
  }
  Issue.record("timed out")
  throw CancellationError()
}

struct ReceiptProcessorTests {
  @Test func blurredApprovalNumberIsCoveredAndNeedsMaskReview() async throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ReceiptDraftStore(root: root)
    let draft = try store.create(
      source: .picker, photos: [IncomingPhoto(fileExtension: "png", content: .file(blurredReceipt))])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: BlurredReceiptVisionCapture())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    let preview = try await processor.preview(id, maskLineIDs: Set(proposal.suggestedMaskLineIDs), regions: [])
    let masked = try rgba(preview.pngData)
    let original = try rgba(Data(contentsOf: fixtures.appending(path: truths[2].file)))
    let approval = try #require(truths[2].sensitive.last?.rect)
    let uncovered = (approval[1]..<approval[3]).reduce(0) { count, y in
      count + (approval[0]..<approval[2]).filter { original.isInk($0, y) && !masked.isBlack($0, y) }.count
    }
    #expect(uncovered == 0, "흐린 승인 번호의 잉크가 사본에 남았다")
    #expect(proposal.needsMaskReview == true, "가림 확인 필요 표시가 없다")
  }

  /// 사용자가 추천 밖의 숫자 없는 줄만 켜고(사용자 띠 없음) 확인하면, 겹친 보존 상자(가맹점 번호)의 되돌림이 그 줄을 풀지 않는다.
  @Test func userSelectedLineStaysBlackOverRestoredStoreBox() async throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ReceiptDraftStore(root: root)
    let draft = try store.create(
      source: .picker, photos: [IncomingPhoto(fileExtension: "png", content: .data(try overlappingNamePNG()))])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: OverlappingNameRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    #expect(Set(proposal.suggestedMaskLineIDs).isDisjoint(with: [3, 4]), "추천에는 두 줄이 없다")
    let lines = Set(proposal.suggestedMaskLineIDs).union([4])
    let preview = try await processor.preview(id, maskLineIDs: lines, regions: [])
    let masked = try rgba(preview.pngData)
    let overlap = (603..<617).flatMap { y in (192..<218).map { x in (x, y) } }
    #expect(overlap.filter { !masked.isBlack($0.0, $0.1) }.isEmpty, "겹친 부분 \(overlap.count)픽셀이 드러났다")
    // 원본 위 겹침(검토 화면)도 같은 계획으로 그린다.
    let plan = proposal.maskPlan(lineIDs: lines, regions: [])
    #expect(overlap.allSatisfy { plan.covers(CGPoint(x: (Double($0.0) + 0.5) / 1000, y: (Double($0.1) + 0.5) / 1000)) })
    let receipt = try await processor.confirm(id, fields: proposal.fields.allowed!, maskLineIDs: lines)
    let artifact = try Data(contentsOf: store.artifactURL(draft.id, try #require(receipt.artifactFileName)))
    let confirmed = try rgba(artifact)
    #expect(overlap.filter { !confirmed.isBlack($0.0, $0.1) }.isEmpty, "확인 사본에서 겹친 부분이 드러났다")
  }

  @Test func blurredPhotoNeedsMaskReviewUsingVision() async throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ReceiptDraftStore(root: root)
    let draft = try store.create(
      source: .picker, photos: [IncomingPhoto(fileExtension: "png", content: .file(blurredReceipt))])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    #expect(try await processor.proposal(id).needsMaskReview == true)
  }

  @Test func maskGroupsFragmentsOnTiltedAndFollowingRowsWithoutTakingTheTotal() {
    func line(_ id: Int, _ text: String, x: Double, y: Double, width: Double, slope: Double) -> OCRLine {
      let rise = width * slope
      return OCRLine(
        id: id, text: text, x: x, y: y, width: width, height: 0.026 + rise,
        corners: [
          CGPoint(x: x, y: y), CGPoint(x: x + width, y: y + rise),
          CGPoint(x: x + width, y: y + rise + 0.026), CGPoint(x: x, y: y + 0.026),
        ])
    }
    let ocr = OCRResult(
      pixelWidth: 1000, pixelHeight: 1000,
      lines: [
        line(0, "カード番号", x: 0.10, y: 0.30, width: 0.16, slope: 0.14),
        line(1, "4821", x: 0.44, y: 0.35, width: 0.10, slope: 0.15),
        line(2, "87", x: 0.14, y: 0.35, width: 0.08, slope: 0.13),
        line(3, "合計", x: 0.10, y: 0.40, width: 0.16, slope: 0.14),
        line(4, "123456円", x: 0.44, y: 0.45, width: 0.12, slope: 0.15),
        line(5, "承認番号", x: 0.10, y: 0.60, width: 0.16, slope: 0.13),
        line(6, "レジID 00123456", x: 0.10, y: 0.70, width: 0.16, slope: 0.13),
      ])
    let masks = SensitiveLines(ocr)
    #expect(masks.ids == [0, 1, 2, 5])
    #expect(masks.unmatchedLabel)
    #expect(!masks.isTilted, "행이 일정하게 기울어진 경우는 안내하지 않는다")
  }

  /// 실제 Apple Vision 일본어 OCR(macOS)로 10장 모두 읽는다. r10(초점 나감)은 읽지 못해야 한다.
  @Test func realJapaneseOCRProposalsMatchFixtures() throws {
    for t in truths {
      let ocr = try VisionReceiptRecognizer().recognize(fixtures.appending(path: t.file))
      if t.unreadable {
        #expect(throws: ProcessingFailure.self, "\(t.ref)") { try ProposalBuilder.make(ocr) }
        continue
      }
      let proposal = try ProposalBuilder.make(ocr)
      #expect(proposal.fields.date == t.date, "\(t.ref)")
      #expect(proposal.fields.amountMinor == t.total, "\(t.ref)")
      // 정답의 민감한 줄마다, 같은 높이에 걸친 가림 후보가 있어야 한다.
      let suggested = ocr.lines.filter { proposal.suggestedMaskLineIDs.contains($0.id) }
      for s in t.sensitive {
        let mid = Double(s.rect[1] + s.rect[3]) / 2 / Double(t.height)
        #expect(suggested.contains { $0.y <= mid && mid <= $0.y + $0.height }, "\(t.ref) \(s.text)")
      }
    }  // 품목 나누기용 가상 영수증 2장(같은 테스트 안에서 이어서 읽어 Vision 요청이 동시에 늘지 않게 한다).
    try checkRealVisionItemReceipts()
  }

  @Test func tenPhotosAtMostTwoAtATimeAndBadPhotoIsIsolated() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: truths.map(photo))
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    await processor.run()
    let manifest = await processor.snapshot()

    #expect(await processor.peakInFlight == 2)
    #expect(manifest.items.filter { $0.state == .ready }.count == 9)
    let bad = try #require(manifest.items.first { $0.state == .failed })
    #expect(truths[bad.position - 1].unreadable)
    #expect(bad.failure == .unreadable)

    // 실패한 한 장만 다시 읽는다. 다른 사진은 그대로다.
    try await processor.retry(bad.id)
    await processor.run()
    let after = await processor.snapshot()
    #expect(after.items.first { $0.id == bad.id }?.attempts == 2)
    #expect(after.items.first { $0.id == bad.id }?.state == .failed)
    #expect(after.items.filter { $0.id != bad.id } == manifest.items.filter { $0.id != bad.id })
  }

  /// 처리 중 취소: 새 사진을 가져오지 않고, 읽던 사진은 끝난 것으로 쓰지 않으며, 다시 열면 기존 복구 규칙대로 대기열로 돌아간다.
  @Test func cancelledRunStopsClaimingAndLeavesInFlightPhotosRecoverable() async throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ReceiptDraftStore(root: root)
    let draft = try store.create(source: .picker, photos: truths.prefix(4).map(photo))
    let recognizer = CancellableRecognizer()
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: recognizer)
    let run = Task { await processor.run() }
    do {
      try await waitUntil { recognizer.startedCount == 2 }
    } catch {
      // 기다리다 실패해도 붙잡힌 대역이 남지 않게 취소하고 끝날 때까지 기다린다.
      run.cancel()
      await run.value
      throw error
    }
    run.cancel()
    await run.value
    #expect(recognizer.startedCount == 2, "취소 뒤 새 사진을 읽기 시작했다")
    let onDisk = try #require(try store.loadProcessing(draft.id))
    #expect(onDisk.items.map(\.state) == [.processing, .processing, .queued, .queued])
    let resumed = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    #expect(await resumed.snapshot().items.map(\.state) == [.queued, .queued, .queued, .queued])
    #expect(await resumed.snapshot().recoveredCount == 2)
  }

  /// 4장을 끝내고 2장을 읽는 중인 디스크 상태를 복사해 다시 연다(프로세스 종료와 같다).
  @Test func interruptedProcessingResumesOnlyUnfinishedPhotos() async throws {
    let root = tempRoot()
    let store = ReceiptDraftStore(root: root)
    let draft = try store.create(source: .share, photos: truths.map(photo))
    let first = TruthRecognizer(heldPhotos: Set(draft.photoFileNames.dropFirst(4)))
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: first)
    let run = Task { await processor.run() }
    let copy = tempRoot()
    do {
      try await waitUntil {
        let m = try? store.loadProcessing(draft.id)
        return m?.items.filter { $0.state == .ready }.count == 4
          && m?.items.filter { $0.state == .processing }.count == 2
      }
      try FileManager.default.copyItem(at: root, to: copy)
    } catch {
      run.cancel()
      first.release()
      await run.value
      throw error
    }
    first.release()
    await run.value

    let reopenedStore = ReceiptDraftStore(root: copy)
    let atKill = try #require(try reopenedStore.loadProcessing(draft.id))
    #expect(
      atKill.items.map(\.state.rawValue).sorted()
        == (Array(repeating: "processing", count: 2) + Array(repeating: "queued", count: 4)
        + Array(repeating: "ready", count: 4)).sorted())

    let second = TruthRecognizer()
    let resumed = try ReceiptProcessor(store: reopenedStore, draft: draft, recognizer: second)
    #expect(await resumed.snapshot().recoveredCount == 2)
    await resumed.run()
    let done = await resumed.snapshot()
    #expect(second.calls.count == 6, "끝난 4장은 다시 읽지 않는다")
    #expect(done.items.filter { $0.state == .ready }.count == 9)
    #expect(done.items.filter { $0.state == .failed }.map(\.failure) == [.unreadable])
    #expect(done.items.map(\.attempts) == [1, 1, 1, 1, 2, 2, 1, 1, 1, 1])
  }

  /// 확인하면 민감한 줄의 픽셀이 검정으로 구워지고, 그 밖의 픽셀과 다르지 않으며, 원본 메타데이터가 없다.
  @Test func confirmFlattensMasksAndStripsMetadata() async throws {
    let t = truths[0]
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(t)])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    let receipt = try await processor.confirm(
      id, fields: proposal.fields.allowed!, maskLineIDs: Set(proposal.suggestedMaskLineIDs))

    let artifact = try Data(contentsOf: store.artifactURL(draft.id, try #require(receipt.artifactFileName)))
    let original = try Data(contentsOf: fixtures.appending(path: t.file))
    #expect(artifact != original)
    #expect(Set(try PNGChunks.names(artifact)).isSubset(of: PNGChunks.allowed))
    #expect(try PNGChunks.names(original).contains { !PNGChunks.allowed.contains($0) }, "원본에는 메타데이터가 있다")
    for marker in ["SYNTHETIC-ORIGINAL-METADATA", "SyntheticCam", "NNA-r01"] {
      #expect(artifact.range(of: Data(marker.utf8)) == nil, "\(marker)")
    }
    let masked = try rgba(artifact)
    let source = try rgba(original)
    for s in t.sensitive {
      var ink = 0
      for y in s.rect[1]..<s.rect[3] {
        for x in s.rect[0]..<s.rect[2] where source.isInk(x, y) {
          ink += 1
          #expect(masked.isBlack(x, y), "\(s.text) (\(x),\(y))")
        }
      }
      #expect(ink > 0)
    }
    // 가림 띠 밖은 원본과 같다(여백 포함 띠는 OCR 상자 기준이라 정답 줄의 위아래 16px를 띄워 본다).
    let bands = t.sensitive.map { ($0.rect[1] - 40)...($0.rect[3] + 40) }
    for y in stride(from: 0, to: t.height, by: 3) where !bands.contains(where: { $0.contains(y) }) {
      for x in stride(from: 0, to: t.width, by: 3) {
        #expect(masked.pixel(x, y) == source.pixel(x, y))
      }
    }
  }

  @Test func boundaryReleasesOnlyVerifiedConfirmedReceipts() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0]), try photo(truths[1])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    #expect(try await processor.outboundReceipts().isEmpty, "확인 전에는 아무것도 없다")

    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    let receipt = try await processor.confirm(id, fields: proposal.fields.allowed!, maskLineIDs: [])
    let outbound = try await processor.outboundReceipts()
    #expect(outbound.map(\.receipt) == [receipt], "확인한 한 장만")
    let stored = try Data(contentsOf: store.artifactURL(draft.id, try #require(receipt.artifactFileName)))
    #expect(outbound.first?.artifactPNG == stored)

    // 가림 사본이 원본으로 바뀌면 내보내지 않는다.
    let original = try Data(contentsOf: store.photoURL(draft.id, draft.photoFileNames[0]))
    try original.write(to: store.artifactURL(draft.id, receipt.artifactFileName!))
    await #expect(throws: BoundaryViolation.artifactHashMismatch) { try await processor.outboundReceipts() }
  }

  @Test func confirmRejectsInvalidFieldsAndWrongState() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0]), try photo(truths[9])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let items = await processor.snapshot().items
    let bad = AllowedReceiptFields(date: "2026-13-40", amountMinor: 100, currency: "JPY", merchant: nil)
    await #expect(throws: ProcessorError.invalidFields) {
      try await processor.confirm(items[0].id, fields: bad, maskLineIDs: [])
    }
    let ok = AllowedReceiptFields(date: "2026-11-03", amountMinor: 100, currency: "JPY", merchant: nil)
    await #expect(throws: ProcessorError.wrongState) {
      try await processor.confirm(items[1].id, fields: ok, maskLineIDs: [])
    }
  }

  // 가림 적용 검증(#129): 확인할 때 올릴 사본의 픽셀로 본다. 바이트·메타데이터 차이에 기대지 않는다.

  /// 가림 0곳인 장은 가림이 있는 장과 함께 나간다. 가림이 있는 장도 픽셀 검증을 지난다.
  @Test func maskFreePageLeavesWithMaskedPages() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0]), try photo(truths[1])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let ids = await processor.snapshot().items.map(\.id)
    let masked = try await processor.proposal(ids[0])
    #expect(!masked.suggestedMaskLineIDs.isEmpty)
    try await processor.confirm(ids[0], fields: masked.fields.allowed!, maskLineIDs: Set(masked.suggestedMaskLineIDs))
    try await processor.confirm(ids[1], fields: try await processor.proposal(ids[1]).fields.allowed!, maskLineIDs: [])
    #expect(try await processor.outboundReceipts().map(\.receipt.itemID) == ids)
  }

  /// 확인한 장을 이전 판(main)이 저장한 형식으로 바꾼다: 검증 표시가 없고, 사본은 `copy`, 해시는 그 바이트에 맞다.
  private func storeAsEarlierConfirmation(
    _ store: ReceiptDraftStore, _ draftID: String, _ receipt: ConfirmedReceipt, copy: Data
  ) throws {
    try copy.write(to: store.artifactURL(draftID, try #require(receipt.artifactFileName)))
    let url = store.draftURL(draftID).appending(path: "processing.json")
    var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var items = try #require(json["items"] as? [[String: Any]])
    let index = try #require(items.firstIndex { $0["id"] as? String == receipt.itemID })
    var confirmed = try #require(items[index]["confirmed"] as? [String: Any])
    confirmed["maskVerified"] = nil
    confirmed["artifactSHA256"] = sha256Hex(copy)
    items[index]["confirmed"] = confirmed
    items[index]["needsReconfirm"] = nil
    json["items"] = items
    try JSONSerialization.data(withJSONObject: json).write(to: url)
  }

  /// 처리기를 다시 열고(앱을 다시 연 것처럼) 이전 판 확인분 정리가 끝나게 돌린다.
  private func reopen(_ store: ReceiptDraftStore, _ draft: ReceiptDraft) async throws -> ReceiptProcessor {
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    return processor
  }

  /// OCR 제안이 놓친 번호를 수동 띠로 가려 확인한 이전 판 확인분(#129, ADR-0019). 사본이 원본 위에 가림을 칠했으므로 되돌리지 않고
  /// 같은 사본·해시로 나간다. 되돌려 다시 열면 띠가 사라져 가림 0곳으로 돌아오던 문제를 막는다.
  @Test func earlierConfirmationWithAHandDrawnBandLeavesUnchanged() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let band = MaskRegion(id: "band-1", topPercent: 70, heightPercent: 10)
    let old = try await processor.confirm(
      id, fields: try await processor.proposal(id).fields.allowed!, maskLineIDs: [], regions: [band])
    let copy = try Data(contentsOf: store.artifactURL(draft.id, try #require(old.artifactFileName)))
    try storeAsEarlierConfirmation(store, draft.id, old, copy: copy)

    let reopened = try await reopen(store, draft)
    let item = try #require(await reopened.snapshot().items.first)
    #expect(item.state == .confirmed && !item.needsReconfirm)
    #expect(item.confirmed?.earlierAccepted == true)
    let out = try #require(try await reopened.outboundReceipts().first)
    #expect(out.artifactPNG == copy, "같은 사본")
    #expect(out.artifactSHA256 == old.artifactSHA256, "같은 해시라 같은 요청 키")
    #expect(out.receipt.fields == old.fields)
  }

  /// 예전 크기 규칙(긴 변 상한이 지금과 다름)으로 수동 띠를 구운 이전 판 확인분은 사본과 지금 원본의 크기가 달라 픽셀로 비교할 수 없다.
  /// 되돌리지 않고 main과 같은 수준으로 같은 사본·해시를 내보낸다(ADR-0019). 되돌리면 띠가 있던 사본을 지우고 가림 0곳으로 열린다.
  @Test func earlierConfirmationBakedAtAnOldSizeLeavesUnchanged() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let old = try await processor.confirm(id, fields: try await processor.proposal(id).fields.allowed!, maskLineIDs: [])
    let source = try #require(CGImageSourceCreateWithURL(store.photoURLs(of: draft)[0] as CFURL, nil))
    let original = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let (width, height) = (original.width / 2, original.height / 2)
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: height * 2 / 10, width: width, height: height / 10))
    let encoded = NSMutableData()
    let encoder = try #require(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(encoder, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(encoder))
    let copy = try PNGChunks.stripAncillary(encoded as Data)
    try storeAsEarlierConfirmation(store, draft.id, old, copy: copy)

    let reopened = try await reopen(store, draft)
    let item = try #require(await reopened.snapshot().items.first)
    #expect(item.state == .confirmed && !item.needsReconfirm)
    #expect(
      FileManager.default.fileExists(atPath: store.artifactURL(draft.id, try #require(old.artifactFileName)).path))
    let out = try #require(try await reopened.outboundReceipts().first)
    #expect(out.artifactPNG == copy, "같은 사본")
    #expect(out.artifactSHA256 == sha256Hex(copy), "같은 해시라 같은 요청 키")
    #expect(out.receipt.fields == old.fields)
  }

  /// 원본을 읽지 못하면 사본이 원본과 같은지 알 수 없다. 되돌리지 않고 main과 같은 수준으로 같은 사본을 내보낸다(ADR-0019).
  @Test func earlierConfirmationWithAnUnreadableOriginalLeavesUnchanged() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let old = try await processor.confirm(id, fields: try await processor.proposal(id).fields.allowed!, maskLineIDs: [])
    let copy = try Data(contentsOf: store.artifactURL(draft.id, try #require(old.artifactFileName)))
    try storeAsEarlierConfirmation(store, draft.id, old, copy: copy)
    try FileManager.default.removeItem(at: store.photoURLs(of: draft)[0])

    let reopened = try await reopen(store, draft)
    #expect(await reopened.snapshot().items.first?.state == .confirmed)
    let out = try #require(try await reopened.outboundReceipts().first)
    #expect(out.artifactPNG == copy, "같은 사본")
    #expect(out.artifactSHA256 == old.artifactSHA256)
  }

  /// 원본 파일과 바이트가 같은 이전 판 사본은 지금 굽기·디코드가 원본을 풀지 못해도 되돌리고 내보내지 않는다(Android main은 같은 바이트를
  /// 막았다). 이전 확인분은 main보다 덜 보호하지 않는다(ADR-0019).
  @Test func earlierCopyEqualToAnUndecodableOriginalReturnsForReview() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let old = try await processor.confirm(id, fields: try await processor.proposal(id).fields.allowed!, maskLineIDs: [])
    let photoURL = store.photoURLs(of: draft)[0]
    let broken = try Data(contentsOf: photoURL).prefix(33) + Data(repeating: 0xFF, count: 4096)
    try broken.write(to: photoURL)
    #expect((try? Masking.flatten(original: photoURL, plan: MaskPlan(black: []))) == nil, "원본을 풀지 못한다")
    try storeAsEarlierConfirmation(store, draft.id, old, copy: broken)

    let reopened = try await reopen(store, draft)
    let item = try #require(await reopened.snapshot().items.first)
    #expect(item.state == .ready && item.needsReconfirm)
    #expect(
      !FileManager.default.fileExists(atPath: store.artifactURL(draft.id, try #require(old.artifactFileName)).path))
    #expect(try await reopened.outboundReceipts().isEmpty)
    let review = try #require(await reopened.review(id))
    #expect(review.date == old.fields.date, "확인한 값 그대로")
    #expect(review.amount == ReviewForm.amountText(minor: old.fields.amountMinor, currency: old.fields.currency))
  }

  /// 가게 이름을 일부러 비워 확인한 이전 판 확인분은 값이 OCR 기본값으로 바뀌지 않고 그대로 나간다(서버 요청 키 충돌 없음).
  @Test func earlierConfirmationWithAnEmptyMerchantLeavesUnchanged() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    #expect(proposal.fields.merchant != nil)
    let f = proposal.fields
    let old = try await processor.confirm(
      id, fields: AllowedReceiptFields(date: f.date!, amountMinor: f.amountMinor, currency: f.currency, merchant: nil),
      maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    try storeAsEarlierConfirmation(
      store, draft.id, old, copy: try Data(contentsOf: store.artifactURL(draft.id, try #require(old.artifactFileName))))

    let out = try #require(try await reopen(store, draft).outboundReceipts().first)
    #expect(out.receipt.fields.merchant == nil)
    #expect(out.receipt.fields == old.fields)
    #expect(out.artifactSHA256 == old.artifactSHA256)
  }

  /// 사본 픽셀이 원본과 같은 이전 판 확인분은 가림 0곳이었는지 칠해지지 않았는지 알 수 없어 나가지 않는다. 그 장만 확인 전으로 돌아가고
  /// (사본 삭제, 확인한 값은 빈 가게 이름까지 그대로 검토 입력에, 저장돼 있지 않은 가림 선택은 비움) 다른 장은 나간다.
  /// 고치지 않고 다시 확인하면 같은 사본이라 같은 요청 키다.
  @Test func earlierConfirmationWithoutPaintReturnsForReviewKeepingValues() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0]), try photo(truths[1])])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let ids = await processor.snapshot().items.map(\.id)
    let (bare, masked) = (ids[0], ids[1])
    let f = try await processor.proposal(bare).fields
    let bareFields = AllowedReceiptFields(
      date: f.date!, amountMinor: f.amountMinor, currency: f.currency, merchant: nil)
    let bareOld = try await processor.confirm(bare, fields: bareFields, maskLineIDs: [])
    let maskedProposal = try await processor.proposal(masked)
    let maskedOld = try await processor.confirm(
      masked, fields: maskedProposal.fields.allowed!, maskLineIDs: Set(maskedProposal.suggestedMaskLineIDs))
    let unpainted = try Masking.flatten(
      original: store.photoURL(draft.id, draft.photoFileNames[0]), plan: MaskPlan(black: [])
    ).pngData
    try storeAsEarlierConfirmation(store, draft.id, bareOld, copy: unpainted)
    try storeAsEarlierConfirmation(
      store, draft.id, maskedOld,
      copy: try Data(contentsOf: store.artifactURL(draft.id, try #require(maskedOld.artifactFileName))))

    let reopened = try await reopen(store, draft)
    let returned = try #require(await reopened.snapshot().items.first { $0.id == bare })
    #expect(returned.state == .ready && returned.needsReconfirm)
    #expect(await reopened.snapshot().reconfirmCount == 1)
    #expect(
      !FileManager.default.fileExists(atPath: store.artifactURL(draft.id, try #require(bareOld.artifactFileName)).path),
      "사본은 버린다")
    #expect(try await reopened.outboundReceipts().map(\.receipt.itemID) == [masked], "다른 장은 나간다")

    let review = try #require(try await reopened.review(bare))
    #expect(review.merchant == "")
    #expect(review.maskLineIDs == [])
    let resolved = review.resolved(with: try await reopened.proposal(bare))
    let fields = try ReviewForm.validate(
      date: resolved.date, amount: resolved.amount, currency: resolved.currency, merchant: resolved.merchant
    ).get()
    #expect(fields == bareFields, "확인한 값 그대로(빈 가게 이름 포함)")
    #expect(resolved.maskLineIDs.isEmpty)

    let again = try await reopened.confirm(bare, fields: fields, maskLineIDs: resolved.maskLineIDs)
    #expect(again.maskVerified)
    #expect(again.artifactSHA256 == sha256Hex(unpainted), "고치지 않고 다시 확인하면 같은 사본·요청 키")
    #expect(await reopened.snapshot().reconfirmCount == 0)
    #expect(try await reopened.outboundReceipts().map(\.receipt.itemID) == [bare, masked])
  }

  /// 가림을 칠하지 않은 사본은 원본과 메타데이터만 다르다(픽셀은 같다). 바이트로는 달라도 확인에서 거절한다.
  @Test func unpaintedCopyThatDiffersOnlyInMetadataIsRefused() async throws {
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(truths[0])])
    let processor = try ReceiptProcessor(
      store: store, draft: draft, recognizer: TruthRecognizer(), hooks: ProcessingHooks(unpaintedMaskAtPosition: 1))
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    let original = store.photoURL(draft.id, draft.photoFileNames[0])
    let unpainted = try Masking.flatten(original: original, plan: MaskPlan(black: []))
    #expect(unpainted.pngData != (try Data(contentsOf: original)), "바이트로는 원본과 다르다")
    #expect(try rgba(unpainted.pngData).bytes == (try rgba(Data(contentsOf: original))).bytes, "픽셀은 원본과 같다")

    await #expect(throws: ProcessorError.maskNotPainted) {
      try await processor.confirm(id, fields: proposal.fields.allowed!, maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    }
    #expect(await processor.snapshot().items.first?.state == .ready)
    #expect(!FileManager.default.fileExists(atPath: store.artifactURL(draft.id, id + ".png").path), "사본을 쓰지 않는다")
    #expect(try await processor.outboundReceipts().isEmpty)
  }

  /// 민감 상자 가운데가 원본으로 남은 사본(일부만 칠함)과 가림을 40픽셀 아래에 칠한 사본은 픽셀 검증에서 거절한다.
  @Test func partlyPaintedOrMisplacedCopiesAreRefused() async throws {
    let t = truths[0]
    let store = ReceiptDraftStore(root: tempRoot())
    let draft = try store.create(source: .share, photos: [try photo(t)])
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: TruthRecognizer())
    await processor.run()
    let id = try #require(await processor.snapshot().items.first?.id)
    let proposal = try await processor.proposal(id)
    let plan = proposal.maskPlan(lineIDs: Set(proposal.suggestedMaskLineIDs), regions: [])
    let image = try ImageLoading.cgImage(store.photoURL(draft.id, draft.photoFileNames[0]))
    let painted = try Masking.render(image, plan: plan)
    #expect(MaskPaint.isPainted(try png(painted), plan: plan))

    let card = try #require(t.sensitive.last?.rect)
    let hole = CGRect(x: (card[0] + card[2]) / 2 - 6, y: (card[1] + card[3]) / 2 - 3, width: 12, height: 6)
    #expect(!MaskPaint.isPainted(try png(painted, whiteOut: hole), plan: plan), "일부만 칠함")

    let dy = 40 / Double(t.height)
    func shifted(_ polygons: [[CGPoint]]) -> [[CGPoint]] { polygons.map { $0.map { CGPoint(x: $0.x, y: $0.y + dy) } } }
    let misplaced = try Masking.render(
      image, plan: MaskPlan(black: shifted(plan.black), restore: shifted(plan.restore), cover: shifted(plan.cover)))
    #expect(!MaskPaint.isPainted(try png(misplaced), plan: plan), "어긋난 자리")
  }
}

/// 사본처럼 PNG로 인코딩한다. `whiteOut`(위 기준 픽셀)이 있으면 그 자리를 흰색으로 남긴다.
private func png(_ image: CGImage, whiteOut: CGRect? = nil) throws -> Data {
  var output = image
  if let whiteOut {
    let ctx = try #require(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(
      CGRect(
        x: whiteOut.minX, y: Double(image.height) - whiteOut.maxY, width: whiteOut.width, height: whiteOut.height))
    output = try #require(ctx.makeImage())
  }
  let data = NSMutableData()
  let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(encoder, output, nil)
  #expect(CGImageDestinationFinalize(encoder))
  return data as Data
}

private struct RGBA {
  let width: Int
  let bytes: [UInt8]
  func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(bytes[(y * width + x) * 4..<(y * width + x) * 4 + 3]) }
  func isBlack(_ x: Int, _ y: Int) -> Bool { pixel(x, y) == [0, 0, 0] }
  func isInk(_ x: Int, _ y: Int) -> Bool { pixel(x, y).allSatisfy { $0 < 128 } }
}

private func rgba(_ png: Data) throws -> RGBA {
  let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let ctx = try #require(
    CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return RGBA(width: image.width, bytes: bytes)
}
