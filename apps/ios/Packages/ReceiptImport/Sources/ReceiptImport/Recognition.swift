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
  /// 가격이나 날짜와 한 상자로 읽힌 번호의 글자 범위(기존 라벨 판정, main과 같다).
  let sensitiveCorners: [CGPoint]?
  /// 새 라벨(#88)까지 본 판정의 번호 글자 범위(값마다 하나, `SensitiveText.glyphRanges`). 빈 배열이면 혼합 줄의 값을
  /// 글자 범위로 나누지 못해 줄 전체를 가린다. 없으면(혼합 줄이 아니거나 옛 초안) 기존 글자 범위 규칙을 따른다.
  let valueCorners: [[CGPoint]]?
  /// Vision이 준 줄 신뢰도(0~1). 언어 선택(`OCRLanguageChoice`)에 쓴다. 옛 초안에는 없다.
  let confidence: Double?

  public init(
    id: Int, text: String, x: Double, y: Double, width: Double, height: Double, corners: [CGPoint]? = nil,
    sensitiveCorners: [CGPoint]? = nil, valueCorners: [[CGPoint]]? = nil, confidence: Double? = nil
  ) {
    self.id = id
    self.text = text
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.corners = corners
    self.sensitiveCorners = sensitiveCorners
    self.valueCorners = valueCorners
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
  public let fields: ProposedFields
  public let suggestedMaskLineIDs: [Int]
  /// 옛 초안에는 재확인 결과가 없으므로 검토 화면에서 확인을 안내한다.
  public internal(set) var needsMaskReview: Bool? = nil
  /// 보정 행에서 찾았거나 독립된 합계가 서로 다르면 원본에서 확인하도록 안내한다.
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
        func glyphs(_ range: NSRange) -> [CGPoint]? {
          guard let range = SensitiveText.originalRange(range, in: text),
            let box = try? candidate.boundingBox(for: range), box.boundingBox.width < b.width * 0.94
          else { return nil }
          return corners(box)
        }
        let existing = SensitiveText(text, addedLabels: false)
        let extended = SensitiveText(text)
        let sensitiveCorners = existing.isMixed ? existing.maskRange.flatMap(glyphs) : nil
        let values = extended.glyphRanges.map(glyphs)
        let valueCorners =
          !extended.isMixed ? nil : values.isEmpty || values.contains { $0 == nil } ? [] : values.compactMap { $0 }
        lines.append(
          OCRLine(
            id: 0, text: text, x: b.minX, y: 1 - b.maxY, width: b.width,
            height: b.height, corners: corners(observation),
            sensitiveCorners: sensitiveCorners,
            valueCorners: valueCorners,
            confidence: Double(candidate.confidence)))
      }
      tiles.append(OCRTile(top: top, height: tile.height, lines: lines))
      if bottom == height { break }
      top = bottom - overlap
    }
    return OCRTile.merge(tiles, imageHeight: height).enumerated().map { id, line in
      OCRLine(
        id: id, text: line.text, x: line.x, y: line.y, width: line.width, height: line.height, corners: line.corners,
        sensitiveCorners: line.sensitiveCorners, valueCorners: line.valueCorners,
        confidence: line.confidence)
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
  /// 날짜 숫자는 ASCII 0-9만 읽는다. 공백은 `whitespace`다. 두 앱의 `\d`·`\s` 범위가 달라 직접 정한다.
  static let datePattern =
    "([0-9]{4})\(whitespace)*[-/.年년]\(whitespace)*([0-9]{1,2})\(whitespace)*[-/.月월]\(whitespace)*([0-9]{1,2})"
  /// 한국어 결제 화면의 "총 결제 금액"·"결제금액"과 영수증의 "합계"를 포함한다. 일반 집계 낱말(`aggregateKeyword`)은 받은 돈 문구가
  /// 꾸밀 수 있다(`FieldName`).
  static let aggregateKeyword = #"合計|total|합계|총\s*금액"#
  static let paymentKeyword = #"お会計|支払額|決済金額|결제\s*금액"#
  static let totalKeyword = "\(aggregateKeyword)|\(paymentKeyword)"
  static let subtotalKeyword = "小計|소계"
  /// 카드 전표·교통카드 영수증의 단독 `金額`. 줄 맨 앞에 있고 뒤에 글자가 붙지 않을 때만 라벨이다(`上記金額`·`返金額`·품목표 머리
  /// `品名 数量 金額`·`金額を`은 아니다). 합계 낱말(`totalKeyword`)로 금액을 찾지 못한 사진에서만 쓴다(`total`).
  static let amountLabel = "^\(whitespace)*金額(?!\\p{L})"
  /// 결제 화면·메일 캡처의 합계 라벨 `총액`·`총요금`(사이 공백 허용). 상자 앞에 글자·숫자가 없는 독립 라벨이어야 하고(`상품 총액`, `최소 주문
  /// 총액`은 아니다), 뒤에 글자가 붙은 `총액은`도 아니다. 합계 낱말(`totalKeyword`)과 단독 `金額`으로 금액을 찾지 못한 사진에서만 쓴다
  /// (`captureTotal`). `지금 결제`는 할인 문구(`지금 결제: 10,000원 할인`)와 가를 수 없어 넣지 않는다.
  static let captureLabel = "^[^\\p{L}\\p{N}]*총\(whitespace)*(?:액|요금)(?!\\p{L})"
  /// 결제 캡처 라벨의 행(관측·보정)과 바로 위·아래 줄에 있으면 그 라벨을 쓰지 않는 문구. 번호 라벨·가림 기호(`numberLabel`), 번호 없이 읽힌
  /// 민감 낱말, 할인·쿠폰·포인트·적립·혜택과 조건 문구(`쿠폰 할인 내역` 아래 `총액`, `총액 10,000원` 아래 `이상 결제 시 무료 취소`)다.
  static let captureBlock =
    "\(numberLabel)|카드|승인|회원|예약|カード|会員|予約|할인|쿠폰|포인트|적립|혜택|마일|조건|이상|이하|미만|초과|무료|취소|환불"
  /// 결제 캡처 라벨 바로 아래 줄이 앞 줄의 조건을 잇는 시작(`이상 결제 시`, `시 무료`, `까지`).
  static let captureFollow = "^[^\\p{L}\\p{N}]*(?:이상|이하|미만|초과|이내|부터|까지|시(?:\(whitespace)|$))"
  /// 결제 캡처 라벨 위로 이어지는 구역을 할인·적립 구역으로 보는 낱말(`쿠폰 할인 내역`, `포인트 사용 내역`).
  static let captureSection = "할인|쿠폰|포인트|적립|혜택|마일|조건"
  /// 할인 항목 줄의 음수 금액(`-3,000원`, `- ₩2,000`). 날짜·번호·코드의 하이픈은 앞에 글자·숫자가 붙어 아니다.
  static let negativeAmount = "(?<![\\p{L}\\p{N}])[-−－]\(whitespace)*[₩¥￥W]?\(whitespace)*[0-9]"
  /// 결제 캡처 값 뒤 같은 행 상자가 시작가·범위 표시로 시작한다(`부터`, `~`).
  static let captureSuffix = "^[^\\p{L}\\p{N}~〜～]*(?:부터|이상|이하|미만|초과|이내|까지|[~〜～])"
  /// 결제 캡처 합계의 값. 라벨 뒤 나머지나 상자 전체가 금액 하나다(`총액 120,000원 (세금 포함)`은 아니다). 통화 표시는 앞의 `¥`·`￥`·`₩`·
  /// `W`(`₩` 오독)·`JPY`·`KRW`나 뒤의 `円`·`원`·`JPY`·`KRW` 하나이고, 표시가 없으면 쉼표 세 자리 묶음이어야 한다. 숫자는 ASCII `0-9`, 공백은
  /// `whitespace`다.
  static let captureAmount =
    "^\(whitespace)*[:：]?\(whitespace)*(?:([¥￥])|(₩|W)|(JPY|KRW))?\(whitespace)*([0-9]{1,3}(?:[,，][0-9]{3})+|[0-9]+)"
    + "\(whitespace)*(?:(円)|(원)|(JPY|KRW))?\(whitespace)*$"
  static let captureLabelOnly = "^\(whitespace)*[:：]?\(whitespace)*$"
  /// 세금·점수 문구의 공백은 유니코드 White_Space 25자로 직접 정한다. 플랫폼 `\s`는 두 앱에서 범위가 다르다(ADR-0013).
  static let whitespace = #"[\t\n\u000B\f\r \u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]"#
  // 상자 끝에 엔 표시 금액 하나가 이어질 때 앞의 전각 세액·점수만 지운다.
  private static let wideTaxValue =
    "[^0-9０-９)）\\p{L}]*(?=[0-9０-９,，.]*[０-９])[0-9０-９][0-9０-９,，.]*(?:\(whitespace)*(?:円|点))?"
    + "(?=(?:\(whitespace)*[¥￥]\(whitespace)*[0-9][0-9,，.]*|\(whitespace)+[0-9][0-9,，.]*\(whitespace)*円)\(whitespace)*$)"
  /// 세금·점수 문구와 그 값(`税額合計 ¥49`, `内消費税等 ¥19`, `合計税抜 ¥7,330`, `合計点数 8点`). 줄 전체가 아니라 이 부분만 지운
  /// 나머지로 합계를 찾는다. 문구 뒤에서 지우는 것은 글자가 아닌 것과 숫자 하나뿐이라, 세액이 빈 `内消費税 — 合計 ¥1,100`의 합계는 남는다.
  static let taxOrCount =
    "(?:税額\(whitespace)*合計|内\(whitespace)*消費税等?(?:\(whitespace)*合計)?|合計\(whitespace)*税抜|合計\(whitespace)*点数)"
    + "(?:\(wideTaxValue)|[^0-9)）\\p{L}]*(?:[0-9][0-9,，.]*\(whitespace)*(?:円|点)?)?)"
  /// 숫자(전각 포함) 바로 뒤에 `点`이 붙고 그 뒤에 글자가 이어지지 않는 수(`2点`, `(２点)`)는 점수다(`点数`·`点検`의 `点`은 아니다).
  static let count = "[0-9０-９][0-9０-９,，.]*点(?!\\p{L})"
  static let amountToken = "([0-9][0-9,，.]*)(?![0-9０-９,，.]*点(?!\\p{L}))"
  /// 번호 라벨과 가림 기호 두 개 이상(가림의 `*`·`●`·`•`·`×`). 그 뒤의 수는 번호일 수 있다. 한자·한글 라벨은 뒤에 같은 글자가 이어지지
  /// 않을 때만 라벨이다(`承認番号`의 `承認`, `電話商店`·`전화상회`의 전화 낱말은 아니다). 영문 라벨(`TEL`, `CARD NO`, `AUTH`, `MEMBER NO`,
  /// `BOOKING ID`)은 앞뒤에 영문자가 붙지 않은 낱말만 센다(`HOTEL`, `iPhone`은 아니다). 예약 라벨은 `予約コード`·`予約ID`·`예약코드`처럼
  /// 완전한 문구만 센다.
  static let mask = "[*＊●•×]{2,}"
  static let numberLabel =
    "(?:承認|番号|號碼|승인|번호|電話|전화|연락처|予約\(whitespace)*(?:コード|(?i:ID|NO))|예약\(whitespace)*(?:코드|(?i:ID)))(?!\\p{Lo})|"
    + "(?<![A-Za-z])(?i:TEL|(?:TELE)?PHONE|CARD\(whitespace)*NO|AUTH(?:\(whitespace)*(?:CODE|NO))?|"
    + "APPR(?:\(whitespace)*(?:NO|CODE))?|MEMBER(?:\(whitespace)*NO)?|"
    + "(?:BOOKING|RESERVATION)\(whitespace)*(?:ID|NO|CODE|NUMBER))(?![A-Za-z])|\(mask)"
  /// 번호 라벨·가림 기호 바로 뒤의 값(`承認番号 4938`, `●●●● 4938`, `承認番号 AB4938KRW`). 공백 전까지 한 값을 통째로 읽고(`readRun`) 가림의
  /// 값 구분자(`-‐–−|_`)로 이은 조각까지 한 번호로 본다(`49–38`). 앞에 통화 표시가 붙은 값(`承認番号 ¥1,200`)은 번호가 아니다. 그룹 1은
  /// 라벨이다.
  static let numberGap = "[^0-9０-９\\p{L}¥￥₩]*"
  static let numberChars = "[0-9０-９A-Za-z*＊●•×,，.]"
  static let numberRun = "(?!JPY|KRW|W[0-9])[0-9０-９A-Za-z]\(numberChars)*+(?:[\\-‐–−|_]\(numberChars)++)*+"
  static let labelledRun = "(\(numberLabel))\(numberGap)(\(numberRun))"
  /// 값 바로 뒤의 지점 표기(`2号店`, `2호점`). 뒤에 콜론이 오면 지점 필드 라벨이다(`4938 号店：2`).
  static let branchAfter = "^\(whitespace)*(?:号店|號店|号館|호점|호관|지점)(?!\(whitespace)*[:：])"
  /// 완전한 번호 라벨에 콜론으로 직접 배정한 값(`承認番号：4,938 JPY`). 그룹 1이 값이다.
  static let assignedName =
    "(?:承認|カード|会員|予約|電話)\(whitespace)*番号|(?:승인|카드|회원|예약|전화)\(whitespace)*번호"
  static let assignedRun = "(?:\(assignedName))\(whitespace)*[:：]\(whitespace)*(\(numberRun))"
  static let assignedLabel = "(?:\(assignedName))\(whitespace)*[:：]\(whitespace)*$"
  /// 라벨 없이도 원문 모양으로 번호에 속하는 수. 같은 구분자로 이은 4자리 네 묶음 카드 표기, 0으로 시작해 같은 구분자로 이은 세 묶음
  /// 전화번호(`03-1234-5678`, `010.1234.5678`), 가림 기호와 이어져 한 카드 번호가 되는 앞자리(`cardShape`)다. 자릿수나 선행 0 하나만으로는
  /// 번호로 보지 않는다. 통화 표시가 붙은 금액(`¥1200 4111 1111 1111 1111`의 1200)은 번호 모양의 첫 묶음이 아니다(`numberShapes`).
  static let cardSeparator = "[ \\-‐–−]"
  /// 4자리 묶음(그룹 1), 이어진 가림 기호 묶음(그룹 2), 가림 뒤 끝 4자리(그룹 3, 뒤에 금액 표시가 이어지면 아니다). 가림 기호가 넷 이상이고,
  /// 가림으로 끝나는 앞자리 표기(`12345678****`, `1234-5678-****-****`)는 보이는 숫자 8자리 이상·19자 안에서, 끝자리까지 있는 표기는
  /// 가림과 끝자리만으로 13자가 안 되고 전체가 13~19자일 때만 앞의 숫자가 그 카드의 것이다(`cardOwned`). 가림과 끝자리만으로 완결된
  /// 카드(`1200 *****-*****-4938`), 짧은 끝자리 표기(`1200 **** 4938`), 짧은 가림(`2024 **`, `2024 ****`)은 앞 숫자를 갖지 않는다.
  static let cardShape =
    "(?<![0-9])([0-9]{4}(?:\(cardSeparator)?[0-9]{4})*)\(cardSeparator)?(\(mask)(?:\(cardSeparator)?\(mask))*)"
    + "(?:\(cardSeparator)([0-9]{4})(?![0-9,，.]|\(whitespace)*(?:円|원)))?"
  /// 같은 행 바로 오른쪽 가림 상자(`****-****`, `**** 4938`)만 있는 표기. 감사 문구 같은 다른 글자가 섞이면 카드 값이 아니다.
  static let maskFragment =
    "^\(whitespace)*\(mask)(?:\(cardSeparator)?\(mask))*(?:\(cardSeparator)[0-9]{4})?\(whitespace)*$"
  static let cardGroups = "(?<![0-9])[0-9]{4}([ \\-‐–−])[0-9]{4}\\1[0-9]{4}\\1[0-9]{4}(?![0-9])"
  static let phone = "(?<![0-9])0[0-9]{1,3}(?:[\\-‐–−][0-9]{2,4}[\\-‐–−]|\\.[0-9]{2,4}\\.)[0-9]{4}(?![0-9])"
  /// 영문자에 바로 붙거나 `영문자-` 뒤의 수, 뒤에 영문자와 다시 숫자·가림 기호가 이어지는 수는 코드 조각이다(`Q7K2M9`, `RSV-12345`,
  /// `1234AB****`). 합계 낱말에 붙은 수(`TOTAL1,200`)와 낱말이 이어지는 금액(`1200VAT`)은 아니다.
  static let letterBefore = "[A-Za-z][\\-‐–−]?$"
  static let letterAfter = "^[A-Za-z]+(?:[0-9]|\(mask))"
  static let totalBefore = "(?:\(totalKeyword))\(whitespace)*[:：]?\(whitespace)*$"
  static let assignedValue = "^\(whitespace)*(\(numberRun))"
  static let leadingRun = "^\(numberGap)(\(numberRun))"
  static let danglingNumber = "(\(numberLabel))\(numberGap)$"
  static let runPiece = "[^\\-‐–−|_]+"
  static let groupedAmount = "^[0-9]{1,3}(?:[,，][0-9]{3})+(?:\\.[0-9]+)?$"
  static let digit = "[0-9０-９]"
  /// 가게 정보 번호(ADR-0013, 가림의 가게 정보 예외와 같은 낱말). 승인·카드 번호가 아니다.
  static let storeNumber =
    "(?:レジ|登録|端末|POS)\(whitespace)*番号|(?:사업자\(whitespace)*(?:등록\(whitespace)*)?|등록\(whitespace)*|가맹점\(whitespace)*)번호"
  static let storeRun = "(?:\(storeNumber))\(numberGap)(\(numberRun))"

  /// 같은 행 오른쪽 상자의 첫 값과 좌표상 바로 왼쪽 상자의 관계(`ProposalRows.beside`). `mask`는 가림 기호 상자 옆이라 `number`와 같고
  /// 쉼표 수도 번호다. `assigned`는 `number`이면서 왼쪽 상자가 완전한 승인번호 라벨과 콜론으로 끝난 것이다(`承認番号： | 4,938 JPY`,
  /// `assignedRun`과 같다).
  fileprivate enum Beside { case none, number, mask, assigned, doubt }
  /// 받은 돈·거스름돈(품목 읽기의 결제 줄 낱말과 같다, 그룹 1)과 환산액 문구(그룹 2, 원화가 대상이라고 적혔으면 그룹 3), 이름을 끊는
  /// 구분자(그룹 4), 합계 낱말. 받은 돈·환산액 문구 뒤의 금액은 합계가 아닌 별도 필드다(`Field`).
  static let fieldBoundary =
    "(お預り|お預かり|預り|お釣|釣銭|おつり)|((원화\(whitespace)*)?환산|換算)|([/／|｜])|(?:\(totalKeyword))"
  /// 받은 돈·환산액 필드의 수명. 문구를 지나면 `open`, 그 필드의 금액을 읽으면 `read`다. `open` 동안 문구가 꾸미는 합계 낱말(`FieldName`)은
  /// 필드 이름의 일부이고, 그 밖의 합계 낱말은 필드를 끝낸다. 상자 경계는 필드를 끝내지 않는다.
  fileprivate enum Field { case none, open, read }
  /// 열린 필드의 이름을 이어 갈 수 있는 문구. 환산 문구는 모든 합계 낱말을(`원화 환산 결제금액`, `원화 환산 合計`, `換算支払額`), 받은 돈
  /// 문구는 일반 집계 낱말만(`お預り合計`) 꾸민다. 구분자(`お預り / 合計`) 뒤의 합계 낱말은 새 라벨이다. 원화 환산 이름을 합계
  /// 낱말로 이었는데(`titled`) 그 뒤 금액에 엔화 표시가 붙었으면 환산액이 아니므로 그 낱말은 새 라벨이었다(`LabelScan.find`,
  /// `원화 환산 결제금액 ¥1,500`). 대상 통화가 적히지 않은 환산(`換算 合計 ¥1,500`, `円換算合計 ¥1,500`)은 통화로 가르지 않는다.
  fileprivate struct FieldName {
    let conversion: Bool
    let toWon: Bool
    var titled = false
    func continued(by word: String) -> Bool {
      conversion || word.range(of: "^(?:\(aggregateKeyword))$", options: [.regularExpression, .caseInsensitive]) != nil
    }
  }
  /// 금액 토큰에 바로 붙은 통화 표시. 같은 줄의 환산 금액(`(원화 환산 ₩4,300)`)은 보지 않는다. 뒤의 円은 항상(`500円税込`), 원은 글자가
  /// 이어지지 않을 때만(`원화`의 원은 아니다), 뒤의 통화 코드는 토큰이 영숫자 코드 안이 아니고(`2480KRW`, `AB4938KRW`는 아니다) 코드 뒤에 금액이 오지 않을
  /// 때만(`4938 JPY 1,200`의 JPY는 1,200의 것이다) 이 토큰의 표시다.
  static let jpyBefore = "(?:[¥￥]|(?<![A-Za-z0-9])JPY)\(whitespace)*$"
  static let krwBefore = "(?:₩|(?<![A-Za-z0-9])KRW|(?<![A-Za-z])W)\(whitespace)*$"
  /// `₩`를 잘못 읽은 `W`. 번호 라벨을 지난 뒤에는 원 표시로 보지 않는다(`합계 승인번호 W1234`의 W1234는 승인 코드다, #141).
  static let bareWonBefore = "(?<![A-Za-z])W\(whitespace)*$"
  static let jpyAfter = "^\(whitespace)*円"
  static let krwAfter = "^\(whitespace)*원(?!\\p{L})"
  static let codeAfter = "^\(whitespace)*(JPY|KRW)(?![A-Za-z0-9])(?!\(whitespace)*[0-9])"
  static let gluedBefore = "[A-Za-z.,]$"
  static let sharedCode = "^\(whitespace)*(?:JPY|KRW)\(whitespace)*$"

  static func make(_ ocr: OCRResult) throws(ProcessingFailure) -> OCRProposal {
    guard !ocr.lines.isEmpty else { throw .unreadable }
    let rows = ProposalRows(ocr: ocr)
    let masks = SensitiveLines(ocr)
    guard let total = total(rows, masked: masks.ids) else { throw .missingTotal }
    let date = date(rows)
    let merchant = merchant(rows, masked: masks.ids)
    let currency = total.currency ?? currency(totalText: total.text, allTexts: ocr.lines.map(\.text))
    return OCRProposal(
      ocr: ocr,
      fields: ProposedFields(date: date, amountMinor: total.amount, currency: currency, merchant: merchant),
      suggestedMaskLineIDs: masks.ids.sorted(),
      needsMaskReview: masks.unmatchedLabel || masks.isTilted,
      needsTotalReview: total.needsReview || hasConflictingTotal(rows, masked: masks.ids, total: total) ? true : nil)
  }

  static let phoneLabel =
    "(?<![A-Za-z])(?i:TEL|TELEPHONE|PHONE)(?![A-Za-z])\\.?|電話(?:番号)?|전화(?:\(whitespace)*번호)?|연락처"
  static let phoneTail =
    "^(.*?\\S)\(whitespace)*(?:\(phoneLabel))\(whitespace)*[:：]?\(whitespace)*"
    + "(?:\(phone)|(?<![0-9])0[0-9]{9,10}(?![0-9]))\(whitespace)*$"
  static let standaloneLabel = "^(?:\(assignedName)|\(numberLabel))\(whitespace)*[:：.#\\-]*$"
  static let maskOnly = "^[0-9*＊●•× \\-‐–−]*\(mask)[0-9*＊●•× \\-‐–−]*$"
  static let bookingCode = "(?<![A-Za-z0-9])[A-Z]{1,4}[\\-‐–−][0-9]{5,}(?![0-9])"
  static let dateNoise = "[0-9:年月日년월일時分曜火水木金土월화수목금토일()（）\(whitespace)/.\\-]"

  /// 가게명: 민감 줄을 건너뛴 첫 줄. 번호 라벨에 바로 딸린 값·콜론 배정 값이 있는 줄(`承認番号 4938`, `承認番号：¥4,938`), 알려진 번호 라벨만 있는
  /// 줄(`예약번호`), 가림 표기만 있는 줄, 카드·전화·예약 코드 모양(`numberShapes`)이 든 줄, 예약번호 라벨 아래 값(`ProposalRows.booked`)은
  /// 건너뛴다. 라벨 뒤 수에 지점 표기가 이어지는 상호(`カード館 2号店`, `架空 MEMBER 2号店`)와 가게 정보 번호가 붙은 `架空商店 レジ番号 02`는
  /// 남는다. 완전한 전화 라벨과 전화번호로 끝나는 줄(`架空商店 TEL 03-1234-5678`, `架空商店電話0312345678`)과 같은 행 가림 상자에 이어진
  /// 카드 앞자리 상자(`架空商店 12345678 | ****-****`)는 앞의 상호만 쓴다. 민감 줄을 건너뛴 뒤 첫 줄이 날짜뿐이면 가게명을 비운다.
  /// 그렇게 고른 줄이 가림 후보면 번호 구간을 뺀 나머지에 이름이 있을 때만 가게명이다(`named`, #141). 예약·확인 코드(`BookingCodes`,
  /// #142)의 짝 라벨 상자는 건너뛰고, 코드 상자에 닿으면 가게명을 비운다.
  private static func merchant(_ rows: ProposalRows, masked: Set<Int>) -> String? {
    var skipped = false
    for line in rows.lines {
      let text = line.text.trimmingCharacters(in: .whitespaces)
      if let name = firstGroup(phoneTail, text)?.trimmingCharacters(in: .whitespaces),
        name.contains(where: \.isLetter), !sensitiveLine(name)
      {
        return name
      }
      let card = rows.maskNext(line, row: [line] + rows.observedRight(of: line)).flatMap { splitCard(text, $0) }
      if let card {
        let rest = (text as NSString).substring(to: card.location).trimmingCharacters(in: .whitespaces)
        if rest.contains(where: \.isLetter), !sensitiveLine(rest) { return rest }
      }
      if card != nil || sensitiveLine(text) || rows.booked.contains(line.id)
        || rows.bookingCodes.labels.contains(line.id)
      {
        skipped = true
        continue
      }
      if rows.bookingCodes.codes.contains(line.id) { return nil }
      if skipped, hasDate(text),
        text.replacingOccurrences(of: datePattern, with: "", options: .regularExpression)
          .replacingOccurrences(of: dateNoise, with: "", options: .regularExpression).isEmpty
      {
        return nil
      }
      if masked.contains(line.id), !named(text) { return nil }
      return text
    }
    return nil
  }

  /// 가림 후보 줄에서 번호 구간(숫자가 든 라틴 문자·숫자 낱말: `AB12CD`, `47382615`, `1234-****-5678`)을 뺀 나머지가 이름인지. 글자가
  /// 없거나 번호 라벨만 남으면(`승인번호`) 이름이 아니다. 가림이 함께 고른 상호(`Sample Member Cafe`, `架空 MEMBER 2号店`)는 이름이다.
  private static func named(_ text: String) -> Bool {
    let digit = { (c: Character) in ("0"..."9").contains(c) || ("０"..."９").contains(c) }
    let latin = { (c: Character) in
      ("A"..."Z").contains(c) || ("a"..."z").contains(c) || ("Ａ"..."Ｚ").contains(c) || ("ａ"..."ｚ").contains(c)
    }
    let rest = text.replacingOccurrences(of: "\(whitespace)+", with: " ", options: .regularExpression).split(
      separator: " "
    )
    .filter { word in !(word.contains(where: digit) && word.allSatisfy { !$0.isLetter || latin($0) }) }
    .joined(separator: " ")
    return rest.contains(where: \.isLetter) && !sensitiveLine(rest)
  }

  private static func sensitiveLine(_ text: String) -> Bool {
    let fields = fieldBreaks(text.replacingOccurrences(of: storeNumber, with: " ", options: .regularExpression))
    return labelledValue(fields) || !pricedAssignment(fields, raw: fields, label: pricedLabel).isEmpty
      || approvalField(fields)
      || contains(standaloneLabel, text) || contains(maskOnly, text) || !numberShapes(text).isEmpty
      || contains(bookingCode, text)
  }

  /// `text`에서 `cardShape`·`cardGroups`·`phone` 모양 범위. 통화 표시 바로 뒤에서 시작하거나 카드의 것이 아닌 묶음은 금액일 수 있어 다음
  /// 묶음부터 다시 찾는다.
  private static func numberShapes(_ text: String) -> [NSRange] {
    cardRanges(text) + shapes(text, cardGroups) + shapes(text, phone)
  }

  private static func cardRanges(_ text: String) -> [NSRange] { shapes(text, cardShape, owned: cardOwned) }

  private static func shapes(
    _ text: String, _ pattern: String, owned: (NSTextCheckingResult, NSString) -> Bool = { _, _ in true }
  ) -> [NSRange] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let units = text as NSString
    var found: [NSRange] = []
    var from = 0
    while from < units.length,
      let match = regex.firstMatch(
        in: text, options: .withTransparentBounds, range: NSRange(location: from, length: units.length - from))
    {
      let keep = !priced(text, match.range.location) && owned(match, units)
      if keep { found.append(match.range) }
      from = keep ? NSMaxRange(match.range) : match.range.location + 1
    }
    return found
  }

  private static func cardOwned(_ match: NSTextCheckingResult, _ units: NSString) -> Bool {
    func group(_ index: Int) -> String {
      match.range(at: index).location == NSNotFound ? "" : units.substring(with: match.range(at: index))
    }
    let last = group(3)
    let digits = group(1).filter { $0.isASCII && $0.isNumber }.count
    let hidden = group(2).filter { "*＊●•×".contains($0) }.count
    let length = digits + hidden + last.count
    if hidden < 4 { return false }
    return last.isEmpty ? digits >= 8 && length <= 19 : hidden + last.count < 13 && (13...19).contains(length)
  }

  /// `text` 끝의 숫자가 같은 행 바로 오른쪽 가림 상자 `next`와 이어져 한 카드 번호가 되면 `text` 안의 그 범위(`12345678 | ****-****`).
  private static func splitCard(_ text: String, _ next: String) -> NSRange? {
    let head = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    let headLength = (head as NSString).length
    let joined = head + " " + next.trimmingCharacters(in: .whitespaces)
    return cardRanges(joined).first { $0.location < headLength && NSMaxRange($0) > headLength }
      .map { NSRange(location: $0.location, length: headLength - $0.location) }
  }

  /// 번호 라벨마다 그 자리에서 읽은 값(`leadingRun`, 합계와 같은 값 범위: `AB-4938`, `AB|4938`)이 숫자를 품은 것. 숫자 없는
  /// 낱말(`MEMBER Cafe`)은 값이 아니고, 그 낱말이 다음 라벨이면(`承認番号 AUTH 4938`, `Sample Member TEL 0312345678受付`) 그 라벨
  /// 자리에서 다시 본다. 콜론 없이 값 바로 뒤에 지점 표기가 붙은 수(`MEMBER 2号店`, `架空承認番号 2호점`)는 상호의 일부이고, 콜론으로
  /// 배정된 값(`承認番号：4938号店`, `승인번호: 4938 지점: 2`)은 뒤 문구와 상관없이 번호다. 이름이 번호 필드를 뜻하지 않는 낱말
  /// 라벨(`wordLabel`, `MEMBER`)은 콜론 배정, 줄 끝이나 `｜`로 앞뒤가 닫힌 필드(`MEMBER AB-4938`, `MEMBER 12345678 | STATUS: ACTIVE`),
  /// 번호 표시 값일 때만 값을 가진다. 필드 처음에 선 라벨의 번호 표시 값은 모양과 상관없이 번호다(`MEMBER #12345678AB ACTIVE`,
  /// `MEMBER #221B STATUS: ACTIVE`). 이름 안 라벨의 번호 표시 값은 필드 끝에 서고 주소·층 표기(`addressNumber`, `#2F`, `#２F`, `#B1`,
  /// `#221B`)가 아닐 때만 번호다(`Sample Member #12345678`은 번호, `Sample Member #221B Market Street`는 상호). 전화 라벨 값도
  /// 주소·층 표기면 전화번호가 아니다(`Sample Cafe|Phone: 2F`). 전화번호 길이의 숫자열(`phoneDigits`)에 OCR 글자가 한두 개 붙은 값은
  /// 주소가 아니다(`TEL: O312345678`, `TEL: 0312345678O`). `Sample Member 12345678`과 `Sample Member Cafe5-Phone 2nd Street`의
  /// 수도 상호 낱말이다.
  private static func labelledValue(_ text: String) -> Bool {
    let units = text as NSString
    let labels =
      (try? NSRegularExpression(pattern: freeLabel))?
      .matches(in: text, range: NSRange(location: 0, length: units.length)) ?? []
    return labels.contains { label in
      let rest = units.substring(from: NSMaxRange(label.range))
      let restUnits = rest as NSString
      guard
        let run = (try? NSRegularExpression(pattern: leadingRun))?
          .firstMatch(in: rest, range: NSRange(location: 0, length: restUnits.length))?.range(at: 1)
      else { return false }
      let gap = restUnits.substring(to: run.location)
      let after = restUnits.substring(from: NSMaxRange(run))
      let assigned = gap.contains(where: { ":：".contains($0) })
      let value = restUnits.substring(with: run)
      let starts = contains(fieldStart, units.substring(to: label.range.location))
      let ends = contains(fieldEnd, after)
      let address = contains(addressNumber, value)
      let marked = contains(numberMark, gap) && (starts || (ends && !address))
      let name = units.substring(with: label.range)
      let owned = !contains(branchAfter, after) && (!contains(wordLabel, name) || marked || (starts && ends))
      let fits = !(address && contains(phoneWord, name) && !contains(phoneDigits, value))
      return contains(digit, value) && fits && (assigned || owned)
    }
  }

  static let wordLabel = "^(?i:MEMBER)$"
  static let numberMark = "[#＃№]"
  static let phoneWord = "^(?:\(phoneLabel))$"
  static let phoneDigits = "[0-9０-９]{9,}"
  /// 주소·층 표기: 숫자 앞뒤에 영문 한두 자가 붙은 값(`2F`, `２F`, `B1`, `221B`, `2nd`).
  static let addressNumber = "^(?:[0-9０-９]+[A-Za-z]{1,2}|[A-Za-z]{1,2}[0-9０-９]+)$"
  static let fieldStart = "^(?:.*[|｜])?\(whitespace)*$"
  static let fieldEnd = "^\(whitespace)*(?:[|｜].*)?$"

  /// 원문 토큰 밖에 선 번호 라벨. 글자·숫자 뒤에 값 구분자로 이어진 자리(`I-Phone`, `Cafe-Phone: 2F`)는 앞 낱말의 일부다(`fieldBreaks`).
  static let freeLabel = "(?<![\\p{L}\\p{N}][\\-‐–−|_])(?:\(numberLabel))"

  /// 필드 경계를 `｜`로 정한다. 파이프 뒤에서 다음 필드가 명시적으로 시작하면(콜론 붙은 라벨 `|AUTH: 4938`, `|STATUS: ACTIVE`, 값으로
  /// 닫힌 번호 필드 `|MEMBER 12345678｜`) 그 파이프는 값 구분자가 아니라 필드 구분자다. 공백·전각 파이프와 같은 구조로 본다. 값 안의
  /// 파이프(`AB|4938`)는 그대로다. 하이픈·밑줄 뒤 라벨은 자기 콜론이 있고, 앞 토큰이 번호 라벨이거나(`承認番号-AUTH: 4938`) 전화 라벨
  /// 값이 전화번호 모양일 때만 경계다. 콜론만으로는 경계가 아니다(`Sample I-Phone: 2F`).
  static let pipeField = "\\|(?=\(whitespace)*\\p{L}(?:\\p{L}|\(whitespace))*[:：])"
  static let pipeNumberField = "\\|(?=\(whitespace)*(?:\(numberLabel))\(numberGap)\(numberRun)\(whitespace)*(?:$|｜))"
  static let joinedLabel = "(?<=[\\p{L}\\p{N}])[\\-‐–−|_](?=(?:\(numberLabel))\(whitespace)*[:：])"
  static let labelBefore = "(?:\(numberLabel))\(whitespace)*$"
  static let phoneField =
    "^(?:\(phoneLabel))\(whitespace)*[:：]\(whitespace)*(?:\(phone)|(?<![0-9])0[0-9]{9,10}(?![0-9]))"

  private static func fieldBreaks(_ text: String) -> String {
    let piped = [pipeField, pipeNumberField].reduce(text) { line, pattern in
      line.replacingOccurrences(of: pattern, with: "｜", options: .regularExpression)
    }
    let result = NSMutableString(string: piped)
    let joiners =
      (try? NSRegularExpression(pattern: joinedLabel))?
      .matches(in: piped, range: NSRange(location: 0, length: result.length)) ?? []
    let units = piped as NSString
    for joiner in joiners {
      let at = joiner.range.location
      if contains(labelBefore, units.substring(to: at)) || contains(phoneField, units.substring(from: at + 1)) {
        result.replaceCharacters(in: joiner.range, with: "｜")
      }
    }
    return result as String
  }

  /// 가게명에서 통화 표시 값을 직접 소유하는 라벨. 완전한 번호 라벨은 콜론이 없어도(`承認番号 ¥4,938`), 그 밖의 번호 라벨은 콜론으로
  /// 배정할 때만(`承認：¥4,938`, `AUTH CODE: ¥4,938`) 본다. 구분자(`/`, `(`) 뒤 독립 가격과 콜론 없는 낱말 라벨 뒤 가격(`Sample Member
  /// ¥1,200`)은 아니다.
  static let pricedLabel =
    "(?:(?:\(assignedName))\(whitespace)*[:：]?|\(freeLabel)\(whitespace)*[:：])\(whitespace)*$"
  static let pricedOwner = "\(pricedLabel)|\(mask)\(whitespace)*$"
  static let pricedOwnerOrStart = "\(pricedOwner)|^\(whitespace)*$"

  /// 줄 전체가 승인 필드인 것: 짧은 승인 라벨, 통화 표시 값(뒤 통화 단위 포함: `承認 JPY 4,938円`), 승인 상태(괄호, 끝 문장부호, 콜론으로
  /// 명시한 상태 필드 포함: `承認 ¥4,938 承認済。`, `承認 ¥4,938 状態: 承認済`, `承認 ¥4,938 | 状態: 承認済`)만 있다. 상태 필드 앞
  /// 구분자는 공백·`｜`·`/` 모두 같은 필드 경계다.
  static let approved = "承認済み?|승인\(whitespace)*완료|(?i:APPROVED)"
  static let approvalLead = "^\(whitespace)*(?:承認|승인)\(whitespace)*[:：]?\(whitespace)*$"
  static let approvalTail =
    "^\(whitespace)*(?:円|원(?!\\p{L})|(?:JPY|KRW)(?![A-Za-z0-9]))?\(whitespace)*"
    + "(?:(?:[|｜/／]\(whitespace)*)?(?:状態|상태|(?i:STATUS))\(whitespace)*[:：]\(whitespace)*)?"
    + "(?:\(approved)|[(（]\(whitespace)*(?:\(approved))\(whitespace)*[)）])?\(whitespace)*[。．.|｜/／]?\(whitespace)*$"

  private static func approvalField(_ text: String) -> Bool {
    let units = text as NSString
    return pricedAssignment(text, raw: text, label: approvalLead).contains {
      contains(approvalTail, units.substring(from: NSMaxRange($0)))
    }
  }

  /// 같은 원문 `raw`에서 `label`에 바로 붙은 통화 표시 값. 합계는 콜론 배정(`承認番号：¥4,938`, `승인번호: KRW4938`)만, 가게명은 콜론 없는
  /// 완전한 번호 라벨 뒤 값(`承認番号 ¥4,938`)과 다른 번호 라벨의 콜론 배정(`pricedLabel`, `承認：¥4,938`)도 본다. 통화 표시는 합계와 같은 접두 판정으로 찾는다.
  private static func pricedAssignment(_ text: String, raw: String, label: String = assignedLabel) -> [NSRange] {
    let units = text as NSString
    let tokens =
      (try? NSRegularExpression(pattern: amountToken))?
      .matches(in: text, range: NSRange(location: 0, length: units.length)) ?? []
    return tokens.compactMap { token in
      let value = token.range(at: 1)
      let before = units.substring(to: value.location)
      guard
        let mark = firstRange(jpyBefore, before) ?? firstRange(krwBefore, before),
        let found = firstRange(label, (before as NSString).substring(to: mark.location)),
        raw.contains(
          units.substring(with: NSRange(location: found.location, length: NSMaxRange(value) - found.location)))
      else { return nil }
      return value
    }
  }

  private static func priced(_ text: String, _ start: Int) -> Bool {
    let before = (text as NSString).substring(to: start)
    return contains(jpyBefore, before) || contains(krwBefore, before)
  }

  /// 결제일 라벨(결제일·결제일시·결제 일자, 라벨 끝을 확인해 `결제 일정`은 아니다). 숙소 화면의 체크인처럼 앞에 나오는 다른 날짜보다 우선한다.
  static let paymentDateLabel = "결제\(whitespace)*(?:일시|일자|일)(?![가-힣])"

  /// 지출 날짜: 결제일 라벨 줄의 날짜, 없으면 그 줄과 같은 행 오른쪽 상자의 날짜(가까운 순), 결제일 라벨이 없거나 날짜를 못 찾으면
  /// 위에서부터 첫 날짜. 이 모두에서 날짜를 찾지 못했을 때만 라벨 바로 뒤의 두 자리 연도를 읽는다(`shortYearDate`).
  private static func date(_ rows: ProposalRows) -> String? {
    let labels = rows.lines.filter { matches(paymentDateLabel, $0.text) }
    for line in labels {
      if let date = isoDate(line.text) { return date }
      let row = rows.observedRight(of: line).sorted { $0.x < $1.x }
      if let date = row.lazy.compactMap({ isoDate($0.text) }).first { return date }
    }
    return rows.correctedValue(labels) { isoDate($1.text) }
      ?? rows.lines.lazy.compactMap { isoDate($0.text) }.first
      ?? shortYearDate(rows)
  }

  /// 카드 전표의 `ご利用日`과 결제일 라벨.
  private static let slipDateLabel = "ご利用日|\(paymentDateLabel)"

  /// `slipDateLabel` 자리마다 라벨 뒤 글자. 라벨 구간(직전 숫자·구분 기호 `·|/、,;` 또는 줄 시작 뒤부터 라벨까지)에 다른 날을 뜻하는
  /// 낱말이 있으면(`다음 정기 결제일`, `원결제일자`, `次回ご利用日`, `12,000원 결제일`) 건너뛴다.
  private static func standaloneLabels(_ raw: String) -> [String] {
    guard let label = try? NSRegularExpression(pattern: slipDateLabel) else { return [] }
    let text = raw as NSString
    return label.matches(in: raw, range: NSRange(location: 0, length: text.length)).compactMap { found in
      let segment = firstGroup(labelSegment, text.substring(to: found.range.location)) ?? ""
      return contains(otherDay, segment) ? nil : text.substring(from: found.range.upperBound)
    }
  }

  private static let segmentBreak = "·・|｜/／、,，;；"
  private static let labelSegment = "(?:^|[0-9\(segmentBreak)])([^0-9\(segmentBreak)]*)$"

  /// 미래·과거·정기 거래를 뜻하는 낱말(`원`은 `원 결제일`과 금액 단위 둘 다라 막는다). 이 낱말이 꾸미는 결제일은 이 지출의 날짜가 아니다.
  private static let otherDay = "다음|차기|익월|예정|정기|자동|최근|이전|지난|원|次回|前回|予定|定期|翌月"

  /// 라벨과 값 사이: 공백·콜론·여는 괄호·`/`와 영문 병기 `DATE`. 다른 낱말·번호(`-- 伝票番号`, `の変更期限`)가 끼면 라벨의 값이
  /// 아니다.
  private static let labelGap = "(?:\(whitespace)|[:：(（/／])*(?:DATE(?:\(whitespace)|[:：.])*)?"
  private static let labelOnly = "^\(labelGap)$"

  /// 맨 앞의 두 자리 연도 날짜. 일 뒤에 숫자나 `-숫자`(`26/11/1507`, `26/11/15-0713`)가 이어지면 날짜가 아니다. 시각은
  /// `joinDigits`가 띄어 둔다.
  private static let shortYear =
    "^\(labelGap)([0-9]{2})\(whitespace)*[-/.年년]\(whitespace)*([0-9]{1,2})\(whitespace)*[-/.月월]\(whitespace)*([0-9]{1,2})"
    + "(?![0-9])(?!\(whitespace)*[-‐–−][0-9])"

  /// 두 자리 연도(20YY)는 독립된 `ご利用日`·결제일 라벨 바로 뒤에서만 읽는다. 라벨 줄에 라벨만 있으면 같은 행 오른쪽 상자(가까운 순),
  /// 그다음 라벨 상자와 세로로 겹치는 오른쪽 상자(값이 반 줄 낮게 찍힌 카드 전표)를 보되, 따로 읽힌 `DATE` 같은 상자만 건너뛰고 처음 만난
  /// 다른 상자에서 멈춘다(`伝票番号` 상자 너머의 번호는 이 라벨의 값이 아니다).
  private static func shortYearDate(_ rows: ProposalRows) -> String? {
    for line in rows.lines {
      for rest in standaloneLabels(line.text) {
        if let date = shortYearDate(rest) { return date }
        guard contains(labelOnly, rest) else { continue }
        let row = rows.observedRight(of: line).sorted { $0.x < $1.x }
        let ids = Set(row.map(\.id))
        let beside = row + rows.staggeredRight(of: line).filter { !ids.contains($0.id) }
        if let next = beside.first(where: { !contains(labelOnly, $0.text) }), let date = shortYearDate(next.text) {
          return date
        }
      }
    }
    return nil
  }

  private static func shortYearDate(_ raw: String) -> String? {
    guard let parts = dateParts(shortYear, joinDigits(raw)).first else { return nil }
    return calendarDate(2000 + parts.0, parts.1, parts.2)
  }

  /// 실제 OCR 잡음(ML Kit에서 관찰): "2026-1 1-07" → 숫자 사이 공백을 붙인다. 시각(`2:55`, `2 :55`, `20時`, `2시55분`) 앞 공백은
  /// 날짜와 시각의 경계라 남긴다.
  private static let digitGap = "(?<=[0-9])\(whitespace)+(?=[0-9])(?![0-9]{1,2}\(whitespace)*[:：時시])"

  private static func joinDigits(_ text: String) -> String {
    text.replacingOccurrences(of: digitGap, with: "", options: .regularExpression)
  }

  private static func dateParts(_ pattern: String, _ text: String) -> [(Int, Int, Int)] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let units = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: units.length)).compactMap { m in
      let parts = (1...3).compactMap { Int(units.substring(with: m.range(at: $0))) }
      return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
    }
  }

  /// 줄의 첫 날짜. 달력에 없는 날(2월 30일)이면 날짜가 없다.
  static func isoDate(_ raw: String) -> String? {
    dateParts(datePattern, joinDigits(raw)).first.flatMap { calendarDate($0.0, $0.1, $0.2) }
  }

  /// 줄의 첫 날짜가 날짜 꼴(월 1~12, 일 1~31)인지. 합계·가게명·품목에서 날짜 상자를 건너뛸 때 쓴다. 달력에 없는 날의 오독(`2026.11.31`)도
  /// 날짜 상자다.
  static func hasDate(_ raw: String) -> Bool {
    dateParts(datePattern, joinDigits(raw)).first.map { (1...12).contains($0.1) && (1...31).contains($0.2) } ?? false
  }

  private static func calendarDate(_ year: Int, _ month: Int, _ day: Int) -> String? {
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard (1...12).contains(month), (1...days[month - 1]).contains(day) else { return nil }
    return String(format: "%04d-%02d-%02d", year, month, day)
  }

  /// 합계 금액, 통화 보완용 원문(금액을 읽은 상자와 그 앞에서 지운 같은 행 세액 문구), 금액 토큰에 붙은 통화 표시, 금액으로 읽은 글자
  /// (`token`, 쉼표 뒤 세 자리를 이어 붙였으면 ASCII로 바꾼 이은 글자).
  private struct Total {
    let amount: Int
    let text: String
    let currency: String?
    let token: String
    var needsReview = false
  }

  // 보정으로 추가하는 후보는 금액 한 상자다. 날짜나 다른 라벨에서 숫자만 떼지 않는다.
  /// 통화 표시·쉼표 묶음 없는 다섯 자리 이상 수만 든 상자.
  private static let idNumberBox = "^\(whitespace)*[0-9]{5,}\(whitespace)*$"
  private static let numberFragmentBox = "^\(whitespace)*[0-9０-９]{1,4}\(whitespace)*$"

  /// 합계 라벨 행의 `other`가 금액이 아닌 번호인지(#141). 같은 행에 값 없는 번호 라벨 상자가 있으면(`합계 | 47382615 | 승인번호`) 번호 모양
  /// 상자(`idNumberBox`)는 그 라벨의 값이고, 카드 길이(13자리 이상) 수만 든 상자는 라벨 없이도 번호다. 두 앱의 가림 모양이 아니라 글자로
  /// 정해 두 앱이 같게 판정한다(`합계 | 카드 | 26510`의 26510은 금액이다).
  private static func numberBox(_ other: OCRLine, row: [OCRLine]) -> Bool {
    guard contains(idNumberBox, other.text) else { return false }
    let digit = { (c: Character) in ("0"..."9").contains(c) }
    return other.text.count(where: digit) >= 13
      || row.contains { $0.id != other.id && contains(numberLabel, $0.text) && !$0.text.contains(where: digit) }
  }

  private static let amountBox = #"^(?:[¥￥₩W\\]|JPY|KRW)?\s*[0-9][0-9,，.]*\s*(?:円|원|JPY|KRW)?$"#
  /// 단독 `金額` 경로의 보정 금액 상자. 앞뒤 공백까지 `whitespace`로 두 앱이 같게 세고, 쉼표로 끝나는 조각(`¥4,`)은 받지 않는다.
  private static let amountWordBox =
    "^\(whitespace)*(?:[¥￥₩W\\\\]|JPY|KRW)?\(whitespace)*[0-9](?:[0-9,，.]*[0-9])?\(whitespace)*(?:円|원|JPY|KRW)?\(whitespace)*$"
  /// 단독 `金額` 경로에서 금액으로 읽지 않는 날짜 꼴(`2026/11/08`).
  private static let dateShape =
    "[0-9]{4}\(whitespace)*[-/.年년]\(whitespace)*[0-9]{1,2}\(whitespace)*[-/.月월]\(whitespace)*[0-9]{1,2}"
  private static let firstChar = "^\(whitespace)*+(.)"

  /// 합계 낱말 뒤 금액, 없으면 같은 행 오른쪽 상자의 금액, 없으면 보정 행의 금액 상자. 라벨 줄과 오른쪽 상자 모두 세금·점수 문구를 지우고
  /// 읽는다. 라벨마다 점수·번호를 건너뛴 뒤로는 통화 표시가 붙은 금액만 받는다(`LabelScan`). 번호인지 가격인지 모호한 값은 모든 합계
  /// 라벨과 보정에서 금액을 찾지 못했을 때만 쓴다(첫 라벨의 것). 앞 라벨의 같은 행에서 받은 돈·환산액 필드 이름으로 읽은 상자
  /// (`원화 환산 | 합계 ₩4,300`의 오른쪽)는 따로 합계 라벨로 보지 않는다. 이 모두에서 금액을 찾지 못했을 때만 단독 `金額`(`amountLabel`)을
  /// 라벨로 같은 순서를 밟는다. `金額` 경로는 오른쪽 상자를 좌표 순서로 읽고, 번호에 속하는 상자와 글자 구간을 각각
  /// `ProposalRows.amountWordNumberBox`와 `LabelScan`에서 건너뛴다. 합계 낱말로 찾은 금액의 쉼표 형식이 어긋났으면 `金額` 금액이
  /// 그 근거(`sameGroups`)를 갖출 때만 그것으로 바꾼다. 번호 상자(`numberBox`)는 어느 경로에서도
  /// 금액으로 읽지 않는다(#141).
  private static func total(_ rows: ProposalRows, masked: Set<Int>) -> Total? {
    guard let main = total(rows, keyword: totalKeyword, masked: masked, strict: false) else {
      return total(rows, keyword: amountLabel, masked: masked, strict: true) ?? captureTotal(rows)
    }
    guard whole(commaGroups, main.token), !whole(grouped, main.token),
      let word = total(rows, keyword: amountLabel, masked: masked, strict: true), sameGroups(main, word)
    else { return main }
    return word
  }

  private static let reviewTotalLabel = "^\(whitespace)*(合計(?:金額)?|합계)"
  private static let reviewDiscountSection = "\(captureSection)|割引|値引|クーポン"

  private static func hasConflictingTotal(_ rows: ProposalRows, masked: Set<Int>, total: Total) -> Bool {
    guard let currency = total.currency, let label = firstGroup(reviewTotalLabel, total.text) else { return false }
    let prefix = "^\(whitespace)*\(label)"

    func amount(_ text: String) -> Total? {
      guard let match = firstRange(prefix, text) else { return nil }
      return captureAmount((text as NSString).substring(from: NSMaxRange(match)))
    }

    func independent(_ line: OCRLine) -> Bool {
      guard !masked.contains(line.id), !rows.blocks(line) else { return false }
      let row = rows.captureRow(of: line)
      guard row.count == 1 else { return false }
      let above = rows.rowsAbove(row) { up in up.contains { contains(negativeAmount, $0.text) } }
      return !above.contains { up in up.contains { contains(reviewDiscountSection, $0.text) } }
    }

    guard let selected = amount(total.text), selected.currency == currency, selected.amount == total.amount
    else { return false }
    let conflicting = rows.lines.contains { line in
      guard let other = amount(line.text), other.currency == currency, other.amount != total.amount
      else { return false }
      return independent(line)
    }
    return conflicting && rows.lines.contains { $0.text == total.text && independent($0) }
  }

  /// 결제 캡처 합계. 라벨마다 후보를 하나 읽고(`captureCandidate`) 후보 금액이 모두 같을 때만 쓴다. 금액이 서로 다르면(할인 전 소계와 결제
  /// 금액처럼) 어느 것이 합계인지 근거가 없어 비운다. 같은 금액이면 관측 좌표 후보, 그다음 통화 표시가 붙은 후보다.
  private static func captureTotal(_ rows: ProposalRows) -> Total? {
    let found = rows.lines.compactMap { captureCandidate(rows, $0) }
    guard Set(found.map(\.amount)).count == 1 else { return nil }
    let rank = { (total: Total) in (total.needsReview ? 2 : 0) + (total.currency == nil ? 1 : 0) }
    return found.enumerated().min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?.element
  }

  /// 한 결제 캡처 라벨의 금액. 라벨 뒤 나머지, 라벨만 있으면 같은 행 바로 오른쪽 상자 하나를 `captureAmount`로 읽고, 관측 좌표에서 못 찾으면
  /// 보정 행의 금액 상자를 확인 안내와 함께 쓴다. 다음이면 후보가 아니다. 같은 행(관측·보정) 왼쪽에 라벨 높이 안으로 붙은, 글자가 든 상자가
  /// 있다(독립 라벨이 아니다. 두 칼럼 표의 왼쪽 항목처럼 떨어진 상자는 아니다).
  /// 같은 행이나 라벨부터 값까지 가로로 겹치는 바로 위·아래 줄에 `captureBlock` 문구, 카드·전화·예약 코드 모양, 예약번호 값 상자가 있다. 바로
  /// 아래 줄이 `captureFollow`로 시작한다. 라벨 위로 이어지는 구역(`ProposalRows.rowsAbove`, 음수 금액 할인 항목 줄을 지나 올라간다)에
  /// `captureSection` 낱말이 있다(구역 제목이 왼쪽에 있고 라벨이 오른쪽에 있어도 같다). 값 뒤 같은 행 상자가 `captureSuffix`로 시작한다.
  /// 가림 후보는 앱마다 달라 판단에 쓰지 않는다.
  private static func captureCandidate(_ rows: ProposalRows, _ line: OCRLine) -> Total? {
    let text = line.text as NSString
    let label = text.range(of: captureLabel, options: .regularExpression)
    guard label.location != NSNotFound else { return nil }
    let row = rows.captureRow(of: line)
    if row.contains(where: { rows.attachedLeft(line, $0) && contains("\\p{L}", $0.text) }) { return nil }
    let rest = text.substring(from: NSMaxRange(label))
    let labelOnly = contains(captureLabelOnly, rest)
    let right = labelOnly ? rows.observedRight(of: line).min { $0.x < $1.x } : nil
    let end = max(line.x + line.width, right.map { $0.x + $0.width } ?? 0)
    let above = rows.adjacent(to: line, row: row, end: end, above: true)
    let below = rows.adjacent(to: line, row: row, end: end, above: false)
    let follows = below.contains(where: { contains(captureFollow, $0.text) })
    let section = rows.rowsAbove(row) { up in up.contains(where: { contains(negativeAmount, $0.text) }) }.joined()
    let after = row.filter { $0.x > line.x && $0.id != line.id && $0.id != right?.id && $0.x + $0.width > end }
    if follows || (row + above + below).contains(where: rows.blocks)
      || section.contains(where: { contains(captureSection, $0.text) })
      || after.contains(where: { contains(captureSuffix, $0.text) })
    {
      return nil
    }
    guard labelOnly else { return captureAmount(rest) }
    if let right, !rows.booked.contains(right.id), let found = captureAmount(right.text) { return found }
    return rows.correctedValue([line]) { _, other in
      guard !rows.booked.contains(other.id), !hasDate(other.text), var found = captureAmount(other.text)
      else { return nil }
      found.needsReview = true
      return found
    }
  }

  private static func captureAmount(_ text: String) -> Total? {
    let units = text as NSString
    guard
      let m = (try? NSRegularExpression(pattern: captureAmount))?
        .firstMatch(in: text, range: NSRange(location: 0, length: units.length))
    else { return nil }
    let group = { (index: Int) -> String? in
      m.range(at: index).location == NSNotFound ? nil : units.substring(with: m.range(at: index))
    }
    let codes = [group(3), group(7)].compactMap { $0 }
    let jpy = group(1) != nil || group(5) != nil || codes.contains("JPY")
    let krw = group(2) != nil || group(6) != nil || codes.contains("KRW")
    let digits = group(4)!
    if (jpy && krw) || (!jpy && !krw && !whole(grouped, digits)) { return nil }
    let plain = digits.filter { ("0"..."9").contains($0) }
    guard plain.count <= 9, plain.contains(where: { $0 != "0" }), let amount = Int(plain) else { return nil }
    return Total(amount: amount, text: text, currency: jpy ? "JPY" : krw ? "KRW" : nil, token: digits)
  }

  /// 쉼표로 나뉜 금액(`commaGroups`)과 그중 쉼표 뒤 묶음이 모두 세 자리인 것(`grouped`). 둘째가 아닌 첫째(`4,8080`, `1,2345`)는 쉼표 자리를
  /// 잘못 읽었을 수 있지만 그것만으로 버리지 않는다(`sameGroups`).
  private static let commaGroups = "^[0-9]{1,3}(?:[,，][0-9]+)+$"
  private static let grouped = "^[0-9]{1,3}(?:[,，][0-9]{3})+$"

  /// 쉼표 형식이 어긋난 합계(`合計金額 ¥4,8080`)를 단독 `金額`의 금액(`¥4,000`)으로 바꿀 근거. `金額` 쪽이 바른 천 단위 금액이고, 첫 쉼표 앞
  /// 숫자와 쉼표 수, 통화 표시가 같다. 앞자리가 다르면(`合計 ¥1,2345`와 `金額 ¥2,000`) 바꾸지 않는다. 통화 표시가 없는 합계는 통화를
  /// 사진 전체에서 추론하므로 바꾸지 않는다.
  private static func sameGroups(_ main: Total, _ word: Total) -> Bool {
    let commas: Set<Character> = [",", "，"]
    let lead = { (token: String) in token.prefix { !commas.contains($0) } }
    return whole(grouped, word.token) && main.currency != nil && word.currency == main.currency
      && lead(main.token) == lead(word.token)
      && main.token.count(where: commas.contains) == word.token.count(where: commas.contains)
  }

  /// 대소문자를 가리는 정규식 일치(`matches`는 대소문자를 가리지 않는다).
  private static func whole(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }

  /// 쉼표 뒤에서 갈라진 금액을 이은 글자(ASCII 숫자)와 그 뒤 글자.
  private struct Joined {
    let value: String
    let after: String
  }

  /// 쉼표로 끝나는 바른 천 단위 앞부분(`4,`, `12,345,`).
  private static let groupedHead = "^[0-9]{1,3}(?:[,，][0-9]{3})*[,，]$"
  /// 이어 붙일 세 자리. 숫자는 ASCII와 전각만 센다(두 앱 같은 명시 집합). 같은 상자에서는 뒤에 숫자·쉼표·마침표·점수·하이픈이 이어지지 않고
  /// (공백을 사이에 두어도) 통화 단위(円·원·JPY·KRW)가 아닌 글자가 오지 않아야 하고(`¥4, 8081`, `¥1, 234, 567`, `4, 111-1111`, `₩12,000, 300개`,
  /// `₩12,000, 300 개`는 아니다),
  /// 다음 상자는 세 자리와 円·원만 있어야 한다.
  private static let tailDigits =
    "^\(whitespace)*([0-9０-９]{3})(?!\(whitespace)*[0-9０-９,，.点\\-‐–−])(?!\(whitespace)*(?!円|원|JPY|KRW)\\p{L})"
  private static let tailBox = "^\(whitespace)*([0-9０-９]{3})\(whitespace)*(?:円|원)?\(whitespace)*$"
  private static let blank = "^\(whitespace)*$"

  /// 쉼표 뒤 공백·전각 숫자로 갈라진 금액(`¥4, 808`, `¥4, ８０８`, 상자가 나뉜 `¥4,` | `808`)을 하나로 잇는다. 쉼표로 끝나는 `value`가 바른 천 단위
  /// 앞부분이고 쉼표 뒤가 정확히 세 자리일 때만 잇는다. 같은 상자에 이을 것이 없을 때만 이어 붙일 수 있는 바로 오른쪽 상자 `tail`
  /// (`ProposalRows.tail`)을 본다.
  private static func joined(_ value: String, after: String, tail following: String?) -> Joined? {
    guard whole(groupedHead, value) else { return nil }
    let tail = { (pattern: String, text: String) -> Joined? in
      let units = text as NSString
      guard
        let match = (try? NSRegularExpression(pattern: pattern))?
          .firstMatch(in: text, range: NSRange(location: 0, length: units.length))
      else { return nil }
      let digits = units.substring(with: match.range(at: 1))
      return Joined(value: value + ascii(digits), after: units.substring(from: NSMaxRange(match.range(at: 1))))
    }
    if let found = tail(tailDigits, after) { return found }
    guard let following, whole(blank, after) else { return nil }
    return tail(tailBox, following)
  }

  private static func ascii(_ digits: String) -> String {
    let scalars = digits.unicodeScalars.map { scalar in
      (0xFF10...0xFF19).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xFF10 + 0x30)! : scalar
    }
    return String(String.UnicodeScalarView(scalars))
  }

  private static func total(_ rows: ProposalRows, keyword: String, masked: Set<Int>, strict: Bool) -> Total? {
    let labels = rows.lines.filter { matches(keyword, withoutTax($0.text)) && !matches(subtotalKeyword, $0.text) }
    var guarded: Set<Int> = []
    var open: Set<Int> = []
    var fieldNames: Set<Int> = []
    var halted: Set<Int> = []
    var fallback: Total?

    func blocksTail(_ line: OCRLine) -> Bool {
      strict ? rows.amountWordNumberBox(line) : masked.contains(line.id)
    }
    for line in labels where !fieldNames.contains(line.id) {
      var scan = LabelScan(strict: strict)
      let observed = rows.observedRight(of: line)
      let right = strict ? observed.sorted { $0.x < $1.x } : observed
      let row = [line] + right
      if let found = scan.find(
        line.text, after: keyword, maskNext: rows.maskNext(line, row: row), following: rows.next(line, row: row)?.text,
        tail: rows.tail(line, row: row, blocked: blocksTail))
      {
        return found
      }
      for other in right where !rows.booked.contains(other.id) {
        if scan.halted { break }
        if (strict && rows.amountWordNumberBox(other)) || numberBox(other, row: row) {
          scan.guarded = true
          scan.codeOpen = false
          continue
        }
        if let found = scan.find(
          other.text, beside: rows.beside(other, row: row, strict: strict), maskNext: rows.maskNext(other, row: row),
          following: rows.next(other, row: row)?.text, tail: rows.tail(other, row: row, blocked: blocksTail))
        {
          return found
        }
        if scan.namedField { fieldNames.insert(other.id) }
      }
      if scan.halted { halted.insert(line.id) }
      if fallback == nil, !scan.assignedFallback { fallback = scan.fallback }
      if scan.guarded { guarded.insert(line.id) }
      if scan.codeOpen { open.insert(line.id) }
    }
    return rows.correctedValue(labels.filter { !fieldNames.contains($0.id) && !halted.contains($0.id) }) {
      label, other in
      let box =
        strict
        ? matches(amountWordBox, other.text)
        : matches(amountBox, other.text.trimmingCharacters(in: .whitespacesAndNewlines))
      guard box, !hasDate(other.text), !rows.booked.contains(other.id), !(strict && rows.amountWordNumberBox(other)),
        !numberBox(other, row: [label] + rows.observedRight(of: label))
      else { return nil }
      let beside = strict ? rows.beside(other, row: rows.captureRow(of: other), strict: true) : Beside.none
      var scan = LabelScan(guarded: guarded.contains(label.id), codeOpen: open.contains(label.id), strict: strict)
      var found = scan.find(other.text, beside: beside)
      found?.needsReview = true
      return found
    } ?? fallback
  }

  /// 한 합계 라벨의 후보를 왼쪽부터(라벨 줄, 같은 행 오른쪽 상자 순) 읽는다. 점수·번호 라벨·가림 기호를 지나면 그 라벨 안에서는 통화
  /// 표시가 붙은 금액만 받는다. 앞에서 지운 같은 행의 세액 문구는 통화 보완용 원문에 함께 넣는다(`합계 | (内消費税 ¥100) | 1,200`은 한 줄과
  /// 같다).
  /// 번호 라벨에 딸린 번호는 건너뛴다. 번호인지 가격인지 모호한 값은 `fallback`에 둔다. 그 뒤 통화 표시가 붙은 다른 금액이 모호한 값을
  /// 밀어내지만, 받은 돈·환산액 필드(`Field`)의 금액은 밀어내지 않는다.
  /// `strict`(단독 `金額` 경로)이면 날짜 꼴과 카드번호 꼴은 번호처럼 건너뛰고, 통화 표시 없는 10자리 이상 수(카드·전화 길이)는 받지 않으며, 쉼표 뒤
  /// 공백으로 갈라진 금액을 이어 붙이지 못하면(`¥4, 8081`, 다음 상자가 `8080`인 `¥4,`) 이 라벨을 더 읽지 않는다(`halted`). 두 경로 모두 쉼표 뒤가
  /// 정확히 세 자리면 잇는다(`joined`).
  private struct LabelScan {
    var guarded = false
    /// 번호 라벨을 지났고 그 번호 토큰을 아직 읽지 않았는지. 이 동안만 `W`를 원 표시로 보지 않는다(`합계 승인번호 W1234`). 번호를 읽고 난
    /// 뒤의 `W12,000`은 `₩` 오독(ADR-0013)이다(#141).
    var codeOpen = false
    private let strict: Bool
    /// 쉼표 뒤 공백으로 갈라진 금액을 잇지 못해 이 라벨을 더 읽지 않는지(`strict`일 때만).
    private(set) var halted = false
    private var field = Field.none
    private var name: FieldName?
    /// 마지막 `find`에서 합계 낱말을 받은 돈·환산액 필드 이름의 일부로 읽었는지.
    private(set) var namedField = false
    private(set) var fallback: Total?
    /// `fallback`이 번호 라벨에 콜론으로 배정된 값인지(`合計 承認番号：4,938 JPY`, `承認番号： | 4,938 JPY`). 세액 문구 유무와 관계없다.
    /// 스캔 안에서는 보류값으로 남아 뒤의 환산액을 밀어내지 않지만, 최종 합계로는 쓰지 않는다(`total`).
    private(set) var assignedFallback = false
    private var taxes: [String] = []

    init(guarded: Bool = false, codeOpen: Bool = false, strict: Bool = false) {
      self.guarded = guarded
      self.codeOpen = codeOpen
      self.strict = strict
    }

    mutating func find(
      _ raw: String, after keyword: String? = nil, beside: Beside = .none, maskNext: String? = nil,
      following: String? = nil, tail: String? = nil
    ) -> Total? {
      namedField = false
      let rawUnits = raw as NSString
      taxes +=
        ((try? NSRegularExpression(pattern: taxOrCount))?
        .matches(in: raw, range: NSRange(location: 0, length: rawUnits.length)) ?? [])
        .map { rawUnits.substring(with: $0.range) }
      let text = withoutTax(raw)
      let units = text as NSString
      var start = 0
      if let keyword {
        guard let label = text.range(of: keyword, options: [.regularExpression, .caseInsensitive]) else {
          return nil
        }
        start = NSMaxRange(NSRange(label, in: text))
      }
      let tokens =
        (try? NSRegularExpression(pattern: amountToken))?
        .matches(in: text, range: NSRange(location: start, length: units.length - start)) ?? []
      let whole = NSRange(location: 0, length: units.length)
      // 좌표상 번호 라벨 옆 상자는 OCR 배열에서 라벨보다 먼저 읽혀도 그 라벨을 지난 것과 같다.
      if beside != .none {
        guarded = true
        codeOpen = true
      }
      let labelled = withoutStore(text)
      var numbers: [NSRange] = []
      var doubtful: [NSRange] = []
      for match in (try? NSRegularExpression(pattern: labelledRun))?.matches(in: labelled, range: whole) ?? [] {
        let labelledUnits = labelled as NSString
        let run = match.range(at: 2)
        let owned =
          contains(mask, labelledUnits.substring(with: match.range(at: 1)))
          || (strict && contains(pricedLabel, labelledUnits.substring(to: run.location)))
        readRun(run, in: labelled, owned: owned, numbers: &numbers, doubtful: &doubtful)
      }
      doubtful += ((try? NSRegularExpression(pattern: storeRun))?.matches(in: text, range: whole) ?? [])
        .map { $0.range(at: 1) }
      numbers += numberShapes(text)
      // 통화 표시 뒤 카드번호 꼴(`¥4111-1111-1111-1111`)도 번호다. 기존 경로의 `numberShapes`는 통화 표시 뒤 꼴을 가격으로 둔다.
      if strict {
        let cardText = text.replacingOccurrences(of: "－", with: "-")
        for (pattern, input) in [(dateShape, text), (cardGroups, cardText)] {
          numbers += ((try? NSRegularExpression(pattern: pattern))?.matches(in: input, range: whole) ?? []).map(\.range)
        }
      }
      if let card = maskNext.flatMap({ splitCard(text, $0) }) { numbers.append(card) }
      // 콜론 배정은 세금·가게 정보 문구를 지워 생긴 접점이 아니라 원문에서 라벨부터 값까지 이어질 때만 본다
      // (`承認番号： レジ番号 12,000円`, `承認番号：(内消費税 ¥100) 12,000円`의 12,000은 배정이 아니다).
      var assigned = Set(
        ((try? NSRegularExpression(pattern: assignedRun))?.matches(in: text, range: whole) ?? [])
          .filter { raw.contains(units.substring(with: $0.range)) }
          .map { $0.range(at: 1).location })
      if strict {
        let owner = beside == .none || beside == .doubt ? pricedOwner : pricedOwnerOrStart
        numbers += pricedAssignment(text, raw: raw, label: owner)
      } else {
        for value in pricedAssignment(text, raw: raw) {
          doubtful.append(value)
          assigned.insert(value.location)
        }
      }
      let leading = (try? NSRegularExpression(pattern: leadingRun))
      switch beside {
      case .number, .mask, .assigned:
        if let run = leading?.firstMatch(in: labelled, range: whole) {
          readRun(
            run.range(at: 1), in: labelled, owned: strict || beside == .mask, numbers: &numbers, doubtful: &doubtful)
          if beside == .assigned,
            (try? NSRegularExpression(pattern: assignedValue))?
              .firstMatch(in: raw, range: NSRange(location: 0, length: rawUnits.length))?.range(at: 1)
              == run.range(at: 1)
          {
            assigned.insert(run.range(at: 1).location)
          }
        }
      case .doubt:
        if let run = leading?.firstMatch(in: text, range: whole) { doubtful.append(run.range(at: 1)) }
      case .none:
        break
      }
      var numberEnd: Int?
      var read: [NSRange] = []
      var from = start
      for match in tokens {
        let token = match.range(at: 1)
        let gap = units.substring(with: NSRange(location: from, length: token.location - from))
        if skips(gap) {
          guarded = true
          codeOpen = true
        }
        enterField(gap)
        let inField = field != .none
        let titled = field == .open && name?.titled == true && name?.toWon == true
        if inField { field = .read }
        if let number = numbers.first(where: { NSLocationInRange(token.location, $0) }) {
          guarded = true
          codeOpen = false
          numberEnd = NSMaxRange(number)
          from = NSMaxRange(token)
          continue
        }
        // 모호한 값은 첫 금액 하나로만 읽는다. 같은 값의 뒤 조각(`4938-1234`의 1234)은 따로 금액이 아니다.
        let doubt = doubtful.first(where: { NSLocationInRange(token.location, $0) })
        if let doubt {
          if read.contains(doubt) {
            from = NSMaxRange(token)
            continue
          }
          read.append(doubt)
        }
        let before = units.substring(to: token.location)
        let joined = ProposalBuilder.joined(
          units.substring(with: token), after: units.substring(from: NSMaxRange(token)), tail: tail)
        let value = joined?.value ?? units.substring(with: token)
        let after = joined?.after ?? units.substring(from: NSMaxRange(token))
        let code = contains(gluedBefore, before) ? nil : firstGroup(codeAfter, after)
        let jpyBehind = contains(jpyAfter, after) || code == "JPY"
        let krwBehind = contains(krwAfter, after) || code == "KRW"
        // 번호와 금액 사이의 통화 코드(`4938 JPY 12,000원`)는 금액 뒤에 표시가 없을 때만 그 금액의 표시다.
        let front =
          jpyBehind == krwBehind
          || numberEnd.map {
            !contains(sharedCode, units.substring(with: NSRange(location: $0, length: token.location - $0)))
          } ?? true
        let jpy = jpyBehind || (front && contains(jpyBefore, before))
        let krw =
          krwBehind || (front && contains(krwBefore, before) && !(codeOpen && contains(bareWonBefore, before)))
        if strict, value.hasSuffix(",") || value.hasSuffix("，") {
          let next = firstGroup(firstChar, after) ?? following.flatMap { firstGroup(firstChar, $0) }
          if next.map({ $0.unicodeScalars.first?.properties.generalCategory == .decimalNumber }) ?? true {
            halted = true
            return nil
          }
        }
        if strict, !jpy, !krw, value.count(where: { ("0"..."9").contains($0) }) >= 10 {
          guarded = true
          codeOpen = false
          from = NSMaxRange(token)
          continue
        }
        if !jpy, !krw,
          contains(letterAfter, after)
            || (contains(letterBefore, before)
              && before.range(of: totalBefore, options: [.regularExpression, .caseInsensitive]) == nil)
        {
          guarded = true
          codeOpen = false
          from = NSMaxRange(token)
          continue
        }
        if !guarded || jpy || krw {
          guard let amount = Int(value.filter { $0.isASCII && $0.isNumber }) else { return nil }
          let found = Total(
            amount: amount, text: ([raw] + taxes).joined(separator: " "),
            currency: jpy == krw ? nil : (jpy ? "JPY" : "KRW"), token: value)
          let owned = inField && !(titled && found.currency == "JPY")
          if doubt == nil, fallback == nil || !owned { return found }
          guard let doubt else {
            from = NSMaxRange(token)
            continue
          }
          if fallback == nil {
            fallback = found
            assignedFallback = assigned.contains(doubt.location)
          }
          guarded = true
          codeOpen = false
          numberEnd = NSMaxRange(doubt)
          from = NSMaxRange(token)
          continue
        }
        from = NSMaxRange(token)
        numberEnd = nil
        codeOpen = false
      }
      if skips(units.substring(from: from)) {
        guarded = true
        codeOpen = true
      }
      enterField(units.substring(from: from))
      return nil
    }

    /// `text`의 받은 돈·환산액 문구와 합계·결제 라벨을 차례로 지나며 `field`를 바꾼다.
    private mutating func enterField(_ text: String) {
      let matches =
        (try? NSRegularExpression(pattern: fieldBoundary, options: .caseInsensitive))?
        .matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) ?? []
      let units = text as NSString
      for match in matches {
        if match.range(at: 1).location != NSNotFound || match.range(at: 2).location != NSNotFound {
          field = .open
          name = FieldName(
            conversion: match.range(at: 2).location != NSNotFound, toWon: match.range(at: 3).location != NSNotFound)
        } else if match.range(at: 4).location != NSNotFound {
          name = nil
        } else if field == .open, name?.continued(by: units.substring(with: match.range)) == true {
          namedField = true
          if name?.conversion == true { name?.titled = true }
        } else {
          field = .none
        }
      }
    }
  }

  /// 번호 라벨 뒤 값 `run`을 가림의 값 구분자로 나눈 조각 단위로 읽는다. 천 단위 금액 조각 앞까지가 번호다(`4938|1,200円`의 4938). 첫
  /// 조각이 천 단위 금액이면(`承認番号 12,000円`) 번호인지 가격인지 모호하다. `owned`이면 첫 조각은 쉼표가 있어도 번호다.
  /// 조각 일부만 번호로 자르지 않는다.
  private static func readRun(
    _ run: NSRange, in text: String, owned: Bool, numbers: inout [NSRange], doubtful: inout [NSRange]
  ) {
    let value = (text as NSString).substring(with: run)
    let pieces =
      (try? NSRegularExpression(pattern: runPiece))?
      .matches(in: value, range: NSRange(location: 0, length: (value as NSString).length)) ?? []
    var end = run.location
    for piece in pieces {
      let pieceText = (value as NSString).substring(with: piece.range)
      if !(owned && end == run.location),
        contains(groupedAmount, String(pieceText.reversed().drop { ",，.".contains($0) }.reversed()))
      {
        if end == run.location {
          doubtful.append(NSRange(location: run.location + piece.range.location, length: piece.range.length))
        }
        break
      }
      end = run.location + NSMaxRange(piece.range)
    }
    if end > run.location { numbers.append(NSRange(location: run.location, length: end - run.location)) }
  }

  private static func withoutTax(_ text: String) -> String {
    text.replacingOccurrences(of: taxOrCount, with: " ", options: .regularExpression)
  }

  /// 가게 정보 번호를 같은 길이(UTF-16)의 공백으로 바꾼다. 글자 위치는 그대로다.
  private static func withoutStore(_ text: String) -> String {
    let result = NSMutableString(string: text)
    for match in (try? NSRegularExpression(pattern: storeNumber))?
      .matches(in: text, range: NSRange(location: 0, length: result.length)) ?? []
    {
      result.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
    }
    return result as String
  }

  private static func skips(_ text: String) -> Bool {
    contains(count, text) || contains(numberLabel, text)
  }

  private static func firstRange(_ pattern: String, _ text: String) -> NSRange? {
    (try? NSRegularExpression(pattern: pattern))?
      .firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))?.range
  }

  private static func firstGroup(_ pattern: String, _ text: String) -> String? {
    let units = text as NSString
    return (try? NSRegularExpression(pattern: pattern))?
      .firstMatch(in: text, range: NSRange(location: 0, length: units.length))
      .map { units.substring(with: $0.range(at: 1)) }
  }

  private static func contains(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }

  private final class ProposalRows {
    let ocr: OCRResult
    var lines: [OCRLine] { ocr.lines }
    private lazy var geometry = ItemRowGeometry.boxes(ocr)
    /// 예약번호 라벨 아래 값 상자(`BookingValues.ids`). 합계와 가게명으로 쓰지 않는다.
    lazy var booked = BookingValues.ids(ocr)
    /// 예약·확인 코드 상자와 그 짝 라벨 상자(`BookingCodes`, #142). 가게명으로 쓰지 않는다.
    lazy var bookingCodes = BookingCodes.find(ocr)

    init(ocr: OCRResult) { self.ocr = ocr }

    /// 좌표상 같은 행에서 `value` 바로 왼쪽 상자가 번호 라벨·가림 기호로 끝나면 `value`의 첫 값은 그 라벨의 값일 수 있다. OCR 배열 순서는
    /// 보지 않는다. 줄 높이 두 배 안으로 붙어 있고 그 라벨 바로 아래 행에 숫자가 든 값이 따로 없으면 번호(`.number`)다. 멀리 떨어졌거나,
    /// 아래 행에 숫자가 든 값(`4938`, `AB12`)이 있거나, 가게 정보 번호 라벨(`レジ番号`)이면 모호하다(`.doubt`). 숫자 없는 아래 행
    /// 문구(`VISA`)는 근거가 아니다. 번호이고 라벨이 가림 기호면 `.mask`다. 번호이고 라벨 상자가 원문에서 승인번호
    /// 라벨과 콜론으로 끝나면 `.assigned`다. 값 상자도 원문에서 값 앞이 공백뿐이어야
    /// 콜론 배정이다(`LabelScan.find`). `/ 12,000円`처럼 구분자가 앞서면 아니다.
    func beside(_ value: OCRLine, row: [OCRLine], strict: Bool) -> Beside {
      guard let label = row.filter({ $0.id != value.id && $0.x < value.x }).max(by: { $0.x < $1.x }) else {
        return .none
      }
      let text = withoutTax(label.text)
      guard ProposalBuilder.contains(danglingNumber, text) else { return .none }
      let labelled = withoutStore(text)
      guard
        let dangling = (try? NSRegularExpression(pattern: danglingNumber))?
          .firstMatch(in: labelled, range: NSRange(location: 0, length: (labelled as NSString).length))
      else { return .doubt }
      let gap = (value.x - label.x - label.width) * Double(ocr.pixelWidth)
      let limit = 2 * max(label.height, value.height) * Double(ocr.pixelHeight)
      // OCR 상자의 정규화 좌표를 픽셀로 환산할 때 두 줄 높이와 같은 틈의 반올림 오차만 허용한다.
      guard gap - limit <= (strict ? 0.000001 : 0) else { return .doubt }
      let mid = label.y + label.height / 2
      let leading = try? NSRegularExpression(pattern: leadingRun)
      let valueBelow = lines.contains {
        let below = $0.y + $0.height / 2 - mid
        guard below > label.height / 2, below < label.height * 2, $0.x < label.x + label.width,
          $0.x + $0.width > label.x
        else { return false }
        let candidate = withoutTax($0.text)
        guard
          let run = leading?.firstMatch(
            in: candidate, range: NSRange(location: 0, length: (candidate as NSString).length))
        else { return false }
        return ProposalBuilder.contains(digit, (candidate as NSString).substring(with: run.range(at: 1)))
      }
      if valueBelow { return .doubt }
      if ProposalBuilder.contains(mask, (labelled as NSString).substring(with: dangling.range(at: 1))) { return .mask }
      return ProposalBuilder.contains(assignedLabel, label.text) ? .assigned : .number
    }

    /// 좌표상 같은 행에서 `value` 바로 오른쪽 상자가 가림 표기만 있고(`maskFragment`) 겹침이 줄 높이 안, 간격이 줄 높이 두 배 안이면 그
    /// 원문.
    /// 좌표상 같은 행에서 `value` 바로 오른쪽 상자.
    func next(_ value: OCRLine, row: [OCRLine]) -> OCRLine? {
      row.filter { $0.id != value.id && $0.x > value.x }.min(by: { $0.x < $1.x })
    }

    /// 쉼표로 끝나는 `value`에 이어 붙일 수 있는 오른쪽 상자의 원문. `value`와 같은 인쇄 행(`samePrintedRow`)인 `row`의 상자 중 가장
    /// 가까운 것만 보고, 그 상자를 `blocked`가 제외하거나 두 상자 사이에 `value`와 세로로 겹치는 다른 상자가 끼면 없다. 더 오른쪽
    /// 상자로 건너가지 않는다.
    func tail(_ value: OCRLine, row: [OCRLine], blocked: (OCRLine) -> Bool) -> String? {
      let printed = row.filter { $0.id == value.id || samePrintedRow(value, $0) }
      guard let next = next(value, row: printed), !blocked(next) else { return nil }
      let between = lines.contains {
        $0.id != value.id && $0.id != next.id && $0.x > value.x && $0.x < next.x
          && $0.y < value.y + value.height && $0.y + $0.height > value.y
      }
      return between ? nil : next.text
    }

    /// 기울기 보정 좌표(`ItemRowGeometry.boxes`)에서 두 상자의 세로 범위가 낮은 쪽 높이의 절반 이상 겹친다.
    private func samePrintedRow(_ a: OCRLine, _ b: OCRLine) -> Bool {
      let boxes = geometry.boxes
      guard let one = boxes.first(where: { $0.line.id == a.id }), let two = boxes.first(where: { $0.line.id == b.id })
      else { return false }
      let overlap =
        min(one.centerY + one.height / 2, two.centerY + two.height / 2)
        - max(one.centerY - one.height / 2, two.centerY - two.height / 2)
      return overlap >= min(one.height, two.height) / 2
    }

    func maskNext(_ value: OCRLine, row: [OCRLine]) -> String? {
      guard let next = next(value, row: row),
        ProposalBuilder.contains(maskFragment, next.text)
      else { return nil }
      let gap = (next.x - value.x - value.width) * Double(ocr.pixelWidth)
      let height = max(value.height, next.height) * Double(ocr.pixelHeight)
      return gap >= -height && gap <= 2 * height ? next.text : nil
    }

    /// 결제 캡처 라벨의 행: 관측 좌표에서 세로 범위가 낮은 쪽 높이의 절반 이상 겹치는 상자(높이가 다른 상자도 같은 행이다)와 보정 행 상자,
    /// `label` 포함.
    func captureRow(of label: OCRLine) -> [OCRLine] {
      let observed = lines.filter { $0.id == label.id || sameRow($0, label) }
      let ids = Set(observed.map(\.id))
      return observed + correctedRow(of: label).filter { !ids.contains($0.id) }
    }

    /// 번호 라벨 아래의 짧은 끝 조각은 같은 행에 이어진 번호 조각이 있을 때 번호로 본다.
    func amountWordNumberBox(_ value: OCRLine) -> Bool {
      if bookingCodes.codes.contains(value.id) { return true }
      let idNumber = contains(idNumberBox, value.text)
      guard idNumber || contains(tailBox, value.text) else { return false }
      let row = captureRow(of: value)
      if numberBox(value, row: row) { return true }
      let above = adjacent(to: value, row: row, end: value.x + value.width, above: true)
        .max { $0.y + $0.height < $1.y + $1.height }
      guard let above,
        contains(standaloneLabel, above.text.trimmingCharacters(in: .whitespacesAndNewlines)),
        !contains(storeNumber, above.text)
      else { return false }
      if idNumber { return true }
      guard let fragment = next(value, row: row) else { return false }
      return attachedLeft(fragment, value) && contains(numberFragmentBox, fragment.text)
    }

    /// 세로 범위가 낮은 쪽 높이의 절반 이상 겹친다(높이가 다른 상자도 같은 행이다).
    private func sameRow(_ a: OCRLine, _ b: OCRLine) -> Bool {
      min(a.y + a.height, b.y + b.height) - max(a.y, b.y) >= min(a.height, b.height) / 2
    }

    /// `row` 위로 이어지는 행들, 가까운 것부터. 가로 위치는 보지 않는다. 바로 위 행(가장 가까운 상자와 그 상자와 같은 행, 세로 틈이 두 행 중
    /// 큰 높이의 두 배 안)으로 하나씩 올라가며, `through`가 참인 행이면 계속 올라가고 아니면 그 행까지 넣고 멈춘다.
    func rowsAbove(_ row: [OCRLine], through: ([OCRLine]) -> Bool) -> [[OCRLine]] {
      var found: [[OCRLine]] = []
      var seen = Set(row.map(\.id))
      var current = row
      while let top = current.map(\.y).min(), let height = current.map(\.height).max() {
        let candidates = lines.filter { !seen.contains($0.id) && $0.y + $0.height / 2 < top }
        guard let nearest = candidates.max(by: { $0.y + $0.height < $1.y + $1.height }),
          top - nearest.y - nearest.height <= 2 * max(height, nearest.height)
        else { break }
        let up = lines.filter { !seen.contains($0.id) && sameRow($0, nearest) }
        found.append(up)
        seen.formUnion(up.map(\.id))
        guard through(up) else { break }
        current = up
      }
      return found
    }

    /// 기울기 보정 좌표에서 `label`과 같은 행의 상자(왼쪽·오른쪽). 보정이 없으면 없다.
    private func correctedRow(of label: OCRLine) -> [OCRLine] {
      let (boxes, correction) = geometry
      guard correction != nil, let box = boxes.first(where: { $0.line.id == label.id }) else { return [] }
      return boxes.filter { $0.distance(to: box) < 0.5 && !$0.disagreesWithDirection(of: box) }.map(\.line)
    }

    /// `row` 밖에서 `label`의 바로 위(`above`) 또는 아래 줄: `label` 왼쪽 끝부터 `end`까지와 가로로 겹치고, 세로 중심이 `label`보다 그쪽에
    /// 있으며, 세로 틈이 두 상자 중 큰 높이의 두 배 안이다.
    func adjacent(to label: OCRLine, row: [OCRLine], end: Double, above: Bool) -> [OCRLine] {
      let mid = label.y + label.height / 2
      let ids = Set(row.map(\.id))
      return lines.filter { other in
        let gap = above ? label.y - other.y - other.height : other.y - label.y - label.height
        let side = above ? other.y + other.height / 2 < mid : other.y + other.height / 2 > mid
        return !ids.contains(other.id) && other.x < end && other.x + other.width > label.x && side
          && gap <= 2 * max(label.height, other.height)
      }
    }

    /// `box`가 `label` 왼쪽에 픽셀로 라벨 높이 안의 틈을 두고 붙어 있다(앞 낱말).
    func attachedLeft(_ label: OCRLine, _ box: OCRLine) -> Bool {
      box.x < label.x
        && (label.x - box.x - box.width) * Double(ocr.pixelWidth) <= label.height * Double(ocr.pixelHeight)
    }

    /// 결제 캡처 라벨을 쓰지 않게 하는 상자: `captureBlock` 문구, 카드·전화·예약 코드 모양, 예약번호 값 상자.
    func blocks(_ box: OCRLine) -> Bool {
      booked.contains(box.id) || ProposalBuilder.contains(captureBlock, box.text)
        || ProposalBuilder.contains(bookingCode, box.text) || !ProposalBuilder.numberShapes(box.text).isEmpty
    }

    func observedRight(of label: OCRLine) -> [OCRLine] {
      let mid = label.y + label.height / 2
      return lines.filter {
        $0.id != label.id && $0.x > label.x && abs($0.y + $0.height / 2 - mid) < label.height / 2
      }
    }

    /// 라벨 상자와 세로로 겹치는 오른쪽 상자(같은 행이 아니어도), 세로 중심이 가까운 순.
    func staggeredRight(of label: OCRLine) -> [OCRLine] {
      let mid = label.y + label.height / 2
      return lines.filter {
        $0.id != label.id && $0.x > label.x && $0.y < label.y + label.height && $0.y + $0.height > label.y
      }.sorted { abs($0.y + $0.height / 2 - mid) < abs($1.y + $1.height / 2 - mid) }
    }

    // 관측 좌표에서 값을 얻지 못했을 때만 부른다. 합의가 있는 보정으로도 후보가 여럿이면 값을 고르지 않는다.
    func correctedValue<T>(_ labels: [OCRLine], value: (OCRLine, OCRLine) -> T?) -> T? {
      guard !labels.isEmpty else { return nil }
      let (boxes, correction) = geometry
      guard correction != nil else { return nil }
      for line in labels {
        guard let label = boxes.first(where: { $0.line.id == line.id }) else { continue }
        let values = boxes.compactMap { other -> T? in
          guard other.line.x > line.x, other.distance(to: label) < 0.5, !other.disagreesWithDirection(of: label)
          else { return nil }
          return value(line, other.line)
        }
        if values.count == 1 { return values.first }
      }
      return nil
    }
  }

  /// 공백은 `whitespace`, 숫자는 ASCII·전각 `0-9`로 두 앱이 같게 센다(`合計 500　円`의 전각 공백, `￥１３,３００`의 전각 숫자). 원·円은
  /// 숫자 뒤 금액 접미사, ₩·¥는 숫자 앞, 통화 코드는 앞이 영숫자가 아니거나(뒤에 금액 가능) 독립된 금액 토큰 바로 뒤의 토큰, W는 숫자
  /// 바로 앞(₩ 오독)만 센다. 회원번호의 '원', 상품 코드 A1KRW2·A1KRW는 아니다.
  static let krwMark =
    #"(?<=[0-9０-９])\#(whitespace)*원|₩\#(whitespace)*[0-9０-９]|(?<![A-Za-z0-9])KRW(?![A-Za-z])|(?<![A-Za-z0-9.,])[0-9０-９][0-9０-９,.]*\#(whitespace)*KRW(?![A-Za-z0-9])|(?<![A-Za-z])W(?=\#(whitespace)*[0-9０-９])"#
  static let jpyMark =
    #"(?<=[0-9０-９])\#(whitespace)*円|[¥￥]\#(whitespace)*[0-9０-９]|(?<![A-Za-z0-9])JPY(?![A-Za-z])|(?<![A-Za-z0-9.,])[0-9０-９][0-9０-９,.]*\#(whitespace)*JPY(?![A-Za-z0-9])"#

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
