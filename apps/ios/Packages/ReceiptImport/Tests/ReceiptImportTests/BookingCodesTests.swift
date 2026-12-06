import Foundation
import Testing

@testable import ReceiptImport

/// 예약·확인 코드 규칙(#142)의 라벨·코드 모양이 공통 가림 표(`common-policy.json`의 `bookingCode`)와 같다(Android와 같은 확인).
struct BookingCodesTests {
  private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "fixtures/masking/common-policy.json")

  private struct Policy: Decodable {
    let bookingCode: Rule
  }

  private struct Rule: Decodable {
    let labels: [String]
    let code: String
    let status: [String]
    let stopwords: [String]
  }

  @Test func rulesMatchSharedPolicy() throws {
    let rule = try JSONDecoder().decode(Policy.self, from: Data(contentsOf: Self.fixture)).bookingCode
    #expect(rule.labels == BookingCodes.labels)
    #expect(rule.code == BookingCodes.code)
    #expect(rule.status == BookingCodes.status)
    #expect(Set(rule.stopwords) == BookingCodes.stopwords)
  }
}
