import CoreGraphics
import Foundation
import ImageIO
import Vision

/// OCR 한 줄. 좌표는 0~1로 정규화한 왼쪽 위 기준이다.
public struct OCRLine: Codable, Equatable, Sendable {
  public let id: Int
  public let text: String
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double
  /// Vision이 읽은 글자 영역의 네 모서리. 옛 초안에는 없다.
  let corners: [CGPoint]?
  /// 가격이나 날짜와 한 상자로 읽힌 번호의 글자 범위.
  let sensitiveCorners: [CGPoint]?
  /// Vision이 준 줄 신뢰도(0~1). 언어 선택(`OCRLanguageChoice`)에 쓴다. 옛 초안에는 없다.
  let confidence: Double?

  public init(
    id: Int, text: String, x: Double, y: Double, width: Double, height: Double, corners: [CGPoint]? = nil,
    sensitiveCorners: [CGPoint]? = nil, confidence: Double? = nil
  ) {
    self.id = id
    self.text = text
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.corners = corners
    self.sensitiveCorners = sensitiveCorners
    self.confidence = confidence
  }
}

public struct OCRResult: Codable, Equatable, Sendable {
  public let pixelWidth: Int
  public let pixelHeight: Int
  public let lines: [OCRLine]

  public init(pixelWidth: Int, pixelHeight: Int, lines: [OCRLine]) {
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.lines = lines
  }
}

/// 기기 안에서만 쓰는 사진 분석 결과. OCR 전문을 담으므로 기기 밖으로 나가는 타입이 아니다.
public struct OCRProposal: Codable, Equatable, Sendable {
  public let ocr: OCRResult
  public let fields: AllowedReceiptFields
  public let suggestedMaskLineIDs: [Int]
  /// 옛 초안에는 재확인 결과가 없으므로 검토 화면에서 확인을 안내한다.
  public internal(set) var needsMaskReview: Bool? = nil
  /// 행 보정 뒤에만 연결된 합계는 원본에서 확인하도록 안내한다.
  public internal(set) var needsTotalReview: Bool? = nil

  /// 가림 표시와 PNG 굽기가 공유하는 왼쪽 위 기준 0~1 좌표.
  public func maskPolygons(lineIDs: Set<Int>, regions: [MaskRegion]) -> [[CGPoint]] {
    Masking.polygons(ocr: ocr, selected: lineIDs, automatic: Set(suggestedMaskLineIDs), regions: regions)
  }

  /// 굽기와 미리보기가 쓰는 칠하는 순서의 가림(`MaskPlan`).
  public func maskPlan(lineIDs: Set<Int>, regions: [MaskRegion]) -> MaskPlan {
    Masking.plan(ocr: ocr, selected: lineIDs, automatic: Set(suggestedMaskLineIDs), regions: regions)
  }
}

/// 사진 한 장을 읽는다. 처리기의 작업 스레드에서 동기로 부른다.
public protocol ReceiptRecognizer: Sendable {
  func recognize(_ url: URL) throws -> OCRResult
  /// 취소 신호를 읽기 사이(모델·타일)에 확인한다. 취소되면 `CancellationError`를 던진다.
  func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult
}

extension ReceiptRecognizer {
  public func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult {
    try cancellation.check()
    return try recognize(url)
  }
}

/// Swift 작업의 취소를 GCD 큐에서 도는 동기 OCR에 전하는 신호. 처리기가 작업 취소 처리기에서 `cancel()`을 부른다.
public final class OCRCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  public init() {}

  public static var none: OCRCancellation { OCRCancellation() }

  public var isCancelled: Bool { lock.withLock { cancelled } }

  public func cancel() { lock.withLock { cancelled = true } }

  public func check() throws {
    if isCancelled { throw CancellationError() }
  }
}

