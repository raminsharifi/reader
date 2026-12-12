import Foundation
import ReaderCore

/// Exact UTF-16 range mapping one ``SpeechChunk`` inside a rendered ``DocumentSection``.
public struct SentenceTextRange: Hashable, Sendable, Identifiable {
    public let chunkIndex: Int
    public let paragraphIndex: Int
    public let utf16Range: NSRange
    public let isOCR: Bool

    public var id: Int { chunkIndex }

    public var utf16Start: Int {
        utf16Range.location
    }

    public var utf16End: Int {
        utf16Range.location + utf16Range.length
    }

    public init(
        chunkIndex: Int,
        paragraphIndex: Int,
        utf16Range: NSRange,
        isOCR: Bool = false
    ) {
        self.chunkIndex = chunkIndex
        self.paragraphIndex = paragraphIndex
        self.utf16Range = utf16Range
        self.isOCR = isOCR
    }
}

/// Placeholder classification when a section contains no paragraphs.
public enum ReaderPlaceholderKind: Hashable, Sendable {
    case needsOCR
    case empty
}

/// Semantic role for a styled UTF-16 run inside a ``PreparedSectionLayout``.
public enum StyledTextRunKind: Hashable, Sendable {
    case paragraphText
    case headingText(level: Int)
    case quoteText
    case listItemText
    case captionText
    case ocrText
    case quoteMarker
    case listMarker
    case ocrTag
    case placeholder(ReaderPlaceholderKind)
}

/// Immutable styled UTF-16 text span produced off the main actor.
public struct StyledTextRun: Hashable, Sendable {
    public let utf16Range: NSRange
    public let kind: StyledTextRunKind
    public let paragraphIndex: Int

    public init(utf16Range: NSRange, kind: StyledTextRunKind, paragraphIndex: Int) {
        self.utf16Range = utf16Range
        self.kind = kind
        self.paragraphIndex = paragraphIndex
    }
}

/// Prepared paragraph block metadata with exact UTF-16 boundaries.
public struct PreparedParagraph: Hashable, Sendable, Identifiable {
    public let index: Int
    public let kind: ParagraphKind
    public let headingLevel: Int?
    public let utf16Range: NSRange
    public let chunkIndices: [Int]
    public let isOCR: Bool

    public var id: Int { index }

    public init(
        index: Int,
        kind: ParagraphKind,
        headingLevel: Int?,
        utf16Range: NSRange,
        chunkIndices: [Int],
        isOCR: Bool
    ) {
        self.index = index
        self.kind = kind
        self.headingLevel = headingLevel
        self.utf16Range = utf16Range
        self.chunkIndices = chunkIndices
        self.isOCR = isOCR
    }
}

/// Pure, thread-safe, `Sendable` layout snapshot of a ``DocumentSection`` with exact UTF-16 sentence mapping.
///
/// Built off the main actor via ``ReaderTextLayoutBuilder`` so text assembly, compact paragraph
/// reconstruction, and UTF-16 offset indexing never block UI responsiveness.
public struct PreparedSectionLayout: Hashable, Sendable {
    public let sourceDocumentID: DocumentID?
    public let sourceSection: DocumentSection?
    public let sectionIndex: Int
    public let sectionTitle: String
    public let plainText: String
    public let utf16Length: Int
    public let paragraphs: [PreparedParagraph]
    public let runs: [StyledTextRun]
    public let sentenceRanges: [SentenceTextRange]
    public let placeholderKind: ReaderPlaceholderKind?
    public let hasOCRContent: Bool

    private let chunkLookup: [Int: Int]
    private let hasTrustedBuilderProvenance: Bool

    public init(
        sourceDocumentID: DocumentID? = nil,
        sourceSection: DocumentSection? = nil,
        sectionIndex: Int,
        sectionTitle: String,
        plainText: String,
        paragraphs: [PreparedParagraph],
        runs: [StyledTextRun],
        sentenceRanges: [SentenceTextRange],
        placeholderKind: ReaderPlaceholderKind?,
        hasOCRContent: Bool
    ) {
        var lookup: [Int: Int] = [:]
        lookup.reserveCapacity(sentenceRanges.count)
        for (offset, entry) in sentenceRanges.enumerated() where lookup[entry.chunkIndex] == nil {
            lookup[entry.chunkIndex] = offset
        }
        self.init(
            sourceDocumentID: sourceDocumentID,
            sourceSection: sourceSection,
            sectionIndex: sectionIndex,
            sectionTitle: sectionTitle,
            plainText: plainText,
            utf16Length: plainText.utf16.count,
            paragraphs: paragraphs,
            runs: runs,
            sentenceRanges: sentenceRanges,
            placeholderKind: placeholderKind,
            hasOCRContent: hasOCRContent,
            chunkLookup: lookup,
            hasTrustedBuilderProvenance: false
        )
    }

