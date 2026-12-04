import CoreGraphics
import Foundation
import Testing

@testable import ReceiptImport

/// 새 라벨(#88)을 더해도 기존 라벨만으로 고른 가림(main과 같은 선택과 모양)이 줄지 않는다. 공통 가림 표의 모든 사례와, 기존 선택이
/// 고른 줄에 새 라벨 값과 금액을 앞이나 뒤에 붙인 변형을 기존 가림 경로(`SensitiveLines`, `Masking.plan`)로 그린다. 기존 판정만의
/// 도형이 칠한 픽셀이 합친 도형에서 드러나면 실패다. 가게 정보 상자를 되돌려 생긴 여백 차이만 따로 센다.
struct MaskCompositionInvariantTests {
  private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "fixtures/masking/common-policy.json")

  private enum Cause: String, CaseIterable {
    case weakStandalone, label, pattern, linked
  }

  private enum Variant: CaseIterable {
    case original, newValueBefore, newValueAfter
  }

  @Test func existingMasksSurviveNewLabels() throws {
    let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: Self.fixture))
    var causes: Set<Cause> = []
    var checked = 0
    var storeMargin = 0
    for entry in table.cases {
      let size = entry.size ?? table.size
      let original = Self.ocr(entry, table: table, size: size, mutated: [], variant: .original)
      let existingTexts = Set(
        original.lines.filter { SensitiveLines(original).existing.ids.contains($0.id) }.map(\.text))
      for variant in Variant.allCases {
        let ocr =
          variant == .original
          ? original : Self.ocr(entry, table: table, size: size, mutated: existingTexts, variant: variant)
        let selection = SensitiveLines(ocr)
        let existing = selection.existing
        for id in existing.ids {
          let line = ocr.lines.first { $0.id == id }!
          if variant != .original { causes.insert(Self.cause(line.text)) }
          if existing.masks[id] == .line {
            #expect(selection.masks[id] == .line, "\(entry.id) \(variant) 줄 \(id): 기존 선택이 줄 전체를 가린 줄")
          }
        }
        let before = Shapes(
          Masking.plan(
            ocr: ocr, selected: existing.ids, automatic: existing.ids, regions: [], masks: existing.masks), size)
        let after = Shapes(Masking.plan(ocr: ocr, selected: selection.ids, automatic: selection.ids, regions: []), size)
        var exposed = 0
        for point in before.points where before.covers(point) && !after.covers(point) {
          if after.inside(after.restore, point) && !before.inside(before.cover, point) {
            storeMargin += 1
          } else {
            exposed += 1
          }
        }
        #expect(exposed == 0, "\(entry.id) \(variant): 기존 가림 픽셀 \(exposed)개가 드러난다")
        checked += 1
      }
    }
    #expect(checked == table.cases.count * Variant.allCases.count)
    #expect(causes == Set(Cause.allCases), "기존 선택 원인 중 변형에서 다룬 것: \(causes)")
    print("기존 가림 보존 검사 \(checked)건, 가게 정보 상자로 되돌린 여백 \(storeMargin)픽셀")
  }

  private static func cause(_ text: String) -> Cause {
    let existing = SensitiveText(text, addedLabels: false)
    if existing.isWeakStandaloneLabel { return .weakStandalone }
    if existing.hasLabel { return .label }
    if existing.hasNumber { return .pattern }
    return .linked
  }

  /// 표의 줄을 Vision 결과처럼 만든다. 기존 선택이 고른 줄(`mutated`)은 변형에 따라 새 라벨 값과 금액을 붙인다.
  private static func ocr(_ entry: MaskCase, table: Table, size: [Int], mutated: Set<String>, variant: Variant)
    -> OCRResult
  {
    func read(_ lines: [Line], height: Int) -> [OCRLine] {
      lines.enumerated().map { id, line in
        var text = line.text
        if mutated.contains(SensitiveText.normalize(line.text)) || mutated.contains(line.text) {
          switch variant {
          case .original: break
          case .newValueBefore: text = "CARDNO CD34 ¥2,300 " + text
          case .newValueAfter: text += " TELEPHONE 4402 ¥2,300"
          }
        }
        let box = line.box
        let quad =
          line.corners?.map { CGPoint(x: $0[0], y: $0[1]) }
          ?? [
            CGPoint(x: box[0], y: box[1]), CGPoint(x: box[2], y: box[1]), CGPoint(x: box[2], y: box[3]),
            CGPoint(x: box[0], y: box[3]),
          ]
        let scale = Double(text.count) / Double(max(1, line.text.count))
        let wide = [
          quad[0], quad[0] + (quad[1] - quad[0]) * scale, quad[3] + (quad[2] - quad[3]) * scale, quad[3],
        ].map { CGPoint(x: $0.x / Double(size[0]), y: $0.y / Double(height)) }
        return recognized(id: id, text: text, quad: wide)
      }
    }
    let header = read(table.header, height: size[1])
    let body: [OCRLine]
    if let tiles = entry.tiles {
      body = OCRTile.merge(
        tiles.map { OCRTile(top: $0.top, height: $0.height, lines: read($0.lines, height: $0.height)) },
        imageHeight: size[1])
    } else {
      body = read(entry.lines, height: size[1])
    }
    return OCRResult(
      pixelWidth: size[0], pixelHeight: size[1],
      lines: (header + body).enumerated().map { id, line in
        OCRLine(
          id: id, text: line.text, x: line.x, y: line.y, width: line.width, height: line.height,
          corners: line.corners, sensitiveCorners: line.sensitiveCorners, valueCorners: line.valueCorners)
      })
  }

  /// `Recognition`처럼 기존 판정의 범위와 값마다의 범위를 글자 상자로 바꾼다. Vision 대신 글자 폭이 같다고 보고 줄 모서리를
  /// 글자 위치 비율로 자른다.
  private static func recognized(id: Int, text: String, quad: [CGPoint]) -> OCRLine {
    let existing = SensitiveText(text, addedLabels: false)
    let extended = SensitiveText(text)
    let count = Double(max(1, (existing.text as NSString).length))
    func glyphs(_ range: NSRange) -> [CGPoint] {
      let start = Double(range.location) / count
      let end = Double(NSMaxRange(range)) / count
      func top(_ t: Double) -> CGPoint { quad[0] + (quad[1] - quad[0]) * t }
      func bottom(_ t: Double) -> CGPoint { quad[3] + (quad[2] - quad[3]) * t }
      return [top(start), top(end), bottom(end), bottom(start)]
    }
    let xs = quad.map(\.x)
    let ys = quad.map(\.y)
    return OCRLine(
      id: id, text: text, x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!,
      corners: quad, sensitiveCorners: existing.isMixed ? existing.maskRange.map(glyphs) : nil,
      valueCorners: extended.isMixed ? extended.glyphRanges.map(glyphs) : nil)
  }

  /// 가림 도형을 픽셀 좌표 경로로 한 번만 만든다(`MaskPlan.covers`와 같은 칠하는 순서).
  private struct Shapes {
    let black: [(CGPath, CGRect)]
    let restore: [(CGPath, CGRect)]
    let cover: [(CGPath, CGRect)]

    init(_ plan: MaskPlan, _ size: [Int]) {
      func paths(_ polygons: [[CGPoint]]) -> [(CGPath, CGRect)] {
        polygons.map { points in
          let path = CGMutablePath()
          path.addLines(between: points.map { CGPoint(x: $0.x * Double(size[0]), y: $0.y * Double(size[1])) })
          path.closeSubpath()
          return (path, path.boundingBox)
        }
      }
      black = paths(plan.black)
      restore = paths(plan.restore)
      cover = paths(plan.cover)
    }

    func inside(_ shapes: [(CGPath, CGRect)], _ point: CGPoint) -> Bool {
      shapes.contains { $0.1.contains(point) && $0.0.contains(point) }
    }

    func covers(_ point: CGPoint) -> Bool {
      inside(cover, point) || (inside(black, point) && !inside(restore, point))
    }

    /// 칠한 도형이 닿는 픽셀 중심.
    var points: [CGPoint] {
      var seen: Set<[Int]> = []
      var result: [CGPoint] = []
      for (_, bounds) in black + cover {
        for y in Int(bounds.minY.rounded(.down))..<Int(bounds.maxY.rounded(.up)) {
          for x in Int(bounds.minX.rounded(.down))..<Int(bounds.maxX.rounded(.up)) where seen.insert([x, y]).inserted {
            result.append(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
          }
        }
      }
      return result
    }
  }

  private struct Table: Decodable {
    let size: [Int]
    let header: [Line]
    let cases: [MaskCase]
  }

  private struct Line: Decodable {
    let text: String
    let box: [Double]
    let corners: [[Double]]?
  }

  private struct MaskCase: Decodable {
    let id: String
    let size: [Int]?
    let lines: [Line]
    let tiles: [Tile]?
  }

  private struct Tile: Decodable {
    let top: Int
    let height: Int
    let lines: [Line]
  }
}

private func + (left: CGPoint, right: CGPoint) -> CGPoint { CGPoint(x: left.x + right.x, y: left.y + right.y) }
private func - (left: CGPoint, right: CGPoint) -> CGPoint { CGPoint(x: left.x - right.x, y: left.y - right.y) }
private func * (point: CGPoint, scale: Double) -> CGPoint { CGPoint(x: point.x * scale, y: point.y * scale) }
