import CoreGraphics
import Darwin
import Foundation
import PDFKit
import Testing

@testable import ReceiptImport

/// PDF를 쪽 사진으로 바꿔 사진과 같은 초안에 담는다(apps/fixtures/pdf, 두 앱 공통 가상 자료). 이슈 #118.
struct FileImportTests {
  private static let pdfs = PDFResolutionTests.fixtures.appending(path: "pdf")
  private static let textLayerMarker = "SYNTHETIC-PDF-TEXT-LAYER"
  private static let metadataMarker = "SYNTHETIC-PDF-METADATA"

  private func store() -> ReceiptDraftStore {
    ReceiptDraftStore(root: FileManager.default.temporaryDirectory.appending(path: "pdf-import-\(UUID().uuidString)"))
  }

  private func pdf(_ name: String) -> IncomingFile { .pdf(Self.pdfs.appending(path: name)) }

  /// 가져오기가 쪽을 그려 두는 임시 폴더에 남은 것.
  private func leftovers(in store: ReceiptDraftStore) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: store.incomingDirectory.path)) ?? []
  }

  private static func isExcludedFromBackup(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
  }

  private func isExcludedFromBackup(_ url: URL) -> Bool { Self.isExcludedFromBackup(url) }

  private func photo() throws -> IncomingFile {
    .photo(
      IncomingPhoto(
        fileExtension: "png",
        content: .data(try Data(contentsOf: PDFResolutionTests.fixtures.appending(path: "receipts/receipt-r04.png")))))
  }

  /// 초안 폴더의 모든 파일(처리 파일 포함).
  private func files(in store: ReceiptDraftStore) -> [URL] {
    let walker = FileManager.default.enumerator(at: store.root, includingPropertiesForKeys: [.isRegularFileKey])
    return (walker?.allObjects as? [URL] ?? []).filter {
      (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
  }

  private func containsPDFTraces(_ data: Data) -> Bool {
    let needles = ["%PDF", Self.textLayerMarker, Self.metadataMarker].flatMap { text in
      [Data(text.utf8), text.data(using: .utf16BigEndian)!, text.data(using: .utf16LittleEndian)!]
    }
    return needles.contains { data.range(of: $0) != nil }
  }

  @Test func pagesJoinPhotosInOrderAsOneReceiptEach() throws {
    let store = store()
    let outcome = try store.importFiles([try photo(), pdf("text-receipts.pdf")], source: .share)
    #expect(outcome.skipped.isEmpty)
    #expect(outcome.drafts.count == 1)
    let draft = try #require(outcome.drafts.first)
    #expect(draft.photoFileNames == ["photo-01.png", "photo-02.png", "photo-03.png"])
    for url in store.photoURLs(of: draft).dropFirst() {
      let png = try Data(contentsOf: url)
      #expect(Set(try PNGChunks.names(png)).isSubset(of: PNGChunks.allowed))
      #expect(!containsPDFTraces(png))
      let image = try ImageLoading.cgImage(url)
      // A4(595×842pt)를 150dpi로 그린다.
      #expect((image.width, image.height) == (1240, 1754))
    }
    #expect(!files(in: store).contains { $0.pathExtension.lowercased() == "pdf" })
  }

  @Test func lockedAndBrokenPDFsAreReportedWhileOthersAreKept() throws {
    let store = store()
    let outcome = try store.importFiles(
      [pdf("encrypted.pdf"), pdf("scanned-receipts.pdf"), pdf("broken.pdf"), try photo()], source: .picker)
    #expect(outcome.skipped == [.locked, .unreadable])
    #expect(outcome.pageCount == 5)
    #expect(outcome.skippedNotice == "암호가 걸린 PDF 1개는 담지 못했어요. 열 수 없는 PDF 1개는 담지 못했어요.")
    let missing = try store.importFiles([.pdf(Self.pdfs.appending(path: "no-such-file.pdf"))], source: .share)
    #expect(missing == ImportOutcome(drafts: [], skipped: [.unreadable]))
    #expect(store.list().count == 1)
  }

  @Test func filesThatAreNeitherPhotoNorPDFAreReported() throws {
    let outcome = try store().importFiles(
      [try photo(), .skipped(.unsupported), pdf("broken.pdf"), .skipped(.unsupported)], source: .share)
    #expect(outcome.pageCount == 1)
    #expect(outcome.skippedNotice == "열 수 없는 PDF 1개는 담지 못했어요. 사진이나 PDF가 아닌 파일 2개는 담지 못했어요.")
  }

  @Test func photosOnlyUpToThirtySplitIntoDraftsOfTen() throws {
    let store = store()
    let outcome = try store.importFiles(try (0..<25).map { _ in try photo() }, source: .share)
    #expect(outcome.drafts.map(\.photoFileNames.count) == [10, 10, 5])
    #expect(outcome.skipped.isEmpty)
  }

  @Test func moreThanThirtyPhotosAreRefusedWhole() throws {
    let store = store()
    let photos = try (0..<31).map { _ in try photo() }
    #expect(throws: ReceiptDraftError.photoCount) { try store.importFiles(photos, source: .share) }
    #expect(store.list().isEmpty)
  }

  @Test func mixedShareSplitsAcrossPhotosAndPages() throws {
    let store = store()
    let files = try (0..<8).map { _ in try photo() } + [pdf("scanned-receipts.pdf")]
    let outcome = try store.importFiles(files, source: .share)
    #expect(outcome.drafts.map(\.photoFileNames.count) == [10, 2])
  }

  @Test func thirtyPagesSplitIntoDraftsOfTen() throws {
    let store = store()
    let outcome = try store.importFiles([pdf("long-30.pdf")], source: .share)
    #expect(outcome.drafts.map(\.photoFileNames.count) == [10, 10, 10])
    #expect(outcome.skippedNotice == nil)
  }

  @Test func photosKeepTheirPlaceAndAPDFOverTheLimitIsSkippedWhole() throws {
    let store = store()
    let outcome = try store.importFiles([pdf("long-30.pdf"), try photo(), pdf("text-receipts.pdf")], source: .share)
    #expect(outcome.skipped == [.tooManyPages])
    #expect(outcome.pageCount == 3)
    #expect(outcome.skippedNotice == "PDF 1개는 쪽이 너무 많아 담지 못했어요(30쪽까지).")
  }

  @Test func failedWriteRemovesDraftsMadeInThisImport() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "pdf-import-\(UUID().uuidString)")
    let store = ReceiptDraftStore(root: root, writeFault: { $0.lastPathComponent == "photo-05.png" })
    let thirty = Self.pdfs.appending(path: "long-30.pdf")
    #expect(throws: ReceiptStorageError.writeFailed) { try store.importFiles([.pdf(thirty)], source: .share) }
    #expect(store.list().isEmpty)
    #expect(leftovers(in: store).isEmpty, "그린 쪽은 실패해도 지운다")
  }

  /// 둘째 쪽 크기가 0인 PDF. 그 PDF만 열 수 없는 것으로 알리고 함께 받은 사진은 담는다(Android와 같다).
  @Test func aPageThatCannotBeDrawnSkipsOnlyItsPDF() throws {
    let document = try #require(PDFDocument(url: Self.pdfs.appending(path: "text-receipts.pdf")))
    document.page(at: 1)?.setBounds(.zero, for: .mediaBox)
    document.page(at: 1)?.setBounds(.zero, for: .cropBox)
    let url = FileManager.default.temporaryDirectory.appending(path: "zero-page-\(UUID().uuidString).pdf")
    #expect(document.write(to: url))
    defer { try? FileManager.default.removeItem(at: url) }
    let store = store()
    let outcome = try store.importFiles([try photo(), .pdf(url)], source: .share)
    #expect(outcome.skipped == [.unreadable])
    #expect(outcome.drafts.map(\.photoFileNames.count) == [1])
    #expect(outcome.skippedNotice == "열 수 없는 PDF 1개는 담지 못했어요.")
    #expect(leftovers(in: store).isEmpty, "그리던 쪽은 남기지 않는다")
  }

  /// 날짜·가게·합계만 있는 쪽은 가릴 것이 없어 사본이 쪽 그림과 바이트까지 같다. 그래도 사진처럼 보낼 수 있다.
  @Test func pageWithNothingToMaskCrossesTheDeviceBoundary() async throws {
    let store = store()
    let draft = try #require(try store.importFiles([pdf("text-receipts.pdf")], source: .share).drafts.first)
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: PlainRecognizer())
    await processor.run()
    for item in await processor.snapshot().items {
      let proposal = try await processor.proposal(item.id)
      #expect(proposal.suggestedMaskLineIDs.isEmpty)
      try await processor.confirm(item.id, fields: proposal.fields.allowed!, maskLineIDs: [])
    }
    let outbound = try await processor.outboundReceipts()
    let pages = try store.photoURLs(of: draft).map { try Data(contentsOf: $0) }
    #expect(outbound.map(\.artifactPNG) == pages)
  }

  /// 가림 판정은 바이트가 아니라 픽셀이다. 온통 검은 쪽은 검게 칠해도 사본이 쪽 그림과 같은 바이트지만, 가림 자리가 검정이라
  /// 확인하고 내보낸다(예전 바이트 비교는 이 쪽을 거절했다).
  @Test func maskOnAnAlreadyBlackPageIsAcceptedThoughTheCopyEqualsThePage() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "black-\(UUID().uuidString).pdf")
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(box)
    context.endPDFPage()
    context.closePDF()
    defer { try? FileManager.default.removeItem(at: url) }
    let store = store()
    let draft = try #require(try store.importFiles([.pdf(url)], source: .share).drafts.first)
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: PlainRecognizer())
    await processor.run()
    let item = try #require(await processor.snapshot().items.first)
    let proposal = try await processor.proposal(item.id)
    try await processor.confirm(item.id, fields: proposal.fields.allowed!, maskLineIDs: [PlainRecognizer.totalLine])
    let outbound = try await processor.outboundReceipts()
    #expect(outbound.map(\.artifactPNG) == [try Data(contentsOf: store.photoURL(draft.id, draft.photoFileNames[0]))])
  }

  /// 공유 확장이 받은 첨부: 읽지 못한 PDF와 사진·PDF가 아닌 첨부는 알리고, 나머지는 복사본으로 넘긴다.
  @MainActor
  @Test func sharedAttachmentThatCannotBeReadSkipsOnlyItself() async throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "shared-\(UUID().uuidString)")
    let photo = NSItemProvider()
    photo.registerFileRepresentation(for: .png) { completion in
      completion(PDFResolutionTests.fixtures.appending(path: "receipts/receipt-r04.png"), false, nil)
      return nil
    }
    let failing = NSItemProvider()
    failing.registerFileRepresentation(for: .pdf) { completion in
      completion(nil, false, CocoaError(.fileReadNoPermission))
      return nil
    }
    let good = NSItemProvider()
    good.registerFileRepresentation(for: .pdf) { completion in
      completion(Self.pdfs.appending(path: "text-receipts.pdf"), false, nil)
      return nil
    }
    let text = NSItemProvider(object: "메모" as NSString)
    var copies: URL?
    let kinds = try await TransientFolder.using(in: parent) { folder in
      copies = folder
      return try await SharedAttachments.files(from: [photo, failing, text, good], copyingInto: folder).map { file in
        switch file {
        case .photo(let photo):
          guard case .file(let url) = photo.content else { return "photo-bytes" }
          return url.deletingLastPathComponent() == folder ? "photo" : "photo-elsewhere"
        case .pdf(let url): return url.deletingLastPathComponent() == folder ? "pdf" : "pdf-elsewhere"
        case .skipped(let reason): return "\(reason)"
        }
      }
    }
    #expect(kinds == ["photo", "unreadable", "unsupported", "pdf"])
    #expect(!FileManager.default.fileExists(atPath: try #require(copies).path), "돌아가기 전에 복사본을 지운다")
  }

  /// 확장이 끝나기 전에 멈춰 남은 폴더(잠금이 풀림)는 다음에 지운다. 지금 쓰는 다른 가져오기의 폴더(잠금을 쥠)는 둔다.
  @Test func leftoversFromAStoppedRunAreRemovedNextTime() throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "transient-\(UUID().uuidString)")
    let stopped = try TransientFolder.lease(in: parent)
    try Data("%PDF-1.7".utf8).write(to: stopped.folder.appending(path: "copy.pdf"))
    stopped.release()
    let live = try TransientFolder.lease(in: parent)
    defer { live.release() }
    struct Stop: Error {}
    #expect(throws: Stop.self) { try TransientFolder.using(in: parent) { _ in throw Stop() } }
    let remaining = try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted()
    #expect(remaining == [live.folder.lastPathComponent, live.lock.lastPathComponent].sorted())
  }

  /// 스캔형 PDF 첫 쪽을 그린 뒤 프로세스가 강제로 끝난 경우. 가리기 전 쪽 그림은 백업에서 뺀 폴더에만 있고,
  /// 다음 가져오기가 없어도 다음 시작(앱·공유 확장)에서 지운다.
  @Test func pageLeftByAKilledImportIsNotBackedUpAndIsRemovedAtNextStart() throws {
    let store = store()
    let killed = try TransientFolder.lease(in: store.incomingDirectory)
    try store.writeProtected(
      try PDFPages(Self.pdfs.appending(path: "scanned-receipts.pdf")).png(page: 0),
      to: killed.folder.appending(path: "page.png"))
    killed.release()
    #expect(leftovers(in: store).count == 2, "쪽 폴더와 잠금 파일이 남는다")
    store.removeLeftoverPages()
    #expect(leftovers(in: store).isEmpty)
    #expect(isExcludedFromBackup(store.incomingDirectory.deletingLastPathComponent()))
  }

  /// 처음 설치한 기기의 첫 가져오기도 가리기 전 쪽 그림을 백업에서 뺀 폴더 안에만 쓴다(쓰는 순간에 이미 빠져 있다).
  @Test func pagesAreWrittenOnlyWhereBackupIsExcluded() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "pdf-import-\(UUID().uuidString)")
    let writes = Writes()
    let store = ReceiptDraftStore(
      root: root,
      writeFault: { url in
        writes.record(url, excluded: Self.isExcludedFromBackup(root.appending(path: "drafts")))
        return false
      })
    _ = try store.importFiles([pdf("scanned-receipts.pdf")], source: .share)
    let pages = writes.all.filter { $0.url.path.contains("/.incoming/") }
    #expect(pages.count == 4)
    #expect(pages.allSatisfy { $0.url.path.hasPrefix(root.appending(path: "drafts").path) && $0.excluded })
  }

  @Test func rotatedPageRendersUpright() throws {
    let document = try #require(PDFDocument(url: Self.pdfs.appending(path: "text-receipts.pdf")))
    document.page(at: 0)?.rotation = 90
    let url = FileManager.default.temporaryDirectory.appending(path: "rotated-\(UUID().uuidString).pdf")
    #expect(document.write(to: url))
    defer { try? FileManager.default.removeItem(at: url) }
    let png = try PDFPages(url).png(page: 0)
    let image = try #require(
      CGImageSourceCreateWithData(png as CFData, nil).flatMap {
        CGImageSourceCreateImageAtIndex($0, 0, nil)
      })
    #expect((image.width, image.height) == (1754, 1240))
    // 글자를 그린 쪽(돌리기 전 위쪽)이 돌린 뒤 오른쪽에 있다.
    let ink = try #require(InkBounds(image))
    #expect(ink.midX > Double(image.width) / 2)
  }

  /// 쪽을 한 장씩 그리고 놓으므로 30쪽을 담아도 최대 메모리가 4쪽과 거의 같다. 숫자는 PR 본문에 남긴다.
  /// 프로세스 전체 메모리를 재므로 다른 시험과 함께 돌면 그 몫이 섞인다. 혼자 돈다:
  /// `PDF_MEMORY=1 swift test --filter memoryDoesNotGrowWithPageCount`
  @Test(.enabled(if: ProcessInfo.processInfo.environment["PDF_MEMORY"] == "1"))
  func memoryDoesNotGrowWithPageCount() throws {
    func peakGrowth(_ name: String) throws -> (megabytes: Double, seconds: Double, pages: Int) {
      let store = store()
      let sampler = FootprintSampler()
      let start = ContinuousClock.now
      let outcome = try store.importFiles([pdf(name)], source: .share)
      let elapsed = ContinuousClock.now - start
      let growth = sampler.stop()
      return (
        Double(growth) / 1_048_576, Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds),
        outcome.pageCount
      )
    }
    _ = try peakGrowth("scanned-receipts.pdf")
    let four = try peakGrowth("scanned-receipts.pdf")
    let thirty = try peakGrowth("long-30.pdf")
    print(
      String(
        format: "pdf-import peak growth: %d pages %.1f MB %.2f s, %d pages %.1f MB %.2f s", four.pages,
        four.megabytes, four.seconds, thirty.pages, thirty.megabytes, thirty.seconds))
    #expect(thirty.pages == 30)
    #expect(thirty.megabytes < four.megabytes + 16, "30쪽 \(thirty.megabytes)MB, 4쪽 \(four.megabytes)MB")
  }

  /// 기기 밖으로 나가는 것은 확인한 가린 쪽 사진뿐이다. PDF 원본·글자 층·문서 정보는 바이트로도, 픽셀로도 따라가지 않는다.
  @Test func onlyMaskedPageImagesCrossTheDeviceBoundary() async throws {
    let store = store()
    let draft = try #require(
      try store.importFiles([pdf("scanned-receipts.pdf"), pdf("text-receipts.pdf")], source: .share).drafts.first)
    let processor = try ReceiptProcessor(store: store, draft: draft, recognizer: VisionReceiptRecognizer())
    await processor.run()
    for item in await processor.snapshot().items where item.state == .ready {
      let proposal = try await processor.proposal(item.id)
      #expect(!proposal.ocr.lines.contains { $0.text.contains(Self.textLayerMarker) }, "보이지 않는 글자 층은 읽히지 않는다")
      // 검토 화면이 보이는 값처럼 정규화해 확인한다(가게 이름 앞뒤 공백 등). 날짜가 빈 제안은 사용자가 넣은 날짜로 확인한다.
      let f = proposal.fields
      let shown = ReviewForm.validate(
        date: f.date ?? "2026-11-09", amount: ReviewForm.amountText(minor: f.amountMinor, currency: f.currency),
        currency: f.currency,
        merchant: f.merchant ?? "")
      guard case .success(let fields) = shown else {
        Issue.record("\(item.id): \(shown)")
        continue
      }
      try await processor.confirm(item.id, fields: fields, maskLineIDs: Set(proposal.suggestedMaskLineIDs))
    }
    let outbound = try await processor.outboundReceipts()
    // iOS Vision은 여섯 쪽 모두 제안을 낸다. macOS Vision은 쪽에 따라 합계를 놓치므로 한 쪽 이상만 요구한다.
    #if os(iOS)
      #expect(outbound.count == 6)
    #else
      #expect(!outbound.isEmpty)
    #endif
    for receipt in outbound {
      #expect(!containsPDFTraces(receipt.artifactPNG))
      #expect(Set(try PNGChunks.names(receipt.artifactPNG)).isSubset(of: PNGChunks.allowed))
      let reread = try VisionReceiptRecognizer().recognize(
        try #require(
          CGImageSourceCreateWithData(receipt.artifactPNG as CFData, nil).flatMap {
            CGImageSourceCreateImageAtIndex($0, 0, nil)
          }))
      #expect(!reread.lines.contains { $0.text.contains(Self.textLayerMarker) })
    }
    #expect(!files(in: store).contains { (try? Data(contentsOf: $0)).map(containsPDFTraces) ?? false })
  }
}

