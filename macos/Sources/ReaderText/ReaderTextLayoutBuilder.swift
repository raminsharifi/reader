import Foundation
import ReaderCore

/// Pure, `Sendable` section layout builder that reconstructs compact paragraphs,
/// applies semantic markers, and records exact UTF-16 sentence ranges without string searching.
public enum ReaderTextLayoutBuilder: Sendable {
    public static let ocrPlaceholderMessage = "Use offline OCR to read text from this scan or figure."
    public static let emptySectionMessage = "No readable text in this section."
    public static let quoteMarker = "▎ "
    public static let listItemMarker = "•  "
    public static let ocrTagMarker = "[OCR] "

    internal enum CancellationCheckpointPhase: Hashable, Sendable {
        case capacityCount
        case assembly
        case chunkLookup
    }

    private static let cancellationCheckStride = 16

    /// Builds a ``PreparedSectionLayout`` synchronously on the caller's execution context.
    public static func build(
        section: DocumentSection,
        documentID: DocumentID? = nil
    ) -> PreparedSectionLayout {
        do {
            return try buildLayout(
                section: section,
                documentID: documentID,
                checkCancellation: false,
                onCancellationCheckpoint: nil
            )
        } catch {
            // `checkCancellation: false` never throws; this branch is unreachable.
            preconditionFailure("Unexpected error during synchronous layout build: \(error)")
        }
    }

    /// Builds a ``PreparedSectionLayout`` synchronously for `key`, binding both document identity and section.
    public static func build(for key: ReaderSectionRenderKey) -> PreparedSectionLayout {
        build(section: key.section, documentID: key.documentID)
    }

    /// Builds a ``PreparedSectionLayout`` off the main actor so large chapters or pages
    /// reconstruct compact paragraphs and UTF-16 ranges without blocking UI rendering.
    ///
    /// Propagates structured task cancellation to the off-main worker and checks cancellation
    /// periodically during capacity estimation, paragraph/chunk assembly, and final lookup indexing.
    public static func buildAsync(
        section: DocumentSection,
        documentID: DocumentID? = nil
    ) async throws -> PreparedSectionLayout {
        try await buildAsync(
            section: section,
            documentID: documentID,
            onPhaseCheckpoint: nil
        )
    }

    /// Builds a ``PreparedSectionLayout`` off the main actor for `key`, propagating cancellation.
    public static func buildAsync(for key: ReaderSectionRenderKey) async throws -> PreparedSectionLayout {
        try await buildAsync(section: key.section, documentID: key.documentID)
    }

    internal static func buildAsync(
        section: DocumentSection,
        documentID: DocumentID? = nil,
        onCancellationCheckpoint: (@Sendable () -> Void)?
    ) async throws -> PreparedSectionLayout {
        let phaseCallback: (@Sendable (CancellationCheckpointPhase) -> Void)?
        if let onCancellationCheckpoint {
            phaseCallback = { _ in onCancellationCheckpoint() }
        } else {
            phaseCallback = nil
        }
        return try await buildAsync(
            section: section,
            documentID: documentID,
            onPhaseCheckpoint: phaseCallback
        )
    }

