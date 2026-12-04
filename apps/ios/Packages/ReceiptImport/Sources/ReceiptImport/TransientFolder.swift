import Foundation

/// 가져오기 동안만 두는 폴더(공유 확장이 받은 파일의 복사본, PDF 쪽 그림). 쓴 뒤 돌아가기 전에 지운다.
/// 그 사이 프로세스가 끝나면 남으므로, 다음에 같은 곳에서 폴더를 만들 때 오래된 것을 지운다.
public enum TransientFolder {
  /// 앱과 공유 확장이 같은 곳에서 동시에 가져올 수 있어, 이보다 오래된 폴더만 남은 것으로 본다.
  static let leftoverAge: TimeInterval = 10 * 60

  public static func using<T>(in parent: URL, _ body: (URL) throws -> T) throws -> T {
    let folder = try make(in: parent)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
  }

  public static func using<T>(
    in parent: URL, isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> T
  ) async throws -> T {
    let folder = try make(in: parent)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
  }

  public static func removeLeftovers(in parent: URL, now: Date = Date()) {
    let keys: Set<URLResourceKey> = [.creationDateKey]
    let folders =
      (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: Array(keys))) ?? []
    for folder in folders {
      let created = (try? folder.resourceValues(forKeys: keys).creationDate) ?? .distantPast
      if now.timeIntervalSince(created) > leftoverAge { try? FileManager.default.removeItem(at: folder) }
    }
  }

  private static func make(in parent: URL) throws -> URL {
    removeLeftovers(in: parent)
    let folder = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