    internal init(
        trustedSourceDocumentID: DocumentID?,
        trustedSourceSection: DocumentSection,
        sectionIndex: Int,
        sectionTitle: String,
        plainText: String,
        utf16Length: Int,
        paragraphs: [PreparedParagraph],
        runs: [StyledTextRun],
        sentenceRanges: [SentenceTextRange],
        placeholderKind: ReaderPlaceholderKind?,
        hasOCRContent: Bool,
        chunkLookup: [Int: Int]
    ) {
        self.init(
            sourceDocumentID: trustedSourceDocumentID,
            sourceSection: trustedSourceSection,
            sectionIndex: sectionIndex,
            sectionTitle: sectionTitle,
            plainText: plainText,
            utf16Length: utf16Length,
            paragraphs: paragraphs,
            runs: runs,
            sentenceRanges: sentenceRanges,
            placeholderKind: placeholderKind,
            hasOCRContent: hasOCRContent,
            chunkLookup: chunkLookup,
            hasTrustedBuilderProvenance: true
        )
    }

    private init(
        sourceDocumentID: DocumentID?,
        sourceSection: DocumentSection?,
        sectionIndex: Int,
        sectionTitle: String,
        plainText: String,
        utf16Length: Int,
        paragraphs: [PreparedParagraph],
        runs: [StyledTextRun],
        sentenceRanges: [SentenceTextRange],
        placeholderKind: ReaderPlaceholderKind?,
        hasOCRContent: Bool,
        chunkLookup: [Int: Int],
        hasTrustedBuilderProvenance: Bool
    ) {
        self.sourceDocumentID = sourceDocumentID
        self.sourceSection = sourceSection
        self.sectionIndex = sectionIndex
        self.sectionTitle = sectionTitle
        self.plainText = plainText
        self.utf16Length = utf16Length
        self.paragraphs = paragraphs
        self.runs = runs
        self.sentenceRanges = sentenceRanges
        self.placeholderKind = placeholderKind
        self.hasOCRContent = hasOCRContent
        self.chunkLookup = chunkLookup
        self.hasTrustedBuilderProvenance = hasTrustedBuilderProvenance
    }

    public var isEmptyPlaceholder: Bool {
        placeholderKind != nil
    }

    /// Validates whether this layout was prepared for `key` (matching document identity when bound
    /// and matching the exact section structure and contents).
    ///
    /// Layouts built by ``ReaderTextLayoutBuilder`` carry internal trusted provenance and validate
    /// directly against `sourceSection` without rebuilding. Manually constructed layouts cannot
    /// spoof trusted provenance and are validated completely against every paragraph, unchunked
    /// literal text, marker, styled run, sentence range, and placeholder message.
    public func matches(_ key: ReaderSectionRenderKey) -> Bool {
        if let sourceDocumentID, sourceDocumentID != key.documentID {
            return false
        }
        if hasTrustedBuilderProvenance {
            return sourceSection == key.section
        }
        if let sourceSection, sourceSection != key.section {
            return false
        }
        return matchesStructurally(key.section)
    }

