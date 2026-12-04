import Foundation

/// 공유·가져오기에서 받은 파일 하나. PDF는 쪽마다 사진 한 장(영수증 한 건)이 된다.
public enum IncomingFile: Sendable {
  case photo(IncomingPhoto)
  case pdf(URL)
  /// 사진도 PDF도 아닌 파일. 담지 않고 알린다.
  case unsupported
}

/// 담지 못한 파일과 이유. 나머지 파일은 그대로 담는다.
public enum SkippedFile: Equatable, Sendable {
  case locked
  case unreadable
  /// 이 PDF까지 담으면 한 번에 담는 상한(`ReceiptDraftStore.maxImportPages`)을 넘는다. 사진은 먼저 자리를 잡는다.
  case tooManyPages
  case unsupported
}

public struct ImportOutcome: Equatable, Sendable {
  /// 받은 순서대로 `maxPhotos`장씩 나눈 초안.
  public let drafts: [ReceiptDraft]
  public let skipped: [SkippedFile]

  public var pageCount: Int { drafts.reduce(0) { $0 + $1.photoFileNames.count } }

  /// 공유 확장과 앱이 같이 쓰는 안내. 담지 못한 파일이 없으면 nil.
  public var skippedNotice: String? {
    guard !skipped.isEmpty else { return nil }
    func count(_ reason: SkippedFile) -> Int { skipped.filter { $0 == reason }.count }
    return [
      count(.locked) > 0 ? "암호가 걸린 PDF \(count(.locked))개는 담지 못했어요." : nil,
      count(.unreadable) > 0 ? "열 수 없는 PDF \(count(.unreadable))개는 담지 못했어요." : nil,
      count(.tooManyPages) > 0
        ? "PDF \(count(.tooManyPages))개는 쪽이 너무 많아 담지 못했어요(\(ReceiptDraftStore.maxImportPages)쪽까지)." : nil,
      count(.unsupported) > 0 ? "사진이나 PDF가 아닌 파일 \(count(.unsupported))개는 담지 못했어요." : nil,
    ].compactMap { $0 }.joined(separator: " ")
  }
}

extension ReceiptDraftStore {
  /// 한 번 가져오기에서 담는 사진과 PDF 쪽의 합계 상한.
  public static let maxImportPages = 30

  /// 받은 파일을 순서대로 펼쳐 `maxPhotos`장씩 초안으로 담는다. PDF는 담을 때 한 쪽씩 그려 쓰고 원본은 초안에 두지 않는다.
  /// 암호가 걸렸거나 열 수 없는 PDF, 상한을 넘기는 PDF는 건너뛰고 나머지를 담는다.
  /// 사진만으로 상한을 넘으면 앞쪽만 담지 않고 `ReceiptDraftError.photoCount`를 던진다(아무것도 쓰지 않는다).
  /// 초안 하나라도 쓰지 못하면 이번에 만든 초안을 모두 지우고 던진다(다시 시도해도 중복이 생기지 않게).
  public func importFiles(_ files: [IncomingFile], source: DraftSource) throws -> ImportOutcome {
    // 사진(공유·고르기에서 최대 maxPhotos장)이 먼저 자리를 잡고, PDF는 받은 순서대로 남은 쪽 수 안에서 담는다.
    var remaining = Self.maxImportPages - files.filter { if case .photo = $0 { true } else { false } }.count
    guard remaining >= 0 else { throw ReceiptDraftError.photoCount }
    var photos: [IncomingPhoto] = []
    var skipped: [SkippedFile] = []
    for file in files {
      switch file {
      case .photo(let photo):
        photos.append(photo)
      case .unsupported:
        skipped.append(.unsupported)
      case .pdf(let url):
        do {
          let pdf = try PDFPages(url)
          guard pdf.pageCount <= remaining else {
            skipped.append(.tooManyPages)
            continue
          }
          remaining -= pdf.pageCount
          photos += (0..<pdf.pageCount).map { IncomingPhoto(fileExtension: "png", content: .pdfPage(pdf, $0)) }
        } catch .locked {
          skipped.append(.locked)
        } catch {
          skipped.append(.unreadable)
        }
      }
    }
    var drafts: [ReceiptDraft] = []
    do {
      for start in stride(from: 0, to: photos.count, by: Self.maxPhotos) {
        let chunk = Array(photos[start..<min(start + Self.maxPhotos, photos.count)])
        drafts.append(try create(source: source, photos: chunk))
      }
    } catch {
      for draft in drafts { try? FileManager.default.removeItem(at: draftURL(draft.id)) }
      throw error
    }
    return ImportOutcome(drafts: drafts, skipped: skipped)
  }
}
