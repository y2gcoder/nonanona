import PhotosUI
import ReceiptImport
import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
  @Bindable var model: AppModel
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var pickedItems: [PhotosPickerItem] = []
  @State private var pickingPDF = false
  private let barPlacement = BottomBarPlacement()

  var body: some View {
    // 고른 행은 모델의 selection으로만 나타낸다. 넓은 창에서는 고른 행이 강조되고, 좁은 창에서는 그 화면이 위에 쌓인다.
    List(selection: $model.selection) {
      account.plainListRow(vertical: Spacing.s)

      if !model.drafts.isEmpty {
        SummaryCard(
          label: "영수증 초안", amount: "사진 \(model.drafts.reduce(0) { $0 + $1.photoFileNames.count })장",
          detail: "기기에만 저장됨 · 초안 \(model.drafts.count)개"
        ) {
          PlaneFriend(art: .onSky, size: 64)
        }
        .plainListRow(vertical: Spacing.s)
      }

      // 띠는 화면당 둘까지다. 초대와 여행방은 같은 묶음(여행방)이라 띠 하나 아래에 둔다.
      if model.pendingInvite != nil || model.session != nil {
        band
      }
      if model.pendingInvite != nil {
        sectionTitle("초대")
        PendingInviteCard { model.selection = .invite }.plainListRow()
      }
      if model.session != nil {
        TripListSection(trips: model.rooms.tripList, failure: model.rooms.listFailure, onOpen: model.openTrip)
      }

      band
      sectionTitle("영수증 초안")
      if model.loaded && model.drafts.isEmpty {
        DraftsEmptyView().plainListRow(vertical: Spacing.s)
      }
      ForEach(model.drafts) { draft in
        NavigationLink(value: Route.draft(draft.id)) {
          DraftRow(draft: draft, firstPhoto: model.graph.drafts.photoURLs(of: draft).first)
        }
        .accessibilityIdentifier("draft-row")
        .plainListRow(selected: model.selection == .draft(draft.id))
      }
      if barPlacement.inline {
        importBar(pinned: false).plainListRow(edgeToEdge: true, vertical: Spacing.s)
      }
    }
    // 분할 보기의 사이드바 기본 모양(sidebar) 대신 디자인의 흰 바탕 목록을 쓴다.
    .plainDesignList()
    .accessibilityIdentifier("home-screen")
    .adaptiveContentMargins()
    .navigationTitle("노나노나")
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !barPlacement.inline { importBar(pinned: true) }
    }
    .fileImporter(
      isPresented: $pickingPDF, allowedContentTypes: [.pdf], allowsMultipleSelection: true
    ) { result in
      guard case .success(let urls) = result else { return }
      let opened = urls.filter { $0.startAccessingSecurityScopedResource() }
      model.importFiles(urls.map { .pdf($0) }, source: .picker) {
        for url in opened { url.stopAccessingSecurityScopedResource() }
      }
    }
    .onChange(of: pickedItems) { _, items in
      guard !items.isEmpty else { return }
      pickedItems = []
      Task { await importPicked(items) }
    }
    .alert("사진을 초안에 담지 못했어요. 다시 시도해 주세요.", isPresented: $model.importFailed) {
      Button("확인", role: .cancel) {}
    }
    .alert(
      "일부 파일을 담지 못했어요",
      isPresented: Binding(get: { model.importNotice != nil }, set: { if !$0 { model.importNotice = nil } })
    ) {
      Button("확인", role: .cancel) {}
    } message: {
      Text(model.importNotice ?? "")
    }
  }

  private func importBar(pinned: Bool) -> some View {
    BottomBar(pinned: pinned) {
      if model.importing {
        BottomBarNote(text: "PDF를 사진으로 바꾸는 중…")
      } else {
        // PDF는 쪽마다 사진 한 장이 되어 사진과 같은 초안에 담긴다.
        Button("PDF 파일 고르기") { pickingPDF = true }
          .buttonStyle(.textAction)
          .accessibilityIdentifier("pick-pdfs")
      }
    } action: {
      PhotosPicker(
        selection: $pickedItems, maxSelectionCount: ReceiptDraftStore.maxImportPages, matching: .images
      ) {
        if dynamicTypeSize.isAccessibilitySize {
          Text("사진 고르기").fixedSize(horizontal: false, vertical: true)
        } else {
          Label("사진 고르기", systemImage: "photo.fill")
        }
      }
      .accessibilityIdentifier("pick-photos")
    }
  }

  @ViewBuilder private var account: some View {
    if let session = model.session {
      StatusLabel("로그인됨 · \(session.displayName)", role: .positive)
        .accessibilityIdentifier("account-status")
    } else {
      HStack {
        StatusLabel("로그인 안 됨", role: .neutral)
          .accessibilityIdentifier("account-status")
        Spacer()
        // 초대 없이도 참여한 여행방을 보려면 로그인한다.
        Button("로그인", action: model.showLogin)
          .buttonStyle(.textAction)
          .accessibilityIdentifier("home-login")
      }
    }
  }

  private var band: some View { SectionBand().plainListRow(edgeToEdge: true, vertical: Spacing.s) }

  private func sectionTitle(_ title: String) -> some View {
    SectionTitle(title).plainListRow(vertical: Spacing.s)
  }

  private func importPicked(_ items: [PhotosPickerItem]) async {
    var files: [IncomingFile] = []
    for item in items {
      guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
      let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "img"
      files.append(.photo(IncomingPhoto(fileExtension: ext, content: .data(data))))
    }
    model.importFiles(files, source: .picker)
  }
}
