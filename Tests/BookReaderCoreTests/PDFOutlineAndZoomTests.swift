import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import BookReaderCore

@Suite("Zoom & Auto-Extracted Outline")
struct PDFOutlineAndZoomTests {

    @Test("Zoom math steps smoothly through stops and clamps at bounds")
    func zoomStepProgression() {
        #expect(PDFZoomMath.nextZoomInScale(from: 1.0) == 1.25)
        #expect(PDFZoomMath.nextZoomInScale(from: 1.12) == 1.25)
        #expect(PDFZoomMath.nextZoomInScale(from: 5.0) == PDFZoomMath.maxScale)

        #expect(PDFZoomMath.nextZoomOutScale(from: 1.0) == 0.75)
        #expect(PDFZoomMath.nextZoomOutScale(from: 1.12) == 1.0)
        #expect(PDFZoomMath.nextZoomOutScale(from: 0.25) == PDFZoomMath.minScale)

        #expect(PDFZoomMath.percentageString(for: 1.25) == "125%")
        #expect(PDFZoomMath.percentageString(for: 9.0) == "500%")
        #expect(PDFZoomMath.percentageString(for: 0.05) == "25%")
    }

    @Test("Extracts printed Table of Contents and calibrates front-matter page offset")
    func extractsPrintedTOCWithPageOffsetCalibration() throws {
        // Page 0: Cover
        // Page 1: Printed Table of Contents (printed page 1 corresponds to PDF page index 2 -> offset +1)
        // Page 2: Chapter 1: Awakening (printed page 1)
        // Page 3: Body continuation
        // Page 4: Chapter 2: The Journey (printed page 3)
        // Page 5: Epilogue (printed page 4)
        let pdfURL = try TestPDFGenerator.makeSamplePDF(
            pages: [
                "The Great Book\nBy Author Name",
                """
                Table of Contents
                Chapter 1: Awakening ........ 1
                Chapter 2: The Journey ...... 3
                Epilogue .................... 4
                """,
                "Chapter 1: Awakening\n\nIt was a bright cold morning when everything changed.",
                "The journey continued across the quiet valley with steady steps.",
                "Chapter 2: The Journey\n\nAt dawn they packed their maps and headed north.",
                "Epilogue\n\nYears later, the story was still remembered."
            ]
        )
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        let document = try #require(PDFDocument(url: pdfURL))
        #expect(PDFOutlineExtractor.extractEmbeddedOutline(from: document).isEmpty)

        let extracted = PDFOutlineExtractor.extractOutlineWithFallback(from: document)
        #expect(extracted.source == .tableOfContentsPage)
        #expect(extracted.items.count == 3)
        #expect(extracted.items[0].title == "Chapter 1: Awakening")
        #expect(extracted.items[0].pageIndex == 2)
        #expect(extracted.items[1].title == "Chapter 2: The Journey")
        #expect(extracted.items[1].pageIndex == 4)
        #expect(extracted.items[2].title == "Epilogue")
        #expect(extracted.items[2].pageIndex == 5)
    }

    @Test("Detects sections from typography and headings while ignoring running headers")
    func detectsSectionsByTypographyAndIgnoresRunningHeaders() throws {
        let pdfURL = try makeStyledSamplePDF(pages: [
            [
                ("MY SAMPLE BOOK", 10, false),
                ("Part I", 22, true),
                ("Foundations", 20, true),
                ("This opening body paragraph introduces the book in normal size font.", 12, false)
            ],
            [
                ("MY SAMPLE BOOK", 10, false),
                ("1. Getting Started", 17, true),
                ("Here is regular body prose explaining how the system works in detail.", 12, false),
                ("1.1 Core Concepts", 14, true),
                ("More explanatory prose in normal 12pt body text for the reader.", 12, false)
            ],
            [
                ("MY SAMPLE BOOK", 10, false),
                ("Continuation of the previous discussion with standard body sentences.", 12, false)
            ],
            [
                ("MY SAMPLE BOOK", 10, false),
                ("2. Advanced Topics", 17, true),
                ("Deep dive body text covering advanced ideas and techniques.", 12, false)
            ]
        ])
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        let document = try #require(PDFDocument(url: pdfURL))
        let extracted = PDFOutlineExtractor.extractOutlineWithFallback(from: document)

        #expect(extracted.source == .detectedSections)
        let titles = extracted.items.map(\.title)
        #expect(!titles.contains("MY SAMPLE BOOK"))
        #expect(titles.contains("Part I: Foundations"))
        #expect(titles.contains("1. Getting Started"))
        #expect(titles.contains("1.1 Core Concepts"))
        #expect(titles.contains("2. Advanced Topics"))

        let partItem = try #require(extracted.items.first { $0.title == "Part I: Foundations" })
        let chapterItem = try #require(extracted.items.first { $0.title == "1. Getting Started" })
        let subItem = try #require(extracted.items.first { $0.title == "1.1 Core Concepts" })
        #expect(partItem.depth < chapterItem.depth)
        #expect(chapterItem.depth < subItem.depth)
        #expect(chapterItem.pageIndex == 1)
    }

    @Test("Maps UTF-16 click/selection offsets to the exact sentence on a page")
    func mapsUTF16OffsetToExactSentence() {
        let raw = "First sentence here. Second sentence starts in the middle. Third sentence finishes the page."
        let sentences = PDFTextExtractor.extractSentences(from: raw, pageIndex: 0)
        #expect(sentences.count == 3)

        let nsRaw = raw as NSString
        let middleWordRange = nsRaw.range(of: "middle")
        #expect(PDFTextExtractor.sentenceIndex(in: sentences, forUTF16Offset: middleWordRange.location) == 1)

        // Offset right at start maps to first sentence.
        #expect(PDFTextExtractor.sentenceIndex(in: sentences, forUTF16Offset: 0) == 0)

        // Offset past end clamps to final sentence.
        #expect(PDFTextExtractor.sentenceIndex(in: sentences, forUTF16Offset: nsRaw.length + 10) == 2)
    }

    @Test("SpeechController ranks natural human voices ahead of novelty voices")
    @MainActor
    func voiceRankingPrioritizesHumanVoices() {
        let suiteName = "BookReaderVoiceTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = SpeechController(userDefaults: defaults)
        if let selected = controller.selectedVoiceOption {
            let hasHumanVoice = controller.availableVoices.contains { !$0.isNovelty }
            if hasHumanVoice {
                #expect(!selected.isNovelty)
            }
        }
    }

    private func makeStyledSamplePDF(pages: [[(text: String, fontSize: CGFloat, bold: Bool)]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-reader-styled-\(UUID().uuidString).pdf")

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "PDFOutlineAndZoomTests", code: 1)
        }

        for pageBlocks in pages {
            context.beginPDFPage(nil)
            let mutable = NSMutableAttributedString()
            for (idx, block) in pageBlocks.enumerated() {
                let fontName = (block.bold ? "Helvetica-Bold" : "Helvetica") as CFString
                let font = CTFontCreateWithName(fontName, block.fontSize, nil)
                let suffix = idx < pageBlocks.count - 1 ? "\n" : ""
                mutable.append(
                    NSAttributedString(
                        string: block.text + suffix,
                        attributes: [.font: font]
                    )
                )
            }
            let framesetter = CTFramesetterCreateWithAttributedString(mutable)
            let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}
