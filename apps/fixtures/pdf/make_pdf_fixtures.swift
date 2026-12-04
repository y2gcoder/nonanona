// PDF 가져오기용 가상 PDF 생성기(macOS, CoreGraphics + CoreText). 이슈 #73.
// 가게·번호·금액은 모두 가상 값이다. 실제 거래·실존 가게·개인 정보를 쓰지 않는다.
// 글자 페이지는 저장소의 Pretendard(OFL)를 PDF에 넣어 실제 텍스트 층을 만든다. 스캔 페이지는 receipts/·korean/의 가상 사진을 넣는다.
// 모든 쪽에 보이지 않는 글자 층(스캔 PDF의 OCR 층처럼)을 덧대고 문서 정보에 표지를 넣는다. 두 표지는 기기 밖으로 나가는 바이트와
// OCR 결과에 없어야 한다. 정답(ground-truth.json)은 파일 이름 → 쪽 목록이고, 상자는 페이지 비율 [왼, 위, 오른, 아래]다.
// 사용: swift apps/fixtures/pdf/make_pdf_fixtures.swift apps/fixtures
// 결과(pdf/): scanned-receipts.pdf, text-receipts.pdf, long-30.pdf, encrypted.pdf, broken.pdf, ground-truth.json
import CoreGraphics
import CoreText
import Foundation
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "apps/fixtures")
let out = root.appendingPathComponent("pdf")
let fontFolder = root.appendingPathComponent("../android/app/src/main/res/font")
let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
let textLayerMarker = "SYNTHETIC-PDF-TEXT-LAYER"
let metadataMarker = "SYNTHETIC-PDF-METADATA"

for file in ["pretendard_regular.otf", "pretendard_bold.otf"] {
  CTFontManagerRegisterFontsForURL(fontFolder.appendingPathComponent(file) as CFURL, .process, nil)
}

func font(_ file: String, _ size: CGFloat) -> CTFont {
  CTFontCreateWithName((file == "pretendard_bold.otf" ? "Pretendard-Bold" : "Pretendard-Regular") as CFString, size, nil)
}

/// 정답의 상자는 페이지 비율 [왼, 위, 오른, 아래](원점 왼쪽 위)다. 렌더 해상도와 상관없이 쓴다.
func box(_ r: CGRect, _ page: CGRect) -> [Double] {
  let values: [Double] = [r.minX / page.width, 1 - r.maxY / page.height, r.maxX / page.width, 1 - r.minY / page.height].map { Double($0) }
  return values.map { ($0 * 10000).rounded() / 10000 }
}

struct Row {
  enum Role: String { case plain, sensitive, protected }
  let left: String
  let right: String?
  let size: CGFloat
  let role: Role
  let bold: Bool
  init(_ left: String, _ right: String? = nil, size: CGFloat = 10, role: Role = .plain, bold: Bool = false) {
    self.left = left
    self.right = right
    self.size = size
    self.role = role
    self.bold = bold
  }
}

struct TextPage {
  let ref: String
  let date: String
  let total: Int
  let currency: String
  let merchant: String
  let rows: [Row]
}

/// 글자 페이지 하나를 그리고 정답을 돌려준다. 오른쪽 값이 있는 행은 값 칸만 민감·보호 대상으로 적는다.
func drawText(_ ctx: CGContext, _ page: TextPage) -> [String: Any] {
  ctx.setFillColor(CGColor(gray: 1, alpha: 1))
  ctx.fill(a4)
  var y: CGFloat = a4.height - 64
  var sensitive: [[String: Any]] = []
  var protected: [[String: Any]] = []
  var lines: [[String: Any]] = []
  for row in page.rows {
    let f = font(row.bold ? "pretendard_bold.otf" : "pretendard_regular.otf", row.size)
    y -= row.size * 1.9
    func draw(_ text: String, rightAligned: Bool) -> CGRect {
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f]))
      let width = CTLineGetTypographicBounds(line, nil, nil, nil)
      let x = rightAligned ? a4.width - 56 - width : 56
      ctx.textPosition = CGPoint(x: x, y: y)
      CTLineDraw(line, ctx)
      return CGRect(x: x, y: y - CTFontGetDescent(f), width: width, height: CTFontGetAscent(f) + CTFontGetDescent(f))
    }
    let left = draw(row.left, rightAligned: false)
    var target = left
    var text = row.left
    if let right = row.right {
      target = draw(right, rightAligned: true)
      text = right
      lines.append(["text": row.left, "box": box(left, a4)])
    }
    lines.append(["text": text, "box": box(target, a4)])
    let entry: [String: Any] = ["text": text, "box": box(target, a4)]
    if row.role == .sensitive { sensitive.append(entry) }
    if row.role == .protected { protected.append(entry) }
  }
  return [
    "ref": page.ref, "kind": "text", "date": page.date, "total": page.total, "currency": page.currency,
    "merchant": page.merchant, "lines": lines, "sensitive": sensitive, "protected": protected,
  ]
}

