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
    let outcome = try store().importFiles([try photo(), .unsupported, pdf("broken.pdf"), .unsupported], source: .share)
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
      // 검토 화면이 보이는 값처럼 정규화해 확인한다(가게 이름 앞뒤 공백 등).
      let f = proposal.fields
      let shown = ReviewForm.validate(
        date: f.date, amount: ReviewForm.amountText(minor: f.amountMinor, currency: f.currency), currency: f.currency,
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
