import Foundation

/// 예약·확인 코드 라벨 바로 뒤의 글자·영숫자 코드(#142). 규칙과 근거는 공통 가림 표(`apps/fixtures/masking/common-policy.json`의
/// `bookingCode`)에 있고 시험이 아래 목록이 그 표와 같은지 본다(Android와 같다).
enum BookingCodes {
  static let labels = [
    "예약 번호", "예약 코드", "예약 확인 번호", "Booking reference", "Booking ref", "Booking code", "Confirmation code",
    "Reservation code", "PNR", "予約 番号", "予約 コード", "確認 番号",
  ]
  static let code = "[A-Z0-9]{5,8}|[A-Z0-9]{2,3}(?: [A-Z0-9]{2,3}){1,3}"
  static let status = ["Confirmed", "예약 확정", "확정", "予約 確定", "確定"]
  static let stopwords: Set<String> = [
    "ABOVE", "ACTIVE", "BELOW", "CANCEL", "CHANGE", "CHECK", "DETAIL", "DETAILS", "EXPIRED", "ISSUED", "NUMBER",
    "OFFLINE", "ONLINE", "PENDING", "STATUS", "UNPAID",
  ]

  /// 코드가 든 상자(라벨과 한 상자인 것 포함)와 그 코드 글자, 코드를 따로 읽은 상자의 짝 라벨 상자.
  struct Found {
    let values: [Int: String]
    let labels: Set<Int>
    var codes: Set<Int> { Set(values.keys) }
  }

  static func find(_ ocr: OCRResult) -> Found {
    let boxes = ocr.lines.map { BookingValues.Box($0, width: Double(ocr.pixelWidth), height: Double(ocr.pixelHeight)) }
    var values: [Int: String] = [:]
    var labels: Set<Int> = []
    for label in boxes {
      let text = normalize(label.line.text)
      if let value = group(inBox, text), isCode(value) {
        values[label.line.id] = value
        continue
      }
      guard matches(labelOnly, text) else { continue }
      let axis = label.angle
      let place = label.extent(axis)
      let height = place.v.upperBound - place.v.lowerBound
      let next = boxes.filter { other in
        guard other.line.id != label.line.id else { return false }
        let near = other.extent(axis)
        let otherHeight = near.v.upperBound - near.v.lowerBound
        return abs(mid(near.v) - mid(place.v)) <= max(height, otherHeight) * 0.5
          && near.u.lowerBound >= place.u.upperBound - height * 0.5
      }.min { $0.extent(axis).u.lowerBound < $1.extent(axis).u.lowerBound }
      guard let next, let value = group(codeOnly, normalize(next.line.text)), isCode(value) else {
        continue
      }
      values[next.line.id] = value
      labels.insert(label.line.id)
    }
    return Found(values: values, labels: labels.subtracting(values.keys))
  }

  /// Android `SensitiveText.normalized`와 같다: NFKC, 가타카나 사이의 `一`·`-`류는 장음 `ー`.
  private static func normalize(_ text: String) -> String {
    SensitiveText.normalize(text).replacingOccurrences(
      of: "(?<=[\\u30A0-\\u30FF])[一\\-‐‑‒–—―−－](?=[\\u30A0-\\u30FF])", with: "ー", options: .regularExpression)
  }

  private static func words(_ phrases: [String]) -> String {
    phrases.map { $0.split(separator: " ").joined(separator: "[ \\t]*") }.joined(separator: "|")
  }

  private static let label = "(?<![A-Za-z])(?i:\(words(labels)))(?![A-Za-z])[ \\t]*[:：#.\\-]?[ \\t]*"
  private static let value = "(\(code))(?:[ \\t]+(?i:\(words(status))))?[ \\t]*\\z"
  private static let inBox = expression("\\A[^0-9]*?\(label)\(value)")
  private static let labelOnly = expression("\\A[^0-9]*?\(label)\\z")
  private static let codeOnly = expression("\\A[ \\t]*\(value)")

  /// 공백을 뺀 길이 5~8자에 영문자가 있고, 띄어 쓴 꼴은 숫자도 있으며, 영문자만이면 `stopwords`가 아니다.
  private static func isCode(_ value: String) -> Bool {
    let compact = value.filter { $0 != " " }
    let letters = compact.contains(where: \.isLetter)
    let digits = compact.contains(where: \.isNumber)
    return (5...8).contains(compact.count) && letters && (digits || !value.contains(" "))
      && (digits || !stopwords.contains(compact))
  }

  private static func group(_ expression: NSRegularExpression, _ text: String) -> String? {
    guard let hit = expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else {
      return nil
    }
    return (text as NSString).substring(with: hit.range(at: 1))
  }

  private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
    expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
  }

  private static func mid(_ range: ClosedRange<Double>) -> Double { (range.lowerBound + range.upperBound) / 2 }

  private static func expression(_ pattern: String) -> NSRegularExpression {
    // 고정 패턴은 한 번만 컴파일한다.
    try! NSRegularExpression(pattern: pattern)
  }
}