enum ImageLoading {
  /// OCR과 가림 굽기가 같은 디코딩(방향 적용, 긴 변 3000px 이하)을 써서 OCR 좌표가 픽셀과 맞게 한다.
  static func cgImage(_ url: URL) throws -> CGImage {
    let options =
      [
        kCGImageSourceThumbnailMaxPixelSize: 3_000,
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    else { throw ProcessingFailure.invalidImage }
    return image
  }
}

/// Apple Vision 다국어 OCR. 기기 안에서만 동작한다(native-batch-import 실험에서 옮김). 사진마다 일본어·영어 우선 읽기와
/// 한국어를 포함한 자동 감지 읽기를 하고 `OCRLanguageChoice`로 고른다(ADR-0013).
public struct VisionReceiptRecognizer: ReceiptRecognizer {
  public init() {}

  public func recognize(_ url: URL) throws -> OCRResult {
    try recognize(url, cancellation: .none)
  }

  public func recognize(_ url: URL, cancellation: OCRCancellation) throws -> OCRResult {
    try cancellation.check()
    return try recognize(ImageLoading.cgImage(url), cancellation: cancellation)
  }

  func recognize(_ image: CGImage, cancellation: OCRCancellation = .none) throws -> OCRResult {
    // 일본어 우선 읽기와 한국어를 포함한 자동 감지 읽기를 모두 하고 같은 규칙으로 고른다(ADR-0013, Android와 같다).
    let lines = try OCRLanguageChoice.choose(
      japanese: { try read(image, detectLanguage: false, cancellation: cancellation) },
      korean: { try read(image, detectLanguage: true, cancellation: cancellation) },
      cancellation: cancellation)
    return OCRResult(pixelWidth: image.width, pixelHeight: image.height, lines: lines)
  }

  /// 한 언어 설정으로 사진 전체를 읽는다. 긴 사진은 겹치는 타일로 나눠 읽고 합친다. 타일마다 읽기 전에 취소를 확인한다.
  func read(_ image: CGImage, detectLanguage: Bool, cancellation: OCRCancellation = .none) throws -> [OCRLine] {
    let width = image.width
    let height = image.height
    let tileHeight = height > width * 5 / 2 ? width * 2 : height
    let overlap = tileHeight < height ? max(1, width / 4) : 0
    var tiles: [OCRTile] = []
    var top = 0
    while top < height {
      let bottom = min(height, top + tileHeight)
      let tileBounds = CGRect(x: 0, y: top, width: width, height: bottom - top)
      try cancellation.check()
      guard let tile = top == 0 && bottom == height ? image : image.cropping(to: tileBounds)
      else { throw ProcessingFailure.recognitionError }
      var lines: [OCRLine] = []
      for observation in try observations(in: tile, detectLanguage: detectLanguage) {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let b = observation.boundingBox
        func corners(_ rectangle: VNRectangleObservation) -> [CGPoint] {
          [rectangle.topLeft, rectangle.topRight, rectangle.bottomRight, rectangle.bottomLeft]
            .map { CGPoint(x: $0.x, y: 1 - $0.y) }
        }
        let text = candidate.string
        let matches = SensitiveText(text)
        var sensitiveCorners: [CGPoint]?
        if matches.isMixed, let range = matches.maskRange.flatMap({ SensitiveText.originalRange($0, in: text) }),
          let box = try? candidate.boundingBox(for: range), box.boundingBox.width < b.width * 0.94
        {
          sensitiveCorners = corners(box)
        }
        lines.append(
          OCRLine(
            id: 0, text: text, x: b.minX, y: 1 - b.maxY, width: b.width,
            height: b.height, corners: corners(observation),
            sensitiveCorners: sensitiveCorners, confidence: Double(candidate.confidence)))
      }
      tiles.append(OCRTile(top: top, height: tile.height, lines: lines))
      if bottom == height { break }
      top = bottom - overlap
    }
    return OCRTile.merge(tiles, imageHeight: height).enumerated().map { id, line in
      OCRLine(
        id: id, text: line.text, x: line.x, y: line.y, width: line.width, height: line.height, corners: line.corners,
        sensitiveCorners: line.sensitiveCorners, confidence: line.confidence)
    }
  }

