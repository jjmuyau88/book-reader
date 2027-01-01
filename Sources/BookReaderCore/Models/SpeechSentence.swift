import Foundation

public struct SpeechSentence: Identifiable, Hashable, Sendable {
    public let id: String
    public let pageIndex: Int
    public let sentenceIndexInPage: Int
    public let spokenText: String
    /// UTF-16 range inside `PDFPage.string` corresponding to `spokenText`.
    public let pageUTF16Range: NSRange
    /// Maps each UTF-16 code unit index of `spokenText` back to a UTF-16 offset in `PDFPage.string`.
    public let spokenToPageUTF16Map: [Int]
    public let isParagraphEnd: Bool

    public init(
        pageIndex: Int,
        sentenceIndexInPage: Int,
        spokenText: String,
        pageUTF16Range: NSRange,
        spokenToPageUTF16Map: [Int],
        isParagraphEnd: Bool = false
    ) {
        self.id = "\(pageIndex)-\(sentenceIndexInPage)"
        self.pageIndex = pageIndex
        self.sentenceIndexInPage = sentenceIndexInPage
        self.spokenText = spokenText
        self.pageUTF16Range = pageUTF16Range
        self.spokenToPageUTF16Map = spokenToPageUTF16Map
        self.isParagraphEnd = isParagraphEnd
    }

    /// Maps a UTF-16 range inside `spokenText` (such as from AVSpeechSynthesizerDelegate)
    /// back to the corresponding UTF-16 range in `PDFPage.string`.
    public func pageRange(forSpokenRange spokenRange: NSRange) -> NSRange? {
        guard spokenRange.location >= 0,
              spokenRange.length > 0,
              !spokenToPageUTF16Map.isEmpty,
              spokenRange.location < spokenToPageUTF16Map.count else {
            return nil
        }

        let startOffset = spokenToPageUTF16Map[spokenRange.location]
        let lastSpokenIndex = min(spokenRange.location + spokenRange.length - 1, spokenToPageUTF16Map.count - 1)
        let endOffset = spokenToPageUTF16Map[lastSpokenIndex]
        guard endOffset >= startOffset else { return nil }
        return NSRange(location: startOffset, length: (endOffset - startOffset) + 1)
    }
}

public enum OutlineSource: String, Codable, Hashable, Sendable {
    case embedded
    case tableOfContentsPage
    case detectedSections

    public var badgeText: String {
        switch self {
        case .embedded:
            return "Embedded Table of Contents"
        case .tableOfContentsPage:
            return "Auto-extracted from Contents Page"
        case .detectedSections:
            return "Auto-detected Sections"
        }
    }
}

public struct OutlineItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let pageIndex: Int
    public let depth: Int

    public init(id: String, title: String, pageIndex: Int, depth: Int) {
        self.id = id
        self.title = title
        self.pageIndex = pageIndex
        self.depth = depth
    }
}

public struct PDFTextSelectionLocation: Equatable, Sendable {
    public let pageIndex: Int
    public let utf16Offset: Int
    public let previewText: String

    public init(pageIndex: Int, utf16Offset: Int, previewText: String) {
        self.pageIndex = pageIndex
        self.utf16Offset = utf16Offset
        self.previewText = previewText
    }
}

public struct ExtractedOutline: Equatable, Sendable {
    public let items: [OutlineItem]
    public let source: OutlineSource

    public init(items: [OutlineItem], source: OutlineSource) {
        self.items = items
        self.source = source
    }

    public static let empty = ExtractedOutline(items: [], source: .embedded)
}
