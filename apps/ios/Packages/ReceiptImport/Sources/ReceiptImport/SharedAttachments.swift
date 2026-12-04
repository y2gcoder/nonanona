import Foundation
import UniformTypeIdentifiers

/// 공유 메뉴로 받은 첨부를 가져올 파일로 바꾼다.
@MainActor
public enum SharedAttachments {
  /// 사진 표현이 있으면 사진으로 담는다(PDF 표현을 같이 주는 스크린샷 편집기 등). PDF만 있을 때 PDF로 담는다.
  public static func isPhoto(_ provider: NSItemProvider) -> Bool {
    provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
  }

  public static func isPDF(_ provider: NSItemProvider) -> Bool {
    !isPhoto(provider) && provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
  }

  /// 첨부를 `folder`로 복사한다(시스템이 준 파일은 콜백이 끝나면 사라진다). 사진도 바이트가 아닌 파일로 넘긴다
  /// (30장을 바이트로 들고 있으면 공유 확장의 메모리 한도를 넘을 수 있다). 읽지 못한 PDF는 그 PDF만 열 수 없는 것으로,
  /// 사진이나 PDF가 아닌 첨부는 그대로 알린다. 읽지 못한 사진은 던진다.
  public static func files(from providers: [NSItemProvider], copyingInto folder: URL) async throws -> [IncomingFile] {
    var files: [IncomingFile] = []
    for provider in providers {
      if isPhoto(provider) {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
        let copy = try await copy(provider, as: type, into: folder)
        files.append(
          .photo(IncomingPhoto(fileExtension: type.preferredFilenameExtension ?? "img", content: .file(copy))))
      } else if isPDF(provider) {
        files.append((try? await copy(provider, as: .pdf, into: folder)).map { .pdf($0) } ?? .skipped(.unreadable))
      } else {
        files.append(.skipped(.unsupported))
      }
    }
    return files
  }

  private static func copy(_ provider: NSItemProvider, as type: UTType, into folder: URL) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
        guard let url else { return continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
        let copy = folder.appending(path: UUID().uuidString + "." + (type.preferredFilenameExtension ?? "data"))
        do {
          try FileManager.default.copyItem(at: url, to: copy)
          continuation.resume(returning: copy)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }
}
