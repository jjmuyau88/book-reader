import Foundation

public struct BookFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    }
}

public enum LibraryFolderFilter: Hashable, Sendable {
    case all
    case unfiled
    case folder(UUID)

    public var folderID: UUID? {
        if case .folder(let id) = self {
            return id
        }
        return nil
    }
}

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
    public var folderID: UUID?
    public let addedAt: Date
    public var lastOpenedAt: Date?
    public var updatedAt: Date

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
        folderID: UUID? = nil,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        updatedAt: Date? = nil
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
        self.folderID = folderID
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.updatedAt = updatedAt ?? lastOpenedAt ?? addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, storedFileName, originalFileName, pageCount
        case lastPageIndex, lastSentenceIndex, bookmarks, folderID, addedAt, lastOpenedAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.author = try c.decodeIfPresent(String.self, forKey: .author)
        self.storedFileName = try c.decode(String.self, forKey: .storedFileName)
        self.originalFileName = try c.decode(String.self, forKey: .originalFileName)
        self.pageCount = max(try c.decode(Int.self, forKey: .pageCount), 0)
        let rawPage = try c.decode(Int.self, forKey: .lastPageIndex)
        self.lastPageIndex = max(0, min(rawPage, max(self.pageCount - 1, 0)))
        self.lastSentenceIndex = max(0, try c.decode(Int.self, forKey: .lastSentenceIndex))
        self.bookmarks = try c.decode([BookBookmark].self, forKey: .bookmarks)
        self.folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        self.addedAt = try c.decode(Date.self, forKey: .addedAt)
        self.lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.lastOpenedAt ?? self.addedAt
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
