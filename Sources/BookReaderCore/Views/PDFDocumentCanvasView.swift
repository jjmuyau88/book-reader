import PDFKit
import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

public struct PDFDocumentCanvasView: View {
    public let document: PDFDocument
    @Binding public var currentPageIndex: Int
    public let highlightedSentence: SpeechSentence?
    public let highlightedWordRangeInPage: NSRange?
    public let theme: ReadingTheme
    public let invertPDFInDarkMode: Bool
    public let zoomCommand: PDFZoomCommand?
    @Binding public var currentScaleFactor: CGFloat
    @Binding public var isAutoScaling: Bool
    public let isPickingStartPoint: Bool
    public let onStartReadingRequested: ((Int, Int) -> Void)?
    public let onSelectionChanged: ((PDFTextSelectionLocation?) -> Void)?

    public init(
        document: PDFDocument,
        currentPageIndex: Binding<Int>,
        highlightedSentence: SpeechSentence?,
        highlightedWordRangeInPage: NSRange?,
        theme: ReadingTheme,
        invertPDFInDarkMode: Bool,
        zoomCommand: PDFZoomCommand? = nil,
        currentScaleFactor: Binding<CGFloat> = .constant(1.0),
        isAutoScaling: Binding<Bool> = .constant(true),
        isPickingStartPoint: Bool = false,
        onStartReadingRequested: ((Int, Int) -> Void)? = nil,
        onSelectionChanged: ((PDFTextSelectionLocation?) -> Void)? = nil
    ) {
        self.document = document
        self._currentPageIndex = currentPageIndex
        self.highlightedSentence = highlightedSentence
        self.highlightedWordRangeInPage = highlightedWordRangeInPage
        self.theme = theme
        self.invertPDFInDarkMode = invertPDFInDarkMode
        self.zoomCommand = zoomCommand
        self._currentScaleFactor = currentScaleFactor
        self._isAutoScaling = isAutoScaling
        self.isPickingStartPoint = isPickingStartPoint
        self.onStartReadingRequested = onStartReadingRequested
        self.onSelectionChanged = onSelectionChanged
    }

    private var shouldInvertColors: Bool {
        theme == .dark && invertPDFInDarkMode
    }

    public var body: some View {
        ZStack {
            PlatformPDFViewRepresentable(
                document: document,
                currentPageIndex: $currentPageIndex,
                highlightedSentence: highlightedSentence,
                highlightedWordRangeInPage: highlightedWordRangeInPage,
                theme: theme,
                invertPDFInDarkMode: shouldInvertColors,
                zoomCommand: zoomCommand,
                currentScaleFactor: $currentScaleFactor,
                isAutoScaling: $isAutoScaling,
                isPickingStartPoint: isPickingStartPoint,
                onStartReadingRequested: onStartReadingRequested,
                onSelectionChanged: onSelectionChanged
            )
            .modifier(PDFThemeVisualModifier(theme: theme, invertPDFInDarkMode: shouldInvertColors))

            if theme == .sepia {
                Color(red: 0.86, green: 0.72, blue: 0.48)
                    .opacity(0.24)
                    .blendMode(.multiply)
                    .allowsHitTesting(false)
            }
        }
        .background(theme.canvasBackgroundColor)
    }
}

private struct PDFThemeVisualModifier: ViewModifier {
    let theme: ReadingTheme
    let invertPDFInDarkMode: Bool

    func body(content: Content) -> some View {
        if theme == .dark && invertPDFInDarkMode {
            content
                .colorInvert()
                .hueRotation(.degrees(180))
                .contrast(0.92)
        } else {
            content
        }
    }
}

@MainActor
private final class PDFViewCoordinator: NSObject {
    var parent: PlatformPDFViewRepresentable
    weak var pdfView: PDFView?
    var isProgrammaticNavigation = false
    var isProgrammaticZoom = false
    var lastScrolledSentenceID: String?
    var lastBoundDocumentID: ObjectIdentifier?
    var lastHandledZoomCommandID: UInt64 = 0

