import SwiftUI
import UniformTypeIdentifiers

public struct BookReaderRootView: View {
    @ObservedObject public var libraryStore: LibraryStore
    @ObservedObject public var speechController: SpeechController

    @ViewState private var showingFileImporter = false
    @ViewState private var isDropTargeted = false
    @Environment(\.scenePhase) private var scenePhase

    public init(
        libraryStore: LibraryStore,
        speechController: SpeechController
    ) {
        self.libraryStore = libraryStore
        self.speechController = speechController
    }

    public var body: some View {
        NavigationSplitView {
            LibrarySidebarView(
                libraryStore: libraryStore,
                onImportTapped: { showingFileImporter = true }
            )
            .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            if let selectedBook = libraryStore.selectedBook {
                ReaderWorkspaceView(
                    book: selectedBook,
                    libraryStore: libraryStore,
                    speechController: speechController
                )
            } else {
                emptyDetailView
            }
        }
        .preferredColorScheme(libraryStore.theme.preferredColorScheme)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                libraryStore.importPDFs(from: urls, folderID: libraryStore.selectedFolderFilter.folderID)
            case .failure(let error):
                libraryStore.lastErrorMessage = error.localizedDescription
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    .padding(12)
                    .overlay {
                        Label("Drop PDF to Add to Library", systemImage: "arrow.down.doc.fill")
                            .font(.title3.weight(.semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        .alert(
            "Import Error",
            isPresented: Binding(
                get: { libraryStore.lastErrorMessage != nil },
                set: { if !$0 { libraryStore.lastErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                libraryStore.lastErrorMessage = nil
            }
        } message: {
            Text(libraryStore.lastErrorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookReaderImportPDFRequested)) { _ in
            showingFileImporter = true
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "pdf" {
                libraryStore.importPDFs(from: [url])
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                libraryStore.refreshFromSyncFolder()
            }
        }
    }

    private var emptyDetailView: some View {
        VStack(spacing: 18) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 56))
                .foregroundStyle(libraryStore.theme.accentColor)

            Text("Book Reader")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(libraryStore.theme.primaryTextColor)

            Text("Upload any PDF book to read comfortably with Light, Sepia, or Dark themes, listen aloud with adjustable speed, and save bookmarks.")
                .font(.body)
                .foregroundStyle(libraryStore.theme.secondaryTextColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            Button {
                showingFileImporter = true
            } label: {
                Label("Upload PDF Files", systemImage: "doc.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("You can also drag and drop PDF files anywhere onto this window.")
                .font(.caption)
                .foregroundStyle(libraryStore.theme.secondaryTextColor)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(libraryStore.theme.canvasBackgroundColor)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    }
                    guard let fileURL = resolvedURL,
                          fileURL.pathExtension.lowercased() == "pdf" else {
                        return
                    }
                    Task { @MainActor in
                        libraryStore.importPDFs(from: [fileURL], folderID: libraryStore.selectedFolderFilter.folderID)
                    }
                }
            }
        }
        return accepted
    }
}

public extension Notification.Name {
    static let bookReaderImportPDFRequested = Notification.Name("BookReader.importPDFRequested")
    static let bookReaderZoomInRequested = Notification.Name("BookReader.zoomInRequested")
    static let bookReaderZoomOutRequested = Notification.Name("BookReader.zoomOutRequested")
    static let bookReaderZoomFitRequested = Notification.Name("BookReader.zoomFitRequested")
}
