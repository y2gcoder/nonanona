import Foundation

/// 엔화 환산은 정확한 정수 계산 뒤 원 단위로 반올림한다(양수 .5는 올림, ADR-0008).
public enum KRWCalculator {
  /// 1,000억 원 미만만(서버의 원화 한도).
  public static let maxKRW = 100_000_000_000

  /// floor(n/d + 1/2) = (2n + d) / (2d), n ≥ 0, d > 0. 넘치면 nil.
  private static func halfUpDivide(_ n: Int, _ d: Int) -> Int? {
    guard n >= 0, d > 0 else { return nil }
    let (twice, o1) = n.multipliedReportingOverflow(by: 2)
    let (num, o2) = twice.addingReportingOverflow(d)
    let (den, o3) = d.multipliedReportingOverflow(by: 2)
    guard !o1, !o2, !o3 else { return nil }
    return num / den
  }

  /// 환전 원가로 본 원화: 엔 × 환전에 쓴 원화 ÷ 받은 엔. 0원이 되거나 한도를 넘으면 nil(쓸 수 없다).
  public static func acquisitionKRW(amountMinor: Int, krwPaid: Int, foreignMinor: Int) -> Int? {
    guard amountMinor > 0, amountMinor < 100_000_000, krwPaid > 0, krwPaid < 10_000_000_000,
      foreignMinor > 0, foreignMinor < 1_000_000_000
    else { return nil }
    let (n, overflow) = amountMinor.multipliedReportingOverflow(by: krwPaid)
    guard !overflow, let krw = halfUpDivide(n, foreignMinor), krw >= 1, krw < maxKRW else { return nil }
    return krw
  }

  /// 고시 글자("905.25")를 소수 넷째 자리까지의 정수(9052500)로. 형식이 다르면 nil.
  public static func scaledRate(_ text: String) -> Int? {
    guard text.range(of: #"^(0|[1-9][0-9]{0,5})(\.[0-9]{1,4})?$"#, options: .regularExpression) != nil else {
      return nil
    }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    let frac = parts.count == 2 ? String(parts[1]) : ""
    guard let whole = Int(parts[0]), let fraction = Int(frac.padding(toLength: 4, withPad: "0", startingAt: 0)) else {
      return nil
    }
    let scaled = whole * 10_000 + fraction
    return scaled > 0 ? scaled : nil
  }

  /// 기준환율 예상액: 엔 × 고시값 ÷ 단위. 0원이 되거나 한도를 넘으면 nil.
  public static func referenceKRW(amountMinor: Int, rate: String, quoteUnit: Int) -> Int? {
    guard amountMinor > 0, amountMinor < 100_000_000, quoteUnit > 0, let scaled = scaledRate(rate) else { return nil }
    let (n, o1) = amountMinor.multipliedReportingOverflow(by: scaled)
    let (d, o2) = quoteUnit.multipliedReportingOverflow(by: 10_000)
    guard !o1, !o2, let krw = halfUpDivide(n, d), krw >= 1, krw < maxKRW else { return nil }
    return krw
  }
}
