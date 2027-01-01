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

    public var errorDescription: String? {
        switch self {
        case .invalidPDF(let name):
            return "Could not open \"\(name)\" as a valid PDF document."
        case .copyFailed(let message):
            return "Failed to save PDF to library: \(message)"
        }
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    @Published public private(set) var books: [Book] = []
    @Published public var selectedBookID: UUID?
    @Published public var theme: ReadingTheme {
        didSet { userDefaults.set(theme.rawValue, forKey: Keys.theme) }
    }
    @Published public var invertPDFInDarkMode: Bool {
        didSet { userDefaults.set(invertPDFInDarkMode, forKey: Keys.invertPDFInDarkMode) }
    }
    @Published public var lastErrorMessage: String?

    public let storageDirectory: URL
    private let booksDirectory: URL
    private let thumbnailsDirectory: URL
    private let libraryFileURL: URL
    private let userDefaults: UserDefaults
    private let fileManager: FileManager

    private enum Keys {
        static let theme = "BookReader.readingTheme"
        static let invertPDFInDarkMode = "BookReader.invertPDFInDarkMode"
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

        self.storageDirectory = resolvedRoot
        self.booksDirectory = resolvedRoot.appendingPathComponent("Books", isDirectory: true)
        self.thumbnailsDirectory = resolvedRoot.appendingPathComponent("Thumbnails", isDirectory: true)
        self.libraryFileURL = resolvedRoot.appendingPathComponent("library.json", isDirectory: false)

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

        ensureDirectoriesExist()
        loadLibrary()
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

    @discardableResult
    public func importPDF(from sourceURL: URL) throws -> Book {
        ensureDirectoriesExist()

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
            addedAt: Date(),
            lastOpenedAt: Date()
        )

        saveThumbnail(for: document, bookID: id)

        books.insert(book, at: 0)
        selectedBookID = book.id
        saveLibrary()
        return book
    }

    public func importPDFs(from urls: [URL]) {
        var firstError: String?
        for url in urls {
            do {
                _ = try importPDF(from: url)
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

        books[index].lastPageIndex = clampedPage
        books[index].lastSentenceIndex = clampedSentence
        books[index].lastOpenedAt = Date()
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
        saveLibrary()
    }

    public func deleteBookmark(_ bookmarkID: UUID, from bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].bookmarks.removeAll { $0.id == bookmarkID }
        saveLibrary()
    }

    public func loadThumbnailImage(for book: Book) -> PlatformImage? {
        let url = thumbnailURL(for: book)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return PlatformImage(contentsOfFile: url.path)
    }

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
    }

    private func loadLibrary() {
        guard fileManager.fileExists(atPath: libraryFileURL.path) else {
            books = []
            return
        }

        do {
            let data = try Data(contentsOf: libraryFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            books = try decoder.decode([Book].self, from: data)
            selectedBookID = books.first?.id
        } catch {
            books = []
            lastErrorMessage = "Could not load saved library: \(error.localizedDescription)"
        }
    }

    private func saveLibrary() {
        ensureDirectoriesExist()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(books)
            try data.write(to: libraryFileURL, options: .atomic)
        } catch {
            lastErrorMessage = "Could not save library: \(error.localizedDescription)"
        }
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