/// 흰 바탕이 아닌 픽셀의 범위(왼쪽 위 원점).
private struct InkBounds {
  let midX: Double

  init?(_ image: CGImage) {
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height)
    guard
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var minX = width
    var maxX = -1
    for y in 0..<height {
      for x in 0..<width where pixels[y * width + x] < 128 {
        minX = min(minX, x)
        maxX = max(maxX, x)
      }
    }
    guard maxX >= 0 else { return nil }
    midX = Double(minX + maxX) / 2
  }
}

/// 프로세스의 phys_footprint를 2ms마다 재서 시작보다 늘어난 최댓값을 돌려준다.
private final class FootprintSampler: @unchecked Sendable {
  private let lock = NSLock()
  private var running = true
  private var peak: UInt64
  private let baseline: UInt64
  private let thread: Thread?

  init() {
    baseline = Self.footprint()
    peak = baseline
    let box = WeakBox()
    thread = Thread {
      while let sampler = box.value, sampler.sample() { usleep(2_000) }
    }
    box.value = self
    thread?.start()
  }

  private func sample() -> Bool {
    let now = Self.footprint()
    lock.lock()
    defer { lock.unlock() }
    peak = max(peak, now)
    return running
  }

  func stop() -> UInt64 {
    _ = sample()
    lock.lock()
    running = false
    let result = peak - baseline
    lock.unlock()
    return result
  }

