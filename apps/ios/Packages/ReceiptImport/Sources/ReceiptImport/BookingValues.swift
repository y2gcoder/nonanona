import CoreGraphics
import Foundation

/// 예약번호 라벨 아래 1~2행에 따로 있는 예약번호 값(#74). 기존 가림 계산(`SensitiveLines`, `Masking`의 띠·보존 상자)과
/// 따로 고르고, 그 결과 위에 값의 글자 상자만 덧그린다. 남길 값을 덮지 않는 쪽을 우선해 애매한 값은 고르지 않는다(Android와 같다).
enum BookingValues {
  private static let label = expression(
    #"예약\s*번호|予約\s*(?:番号|ID|コード|No)|(?<![A-Z])(?:reservation|booking)(?![A-Z])"#, ignoringCase: true)
  /// 값 왼쪽 같은 행에 있으면 그 필드의 값으로 보고 고르지 않는 다른 필드 라벨.
  private static let otherField = expression(
    #"수량|数量|個数|(?<![A-Z])(?:QTY|SKU|ITEM|CODE|TOTAL|AMOUNT|PRICE|FLIGHT)(?![A-Z])|금액|金額|단가|単価|가격|価格|小計|소계|합계|合計|お会計|결제\s*수단|편명|便名|항공편|품목|品目|商品|코드|コード"#,
    ignoringCase: true)
  private static let shape = expression(#"^(?=.*[A-Z])(?=.*[0-9])[A-Z0-9]{5,8}$"#, ignoringCase: false)
  /// 편명: 항공사 코드 2자(영문 2자, 영문+숫자) 뒤 숫자 1~4자.
  private static let flight = expression(#"^(?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])[0-9]{1,4}[A-Z]?$"#, ignoringCase: false)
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

  /// 값 글자 상자에 작은 여백(글자 높이의 0.2배, 최소 2px)을 더한 사각형(0~1 좌표, 시계 방향 네 점).
  static func cover(_ line: OCRLine, width: Double, height: Double) -> [CGPoint] {
    let pad = max(2, line.height * height * 0.2)
    let left = max(0, line.x * width - pad) / width
    let top = max(0, line.y * height - pad) / height
    let right = min(width, (line.x + line.width) * width + pad) / width
    let bottom = min(height, (line.y + line.height) * height + pad) / height
    return [
      CGPoint(x: left, y: top), CGPoint(x: right, y: top), CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom),
    ]
  }

  static func isLabel(_ raw: String) -> Bool {
    let text = SensitiveText(raw)
    if text.hasLabel { return matches(label, text.text) }
    return text.isWeakStandaloneLabel
      && text.text.trimmingCharacters(in: CharacterSet(charactersIn: " :：.#-")).hasSuffix("번호")
  }

  /// 예약번호 모양: 공백·탭을 뺀 영문 대문자·숫자 5~8자에 영문자와 숫자가 모두 있다. 통화 코드·월 이름이 든 것, 편명 모양,
  /// 품목 코드 접두어는 아니다.
  static func isValue(_ raw: String) -> Bool {
    let value = String(SensitiveText.normalize(raw).filter { $0 != " " && $0 != "\t" })
    return matches(shape, value) && !matches(flight, value)
      && !currencyAndMonths.contains { value.contains($0) } && !prefixes.contains { value.hasPrefix($0) }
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
