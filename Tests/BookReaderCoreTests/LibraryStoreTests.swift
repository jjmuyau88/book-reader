import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import BookReaderCore

enum TestPDFGenerator {
    static func makeSamplePDF(
        pages: [String],
        title: String? = nil,
        author: String? = nil
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-reader-test-\(UUID().uuidString).pdf")

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var auxiliaryInfo: [CFString: Any] = [:]
        if let title { auxiliaryInfo[kCGPDFContextTitle] = title }
        if let author { auxiliaryInfo[kCGPDFContextAuthor] = author }

        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, auxiliaryInfo as CFDictionary) else {
            throw NSError(domain: "TestPDFGenerator", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGContext"])
        }

        for pageText in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(
                string: pageText,
                attributes: [
                    .font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)
                ]
            )
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}

@Suite("Library Store")
@MainActor
struct LibraryStoreTests {

    private func makeTestEnvironment() -> (tempDir: URL, suiteName: String, defaults: UserDefaults) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookReaderTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "BookReaderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (tempDir, suiteName, defaults)
    }

    @Test("Imports PDF, persists reading position and bookmarks across reloads, and deletes cleanly")
    func importPersistAndDelete() throws {
        let env = makeTestEnvironment()
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }

        let samplePDF = try TestPDFGenerator.makeSamplePDF(
            pages: ["Chapter 1 text.", "Chapter 2 text.", "Chapter 3 text."],
            title: "Swift Adventures",
            author: "Ada Lovelace"
        )
        defer { try? FileManager.default.removeItem(at: samplePDF) }

        let store = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        let imported = try store.importPDF(from: samplePDF)

        #expect(imported.title == "Swift Adventures")
        #expect(imported.author == "Ada Lovelace")
        #expect(imported.pageCount == 3)
        #expect(FileManager.default.fileExists(atPath: store.pdfURL(for: imported).path))

        store.updateReadingPosition(for: imported.id, pageIndex: 1, sentenceIndex: 2)
        let added = store.toggleBookmark(for: imported.id, pageIndex: 1, label: "Favorite Quote", excerpt: "Chapter 2 text.")
        #expect(added == true)

        let reloaded = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        #expect(reloaded.books.count == 1)
        let restoredBook = try #require(reloaded.books.first)
        #expect(restoredBook.lastPageIndex == 1)
        #expect(restoredBook.lastSentenceIndex == 2)
        #expect(restoredBook.bookmarks.count == 1)
        #expect(restoredBook.bookmarks.first?.displayTitle == "Favorite Quote")

        let stillBookmarked = reloaded.toggleBookmark(for: restoredBook.id, pageIndex: 1)
        #expect(stillBookmarked == false)
        #expect(reloaded.books[0].bookmarks.isEmpty)

        let storedPDFPath = reloaded.pdfURL(for: restoredBook).path
        reloaded.deleteBook(restoredBook)
        #expect(reloaded.books.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storedPDFPath))
    }

    @Test("Rejects corrupted or non-PDF files during import")
    func importRejectsInvalidFile() throws {
        let env = makeTestEnvironment()
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }

        let invalidURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-a-pdf-\(UUID().uuidString).pdf")
        try "not valid pdf bytes".write(to: invalidURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: invalidURL) }

        let store = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        #expect(throws: Error.self) {
            try store.importPDF(from: invalidURL)
        }
        #expect(store.books.isEmpty)
    }

    @Test("Persists reading theme and dark PDF inversion preference")
    func themePreferencesPersist() {
        let env = makeTestEnvironment()
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }

        let store = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        #expect(store.theme == .light)
        #expect(store.invertPDFInDarkMode == true)

        store.theme = .sepia
        store.invertPDFInDarkMode = false

        let reloaded = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        #expect(reloaded.theme == .sepia)
        #expect(reloaded.invertPDFInDarkMode == false)
    }

    @Test("Migrates local books into a shared sync folder and persists sync connection across reloads")
    func syncFolderMigrationAndPersistence() throws {
        let localEnv = makeTestEnvironment()
        let syncFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookReaderSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        defer {
            localEnv.defaults.removePersistentDomain(forName: localEnv.suiteName)
            try? FileManager.default.removeItem(at: localEnv.tempDir)
            try? FileManager.default.removeItem(at: syncFolder)
        }

        let pdfURL = try TestPDFGenerator.makeSamplePDF(pages: ["Page 1", "Page 2"], title: "Local Book")
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        let store = LibraryStore(storageDirectory: localEnv.tempDir, userDefaults: localEnv.defaults)
        let book = try store.importPDF(from: pdfURL)
        store.updateReadingPosition(for: book.id, pageIndex: 1, sentenceIndex: 3)

        try store.setSyncFolder(to: syncFolder)
        #expect(store.isSyncEnabled)
        #expect(store.syncFolderName == syncFolder.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: store.pdfURL(for: book).path))
        #expect(store.pdfURL(for: book).path.hasPrefix(syncFolder.standardizedFileURL.path))

        let reloaded = LibraryStore(storageDirectory: localEnv.tempDir, userDefaults: localEnv.defaults)
        #expect(reloaded.isSyncEnabled)
        #expect(reloaded.books.count == 1)
        #expect(reloaded.books.first?.lastPageIndex == 1)
        #expect(reloaded.books.first?.lastSentenceIndex == 3)
    }

    @Test("Syncs books, reading progress, bookmarks, and deletions across two devices sharing a folder")
    func twoDeviceSyncAndTombstones() throws {
        let deviceAEnv = makeTestEnvironment()
        let deviceBEnv = makeTestEnvironment()
        let sharedFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookReaderShared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        defer {
            deviceAEnv.defaults.removePersistentDomain(forName: deviceAEnv.suiteName)
            deviceBEnv.defaults.removePersistentDomain(forName: deviceBEnv.suiteName)
            try? FileManager.default.removeItem(at: deviceAEnv.tempDir)
            try? FileManager.default.removeItem(at: deviceBEnv.tempDir)
            try? FileManager.default.removeItem(at: sharedFolder)
        }

        let pdf1 = try TestPDFGenerator.makeSamplePDF(pages: ["One", "Two", "Three"], title: "Book One")
        let pdf2 = try TestPDFGenerator.makeSamplePDF(pages: ["Alpha", "Beta"], title: "Book Two")
        defer {
            try? FileManager.default.removeItem(at: pdf1)
            try? FileManager.default.removeItem(at: pdf2)
        }

        let deviceA = LibraryStore(storageDirectory: deviceAEnv.tempDir, userDefaults: deviceAEnv.defaults)
        let book1 = try deviceA.importPDF(from: pdf1)
        deviceA.updateReadingPosition(for: book1.id, pageIndex: 1, sentenceIndex: 0)
        try deviceA.setSyncFolder(to: sharedFolder)

        // Device B connects to the same folder, receives Book One, advances reading position, adds bookmark + Book Two.
        let deviceB = LibraryStore(storageDirectory: deviceBEnv.tempDir, userDefaults: deviceBEnv.defaults)
        try deviceB.setSyncFolder(to: sharedFolder)
        #expect(deviceB.books.count == 1)
        #expect(deviceB.books.first?.id == book1.id)

        Thread.sleep(forTimeInterval: 0.02)
        deviceB.updateReadingPosition(for: book1.id, pageIndex: 2, sentenceIndex: 4)
        deviceB.addBookmark(for: book1.id, pageIndex: 2, label: "Ending", excerpt: "Three")
        let book2 = try deviceB.importPDF(from: pdf2)

        // Device A refreshes and merges Book Two plus Book One's newer progress & bookmark.
        deviceA.refreshFromSyncFolder()
        #expect(deviceA.books.count == 2)
        let syncedBook1 = try #require(deviceA.books.first { $0.id == book1.id })
        #expect(syncedBook1.lastPageIndex == 2)
        #expect(syncedBook1.lastSentenceIndex == 4)
        #expect(syncedBook1.bookmarks.count == 1)
        #expect(syncedBook1.bookmarks.first?.displayTitle == "Ending")
        #expect(deviceA.books.contains { $0.id == book2.id })

        // Device B deletes Book One; Device A refreshes and Book One stays deleted (tombstone wins).
        Thread.sleep(forTimeInterval: 0.02)
        deviceB.deleteBook(syncedBook1)
        deviceA.refreshFromSyncFolder()
        #expect(deviceA.books.count == 1)
        #expect(deviceA.books.first?.id == book2.id)

        // Disconnecting keeps a local copy of remaining books on Device A.
        deviceA.clearSyncFolder(keepLocalCopy: true)
        #expect(!deviceA.isSyncEnabled)
        #expect(deviceA.books.count == 1)
        #expect(deviceA.books.first?.id == book2.id)
        #expect(FileManager.default.fileExists(atPath: deviceA.pdfURL(for: book2).path))
        #expect(deviceA.pdfURL(for: book2).path.hasPrefix(deviceAEnv.tempDir.standardizedFileURL.path))
    }

    @Test("Creates, renames, deletes folders, filters books, and keeps books when deleting a folder")
    func foldersAndFiltering() throws {
        let env = makeTestEnvironment()
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }

        let pdf1 = try TestPDFGenerator.makeSamplePDF(pages: ["Page 1"], title: "Dune", author: "Frank Herbert")
        let pdf2 = try TestPDFGenerator.makeSamplePDF(pages: ["Page 1"], title: "Swift Programming", author: "Apple")
        let pdf3 = try TestPDFGenerator.makeSamplePDF(pages: ["Page 1"], title: "Notes", author: "Me")
        defer {
            try? FileManager.default.removeItem(at: pdf1)
            try? FileManager.default.removeItem(at: pdf2)
            try? FileManager.default.removeItem(at: pdf3)
        }

        let store = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        let sciFi = try #require(store.createFolder(named: "  Sci-Fi  "))
        let tech = try #require(store.createFolder(named: "Tech"))
        #expect(sciFi.name == "Sci-Fi")
        // Duplicate case-insensitive name returns existing folder without creating a second one.
        #expect(store.createFolder(named: "sci-fi")?.id == sciFi.id)
        #expect(store.folders.count == 2)

        let book1 = try store.importPDF(from: pdf1, folderID: sciFi.id)
        let book2 = try store.importPDF(from: pdf2)
        let book3 = try store.importPDF(from: pdf3)
        store.moveBook(book2.id, toFolder: tech.id)

        #expect(store.bookCount(for: .all) == 3)
        #expect(store.bookCount(for: .folder(sciFi.id)) == 1)
        #expect(store.bookCount(for: .folder(tech.id)) == 1)
        #expect(store.bookCount(for: .unfiled) == 1)

        #expect(store.filteredBooks(folderFilter: .all).count == 3)
        #expect(store.filteredBooks(folderFilter: .folder(sciFi.id)).map(\.id) == [book1.id])
        #expect(store.filteredBooks(folderFilter: .folder(tech.id)).map(\.id) == [book2.id])
        #expect(store.filteredBooks(folderFilter: .unfiled).map(\.id) == [book3.id])
        #expect(store.filteredBooks(searchText: "Herbert", folderFilter: .folder(sciFi.id)).map(\.id) == [book1.id])
        #expect(store.filteredBooks(searchText: "Herbert", folderFilter: .folder(tech.id)).isEmpty)

        // Rename persists across reloads.
        store.renameFolder(sciFi.id, to: "Science Fiction")
        let reloaded = LibraryStore(storageDirectory: env.tempDir, userDefaults: env.defaults)
        #expect(reloaded.folderName(for: sciFi.id) == "Science Fiction")
        #expect(reloaded.filteredBooks(folderFilter: .folder(sciFi.id)).map(\.id) == [book1.id])

        // Deleting a folder preserves its books (as unfiled) and resets active filter to .all.
        reloaded.selectedFolderFilter = .folder(sciFi.id)
        reloaded.deleteFolder(sciFi.id)
        #expect(reloaded.selectedFolderFilter == .all)
        #expect(reloaded.folders.count == 1)
        #expect(reloaded.books.count == 3)
        #expect(reloaded.bookCount(for: .unfiled) == 2)
    }

    @Test("Syncs folders, book folder assignments, renames, and deletions across two devices")
    func twoDeviceFolderSync() throws {
        let deviceAEnv = makeTestEnvironment()
        let deviceBEnv = makeTestEnvironment()
        let sharedFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookReaderFolderSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        defer {
            deviceAEnv.defaults.removePersistentDomain(forName: deviceAEnv.suiteName)
            deviceBEnv.defaults.removePersistentDomain(forName: deviceBEnv.suiteName)
            try? FileManager.default.removeItem(at: deviceAEnv.tempDir)
            try? FileManager.default.removeItem(at: deviceBEnv.tempDir)
            try? FileManager.default.removeItem(at: sharedFolder)
        }

        let pdf = try TestPDFGenerator.makeSamplePDF(pages: ["Hello"], title: "Synced Novel")
        defer { try? FileManager.default.removeItem(at: pdf) }

        let deviceA = LibraryStore(storageDirectory: deviceAEnv.tempDir, userDefaults: deviceAEnv.defaults)
        let fiction = try #require(deviceA.createFolder(named: "Fiction"))
        let book = try deviceA.importPDF(from: pdf, folderID: fiction.id)
        try deviceA.setSyncFolder(to: sharedFolder)

        // Device B connects and receives both folder and book assignment.
        let deviceB = LibraryStore(storageDirectory: deviceBEnv.tempDir, userDefaults: deviceBEnv.defaults)
        try deviceB.setSyncFolder(to: sharedFolder)
        #expect(deviceB.folders.map(\.name) == ["Fiction"])
        #expect(deviceB.books.first?.folderID == fiction.id)

        // Device B renames folder; Device A refreshes and sees the rename.
        Thread.sleep(forTimeInterval: 0.02)
        deviceB.renameFolder(fiction.id, to: "Novels")
        deviceA.refreshFromSyncFolder()
        #expect(deviceA.folderName(for: fiction.id) == "Novels")

        // Device B deletes the folder; Device A refreshes, folder stays deleted, and book remains intact as unfiled.
        Thread.sleep(forTimeInterval: 0.02)
        deviceB.deleteFolder(fiction.id)
        deviceA.refreshFromSyncFolder()
        #expect(deviceA.folders.isEmpty)
        #expect(deviceA.books.count == 1)
        #expect(deviceA.books.first?.id == book.id)
        #expect(deviceA.books.first?.folderID == nil)
    }
}
