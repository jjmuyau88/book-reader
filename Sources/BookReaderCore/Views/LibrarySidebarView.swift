import SwiftUI
import UniformTypeIdentifiers

public struct LibrarySidebarView: View {
    @ObservedObject public var libraryStore: LibraryStore
    public let onImportTapped: () -> Void

    @ViewState private var searchText = ""
    @ViewState private var showingSyncSheet = false

    public init(
        libraryStore: LibraryStore,
        onImportTapped: @escaping () -> Void
    ) {
        self.libraryStore = libraryStore
        self.onImportTapped = onImportTapped
    }

    private var filteredBooks: [Book] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return libraryStore.books }
        return libraryStore.books.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
                || $0.originalFileName.localizedCaseInsensitiveContains(query)
        }
    }

    public var body: some View {
        Group {
            if libraryStore.books.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Your Library is Empty")
                        .font(.headline)
                    Text("Upload PDF books to read and listen on Mac, iPad, and iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        onImportTapped()
                    } label: {
                        Label("Upload PDF", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        showingSyncSheet = true
                    } label: {
                        Label(
                            libraryStore.isSyncEnabled ? "iCloud Sync Settings" : "Sync via iCloud Drive…",
                            systemImage: libraryStore.isSyncEnabled ? "checkmark.icloud" : "icloud"
                        )
                    }
                    .buttonStyle(.bordered)
                }
                .padding(24)
            } else {
                List(selection: $libraryStore.selectedBookID) {
                    ForEach(filteredBooks) { book in
                        BookRowView(
                            book: book,
                            thumbnail: libraryStore.loadThumbnailImage(for: book),
                            needsCloudDownload: libraryStore.isSyncEnabled && !libraryStore.isPDFDownloaded(for: book)
                        )
                        .tag(book.id)
                        .contextMenu {
                            Button(role: .destructive) {
                                libraryStore.deleteBook(book)
                            } label: {
                                Label("Remove Book", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete { offsets in
                        let targets = offsets.map { filteredBooks[$0] }
                        for book in targets {
                            libraryStore.deleteBook(book)
                        }
                    }
                }
                .searchable(text: $searchText, prompt: "Filter books")
            }
        }
        .safeAreaInset(edge: .bottom) {
            syncFooterBar
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingSyncSheet = true
                } label: {
                    Label(
                        libraryStore.isSyncEnabled ? "iCloud Sync" : "Set Up Sync",
                        systemImage: libraryStore.isSyncEnabled ? "checkmark.icloud.fill" : "icloud"
                    )
                }
                .help(libraryStore.isSyncEnabled ? "Synced with \(libraryStore.syncFolderName ?? "Folder")" : "Set up iCloud Drive Sync Folder")

                Button {
                    onImportTapped()
                } label: {
                    Label("Upload PDF", systemImage: "plus")
                }
                .help("Upload PDF files")
            }
        }
        .sheet(isPresented: $showingSyncSheet) {
            SyncSettingsSheetView(libraryStore: libraryStore)
        }
    }

    private var syncFooterBar: some View {
        HStack(spacing: 8) {
            Button {
                showingSyncSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: libraryStore.isSyncEnabled ? "checkmark.icloud.fill" : "icloud")
                        .foregroundStyle(libraryStore.isSyncEnabled ? Color.accentColor : Color.secondary)
                        .font(.caption)

                    if let folderName = libraryStore.syncFolderName {
                        Text("Synced · \(folderName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Set Up iCloud Drive Sync…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            if libraryStore.isSyncEnabled {
                Button {
                    libraryStore.refreshFromSyncFolder()
                } label: {
                    if libraryStore.isSyncing {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(libraryStore.isSyncing)
                .help("Refresh library from sync folder")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

private struct SyncSettingsSheetView: View {
    @ObservedObject var libraryStore: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @ViewState private var showingFolderPicker = false
    @ViewState private var pickerErrorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    statusCard

                    VStack(alignment: .leading, spacing: 10) {
                        Text("How Free Sync Works")
                            .font(.headline)

                        syncStepRow(
                            number: "1",
                            text: "Create or pick a folder inside **iCloud Drive** (for example, `iCloud Drive → BookReader`)."
                        )
                        syncStepRow(
                            number: "2",
                            text: "Choose that **same folder** once on your Mac, iPad, and iPhone."
                        )
                        syncStepRow(
                            number: "3",
                            text: "Your PDFs, reading positions, and bookmarks stay in sync automatically whenever you open Book Reader."
                        )
                    }
                    .padding(14)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if let pickerErrorMessage {
                        Label(pickerErrorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    VStack(spacing: 10) {
                        Button {
                            pickerErrorMessage = nil
                            showingFolderPicker = true
                        } label: {
                            Label(
                                libraryStore.isSyncEnabled ? "Change Sync Folder…" : "Choose Sync Folder…",
                                systemImage: "folder.badge.plus"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        if libraryStore.isSyncEnabled {
                            Button {
                                libraryStore.refreshFromSyncFolder()
                            } label: {
                                Label(
                                    libraryStore.isSyncing ? "Syncing…" : "Sync Now",
                                    systemImage: "arrow.clockwise"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(libraryStore.isSyncing)

                            Button(role: .destructive) {
                                libraryStore.clearSyncFolder(keepLocalCopy: true)
                            } label: {
                                Label("Disconnect Sync Folder (Keep Local Copy)", systemImage: "icloud.slash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(18)
            }
            .navigationTitle("iCloud Drive Sync")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 470)
        #endif
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    try libraryStore.setSyncFolder(to: url)
                    pickerErrorMessage = nil
                } catch {
                    pickerErrorMessage = error.localizedDescription
                }
            case .failure(let error):
                pickerErrorMessage = error.localizedDescription
            }
        }
    }

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: libraryStore.isSyncEnabled ? "checkmark.icloud.fill" : "internaldrive")
                .font(.title2)
                .foregroundStyle(libraryStore.isSyncEnabled ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 4) {
                if let folderName = libraryStore.syncFolderName {
                    Text("Synced to \(folderName)")
                        .font(.headline)
                    if let lastSyncedAt = libraryStore.lastSyncedAt {
                        Text("Last synced \(lastSyncedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let status = libraryStore.syncStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("On This Device Only")
                        .font(.headline)
                    Text("Books are stored locally. Choose a shared folder in iCloud Drive or Files to sync across devices for free.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            (libraryStore.isSyncEnabled ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func syncStepRow(number: String, text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.accentColor, in: Circle())

            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }
}

private struct BookRowView: View {
    let book: Book
    let thumbnail: PlatformImage?
    let needsCloudDownload: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            coverView
                .frame(width: 42, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 4) {
                    Text(book.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    if needsCloudDownload {
                        Spacer(minLength: 2)
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Stored in iCloud Drive — downloads automatically when opened")
                    }
                }

                if let author = book.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                ProgressView(value: book.progress)
                    .progressViewStyle(.linear)

                HStack(spacing: 6) {
                    Text("Page \(book.lastPageIndex + 1) of \(max(book.pageCount, 1))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    if !book.bookmarks.isEmpty {
                        Label("\(book.bookmarks.count)", systemImage: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                    }

                    Text(book.progressPercentageText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var coverView: some View {
        if let thumbnail {
            #if os(macOS)
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
            #elseif os(iOS)
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
            #endif
        } else {
            ZStack {
                Color.accentColor.opacity(0.14)
                Image(systemName: "doc.richtext")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}