  private func observations(in image: CGImage, detectLanguage: Bool) throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = detectLanguage
    let supported = (try? request.supportedRecognitionLanguages()) ?? []
    let languages = detectLanguage ? ["ja-JP", "en-US", "ko-KR"] : ["ja-JP", "en-US"]
    request.recognitionLanguages = languages.filter { supported.contains($0) }
    do {
      try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    } catch {
      throw ProcessingFailure.recognitionError
    }
    return request.results ?? []
  }
}

extension OCRLine {
  fileprivate var scored: OCRLanguageChoice.Line { .init(text: text, confidence: confidence ?? 0) }
}

/// 사진마다 일본어 우선 읽기와 한국어 포함 읽기 중 무엇을 쓸지 정하는 규칙(ADR-0013). Android `OcrLanguageChoice`와 같은
/// 규칙이고, 두 앱의 시험이 같은 표(`apps/fixtures/korean/language-choice.json`)를 읽는다.
///
/// 결과마다 점수 = 줄마다 (공백을 뺀 유니코드 코드 포인트 수 × 엔진 신뢰도)의 합. 공백은 유니코드 White_Space 25자로 고정한다
/// (두 앱의 공백 판정 API 범위가 달라 직접 정한다). 한국어 결과의 한글 줄이 `minHangulLines` 이상이고
/// 점수가 일본어 결과보다 높을 때만 한국어 결과를 쓴다. 같으면 일본어(기존 동작)다.
enum OCRLanguageChoice {
  static let minHangulLines = 2

  /// 유니코드 White_Space 속성(Unicode 15) 25자. Android와 같은 목록이다.
  static let whitespace: Set<UInt32> = Set(
    Array(0x09...0x0D) + [0x20, 0x85, 0xA0, 0x1680] + Array(0x2000...0x200A) + [0x2028, 0x2029, 0x202F, 0x205F, 0x3000])

  struct Line: Equatable, Sendable {
    let text: String
    let confidence: Double
  }

  static func hangulLines(_ lines: [Line]) -> Int {
    lines.count { $0.text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }
  }

  /// 공백을 뺀 코드 포인트(유니코드 스칼라) 수. 보충 평면 한자 `𠮷`는 1자.
  static func characters(_ text: String) -> Int {
    text.unicodeScalars.count { !whitespace.contains($0.value) }
  }

  static func score(_ lines: [Line]) -> Double {
    lines.reduce(0) { sum, line in
      sum + Double(characters(line.text)) * min(max(line.confidence, 0), 1)
    }
  }

  static func prefersKorean(japanese: [Line], korean: [Line]) -> Bool {
    hangulLines(korean) >= minHangulLines && score(korean) > score(japanese)
  }

  /// 두 읽기를 하고 하나를 고른다. 각 읽기의 실패는 따로 처리한다: 한쪽만 성공하면 그 결과, 둘 다 성공하면 `prefersKorean`,
  /// 둘 다 실패하면 일본어 쪽 실패(`ProcessingFailure`가 아니면 `recognitionError`)를 던진다. 취소는 다른 읽기로 넘어가지 않고
  /// 그대로 던진다. 한 읽기가 끝나면 다음 읽기 전에 취소를 확인한다.
  static func choose(
    japanese: () throws -> [OCRLine], korean: () throws -> [OCRLine], cancellation: OCRCancellation
  ) throws -> [OCRLine] {
    func attempt(_ read: () throws -> [OCRLine]) throws -> Result<[OCRLine], any Error> {
      do {
        return .success(try read())
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        return .failure(error)
      }
    }
    let first = try attempt(japanese)
    try cancellation.check()
    let second = try attempt(korean)
    switch (first, second) {
    case (.success(let j), .success(let k)):
      return prefersKorean(japanese: j.map(\.scored), korean: k.map(\.scored)) ? k : j
    case (.success(let j), .failure):
      return j
    case (.failure, .success(let k)):
      return k
    case (.failure(let error), .failure):
      throw (error as? ProcessingFailure) ?? ProcessingFailure.recognitionError
    }
  }
}

