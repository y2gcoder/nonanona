import CoreGraphics
import Foundation
import ImageIO

/// 올릴 사본에 가림이 실제로 칠해졌는지 디코드한 픽셀로 본다(#129). 바이트·메타데이터는 보지 않는다.
/// 굽기와 같은 도형을 칠하는 순서(`black` → `restore` → `cover`)대로 따라가, 마지막에 검정이어야 하는 픽셀만 본다.
/// 래스터라이저마다 경계 픽셀이 달라 도형 경계에서 `edge`픽셀 안쪽만 본다. Android `MaskPaint`와 같은 규칙이다.
enum MaskPaint {
  private static let edge = 1.0

  private struct Polygon {
    let xs: [Double]
    let ys: [Double]
    let paint: Bool
    let top: Int
    let bottom: Int
    let left: Int
    let right: Int

    init(_ points: [CGPoint], width: Int, height: Int, paint: Bool) {
      xs = points.map { $0.x * Double(width) }
      ys = points.map { $0.y * Double(height) }
      self.paint = paint
      top = Int(floor(ys.min()! - MaskPaint.edge))
      bottom = Int(ceil(ys.max()! + MaskPaint.edge))
      left = Int(floor(xs.min()! - MaskPaint.edge))
      right = Int(ceil(xs.max()! + MaskPaint.edge))
    }

    /// 점에서 경계까지 거리. 안이면 양수.
    func depth(_ x: Double, _ y: Double) -> Double {
      var inside = false
      var nearest = Double.infinity
      for i in xs.indices {
        let j = (i + 1) % xs.count
        let (x0, y0, x1, y1) = (xs[i], ys[i], xs[j], ys[j])
        if (y0 > y) != (y1 > y), x < (x1 - x0) * (y - y0) / (y1 - y0) + x0 { inside.toggle() }
        let dx = x1 - x0
        let dy = y1 - y0
        let length2 = dx * dx + dy * dy
        let t = length2 == 0 ? 0 : min(1, max(0, ((x - x0) * dx + (y - y0) * dy) / length2))
        nearest = min(nearest, hypot(x - (x0 + t * dx), y - (y0 + t * dy)))
      }
      return inside ? nearest : -nearest
    }
  }

  private enum State { case untouched, black, unsure }

  /// PNG를 sRGB RGBA(위쪽 행부터) 버퍼로 푼다.
  private static func rgba(_ png: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let ctx = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn ? (width, height, bytes) : nil
  }

  private static func isBlack(_ bytes: [UInt8], _ i: Int) -> Bool {
    bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 255
  }

  /// 가림 검증 표시 없이 저장된 이전 확인분(#129)의 사본이 원본에 가림을 칠했는지 본다. `reference`는 같은 원본을 가림 없이 구운 PNG다.
  /// 크기가 같고, 원본에서 검정이 아니던 픽셀이 사본에서 불투명 검정이 된 곳이 하나라도 있으면 참이다. 크기가 다르거나 풀지 못하면 거짓이다.
  static func paintsOver(reference: Data, copy: Data) -> Bool {
    guard let before = rgba(reference), let after = rgba(copy), before.width == after.width,
      before.height == after.height
    else { return false }
    return stride(from: 0, to: after.bytes.count, by: 4).contains {
      isBlack(after.bytes, $0) && !isBlack(before.bytes, $0)
    }
  }

  /// 칠할 도형이 없으면 픽셀을 풀지 않고 참이다(가림 0곳인 장은 원본과 같은 픽셀이어도 된다).
  /// 칠할 것이 있는데 PNG를 풀지 못하면 거짓이다.
  static func isPainted(_ png: Data, plan: MaskPlan) -> Bool {
    if plan.black.isEmpty && plan.cover.isEmpty { return true }
    guard let (width, height, bytes) = rgba(png) else { return false }
    let polygons =
      plan.black.map { Polygon($0, width: width, height: height, paint: true) }
      + plan.restore.map { Polygon($0, width: width, height: height, paint: false) }
      + plan.cover.map { Polygon($0, width: width, height: height, paint: true) }
    var row = [State](repeating: .untouched, count: width)
    for y in 0..<height {
      for x in row.indices { row[x] = .untouched }
      let cy = Double(y) + 0.5
      for p in polygons where y >= p.top && y <= p.bottom {
        let from = max(0, p.left)
        let to = min(width - 1, p.right)
        guard from <= to else { continue }
        for x in from...to {
          let d = p.depth(Double(x) + 0.5, cy)
          if p.paint && d >= edge {
            row[x] = .black
          } else if d > -edge && (!p.paint || row[x] != .black) {
            row[x] = .unsure
          }
        }
      }
      for x in row.indices where row[x] == .black {
        let i = (y * width + x) * 4
        guard isBlack(bytes, i) else { return false }
      }
    }
    return true
  }
}
