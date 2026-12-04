import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 가져올 PDF를 열지 못한 이유. 화면은 이 값으로 "암호가 걸려 있어요", "열 수 없어요"를 고른다.
public enum PDFImportFailure: String, Error, Equatable, Sendable {
  /// 열려면 암호가 필요하다. 앱은 암호를 묻지 않는다.
  case locked
  /// PDF로 읽을 수 없거나 쪽이 없다.
  case unreadable
}

/// 기기 안에서 PDF 쪽을 사진(PNG)으로 바꾼다. 쪽 이미지는 픽셀만 담아 PDF의 글자 층·문서 정보·첨부가 따라가지 않는다.
/// 한 번에 한 쪽만 그리고 해제하므로 메모리는 쪽 수가 아니라 쪽 하나의 크기를 따른다.
public final class PDFPages: @unchecked Sendable {
  /// 1pt(1/72인치)를 몇 픽셀로 그릴지. 150dpi. iOS Vision에서 8.5pt 글자의 카드 번호를 놓치지 않는 가장 낮은 단계가
  /// 125dpi였고, 150dpi는 7pt 글자에 그 픽셀 높이를 준다. 측정은 `PDFResolutionTests.sweep`.
  public static let pixelsPerPoint: CGFloat = 150.0 / 72.0
  /// OCR·가림 디코딩의 긴 변 상한(`ImageLoading`)과 같다. 더 크게 그려도 읽을 때 줄어든다.
  public static let maxPixelSide: CGFloat = 3_000

  public let pageCount: Int
  private let document: PDFDocument

  public init(_ url: URL) throws(PDFImportFailure) {
    guard let document = PDFDocument(url: url) else { throw .unreadable }
    if document.isLocked { throw .locked }
    guard document.pageCount > 0 else { throw .unreadable }
    self.document = document
    pageCount = document.pageCount
  }

  /// `index` 쪽(0부터)을 흰 바탕 RGB PNG로 그린다. 메타데이터 청크를 쓰지 않는다.
  public func png(page index: Int, pixelsPerPoint: CGFloat = PDFPages.pixelsPerPoint) throws(PDFImportFailure) -> Data {
    var result: Data?
    autoreleasepool { result = render(index, pixelsPerPoint: pixelsPerPoint) }
    guard let result else { throw .unreadable }
    return result
  }

  private func render(_ index: Int, pixelsPerPoint: CGFloat) -> Data? {
    guard let page = document.page(at: index) else { return nil }
    let box = page.bounds(for: .cropBox)
    let quarterTurns = ((page.rotation % 360) + 360) % 360 / 90
    let size = quarterTurns % 2 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    guard size.width > 0, size.height > 0 else { return nil }
    let scale = min(pixelsPerPoint, Self.maxPixelSide / max(size.width, size.height))
    let width = max(1, Int((size.width * scale).rounded()))
    let height = max(1, Int((size.height * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
    // PDFKit이 쪽 회전과 cropBox 원점을 적용한다.
    page.draw(with: .cropBox, to: context)
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return try? PNGChunks.stripAncillary(data as Data)
  }
}