/// OCR 줄에서 날짜·합계·통화·가게와 가림 후보를 고른다. 읽지 못하면 이유를 `ProcessingFailure`로 알린다.
/// 합계 낱말·통화·날짜 규칙은 Android `ProposalBuilder`와 같고, 두 앱의 시험이 같은 표
/// (`apps/fixtures/korean/proposal-fields.json`)를 읽는다(ADR-0013).
enum ProposalBuilder {
  // 품목 추출에서 쓰던 제외 패턴은 그대로 유지한다.
  static let sensitivePattern =
    #"TEL|電話|カード|card|会員|承認|予約\s*(?:番号|ID|コード|No)|reservation|booking|PIN|\d{2,4}-\d{2,4}-\d{3,4}"#
  static let datePattern = #"(\d{4})\s*[-/.年년]\s*(\d{1,2})\s*[-/.月월]\s*(\d{1,2})"#
  /// 한국어 결제 화면의 "총 결제 금액"·"결제금액"과 영수증의 "합계"를 포함한다.
  static let totalKeyword = #"合計|お会計|支払額|決済金額|total|합계|결제\s*금액|총\s*금액"#
  static let subtotalKeyword = "小計|소계"
  /// 새 규칙의 공백은 유니코드 White_Space 25자로 직접 정한다. 플랫폼 `\s`는 두 앱에서 범위가 달라 같은 입력의 결과가 갈렸다(ADR-0013).
  static let whitespace = #"[\t\n\u000B\f\r \u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]"#
  /// 세금·점수 문구와 그 값(`税額合計 ¥49`, `内消費税等 ¥19`, `合計税抜 ¥7,330`, `合計点数 8点`). 줄에서 지운 나머지로 합계를 찾는다.
  /// 문구 뒤에서 지우는 것은 글자가 아닌 것과 숫자 하나뿐이라, 세액이 빈 `内消費税 — 合計 ¥1,100`의 합계는 남는다.
  static let taxOrCount =
    "(?:税額\(whitespace)*合計|内\(whitespace)*消費税等?(?:\(whitespace)*合計)?|合計\(whitespace)*税抜|合計\(whitespace)*点数)"
    + "[^0-9)）\\p{L}]*(?:[0-9][0-9,，.]*\(whitespace)*(?:円|点)?)?"
  /// 결제 캡처의 합계 낱말(`총액`·`총요금`). `totalKeyword`로 합계를 찾지 못했을 때만 쓴다.
  static let captureTotalKeyword = "총액|총\(whitespace)*요금"
  /// 할인·쿠폰·포인트 맥락. 같은 행에 이 낱말이 있으면 결제 캡처 낱말 후보가 아니다(`쿠폰 할인 총액 5,000원`).
  static let discount = "할인|쿠폰|포인트|적립|割引|値引|クーポン|ポイント"
  /// Android 가림의 라벨 판정은 전화번호 형식도 라벨로 센다. 두 앱이 같은 행을 같게 거르도록 맞춘다.
  static let phoneNumber = "(?<![0-9])[0-9]{2,4}-[0-9]{2,4}-[0-9]{3,4}"

  static func make(_ ocr: OCRResult) throws(ProcessingFailure) -> OCRProposal {
    guard !ocr.lines.isEmpty else { throw .unreadable }
    let rows = ProposalRows(ocr: ocr)
    guard let total = total(rows) else { throw .missingTotal }
    guard let date = date(rows) else { throw .missingDate }
    let masks = SensitiveLines(ocr)
    // 가게명은 가림이 고른 줄과 민감 라벨 줄을 건너뛴 첫 줄이다(`항공사 예약번호 Q7K2M9`가 가게명이 되지 않게). 없으면 비운다.
    let merchant = ocr.lines.first { !masks.ids.contains($0.id) && !isSensitiveLabel($0.text) }?.text
      .trimmingCharacters(in: .whitespaces)
    let currency = currency(totalText: total.text, allTexts: ocr.lines.map(\.text))
    return OCRProposal(
      ocr: ocr,
      fields: AllowedReceiptFields(date: date, amountMinor: total.amount, currency: currency, merchant: merchant),
      suggestedMaskLineIDs: masks.ids.sorted(),
      needsMaskReview: masks.unmatchedLabel || masks.isTilted,
      needsTotalReview: total.needsReview ? true : nil)
  }

