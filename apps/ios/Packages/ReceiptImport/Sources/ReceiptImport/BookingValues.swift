import CoreGraphics
import Foundation

/// 예약번호 라벨 아래 1~2행에 따로 있는 예약번호 값(#74). 기존 가림 계산(`SensitiveLines`, `Masking`의 후보·선택·띠·보존 상자)과
/// 따로 고르고 제안 줄에도 넣지 않는다. 그 결과 위에 값의 글자 상자와 작은 여백만 덧그린다. 남길 값을 덮지 않는 쪽을 우선해
/// 애매한 값은 고르지 않는다(Android와 같다).
enum BookingValues {
  private static let label = expression(
    #"예약\s*번호|予約\s*(?:番号|ID|コード|No)|(?<![A-Z])(?:reservation|booking)(?![A-Z])"#, ignoringCase: true)
  /// 값 왼쪽 같은 행에 있으면 그 필드의 값으로 보고 고르지 않는 다른 필드 라벨.
  private static let otherField = expression(
    #"수량|数量|個数|(?<![A-Z])(?:QTY|SKU|ITEM|CODE|TOTAL|AMOUNT|PRICE|FLIGHT)(?![A-Z])|금액|金額|단가|単価|가격|価格|小計|소계|합계|合計|お会計|결제\s*수단|편명|便名|항공편|품목|品目|商品|코드|コード"#,
    ignoringCase: true)
  /// 전체 일치(`\z`): 끝에 줄바꿈이 붙은 값은 아니다(Android `matches`와 같다).
  private static let shape = expression(#"^(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{5,8}\z"#, ignoringCase: false)
  /// 통화 기호를 영문자로 읽은 금액(₩→W, ¥→Y): 영문자 하나 뒤 숫자뿐.
  private static let misreadAmount = expression(#"^[A-Z][0-9]+\z"#, ignoringCase: false)
  /// 편명: 항공사 코드 2자(영문 2자, 영문+숫자) 뒤 숫자 1~4자.
  private static let flight = expression(#"^(?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])[0-9]{1,4}[A-Z]?\z"#, ignoringCase: false)
  private static let currencyAndMonths = [
    "JPY", "KRW", "USD", "EUR", "CNY", "RMB", "TWD", "HKD", "GBP", "THB", "SGD", "AUD", "CAD", "VND", "PHP", "MYR",
    "IDR",
    "CHF", "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
  ]
  private static let prefixes = ["SKU", "EAN", "ITEM", "ISBN"]

  /// 예약번호 라벨의 방향 축으로 잰 라벨 아래 0.5~3줄 높이 안에서 라벨 폭과 겹치고, 같은 행 왼쪽에 다른 필드 라벨이 없는 값.
  static func ids(_ ocr: OCRResult) -> Set<Int> {
    let boxes = ocr.lines.map { Box($0, width: Double(ocr.pixelWidth), height: Double(ocr.pixelHeight)) }
    var found: Set<Int> = []
    for label in boxes where isLabel(label.line.text) {
      let axis = label.angle
      let column = label.extent(axis)
      let height = max(1, column.v.upperBound - column.v.lowerBound)
      for token in boxes where token.line.id != label.line.id && isValue(token.line.text) {
        let place = token.extent(axis)
        let offset = mid(place.v) - mid(column.v)
        guard offset > height * 0.5, offset <= height * 3,
          min(place.u.upperBound, column.u.upperBound) > max(place.u.lowerBound, column.u.lowerBound)
        else { continue }
        let tokenHeight = place.v.upperBound - place.v.lowerBound
        let besideField = boxes.contains { other in
          let near = other.extent(axis)
          let rowGap = abs(mid(near.v) - mid(place.v))
          return other.line.id != token.line.id && matches(otherField, other.line.text)
            && rowGap <= max(tokenHeight, near.v.upperBound - near.v.lowerBound) * 0.5
            && near.u.upperBound <= place.u.lowerBound + tokenHeight * 0.5
        }
        if !besideField { found.insert(token.line.id) }
      }
    }
    return found
  }

  /// 덧그릴 도형(0~1 좌표). 값의 글자 사각형에 여백(글자 높이의 0.2배, 최소 2px)을 더한다. 기울지 않은 값은 여백 상자에서 보존 상자
  /// (`kept`)를 뺀 사각형들이고, 1° 이상 기운 값은 글자 사각형을 변 방향으로 넓힌 사각형이 보존 상자와 겹치지 않을 때만 여백을 둔다.
  /// main의 도형은 건드리지 않으므로 main이 칠한 픽셀은 그대로다(Android와 같다).
  static func overlay(_ ocr: OCRResult, kept: [Int]) -> [[CGPoint]] {
    let width = Double(ocr.pixelWidth)
    let height = Double(ocr.pixelHeight)
    let values = ids(ocr)
    let holes = ocr.lines.filter { kept.contains($0.id) && !values.contains($0.id) }.map { pixelBox($0, width, height) }
    func normalized(_ points: [CGPoint]) -> [CGPoint] { points.map { CGPoint(x: $0.x / width, y: $0.y / height) } }
    return ocr.lines.filter { values.contains($0.id) }.flatMap { line -> [[CGPoint]] in
      let pad = max(2, line.height * height * 0.2)
      let box = Box(line, width: width, height: height)
      if abs(box.angle) * 180 / .pi >= 1 {
        let wide = widened(box.quad, by: pad)
        let bounds = PixelRect(
          left: Int(floor(wide.map(\.x).min() ?? 0)), top: Int(floor(wide.map(\.y).min() ?? 0)),
          right: Int(ceil(wide.map(\.x).max() ?? 0)), bottom: Int(ceil(wide.map(\.y).max() ?? 0)))
        return [normalized(holes.contains { bounds.subtracting($0) != [bounds] } ? box.quad : wide)]
      }
      let padded = PixelRect(
        left: max(0, Int(floor(line.x * width - pad))), top: max(0, Int(floor(line.y * height - pad))),
        right: min(Int(width), Int(ceil((line.x + line.width) * width + pad))),
        bottom: min(Int(height), Int(ceil((line.y + line.height) * height + pad))))
      let margin = holes.reduce([padded]) { rects, hole in rects.flatMap { $0.subtracting(hole) } }
      return [line.maskCorners]
        + margin.map { rect in
          normalized([
            CGPoint(x: rect.left, y: rect.top), CGPoint(x: rect.right, y: rect.top),
            CGPoint(x: rect.right, y: rect.bottom), CGPoint(x: rect.left, y: rect.bottom),
          ])
        }
    }
  }

  /// 네 점(왼위, 오위, 오아래, 왼아래)을 각 변 방향으로 `pad`만큼 밖으로 민 사각형.
  private static func widened(_ quad: [CGPoint], by pad: Double) -> [CGPoint] {
    func away(_ point: CGPoint, from other: CGPoint) -> CGPoint {
      let dx = point.x - other.x
      let dy = point.y - other.y
      let length = max(hypot(dx, dy), 1e-9)
      return CGPoint(x: dx / length * pad, y: dy / length * pad)
    }
    let neighbors = [(1, 3), (0, 2), (3, 1), (2, 0)]
    return quad.indices.map { index in
      let (side, vertical) = neighbors[index]
      let a = away(quad[index], from: quad[side])
      let b = away(quad[index], from: quad[vertical])
      return CGPoint(x: quad[index].x + a.x + b.x, y: quad[index].y + a.y + b.y)
    }
  }

  private static func pixelBox(_ line: OCRLine, _ width: Double, _ height: Double) -> PixelRect {
    let xs = line.maskCorners.map { $0.x * width }
    let ys = line.maskCorners.map { $0.y * height }
    return PixelRect(
      left: Int(floor(xs.min() ?? 0)), top: Int(floor(ys.min() ?? 0)), right: Int(ceil(xs.max() ?? 0)),
      bottom: Int(ceil(ys.max() ?? 0)))
  }

  /// 픽셀 사각형(왼쪽·위 포함, 오른쪽·아래 제외). Android `MaskShape.Rect`와 같다.
  struct PixelRect: Equatable {
    let left: Int
    let top: Int
    let right: Int
    let bottom: Int

    /// `hole`과 겹치는 부분을 뺀 나머지(위·아래·왼쪽·오른쪽 최대 네 조각).
    func subtracting(_ hole: PixelRect) -> [PixelRect] {
      let l = max(left, hole.left)
      let t = max(top, hole.top)
      let r = min(right, hole.right)
      let b = min(bottom, hole.bottom)
      guard l < r, t < b else { return [self] }
      return [
        PixelRect(left: left, top: top, right: right, bottom: t),
        PixelRect(left: left, top: b, right: right, bottom: bottom),
        PixelRect(left: left, top: t, right: l, bottom: b),
        PixelRect(left: r, top: t, right: right, bottom: b),
      ].filter { $0.left < $0.right && $0.top < $0.bottom }
    }
  }

  static func isLabel(_ raw: String) -> Bool {
    let text = SensitiveText(raw)
    if text.hasLabel { return matches(label, text.text) }
    return text.isWeakStandaloneLabel
      && text.text.trimmingCharacters(in: CharacterSet(charactersIn: " :：.#-")).hasSuffix("번호")
  }

  /// 예약번호 모양: 공백·탭을 뺀 영문 대문자·숫자 5~8자에 영문자와 숫자가 모두 있다. 다음은 아니다: 가격·합계·날짜 보존
  /// 판정에 걸리는 글자(`TOTAL 120`), 공백으로 나뉜 영문 낱말과 숫자, 통화 기호를 영문자로 읽은 금액(`W265100`), 통화 코드·월
  /// 이름이 든 것, 편명 모양, 품목 코드 접두어.
  static func isValue(_ raw: String) -> Bool {
    let normalized = SensitiveText.normalize(raw)
    let words = normalized.split(whereSeparator: { $0 == " " || $0 == "\t" })
    let wordAndNumber =
      words.count > 1 && words.contains { $0.count >= 2 && $0.allSatisfy(\.isLetter) }
      && words.contains { $0.allSatisfy(\.isNumber) }
    let value = String(normalized.filter { $0 != " " && $0 != "\t" })
    return !SensitiveText(raw).isProtected && !wordAndNumber && matches(shape, value) && !matches(flight, value)
      && !matches(misreadAmount, value) && !currencyAndMonths.contains { value.contains($0) }
      && !prefixes.contains { value.hasPrefix($0) }
  }

  private struct Box {
    let line: OCRLine
    let quad: [CGPoint]

    init(_ line: OCRLine, width: Double, height: Double) {
      self.line = line
      quad = line.maskCorners.map { CGPoint(x: $0.x * width, y: $0.y * height) }
    }

    /// 모서리로 잰 줄 방향(Android `LineGeometry.ownAngle`과 같다).
    var angle: Double {
      atan2(quad[1].y - quad[0].y + quad[2].y - quad[3].y, quad[1].x - quad[0].x + quad[2].x - quad[3].x)
    }

    /// `angle` 방향으로 되돌린 가로(u)·세로(v) 범위(Android `uRange`·`vRange`와 같다).
    func extent(_ angle: Double) -> (u: ClosedRange<Double>, v: ClosedRange<Double>) {
      let u = quad.map { $0.x * cos(angle) + $0.y * sin(angle) }
      let v = quad.map { -$0.x * sin(angle) + $0.y * cos(angle) }
      return ((u.min() ?? 0)...(u.max() ?? 0), (v.min() ?? 0)...(v.max() ?? 0))
    }
  }

  private static func mid(_ range: ClosedRange<Double>) -> Double { (range.lowerBound + range.upperBound) / 2 }

  private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
    expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
  }

  private static func expression(_ pattern: String, ignoringCase: Bool) -> NSRegularExpression {
    // 고정 패턴은 한 번만 컴파일한다.
    try! NSRegularExpression(pattern: pattern, options: ignoringCase ? .caseInsensitive : [])
  }
}
