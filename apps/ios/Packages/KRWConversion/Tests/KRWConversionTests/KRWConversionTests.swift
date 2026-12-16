import Foundation
import KRWConversion
import Testing

struct KRWConversionTests {
  private static let root = URL(filePath: #filePath).deletingLastPathComponent().appending(
    path: "../../../../../fixtures/settlement")

  private struct Conversions: Decodable {
    struct Acquisition: Decodable {
      let amount_minor: Int
      let krw_paid: Int
      let foreign_minor: Int
      let krw: Int?
    }
    struct Reference: Decodable {
      let amount_minor: Int
      let rate: String
      let quote_unit: Int
      let krw: Int?
    }
    let acquisition: [Acquisition]
    let reference_rate: [Reference]
  }

  private struct Examples: Decodable { let krw_conversions: Conversions }

  private static func data(_ name: String) throws -> Data {
    try Data(contentsOf: root.appending(path: name).standardized)
  }

  @Test func conversionsMatchSharedExamples() throws {
    let c = try JSONDecoder().decode(Examples.self, from: Self.data("examples.json")).krw_conversions
    #expect(c.acquisition.count >= 5 && c.reference_rate.count >= 5)
    for a in c.acquisition {
      #expect(
        KRWCalculator.acquisitionKRW(amountMinor: a.amount_minor, krwPaid: a.krw_paid, foreignMinor: a.foreign_minor)
          == a.krw,
        "\(a.amount_minor)×\(a.krw_paid)/\(a.foreign_minor)")
    }
    for r in c.reference_rate {
      #expect(
        KRWCalculator.referenceKRW(amountMinor: r.amount_minor, rate: r.rate, quoteUnit: r.quote_unit) == r.krw,
        "\(r.amount_minor)×\(r.rate)/\(r.quote_unit)")
    }
  }

  /// scripts/gen-krw-cases.py가 Python 정수 연산으로 만든 차분 사례. SQL·Android가 같은 파일을 읽는다.
  @Test func conversionsMatchGeneratedPythonReference() throws {
    let c = try JSONDecoder().decode(Conversions.self, from: Self.data("krw-generated.json"))
    #expect(c.acquisition.count == 200)
    #expect(c.reference_rate.count == 200)
    for a in c.acquisition {
      #expect(
        KRWCalculator.acquisitionKRW(amountMinor: a.amount_minor, krwPaid: a.krw_paid, foreignMinor: a.foreign_minor)
          == a.krw,
        "\(a.amount_minor)×\(a.krw_paid)/\(a.foreign_minor)")
    }
    for r in c.reference_rate {
      #expect(
        KRWCalculator.referenceKRW(amountMinor: r.amount_minor, rate: r.rate, quoteUnit: r.quote_unit) == r.krw,
        "\(r.amount_minor)×\(r.rate)/\(r.quote_unit)")
    }
  }

  @Test func rateTextIsParsedExactlyOrRejected() {
    #expect(KRWCalculator.scaledRate("905.25") == 9_052_500)
    #expect(KRWCalculator.scaledRate("905.2500") == 9_052_500)
    #expect(KRWCalculator.scaledRate("0.0001") == 1)
    for bad in ["", "905.", ".25", "905.25001", "-905.25", "1,905.25", "9.0525E2", "0", "0.0000", "0905.25", "９０５.２５"] {
      #expect(KRWCalculator.scaledRate(bad) == nil, "\(bad)")
    }
  }
}
