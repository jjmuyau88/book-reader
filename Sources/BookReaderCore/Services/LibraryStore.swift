import Foundation
import PDFKit
import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

public enum LibraryError: LocalizedError {
    case invalidPDF(String)
    case copyFailed(String)
    case syncFolderUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPDF(let name):
            return "Could not open \"\(name)\" as a valid PDF document."
        case .copyFailed(let message):
            return "Failed to save PDF to library: \(message)"
        case .syncFolderUnavailable(let message):
            return "Could not access sync folder: \(message)"
        }
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    @Published public private(set) var books: [Book] = []
    @Published public private(set) var folders: [BookFolder] = []
    @Published public var selectedFolderFilter: LibraryFolderFilter = .all
    @Published public var selectedBookID: UUID?
    @Published public var theme: ReadingTheme {
        didSet { userDefaults.set(theme.rawValue, forKey: Keys.theme) }
    }
    @Published public var invertPDFInDarkMode: Bool {
        didSet { userDefaults.set(invertPDFInDarkMode, forKey: Keys.invertPDFInDarkMode) }
    }
    @Published public var lastErrorMessage: String?

    @Published public private(set) var syncFolderURL: URL?
    @Published public private(set) var syncFolderName: String?
    @Published public private(set) var lastSyncedAt: Date?
    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var syncStatusMessage: String?

    public let localStorageDirectory: URL
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private var accessedSyncFolderURL: URL?
    private var deletedBookTimestamps: [UUID: Date] = [:]
    private var deletedFolderTimestamps: [UUID: Date] = [:]

    public var storageDirectory: URL {
        syncFolderURL ?? localStorageDirectory
    }

    public var isSyncEnabled: Bool {
        syncFolderURL != nil
    }

    private var booksDirectory: URL {
        storageDirectory.appendingPathComponent("Books", isDirectory: true)
    }

    private var thumbnailsDirectory: URL {
        storageDirectory.appendingPathComponent("Thumbnails", isDirectory: true)
    }

    private var libraryFileURL: URL {
        storageDirectory.appendingPathComponent("library.json", isDirectory: false)
    }

    private var deletedBooksFileURL: URL {
        storageDirectory.appendingPathComponent("deleted_books.json", isDirectory: false)
    }

    private var foldersFileURL: URL {
        storageDirectory.appendingPathComponent("folders.json", isDirectory: false)
    }

    private var deletedFoldersFileURL: URL {
        storageDirectory.appendingPathComponent("deleted_folders.json", isDirectory: false)
    }

    private enum Keys {
        static let theme = "BookReader.readingTheme"
        static let invertPDFInDarkMode = "BookReader.invertPDFInDarkMode"
        static let syncFolderBookmark = "BookReader.syncFolderBookmark"
        static let syncFolderPath = "BookReader.syncFolderPath"
    }

    public init(
        storageDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) {
        self.userDefaults = userDefaults
        self.fileManager = fileManager

        let resolvedRoot: URL
        if let storageDirectory {
            resolvedRoot = storageDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            resolvedRoot = appSupport.appendingPathComponent("BookReader", isDirectory: true)
        }

        self.localStorageDirectory = resolvedRoot

        if let savedTheme = userDefaults.string(forKey: Keys.theme),
           let parsedTheme = ReadingTheme(rawValue: savedTheme) {
            self.theme = parsedTheme
        } else {
            self.theme = .light
        }

        if userDefaults.object(forKey: Keys.invertPDFInDarkMode) != nil {
            self.invertPDFInDarkMode = userDefaults.bool(forKey: Keys.invertPDFInDarkMode)
        } else {
            self.invertPDFInDarkMode = true
        }

        restoreSyncFolderBookmark()
        ensureDirectoriesExist(in: self.storageDirectory)
        loadLibrary()
    }

    deinit {
        accessedSyncFolderURL?.stopAccessingSecurityScopedResource()
    }

    public var selectedBook: Book? {
        guard let selectedBookID else { return nil }
        return books.first { $0.id == selectedBookID }
    }

    public func pdfURL(for book: Book) -> URL {
        booksDirectory.appendingPathComponent(book.storedFileName, isDirectory: false)
    }

    public func thumbnailURL(for book: Book) -> URL {
        thumbnailsDirectory.appendingPathComponent("\(book.id.uuidString).png", isDirectory: false)
    }

    public func isPDFDownloaded(for book: Book) -> Bool {
        let url = pdfURL(for: book)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           let status = values.ubiquitousItemDownloadingStatus {
            return status == .current || status == .downloaded
        }
        return true
    }

    /// Ensures a synced iCloud Drive PDF is downloaded locally before opening it in PDFKit.
    public func preparePDFForReading(for book: Book, timeoutSeconds: Double = 20) async -> URL? {
        let url = pdfURL(for: book)
        triggerUbiquitousDownloadIfNeeded(at: url)

        if isPDFDownloaded(for: book) {
            return url
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if isPDFDownloaded(for: book) {
                return url
            }
        }

        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// Connects Book Reader to a user-chosen sync folder (e.g. a folder inside iCloud Drive),
    /// migrating and merging existing local books with any books already in that folder.
    public func setSyncFolder(to folderURL: URL) throws {
        let standardized = folderURL.standardizedFileURL
        let granted = standardized.startAccessingSecurityScopedResource()

        do {
            ensureDirectoriesExist(in: standardized)
            // Verify write access right away so read-only folders fail clearly.
            let probeURL = standardized.appendingPathComponent(".bookreader-sync-probe-\(UUID().uuidString)")
            try Data("ok".utf8).write(to: probeURL, options: .atomic)
            try? fileManager.removeItem(at: probeURL)
        } catch {
            if granted {
                standardized.stopAccessingSecurityScopedResource()
            }
            throw LibraryError.syncFolderUnavailable(error.localizedDescription)
        }

        let previousRoot = storageDirectory
        let previousBooks = books
        let previousTombstones = deletedBookTimestamps
        let previousFolders = folders
        let previousFolderTombstones = deletedFolderTimestamps

        // Read whatever already exists in the chosen sync folder (e.g. synced from another device).
        let remoteLibraryURL = standardized.appendingPathComponent("library.json", isDirectory: false)
        let remoteDeletedURL = standardized.appendingPathComponent("deleted_books.json", isDirectory: false)
        let remoteFoldersURL = standardized.appendingPathComponent("folders.json", isDirectory: false)
        let remoteDeletedFoldersURL = standardized.appendingPathComponent("deleted_folders.json", isDirectory: false)
        triggerUbiquitousDownloadIfNeeded(at: remoteLibraryURL)
        triggerUbiquitousDownloadIfNeeded(at: remoteDeletedURL)
        triggerUbiquitousDownloadIfNeeded(at: remoteFoldersURL)
        triggerUbiquitousDownloadIfNeeded(at: remoteDeletedFoldersURL)

        let remoteBooks = readBooks(from: remoteLibraryURL) ?? []
        let remoteTombstones = readTombstones(from: remoteDeletedURL)
        let remoteFolders = readFolders(from: remoteFoldersURL) ?? []
        let remoteFolderTombstones = readTombstones(from: remoteDeletedFoldersURL)

        let mergedFolderTombstones = Self.mergeTombstones(previousFolderTombstones, remoteFolderTombstones)
        let mergedFolders = Self.mergeFolders(
            local: previousFolders,
            remote: remoteFolders,
            tombstones: mergedFolderTombstones
        )
        let mergedTombstones = Self.mergeTombstones(previousTombstones, remoteTombstones)
        let mergedBooks = Self.sanitizeBookFolders(
            books: Self.mergeLibraries(
                local: previousBooks,
                remote: remoteBooks,
                tombstones: mergedTombstones
            ),
            validFolders: mergedFolders
        )

        // Copy any local PDFs & thumbnails into the sync folder so other devices receive them.
        if previousRoot.standardizedFileURL != standardized {
            let previousBooksDir = previousRoot.appendingPathComponent("Books", isDirectory: true)
            let previousThumbsDir = previousRoot.appendingPathComponent("Thumbnails", isDirectory: true)
            let targetBooksDir = standardized.appendingPathComponent("Books", isDirectory: true)
            let targetThumbsDir = standardized.appendingPathComponent("Thumbnails", isDirectory: true)

            for book in mergedBooks {
                let srcPDF = previousBooksDir.appendingPathComponent(book.storedFileName, isDirectory: false)
                let dstPDF = targetBooksDir.appendingPathComponent(book.storedFileName, isDirectory: false)
                if fileManager.fileExists(atPath: srcPDF.path), !fileManager.fileExists(atPath: dstPDF.path) {
                    try? fileManager.copyItem(at: srcPDF, to: dstPDF)
                }

                let thumbName = "\(book.id.uuidString).png"
                let srcThumb = previousThumbsDir.appendingPathComponent(thumbName, isDirectory: false)
                let dstThumb = targetThumbsDir.appendingPathComponent(thumbName, isDirectory: false)
                if fileManager.fileExists(atPath: srcThumb.path), !fileManager.fileExists(atPath: dstThumb.path) {
                    try? fileManager.copyItem(at: srcThumb, to: dstThumb)
                }
            }
        }

        // Release old security scope if replacing a previous sync folder.
        if let oldAccessed = accessedSyncFolderURL, oldAccessed != standardized {
            oldAccessed.stopAccessingSecurityScopedResource()
        }
        accessedSyncFolderURL = granted ? standardized : nil

        saveSyncFolderBookmark(for: standardized)
        syncFolderURL = standardized
        syncFolderName = standardized.lastPathComponent
        deletedBookTimestamps = mergedTombstones
        deletedFolderTimestamps = mergedFolderTombstones
        folders = mergedFolders
        books = mergedBooks
        normalizeSelectedFolderFilter()
        if let currentSelected = selectedBookID, !books.contains(where: { $0.id == currentSelected }) {
            selectedBookID = books.first?.id
        } else if selectedBookID == nil {
            selectedBookID = books.first?.id
        }

        writeBooks(books, to: libraryFileURL)
        writeTombstones(deletedBookTimestamps, to: deletedBooksFileURL)
        writeFolders(folders, to: foldersFileURL)
        if !deletedFolderTimestamps.isEmpty || fileManager.fileExists(atPath: deletedFoldersFileURL.path) {
            writeTombstones(deletedFolderTimestamps, to: deletedFoldersFileURL)
        }
        for book in books {
            triggerUbiquitousDownloadIfNeeded(at: thumbnailURL(for: book))
        }
        lastSyncedAt = Date()
        syncStatusMessage = "Synced \(books.count) book\(books.count == 1 ? "" : "s") with \(standardized.lastPathComponent)"
    }

    /// Disconnects the sync folder and switches back to local on-device storage.
    public func clearSyncFolder(keepLocalCopy: Bool = true) {
        guard let currentSyncRoot = syncFolderURL else { return }

        ensureDirectoriesExist(in: localStorageDirectory)
        if keepLocalCopy {
            let srcBooksDir = currentSyncRoot.appendingPathComponent("Books", isDirectory: true)
            let srcThumbsDir = currentSyncRoot.appendingPathComponent("Thumbnails", isDirectory: true)
            let dstBooksDir = localStorageDirectory.appendingPathComponent("Books", isDirectory: true)
            let dstThumbsDir = localStorageDirectory.appendingPathComponent("Thumbnails", isDirectory: true)

            for book in books {
                let srcPDF = srcBooksDir.appendingPathComponent(book.storedFileName, isDirectory: false)
                let dstPDF = dstBooksDir.appendingPathComponent(book.storedFileName, isDirectory: false)
                if fileManager.fileExists(atPath: srcPDF.path), !fileManager.fileExists(atPath: dstPDF.path) {
                    try? fileManager.copyItem(at: srcPDF, to: dstPDF)
                }

                let thumbName = "\(book.id.uuidString).png"
                let srcThumb = srcThumbsDir.appendingPathComponent(thumbName, isDirectory: false)
                let dstThumb = dstThumbsDir.appendingPathComponent(thumbName, isDirectory: false)
                if fileManager.fileExists(atPath: srcThumb.path), !fileManager.fileExists(atPath: dstThumb.path) {
                    try? fileManager.copyItem(at: srcThumb, to: dstThumb)
                }
            }
            writeBooks(books, to: localStorageDirectory.appendingPathComponent("library.json", isDirectory: false))
            writeTombstones(deletedBookTimestamps, to: localStorageDirectory.appendingPathComponent("deleted_books.json", isDirectory: false))
            writeFolders(folders, to: localStorageDirectory.appendingPathComponent("folders.json", isDirectory: false))
            if !deletedFolderTimestamps.isEmpty {
                writeTombstones(deletedFolderTimestamps, to: localStorageDirectory.appendingPathComponent("deleted_folders.json", isDirectory: false))
            }
        }

        accessedSyncFolderURL?.stopAccessingSecurityScopedResource()
        accessedSyncFolderURL = nil
        userDefaults.removeObject(forKey: Keys.syncFolderBookmark)
        userDefaults.removeObject(forKey: Keys.syncFolderPath)
        syncFolderURL = nil
        syncFolderName = nil
        lastSyncedAt = nil
        syncStatusMessage = nil

        loadLibrary()
    }

    /// Pulls and merges any updates written by another device into the shared sync folder.
    public func refreshFromSyncFolder() {
        guard isSyncEnabled else { return }
        isSyncing = true
        defer { isSyncing = false }

        ensureDirectoriesExist(in: storageDirectory)
        triggerUbiquitousDownloadIfNeeded(at: libraryFileURL)
        triggerUbiquitousDownloadIfNeeded(at: deletedBooksFileURL)
        triggerUbiquitousDownloadIfNeeded(at: foldersFileURL)
        triggerUbiquitousDownloadIfNeeded(at: deletedFoldersFileURL)

        let remoteBooks = readBooks(from: libraryFileURL) ?? []
        let remoteTombstones = readTombstones(from: deletedBooksFileURL)
        let remoteFolders = readFolders(from: foldersFileURL) ?? []
        let remoteFolderTombstones = readTombstones(from: deletedFoldersFileURL)

        let mergedFolderTombstones = Self.mergeTombstones(deletedFolderTimestamps, remoteFolderTombstones)
        let mergedFolders = Self.mergeFolders(
            local: folders,
            remote: remoteFolders,
            tombstones: mergedFolderTombstones
        )
        let mergedTombstones = Self.mergeTombstones(deletedBookTimestamps, remoteTombstones)
        let mergedBooks = Self.sanitizeBookFolders(
            books: Self.mergeLibraries(
                local: books,
                remote: remoteBooks,
                tombstones: mergedTombstones
            ),
            validFolders: mergedFolders
        )

        deletedBookTimestamps = mergedTombstones
        deletedFolderTimestamps = mergedFolderTombstones
        folders = mergedFolders
        let previousSelected = selectedBookID
        books = mergedBooks
        normalizeSelectedFolderFilter()
        if let previousSelected, books.contains(where: { $0.id == previousSelected }) {
            selectedBookID = previousSelected
        } else {
            selectedBookID = books.first?.id
        }

        if mergedBooks != remoteBooks {
            writeBooks(mergedBooks, to: libraryFileURL)
        }
        if mergedTombstones != remoteTombstones {
            writeTombstones(mergedTombstones, to: deletedBooksFileURL)
        }
        if mergedFolders != remoteFolders {
            writeFolders(mergedFolders, to: foldersFileURL)
        }
        if mergedFolderTombstones != remoteFolderTombstones {
            writeTombstones(mergedFolderTombstones, to: deletedFoldersFileURL)
        }

        for book in books {
            triggerUbiquitousDownloadIfNeeded(at: thumbnailURL(for: book))
        }

        lastSyncedAt = Date()
        syncStatusMessage = "Up to date (\(books.count) book\(books.count == 1 ? "" : "s"))"
    }

    /// Conflict-safe merge of two folder lists (e.g. Mac + iPhone + iPad sharing an iCloud Drive folder).
    public static func mergeFolders(
        local: [BookFolder],
        remote: [BookFolder],
        tombstones: [UUID: Date]
    ) -> [BookFolder] {
        var byID: [UUID: BookFolder] = [:]

        func consider(_ candidate: BookFolder) {
            if let deletedAt = tombstones[candidate.id], deletedAt >= candidate.createdAt {
                return
            }
            guard let existing = byID[candidate.id] else {
                byID[candidate.id] = candidate
                return
            }
            let newer = candidate.updatedAt > existing.updatedAt ? candidate : existing
            let older = candidate.updatedAt > existing.updatedAt ? existing : candidate
            let trimmedNew = newer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            byID[candidate.id] = BookFolder(
                id: newer.id,
                name: trimmedNew.isEmpty ? older.name : trimmedNew,
                createdAt: min(existing.createdAt, candidate.createdAt),
                updatedAt: max(existing.updatedAt, candidate.updatedAt)
            )
        }

        for folder in remote { consider(folder) }
        for folder in local { consider(folder) }

        return byID.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private static func sanitizeBookFolders(books: [Book], validFolders: [BookFolder]) -> [Book] {
        let validIDs = Set(validFolders.map(\.id))
        return books.map { book in
            guard let fid = book.folderID, !validIDs.contains(fid) else { return book }
            var updated = book
            updated.folderID = nil
            return updated
        }
    }

    /// Conflict-safe merge of two libraries (e.g. Mac + iPhone + iPad sharing an iCloud Drive folder).
    public static func mergeLibraries(
        local: [Book],
        remote: [Book],
        tombstones: [UUID: Date]
    ) -> [Book] {
        var byID: [UUID: Book] = [:]

        func consider(_ candidate: Book) {
            if let deletedAt = tombstones[candidate.id], deletedAt >= candidate.addedAt {
                return
            }
            guard let existing = byID[candidate.id] else {
                byID[candidate.id] = candidate
                return
            }
            byID[candidate.id] = mergeBook(existing, candidate)
        }

        for book in remote { consider(book) }
        for book in local { consider(book) }

        return byID.values.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt {
                return lhs.addedAt > rhs.addedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func mergeBook(_ lhs: Book, _ rhs: Book) -> Book {
        let newer = rhs.updatedAt > lhs.updatedAt ? rhs : lhs
        let older = rhs.updatedAt > lhs.updatedAt ? lhs : rhs

        return Book(
            id: newer.id,
            title: newer.title.isEmpty ? older.title : newer.title,
            author: newer.author ?? older.author,
            storedFileName: newer.storedFileName,
            originalFileName: newer.originalFileName,
            pageCount: max(newer.pageCount, older.pageCount),
            lastPageIndex: newer.lastPageIndex,
            lastSentenceIndex: newer.lastSentenceIndex,
            bookmarks: newer.bookmarks,
            folderID: newer.folderID,
            addedAt: min(lhs.addedAt, rhs.addedAt),
            lastOpenedAt: maxOptionalDate(lhs.lastOpenedAt, rhs.lastOpenedAt),
            updatedAt: max(lhs.updatedAt, rhs.updatedAt)
        )
    }

    private static func mergeTombstones(_ lhs: [UUID: Date], _ rhs: [UUID: Date]) -> [UUID: Date] {
        var merged = lhs
        for (id, date) in rhs {
            if let existing = merged[id] {
                merged[id] = max(existing, date)
            } else {
                merged[id] = date
            }
        }
        return merged
    }

    private static func maxOptionalDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    // MARK: - Folders & Filtering

    public func folder(for id: UUID?) -> BookFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    public func folderName(for id: UUID?) -> String? {
        folder(for: id)?.name
    }

    public func bookCount(for filter: LibraryFolderFilter) -> Int {
        switch filter {
        case .all:
            return books.count
        case .unfiled:
            return books.filter { $0.folderID == nil }.count
        case .folder(let folderID):
            return books.filter { $0.folderID == folderID }.count
        }
    }

    public func filteredBooks(
        searchText: String = "",
        folderFilter: LibraryFolderFilter? = nil
    ) -> [Book] {
        let activeFilter = folderFilter ?? selectedFolderFilter
        let folderScoped: [Book]
        switch activeFilter {
        case .all:
            folderScoped = books
        case .unfiled:
            folderScoped = books.filter { $0.folderID == nil }
        case .folder(let folderID):
            folderScoped = books.filter { $0.folderID == folderID }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return folderScoped }

        return folderScoped.filter { book in
            book.title.localizedCaseInsensitiveContains(query)
                || (book.author?.localizedCaseInsensitiveContains(query) ?? false)
                || book.originalFileName.localizedCaseInsensitiveContains(query)
                || (folderName(for: book.folderID)?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    @discardableResult
    public func createFolder(named rawName: String) -> BookFolder? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let existing = folders.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }

        let folder = BookFolder(name: trimmed)
        folders.append(folder)
        folders.sort { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.createdAt < rhs.createdAt
        }
        saveLibrary()
        return folder
    }

    public func renameFolder(_ folderID: UUID, to rawName: String) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = folders.firstIndex(where: { $0.id == folderID }) else {
            return
        }
        if folders.contains(where: { $0.id != folderID && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            return
        }
        folders[index].name = trimmed
        folders[index].updatedAt = Date()
        folders.sort { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.createdAt < rhs.createdAt
        }
        saveLibrary()
    }

    public func deleteFolder(_ folderID: UUID) {
        guard folders.contains(where: { $0.id == folderID }) else { return }
        let now = Date()
        folders.removeAll { $0.id == folderID }
        deletedFolderTimestamps[folderID] = now

        for idx in books.indices where books[idx].folderID == folderID {
            books[idx].folderID = nil
            books[idx].updatedAt = now
        }

        if selectedFolderFilter == .folder(folderID) {
            selectedFolderFilter = .all
        }
        saveLibrary()
    }

    public func moveBook(_ bookID: UUID, toFolder folderID: UUID?) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        if let folderID, !folders.contains(where: { $0.id == folderID }) {
            return
        }
        guard books[index].folderID != folderID else { return }
        books[index].folderID = folderID
        books[index].updatedAt = Date()
        saveLibrary()
    }

    private func normalizeSelectedFolderFilter() {
        if case .folder(let folderID) = selectedFolderFilter,
           !folders.contains(where: { $0.id == folderID }) {
            selectedFolderFilter = .all
        }
    }

    @discardableResult
    public func importPDF(from sourceURL: URL, folderID: UUID? = nil) throws -> Book {
        ensureDirectoriesExist(in: storageDirectory)

        let accessedSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessedSecurityScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let originalFileName = sourceURL.lastPathComponent
        guard let document = PDFDocument(url: sourceURL), document.pageCount > 0 else {
            throw LibraryError.invalidPDF(originalFileName)
        }

        let id = UUID()
        let storedFileName = "\(id.uuidString).pdf"
        let destinationURL = booksDirectory.appendingPathComponent(storedFileName, isDirectory: false)

        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw LibraryError.copyFailed(error.localizedDescription)
        }

        let attributes = document.documentAttributes ?? [:]
        let rawTitle = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
        let title = (rawTitle?.isEmpty == false ? rawTitle! : fallbackTitle)

        let rawAuthor = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (rawAuthor?.isEmpty == false) ? rawAuthor : nil

        let resolvedFolderID: UUID?
        if let folderID, folders.contains(where: { $0.id == folderID }) {
            resolvedFolderID = folderID
        } else {
            resolvedFolderID = nil
        }

        let now = Date()
        let book = Book(
            id: id,
            title: title,
            author: author,
            storedFileName: storedFileName,
            originalFileName: originalFileName,
            pageCount: document.pageCount,
            lastPageIndex: 0,
            lastSentenceIndex: 0,
            bookmarks: [],
            folderID: resolvedFolderID,
            addedAt: now,
            lastOpenedAt: now,
            updatedAt: now
        )

        saveThumbnail(for: document, bookID: id)

        books.insert(book, at: 0)
        selectedBookID = book.id
        saveLibrary()
        return book
    }

    public func importPDFs(from urls: [URL], folderID: UUID? = nil) {
        var firstError: String?
        for url in urls {
            do {
                _ = try importPDF(from: url, folderID: folderID)
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }
        if let firstError {
            lastErrorMessage = firstError
        }
    }

    public func deleteBook(_ book: Book) {
        books.removeAll { $0.id == book.id }
        deletedBookTimestamps[book.id] = Date()
        if selectedBookID == book.id {
            selectedBookID = books.first?.id
        }

        try? fileManager.removeItem(at: pdfURL(for: book))
        try? fileManager.removeItem(at: thumbnailURL(for: book))
        saveLibrary()
    }

    public func updateReadingPosition(for bookID: UUID, pageIndex: Int, sentenceIndex: Int? = nil) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        let maxPage = max(books[index].pageCount - 1, 0)
        let clampedPage = max(0, min(pageIndex, maxPage))
        let clampedSentence = max(0, sentenceIndex ?? (clampedPage == books[index].lastPageIndex ? books[index].lastSentenceIndex : 0))

        guard books[index].lastPageIndex != clampedPage
            || books[index].lastSentenceIndex != clampedSentence
            || books[index].lastOpenedAt == nil else {
            return
        }

        let now = Date()
        books[index].lastPageIndex = clampedPage
        books[index].lastSentenceIndex = clampedSentence
        books[index].lastOpenedAt = now
        books[index].updatedAt = now
        saveLibrary()
    }

    @discardableResult
    public func toggleBookmark(
        for bookID: UUID,
        pageIndex: Int,
        label: String = "",
        excerpt: String = ""
    ) -> Bool {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return false }

        if let existingIndex = books[index].bookmarks.firstIndex(where: { $0.pageIndex == pageIndex }) {
            books[index].bookmarks.remove(at: existingIndex)
            books[index].updatedAt = Date()
            saveLibrary()
            return false
        } else {
            let bookmark = BookBookmark(
                pageIndex: pageIndex,
                label: label,
                excerpt: excerpt
            )
            books[index].bookmarks.append(bookmark)
            books[index].bookmarks.sort { $0.pageIndex < $1.pageIndex }
            books[index].updatedAt = Date()
            saveLibrary()
            return true
        }
    }

    public func addBookmark(
        for bookID: UUID,
        pageIndex: Int,
        label: String,
        excerpt: String = ""
    ) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        if let existingIndex = books[index].bookmarks.firstIndex(where: { $0.pageIndex == pageIndex }) {
            books[index].bookmarks[existingIndex].label = label
            if !excerpt.isEmpty {
                books[index].bookmarks[existingIndex].excerpt = excerpt
            }
        } else {
            let bookmark = BookBookmark(pageIndex: pageIndex, label: label, excerpt: excerpt)
            books[index].bookmarks.append(bookmark)
            books[index].bookmarks.sort { $0.pageIndex < $1.pageIndex }
        }
        books[index].updatedAt = Date()
        saveLibrary()
    }

    public func deleteBookmark(_ bookmarkID: UUID, from bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].bookmarks.removeAll { $0.id == bookmarkID }
        books[index].updatedAt = Date()
        saveLibrary()
    }

    public func loadThumbnailImage(for book: Book) -> PlatformImage? {
        let url = thumbnailURL(for: book)
        triggerUbiquitousDownloadIfNeeded(at: url)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return PlatformImage(contentsOfFile: url.path)
    }

    private func ensureDirectoriesExist(in root: URL) {
        let booksDir = root.appendingPathComponent("Books", isDirectory: true)
        let thumbsDir = root.appendingPathComponent("Thumbnails", isDirectory: true)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: booksDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
    }

    private func restoreSyncFolderBookmark() {
        if let data = userDefaults.data(forKey: Keys.syncFolderBookmark) {
            var isStale = false
            do {
                #if os(macOS)
                let resolved = try URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                #else
                let resolved = try URL(
                    resolvingBookmarkData: data,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                #endif

                let granted = resolved.startAccessingSecurityScopedResource()
                if fileManager.fileExists(atPath: resolved.path) {
                    accessedSyncFolderURL = granted ? resolved : nil
                    syncFolderURL = resolved
                    syncFolderName = resolved.lastPathComponent
                    if isStale {
                        saveSyncFolderBookmark(for: resolved)
                    }
                    return
                } else if granted {
                    resolved.stopAccessingSecurityScopedResource()
                }
            } catch {
                syncStatusMessage = "Please re-select your sync folder."
            }
        }

        // Non-sandboxed fallback path (used by CLI tests and local dev runs).
        if let savedPath = userDefaults.string(forKey: Keys.syncFolderPath),
           fileManager.fileExists(atPath: savedPath) {
            let resolved = URL(fileURLWithPath: savedPath, isDirectory: true)
            syncFolderURL = resolved
            syncFolderName = resolved.lastPathComponent
        }
    }

    private func saveSyncFolderBookmark(for url: URL) {
        userDefaults.set(url.path, forKey: Keys.syncFolderPath)
        do {
            #if os(macOS)
            let data = try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #else
            let data = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #endif
            userDefaults.set(data, forKey: Keys.syncFolderBookmark)
        } catch {
            // Keep path fallback if bookmark creation isn't supported for this directory.
        }
    }

    private func triggerUbiquitousDownloadIfNeeded(at url: URL) {
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .current {
            try? fileManager.startDownloadingUbiquitousItem(at: url)
        } else if !fileManager.fileExists(atPath: url.path) {
            // iCloud placeholders (.filename.icloud) are hydrated by requesting the logical filename.
            let placeholder = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).icloud")
            if fileManager.fileExists(atPath: placeholder.path) {
                try? fileManager.startDownloadingUbiquitousItem(at: url)
            }
        }
    }

    private func loadLibrary() {
        triggerUbiquitousDownloadIfNeeded(at: libraryFileURL)
        triggerUbiquitousDownloadIfNeeded(at: deletedBooksFileURL)
        triggerUbiquitousDownloadIfNeeded(at: foldersFileURL)
        triggerUbiquitousDownloadIfNeeded(at: deletedFoldersFileURL)
        deletedBookTimestamps = readTombstones(from: deletedBooksFileURL)
        deletedFolderTimestamps = readTombstones(from: deletedFoldersFileURL)

        if let loadedFolders = readFolders(from: foldersFileURL) {
            folders = Self.mergeFolders(local: loadedFolders, remote: [], tombstones: deletedFolderTimestamps)
        } else {
            folders = []
        }
        normalizeSelectedFolderFilter()

        guard fileManager.fileExists(atPath: libraryFileURL.path) else {
            books = []
            selectedBookID = nil
            return
        }

        if let loaded = readBooks(from: libraryFileURL) {
            let liveBooks = loaded.filter { book in
                if let deletedAt = deletedBookTimestamps[book.id], deletedAt >= book.addedAt {
                    return false
                }
                return true
            }
            books = Self.sanitizeBookFolders(books: liveBooks, validFolders: folders)
            selectedBookID = books.first?.id
            if isSyncEnabled {
                lastSyncedAt = Date()
                for book in books {
                    triggerUbiquitousDownloadIfNeeded(at: thumbnailURL(for: book))
                }
            }
        } else {
            books = []
            selectedBookID = nil
        }
    }

    private func saveLibrary() {
        ensureDirectoriesExist(in: storageDirectory)
        if isSyncEnabled {
            // Merge with any remote updates written by other devices before persisting.
            let remoteBooks = readBooks(from: libraryFileURL) ?? []
            let remoteTombstones = readTombstones(from: deletedBooksFileURL)
            let remoteFolders = readFolders(from: foldersFileURL) ?? []
            let remoteFolderTombstones = readTombstones(from: deletedFoldersFileURL)

            deletedFolderTimestamps = Self.mergeTombstones(deletedFolderTimestamps, remoteFolderTombstones)
            folders = Self.mergeFolders(
                local: folders,
                remote: remoteFolders,
                tombstones: deletedFolderTimestamps
            )
            deletedBookTimestamps = Self.mergeTombstones(deletedBookTimestamps, remoteTombstones)
            books = Self.sanitizeBookFolders(
                books: Self.mergeLibraries(
                    local: books,
                    remote: remoteBooks,
                    tombstones: deletedBookTimestamps
                ),
                validFolders: folders
            )
            normalizeSelectedFolderFilter()
            if let currentSelected = selectedBookID, !books.contains(where: { $0.id == currentSelected }) {
                selectedBookID = books.first?.id
            }
        }

        writeBooks(books, to: libraryFileURL)
        if !deletedBookTimestamps.isEmpty || fileManager.fileExists(atPath: deletedBooksFileURL.path) {
            writeTombstones(deletedBookTimestamps, to: deletedBooksFileURL)
        }
        if !folders.isEmpty || fileManager.fileExists(atPath: foldersFileURL.path) {
            writeFolders(folders, to: foldersFileURL)
        }
        if !deletedFolderTimestamps.isEmpty || fileManager.fileExists(atPath: deletedFoldersFileURL.path) {
            writeTombstones(deletedFolderTimestamps, to: deletedFoldersFileURL)
        }
        if isSyncEnabled {
            lastSyncedAt = Date()
        }
    }

    private func readFolders(from url: URL) -> [BookFolder]? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        var readData: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: nil) { coordinatedURL in
            readData = try? Data(contentsOf: coordinatedURL)
        }
        guard let data = readData else { return nil }
        return try? Self.makeJSONDecoder().decode([BookFolder].self, from: data)
    }

    private func writeFolders(_ list: [BookFolder], to url: URL) {
        guard let data = try? Self.makeJSONEncoder().encode(list) else { return }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: [.forReplacing], error: nil) { coordinatedURL in
            try? data.write(to: coordinatedURL, options: .atomic)
        }
    }

    private func readBooks(from url: URL) -> [Book]? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        var readData: Data?
        var coordinatorError: NSError?
        var readError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                readData = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }

        guard let data = readData else {
            if let err = readError ?? coordinatorError {
                lastErrorMessage = "Could not load saved library: \(err.localizedDescription)"
            }
            return nil
        }

        do {
            return try Self.makeJSONDecoder().decode([Book].self, from: data)
        } catch {
            lastErrorMessage = "Could not load saved library: \(error.localizedDescription)"
            return nil
        }
    }

    private func writeBooks(_ list: [Book], to url: URL) {
        do {
            let data = try Self.makeJSONEncoder().encode(list)

            var coordinatorError: NSError?
            var writeError: Error?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(writingItemAt: url, options: [.forReplacing], error: &coordinatorError) { coordinatedURL in
                do {
                    try data.write(to: coordinatedURL, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if let err = writeError ?? coordinatorError {
                throw err
            }
        } catch {
            lastErrorMessage = "Could not save library: \(error.localizedDescription)"
        }
    }

    private func readTombstones(from url: URL) -> [UUID: Date] {
        guard fileManager.fileExists(atPath: url.path) else { return [:] }
        var readData: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: nil) { coordinatedURL in
            readData = try? Data(contentsOf: coordinatedURL)
        }
        guard let data = readData else { return [:] }
        guard let raw = try? Self.makeJSONDecoder().decode([String: Date].self, from: data) else { return [:] }
        var result: [UUID: Date] = [:]
        for (key, value) in raw {
            if let uuid = UUID(uuidString: key) {
                result[uuid] = value
            }
        }
        return result
    }

    private func writeTombstones(_ tombstones: [UUID: Date], to url: URL) {
        var raw: [String: Date] = [:]
        for (id, date) in tombstones {
            raw[id.uuidString] = date
        }
        guard let data = try? Self.makeJSONEncoder().encode(raw) else { return }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: [.forReplacing], error: nil) { coordinatedURL in
            try? data.write(to: coordinatedURL, options: .atomic)
        }
    }

    private static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)

            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }

            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: string) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return decoder
    }

    private func saveThumbnail(for document: PDFDocument, bookID: UUID) {
        guard let firstPage = document.page(at: 0) else { return }
        let thumbnail = firstPage.thumbnail(of: CGSize(width: 160, height: 220), for: .mediaBox)
        let url = thumbnailsDirectory.appendingPathComponent("\(bookID.uuidString).png", isDirectory: false)

        #if os(macOS)
        guard let tiffData = thumbnail.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return
        }
        try? pngData.write(to: url, options: .atomic)
        #elseif os(iOS)
        guard let pngData = thumbnail.pngData() else { return }
        try? pngData.write(to: url, options: .atomic)
        #endif
    }
}
