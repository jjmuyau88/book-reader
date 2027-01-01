import Foundation
import NaturalLanguage
import PDFKit

public enum PDFTextExtractor {

    /// Normalized text built from a raw page string while preserving an exact UTF-16 map
    /// from every code unit in `normalized` back to its UTF-16 offset in the original string.
    public struct NormalizedText: Sendable, Equatable {
        public let text: String
        public let utf16Map: [Int]
    }

    /// Normalizes PDF page text for natural text-to-speech while retaining exact UTF-16 offsets
    /// back into `PDFPage.string` so spoken sentences and words can be highlighted on the PDF.
    public static func normalizePageText(_ raw: String) -> NormalizedText {
        let sourceUnits = Array(raw.utf16)
        let count = sourceUnits.count
        var outUnits: [UInt16] = []
        var map: [Int] = []
        outUnits.reserveCapacity(count)
        map.reserveCapacity(count)

        let space: UInt16 = 0x20
        let newline: UInt16 = 0x0A
        let carriageReturn: UInt16 = 0x0D
        let tab: UInt16 = 0x09
        let hyphen: UInt16 = 0x2D
        let softHyphen: UInt16 = 0x00AD

        func isLineBreak(_ unit: UInt16) -> Bool {
            unit == newline || unit == carriageReturn
        }

        func isHorizontalSpace(_ unit: UInt16) -> Bool {
            unit == space || unit == tab || unit == 0x00A0
        }

        func isLetter(_ unit: UInt16) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.letters.contains(scalar)
        }

        var i = 0
        while i < count {
            let unit = sourceUnits[i]

            // Skip soft hyphens completely.
            if unit == softHyphen {
                i += 1
                continue
            }

            // Rejoin hyphenated line wraps like "read-\ning" -> "reading".
            if unit == hyphen, i > 0, isLetter(sourceUnits[i - 1]) {
                var lookahead = i + 1
                if lookahead < count && sourceUnits[lookahead] == carriageReturn {
                    lookahead += 1
                }
                if lookahead < count && sourceUnits[lookahead] == newline {
                    lookahead += 1
                    while lookahead < count && isHorizontalSpace(sourceUnits[lookahead]) {
                        lookahead += 1
                    }
                    if lookahead < count && isLetter(sourceUnits[lookahead]) {
                        i = lookahead
                        continue
                    }
                }
            }

            // Handle line breaks: preserve paragraph breaks (\n\n), turn single wraps into spaces.
            if isLineBreak(unit) {
                let firstBreakIndex = i
                var breakCount = 0
                while i < count && (isLineBreak(sourceUnits[i]) || isHorizontalSpace(sourceUnits[i])) {
                    if sourceUnits[i] == carriageReturn {
                        breakCount += 1
                        if i + 1 < count && sourceUnits[i + 1] == newline {
                            i += 1
                        }
                    } else if sourceUnits[i] == newline {
                        breakCount += 1
                    }
                    i += 1
                }

                if breakCount >= 2 {
                    if outUnits.last == space {
                        outUnits.removeLast()
                        map.removeLast()
                    }
                    if let last = outUnits.last, last != newline {
                        outUnits.append(newline)
                        map.append(firstBreakIndex)
                    }
                } else {
                    if let last = outUnits.last, last != space && last != newline {
                        outUnits.append(space)
                        map.append(firstBreakIndex)
                    }
                }
                continue
            }

            // Collapse runs of horizontal whitespace into a single space.
            if isHorizontalSpace(unit) {
                if let last = outUnits.last, last != space && last != newline {
                    outUnits.append(space)
                    map.append(i)
                }
                i += 1
                continue
            }

            outUnits.append(unit)
            map.append(i)
            i += 1
        }

        // Trim trailing whitespace.
        while let last = outUnits.last, last == space || last == newline {
            outUnits.removeLast()
            map.removeLast()
        }

