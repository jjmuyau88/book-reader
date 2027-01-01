import Foundation
import PDFKit
import Testing
@testable import BookReaderCore

@Suite("PDF Text Extraction")
struct PDFTextExtractorTests {

    @Test("Normalizes line wraps and hyphenated words with exact UTF-16 offset map")
    func normalizeJoinsLineWrapsAndHyphenatedWords() {
        let raw = "The quick brown\nfox jumps over the la-\nzy dog.\n\nSecond paragraph starts here."
        let normalized = PDFTextExtractor.normalizePageText(raw)

        #expect(
            normalized.text ==
            "The quick brown fox jumps over the lazy dog.\nSecond paragraph starts here."
        )
        #expect(normalized.text.utf16.count == normalized.utf16Map.count)

        let nsRaw = raw as NSString
        let nsNorm = normalized.text as NSString
        let foxRange = nsNorm.range(of: "fox")
        #expect(foxRange.location != NSNotFound)
        let mappedFoxStart = normalized.utf16Map[foxRange.location]
        #expect(nsRaw.substring(with: NSRange(location: mappedFoxStart, length: 3)) == "fox")
    }

    @Test("Preserves paragraph boundaries and maps spoken words back to original page range")
    func extractSentencesPreservesParagraphsAndWordRanges() throws {
        let raw = "Chapter One\n\nFirst sentence wraps\nacross two lines. Second sentence ends cleanly!"
        let sentences = PDFTextExtractor.extractSentences(from: raw, pageIndex: 2)

        #expect(sentences.count == 3)
        #expect(sentences[0].spokenText == "Chapter One")
        #expect(sentences[0].pageIndex == 2)
        #expect(sentences[1].spokenText == "First sentence wraps across two lines.")
        #expect(sentences[2].spokenText == "Second sentence ends cleanly!")

        let nsRaw = raw as NSString
        for sentence in sentences {
            #expect(sentence.pageUTF16Range.length > 0)
            #expect(sentence.pageUTF16Range.location + sentence.pageUTF16Range.length <= nsRaw.length)
        }

        let nsSentence = sentences[1].spokenText as NSString
        let acrossRange = nsSentence.range(of: "across")
        let mappedRange = try #require(sentences[1].pageRange(forSpokenRange: acrossRange))
        #expect(nsRaw.substring(with: mappedRange) == "across")
    }

    @Test("Extracts sentences from a real PDFPage and creates valid PDFSelection highlights")
    func extractSentencesFromRealPDFPage() throws {
        let pdfURL = try TestPDFGenerator.makeSamplePDF(
            pages: [
                "Hello world. This is a sample PDF book page.",
                "Page two continues the story with another sentence."
            ]
        )
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        let document = try #require(PDFDocument(url: pdfURL))
        #expect(document.pageCount == 2)

        let firstPage = try #require(document.page(at: 0))
        let sentences = PDFTextExtractor.extractSentences(from: firstPage, pageIndex: 0)
        #expect(sentences.count == 2)
        #expect(sentences[0].spokenText == "Hello world.")
        #expect(sentences[1].spokenText == "This is a sample PDF book page.")

        let selection = try #require(firstPage.selection(for: sentences[1].pageUTF16Range))
        #expect(selection.string?.contains("sample PDF book page") == true)
    }
}
