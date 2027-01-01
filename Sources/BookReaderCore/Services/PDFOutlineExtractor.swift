import Foundation
import PDFKit

#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
#elseif os(iOS)
import UIKit
private typealias PlatformFont = UIFont
#endif

public struct StyledTextLine: Sendable, Equatable {
    public let text: String
    public let pageIndex: Int
    public let lineIndex: Int
    public let totalLinesOnPage: Int
    public let fontSize: Double
    public let isBold: Bool

    public init(
        text: String,
        pageIndex: Int,
        lineIndex: Int,
        totalLinesOnPage: Int,
        fontSize: Double,
        isBold: Bool
    ) {
        self.text = text
        self.pageIndex = pageIndex
        self.lineIndex = lineIndex
        self.totalLinesOnPage = totalLinesOnPage
        self.fontSize = fontSize
        self.isBold = isBold
    }
}

public enum PDFOutlineExtractor {

    /// Extracts an embedded PDF outline if present; otherwise automatically derives a
    /// table of contents from printed TOC pages or by analyzing headings/sections across pages.
    public static func extractOutlineWithFallback(from document: PDFDocument) -> ExtractedOutline {
        let embedded = extractEmbeddedOutline(from: document)
        if !embedded.isEmpty {
            return ExtractedOutline(items: embedded, source: .embedded)
        }

        let pageLines = extractStyledLinesByPage(from: document)

        let tocItems = extractFromPrintedTOCPages(pageLines: pageLines, pageCount: document.pageCount)
        if tocItems.count >= 2 {
            return ExtractedOutline(items: tocItems, source: .tableOfContentsPage)
        }

        let detected = detectSections(from: pageLines)
        if !detected.isEmpty {
            return ExtractedOutline(items: detected, source: .detectedSections)
        }

        return .empty
    }

    /// Extracts only the embedded `PDFOutline` tree from a `PDFDocument`.
    public static func extractEmbeddedOutline(from document: PDFDocument) -> [OutlineItem] {
        guard let root = document.outlineRoot else { return [] }
        var items: [OutlineItem] = []

        func walk(_ node: PDFOutline, depth: Int, path: String) {
            for idx in 0..<node.numberOfChildren {
                guard let child = node.child(at: idx) else { continue }
                let itemPath = path.isEmpty ? "\(idx)" : "\(path).\(idx)"
                let destinationPage = child.destination?.page
                    ?? (child.action as? PDFActionGoTo)?.destination.page

                if let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !label.isEmpty,
                   let destinationPage {
                    let pageIndex = document.index(for: destinationPage)
                    if pageIndex != NSNotFound && pageIndex >= 0 && pageIndex < document.pageCount {
                        items.append(
                            OutlineItem(
                                id: "embedded-\(itemPath)",
                                title: label,
                                pageIndex: pageIndex,
                                depth: depth
                            )
                        )
                    }
                }
                if child.numberOfChildren > 0 {
                    walk(child, depth: depth + 1, path: itemPath)
                }
            }
        }

        walk(root, depth: 0, path: "")
        return items
    }

    // MARK: - Styled Line Extraction

