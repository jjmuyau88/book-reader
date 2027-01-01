import PDFKit
import SwiftUI

public struct ReaderWorkspaceView: View {
    public let book: Book
    @ObservedObject public var libraryStore: LibraryStore
    @ObservedObject public var speechController: SpeechController

    @ViewState private var document: PDFDocument?
    @ViewState private var isDownloadingFromCloud = false
    @ViewState private var bookLoadTask: Task<Void, Never>?
    @ViewState private var outlineItems: [OutlineItem] = []
    @ViewState private var outlineSource: OutlineSource = .embedded
    @ViewState private var isExtractingOutline = false
    @ViewState private var outlineExtractionTask: Task<Void, Never>?
    @ViewState private var currentPageIndex: Int = 0
    @ViewState private var showingThemePopover = false
    @ViewState private var showingBookmarksSheet = false
    @ViewState private var showingPageJumpPopover = false
    @ViewState private var showingZoomPopover = false
    @ViewState private var pageJumpInput = ""
    @ViewState private var zoomCommand: PDFZoomCommand?
    @ViewState private var zoomCommandCounter: UInt64 = 0
    @ViewState private var currentScaleFactor: CGFloat = 1.0
    @ViewState private var isAutoScaling = true
    @ViewState private var isPickingStartPoint = false
    @ViewState private var selectedTextLocation: PDFTextSelectionLocation?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    public init(
        book: Book,
        libraryStore: LibraryStore,
        speechController: SpeechController
    ) {
        self.book = book
        self.libraryStore = libraryStore
        self.speechController = speechController
    }

    private var liveBook: Book {
        libraryStore.books.first(where: { $0.id == book.id }) ?? book
    }

    private var theme: ReadingTheme {
        libraryStore.theme
    }