/// 스캔 페이지: A4 위쪽 가운데에 영수증 사진을 너비 80mm(227pt)로 놓는다(사진 720px이면 약 228dpi).
func drawScan(_ ctx: CGContext, folder: String, file: String) -> [String: Any] {
  let truth = (try! JSONSerialization.jsonObject(
    with: Data(contentsOf: root.appendingPathComponent("\(folder)/ground-truth.json"))) as! [[String: Any]])
    .first { $0["file"] as? String == file }!
  let source = CGImageSourceCreateWithURL(root.appendingPathComponent("\(folder)/\(file)") as CFURL, nil)!
  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
  let w = CGFloat(image.width), h = CGFloat(image.height)
  let width: CGFloat = 227
  let height = width * h / w
  let rect = CGRect(x: (a4.width - width) / 2, y: a4.height - 48 - height, width: width, height: height)
  ctx.setFillColor(CGColor(gray: 1, alpha: 1))
  ctx.fill(a4)
  ctx.draw(image, in: rect)
  func mapped(_ r: [Int]) -> [Double] {
    let page = CGRect(
      x: rect.minX + CGFloat(r[0]) / w * width, y: rect.maxY - CGFloat(r[3]) / h * height,
      width: CGFloat(r[2] - r[0]) / w * width, height: CGFloat(r[3] - r[1]) / h * height)
    return box(page, a4)
  }
  func entries(_ key: String) -> [[String: Any]] {
    ((truth[key] as? [[String: Any]]) ?? []).map { ["text": $0["text"]!, "box": mapped($0["rect"] as! [Int])] }
  }
  return [
    "ref": truth["ref"]!, "kind": "scanned", "source": "\(folder)/\(file)", "date": truth["date"]!,
    "total": truth["total"]!, "currency": truth["currency"]!, "merchant": truth["merchant"]!,
    "unreadable": truth["unreadable"] ?? false, "sensitive": entries("sensitive"),
    "protected": entries("protected"),
  ]
}

let booking = TextPage(
  ref: "t01", date: "2026-10-18", total: 46_200, currency: "JPY", merchant: "가상호텔 하늘 오사카",
  rows: [
    Row("가상호텔 하늘 오사카", size: 18, bold: true),
    Row("숙소 예약 확인서 · Booking Confirmation", size: 11),
    Row("예약번호", "VR-48213977", role: .sensitive),
    Row("결제일", "2026-10-18", role: .protected),
    Row("체크인", "2026-11-02"),
    Row("체크아웃", "2026-11-05"),
    Row("객실", "스탠다드 트윈 1실 · 3박"),
    Row("연락처", "06-5550-0418", role: .sensitive),
    Row("객실 요금", "¥42,000"),
    Row("세금", "¥4,200"),
    Row("결제 금액", "¥46,200", size: 12, role: .protected, bold: true),
    Row("카드번호", "**** **** **** 7314", role: .sensitive),
    Row("승인번호", "30418827", role: .sensitive),
    Row("취소 규정은 숙소 정책을 따릅니다. 이 확인서는 가상 자료입니다.", size: 8),
  ])

let card = TextPage(
  ref: "t02", date: "2026-10-21", total: 38_000, currency: "KRW", merchant: "가상식당 바다",
  rows: [
    Row("가상식당 바다", size: 18, bold: true),
    Row("카드 결제 영수증", size: 11),
    Row("사업자등록번호", "000-00-00000"),
    Row("결제 일시", "2026년 10월 21일 19:42", role: .protected),
    Row("모둠회 (중)", "30,000원"),
    Row("음료 2", "8,000원"),
    Row("합계", "38,000원", size: 12, role: .protected, bold: true),
    Row("카드번호", "5555-55**-****-2049", role: .sensitive),
    Row("승인번호", "71920584", role: .sensitive),
    Row("전화", "051-555-0190", role: .sensitive),
    Row("이 영수증은 가상 자료입니다.", size: 8),
  ])