    internal static func buildAsync(
        section: DocumentSection,
        documentID: DocumentID? = nil,
        onPhaseCheckpoint: (@Sendable (CancellationCheckpointPhase) -> Void)?
    ) async throws -> PreparedSectionLayout {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try buildLayout(
                section: section,
                documentID: documentID,
                checkCancellation: true,
                onCancellationCheckpoint: onPhaseCheckpoint
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func buildLayout(
        section: DocumentSection,
        documentID: DocumentID?,
        checkCancellation: Bool,
        onCancellationCheckpoint: (@Sendable (CancellationCheckpointPhase) -> Void)?
    ) throws -> PreparedSectionLayout {
        if checkCancellation {
            try Task.checkCancellation()
        }

        if section.paragraphs.isEmpty {
            let kind: ReaderPlaceholderKind = section.needsOCR ? .needsOCR : .empty
            let message = section.needsOCR ? ocrPlaceholderMessage : emptySectionMessage
            let utf16Length = message.utf16.count
            let range = NSRange(location: 0, length: utf16Length)
            let paragraph = PreparedParagraph(
                index: 0,
                kind: .paragraph,
                headingLevel: nil,
                utf16Range: range,
                chunkIndices: [],
                isOCR: false
            )
            let run = StyledTextRun(
                utf16Range: range,
                kind: .placeholder(kind),
                paragraphIndex: 0
            )
            return PreparedSectionLayout(
                trustedSourceDocumentID: documentID,
                trustedSourceSection: section,
                sectionIndex: section.index,
                sectionTitle: section.title,
                plainText: message,
                utf16Length: utf16Length,
                paragraphs: [paragraph],
                runs: [run],
                sentenceRanges: [],
                placeholderKind: kind,
                hasOCRContent: section.ocrApplied,
                chunkLookup: [:]
            )
        }

        var stepsSinceCancellationCheck = 0

        func checkCancellationPeriodically(in phase: CancellationCheckpointPhase) throws {
            guard checkCancellation else { return }
            stepsSinceCancellationCheck += 1
            if stepsSinceCancellationCheck >= cancellationCheckStride {
                stepsSinceCancellationCheck = 0
                onCancellationCheckpoint?(phase)
                try Task.checkCancellation()
            }
        }

        var estimatedUTF8Capacity = max(64, section.paragraphs.count * 8)
        for chunk in section.chunks {
            try checkCancellationPeriodically(in: .capacityCount)
            estimatedUTF8Capacity += chunk.text.utf8.count + 1
        }
        for block in section.paragraphs {
            try checkCancellationPeriodically(in: .capacityCount)
            if block.chunkIndices.isEmpty {
                estimatedUTF8Capacity += block.unchunkedText.utf8.count
            }
        }

        var buffer = String()
        buffer.reserveCapacity(estimatedUTF8Capacity)

        var utf16Offset = 0
        var preparedParagraphs: [PreparedParagraph] = []
        preparedParagraphs.reserveCapacity(section.paragraphs.count)
        var runs: [StyledTextRun] = []
        runs.reserveCapacity(section.paragraphs.count * 2)
        var sentenceRanges: [SentenceTextRange] = []
        sentenceRanges.reserveCapacity(section.chunks.count)
        var hasOCRContent = section.ocrApplied

        func appendString(_ piece: String) -> NSRange {
            let start = utf16Offset
            let length = piece.utf16.count
            buffer.append(piece)
            utf16Offset += length
            return NSRange(location: start, length: length)
        }

        for (paragraphOffset, block) in section.paragraphs.enumerated() {
            try checkCancellationPeriodically(in: .assembly)

            if paragraphOffset > 0 {
                _ = appendString("\n")
            }

            let paragraphStart = utf16Offset
            let validIndices = try block.chunkIndices.filter { chunkIndex in
                try checkCancellationPeriodically(in: .assembly)
                return section.chunks.indices.contains(chunkIndex)
            }
            let textRunKind = Self.textRunKind(for: block)

            if validIndices.isEmpty {
                let literal = block.unchunkedText
                let paragraphIsOCR = block.kind == .ocr
                if paragraphIsOCR {
                    hasOCRContent = true
                }
                if !literal.isEmpty {
                    appendLeadingMarkerIfNeeded(
                        for: block.kind,
                        paragraphIndex: block.index,
                        append: appendString,
                        runs: &runs
                    )
                    let textRange = appendString(literal)
                    runs.append(
                        StyledTextRun(
                            utf16Range: textRange,
                            kind: textRunKind,
                            paragraphIndex: block.index
                        )
                    )
                }
                preparedParagraphs.append(
                    PreparedParagraph(
                        index: block.index,
                        kind: block.kind,
                        headingLevel: block.effectiveHeadingLevel,
                        utf16Range: NSRange(location: paragraphStart, length: utf16Offset - paragraphStart),
                        chunkIndices: [],
                        isOCR: paragraphIsOCR
                    )
                )
                continue
            }

            appendLeadingMarkerIfNeeded(
                for: block.kind,
                paragraphIndex: block.index,
                append: appendString,
                runs: &runs
            )

            let contentStart = utf16Offset
            var paragraphHasOCR = block.kind == .ocr
            var emittedCount = 0

            for chunkIndex in validIndices {
                try checkCancellationPeriodically(in: .assembly)

                if emittedCount > 0 {
                    _ = appendString(" ")
                }
                emittedCount += 1

                let chunk = section.chunks[chunkIndex]
                let chunkIsOCR = chunk.isOCR || block.kind == .ocr
                if chunkIsOCR {
                    paragraphHasOCR = true
                    hasOCRContent = true
                }

                let chunkRange = appendString(chunk.text)
                sentenceRanges.append(
                    SentenceTextRange(
                        chunkIndex: chunkIndex,
                        paragraphIndex: block.index,
                        utf16Range: chunkRange,
                        isOCR: chunkIsOCR
                    )
                )
            }

            let contentLength = utf16Offset - contentStart
            if contentLength > 0 {
                runs.append(
                    StyledTextRun(
                        utf16Range: NSRange(location: contentStart, length: contentLength),
                        kind: textRunKind,
                        paragraphIndex: block.index
                    )
                )
            }

            preparedParagraphs.append(
                PreparedParagraph(
                    index: block.index,
                    kind: block.kind,
                    headingLevel: block.effectiveHeadingLevel,
                    utf16Range: NSRange(location: paragraphStart, length: utf16Offset - paragraphStart),
                    chunkIndices: validIndices,
                    isOCR: paragraphHasOCR
                )
            )
        }

        var chunkLookup: [Int: Int] = [:]
        chunkLookup.reserveCapacity(sentenceRanges.count)
        for (offset, entry) in sentenceRanges.enumerated() {
            try checkCancellationPeriodically(in: .chunkLookup)
            if chunkLookup[entry.chunkIndex] == nil {
                chunkLookup[entry.chunkIndex] = offset
            }
        }

        if checkCancellation {
            try Task.checkCancellation()
        }

        return PreparedSectionLayout(
            trustedSourceDocumentID: documentID,
            trustedSourceSection: section,
            sectionIndex: section.index,
            sectionTitle: section.title,
            plainText: buffer,
            utf16Length: utf16Offset,
            paragraphs: preparedParagraphs,
            runs: runs,
            sentenceRanges: sentenceRanges,
            placeholderKind: nil,
            hasOCRContent: hasOCRContent,
            chunkLookup: chunkLookup
        )
    }

    /// Normalizes selected text matching `ReaderView::selectionText()` in `desktop/reader_view.cpp`.
    public static func normalizeSelectionText(_ rawText: String) -> String {
        rawText
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    internal static func textRunKind(for block: ParagraphBlock) -> StyledTextRunKind {
        switch block.kind {
        case .heading:
            .headingText(level: block.effectiveHeadingLevel ?? 2)
        case .paragraph:
            .paragraphText
        case .quote:
            .quoteText
        case .listItem:
            .listItemText
        case .caption:
            .captionText
        case .ocr:
            .ocrText
        }
    }

    private static func appendLeadingMarkerIfNeeded(
        for kind: ParagraphKind,
        paragraphIndex: Int,
        append: (String) -> NSRange,
        runs: inout [StyledTextRun]
    ) {
        switch kind {
        case .quote:
            let markerRange = append(quoteMarker)
            runs.append(
                StyledTextRun(
                    utf16Range: markerRange,
                    kind: .quoteMarker,
                    paragraphIndex: paragraphIndex
                )
            )
        case .listItem:
            let markerRange = append(listItemMarker)
            runs.append(
                StyledTextRun(
                    utf16Range: markerRange,
                    kind: .listMarker,
                    paragraphIndex: paragraphIndex
                )
            )
        case .ocr:
            let tagRange = append(ocrTagMarker)
            runs.append(
                StyledTextRun(
                    utf16Range: tagRange,
                    kind: .ocrTag,
                    paragraphIndex: paragraphIndex
                )
            )
        case .heading, .paragraph, .caption:
            break
        }
    }
}
