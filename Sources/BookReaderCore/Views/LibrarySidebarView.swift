import SwiftUI

public struct LibrarySidebarView: View {
    @ObservedObject public var libraryStore: LibraryStore
    public let onImportTapped: () -> Void

    @ViewState private var searchText = ""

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
                    Text("Upload PDF books to read and listen on Mac and iPad.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        onImportTapped()
                    } label: {
                        Label("Upload PDF", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
            } else {
                List(selection: $libraryStore.selectedBookID) {
                    ForEach(filteredBooks) { book in
                        BookRowView(
                            book: book,
                            thumbnail: libraryStore.loadThumbnailImage(for: book)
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
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    onImportTapped()
                } label: {
                    Label("Upload PDF", systemImage: "plus")
                }
                .help("Upload PDF files")
            }
        }
    }
}

private struct BookRowView: View {
    let book: Book
    let thumbnail: PlatformImage?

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
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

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