    private func matchesStructurally(_ section: DocumentSection) -> Bool {
        guard sectionIndex == section.index, sectionTitle == section.title else {
            return false
        }
        if section.paragraphs.isEmpty {
            let expectedPlaceholder: ReaderPlaceholderKind = section.needsOCR ? .needsOCR : .empty
            let expectedMessage = section.needsOCR
                ? ReaderTextLayoutBuilder.ocrPlaceholderMessage
                : ReaderTextLayoutBuilder.emptySectionMessage
            let expectedRange = NSRange(location: 0, length: expectedMessage.utf16.count)
            let expectedParagraph = PreparedParagraph(
                index: 0,
                kind: .paragraph,
                headingLevel: nil,
                utf16Range: expectedRange,
                chunkIndices: [],
                isOCR: false
            )
            let expectedRun = StyledTextRun(
                utf16Range: expectedRange,
                kind: .placeholder(expectedPlaceholder),
                paragraphIndex: 0
            )
            return placeholderKind == expectedPlaceholder
                && plainText == expectedMessage
                && utf16Length == expectedRange.length
                && paragraphs == [expectedParagraph]
                && runs == [expectedRun]
                && sentenceRanges.isEmpty
                && hasOCRContent == section.ocrApplied
        }
        guard placeholderKind == nil, paragraphs.count == section.paragraphs.count else {
            return false
        }

        let utf16 = plainText.utf16
        var cursor = utf16.startIndex
        var utf16Offset = 0
        var runIndex = 0
        var sentenceIndex = 0
        var expectedHasOCR = section.ocrApplied

        func consume(_ expected: String) -> NSRange? {
            let expectedUTF16 = expected.utf16
            let count = expectedUTF16.count
            guard utf16Offset + count <= utf16Length else {
                return nil
            }
            var plainIndex = cursor
            var pieceIndex = expectedUTF16.startIndex
            while pieceIndex != expectedUTF16.endIndex {
                if utf16[plainIndex] != expectedUTF16[pieceIndex] {
                    return nil
                }
                plainIndex = utf16.index(after: plainIndex)
                pieceIndex = expectedUTF16.index(after: pieceIndex)
            }
            let range = NSRange(location: utf16Offset, length: count)
            cursor = plainIndex
            utf16Offset += count
            return range
        }

        func consumeRun(utf16Range: NSRange, kind: StyledTextRunKind, paragraphIndex: Int) -> Bool {
            guard runIndex < runs.count else {
                return false
            }
            let expectedRun = StyledTextRun(
                utf16Range: utf16Range,
                kind: kind,
                paragraphIndex: paragraphIndex
            )
            guard runs[runIndex] == expectedRun else {
                return false
            }
            runIndex += 1
            return true
        }

        func consumeLeadingMarkerIfNeeded(for kind: ParagraphKind, paragraphIndex: Int) -> Bool {
            switch kind {
            case .quote:
                guard let markerRange = consume(ReaderTextLayoutBuilder.quoteMarker) else {
                    return false
                }
                return consumeRun(
                    utf16Range: markerRange,
                    kind: .quoteMarker,
                    paragraphIndex: paragraphIndex
                )
            case .listItem:
                guard let markerRange = consume(ReaderTextLayoutBuilder.listItemMarker) else {
                    return false
                }
                return consumeRun(
                    utf16Range: markerRange,
                    kind: .listMarker,
                    paragraphIndex: paragraphIndex
                )
            case .ocr:
                guard let tagRange = consume(ReaderTextLayoutBuilder.ocrTagMarker) else {
                    return false
                }
                return consumeRun(
                    utf16Range: tagRange,
                    kind: .ocrTag,
                    paragraphIndex: paragraphIndex
                )
            case .heading, .paragraph, .caption:
                return true
            }
        }

        for (paragraphOffset, block) in section.paragraphs.enumerated() {
            if paragraphOffset > 0 {
                guard consume("\n") != nil else {
                    return false
                }
            }

            let paragraphStart = utf16Offset
            let preparedParagraph = paragraphs[paragraphOffset]
            let validIndices = block.chunkIndices.filter { section.chunks.indices.contains($0) }
            let textRunKind = ReaderTextLayoutBuilder.textRunKind(for: block)

            if validIndices.isEmpty {
                let literal = block.unchunkedText
                let paragraphIsOCR = block.kind == .ocr
                if paragraphIsOCR {
                    expectedHasOCR = true
                }
                if !literal.isEmpty {
                    guard consumeLeadingMarkerIfNeeded(for: block.kind, paragraphIndex: block.index),
                          let textRange = consume(literal),
                          consumeRun(utf16Range: textRange, kind: textRunKind, paragraphIndex: block.index) else {
                        return false
                    }
                }
                let expectedParagraph = PreparedParagraph(
                    index: block.index,
                    kind: block.kind,
                    headingLevel: block.effectiveHeadingLevel,
                    utf16Range: NSRange(location: paragraphStart, length: utf16Offset - paragraphStart),
                    chunkIndices: [],
                    isOCR: paragraphIsOCR
                )
                guard preparedParagraph == expectedParagraph else {
                    return false
                }
                continue
            }

            guard consumeLeadingMarkerIfNeeded(for: block.kind, paragraphIndex: block.index) else {
                return false
            }

            let contentStart = utf16Offset
            var paragraphHasOCR = block.kind == .ocr
            var emittedCount = 0

            for chunkIndex in validIndices {
                if emittedCount > 0 {
                    guard consume(" ") != nil else {
                        return false
                    }
                }
                emittedCount += 1

                let chunk = section.chunks[chunkIndex]
                let chunkIsOCR = chunk.isOCR || block.kind == .ocr
                if chunkIsOCR {
                    paragraphHasOCR = true
                    expectedHasOCR = true
                }

                guard let chunkRange = consume(chunk.text),
                      sentenceIndex < sentenceRanges.count else {
                    return false
                }
                let expectedSentenceRange = SentenceTextRange(
                    chunkIndex: chunkIndex,
                    paragraphIndex: block.index,
                    utf16Range: chunkRange,
                    isOCR: chunkIsOCR
                )
                guard sentenceRanges[sentenceIndex] == expectedSentenceRange else {
                    return false
                }
                sentenceIndex += 1
            }

            let contentLength = utf16Offset - contentStart
            if contentLength > 0 {
                guard consumeRun(
                    utf16Range: NSRange(location: contentStart, length: contentLength),
                    kind: textRunKind,
                    paragraphIndex: block.index
                ) else {
                    return false
                }
            }

            let expectedParagraph = PreparedParagraph(
                index: block.index,
                kind: block.kind,
                headingLevel: block.effectiveHeadingLevel,
                utf16Range: NSRange(location: paragraphStart, length: utf16Offset - paragraphStart),
                chunkIndices: validIndices,
                isOCR: paragraphHasOCR
            )
            guard preparedParagraph == expectedParagraph else {
                return false
            }
        }

        return utf16Offset == utf16Length
            && cursor == utf16.endIndex
            && runIndex == runs.count
            && sentenceIndex == sentenceRanges.count
            && hasOCRContent == expectedHasOCR
    }