    init(parent: PlatformPDFViewRepresentable) {
        self.parent = parent
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func attach(to pdfView: PDFView) {
        self.pdfView = pdfView
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePageChanged(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScaleChanged(_:)),
            name: .PDFViewScaleChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSelectionChanged(_:)),
            name: .PDFViewSelectionChanged,
            object: pdfView
        )
    }

    @objc private func handleSelectionChanged(_ notification: Notification) {
        guard let pdfView else { return }
        let location = Self.resolveSelectionLocation(in: pdfView)
        Task { @MainActor [weak self] in
            self?.parent.onSelectionChanged?(location)
        }
    }

    static func resolveSelectionLocation(in pdfView: PDFView) -> PDFTextSelectionLocation? {
        guard let document = pdfView.document,
              let selection = pdfView.currentSelection,
              let rawString = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawString.isEmpty,
              let page = selection.pages.first else {
            return nil
        }

        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound, pageIndex >= 0, pageIndex < document.pageCount else {
            return nil
        }

        var offset = 0
        if selection.numberOfTextRanges(on: page) > 0 {
            let range = selection.range(at: 0, on: page)
            if range.location != NSNotFound {
                offset = range.location
            }
        }

        let condensed = rawString
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let preview = condensed.count > 64 ? String(condensed.prefix(64)) + "…" : condensed
        return PDFTextSelectionLocation(pageIndex: pageIndex, utf16Offset: offset, previewText: preview)
    }

    static func resolvePointLocation(_ viewPoint: CGPoint, in pdfView: PDFView) -> (pageIndex: Int, utf16Offset: Int)? {
        guard let document = pdfView.document,
              let page = pdfView.page(for: viewPoint, nearest: true) else {
            return nil
        }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound, pageIndex >= 0, pageIndex < document.pageCount else { return nil }
        let pagePoint = pdfView.convert(viewPoint, to: page)

        let charIndex = page.characterIndex(at: pagePoint)
        if charIndex != NSNotFound, charIndex >= 0 {
            return (pageIndex, charIndex)
        }

        if let lineSelection = page.selectionForLine(at: pagePoint),
           lineSelection.numberOfTextRanges(on: page) > 0 {
            let range = lineSelection.range(at: 0, on: page)
            if range.location != NSNotFound {
                return (pageIndex, range.location)
            }
        }

        return (pageIndex, 0)
    }

    #if os(iOS)
    weak var pickStartTapRecognizer: UITapGestureRecognizer?

    @objc func handlePickStartTap(_ gesture: UITapGestureRecognizer) {
        guard parent.isPickingStartPoint,
              gesture.state == .ended,
              let pdfView else {
            return
        }
        let point = gesture.location(in: pdfView)
        if let resolved = Self.resolvePointLocation(point, in: pdfView) {
            parent.onStartReadingRequested?(resolved.pageIndex, resolved.utf16Offset)
        }
    }
    #endif

    @objc private func handlePageChanged(_ notification: Notification) {
        guard !isProgrammaticNavigation,
              let pdfView,
              let document = pdfView.document,
              let currentPage = pdfView.currentPage else {
            return
        }

        let index = document.index(for: currentPage)
        guard index != NSNotFound, index >= 0, index < document.pageCount else { return }

        if parent.currentPageIndex != index {
            let newIndex = index
            Task { @MainActor [weak self] in
                guard let self, !self.isProgrammaticNavigation else { return }
                if self.parent.currentPageIndex != newIndex {
                    self.parent.currentPageIndex = newIndex
                }
            }
        }
    }

    @objc private func handleScaleChanged(_ notification: Notification) {
        guard !isProgrammaticZoom, let pdfView else { return }
        reportScale(from: pdfView)
    }

    private func reportScale(from pdfView: PDFView) {
        let newScale = PDFZoomMath.clamp(pdfView.scaleFactor)
        let newAutoScales = pdfView.autoScales
        Task { @MainActor [weak self] in
            guard let self else { return }
            if abs(self.parent.currentScaleFactor - newScale) > 0.005 {
                self.parent.currentScaleFactor = newScale
            }
            if self.parent.isAutoScaling != newAutoScales {
                self.parent.isAutoScaling = newAutoScales
            }
        }
    }

    func sync(pdfView: PDFView, with view: PlatformPDFViewRepresentable) {
        self.parent = view

        let incomingDocID = ObjectIdentifier(view.document)
        let documentChanged = (lastBoundDocumentID != incomingDocID)
        if documentChanged {
            lastBoundDocumentID = incomingDocID
            lastScrolledSentenceID = nil
            isProgrammaticNavigation = true
            isProgrammaticZoom = true
            pdfView.document = view.document
            pdfView.minScaleFactor = PDFZoomMath.minScale
            pdfView.maxScaleFactor = PDFZoomMath.maxScale
            pdfView.autoScales = true
            if let page = view.document.page(at: max(0, min(view.currentPageIndex, max(view.document.pageCount - 1, 0)))) {
                pdfView.go(to: page)
            }
            isProgrammaticZoom = false
            isProgrammaticNavigation = false
            reportScale(from: pdfView)
        }

        // Apply any pending zoom command from toolbar, popover, or menu shortcuts.
        if let command = view.zoomCommand, command.id != lastHandledZoomCommandID {
            lastHandledZoomCommandID = command.id
            applyZoomCommand(command.action, to: pdfView)
        }

        // Set background color taking dark-mode color inversion into account so the page gutter stays dark.
        if view.theme == .dark && view.invertPDFInDarkMode {
            pdfView.backgroundColor = PlatformColor(red: 0.90, green: 0.90, blue: 0.88, alpha: 1.0)
        } else {
            pdfView.backgroundColor = view.theme.pdfViewBackgroundPlatformColor
        }

        // Navigate if binding page index differs from visible PDFView page.
        if !documentChanged,
           let document = pdfView.document,
           view.currentPageIndex >= 0,
           view.currentPageIndex < document.pageCount {
            let visibleIndex = pdfView.currentPage.map { document.index(for: $0) } ?? NSNotFound
            if visibleIndex != view.currentPageIndex,
               let targetPage = document.page(at: view.currentPageIndex) {
                isProgrammaticNavigation = true
                pdfView.go(to: targetPage)
                isProgrammaticNavigation = false
            }
        }

        // Apply spoken sentence & word highlights.
        applyHighlights(on: pdfView, view: view)
    }

    private func applyZoomCommand(_ action: PDFZoomAction, to pdfView: PDFView) {
        isProgrammaticZoom = true
        pdfView.minScaleFactor = PDFZoomMath.minScale
        pdfView.maxScaleFactor = PDFZoomMath.maxScale

        switch action {
        case .zoomIn:
            let target = PDFZoomMath.nextZoomInScale(from: pdfView.scaleFactor)
            pdfView.autoScales = false
            pdfView.scaleFactor = target
        case .zoomOut:
            let target = PDFZoomMath.nextZoomOutScale(from: pdfView.scaleFactor)
            pdfView.autoScales = false
            pdfView.scaleFactor = target
        case .fitToView:
            pdfView.autoScales = true
            let fitScale = pdfView.scaleFactorForSizeToFit
            if fitScale > 0 {
                pdfView.scaleFactor = PDFZoomMath.clamp(fitScale)
            }
        case .setScale(let requested):
            pdfView.autoScales = false
            pdfView.scaleFactor = PDFZoomMath.clamp(requested)
        }

        isProgrammaticZoom = false
        reportScale(from: pdfView)
    }

    private func applyHighlights(on pdfView: PDFView, view: PlatformPDFViewRepresentable) {
        guard let sentence = view.highlightedSentence,
              let page = pdfView.document?.page(at: sentence.pageIndex) else {
            if pdfView.highlightedSelections != nil {
                pdfView.highlightedSelections = nil
            }
            lastScrolledSentenceID = nil
            return
        }

        var selections: [PDFSelection] = []
        let sentenceHighlightColor = (view.theme == .dark && view.invertPDFInDarkMode)
            ? view.theme.pdfInvertedDarkHighlightPlatformColor
            : view.theme.pdfHighlightPlatformColor

        var sentenceSelection: PDFSelection?
        if let selection = page.selection(for: sentence.pageUTF16Range) {
            selection.color = sentenceHighlightColor
            selections.append(selection)
            sentenceSelection = selection
        }

        if let wordRange = view.highlightedWordRangeInPage,
           let wordSelection = page.selection(for: wordRange) {
            wordSelection.color = (view.theme == .dark && view.invertPDFInDarkMode)
                ? PlatformColor(red: 0.12, green: 0.35, blue: 0.88, alpha: 0.65)
                : PlatformColor(red: 1.0, green: 0.58, blue: 0.0, alpha: 0.55)
            selections.append(wordSelection)
        }

        pdfView.highlightedSelections = selections.isEmpty ? nil : selections

        if lastScrolledSentenceID != sentence.id {
            lastScrolledSentenceID = sentence.id
            if let sentenceSelection {
                isProgrammaticNavigation = true
                pdfView.go(to: sentenceSelection)
                isProgrammaticNavigation = false
            }
        }
    }
}