  static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? info.phys_footprint : 0
  }

  private final class WeakBox: @unchecked Sendable {
    weak var value: FootprintSampler?
  }
}

/// 가게·날짜·합계만 읽히는 쪽(카드 번호 같은 가릴 것이 없는 예약 확인서).
private struct PlainRecognizer: ReceiptRecognizer {
  static let totalLine = 2

  func recognize(_ url: URL) throws -> OCRResult {
    OCRResult(
      pixelWidth: 1240, pixelHeight: 1754,
      lines: [
        OCRLine(id: 0, text: "ナノ食堂", x: 0.1, y: 0.1, width: 0.3, height: 0.02),
        OCRLine(id: 1, text: "2026/11/03", x: 0.1, y: 0.15, width: 0.3, height: 0.02),
        OCRLine(id: Self.totalLine, text: "合計 ¥1,200", x: 0.1, y: 0.2, width: 0.4, height: 0.02),
      ])
  }
}

/// 저장소가 파일을 쓴 순서와 그때 초안 폴더가 백업에서 빠져 있었는지.
private final class Writes: @unchecked Sendable {
  private let lock = NSLock()
  private var records: [(url: URL, excluded: Bool)] = []

  var all: [(url: URL, excluded: Bool)] { lock.withLock { records } }

  func record(_ url: URL, excluded: Bool) { lock.withLock { records.append((url, excluded)) } }
}