    /// O(1) lookup of the exact UTF-16 ``SentenceTextRange`` for `chunkIndex`,
    /// including sections with skipped or reordered chunks.
    public func range(forChunkIndex chunkIndex: Int) -> SentenceTextRange? {
        guard chunkIndex >= 0 else { return nil }
        if chunkIndex < sentenceRanges.count, sentenceRanges[chunkIndex].chunkIndex == chunkIndex {
            return sentenceRanges[chunkIndex]
        }
        guard let position = chunkLookup[chunkIndex] else {
            return nil
        }
        return sentenceRanges[position]
    }

    /// O(log N) binary search mapping a UTF-16 character offset to its containing ``SentenceTextRange``.
    ///
    /// - Parameters:
    ///   - offset: Zero-based UTF-16 code unit offset in ``plainText``.
    ///   - includeTrailingBoundary: When `true`, an insertion point directly at `utf16End`
    ///     resolves to that sentence (used for keyboard caret activation). Pointer hit testing
    ///     passes `false` so inter-sentence spaces and margins do not falsely activate a chunk.
    public func sentenceRange(
        atUTF16Offset offset: Int,
        includeTrailingBoundary: Bool = false
    ) -> SentenceTextRange? {
        guard !sentenceRanges.isEmpty, offset >= 0, offset <= utf16Length else {
            return nil
        }

        // Upper-bound binary search: first index with `utf16Start > offset`.
        var low = 0
        var high = sentenceRanges.count
        while low < high {
            let mid = low + (high - low) / 2
            if sentenceRanges[mid].utf16Start <= offset {
                low = mid + 1
            } else {
                high = mid
            }
        }

        guard low > 0 else {
            return nil
        }
        let candidate = sentenceRanges[low - 1]
        if candidate.utf16Range.length == 0 {
            return offset == candidate.utf16Start ? candidate : nil
        }
        if includeTrailingBoundary {
            return offset >= candidate.utf16Start && offset <= candidate.utf16End ? candidate : nil
        }
        return offset >= candidate.utf16Start && offset < candidate.utf16End ? candidate : nil
    }

    /// Resolves the chunk index covering `offset`, or `nil` if the offset lies outside any spoken sentence.
    public func chunkIndex(
        atUTF16Offset offset: Int,
        includeTrailingBoundary: Bool = false
    ) -> Int? {
        sentenceRange(atUTF16Offset: offset, includeTrailingBoundary: includeTrailingBoundary)?.chunkIndex
    }

    /// Extracts the exact UTF-16 substring for `range` from ``plainText``.
    public func text(for range: SentenceTextRange) -> String {
        let nsText = plainText as NSString
        guard range.utf16Range.location >= 0,
              range.utf16End <= nsText.length else {
            return ""
        }
        return nsText.substring(with: range.utf16Range)
    }
}
