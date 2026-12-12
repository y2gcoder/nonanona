import CoreGraphics
import Foundation
import Testing

@testable import ReceiptImport

struct CommonMaskPolicyTests {
  private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "fixtures/masking/common-policy.json")

  @Test func sharedContract() throws {
    let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: Self.fixture))
    #expect(table.version == 1)
    let results = try table.cases.map { try check($0, in: table) }
    let failures = Set(results.flatMap(\.failures))
    // 가림 감소 비교(`apps/fixtures/masking/check_mask_growth.py`)용으로 줄 상자마다 덮인 픽셀과 안내를 쓴다.
    if let path = ProcessInfo.processInfo.environment["MASK_COVERAGE_OUT"] {
      let records = Dictionary(uniqueKeysWithValues: zip(table.cases.map(\.id), results.map(\.coverage)))
      try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys]).write(to: URL(fileURLWithPath: path))
    }
    #expect(
      failures == Self.knownFailures,
      "New failures: \(failures.subtracting(Self.knownFailures).sorted())\nFixed failures: \(Self.knownFailures.subtracting(failures).sorted())"
    )
  }

  // main부터 있던 승인번호 끝자리 가림 차이. 고치면 단언 ID를 지운다.
  private static let knownFailures: Set<String> = [
    "booking-overlay-keeps-base-approval-digit:masked.digit"
  ]

  @Test func lettersOnlyBookingCodeKeepsItsSameRowPair() throws {
    let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: Self.fixture))
    let entry = try #require(table.cases.first { $0.id == "booking-paired-on-label-row-before-ambiguous-field" })
    var lines = entry.lines
    let index = try #require(lines.firstIndex { $0.text == "AB12CD" })
    lines[index] = Line(text: "KXJQZB", box: lines[index].box, numberBox: nil, corners: nil)
    let proposal = try ProposalBuilder.make(readLines(table.header + lines, size: table.size))
    #expect(proposal.needsMaskReview == false)
  }

  private func check(_ entry: MaskCase, in table: Table) throws -> (failures: [String], coverage: [String: Any]) {
    let size = entry.size ?? table.size
    let ocr: OCRResult
    if let tiles = entry.tiles {
      let merged = OCRTile.merge(
        tiles.map { tile in
          OCRTile(top: tile.top, height: tile.height, lines: readLines(tile.lines, size: [size[0], tile.height]).lines)
        }, imageHeight: size[1])
      #expect(merged.count == entry.lines.count, "\(entry.id)")
      let header = readLines(table.header, size: size).lines
      let lines = (header + merged).enumerated().map { id, line in
        OCRLine(
          id: id, text: line.text, x: line.x, y: line.y, width: line.width,
          height: line.height, corners: line.corners, sensitiveCorners: line.sensitiveCorners)
      }
      ocr = OCRResult(pixelWidth: size[0], pixelHeight: size[1], lines: lines)
    } else {
      ocr = readLines(table.header + entry.lines, size: size)
    }
    let proposal = try ProposalBuilder.make(ocr)
    let ids = Set(proposal.suggestedMaskLineIDs)
    // `select`: 검토 화면에서 사용자가 추천 밖에서 더 켠 줄(글자로 찾는다). 사용자 띠는 더하지 않는다.
    let userLines = (entry.select ?? []).map { text in ocr.lines.first { $0.text == text }!.id }
    let plan = proposal.maskPlan(lineIDs: ids.union(userLines), regions: [])
    let polygons = plan.drawn

    var doubts: Set<String> = []
    if proposal.needsMaskReview == true {
      // iOS exposes a combined reason. These inputs isolate an unpaired label or a mixed line.
      let missingRange = ocr.lines.contains {
        ids.contains($0.id) && $0.sensitiveCorners == nil && SensitiveText($0.text).isMixed
      }
      let selection = SensitiveLines(ocr)
      if selection.unmatchedLabel {
        doubts.insert(missingRange ? "mixedLine" : "unpairedLabel")
      }
      if selection.isTilted { doubts.insert("skew") }
    }
    if let reread = entry.reread,
      ResidualMaskCheck.hasResidue(
        original: ocr, reread: readLines(reread, size: size), lineIDs: ids, polygons: polygons)
    {
      doubts.insert("reread")
    }

    let expected = entry.expect
    #expect(expected.needsReview == !expected.reasons.isEmpty, "\(entry.id)")
    var failures: [String] = []
    for (kind, regions, masked) in [("masked", expected.masked, true), ("visible", expected.visible, false)] {
      for (name, box) in regions {
        let wrongPixel = (box[1]..<box[3]).contains { y in
          (box[0]..<box[2]).contains { x in
            let point = CGPoint(x: (Double(x) + 0.5) / Double(size[0]), y: (Double(y) + 0.5) / Double(size[1]))
            return plan.covers(point) != masked
          }
        }
        if wrongPixel { failures.append("\(entry.id):\(kind).\(name)") }
      }
    }
    failures += expected.reasons.subtracting(doubts).map { "\(entry.id):missing.\($0)" }
    failures += doubts.subtracting(expected.reasons).map { "\(entry.id):unexpected.\($0)" }
    // 줄 상자마다 상자 좌표와, 상자 안 픽셀(행 우선)이 덮였는지("1")를 적는다.
    var boxes: [[Int]] = []
    var pixels: [String] = []
    for line in ocr.lines {
      let x0 = Int((line.x * Double(size[0])).rounded(.down))
      let y0 = Int((line.y * Double(size[1])).rounded(.down))
      let x1 = Int(((line.x + line.width) * Double(size[0])).rounded(.up))
      let y1 = Int(((line.y + line.height) * Double(size[1])).rounded(.up))
      boxes.append([x0, y0, x1, y1])
      pixels.append(
        String(
          (y0..<y1).flatMap { y in
            (x0..<x1).map { x in
              plan.covers(CGPoint(x: (Double(x) + 0.5) / Double(size[0]), y: (Double(y) + 0.5) / Double(size[1])))
                ? Character("1") : Character("0")
            }
          }))
    }
    return (failures, ["boxes": boxes, "pixels": pixels, "reasons": doubts.sorted()])
  }

  private func readLines(_ lines: [Line], size: [Int]) -> OCRResult {
    func corners(_ box: [Double]) -> [CGPoint] {
      let l = box[0] / Double(size[0])
      let t = box[1] / Double(size[1])
      let r = box[2] / Double(size[0])
      let b = box[3] / Double(size[1])
      return [CGPoint(x: l, y: t), CGPoint(x: r, y: t), CGPoint(x: r, y: b), CGPoint(x: l, y: b)]
    }
    return OCRResult(
      pixelWidth: size[0], pixelHeight: size[1],
      lines: lines.enumerated().map { id, line in
        let q = corners(line.box)
        return OCRLine(
          id: id, text: line.text, x: q[0].x, y: q[0].y, width: q[2].x - q[0].x, height: q[2].y - q[0].y,
          corners: line.corners?.map { point in
            CGPoint(x: point[0] / Double(size[0]), y: point[1] / Double(size[1]))
          } ?? q, sensitiveCorners: line.numberBox.map(corners))
      })
  }

  private struct Table: Decodable {
    let version: Int
    let size: [Int]
    let header: [Line]
    let cases: [MaskCase]
  }

  private struct Line: Decodable {
    let text: String
    let box: [Double]
    let numberBox: [Double]?
    let corners: [[Double]]?
  }

  private struct Expectation: Decodable {
    let masked: [String: [Int]]
    let visible: [String: [Int]]
    let needsReview: Bool
    let reasons: Set<String>
  }

  private struct MaskCase: Decodable {
    let id: String
    let size: [Int]?
    let lines: [Line]
    let reread: [Line]?
    let tiles: [Tile]?
    let select: [String]?
    let expect: Expectation
  }

  private struct Tile: Decodable {
    let top: Int
    let height: Int
    let lines: [Line]
  }
}
