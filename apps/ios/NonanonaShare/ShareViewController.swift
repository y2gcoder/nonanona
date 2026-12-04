import ReceiptImport
import UIKit
import UniformTypeIdentifiers

/// 사진 앱·파일 앱의 공유 메뉴에서 영수증 사진과 PDF를 받아 App Group의 초안 폴더에 담는다.
/// PDF는 여기서 쪽마다 사진으로 그려 담고 원본은 남기지 않는다. 로그인과 네트워크 없이 끝난다. 읽기(OCR)는 앱에서 한다.
final class ShareViewController: UIViewController {
  private static let appGroup = "group.app.nonanona"
  /// 받은 파일의 복사본을 담는 동안만 두는 곳. 담기가 끝나면 완료를 알리기 전에 지운다.
  private static let copies = FileManager.default.temporaryDirectory.appending(
    path: "shared", directoryHint: .isDirectory)
  private let status = UILabel()
  /// 담지 못한 파일을 알린 뒤에는 단추가 "닫기"가 된다.
  private var finished = false
  private lazy var save: UIButton = {
    var configuration = UIButton.Configuration.filled()
    configuration.title = "초안에 담기"
    let button = UIButton(configuration: configuration)
    button.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        finished ? extensionContext?.completeRequest(returningItems: nil) : saveDraft()
      }, for: .primaryActionTriggered)
    return button
  }()

  override func viewDidLoad() {
    super.viewDidLoad()
    // 지난번 확장이 담는 도중 끝나 남긴 복사본(PDF 원본일 수 있다)과 그리던 PDF 쪽을 지운다.
    TransientFolder.removeLeftovers(in: Self.copies)
    (try? ReceiptDraftStore.inAppGroup(Self.appGroup))?.removeLeftoverPages()
    view.backgroundColor = .systemBackground
    let heading = UILabel()
    heading.text = "영수증 초안에 담기"
    heading.font = .preferredFont(forTextStyle: .headline)
    heading.adjustsFontForContentSizeCategory = true
    status.text = Self.intro(providers())
    status.font = .preferredFont(forTextStyle: .body)
    status.adjustsFontForContentSizeCategory = true
    status.numberOfLines = 0
    status.accessibilityIdentifier = "share-status"
    save.accessibilityIdentifier = "share-save"
    save.configuration?.baseBackgroundColor = .label
    save.configuration?.baseForegroundColor = .systemBackground
    let cancel = UIButton(
      configuration: .plain(),
      primaryAction: UIAction(title: "취소") { [weak self] _ in
        self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
      })
    cancel.configuration?.baseForegroundColor = .label
    let stack = UIStackView(arrangedSubviews: [heading, status, save, cancel])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
    ])
  }

  private func providers() -> [NSItemProvider] {
    (extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? [])
      .flatMap { $0.attachments ?? [] }
  }

  private static func intro(_ providers: [NSItemProvider]) -> String {
    let pdfs = providers.filter(SharedAttachments.isPDF).count
    let photos = providers.filter(SharedAttachments.isPhoto).count
    guard pdfs > 0 else { return "사진 \(photos)장을 이 기기의 초안에 저장해요. 로그인하지 않아도 돼요." }
    let what = photos > 0 ? "사진 \(photos)장과 PDF \(pdfs)개" : "PDF \(pdfs)개"
    return "\(what)를 이 기기의 초안에 저장해요. PDF는 쪽마다 사진 한 장이 돼요. 로그인하지 않아도 돼요."
  }

  private func saveDraft() {
    let providers = providers()
    guard !providers.isEmpty else { return }
    save.isEnabled = false
    status.text = "초안에 담는 중…"
    Task {
      do {
        let store = try ReceiptDraftStore.inAppGroup(Self.appGroup)
        // 복사본은 이 안에서만 있고, 완료를 알리기 전에 지워진다.
        let outcome = try await TransientFolder.using(in: Self.copies) { folder in
          let files = try await SharedAttachments.files(from: providers, copyingInto: folder)
          // 쪽을 그리는 동안 화면이 멈추지 않게 주 스레드 밖에서 담는다.
          return try await Task.detached { try store.importFiles(files, source: .share) }.value
        }
        guard let notice = outcome.skippedNotice else {
          extensionContext?.completeRequest(returningItems: nil)
          return
        }
        let saved = outcome.pageCount > 0 ? "사진 \(outcome.pageCount)장을 초안에 담았어요. " : ""
        finish(saved + notice)
      } catch ReceiptDraftError.photoCount {
        finish("사진은 한 번에 \(ReceiptDraftStore.maxImportPages)장까지 담을 수 있어요.")
      } catch {
        status.text = "초안에 담지 못했어요. 다시 시도해 주세요."
        save.isEnabled = true
      }
    }
  }

  /// 담지 못한 것을 알리고 단추를 "닫기"로 바꾼다.
  private func finish(_ message: String) {
    status.text = message
    finished = true
    save.configuration?.title = "닫기"
    save.isEnabled = true
  }
}