  /// 결제일 라벨(결제일·결제일시·결제 일자, 라벨 끝을 확인해 `결제 일정`은 아니다). 숙소 화면의 체크인처럼 앞에 나오는 다른 날짜보다 우선한다.
  static let paymentDateLabel = #"결제\s*(?:일시|일자|일)(?![가-힣])"#

  /// 지출 날짜: 결제일 라벨 줄의 날짜, 없으면 그 줄과 같은 행 오른쪽 상자의 날짜(가까운 순), 결제일 라벨이 없거나 날짜를 못 찾으면
  /// 위에서부터 첫 날짜.
  private static func date(_ rows: ProposalRows) -> String? {
    let labels = rows.lines.filter { matches(paymentDateLabel, $0.text) }
    for line in labels {
      if let date = isoDate(line.text) { return date }
      let row = rows.observedRight(of: line).sorted { $0.x < $1.x }
      if let date = row.lazy.compactMap({ isoDate($0.text) }).first { return date }
    }
    return rows.correctedValue(labels) { isoDate($0.text) } ?? rows.lines.lazy.compactMap { isoDate($0.text) }.first
  }

  static func isoDate(_ raw: String) -> String? {
    // 실제 OCR 잡음(ML Kit에서 관찰): "2026-1 1-07" → 숫자 사이 공백을 붙인다.
    let text = raw.replacingOccurrences(of: #"(?<=\d)\s+(?=\d)"#, with: "", options: .regularExpression)
    guard let regex = try? NSRegularExpression(pattern: datePattern),
      let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    else { return nil }
    let parts = (1...3).compactMap { Range(m.range(at: $0), in: text).flatMap { Int(text[$0]) } }
    guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
    return String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2])
  }

  /// 합계 금액과 그 금액을 읽은 글자(통화 판정용).
  private struct Total {
    let amount: Int
    let text: String
    var needsReview = false
  }

  // 보정으로 추가하는 후보는 금액 한 상자다. 날짜나 다른 라벨에서 숫자만 떼지 않는다.
  private static let amountBox = #"^(?:[¥￥₩W\\]|JPY|KRW)?\s*[0-9][0-9,，.]*\s*(?:円|원|JPY|KRW)?$"#
  /// 숫자 바로 뒤에 `点`이 붙고 그 뒤에 글자가 이어지지 않는 수(`2点`, `(2点)`)는 점수라 금액이 아니다(`点数`·`点検`의 `点`은 아니다).
  static let amountToken = "(?<![0-9])([0-9][0-9,，.]*)(?![0-9,，.]*点(?!\\p{L}))"
  /// 결제 캡처 낱말 뒤의 금액 꼴: 통화 기호·코드나 원·円 단위가 붙거나 숫자만이고, 쉼표는 세 자리마다다(`RSV-12345`, `010.1234.5678`은
  /// 아니다).
  static let grouped = "[0-9]{1,3}(?:[,，][0-9]{3})+|[0-9]+"
  static let amountForm =
    "(?:[¥￥₩W\\\\]|JPY|KRW)?\(whitespace)*(\(grouped))\(whitespace)*(?:円|원|JPY|KRW)?"
  static let captureInline =
    "(?:\(captureTotalKeyword))(?:\(whitespace)|[:：])*\(amountForm)(?:\(whitespace)|\\p{P})*$"
  private static let captureAmountBox = "^\(whitespace)*\(amountForm)\(whitespace)*$"
  /// 가격 표시: 앞의 통화 기호·코드나 뒤의 円·원·통화 코드. 가림도 가격은 보존하므로 이 표시가 붙은 금액은 민감 번호가 아니다.
  static let pricedBefore = "(?:[¥￥₩$€£]|JPY|KRW)\(whitespace)*$"
  static let pricedAfter = "^\(whitespace)*(?:円|원|JPY|KRW)"

  /// 가림이 인식하는 민감 라벨(승인·AUTH·承認·카드·会員·예약·TEL, 값이 따로 읽힌 약한 라벨). Android 가림의 라벨 판정은 전화번호 형식도
  /// 라벨로 세므로 같게 맞춘다.
  static func isSensitiveLabel(_ text: String) -> Bool {
    let sensitive = SensitiveText(text)
    return sensitive.hasLabel || sensitive.isWeakStandaloneLabel
      || sensitive.text.range(of: phoneNumber, options: .regularExpression) != nil
  }

  private static func total(_ rows: ProposalRows) -> Total? {
    mainTotal(rows) ?? captureTotal(rows)
  }

  /// main의 합계 낱말(`totalKeyword`). 세금·점수 문구는 지우고 읽는다. 민감 번호로 보이는 금액 조각은 건너뛴다(`ProposalRows.amount`).
  private static func mainTotal(_ rows: ProposalRows) -> Total? {
    let labels = rows.lines.filter { matches(totalKeyword, withoutTax($0.text)) && !matches(subtotalKeyword, $0.text) }
    for line in labels {
      let text = withoutTax(line.text)
      guard let keyword = text.range(of: totalKeyword, options: [.regularExpression, .caseInsensitive]) else {
        continue
      }
      // 통화는 세액 문구를 지우기 전 줄로 판정한다(`合計 1,100 (内消費税 ¥100)`의 ¥).
      if let value = rows.amount(after: NSMaxRange(NSRange(keyword, in: text)), in: text, box: line, labelBox: true) {
        return Total(amount: value, text: line.text)
      }
      if let found = rows.observedRight(of: line).lazy.compactMap({ other in
        rows.amount(after: 0, in: other.text, box: other).map { Total(amount: $0, text: other.text) }
      }).first {
        return found
      }
    }
    return rows.correctedValue(labels) { other in
      guard matches(amountBox, other.text.trimmingCharacters(in: .whitespacesAndNewlines)),
        isoDate(other.text) == nil, let amount = rows.amount(after: 0, in: other.text, box: other)
      else { return nil }
      return Total(amount: amount, text: other.text, needsReview: true)
    }
  }

  /// 결제 캡처의 합계 낱말(`captureTotalKeyword`). 고른 값이 금액 꼴이 아니거나, 라벨·값 연결과 같은 보정 행에 민감 라벨이나 할인 맥락이
  /// 있거나, 민감 번호로 보이면(`ProposalRows.amount`) 합계가 아니다. 그 숫자는 번호나 할인액일 수 있다.
  private static func captureTotal(_ rows: ProposalRows) -> Total? {
    func rowClear(_ box: OCRLine) -> Bool {
      !rows.row(of: box).contains { matches(discount, $0.text) || isSensitiveLabel($0.text) }
    }
    let labels = rows.lines.filter {
      matches(captureTotalKeyword, $0.text) && !matches(subtotalKeyword, $0.text) && rowClear($0)
    }
    let inline = try? NSRegularExpression(pattern: captureInline, options: .caseInsensitive)
    for line in labels {
      if let m = inline?.firstMatch(in: line.text, range: NSRange(line.text.startIndex..., in: line.text)),
        let value = rows.amount(at: m.range(at: 1), from: m.range.location, in: line.text, box: line, labelBox: true)
      {
        return Total(amount: value, text: line.text)
      }
      if let found = rows.observedRight(of: line).lazy.compactMap({ other in
        matches(captureAmountBox, other.text) && rowClear(other)
          ? rows.amount(after: 0, in: other.text, box: other).map { Total(amount: $0, text: other.text) } : nil
      }).first {
        return found
      }
    }
    return rows.correctedValue(labels) { other in
      guard matches(captureAmountBox, other.text), isoDate(other.text) == nil, rowClear(other),
        let amount = rows.amount(after: 0, in: other.text, box: other)
      else { return nil }
      return Total(amount: amount, text: other.text, needsReview: true)
    }
  }

  private static func withoutTax(_ text: String) -> String {
    text.replacingOccurrences(of: taxOrCount, with: " ", options: .regularExpression)
  }

  private final class ProposalRows {
    let ocr: OCRResult
    var lines: [OCRLine] { ocr.lines }
    private lazy var geometry = ItemRowGeometry.boxes(ocr)
    /// 가림이 고른 줄. 제안의 가림 후보와 같은 계산이다.
    lazy var masked = SensitiveLines(ocr).ids

    init(ocr: OCRResult) { self.ocr = ocr }

    /// 그 상자와 같은 행의 상자(자신 포함). 관측 좌표의 행과, 보정이 있으면 라벨·값 연결과 같은 보정 좌표의 행을 합친다.
    func row(of box: OCRLine) -> [OCRLine] {
      let mid = box.y + box.height / 2
      var row = lines.filter { abs($0.y + $0.height / 2 - mid) < box.height / 2 }
      let (boxes, correction) = geometry
      guard correction != nil, let me = boxes.first(where: { $0.line.id == box.id }) else { return row }
      let ids = Set(row.map(\.id))
      row += boxes.filter { $0.distance(to: me) < 0.5 && !ids.contains($0.line.id) }.map(\.line)
      return row
    }

    /// 그 상자의 글에서 `from`(UTF-16 위치) 뒤의 금액 조각 중 민감 번호가 아닌 첫 값.
    func amount(after from: Int, in text: String, box: OCRLine, labelBox: Bool = false) -> Int? {
      let length = (text as NSString).length
      guard from <= length, let regex = try? NSRegularExpression(pattern: ProposalBuilder.amountToken) else {
        return nil
      }
      for m in regex.matches(in: text, range: NSRange(location: from, length: length - from)) {
        if let value = amount(at: m.range(at: 1), from: from, in: text, box: box, labelBox: labelBox) { return value }
      }
      return nil
    }

    /// 금액 조각이 민감 번호가 아니면 그 값. 가격 표시가 붙은 조각은 가림도 보존하므로 쓴다. 그 밖에는 가림이 그 상자를 고르거나(합계 라벨
    /// 상자는 라벨 뒤 금액이라 제외), 라벨과 조각 사이에 민감 라벨이 있거나, 같은 행 왼쪽(관측·보정)이나 바로 위 행의 숫자 없는 민감 라벨과
    /// 짝지어지면 버린다.
    func amount(at token: NSRange, from: Int, in text: String, box: OCRLine, labelBox: Bool) -> Int? {
      let units = text as NSString
      let priced =
        ProposalBuilder.matches(ProposalBuilder.pricedBefore, units.substring(to: token.location))
        || ProposalBuilder.matches(ProposalBuilder.pricedAfter, units.substring(from: NSMaxRange(token)))
      let lead = units.substring(with: NSRange(location: from, length: token.location - from))
      let sensitive =
        !priced
        && ((!labelBox && masked.contains(box.id)) || ProposalBuilder.isSensitiveLabel(lead) || pairedWithLabel(box))
      return sensitive ? nil : Int(units.substring(with: token).filter { $0.isASCII && $0.isNumber })
    }

    private func hasDigit(_ line: OCRLine) -> Bool { line.text.contains { ("0"..."9").contains($0) } }

    private func isBareLabel(_ line: OCRLine) -> Bool { !hasDigit(line) && ProposalBuilder.isSensitiveLabel(line.text) }

    /// 같은 행 왼쪽에 숫자 없는 민감 라벨 상자가 있고 그 사이에 숫자 상자가 없거나, 바로 위 행이 숫자 없이 민감 라벨을 가진 행이다.
    private func pairedWithLabel(_ box: OCRLine) -> Bool {
      let row = row(of: box)
      if let left = row.filter({ $0.id != box.id && $0.x < box.x && isBareLabel($0) }).max(by: { $0.x < $1.x }),
        !row.contains(where: { $0.x > left.x && $0.x < box.x && hasDigit($0) })
      {
        return true
      }
      let above = lines.filter {
        $0.y + $0.height <= box.y + box.height / 2 && box.y - ($0.y + $0.height) < box.height * 1.5
      }
      guard let bottom = above.map({ $0.y + $0.height }).max() else { return false }
      let previous = above.filter { abs($0.y + $0.height - bottom) < box.height / 2 }
      return !previous.contains(where: hasDigit) && previous.contains { isBareLabel($0) && $0.x < box.x + box.width }
    }

    func observedRight(of label: OCRLine) -> [OCRLine] {
      let mid = label.y + label.height / 2
      return lines.filter {
        $0.id != label.id && $0.x > label.x && abs($0.y + $0.height / 2 - mid) < label.height / 2
      }
    }

    // 관측 좌표에서 값을 얻지 못했을 때만 부른다. 합의가 있는 보정으로도 후보가 여럿이면 값을 고르지 않는다.
    func correctedValue<T>(_ labels: [OCRLine], value: (OCRLine) -> T?) -> T? {
      guard !labels.isEmpty else { return nil }
      let (boxes, correction) = geometry
      guard correction != nil else { return nil }
      for line in labels {
        guard let label = boxes.first(where: { $0.line.id == line.id }) else { continue }
        let values = boxes.compactMap { other -> T? in
          guard other.line.x > line.x, other.distance(to: label) < 0.5, !other.disagreesWithDirection(of: label)
          else { return nil }
          return value(other.line)
        }
        if values.count == 1 { return values.first }
      }
      return nil
    }
  }

  /// 원·円은 숫자 뒤 금액 접미사, ₩·¥는 숫자 앞, 통화 코드는 앞이 영숫자가 아니거나(뒤에 금액 가능) 독립된 금액 토큰 바로 뒤의 토큰, W는 숫자
  /// 바로 앞(₩ 오독)만 센다. 회원번호의 '원', 상품 코드 A1KRW2·A1KRW는 아니다. 공백과 숫자(0-9, 전각 ０-９)는 두 앱에서 같게 직접 정한다.
  static let digit = "[0-9０-９]"
  static let krwMark =
    "(?<=\(digit))\(whitespace)*원|₩\(whitespace)*\(digit)|(?<![A-Za-z0-9])KRW(?![A-Za-z])"
    + "|(?<![A-Za-z0-9.,])\(digit)[0-9０-９,.]*\(whitespace)*KRW(?![A-Za-z0-9])|(?<![A-Za-z])W(?=\(whitespace)*\(digit))"
  static let jpyMark =
    "(?<=\(digit))\(whitespace)*円|[¥￥]\(whitespace)*\(digit)|(?<![A-Za-z0-9])JPY(?![A-Za-z])"
    + "|(?<![A-Za-z0-9.,])\(digit)[0-9０-９,.]*\(whitespace)*JPY(?![A-Za-z0-9])"

  /// 합계 통화. 합계를 읽은 글자의 표시(금액에 붙은 円·¥, JPY / 원·₩, KRW, OCR이 ₩를 W로 읽는 경우 포함)를 먼저 본다. 둘 다 있거나 없으면
  /// 사진 전체에서 표시가 붙은 줄이 더 많은 쪽, 그래도 같으면 한글 줄이 2줄 이상이면 KRW, 아니면 JPY(기존 동작)다.
  static func currency(totalText: String, allTexts: [String]) -> String {
    func has(_ pattern: String, _ text: String) -> Bool {
      text.range(of: pattern, options: .regularExpression) != nil
    }
    let krw = has(krwMark, totalText)
    let jpy = has(jpyMark, totalText)
    if krw != jpy { return krw ? "KRW" : "JPY" }
    let krwLines = allTexts.count { has(krwMark, $0) }
    let jpyLines = allTexts.count { has(jpyMark, $0) }
    if krwLines != jpyLines { return krwLines > jpyLines ? "KRW" : "JPY" }
    let hangulLines = allTexts.count { $0.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }
    return hangulLines >= 2 ? "KRW" : "JPY"
  }

  static func matches(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }
}
