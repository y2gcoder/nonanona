import Darwin
import Foundation
import ReceiptImport

// 앱과 공유 확장처럼 두 프로세스가 같은 부모 폴더를 쓴다. 한쪽은 가져오기 폴더를 빌려 쓰고, 다른 쪽은 시작 정리를 쉬지 않고 돈다.
// 정리가 살아 있는 폴더나 그 잠금 파일을 지우면 실패로 센다.
let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--clean" {
  let parent = URL(filePath: arguments[2], directoryHint: .isDirectory)
  while true { TransientFolder.removeLeftovers(in: parent) }
}

let rounds = arguments.count > 1 ? Int(arguments[1]) ?? 0 : 20000
guard rounds > 0 else {
  print("사용법: transient-folder-race [회수]")
  exit(2)
}
let parent = FileManager.default.temporaryDirectory.appending(
  path: "transient-race-\(UUID().uuidString)", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

let cleaner = Process()
cleaner.executableURL = Bundle.main.executableURL
cleaner.arguments = ["--clean", parent.path]
try cleaner.run()

let page = Data(repeating: 0x89, count: 64 * 1024)
var failures: [String] = []
for round in 1...rounds {
  do {
    try TransientFolder.using(in: parent) { folder in
      let lock = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".lock")
      guard FileManager.default.fileExists(atPath: lock.path) else { throw LostLock() }
      try page.write(to: folder.appending(path: "page.png"))
      guard FileManager.default.fileExists(atPath: lock.path) else { throw LostLock() }
    }
  } catch {
    failures.append("\(round)회째: \(error)")
  }
}
cleaner.terminate()
cleaner.waitUntilExit()
try? FileManager.default.removeItem(at: parent)

print("\(rounds)회 중 실패 \(failures.count)회")
failures.prefix(5).forEach { print($0) }
exit(failures.isEmpty ? 0 : 1)

struct LostLock: Error {}