#if os(macOS)
private final class InteractiveMacPDFView: PDFView {
    var isPickingStartPoint: Bool = false
    var onStartReadingRequested: ((Int, Int) -> Void)?
    private var pendingMenuTarget: (pageIndex: Int, utf16Offset: Int)?

    override func mouseDown(with event: NSEvent) {
        let shouldPickHere = isPickingStartPoint || event.modifierFlags.contains(.option)
        if shouldPickHere {
            let point = convert(event.locationInWindow, from: nil)
            if let resolved = PDFViewCoordinator.resolvePointLocation(point, in: self) {
                onStartReadingRequested?(resolved.pageIndex, resolved.utf16Offset)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let point = convert(event.locationInWindow, from: nil)

        if let selectionLocation = PDFViewCoordinator.resolveSelectionLocation(in: self) {
            pendingMenuTarget = (selectionLocation.pageIndex, selectionLocation.utf16Offset)
        } else {
            pendingMenuTarget = PDFViewCoordinator.resolvePointLocation(point, in: self)
        }

        if pendingMenuTarget != nil {
            let readItem = NSMenuItem(
                title: "Read Aloud from Here",
                action: #selector(readAloudFromContextMenu),
                keyEquivalent: ""
            )
            readItem.target = self
            menu.insertItem(readItem, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        return menu
    }

    @objc private func readAloudFromContextMenu() {
        guard let target = pendingMenuTarget else { return }
        onStartReadingRequested?(target.pageIndex, target.utf16Offset)
    }
}

private struct PlatformPDFViewRepresentable: NSViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int
    let highlightedSentence: SpeechSentence?
    let highlightedWordRangeInPage: NSRange?
    let theme: ReadingTheme
    let invertPDFInDarkMode: Bool
    let zoomCommand: PDFZoomCommand?
    @Binding var currentScaleFactor: CGFloat
    @Binding var isAutoScaling: Bool
    let isPickingStartPoint: Bool
    let onStartReadingRequested: ((Int, Int) -> Void)?
    let onSelectionChanged: ((PDFTextSelectionLocation?) -> Void)?

    func makeCoordinator() -> PDFViewCoordinator {
        PDFViewCoordinator(parent: self)
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = InteractiveMacPDFView()
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.minScaleFactor = PDFZoomMath.minScale
        pdfView.maxScaleFactor = PDFZoomMath.maxScale
        pdfView.autoScales = true
        pdfView.isPickingStartPoint = isPickingStartPoint
        pdfView.onStartReadingRequested = onStartReadingRequested
        context.coordinator.attach(to: pdfView)
        context.coordinator.sync(pdfView: pdfView, with: self)
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if let interactive = pdfView as? InteractiveMacPDFView {
            interactive.isPickingStartPoint = isPickingStartPoint
            interactive.onStartReadingRequested = onStartReadingRequested
        }
        context.coordinator.sync(pdfView: pdfView, with: self)
    }
}
#elseif os(iOS)
private struct PlatformPDFViewRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPageIndex: Int
    let highlightedSentence: SpeechSentence?
    let highlightedWordRangeInPage: NSRange?
    let theme: ReadingTheme
    let invertPDFInDarkMode: Bool
    let zoomCommand: PDFZoomCommand?
    @Binding var currentScaleFactor: CGFloat
    @Binding var isAutoScaling: Bool
    let isPickingStartPoint: Bool
    let onStartReadingRequested: ((Int, Int) -> Void)?
    let onSelectionChanged: ((PDFTextSelectionLocation?) -> Void)?

    func makeCoordinator() -> PDFViewCoordinator {
        PDFViewCoordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.minScaleFactor = PDFZoomMath.minScale
        pdfView.maxScaleFactor = PDFZoomMath.maxScale
        pdfView.autoScales = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(PDFViewCoordinator.handlePickStartTap(_:)))
        tap.cancelsTouchesInView = false
        tap.isEnabled = isPickingStartPoint
        context.coordinator.pickStartTapRecognizer = tap
        pdfView.addGestureRecognizer(tap)

        context.coordinator.attach(to: pdfView)
        context.coordinator.sync(pdfView: pdfView, with: self)
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        context.coordinator.pickStartTapRecognizer?.isEnabled = isPickingStartPoint
        context.coordinator.sync(pdfView: pdfView, with: self)
    }
}
#endif
