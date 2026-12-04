import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import ReceiptImport

/// 가격과 한 상자로 읽힌 번호 줄을 실제 Vision으로 읽고, 제안 가림을 구운 사본을 다시 읽는다(#88). 공통 가림 표는 상자 좌표를
/// 직접 주므로 Vision 글자 범위(부분 가림 상자)가 바뀌는 결함은 여기서만 드러난다. 사례를 동시에 읽으면 다른 Vision 시험과 함께
/// 멈춘 적이 있어 차례로 읽는다.
@Suite(.serialized) struct MaskMixedLineVisionTests {
  struct Scene: CustomTestStringConvertible, Sendable {
    let text: String
    let hidden: [String]
    let kept: [String]
    let review: Bool
    var farValue = false
    var tilt = 0.0
    var points = 48.0
    var korean = false
    var testDescription: String { "\(text) far=\(farValue) tilt=\(tilt) \(Int(points))pt" }
  }

  @Test(arguments: [
    // 기존 라벨(AUTH)의 값을 나누지 못해 줄 전체를 가리고 안내하던 줄. 새 라벨 값(CD34) 상자가 그 가림을 대신하지 않는다.
    Scene(
      text: "AUTH REF AB12 $23.50 CARDNO CD34", hidden: ["AB12", "$23.50", "CD34"], kept: [], review: true,
      farValue: true),
    Scene(
      text: "AUTH REF AB12 $23.50 CARDNO CD34", hidden: ["AB12", "$23.50", "CD34"], kept: [], review: true,
      farValue: true, tilt: 0.07),
    // 떨어진 두 값은 각자 가리고 사이 금액은 남긴다.
    Scene(text: "AUTH AB12 $23.50 CARDNO CD34", hidden: ["AB12", "CD34"], kept: ["$23.50"], review: false),
    Scene(text: "AUTH AB12 $23.50 CARDNO CD34", hidden: ["AB12", "CD34"], kept: ["$23.50"], review: false, tilt: 0.07),
    Scene(
      text: "AUTH AB12 $23.50 CARDNO CD34", hidden: ["AB12", "CD34"], kept: ["$23.50"], review: false, points: 30),
    Scene(
      text: "AUTH AB12 $23.50 CARDNO CD34", hidden: ["AB12", "CD34"], kept: ["$23.50"], review: false, points: 72),
    // 정상 대조: 금액이 끝에 오는 줄, 기존 값 안에 붙은 새 라벨 글자.
    Scene(text: "AUTH AB12 CARDNO 0A12B3 $23.50", hidden: ["AB12", "0A12B3"], kept: ["$23.50"], review: false),
    Scene(text: "AUTH AB12CARDNO $23.50", hidden: ["AB12CARDNO"], kept: ["$23.50"], review: false),
    // 독립 약한 라벨(승인·카드)이 고른 줄은 기존처럼 줄 전체를 가린다. 새 라벨 값(CD34) 상자가 그 가림을 대신하지 않는다.
    Scene(
      text: "4938 23,500원 CARDNO CD34 고객 거래 승인", hidden: ["4938", "CD34"], kept: [], review: true, korean: true),
    Scene(
      text: "4938 23,500원 CARDNO CD34 국내 결제 카드", hidden: ["4938", "CD34"], kept: [], review: true, korean: true),
    Scene(
      text: "4938 23,500원 CARDNO CD34 고객 거래 승인", hidden: ["4938", "CD34"], kept: [], review: true, tilt: 0.07,
      korean: true),
  ])
  func maskedCopyHidesValuesAndKeepsAmount(_ scene: Scene) throws {
    let width = Int(scene.points * (scene.korean ? 43 : 36))
    let height = Int(scene.points * (scene.korean ? 15 : 13))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName(
      (scene.korean ? "AppleSDGothicNeo-Bold" : "Menlo-Bold") as CFString, scene.points, nil)
    func draw(_ text: String, at point: CGPoint) -> CTLine {
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: text,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
          ]))
      context.textPosition = point
      CTLineDraw(line, context)
      return line
    }
    let start = CGPoint(x: scene.points, y: scene.points * 6)
    context.saveGState()
    context.translateBy(x: start.x, y: start.y)
    context.rotate(by: scene.tilt)
    let drawn = draw(scene.text, at: .zero)
    if scene.farValue { _ = draw("739138", at: CGPoint(x: scene.points * 27, y: 0)) }
    context.restoreGState()
    if scene.korean {
      _ = draw("가상 영수증", at: CGPoint(x: start.x, y: scene.points * 13))
      _ = draw("감사합니다", at: CGPoint(x: start.x, y: scene.points * 11.5))
    }
    _ = draw("2026/11/08", at: CGPoint(x: start.x, y: scene.points * 10))
    _ = draw(scene.korean ? "합계 3280원" : "TOTAL 3280", at: CGPoint(x: start.x, y: scene.points * 2))
    let image = try #require(context.makeImage())

    let ocr = try VisionReceiptRecognizer().recognize(image)
    try #require(ocr.lines.contains { $0.text == scene.text }, "\(ocr.lines.map(\.text))")
    try #require(!scene.farValue || ocr.lines.contains { $0.text == "739138" })
    let proposal = try ProposalBuilder.make(ocr)
    let plan = proposal.maskPlan(lineIDs: Set(proposal.suggestedMaskLineIDs), regions: [])
    let reread = try VisionReceiptRecognizer().recognize(Masking.render(image, plan: plan)).lines.map(\.text)

    let rotation = CGAffineTransform(rotationAngle: scene.tilt)
    func covered(_ field: String) -> Double {
      let span = (scene.text as NSString).range(of: field)
      let left = Int(CTLineGetOffsetForStringIndex(drawn, span.location, nil)) + 2
      let right = Int(CTLineGetOffsetForStringIndex(drawn, NSMaxRange(span), nil)) - 2
      let rise = Int(scene.points * 0.6)
      let points = (left..<right).flatMap { x in (2..<rise).map { y in CGPoint(x: x, y: y) } }
      let hits = points.filter { point in
        let turned = CGPoint(x: point.x + 0.5, y: point.y + 0.5).applying(rotation)
        return plan.covers(
          CGPoint(x: (start.x + turned.x) / Double(width), y: 1 - (start.y + turned.y) / Double(height)))
      }
      return Double(hits.count) / Double(points.count)
    }
    for field in scene.hidden {
      #expect(covered(field) == 1, "\(field) 글자 영역을 모두 가린다")
      #expect(!reread.contains { $0.contains(field) }, "\(field)가 사본에서 다시 읽히지 않는다: \(reread)")
    }
    for field in scene.kept {
      #expect(covered(field) < 0.05, "\(field)는 남긴다")
      #expect(reread.contains { $0.contains(field) }, "\(field)가 사본에서 그대로 읽힌다: \(reread)")
    }
    #expect(proposal.needsMaskReview == scene.review)
  }
}
