import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import ReceiptImport

/// 가림이 사본 픽셀에 칠해졌는지 보는 규칙(#129). Android `MaskPaintTest`와 같은 경우를 본다.
struct MaskPaintTests {
  private let width = 200
  private let height = 120

  /// 위 기준 픽셀 사각형을 0~1 네 점으로.
  private func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [CGPoint] {
    [(x0, y0), (x1, y0), (x1, y1), (x0, y1)].map { CGPoint(x: $0.0 / Double(width), y: $0.1 / Double(height)) }
  }

  private var tilted: [CGPoint] {
    [(30.0, 80.0), (170.0, 70.0), (172.0, 100.0), (32.0, 110.0)].map {
      CGPoint(x: $0.0 / Double(width), y: $0.1 / Double(height))
    }
  }

  /// 옅은 바탕에 세로 줄(글자 대신)이 있는 사진. `draw`로 그 위에 더 그린다(CG 좌표, 왼쪽 아래 기준).
  private func photo(alpha: Bool = false, _ draw: (CGContext) -> Void = { _ in }) throws -> Data {
    let ctx = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue))
    ctx.setFillColor(CGColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(red: 0.16, green: 0.16, blue: 0.16, alpha: 1))
    for x in stride(from: 10, to: 190, by: 6) { ctx.fill(CGRect(x: x, y: 10, width: 3, height: 100)) }
    draw(ctx)
    return try encode(try #require(ctx.makeImage()))
  }

  private func encode(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(encoder, image, nil)
    #expect(CGImageDestinationFinalize(encoder))
    return data as Data
  }

  private func image(_ png: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  }

  @Test func nothingToPaintAcceptsTheUnchangedPhotoWithoutReadingIt() throws {
    #expect(MaskPaint.isPainted(try photo(), plan: MaskPlan(black: [])))
    #expect(MaskPaint.isPainted(Data([1, 2, 3]), plan: MaskPlan(black: [])), "칠할 것이 없으면 풀지 않는다")
  }

  @Test func paintedBandsAndRestoredBoxesPass() throws {
    let plan = MaskPlan(
      black: [box(20, 30, 180, 70), tilted], restore: [box(60, 40, 100, 60)], cover: [box(70, 45, 80, 55)])
    let painted = try Masking.render(try image(try photo()), plan: plan)
    #expect(MaskPaint.isPainted(try encode(painted), plan: plan))
  }

  @Test func antialiasedEdgesStillPass() throws {
    let png = try photo { ctx in
      ctx.setShouldAntialias(true)
      ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
      ctx.addLines(between: tilted.map { CGPoint(x: $0.x * 200, y: (1 - $0.y) * 120) })
      ctx.closePath()
      ctx.fillPath()
    }
    #expect(MaskPaint.isPainted(png, plan: MaskPlan(black: [tilted])))
  }

  @Test func aSingleUnpaintedPixelInsideIsRefused() throws {
    let band = MaskPlan(black: [box(20, 30, 180, 70)])
    let painted = try photo { ctx in
      ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
      ctx.fill(CGRect(x: 20, y: 50, width: 160, height: 40))
    }
    #expect(MaskPaint.isPainted(painted, plan: band))
    let holed = try photo { ctx in
      ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
      ctx.fill(CGRect(x: 20, y: 50, width: 160, height: 40))
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fill(CGRect(x: 100, y: 69, width: 1, height: 1))
    }
    #expect(!MaskPaint.isPainted(holed, plan: band))
  }

  @Test func translucentBlackIsNotPaint() throws {
    let band = MaskPlan(black: [box(20, 30, 180, 70)])
    let translucent = try photo(alpha: true) { ctx in
      ctx.setBlendMode(.copy)
      ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
      ctx.fill(CGRect(x: 20, y: 50, width: 160, height: 40))
    }
    #expect(!MaskPaint.isPainted(translucent, plan: band))
  }

  @Test func unreadableCopyIsRefused() {
    #expect(!MaskPaint.isPainted(Data([1, 2, 3]), plan: MaskPlan(black: [box(20, 30, 180, 70)])))
  }

  /// 이전 확인분 비교(#129): 불투명 RGB 원본과 같은 픽셀의 RGBA 사본은 같은 픽셀이다(Android와 같은 판정). 한 픽셀이라도 다르면 다르다.
  @Test func opaqueRgbAndRgbaWithTheSamePixelsAreTheSame() throws {
    let reference = try photo()
    let source = try image(reference)
    let rgba = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    rgba.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    let copy = try encode(try #require(rgba.makeImage()))
    #expect(reference[25] == 2, "RGB")
    #expect(copy[25] == 6, "RGBA")
    #expect(MaskPaint.samePixels(reference: reference, copy: copy))
    rgba.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    rgba.fill(CGRect(x: 100, y: 60, width: 1, height: 1))
    #expect(!MaskPaint.samePixels(reference: reference, copy: try encode(try #require(rgba.makeImage()))))
  }
}
