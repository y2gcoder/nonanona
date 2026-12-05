import Foundation

/// 사진 한 장을 처리하지 못한 이유. 화면 문구는 앱이 이 값으로 정한다.
public enum ProcessingFailure: String, Error, Codable, Equatable, Sendable {
  /// 글자를 하나도 읽지 못했다(초점이 나간 사진 등).
  case unreadable
  case missingTotal
  /// 이전 판이 남긴 실패(합계는 찾았지만 날짜가 없었다). 지금은 날짜를 비운 제안으로 검토 화면에 보내므로 만들지 않는다(#139).
  case missingDate
  case invalidImage
  /// OCR 엔진 오류나 일시적 실패. 다시 시도할 수 있다.
  case recognitionError
}

/// 사용자가 확인한 영수증: 허용 필드와 가림을 구운 사본의 위치·해시. 원본과 OCR 전문은 들어가지 않는다.
/// 읽지 못한 사진에 값을 직접 입력해 확인하면 사본이 없다(`artifactFileName == nil`). 이 경우 사진은 기기 밖으로 나가지 않는다.
/// `maskVerified`는 확인할 때 해시로 고정한 그 사본의 픽셀에서 칠할 가림을 확인했다는 표시다(#129). 이 표시 없이 저장된 이전 판
/// 확인분은 사본을 원본과 픽셀로 한 번 비교해, 같다고 확인되지 않으면 main과 같은 수준으로 받아들이고 `earlierAccepted`를 남긴다(ADR-0019).
/// 둘 다 없으면 기기 밖으로 나가지 않는다.
public struct ConfirmedReceipt: Codable, Equatable, Sendable {
  public let itemID: String
  public let fields: AllowedReceiptFields
  public let artifactFileName: String?
  public let artifactSHA256: String?
  public let maskVerified: Bool
  public internal(set) var earlierAccepted: Bool

  public var isManualEntry: Bool { artifactFileName == nil }
  /// 반출 경계의 가림 검사를 통과하는지. 해시·청크 검사는 경계가 따로 한다.
  public var mayLeaveDevice: Bool { maskVerified || earlierAccepted }

  init(
    itemID: String, fields: AllowedReceiptFields, artifactFileName: String?, artifactSHA256: String?,
    maskVerified: Bool, earlierAccepted: Bool = false
  ) {
    self.itemID = itemID
    self.fields = fields
    self.artifactFileName = artifactFileName
    self.artifactSHA256 = artifactSHA256
    self.maskVerified = maskVerified
    self.earlierAccepted = earlierAccepted
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    itemID = try c.decode(String.self, forKey: .itemID)
    fields = try c.decode(AllowedReceiptFields.self, forKey: .fields)
    artifactFileName = try c.decodeIfPresent(String.self, forKey: .artifactFileName)
    artifactSHA256 = try c.decodeIfPresent(String.self, forKey: .artifactSHA256)
    maskVerified = try c.decodeIfPresent(Bool.self, forKey: .maskVerified) ?? false
    earlierAccepted = try c.decodeIfPresent(Bool.self, forKey: .earlierAccepted) ?? false
  }
}

/// 기기 밖으로 보낼 수 있는 한 건: 확인한 영수증과, 경계 검사를 통과한 가림 사본 바이트·해시.
public struct OutboundReceipt: Equatable, Sendable {
  public let receipt: ConfirmedReceipt
  public let artifactPNG: Data
  public let artifactSHA256: String
}

/// 기기 밖으로 보낼 수 있는 직접 입력 한 건: 읽지 못한 사진에 사용자가 확인한 허용 필드뿐이다. 사진·사본은 담지 않는다.
public struct OutboundManualEntry: Equatable, Sendable {
  public let itemID: String
  public let fields: AllowedReceiptFields
}

public struct ProcessingItem: Codable, Equatable, Identifiable, Sendable {
  public enum State: String, Codable, Sendable {
    case queued
    case processing
    case ready
    case failed
    case confirmed
  }

  public let id: String
  public let position: Int
  public let photoFileName: String
  public internal(set) var state: State
  public internal(set) var attempts: Int
  public internal(set) var failure: ProcessingFailure?
  public internal(set) var confirmed: ConfirmedReceipt?
  /// 사본 픽셀이 원본과 같은 이전 판 확인분을 확인 전으로 되돌린 사진(#129). 다시 확인하면 지운다.
  public internal(set) var needsReconfirm: Bool