    public static func extractStyledLinesByPage(from document: PDFDocument) -> [[StyledTextLine]] {
        guard document.pageCount > 0 else { return [] }
        var pages: [[StyledTextLine]] = []
        pages.reserveCapacity(document.pageCount)

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else {
                pages.append([])
                continue
            }
            pages.append(extractStyledLines(from: page, pageIndex: pageIndex))
        }
        return pages
    }

    private static func extractStyledLines(from page: PDFPage, pageIndex: Int) -> [StyledTextLine] {
        if let attr = page.attributedString, attr.length > 0 {
            let fullNSString = attr.string as NSString
            var rawLines: [(text: String, fontSize: Double, isBold: Bool)] = []
            var location = 0

            while location < fullNSString.length {
                let lineRange = fullNSString.lineRange(for: NSRange(location: location, length: 0))
                let rawLine = fullNSString.substring(with: lineRange)
                let cleaned = cleanLineText(rawLine)

                if !cleaned.isEmpty {
                    let style = dominantStyle(in: attr, range: lineRange)
                    rawLines.append((cleaned, style.fontSize, style.isBold))
                }

                let nextLocation = NSMaxRange(lineRange)
                if nextLocation <= location { break }
                location = nextLocation
            }

            if !rawLines.isEmpty {
                let total = rawLines.count
                return rawLines.enumerated().map { idx, item in
                    StyledTextLine(
                        text: item.text,
                        pageIndex: pageIndex,
                        lineIndex: idx,
                        totalLinesOnPage: total,
                        fontSize: item.fontSize,
                        isBold: item.isBold
                    )
                }
            }
        }

        guard let plain = page.string, !plain.isEmpty else { return [] }
        let cleanedLines = plain
            .components(separatedBy: .newlines)
            .map(cleanLineText)
            .filter { !$0.isEmpty }
        let total = cleanedLines.count
        return cleanedLines.enumerated().map { idx, text in
            StyledTextLine(
                text: text,
                pageIndex: pageIndex,
                lineIndex: idx,
                totalLinesOnPage: total,
                fontSize: 0,
                isBold: false
            )
        }
    }

    private static func dominantStyle(in attributed: NSAttributedString, range: NSRange) -> (fontSize: Double, isBold: Bool) {
        let text = attributed.string as NSString
        var sizeWeights: [Int: Int] = [:]
        var boldChars = 0
        var totalNonWhitespaceChars = 0

        attributed.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
            let snippet = text.substring(with: subRange)
            let nonWS = snippet.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            guard nonWS > 0 else { return }

            totalNonWhitespaceChars += nonWS
            if let font = value as? PlatformFont {
                // Bucket font size to half-point precision.
                let bucket = Int((Double(font.pointSize) * 2.0).rounded())
                sizeWeights[bucket, default: 0] += nonWS
                if isBoldFont(font) {
                    boldChars += nonWS
                }
            }
        }

        let dominantBucket = sizeWeights.max(by: { $0.value < $1.value })?.key ?? 0
        let dominantSize = Double(dominantBucket) / 2.0
        let isBold = totalNonWhitespaceChars > 0 && Double(boldChars) / Double(totalNonWhitespaceChars) >= 0.65
        return (dominantSize, isBold)
    }

    private static func isBoldFont(_ font: PlatformFont) -> Bool {
        #if os(macOS)
        if font.fontDescriptor.symbolicTraits.contains(.bold) {
            return true
        }
        #elseif os(iOS)
        if font.fontDescriptor.symbolicTraits.contains(.traitBold) {
            return true
        }
        #endif
        let lower = font.fontName.lowercased()
        return lower.contains("bold")
            || lower.contains("heavy")
            || lower.contains("black")
            || lower.contains("semibold")
            || lower.contains("demi")
    }

    // MARK: - Printed Table of Contents Extraction

    private struct RawTOCEntry {
        let title: String
        let printedPage: Int
        let depth: Int
    }

    public static func extractFromPrintedTOCPages(pageLines: [[StyledTextLine]], pageCount: Int) -> [OutlineItem] {
        guard pageCount > 0, !pageLines.isEmpty else { return [] }

        let scanLimit = min(pageLines.count, 20)
        var tocPageIndices = Set<Int>()
        var rawEntries: [RawTOCEntry] = []
        var activeTOCContinuation = false
        var tocPageRunCount = 0

        for pageIndex in 0..<scanLimit {
            let lines = pageLines[pageIndex]
            guard !lines.isEmpty else {
                if activeTOCContinuation { break }
                continue
            }

            let hasTOCHeading = lines.prefix(6).contains { isTOCHeadingLine($0.text) }
            let parsedStrict = lines.compactMap { parseTOCEntryLine($0.text, maxPage: pageCount, allowLooseSpacing: hasTOCHeading || activeTOCContinuation) }

            let isTOCPage: Bool
            if hasTOCHeading && parsedStrict.count >= 2 {
                isTOCPage = true
            } else if activeTOCContinuation && parsedStrict.count >= 2 && tocPageRunCount < 8 {
                isTOCPage = true
            } else if !activeTOCContinuation && parsedStrict.count >= 4 {
                isTOCPage = true
            } else if hasTOCHeading && parsedStrict.isEmpty && pageIndex + 1 < scanLimit {
                // Heading on one page, entries start on the very next page.
                tocPageIndices.insert(pageIndex)
                activeTOCContinuation = true
                continue
            } else {
                isTOCPage = false
            }

            if isTOCPage {
                tocPageIndices.insert(pageIndex)
                rawEntries.append(contentsOf: parsedStrict)
                activeTOCContinuation = true
                tocPageRunCount += 1
            } else if activeTOCContinuation {
                break
            }
        }

        guard rawEntries.count >= 2 else { return [] }

        // Calibrate printed page numbers to actual 0-based PDF page indices by locating titles in body pages.
        let calibratedOffset = calibrateTOCOffset(
            entries: rawEntries,
            pageLines: pageLines,
            tocPageIndices: tocPageIndices
        )

        let minDepth = rawEntries.map(\.depth).min() ?? 0
        var items: [OutlineItem] = []
        var seenKeys = Set<String>()

        for (index, entry) in rawEntries.enumerated() {
            let mappedPage = max(0, min(pageCount - 1, (entry.printedPage - 1) + calibratedOffset))
            let dedupKey = "\(mappedPage)|\(normalizeForMatching(entry.title))"
            guard seenKeys.insert(dedupKey).inserted else { continue }

            items.append(
                OutlineItem(
                    id: "toc-\(index)-\(mappedPage)",
                    title: entry.title,
                    pageIndex: mappedPage,
                    depth: max(0, min(entry.depth - minDepth, 3))
                )
            )
        }

        return items
    }

    private static func isTOCHeadingLine(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return normalized == "contents"
            || normalized == "table of contents"
            || normalized == "brief contents"
            || normalized == "detailed contents"
    }

    private static func parseTOCEntryLine(_ text: String, maxPage: Int, allowLooseSpacing: Bool) -> RawTOCEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 140 else { return nil }
        guard !isTOCHeadingLine(trimmed) else { return nil }

        // Match title followed by dot leaders/dashes/tabs/multiple spaces and a trailing Arabic page number.
        let pattern = allowLooseSpacing
            ? #"^(.+?)(?:\s*(?:\.\s*){2,}|\s*[–—_]{2,}\s*|\s{2,}|\t+|\s+)(\d{1,4})$"#
            : #"^(.+?)(?:\s*(?:\.\s*){2,}|\s*[–—_]{2,}\s*|\s{2,}|\t+)(\d{1,4})$"#

        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let titleRange = Range(match.range(at: 1), in: trimmed),
              let pageRange = Range(match.range(at: 2), in: trimmed),
              let pageNum = Int(trimmed[pageRange]) else {
            return nil
        }

        // Reject implausible page numbers or years like 2024 in copyright lines.
        let upperPageLimit = max(maxPage + 40, maxPage * 2)
        guard pageNum >= 1, pageNum <= upperPageLimit else { return nil }
        if pageNum >= 1900 && pageNum <= 2100 && maxPage < 1500 {
            return nil
        }

        var title = String(trimmed[titleRange])
            .trimmingCharacters(in: CharacterSet(charactersIn: " .·•–—-_\t"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Collapse stray internal dot leaders.
        title = title.replacingOccurrences(of: #"\s*(?:\.\s*){3,}$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard title.count >= 2,
              title.rangeOfCharacter(from: .letters) != nil else {
            return nil
        }

        // Skip lines that look like copyright/edition/date notices rather than TOC entries.
        let lowerTitle = title.lowercased()
        if lowerTitle.hasPrefix("copyright")
            || lowerTitle.hasPrefix("isbn")
            || lowerTitle.hasPrefix("page ")
            || lowerTitle.hasPrefix("published")
            || lowerTitle.hasPrefix("printed") {
            return nil
        }

        let depth = inferDepthFromTitlePattern(title)
        return RawTOCEntry(title: title, printedPage: pageNum, depth: depth)
    }

    private static func calibrateTOCOffset(
        entries: [RawTOCEntry],
        pageLines: [[StyledTextLine]],
        tocPageIndices: Set<Int>
    ) -> Int {
        var offsetVotes: [Int: Int] = [:]
        let sampleEntries = entries.prefix(10)

        for entry in sampleEntries {
            let fullKey = normalizeForMatching(entry.title)
            let strippedKey = normalizeForMatching(stripLeadingSectionPrefix(entry.title))
            let matchKey = strippedKey.count >= 4 ? strippedKey : fullKey
            guard matchKey.count >= 3 else { continue }

            let expectedZeroBased = entry.printedPage - 1
            let searchStart = max(0, expectedZeroBased - 20)
            let searchEnd = min(pageLines.count - 1, expectedZeroBased + 80)
            guard searchStart <= searchEnd else { continue }

            for candidatePage in searchStart...searchEnd {
                if tocPageIndices.contains(candidatePage) { continue }
                let topLines = pageLines[candidatePage].prefix(12)
                let matched = topLines.contains { line in
                    let normLine = normalizeForMatching(line.text)
                    guard !normLine.isEmpty else { return false }
                    return normLine == fullKey
                        || normLine == matchKey
                        || (fullKey.count >= 6 && normLine.contains(fullKey))
                        || (matchKey.count >= 6 && normLine.hasPrefix(matchKey))
                }
                if matched {
                    let offset = candidatePage - expectedZeroBased
                    offsetVotes[offset, default: 0] += 1
                    break
                }
            }
        }

        guard !offsetVotes.isEmpty else { return 0 }
        let sorted = offsetVotes.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            // Prefer non-negative offsets (front matter shifts) and smaller magnitudes on ties.
            let lhsNonNeg = lhs.key >= 0
            let rhsNonNeg = rhs.key >= 0
            if lhsNonNeg != rhsNonNeg { return lhsNonNeg }
            return abs(lhs.key) < abs(rhs.key)
        }
        return sorted.first?.key ?? 0
    }

    // MARK: - Typography & Structural Section Detection

    private struct CandidateHeading {
        let text: String
        let pageIndex: Int
        let lineIndex: Int
        let fontSize: Double
        let isBold: Bool
        let explicitTier: Int?
        let isSecondaryOnly: Bool
    }

    public static func detectSections(from pageLines: [[StyledTextLine]]) -> [OutlineItem] {
        guard !pageLines.isEmpty else { return [] }

        let bodyFontSize = computeMedianBodyFontSize(from: pageLines)
        let runningChrome = detectRunningHeadersAndFooters(from: pageLines)

        var primaryCandidates: [CandidateHeading] = []
        var secondaryCandidates: [CandidateHeading] = []

        for (pageIndex, lines) in pageLines.enumerated() {
            guard !lines.isEmpty else { continue }
            var lineIdx = 0

            while lineIdx < lines.count {
                let line = lines[lineIdx]

                if isRunningHeaderOrFooter(line, runningChrome: runningChrome) {
                    lineIdx += 1
                    continue
                }

                if let evaluated = evaluateHeadingLine(
                    line,
                    bodyFontSize: bodyFontSize
                ) {
                    var combinedText = evaluated.text
                    var consumedNext = false

                    // Merge standalone chapter/part labels (e.g. "CHAPTER 1" + next line "The Beginning").
                    if isStandaloneUnitPrefix(combinedText), lineIdx + 1 < lines.count {
                        let nextLine = lines[lineIdx + 1]
                        if !isRunningHeaderOrFooter(nextLine, runningChrome: runningChrome),
                           isValidSubtitleLine(nextLine.text, fontSize: nextLine.fontSize, bodyFontSize: bodyFontSize) {
                            combinedText = "\(combinedText): \(nextLine.text)"
                            consumedNext = true
                        }
                    }

                    let candidate = CandidateHeading(
                        text: combinedText,
                        pageIndex: pageIndex,
                        lineIndex: line.lineIndex,
                        fontSize: evaluated.fontSize,
                        isBold: evaluated.isBold,
                        explicitTier: evaluated.explicitTier,
                        isSecondaryOnly: evaluated.isSecondaryOnly
                    )

                    if candidate.isSecondaryOnly {
                        secondaryCandidates.append(candidate)
                    } else {
                        primaryCandidates.append(candidate)
                    }

                    lineIdx += consumedNext ? 2 : 1
                } else {
                    lineIdx += 1
                }
            }
        }

        // Use secondary same-size bold headings only when primary detection found very few sections.
        let useSecondary = primaryCandidates.count < max(2, pageLines.count / 15)
            && !secondaryCandidates.isEmpty
            && secondaryCandidates.count <= max(50, pageLines.count * 2)

        var chosen = primaryCandidates
        if useSecondary {
            chosen.append(contentsOf: secondaryCandidates)
            chosen.sort {
                if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
                return $0.lineIndex < $1.lineIndex
            }
        }

        guard !chosen.isEmpty else { return [] }

        // Merge wrapped multi-line headings of identical typography on the same page.
        let merged = mergeWrappedHeadings(chosen)

        // Compute clean hierarchical depths (0..3) using font size tiers and structural cues.
        let items = buildOutlineItems(from: merged, bodyFontSize: bodyFontSize)
        return items
    }

    private static func computeMedianBodyFontSize(from pageLines: [[StyledTextLine]]) -> Double {
        var weightsByBucket: [Int: Int] = [:]
        var totalWeight = 0

        for lines in pageLines {
            for line in lines where line.fontSize > 0 {
                let weight = line.text.count
                guard weight > 0 else { continue }
                let bucket = Int((line.fontSize * 2.0).rounded())
                weightsByBucket[bucket, default: 0] += weight
                totalWeight += weight
            }
        }

        guard totalWeight > 0 else { return 0 }
        let sortedBuckets = weightsByBucket.sorted { $0.key < $1.key }
        let midpoint = totalWeight / 2
        var cumulative = 0

        for (bucket, weight) in sortedBuckets {
            cumulative += weight
            if cumulative >= midpoint {
                return Double(bucket) / 2.0
            }
        }
        return Double(sortedBuckets.last?.key ?? 0) / 2.0
    }

    private static func detectRunningHeadersAndFooters(from pageLines: [[StyledTextLine]]) -> Set<String> {
        let pageCount = pageLines.count
        guard pageCount >= 4 else { return [] }

        var pageOccurrences: [String: Set<Int>] = [:]
        for (pageIndex, lines) in pageLines.enumerated() {
            guard !lines.isEmpty else { continue }
            var edgeLines: [StyledTextLine] = []
            edgeLines.append(contentsOf: lines.prefix(2))
            if lines.count > 2 {
                edgeLines.append(contentsOf: lines.suffix(2))
            }

            for line in edgeLines {
                let key = normalizeHeaderFooterKey(line.text)
                guard key.count >= 2 else { continue }
                pageOccurrences[key, default: []].insert(pageIndex)
            }
        }

        let threshold = max(3, pageCount / 5)
        return Set(pageOccurrences.filter { $0.value.count >= threshold }.map(\.key))
    }

    private static func isRunningHeaderOrFooter(_ line: StyledTextLine, runningChrome: Set<String>) -> Bool {
        guard !runningChrome.isEmpty else { return false }
        let inEdgeZone = line.lineIndex < 2 || line.lineIndex >= max(0, line.totalLinesOnPage - 2)
        guard inEdgeZone else { return false }
        let key = normalizeHeaderFooterKey(line.text)
        return runningChrome.contains(key)
    }

    private static func evaluateHeadingLine(
        _ line: StyledTextLine,
        bodyFontSize: Double
    ) -> CandidateHeading? {
        let text = line.text
        guard text.count >= 2, text.count <= 115 else { return nil }
        guard text.rangeOfCharacter(from: .letters) != nil else { return nil }
        guard !isPageNumberOrNoise(text) else { return nil }

        let wordCount = text.split(whereSeparator: { $0.isWhitespace }).count
        guard wordCount <= 16 else { return nil }

        let hasFontMetrics = bodyFontSize > 0 && line.fontSize > 0
        let sizeRatio = hasFontMetrics ? (line.fontSize / bodyFontSize) : 1.0
        let endsWithDisqualifyingPunctuation = text.hasSuffix(",") || text.hasSuffix(";")
        let endsWithPeriod = text.hasSuffix(".")

        let explicitTier = matchExplicitHeadingTier(text, isStyledAsHeading: (sizeRatio >= 1.08 || line.isBold || line.lineIndex <= 2))
        if let explicitTier {
            // Avoid matching body prose sentences that merely start with "Chapter 1 discusses..."
            if endsWithPeriod && wordCount > 10 && sizeRatio < 1.12 && !line.isBold {
                return nil
            }
            if endsWithDisqualifyingPunctuation {
                return nil
            }
            return CandidateHeading(
                text: text,
                pageIndex: line.pageIndex,
                lineIndex: line.lineIndex,
                fontSize: line.fontSize,
                isBold: line.isBold,
                explicitTier: explicitTier,
                isSecondaryOnly: false
            )
        }

        guard hasFontMetrics, !endsWithDisqualifyingPunctuation else { return nil }

        // Clearly larger font than body text.
        if sizeRatio >= 1.20 && wordCount <= 14 && text.count <= 100 {
            if endsWithPeriod && wordCount > 8 { return nil }
            return CandidateHeading(
                text: text,
                pageIndex: line.pageIndex,
                lineIndex: line.lineIndex,
                fontSize: line.fontSize,
                isBold: line.isBold,
                explicitTier: nil,
                isSecondaryOnly: false
            )
        }

        // Moderately larger + bold.
        if sizeRatio >= 1.08 && line.isBold && wordCount <= 12 && text.count <= 90 && !endsWithPeriod {
            return CandidateHeading(
                text: text,
                pageIndex: line.pageIndex,
                lineIndex: line.lineIndex,
                fontSize: line.fontSize,
                isBold: line.isBold,
                explicitTier: nil,
                isSecondaryOnly: false
            )
        }

        // Same-size bold standalone heading (secondary fallback pool).
        if line.isBold && sizeRatio >= 0.96 && wordCount <= 10 && text.count <= 75
            && !endsWithPeriod && !text.hasSuffix("?") && !text.hasSuffix("!") && !text.hasSuffix(":") {
            return CandidateHeading(
                text: text,
                pageIndex: line.pageIndex,
                lineIndex: line.lineIndex,
                fontSize: line.fontSize,
                isBold: line.isBold,
                explicitTier: nil,
                isSecondaryOnly: true
            )
        }

        return nil
    }

    private static func matchExplicitHeadingTier(_ text: String, isStyledAsHeading: Bool) -> Int? {
        let lower = text.lowercased()

        // Tier 0: Part / Book / Volume
        if matchesRegex(lower, pattern: #"^(part|book|volume)\s+([0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten)\b"#) {
            return 0
        }

        // Tier 1: Chapter / Unit / Module / Lesson / Appendix / Section
        if matchesRegex(lower, pattern: #"^(chapter|unit|module|lesson|appendix)\s+([0-9]+|[a-z]|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"#) {
            return 1
        }

        if matchesRegex(lower, pattern: #"^section\s+([0-9]+(\.[0-9]+)*|[ivxlcdm]+)\b"#) {
            return 1
        }

        // Tier 1: Standard standalone book sections
        if matchesRegex(lower, pattern: #"^(prologue|epilogue|preface|foreword|introduction|conclusion|afterword|acknowledgm?ents?|bibliography|references|glossary|index|abstract|executive\s+summary)$"#) {
            return 1
        }

        // Multi-level decimal numbered headings: 1.2.3 Title / 1.2 Title
        if matchesRegex(text, pattern: #"^\d{1,2}\.\d{1,2}\.\d{1,2}\.?\s+[A-Za-z]"#) {
            return 3
        }
        if matchesRegex(text, pattern: #"^\d{1,2}\.\d{1,2}\.?\s+[A-Za-z]"#) {
            return 2
        }

        // Single-level numbered heading: "1. Introduction" (requires heading style or concise title to avoid numbered list items)
        if isStyledAsHeading && matchesRegex(text, pattern: #"^\d{1,2}\.\s+[A-Z][^\n]{1,80}$"#) {
            let wordCount = text.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount <= 9 && !text.hasSuffix(".") {
                return 1
            }
        }

        return nil
    }

    private static func isStandaloneUnitPrefix(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: CharacterSet(charactersIn: " :.-–—")).lowercased()
        return matchesRegex(
            lower,
            pattern: #"^(part|book|volume|chapter|unit|module|lesson|section|appendix)\s+([0-9]+|[a-z]|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)$"#
        )
    }

    private static func isValidSubtitleLine(_ text: String, fontSize: Double, bodyFontSize: Double) -> Bool {
        guard text.count >= 2, text.count <= 90 else { return false }
        guard text.rangeOfCharacter(from: .letters) != nil else { return false }
        guard !isPageNumberOrNoise(text) else { return false }
        let wordCount = text.split(whereSeparator: { $0.isWhitespace }).count
        guard wordCount <= 12 else { return false }
        if text.hasSuffix(",") || text.hasSuffix(";") { return false }
        if text.hasSuffix(".") && wordCount > 6 && (bodyFontSize == 0 || fontSize <= bodyFontSize * 1.1) {
            return false
        }
        return true
    }

    private static func mergeWrappedHeadings(_ candidates: [CandidateHeading]) -> [CandidateHeading] {
        var result: [CandidateHeading] = []

        for candidate in candidates {
            if let last = result.last,
               last.pageIndex == candidate.pageIndex,
               candidate.lineIndex == last.lineIndex + 1,
               candidate.explicitTier == nil,
               abs(candidate.fontSize - last.fontSize) <= 0.6,
               candidate.isBold == last.isBold,
               !last.text.hasSuffix("."),
               !last.text.hasSuffix(":"),
               last.text.count + candidate.text.count + 1 <= 110 {
                let merged = CandidateHeading(
                    text: "\(last.text) \(candidate.text)",
                    pageIndex: last.pageIndex,
                    lineIndex: candidate.lineIndex,
                    fontSize: last.fontSize,
                    isBold: last.isBold,
                    explicitTier: last.explicitTier,
                    isSecondaryOnly: last.isSecondaryOnly && candidate.isSecondaryOnly
                )
                result[result.count - 1] = merged
            } else {
                result.append(candidate)
            }
        }
        return result
    }

    private static func buildOutlineItems(from candidates: [CandidateHeading], bodyFontSize: Double) -> [OutlineItem] {
        // Cluster font sizes (rounded to nearest integer point) for typography-driven hierarchy.
        let distinctSizes = Array(
            Set(candidates.compactMap { $0.fontSize > 0 ? Int($0.fontSize.rounded()) : nil })
        ).sorted(by: >)

        let rawDepths: [Int] = candidates.map { candidate in
            if let explicit = candidate.explicitTier {
                return explicit
            }
            if candidate.fontSize > 0, let tierIdx = distinctSizes.firstIndex(of: Int(candidate.fontSize.rounded())) {
                return min(tierIdx, 2)
            }
            return 1
        }

        let minDepth = rawDepths.min() ?? 0
        var items: [OutlineItem] = []
        var seenOnPage = Set<String>()

        for (index, candidate) in candidates.enumerated() {
            let dedupKey = "\(candidate.pageIndex)|\(normalizeForMatching(candidate.text))"
            guard seenOnPage.insert(dedupKey).inserted else { continue }

            let depth = max(0, min(rawDepths[index] - minDepth, 3))
            items.append(
                OutlineItem(
                    id: "detected-\(index)-\(candidate.pageIndex)",
                    title: candidate.text,
                    pageIndex: candidate.pageIndex,
                    depth: depth
                )
            )
        }

        return items
    }

    // MARK: - Helpers

    private static func cleanLineText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeHeaderFooterKey(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: #"\d+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\s]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeForMatching(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripLeadingSectionPrefix(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"^(?:(?:part|book|chapter|unit|module|lesson|section|appendix)\s+(?:\d+|[a-z]|[ivxlcdm]+)\s*[:.\-–—]?\s*|\d+(?:\.\d+)*\.?\s+)"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    private static func inferDepthFromTitlePattern(_ title: String) -> Int {
        let lower = title.lowercased()
        if matchesRegex(lower, pattern: #"^(part|book|volume)\s+"#) { return 0 }
        if matchesRegex(title, pattern: #"^\d+\.\d+\.\d+"#) { return 3 }
        if matchesRegex(title, pattern: #"^\d+\.\d+"#) { return 2 }
        return 1
    }

    private static func isPageNumberOrNoise(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return true
        }
        if matchesRegex(lower, pattern: #"^(page|p\.?|pg\.?)\s*\d+(\s*(of|/)\s*\d+)?$"#) {
            return true
        }
        if matchesRegex(text, pattern: #"^[\-\–—\s]*\d+[\-\–—\s]*$"#) {
            return true
        }
        return false
    }

    private static func matchesRegex(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
