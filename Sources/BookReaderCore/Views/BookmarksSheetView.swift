import SwiftUI

public struct BookmarksSheetView: View {
    public enum Tab: String, CaseIterable, Identifiable {
        case bookmarks = "Bookmarks"
        case contents = "Contents"
        public var id: String { rawValue }
    }

    public let book: Book
    public let currentPageIndex: Int
    public let currentPageExcerpt: String
    public let outlineItems: [OutlineItem]
    public let outlineSource: OutlineSource
    public let isExtractingOutline: Bool
    public let onJumpToPage: (Int) -> Void
    public let onReadFromPage: ((Int) -> Void)?
    public let onAddBookmark: (Int, String, String) -> Void
    public let onDeleteBookmark: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var selectedTab: Tab = .bookmarks
    @ViewState private var newBookmarkNote: String = ""
    @ViewState private var outlineSearchText: String = ""

    public init(
        book: Book,
        currentPageIndex: Int,
        currentPageExcerpt: String,
        outlineItems: [OutlineItem],
        outlineSource: OutlineSource = .embedded,
        isExtractingOutline: Bool = false,
        onJumpToPage: @escaping (Int) -> Void,
        onReadFromPage: ((Int) -> Void)? = nil,
        onAddBookmark: @escaping (Int, String, String) -> Void,
        onDeleteBookmark: @escaping (UUID) -> Void
    ) {
        self.book = book
        self.currentPageIndex = currentPageIndex
        self.currentPageExcerpt = currentPageExcerpt
        self.outlineItems = outlineItems
        self.outlineSource = outlineSource
        self.isExtractingOutline = isExtractingOutline
        self.onJumpToPage = onJumpToPage
        self.onReadFromPage = onReadFromPage
        self.onAddBookmark = onAddBookmark
        self.onDeleteBookmark = onDeleteBookmark
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                Divider()

                switch selectedTab {
                case .bookmarks:
                    bookmarksContent
                case .contents:
                    contentsView
                }
            }
            .navigationTitle(book.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private var bookmarksContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Note for Page \(currentPageIndex + 1) (optional)", text: $newBookmarkNote)
                    .textFieldStyle(.roundedBorder)

                Button {
                    onAddBookmark(currentPageIndex, newBookmarkNote, currentPageExcerpt)
                    newBookmarkNote = ""
                } label: {
                    Label(
                        book.isPageBookmarked(currentPageIndex) ? "Update" : "Add",
                        systemImage: "bookmark.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()

            Divider()

            if book.bookmarks.isEmpty {
                ContentUnavailableView(
                    "No Bookmarks Yet",
                    systemImage: "bookmark",
                    description: Text("Add a bookmark above or tap the bookmark icon in the toolbar while reading.")
                )
            } else {
                List {
                    ForEach(book.bookmarks) { bookmark in
                        HStack(alignment: .top, spacing: 12) {
                            Button {
                                onJumpToPage(bookmark.pageIndex)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(bookmark.displayTitle)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("Page \(bookmark.pageIndex + 1)")
                                            .font(.caption.monospacedDigit())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }

                                    if !bookmark.excerpt.isEmpty {
                                        Text(bookmark.excerpt)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if let onReadFromPage {
                                Button {
                                    onReadFromPage(bookmark.pageIndex)
                                    dismiss()
                                } label: {
                                    Image(systemName: "play.circle")
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                                .help("Read Aloud from Page \(bookmark.pageIndex + 1)")
                            }

                            Button(role: .destructive) {
                                onDeleteBookmark(bookmark.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Delete Bookmark")
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            onDeleteBookmark(book.bookmarks[idx].id)
                        }
                    }
                }
            }
        }
    }

    private var filteredOutlineItems: [OutlineItem] {
        let query = outlineSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return outlineItems }
        return outlineItems.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var activeOutlineItemID: String? {
        outlineItems.last(where: { $0.pageIndex <= currentPageIndex })?.id
    }

    private var contentsView: some View {
        Group {
            if isExtractingOutline {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Extracting Table of Contents & Sections…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if outlineItems.isEmpty {
                ContentUnavailableView(
                    "No Sections Found",
                    systemImage: "list.bullet.indent",
                    description: Text("This PDF has no embedded outline and no recognizable chapter or section headings were detected.")
                )
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if outlineSource != .embedded {
                            Label(outlineSource.badgeText, systemImage: "sparkles")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Label("\(outlineItems.count) sections", systemImage: "list.bullet.indent")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if outlineSource != .embedded {
                            Text("\(outlineItems.count) found")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    if outlineItems.count > 10 {
                        TextField("Filter sections…", text: $outlineSearchText)
                            .textFieldStyle(.roundedBorder)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    }

                    Divider()

                    List(filteredOutlineItems) { item in
                        let isActive = (item.id == activeOutlineItemID)
                        HStack(spacing: 8) {
                            Button {
                                onJumpToPage(item.pageIndex)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    if isActive {
                                        Circle()
                                            .fill(Color.accentColor)
                                            .frame(width: 6, height: 6)
                                    }
                                    Text(item.title)
                                        .fontWeight(isActive || item.depth == 0 ? .semibold : .regular)
                                        .padding(.leading, CGFloat(min(item.depth, 4)) * 14)
                                        .foregroundStyle(isActive ? Color.accentColor : .primary)
                                        .lineLimit(2)
                                    Spacer()
                                    Text("p. \(item.pageIndex + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(isActive ? Color.accentColor : .secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if let onReadFromPage {
                                Button {
                                    onReadFromPage(item.pageIndex)
                                    dismiss()
                                } label: {
                                    Image(systemName: "play.circle")
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                                .help("Read Aloud from \"\(item.title)\"")
                            }
                        }
                    }
                }
            }
        }
    }
}