  init(
    id: String, position: Int, photoFileName: String, state: State, attempts: Int, failure: ProcessingFailure?,
    confirmed: ConfirmedReceipt?, needsReconfirm: Bool = false
  ) {
    self.id = id
    self.position = position
    self.photoFileName = photoFileName
    self.state = state
    self.attempts = attempts
    self.failure = failure
    self.confirmed = confirmed
    self.needsReconfirm = needsReconfirm
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    position = try c.decode(Int.self, forKey: .position)
    photoFileName = try c.decode(String.self, forKey: .photoFileName)
    state = try c.decode(State.self, forKey: .state)
    attempts = try c.decode(Int.self, forKey: .attempts)
    failure = try c.decodeIfPresent(ProcessingFailure.self, forKey: .failure)
    confirmed = try c.decodeIfPresent(ConfirmedReceipt.self, forKey: .confirmed)
    needsReconfirm = try c.decodeIfPresent(Bool.self, forKey: .needsReconfirm) ?? false
  }
}

/// 초안 하나의 사진별 처리 상태. 모든 변화는 화면에 알리기 전에 디스크에 먼저 쓴다.
public struct ProcessingManifest: Codable, Equatable, Sendable {
  public let draftID: String
  public internal(set) var items: [ProcessingItem]
  /// 앱이 처리 도중 끝나 다시 대기열로 돌린 사진 수(누적).
  public internal(set) var recoveredCount: Int

  public var processedCount: Int { items.filter { [.ready, .failed, .confirmed].contains($0.state) }.count }
  /// 이전 판 확인분 중 가림이 사본에 적용되지 않았을 수 있어 다시 확인해야 하는 사진 수.
  public var reconfirmCount: Int { items.filter(\.needsReconfirm).count }
  public var hasPendingWork: Bool { items.contains { $0.state == .queued || $0.state == .processing } }
}

/// 처리 속도를 늦추거나 첫 시도를 실패시키는 검증용 설정. 기본값은 꺼짐이며 앱은 debug 빌드에서만 넘긴다.
public struct ProcessingHooks: Sendable {
  public var delayPerItem: Duration
  public var failFirstAttemptAtPosition: Int?
  /// 이 위치 사진의 가림 제안을 비운다(제안이 민감한 줄을 놓친 경우를 재현).
  public var dropSuggestionsAtPosition: Int?
  /// 이 위치 사진의 제안 날짜를 비운다(결제일이 없는 캡처를 재현, #139).
  public var dropDateAtPosition: Int?
  /// 이 위치 사진을 확인할 때 가림을 칠하지 않고 굽는다(가림이 사본에 칠해지지 않은 경우를 재현).
  public var unpaintedMaskAtPosition: Int?

  public init(
    delayPerItem: Duration = .zero, failFirstAttemptAtPosition: Int? = nil, dropSuggestionsAtPosition: Int? = nil,
    dropDateAtPosition: Int? = nil, unpaintedMaskAtPosition: Int? = nil
  ) {
    self.delayPerItem = delayPerItem
    self.failFirstAttemptAtPosition = failFirstAttemptAtPosition
    self.dropSuggestionsAtPosition = dropSuggestionsAtPosition
    self.dropDateAtPosition = dropDateAtPosition
    self.unpaintedMaskAtPosition = unpaintedMaskAtPosition
  }
}

public enum ProcessorError: Error, Equatable {
  case itemNotFound
  case wrongState
  case invalidFields
  /// 확인할 사본의 픽셀에 칠할 가림이 칠해지지 않았다. 사본을 쓰지 않고 확인 전으로 둔다.
  case maskNotPainted
  /// 저장한 품목 계획 파일이 있는데 풀 수 없거나 확인한 영수증(합계·통화)과 맞지 않는다. 파일은 그대로 둔다.
  case itemPlanInvalid
  /// 저장한 품목 재번역 기록 파일이 있는데 풀 수 없다(손상). 파일은 그대로 둔다(앱이 닫거나 새 요청이 덮는다).
  case itemRetranslationInvalid
}

/// 기기 밖으로 내보내기 직전 검사에서 걸린 이유. 하나라도 걸리면 아무것도 내보내지 않는다.
public enum BoundaryViolation: Error, Equatable {
  case artifactMissing
  case artifactHashMismatch
  /// 확인할 때 사본 픽셀로 가림을 확인하지 않은 이전 판 확인분.
  case maskUnverified
  case disallowedPNGChunk(String)
}
