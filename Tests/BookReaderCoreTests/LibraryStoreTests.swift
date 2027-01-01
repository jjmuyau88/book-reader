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
}
