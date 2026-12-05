import Darwin
import Foundation

/// 가져오기 동안만 두는 폴더(공유 확장이 받은 파일의 복사본, PDF 쪽 그림). 쓴 뒤 돌아가기 전에 지운다.
/// 폴더마다 옆에 잠금 파일(`<이름>.lock`)을 쥐고 있고, 프로세스가 도중에 끝나면 운영체제가 잠금을 푼다.
/// 잠금이 풀린 폴더가 남은 것이라, 앱과 공유 확장이 같은 곳에서 동시에 가져와도 지금 쓰는 폴더는 지우지 않는다.
/// 폴더와 잠금 파일을 만드는 일과 정리는 부모 폴더 잠금 안에서만 한다. `open`의 `O_EXLOCK`은 파일을 만든 뒤에 잠그므로,
/// 부모 잠금이 없으면 정리가 그 틈에 아직 잠기지 않은 잠금 파일을 잠그고 지울 수 있다.
public enum TransientFolder {
  /// 폴더를 쓰는 동안 쥐는 잠금.
  struct Lease {
    let folder: URL
    let lock: URL
    let descriptor: Int32

    /// 지우지 않고 잠금만 놓는다(프로세스가 끝난 것과 같다).
    func release() { close(descriptor) }
  }

  public static func using<T>(in parent: URL, _ body: (URL) throws -> T) throws -> T {
    let lease = try lease(in: parent)
    defer { remove(lease) }
    return try body(lease.folder)
  }

  public static func using<T>(
    in parent: URL, isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> T
  ) async throws -> T {
    let lease = try lease(in: parent)
    defer { remove(lease) }
    return try await body(lease.folder)
  }

  /// 잠금이 풀린(쓰던 프로세스가 끝난) 폴더와 잠금 파일을 지운다. 앱과 공유 확장이 시작할 때, 새 폴더를 만들 때 부른다.
  public static func removeLeftovers(in parent: URL) {
    guard let parentLock = lockParent(parent) else { return }
    defer { close(parentLock) }
    removeUnlockedLeftovers(in: parent)
  }

  private static func removeUnlockedLeftovers(in parent: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
    for name in Set(names.map { $0.hasSuffix(".lock") ? String($0.dropLast(5)) : $0 }) {
      let lock = parent.appending(path: name + ".lock").path
      let descriptor = open(lock, O_RDWR | O_EXLOCK | O_NONBLOCK)
      // 잠금 파일이 없는 폴더는 지운다(폴더보다 잠금을 먼저 만든다). 다른 이유로 열지 못하면 누가 쓰는 중이다.
      if descriptor < 0 && errno != ENOENT { continue }
      try? FileManager.default.removeItem(at: parent.appending(path: name))
      if descriptor >= 0 {
        unlink(lock)
        close(descriptor)
      }
    }
  }

  static func lease(in parent: URL) throws -> Lease {
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    guard let parentLock = lockParent(parent) else { throw CocoaError(.fileWriteUnknown) }
    defer { close(parentLock) }
    removeUnlockedLeftovers(in: parent)
    let name = UUID().uuidString
    let lock = parent.appending(path: name + ".lock")
    let descriptor = open(lock.path, O_CREAT | O_EXCL | O_RDWR | O_EXLOCK, 0o600)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let folder = parent.appending(path: name, directoryHint: .isDirectory)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    } catch {
      unlink(lock.path)
      close(descriptor)
      throw error
    }
    return Lease(folder: folder, lock: lock, descriptor: descriptor)
  }

  /// 부모 폴더가 없으면 지울 것도 없으니 nil.
  private static func lockParent(_ parent: URL) -> Int32? {
    let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_EXLOCK)
    return descriptor >= 0 ? descriptor : nil
  }

  private static func remove(_ lease: Lease) {
    try? FileManager.default.removeItem(at: lease.folder)
    unlink(lease.lock.path)
    close(lease.descriptor)
  }
}