        let normalizedString = String(decoding: outUnits, as: UTF16.self)
        return NormalizedText(text: normalizedString, utf16Map: map)
    }

    /// Extracts ordered, speakable sentences from raw page text along with exact UTF-16 ranges
    /// pointing back into the original `PDFPage.string`.
    public static func extractSentences(from rawPageText: String, pageIndex: Int) -> [SpeechSentence] {
        let normalized = normalizePageText(rawPageText)
        guard !normalized.text.isEmpty else { return [] }

        let fullString = normalized.text
        let nsFull = fullString as NSString
        var sentences: [SpeechSentence] = []
        var sentenceCounter = 0

        // Split on paragraph newlines first so headings without punctuation remain separate sentences.
        var paragraphStart = fullString.startIndex
        while paragraphStart < fullString.endIndex {
            let paragraphEnd = fullString[paragraphStart...].firstIndex(of: "\n") ?? fullString.endIndex
            let paragraphRange = paragraphStart..<paragraphEnd
            let paragraphSlice = String(fullString[paragraphRange])

            let paragraphUTF16Start = paragraphRange.lowerBound.utf16Offset(in: fullString)

            if !paragraphSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let tokenizer = NLTokenizer(unit: .sentence)
                tokenizer.string = paragraphSlice

                var foundInParagraph = false
                tokenizer.enumerateTokens(in: paragraphSlice.startIndex..<paragraphSlice.endIndex) { tokenRange, _ in
                    foundInParagraph = true
                    appendSentence(
                        from: paragraphSlice,
                        tokenRange: tokenRange,
                        paragraphUTF16Start: paragraphUTF16Start,
                        nsFull: nsFull,
                        utf16Map: normalized.utf16Map,
                        pageIndex: pageIndex,
                        counter: &sentenceCounter,
                        into: &sentences
                    )
                    return true
                }

                if !foundInParagraph {
                    appendSentence(
                        from: paragraphSlice,
                        tokenRange: paragraphSlice.startIndex..<paragraphSlice.endIndex,
                        paragraphUTF16Start: paragraphUTF16Start,
                        nsFull: nsFull,
                        utf16Map: normalized.utf16Map,
                        pageIndex: pageIndex,
                        counter: &sentenceCounter,
                        into: &sentences
                    )
                }

                // Mark the final sentence in this paragraph so TTS inserts a natural breath pause.
                if let last = sentences.last, last.pageIndex == pageIndex {
                    sentences[sentences.count - 1] = SpeechSentence(
                        pageIndex: last.pageIndex,
                        sentenceIndexInPage: last.sentenceIndexInPage,
                        spokenText: last.spokenText,
                        pageUTF16Range: last.pageUTF16Range,
                        spokenToPageUTF16Map: last.spokenToPageUTF16Map,
                        isParagraphEnd: true
                    )
                }
            }

            if paragraphEnd < fullString.endIndex {
                paragraphStart = fullString.index(after: paragraphEnd)
            } else {
                break
            }
        }

        return sentences
    }

    public static func extractSentences(from page: PDFPage, pageIndex: Int) -> [SpeechSentence] {
        guard let rawText = page.string, !rawText.isEmpty else { return [] }
        return extractSentences(from: rawText, pageIndex: pageIndex)
    }

    /// Finds the sentence index in `sentences` containing `utf16Offset`, or the closest sentence
    /// at or after that offset so clicking/selecting anywhere on a page starts at the expected sentence.
    public static func sentenceIndex(in sentences: [SpeechSentence], forUTF16Offset utf16Offset: Int) -> Int? {
        guard !sentences.isEmpty else { return nil }
        let clampedOffset = max(0, utf16Offset)

        if let exactIndex = sentences.firstIndex(where: { sentence in
            let start = sentence.pageUTF16Range.location
            let end = NSMaxRange(sentence.pageUTF16Range)
            return clampedOffset >= start && clampedOffset < end
        }) {
            return exactIndex
        }

        if let nextIndex = sentences.firstIndex(where: { $0.pageUTF16Range.location >= clampedOffset }) {
            return nextIndex
        }

        return sentences.count - 1
    }

    public static func excerpt(from page: PDFPage, maxLength: Int = 110) -> String {
        guard let raw = page.string else { return "" }
        let normalized = normalizePageText(raw).text.replacingOccurrences(of: "\n", with: " ")
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        let index = trimmed.index(trimmed.startIndex, offsetBy: maxLength)
        return String(trimmed[..<index]).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func extractOutline(from document: PDFDocument) -> [OutlineItem] {
        PDFOutlineExtractor.extractOutlineWithFallback(from: document).items
    }

    public static func extractOutlineWithFallback(from document: PDFDocument) -> ExtractedOutline {
        PDFOutlineExtractor.extractOutlineWithFallback(from: document)
    }

    private static func appendSentence(
        from paragraph: String,
        tokenRange: Range<String.Index>,
        paragraphUTF16Start: Int,
        nsFull: NSString,
        utf16Map: [Int],
        pageIndex: Int,
        counter: inout Int,
        into results: inout [SpeechSentence]
    ) {
        let localStart = tokenRange.lowerBound.utf16Offset(in: paragraph)
        let localEnd = tokenRange.upperBound.utf16Offset(in: paragraph)
        var start = paragraphUTF16Start + localStart
        var end = paragraphUTF16Start + localEnd

        // Trim leading and trailing whitespace inside the sentence range.
        while start < end {
            let unit = nsFull.character(at: start)
            if unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D {
                start += 1
            } else {
                break
            }
        }
        while end > start {
            let unit = nsFull.character(at: end - 1)
            if unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D {
                end -= 1
            } else {
                break
            }
        }

        guard end > start, start < utf16Map.count, end <= utf16Map.count else { return }

        let spokenText = nsFull.substring(with: NSRange(location: start, length: end - start))
        guard spokenText.rangeOfCharacter(from: .alphanumerics) != nil else { return }

        let subMap = Array(utf16Map[start..<end])
        guard let firstPageOffset = subMap.first,
              let lastPageOffset = subMap.last,
              lastPageOffset >= firstPageOffset else {
            return
        }

        let pageRange = NSRange(location: firstPageOffset, length: (lastPageOffset - firstPageOffset) + 1)
        results.append(
            SpeechSentence(
                pageIndex: pageIndex,
                sentenceIndexInPage: counter,
                spokenText: spokenText,
                pageUTF16Range: pageRange,
                spokenToPageUTF16Map: subMap
            )
        )
        counter += 1
    }
}