func variant(_ page: TextPage, _ n: Int) -> TextPage {
  TextPage(ref: "\(page.ref)-\(n)", date: page.date, total: page.total, currency: page.currency, merchant: page.merchant, rows: page.rows)
}

/// 보이지 않는 글자 층. 쪽마다 표지, 쪽 이름, 그 쪽의 민감 글자를 담는다. 다른 글꼴로 대체돼 함께 실리지 않게 Pretendard에 있는 글자만 쓴다.
func drawInvisible(_ ctx: CGContext, _ truth: [String: Any]) {
  let f = font("pretendard_regular.otf", 8)
  let sensitive = ((truth["sensitive"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
  let text = String(("\(textLayerMarker) \(truth["ref"]!) " + sensitive.joined(separator: " ")).filter { ch in
    var glyphs = [CGGlyph](repeating: 0, count: 2)
    let units = Array(String(ch).utf16)
    return CTFontGetGlyphsForCharacters(f, units, &glyphs, units.count)
  })
  ctx.saveGState()
  ctx.setTextDrawingMode(.invisible)
  ctx.textPosition = CGPoint(x: 56, y: 24)
  CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
    string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f])), ctx)
  ctx.restoreGState()
}

func write(_ name: String, password: String? = nil, pages: [(CGContext) -> [String: Any]]) -> [[String: Any]] {
  var box = a4
  var info: [CFString: Any] = [
    kCGPDFContextTitle: "\(metadataMarker) \(name)", kCGPDFContextAuthor: metadataMarker,
    kCGPDFContextCreator: "apps/fixtures/pdf/make_pdf_fixtures.swift",
  ]
  if let password {
    info[kCGPDFContextUserPassword] = password
    info[kCGPDFContextOwnerPassword] = password
  }
  let ctx = CGContext(out.appendingPathComponent(name) as CFURL, mediaBox: &box, info as CFDictionary)!
  var truth: [[String: Any]] = []
  for draw in pages {
    ctx.beginPDFPage(nil)
    let page = draw(ctx)
    drawInvisible(ctx, page)
    truth.append(page)
    ctx.endPDFPage()
  }
  ctx.closePDF()
  return truth
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let scans: [(String, String)] = [
  ("receipts", "receipt-r01.png"), ("receipts", "receipt-r02.png"), ("korean", "input-k02.png"), ("korean", "input-k03.png"),
]
let longScans = (1...9).map { ("receipts", String(format: "receipt-r%02d.png", $0)) }
var truth: [String: Any] = [:]
truth["scanned-receipts.pdf"] = write("scanned-receipts.pdf", pages: scans.map { s in { drawScan($0, folder: s.0, file: s.1) } })
truth["text-receipts.pdf"] = write("text-receipts.pdf", pages: [{ drawText($0, booking) }, { drawText($0, card) }])
// 30쪽: 글자 페이지 20쪽과 스캔 페이지 10쪽을 섞는다(메모리·처리 시간 측정용).
truth["long-30.pdf"] = write("long-30.pdf", pages: (0..<30).map { i in
  if i % 3 == 2 {
    let s = longScans[(i / 3) % longScans.count]
    return { drawScan($0, folder: s.0, file: s.1) }
  }
  let page = variant(i % 2 == 0 ? booking : card, i + 1)
  return { drawText($0, page) }
})
truth["encrypted.pdf"] = write("encrypted.pdf", password: "synthetic-0000", pages: [{ drawText($0, booking) }])
// 깨진 PDF: 머리글만 맞고 객체·xref가 없다. 렌더러가 열지 못해야 한다.
var broken = Data("%PDF-1.7\n%\u{00E2}\u{00E3}\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R".utf8)
broken.append(Data((0..<512).map { UInt8(($0 * 37 + 11) % 251) }))
try broken.write(to: out.appendingPathComponent("broken.pdf"))
truth["broken.pdf"] = []
let json = try JSONSerialization.data(withJSONObject: truth, options: [.prettyPrinted, .sortedKeys])
try json.write(to: out.appendingPathComponent("ground-truth.json"))
print("wrote", (try FileManager.default.contentsOfDirectory(atPath: out.path)).sorted())