    private var isCurrentPageBookmarked: Bool {
        liveBook.isPageBookmarked(currentPageIndex)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let document {
                PDFDocumentCanvasView(
                    document: document,
                    currentPageIndex: $currentPageIndex,
                    highlightedSentence: speechController.currentSentence,
                    highlightedWordRangeInPage: speechController.currentWordRangeInPage,
                    theme: theme,
                    invertPDFInDarkMode: libraryStore.invertPDFInDarkMode,
                    zoomCommand: zoomCommand,
                    currentScaleFactor: $currentScaleFactor,
                    isAutoScaling: $isAutoScaling,
                    isPickingStartPoint: isPickingStartPoint,
                    onStartReadingRequested: { pageIndex, utf16Offset in
                        isPickingStartPoint = false
                        currentPageIndex = pageIndex
                        speechController.play(fromPage: pageIndex, utf16Offset: utf16Offset)
                    },
                    onSelectionChanged: { location in
                        selectedTextLocation = location
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                SpeechControlBarView(
                    speechController: speechController,
                    currentPageIndex: currentPageIndex,
                    theme: theme,
                    isPickingStartPoint: $isPickingStartPoint,
                    selectedTextLocation: selectedTextLocation
                )
            } else if isDownloadingFromCloud {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("Downloading from iCloud Drive…")
                        .font(.headline)
                    Text(liveBook.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvasBackgroundColor)
            } else {
                ContentUnavailableView(
                    "Unable to Open PDF",
                    systemImage: "exclamationmark.triangle",
                    description: Text("The file for \"\(liveBook.title)\" could not be loaded.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvasBackgroundColor)
            }
        }
        .navigationTitle(liveBook.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                if let document, document.pageCount > 0 {
                    zoomControls

                    pageNavigatorButton(pageCount: document.pageCount)

                    Button {
                        toggleCurrentPageBookmark()
                    } label: {
                        Label(
                            isCurrentPageBookmarked ? "Remove Bookmark" : "Bookmark Page",
                            systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark"
                        )
                    }
                    .keyboardShortcut("d", modifiers: .command)
                    .help(isCurrentPageBookmarked ? "Remove Bookmark on Page \(currentPageIndex + 1)" : "Bookmark Page \(currentPageIndex + 1)")

                    Button {
                        showingBookmarksSheet = true
                    } label: {
                        Label("Bookmarks & Contents", systemImage: "list.bullet.rectangle")
                    }
                    .help("Bookmarks and Table of Contents")
                }

                Button {
                    showingThemePopover.toggle()
                } label: {
                    Label("Theme", systemImage: theme.iconName)
                }
                .popover(isPresented: $showingThemePopover, arrowEdge: .top) {
                    ThemePickerView(
                        theme: $libraryStore.theme,
                        invertPDFInDarkMode: $libraryStore.invertPDFInDarkMode
                    )
                }
                .help("Reading Theme")
            }
        }
        .sheet(isPresented: $showingBookmarksSheet) {
            BookmarksSheetView(
                book: liveBook,
                currentPageIndex: currentPageIndex,
                currentPageExcerpt: currentPageExcerpt(),
                outlineItems: outlineItems,
                outlineSource: outlineSource,
                isExtractingOutline: isExtractingOutline,
                onJumpToPage: { targetPage in
                    jumpToPage(targetPage)
                },
                onReadFromPage: { targetPage in
                    jumpToPage(targetPage, startReading: true)
                },
                onAddBookmark: { pageIndex, note, excerpt in
                    libraryStore.addBookmark(for: liveBook.id, pageIndex: pageIndex, label: note, excerpt: excerpt)
                },
                onDeleteBookmark: { bookmarkID in
                    libraryStore.deleteBookmark(bookmarkID, from: liveBook.id)
                }
            )
        }
        .onAppear {
            loadBook()
        }
        .onChange(of: book.id) { _, _ in
            loadBook()
        }
        .onChange(of: currentPageIndex) { _, newPage in
            libraryStore.updateReadingPosition(for: liveBook.id, pageIndex: newPage)
            speechController.syncToManualPageChange(newPage)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookReaderZoomInRequested)) { _ in
            issueZoom(.zoomIn)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookReaderZoomOutRequested)) { _ in
            issueZoom(.zoomOut)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookReaderZoomFitRequested)) { _ in
            issueZoom(.fitToView)
        }
        .onDisappear {
            bookLoadTask?.cancel()
            outlineExtractionTask?.cancel()
            speechController.stop()
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            if !isCompactWidth {
                Button {
                    issueZoom(.zoomOut)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .disabled(currentScaleFactor <= PDFZoomMath.minScale + 0.01)
                .help("Zoom Out (⌘-)")
            }

            Button {
                showingZoomPopover.toggle()
            } label: {
                Text(isAutoScaling ? "Fit" : PDFZoomMath.percentageString(for: currentScaleFactor))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .frame(minWidth: 38)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingZoomPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Zoom")
                            .font(.headline)
                        Spacer()
                        Text(PDFZoomMath.percentageString(for: currentScaleFactor))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { Double(currentScaleFactor) },
                                set: { issueZoom(.setScale(CGFloat($0))) }
                            ),
                            in: Double(PDFZoomMath.minScale)...Double(PDFZoomMath.maxScale),
                            step: 0.05
                        )
                        HStack {
                            Text("25%")
                            Spacer()
                            Text("100%")
                            Spacer()
                            Text("250%")
                            Spacer()
                            Text("500%")
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        Button {
                            issueZoom(.fitToView)
                        } label: {
                            Text("Fit")
                                .font(.caption.weight(isAutoScaling ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isAutoScaling ? Color.accentColor : Color.secondary.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .foregroundStyle(isAutoScaling ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)

                        ForEach(PDFZoomMath.presets, id: \.self) { preset in
                            let isSelected = !isAutoScaling && abs(currentScaleFactor - preset) < 0.03
                            Button {
                                issueZoom(.setScale(preset))
                            } label: {
                                Text(PDFZoomMath.percentageString(for: preset))
                                    .font(.caption.monospacedDigit().weight(isSelected ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                #if os(macOS)
                .frame(width: 268)
                #else
                .frame(minWidth: 250, idealWidth: 280, maxWidth: .infinity)
                .presentationDetents([.fraction(0.35), .medium])
                #endif
            }
            .help("Zoom Options")

            if !isCompactWidth {
                Button {
                    issueZoom(.zoomIn)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .disabled(currentScaleFactor >= PDFZoomMath.maxScale - 0.01)
                .help("Zoom In (⌘+)")
            }
        }
    }

    private func issueZoom(_ action: PDFZoomAction) {
        zoomCommandCounter &+= 1
        zoomCommand = PDFZoomCommand(id: zoomCommandCounter, action: action)
    }

    private func pageNavigatorButton(pageCount: Int) -> some View {
        Button {
            pageJumpInput = "\(currentPageIndex + 1)"
            showingPageJumpPopover.toggle()
        } label: {
            Text("\(currentPageIndex + 1) / \(pageCount)")
                .font(.caption.monospacedDigit().weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingPageJumpPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Go to Page")
                    .font(.headline)

                HStack(spacing: 8) {
                    TextField("1–\(pageCount)", text: $pageJumpInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit { commitPageJump(pageCount: pageCount) }

                    Button("Go") {
                        commitPageJump(pageCount: pageCount)
                    }
                    .buttonStyle(.borderedProminent)
                }

                if pageCount > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { newVal in
                                let target = Int(newVal.rounded())
                                if target != currentPageIndex {
                                    jumpToPage(target)
                                    pageJumpInput = "\(target + 1)"
                                }
                            }
                        ),
                        in: 0...Double(pageCount - 1),
                        step: 1
                    )
                }
            }
            .padding(14)
            .frame(width: 220)
        }
        .help("Jump to Page")
    }

    private func commitPageJump(pageCount: Int) {
        guard let parsed = Int(pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return
        }
        let targetIndex = max(0, min(parsed - 1, pageCount - 1))
        jumpToPage(targetIndex)
        showingPageJumpPopover = false
    }

    private func jumpToPage(_ targetPage: Int, startReading: Bool = false) {
        guard let document, document.pageCount > 0 else { return }
        let clamped = max(0, min(targetPage, document.pageCount - 1))
        let shouldPlay = startReading || speechController.isPlaying
        if speechController.isActive {
            speechController.stop()
        }
        isPickingStartPoint = false
        currentPageIndex = clamped
        libraryStore.updateReadingPosition(for: liveBook.id, pageIndex: clamped, sentenceIndex: 0)
        if shouldPlay {
            speechController.play(fromPage: clamped, startingSentenceIndex: 0)
        }
    }

    private func toggleCurrentPageBookmark() {
        let excerpt = currentPageExcerpt()
        libraryStore.toggleBookmark(
            for: liveBook.id,
            pageIndex: currentPageIndex,
            label: "",
            excerpt: excerpt
        )
    }

    private func currentPageExcerpt() -> String {
        guard let page = document?.page(at: currentPageIndex) else { return "" }
        return PDFTextExtractor.excerpt(from: page)
    }

    private func loadBook() {
        bookLoadTask?.cancel()
        outlineExtractionTask?.cancel()

        let targetBook = liveBook
        if libraryStore.isPDFDownloaded(for: targetBook) {
            isDownloadingFromCloud = false
            finishLoadingBook(targetBook, from: libraryStore.pdfURL(for: targetBook))
            return
        }

        document = nil
        outlineItems = []
        isExtractingOutline = false
        isDownloadingFromCloud = true
        let targetBookID = targetBook.id

        bookLoadTask = Task {
            let readyURL = await libraryStore.preparePDFForReading(for: targetBook)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.liveBook.id == targetBookID else { return }
                self.isDownloadingFromCloud = false
                self.finishLoadingBook(self.liveBook, from: readyURL)
            }
        }
    }

    private func finishLoadingBook(_ targetBook: Book, from url: URL?) {
        let loaded = url.flatMap { PDFDocument(url: $0) }
        self.document = loaded
        self.isAutoScaling = true
        self.zoomCommand = nil
        self.isPickingStartPoint = false
        self.selectedTextLocation = nil

        let restoredPage = max(0, min(targetBook.lastPageIndex, max((loaded?.pageCount ?? 1) - 1, 0)))
        self.currentPageIndex = restoredPage

        speechController.onPageChangeRequested = { newPage in
            self.currentPageIndex = newPage
        }
        speechController.onPositionChanged = { pageIdx, sentenceIdx in
            libraryStore.updateReadingPosition(for: targetBook.id, pageIndex: pageIdx, sentenceIndex: sentenceIdx)
        }
        speechController.loadDocument(
            loaded,
            bookTitle: targetBook.title,
            initialPageIndex: restoredPage,
            initialSentenceIndex: targetBook.lastSentenceIndex
        )

        // Check fast embedded outline first; fall back to background auto-extraction when unavailable.
        if let loaded, let url {
            let embedded = PDFOutlineExtractor.extractEmbeddedOutline(from: loaded)
            if !embedded.isEmpty {
                self.outlineItems = embedded
                self.outlineSource = .embedded
                self.isExtractingOutline = false
            } else {
                self.outlineItems = []
                self.outlineSource = .detectedSections
                self.isExtractingOutline = true
                let targetBookID = targetBook.id
                self.outlineExtractionTask = Task.detached(priority: .userInitiated) {
                    let extracted: ExtractedOutline
                    if let backgroundDoc = PDFDocument(url: url) {
                        extracted = PDFOutlineExtractor.extractOutlineWithFallback(from: backgroundDoc)
                    } else {
                        extracted = .empty
                    }
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard self.liveBook.id == targetBookID else { return }
                        self.outlineItems = extracted.items
                        self.outlineSource = extracted.source
                        self.isExtractingOutline = false
                    }
                }
            }
        } else {
            self.outlineItems = []
            self.outlineSource = .embedded
            self.isExtractingOutline = false
        }
    }
}
