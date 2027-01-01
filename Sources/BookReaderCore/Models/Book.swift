import Foundation

public struct BookBookmark: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var pageIndex: Int
    public var label: String
    public var excerpt: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        pageIndex: Int,
        label: String = "",
        excerpt: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.label = label
        self.excerpt = excerpt
        self.createdAt = createdAt
    }

    public var displayTitle: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Page \(pageIndex + 1)" : trimmed
    }
}

public struct Book: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var author: String?
    public var storedFileName: String
    public var originalFileName: String
    public var pageCount: Int
    public var lastPageIndex: Int
    public var lastSentenceIndex: Int
    public var bookmarks: [BookBookmark]
    public let addedAt: Date
    public var lastOpenedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        author: String? = nil,
        storedFileName: String,
        originalFileName: String,
        pageCount: Int,
        lastPageIndex: Int = 0,
        lastSentenceIndex: Int = 0,
        bookmarks: [BookBookmark] = [],
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.storedFileName = storedFileName
        self.originalFileName = originalFileName
        self.pageCount = max(pageCount, 0)
        self.lastPageIndex = max(0, min(lastPageIndex, max(pageCount - 1, 0)))
        self.lastSentenceIndex = max(0, lastSentenceIndex)
        self.bookmarks = bookmarks
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
    }

    public var progress: Double {
        guard pageCount > 0 else { return 0 }
        if pageCount == 1 { return 1.0 }
        return Double(lastPageIndex + 1) / Double(pageCount)
    }

    public var progressPercentageText: String {
        "\(Int((progress * 100).rounded()))%"
    }

    public func isPageBookmarked(_ pageIndex: Int) -> Bool {
        bookmarks.contains { $0.pageIndex == pageIndex }
    }
}
