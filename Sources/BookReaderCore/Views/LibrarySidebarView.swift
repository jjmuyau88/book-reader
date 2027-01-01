import SwiftUI
import UniformTypeIdentifiers

public struct LibrarySidebarView: View {
    @ObservedObject public var libraryStore: LibraryStore
    public let onImportTapped: () -> Void

    @ViewState private var searchText = ""
    @ViewState private var showingSyncSheet = false
    @ViewState private var showingManageFoldersSheet = false
    @ViewState private var showingNewFolderAlert = false
    @ViewState private var newFolderName = ""
    @ViewState private var pendingMoveBookID: UUID?
    @ViewState private var folderToRename: BookFolder?
    @ViewState private var renameFolderText = ""
    @ViewState private var folderToDelete: BookFolder?

    public init(
        libraryStore: LibraryStore,
        onImportTapped: @escaping () -> Void
    ) {
        self.libraryStore = libraryStore
        self.onImportTapped = onImportTapped
    }

    private var filteredBooks: [Book] {
        libraryStore.filteredBooks(
            searchText: searchText,
            folderFilter: libraryStore.selectedFolderFilter
        )
    }

    private var activeFilterTitle: String {
        switch libraryStore.selectedFolderFilter {
        case .all:
            return "All Books"
        case .unfiled:
            return "Unfiled"
        case .folder(let id):
            return libraryStore.folderName(for: id) ?? "Folder"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !libraryStore.books.isEmpty || !libraryStore.folders.isEmpty {
                folderFilterBar
                Divider()
            }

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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else if filteredBooks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "folder" : "magnifyingglass")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)

                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No Matching Books")
                                .font(.headline)
                            Text("No books match \"\(searchText)\" in \(activeFilterTitle).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        } else {
                            Text("No Books in \(activeFilterTitle)")
                                .font(.headline)
                            Text("Upload a PDF here or move any book into this folder from its folder menu.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }

                        HStack(spacing: 10) {
                            if libraryStore.selectedFolderFilter != .all || !searchText.isEmpty {
                                Button("Show All Books") {
                                    libraryStore.selectedFolderFilter = .all
                                    searchText = ""
                                }
                                .buttonStyle(.bordered)
                            }

                            if case .folder = libraryStore.selectedFolderFilter {
                                Button {
                                    onImportTapped()
                                } label: {
                                    Label("Upload PDF", systemImage: "plus")
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    List(selection: $libraryStore.selectedBookID) {
                        ForEach(filteredBooks) { book in
                            BookRowView(
                                book: book,
                                thumbnail: libraryStore.loadThumbnailImage(for: book),
                                folderName: libraryStore.selectedFolderFilter == .all ? libraryStore.folderName(for: book.folderID) : nil,
                                needsCloudDownload: libraryStore.isSyncEnabled && !libraryStore.isPDFDownloaded(for: book),
                                folders: libraryStore.folders,
                                onMoveToFolder: { targetFolderID in
                                    libraryStore.moveBook(book.id, toFolder: targetFolderID)
                                },
                                onCreateFolderForBook: {
                                    promptNewFolder(for: book.id)
                                }
                            )
                            .tag(book.id)
                            .contextMenu {
                                Menu {
                                    moveBookMenuContent(for: book)
                                } label: {
                                    Label("Move to Folder", systemImage: "folder")
                                }

                                Divider()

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
                }
            }
        }
        .searchable(text: $searchText, prompt: "Filter books")
        .safeAreaInset(edge: .bottom) {
            syncFooterBar
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    promptNewFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("Create a folder to organize books")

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
        .sheet(isPresented: $showingManageFoldersSheet) {
            ManageFoldersSheetView(libraryStore: libraryStore)
        }
        .alert("New Folder", isPresented: $showingNewFolderAlert) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") {
                if let created = libraryStore.createFolder(named: newFolderName) {
                    if let bookID = pendingMoveBookID {
                        libraryStore.moveBook(bookID, toFolder: created.id)
                    } else {
                        libraryStore.selectedFolderFilter = .folder(created.id)
                    }
                }
                newFolderName = ""
                pendingMoveBookID = nil
            }
            Button("Cancel", role: .cancel) {
                newFolderName = ""
                pendingMoveBookID = nil
            }
        } message: {
            Text(pendingMoveBookID == nil ? "Enter a name for your new book folder." : "Create a folder and move the selected book into it.")
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { folderToRename != nil },
                set: { if !$0 { folderToRename = nil } }
            )
        ) {
            TextField("Folder name", text: $renameFolderText)
            Button("Save") {
                if let target = folderToRename {
                    libraryStore.renameFolder(target.id, to: renameFolderText)
                }
                folderToRename = nil
                renameFolderText = ""
            }
            Button("Cancel", role: .cancel) {
                folderToRename = nil
                renameFolderText = ""
            }
        }
        .alert(
            "Delete Folder?",
            isPresented: Binding(
                get: { folderToDelete != nil },
                set: { if !$0 { folderToDelete = nil } }
            )
        ) {
            Button("Delete Folder", role: .destructive) {
                if let target = folderToDelete {
                    libraryStore.deleteFolder(target.id)
                }
                folderToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                folderToDelete = nil
            }
        } message: {
            if let target = folderToDelete {
                Text("Delete \"\(target.name)\"? The books inside will stay in your library under All Books.")
            }
        }
    }

    private func promptNewFolder(for bookID: UUID? = nil) {
        pendingMoveBookID = bookID
        newFolderName = ""
        showingNewFolderAlert = true
    }

    private var folderFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                folderChip(
                    title: "All",
                    systemImage: "books.vertical",
                    count: libraryStore.bookCount(for: .all),
                    isSelected: libraryStore.selectedFolderFilter == .all
                ) {
                    libraryStore.selectedFolderFilter = .all
                }

                ForEach(libraryStore.folders) { folder in
                    folderChip(
                        title: folder.name,
                        systemImage: "folder",
                        count: libraryStore.bookCount(for: .folder(folder.id)),
                        isSelected: libraryStore.selectedFolderFilter == .folder(folder.id)
                    ) {
                        libraryStore.selectedFolderFilter = .folder(folder.id)
                    }
                    .contextMenu {
                        Button {
                            folderToRename = folder
                            renameFolderText = folder.name
                        } label: {
                            Label("Rename Folder…", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            folderToDelete = folder
                        } label: {
                            Label("Delete Folder", systemImage: "trash")
                        }
                    }
                }

                let unfiledCount = libraryStore.bookCount(for: .unfiled)
                if !libraryStore.folders.isEmpty && unfiledCount > 0 {
                    folderChip(
                        title: "Unfiled",
                        systemImage: "tray",
                        count: unfiledCount,
                        isSelected: libraryStore.selectedFolderFilter == .unfiled
                    ) {
                        libraryStore.selectedFolderFilter = .unfiled
                    }
                }

                Button {
                    promptNewFolder()
                } label: {
                    Label("New", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Create a new folder")

                if !libraryStore.folders.isEmpty {
                    Button {
                        showingManageFoldersSheet = true
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Manage folders (rename or delete)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func folderChip(
        title: String,
        systemImage: String,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(isSelected ? 0.85 : 0.65)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isSelected ? Color.accentColor : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func moveBookMenuContent(for book: Book) -> some View {
        Button {
            libraryStore.moveBook(book.id, toFolder: nil)
        } label: {
            if book.folderID == nil {
                Label("No Folder (Unfiled)", systemImage: "checkmark")
            } else {
                Text("No Folder (Unfiled)")
            }
        }

        if !libraryStore.folders.isEmpty {
            Divider()
            ForEach(libraryStore.folders) { folder in
                Button {
                    libraryStore.moveBook(book.id, toFolder: folder.id)
                } label: {
                    if book.folderID == folder.id {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Label(folder.name, systemImage: "folder")
                    }
                }
            }
        }

        Divider()

        Button {
            promptNewFolder(for: book.id)
        } label: {
            Label("New Folder…", systemImage: "folder.badge.plus")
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

private struct ManageFoldersSheetView: View {
    @ObservedObject var libraryStore: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @ViewState private var newFolderName = ""
    @ViewState private var editingFolder: BookFolder?
    @ViewState private var editedName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Create Folder") {
                    HStack(spacing: 8) {
                        TextField("New folder name", text: $newFolderName)
                            .onSubmit(createNewFolder)

                        Button("Add") {
                            createNewFolder()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Your Folders") {
                    if libraryStore.folders.isEmpty {
                        Text("No folders yet. Create one above to group your books.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(libraryStore.folders) { folder in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(Color.accentColor)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name)
                                        .font(.body)
                                    let count = libraryStore.bookCount(for: .folder(folder.id))
                                    Text("\(count) book\(count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button {
                                    editingFolder = folder
                                    editedName = folder.name
                                } label: {
                                    Image(systemName: "pencil")
                                }
                                .buttonStyle(.borderless)
                                .help("Rename Folder")

                                Button(role: .destructive) {
                                    libraryStore.deleteFolder(folder.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("Delete Folder")
                            }
                        }
                    }
                }

                Section {
                    Text("Deleting a folder never deletes your PDFs — books inside remain in All Books.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Manage Folders")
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
        .frame(minWidth: 380, idealWidth: 420, minHeight: 360, idealHeight: 420)
        #endif
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { editingFolder != nil },
                set: { if !$0 { editingFolder = nil } }
            )
        ) {
            TextField("Folder name", text: $editedName)
            Button("Save") {
                if let target = editingFolder {
                    libraryStore.renameFolder(target.id, to: editedName)
                }
                editingFolder = nil
                editedName = ""
            }
            Button("Cancel", role: .cancel) {
                editingFolder = nil
                editedName = ""
            }
        }
    }

    private func createNewFolder() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = libraryStore.createFolder(named: trimmed)
        newFolderName = ""
    }
}

private struct BookRowView: View {
    let book: Book
    let thumbnail: PlatformImage?
    let folderName: String?
    let needsCloudDownload: Bool
    let folders: [BookFolder]
    let onMoveToFolder: (UUID?) -> Void
    let onCreateFolderForBook: () -> Void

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

                    Spacer(minLength: 2)

                    if needsCloudDownload {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Stored in iCloud Drive — downloads automatically when opened")
                    }

                    Menu {
                        Button {
                            onMoveToFolder(nil)
                        } label: {
                            if book.folderID == nil {
                                Label("No Folder (Unfiled)", systemImage: "checkmark")
                            } else {
                                Text("No Folder (Unfiled)")
                            }
                        }

                        if !folders.isEmpty {
                            Divider()
                            ForEach(folders) { folder in
                                Button {
                                    onMoveToFolder(folder.id)
                                } label: {
                                    if book.folderID == folder.id {
                                        Label(folder.name, systemImage: "checkmark")
                                    } else {
                                        Label(folder.name, systemImage: "folder")
                                    }
                                }
                            }
                        }

                        Divider()

                        Button {
                            onCreateFolderForBook()
                        } label: {
                            Label("New Folder…", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Image(systemName: book.folderID == nil ? "folder.badge.plus" : "folder.fill")
                            .font(.caption)
                            .foregroundStyle(book.folderID == nil ? Color.secondary : Color.accentColor)
                            .padding(3)
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                    .fixedSize()
                    .help("Move to Folder")
                }

                if let author = book.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let folderName, !folderName.isEmpty {
                    Label(folderName, systemImage: "folder.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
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
