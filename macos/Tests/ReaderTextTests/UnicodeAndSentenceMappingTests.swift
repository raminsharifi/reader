import Foundation
import ReaderCore
@testable import ReaderText
import Testing

@Suite("UTF-16 Sentence Mapping, Unicode Edge Cases & Off-Main Layout Building")
struct UnicodeAndSentenceMappingTests {
    @Test("Builds exact UTF-16 ranges for emoji, ZWJ sequences, combining marks, CJK, and RTL scripts")
    func unicodeUTF16SentenceRanges() throws {
        let chunks = [
            SpeechChunk(index: 0, text: "Hello 🎧 world!"),
            SpeechChunk(index: 1, text: "Family 👩‍👩‍👧‍👦 and wave 👍🏽 in 🇺🇸."),
            SpeechChunk(index: 2, text: "Decomposed cafe\u{0301} vs precomposed caf\u{00E9} and a\u{0300}\u{0323}."),
            SpeechChunk(index: 3, text: "日本語と漢字𠀀のテスト。"),
            SpeechChunk(index: 4, text: "مرحبا بالعالم — שלום עולם!"),
        ]
        let paragraphs = [
            ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0, 1]),
            ParagraphBlock(index: 1, kind: .quote, chunkIndices: [2]),
            ParagraphBlock(index: 2, kind: .listItem, chunkIndices: [3, 4]),
        ]
        let section = DocumentSection(
            index: 0,
            title: "Unicode",
            paragraphs: paragraphs,
            chunks: chunks
        )

        let layout = ReaderTextLayoutBuilder.build(section: section)
        #expect(layout.sentenceRanges.count == chunks.count)

        let nsPlain = layout.plainText as NSString
        #expect(layout.utf16Length == nsPlain.length)

        // Every chunk's UTF-16 slice must match its exact source text byte-for-byte
        for (expectedIndex, chunk) in chunks.enumerated() {
            let range = try #require(layout.range(forChunkIndex: expectedIndex))
            #expect(range.chunkIndex == expectedIndex)
            #expect(range.utf16Range.length == chunk.text.utf16.count)
            #expect(nsPlain.substring(with: range.utf16Range) == chunk.text)
            #expect(layout.text(for: range) == chunk.text)

            // Every UTF-16 code unit inside the range (including low surrogates & combining marks)
            // maps back to this exact chunk via binary search.
            for offset in range.utf16Start..<range.utf16End {
                #expect(layout.chunkIndex(atUTF16Offset: offset) == expectedIndex)
            }
        }

        // Verify leading markers ("▎ " and "•  ") lie outside sentence ranges
        let quoteRange = try #require(layout.range(forChunkIndex: 2))
        let quoteParagraph = layout.paragraphs[1]
        #expect(quoteRange.utf16Start == quoteParagraph.utf16Range.location + ReaderTextLayoutBuilder.quoteMarker.utf16.count)
        #expect(layout.chunkIndex(atUTF16Offset: quoteParagraph.utf16Range.location) == nil)

        let listRange = try #require(layout.range(forChunkIndex: 3))
        let listParagraph = layout.paragraphs[2]
        #expect(listRange.utf16Start == listParagraph.utf16Range.location + ReaderTextLayoutBuilder.listItemMarker.utf16.count)
        #expect(layout.chunkIndex(atUTF16Offset: listParagraph.utf16Range.location) == nil)

        // Verify inter-sentence ASCII space does not map to either neighbor for pointer clicks,
        // while trailing-boundary caret lookup resolves to the preceding sentence.
        let r0 = try #require(layout.range(forChunkIndex: 0))
        let r1 = try #require(layout.range(forChunkIndex: 1))
        #expect(r1.utf16Start == r0.utf16End + 1)
        #expect(layout.chunkIndex(atUTF16Offset: r0.utf16End, includeTrailingBoundary: false) == nil)
        #expect(layout.chunkIndex(atUTF16Offset: r0.utf16End, includeTrailingBoundary: true) == 0)
    }

    @Test("Maps repeated identical sentences to distinct non-overlapping UTF-16 ranges")
    func repeatedIdenticalSentencesDistinctRanges() throws {
        var chunks: [SpeechChunk] = []
        var paragraphs: [ParagraphBlock] = []
        for idx in 0..<30 {
            let start = chunks.count
            chunks.append(SpeechChunk(index: start, text: "First sentence."))
            chunks.append(SpeechChunk(index: start + 1, text: "Second sentence."))
            paragraphs.append(
                ParagraphBlock(index: idx, kind: .paragraph, chunkIndices: [start, start + 1])
            )
        }
        let section = DocumentSection(index: 0, title: "Repeated", paragraphs: paragraphs, chunks: chunks)
        let layout = ReaderTextLayoutBuilder.build(section: section)

        #expect(layout.sentenceRanges.count == 60)

        var previousEnd = -1
        for chunkIdx in 0..<60 {
            let range = try #require(layout.range(forChunkIndex: chunkIdx))
            #expect(range.chunkIndex == chunkIdx)
            #expect(range.utf16Start > previousEnd)
            let expectedText = chunkIdx.isMultiple(of: 2) ? "First sentence." : "Second sentence."
            #expect(layout.text(for: range) == expectedText)
            #expect(layout.chunkIndex(atUTF16Offset: range.utf16Start + 2) == chunkIdx)
            previousEnd = range.utf16End
        }

        // Specifically verify sentence 60 (index 59)
        let lastRange = try #require(layout.range(forChunkIndex: 59))
        #expect(layout.text(for: lastRange) == "Second sentence.")
        #expect(layout.chunkIndex(atUTF16Offset: lastRange.utf16Start) == 59)
        #expect(layout.chunkIndex(atUTF16Offset: lastRange.utf16End - 1) == 59)
    }

    @Test("Handles reordered, skipped, and out-of-bounds chunk indices safely")
    func reorderedSkippedAndOutOfBoundsChunks() throws {
        let chunks = [
            SpeechChunk(index: 0, text: "Alpha."),
            SpeechChunk(index: 1, text: "Skipped."),
            SpeechChunk(index: 2, text: "Gamma."),
            SpeechChunk(index: 3, text: "Delta."),
        ]
        // Display order places chunk 3 before chunk 2, skips chunk 1, and includes an invalid index 99
        let paragraphs = [
            ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [3, 99, 2]),
            ParagraphBlock(index: 1, kind: .paragraph, chunkIndices: [0]),
        ]
        let section = DocumentSection(index: 0, title: "Reordered", paragraphs: paragraphs, chunks: chunks)
        let layout = ReaderTextLayoutBuilder.build(section: section)

        #expect(layout.sentenceRanges.count == 3)
        #expect(layout.range(forChunkIndex: 1) == nil)
        #expect(layout.range(forChunkIndex: 99) == nil)

        let r3 = try #require(layout.range(forChunkIndex: 3))
        let r2 = try #require(layout.range(forChunkIndex: 2))
        let r0 = try #require(layout.range(forChunkIndex: 0))

        #expect(layout.text(for: r3) == "Delta.")
        #expect(layout.text(for: r2) == "Gamma.")
        #expect(layout.text(for: r0) == "Alpha.")
        #expect(r3.utf16End < r2.utf16Start)
        #expect(r2.utf16End < r0.utf16Start)

        #expect(layout.chunkIndex(atUTF16Offset: r3.utf16Start) == 3)
        #expect(layout.chunkIndex(atUTF16Offset: r2.utf16Start) == 2)
        #expect(layout.chunkIndex(atUTF16Offset: r0.utf16Start) == 0)
    }

    @Test("Async layout builder runs off the main thread and matches synchronous output")
    @MainActor
    func asyncBuilderMatchesSyncOffMain() async throws {
        let chunks = (0..<100).map { SpeechChunk(index: $0, text: "Sentence \($0) with café 🎧.") }
        let paragraphs = stride(from: 0, to: 100, by: 2).enumerated().map { idx, start in
            ParagraphBlock(index: idx, kind: .paragraph, chunkIndices: [start, start + 1])
        }
        let section = DocumentSection(index: 2, title: "Async Chapter", paragraphs: paragraphs, chunks: chunks)
        let docID = DocumentID(rawValue: 7)

        let ranOffMain = LockedBox(false)
        let syncLayout = ReaderTextLayoutBuilder.build(section: section, documentID: docID)
        let asyncLayout = try await ReaderTextLayoutBuilder.buildAsync(
            section: section,
            documentID: docID,
            onCancellationCheckpoint: {
                if !Thread.isMainThread {
                    ranOffMain.withValue { $0 = true }
                }
            }
        )

        #expect(ranOffMain.value)
        #expect(asyncLayout == syncLayout)
        #expect(asyncLayout.sentenceRanges.count == 100)
        #expect(asyncLayout.sourceDocumentID == docID)
        #expect(asyncLayout.sourceSection == section)
    }

    @Test("Async layout builder propagates cancellation before work and mid-flight across paragraphs and chunks")
    @MainActor
    func asyncBuilderPropagatesCancellation() async {
        // 1. Pre-cancelled task throws CancellationError immediately
        let smallSection = DocumentSection(
            index: 0,
            title: "Small",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "One sentence.")]
        )
        let preCancelled = Task {
            try await ReaderTextLayoutBuilder.buildAsync(section: smallSection)
        }
        preCancelled.cancel()
        do {
            _ = try await preCancelled.value
            Issue.record("Expected pre-cancelled buildAsync to throw CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // 2. Mid-flight cancellation during multi-paragraph processing stops early off-main
        let manyParagraphChunks = (0..<400).map { SpeechChunk(index: $0, text: "Paragraph sentence \($0).") }
        let manyParagraphs = (0..<400).map { ParagraphBlock(index: $0, kind: .paragraph, chunkIndices: [$0]) }
        let multiParagraphSection = DocumentSection(
            index: 1,
            title: "Many Paragraphs",
            paragraphs: manyParagraphs,
            chunks: manyParagraphChunks
        )

        let paragraphCheckpoints = LockedBox(0)
        let paragraphOffMain = LockedBox(false)
        let enteredFirstCheckpoint = DispatchSemaphore(value: 0)
        let allowContinueAfterCancel = DispatchSemaphore(value: 0)

        let paragraphTask = Task {
            try await ReaderTextLayoutBuilder.buildAsync(
                section: multiParagraphSection,
                onCancellationCheckpoint: {
                    if !Thread.isMainThread {
                        paragraphOffMain.withValue { $0 = true }
                    }
                    let count = paragraphCheckpoints.withValue { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 {
                        enteredFirstCheckpoint.signal()
                        _ = allowContinueAfterCancel.wait(timeout: .now() + 2.0)
                    }
                }
            )
        }

        // Wait off-main for the worker to reach its first checkpoint, then cancel parent task
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = enteredFirstCheckpoint.wait(timeout: .now() + 2.0)
                continuation.resume()
            }
        }
        paragraphTask.cancel()
        allowContinueAfterCancel.signal()

        do {
            _ = try await paragraphTask.value
            Issue.record("Expected mid-flight paragraph buildAsync to throw CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(paragraphOffMain.value)
        #expect(paragraphCheckpoints.value == 1)

        // 3. Mid-flight cancellation inside a single paragraph with many chunks stops early off-main
        let singleParagraphChunks = (0..<400).map { SpeechChunk(index: $0, text: "Chunk \($0).") }
        let singleParagraphSection = DocumentSection(
            index: 2,
            title: "Dense Paragraph",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: Array(0..<400))],
            chunks: singleParagraphChunks
        )

        let chunkCheckpoints = LockedBox(0)
        let chunkOffMain = LockedBox(false)
        let enteredChunkCheckpoint = DispatchSemaphore(value: 0)
        let allowChunkContinue = DispatchSemaphore(value: 0)

        let chunkTask = Task {
            try await ReaderTextLayoutBuilder.buildAsync(
                section: singleParagraphSection,
                onCancellationCheckpoint: {
                    if !Thread.isMainThread {
                        chunkOffMain.withValue { $0 = true }
                    }
                    let count = chunkCheckpoints.withValue { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 {
                        enteredChunkCheckpoint.signal()
                        _ = allowChunkContinue.wait(timeout: .now() + 2.0)
                    }
                }
            )
        }

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = enteredChunkCheckpoint.wait(timeout: .now() + 2.0)
                continuation.resume()
            }
        }
        chunkTask.cancel()
        allowChunkContinue.signal()

        do {
            _ = try await chunkTask.value
            Issue.record("Expected mid-flight chunk buildAsync to throw CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(chunkOffMain.value)
        #expect(chunkCheckpoints.value == 1)
    }

    @Test("PreparedSectionLayout validates precomputed identity against documentID, section content, and OCR state")
    func precomputedIdentityValidation() {
        let doc1 = DocumentID(rawValue: 1)
        let doc2 = DocumentID(rawValue: 2)
        let sectionA = DocumentSection(
            index: 0,
            title: "Chapter 1",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Alpha.")]
        )
        let sectionB = DocumentSection(
            index: 1,
            title: "Chapter 2",
            paragraphs: [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Beta.")]
        )
        let sectionAOCR = DocumentSection(
            index: 0,
            title: "Chapter 1",
            paragraphs: [ParagraphBlock(index: 0, kind: .ocr, chunkIndices: [0])],
            chunks: [SpeechChunk(index: 0, text: "Alpha.", isOCR: true)],
            ocrApplied: true
        )

        let keyDoc1A = ReaderSectionRenderKey(documentID: doc1, section: sectionA)
        let keyDoc2A = ReaderSectionRenderKey(documentID: doc2, section: sectionA)
        let keyDoc1B = ReaderSectionRenderKey(documentID: doc1, section: sectionB)
        let keyDoc1AOCR = ReaderSectionRenderKey(documentID: doc1, section: sectionAOCR)

        let boundLayout = ReaderTextLayoutBuilder.build(for: keyDoc1A)
        #expect(boundLayout.matches(keyDoc1A))
        #expect(!boundLayout.matches(keyDoc2A))
        #expect(!boundLayout.matches(keyDoc1B))
        #expect(!boundLayout.matches(keyDoc1AOCR))
        #expect(!boundLayout.matches(ReaderSectionRenderKey(documentID: nil, section: sectionA)))

        let unboundLayout = ReaderTextLayoutBuilder.build(section: sectionA)
        #expect(unboundLayout.matches(keyDoc1A))
        #expect(unboundLayout.matches(keyDoc2A))
        #expect(!unboundLayout.matches(keyDoc1B))
        #expect(!unboundLayout.matches(keyDoc1AOCR))

        // Manual layout without sourceSection still validates structurally
        let manualLayout = PreparedSectionLayout(
            sectionIndex: 0,
            sectionTitle: "Chapter 1",
            plainText: "Alpha.",
            paragraphs: [
                PreparedParagraph(
                    index: 0,
                    kind: .paragraph,
                    headingLevel: nil,
                    utf16Range: NSRange(location: 0, length: 6),
                    chunkIndices: [0],
                    isOCR: false
                ),
            ],
            runs: [StyledTextRun(utf16Range: NSRange(location: 0, length: 6), kind: .paragraphText, paragraphIndex: 0)],
            sentenceRanges: [
                SentenceTextRange(chunkIndex: 0, paragraphIndex: 0, utf16Range: NSRange(location: 0, length: 6)),
            ],
            placeholderKind: nil,
            hasOCRContent: false
        )
        #expect(manualLayout.matches(keyDoc1A))
        #expect(!manualLayout.matches(keyDoc1B))
        #expect(!manualLayout.matches(keyDoc1AOCR))
    }

    @Test("Manual precomputed layouts validate unchunked captions, literal markers, and placeholders and cannot spoof trusted provenance")
    func manualLayoutValidatesUnchunkedTextPlaceholdersAndPreventsSpoofing() {
        let docID = DocumentID(rawValue: 42)

        // 1. Unchunked caption change rejects stale manual layout even with spoofed sourceSection
        let captionSectionV1 = DocumentSection(
            index: 0,
            title: "Figures",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Original caption."),
            ],
            chunks: [SpeechChunk(index: 0, text: "Spoken lead-in.")]
        )
        let captionSectionV2 = DocumentSection(
            index: 0,
            title: "Figures",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: [0]),
                ParagraphBlock(index: 1, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Updated caption."),
            ],
            chunks: [SpeechChunk(index: 0, text: "Spoken lead-in.")]
        )
        let keyV1 = ReaderSectionRenderKey(documentID: docID, section: captionSectionV1)
        let keyV2 = ReaderSectionRenderKey(documentID: docID, section: captionSectionV2)

        let builtV1 = ReaderTextLayoutBuilder.build(for: keyV1)
        #expect(builtV1.matches(keyV1))
        #expect(!builtV1.matches(keyV2))

        // Public manual layout matching V1 validates V1, rejects V2
        let manualCaptionV1 = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: nil,
            sectionIndex: builtV1.sectionIndex,
            sectionTitle: builtV1.sectionTitle,
            plainText: builtV1.plainText,
            paragraphs: builtV1.paragraphs,
            runs: builtV1.runs,
            sentenceRanges: builtV1.sentenceRanges,
            placeholderKind: builtV1.placeholderKind,
            hasOCRContent: builtV1.hasOCRContent
        )
        #expect(manualCaptionV1.matches(keyV1))
        #expect(!manualCaptionV1.matches(keyV2))

        // Public manual layout attempting to spoof trusted provenance by passing sourceSection: captionSectionV2
        // with V1's stale caption text MUST be rejected!
        let spoofedCaptionLayout = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: captionSectionV2,
            sectionIndex: builtV1.sectionIndex,
            sectionTitle: builtV1.sectionTitle,
            plainText: builtV1.plainText,
            paragraphs: builtV1.paragraphs,
            runs: builtV1.runs,
            sentenceRanges: builtV1.sentenceRanges,
            placeholderKind: builtV1.placeholderKind,
            hasOCRContent: builtV1.hasOCRContent
        )
        #expect(!spoofedCaptionLayout.matches(keyV2))
        #expect(!spoofedCaptionLayout.matches(keyV1))

        // 2. Unchunked quote with leading marker validates marker & literal text
        let unchunkedQuoteSection = DocumentSection(
            index: 1,
            title: "Epigraph",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .quote, chunkIndices: [], unchunkedText: "An unchunked epigraph."),
            ],
            chunks: []
        )
        let quoteKey = ReaderSectionRenderKey(documentID: docID, section: unchunkedQuoteSection)
        let builtQuote = ReaderTextLayoutBuilder.build(for: quoteKey)
        let missingMarkerManualQuote = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: unchunkedQuoteSection,
            sectionIndex: 1,
            sectionTitle: "Epigraph",
            plainText: "An unchunked epigraph.",
            paragraphs: [
                PreparedParagraph(
                    index: 0,
                    kind: .quote,
                    headingLevel: nil,
                    utf16Range: NSRange(location: 0, length: "An unchunked epigraph.".utf16.count),
                    chunkIndices: [],
                    isOCR: false
                ),
            ],
            runs: [
                StyledTextRun(
                    utf16Range: NSRange(location: 0, length: "An unchunked epigraph.".utf16.count),
                    kind: .quoteText,
                    paragraphIndex: 0
                ),
            ],
            sentenceRanges: [],
            placeholderKind: nil,
            hasOCRContent: false
        )
        #expect(builtQuote.matches(quoteKey))
        #expect(!missingMarkerManualQuote.matches(quoteKey))

        // 3. Placeholders validate message, paragraphs, runs, and cannot spoof sourceSection
        let needsOCRSection = DocumentSection(index: 2, title: "Scan", paragraphs: [], chunks: [], needsOCR: true)
        let emptySection = DocumentSection(index: 2, title: "Scan", paragraphs: [], chunks: [], needsOCR: false)
        let needsOCRKey = ReaderSectionRenderKey(documentID: docID, section: needsOCRSection)
        let emptyKey = ReaderSectionRenderKey(documentID: docID, section: emptySection)

        let builtNeedsOCR = ReaderTextLayoutBuilder.build(for: needsOCRKey)
        let exactManualPlaceholder = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: nil,
            sectionIndex: builtNeedsOCR.sectionIndex,
            sectionTitle: builtNeedsOCR.sectionTitle,
            plainText: builtNeedsOCR.plainText,
            paragraphs: builtNeedsOCR.paragraphs,
            runs: builtNeedsOCR.runs,
            sentenceRanges: builtNeedsOCR.sentenceRanges,
            placeholderKind: builtNeedsOCR.placeholderKind,
            hasOCRContent: builtNeedsOCR.hasOCRContent
        )
        #expect(exactManualPlaceholder.matches(needsOCRKey))
        #expect(!exactManualPlaceholder.matches(emptyKey))

        let staleTextManualPlaceholder = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: needsOCRSection,
            sectionIndex: 2,
            sectionTitle: "Scan",
            plainText: "Stale custom placeholder text",
            paragraphs: [
                PreparedParagraph(
                    index: 0,
                    kind: .paragraph,
                    headingLevel: nil,
                    utf16Range: NSRange(location: 0, length: "Stale custom placeholder text".utf16.count),
                    chunkIndices: [],
                    isOCR: false
                ),
            ],
            runs: [
                StyledTextRun(
                    utf16Range: NSRange(location: 0, length: "Stale custom placeholder text".utf16.count),
                    kind: .placeholder(.needsOCR),
                    paragraphIndex: 0
                ),
            ],
            sentenceRanges: [],
            placeholderKind: .needsOCR,
            hasOCRContent: false
        )
        #expect(!staleTextManualPlaceholder.matches(needsOCRKey))

        let badRunManualPlaceholder = PreparedSectionLayout(
            sourceDocumentID: docID,
            sourceSection: emptySection,
            sectionIndex: 2,
            sectionTitle: "Scan",
            plainText: ReaderTextLayoutBuilder.emptySectionMessage,
            paragraphs: [
                PreparedParagraph(
                    index: 0,
                    kind: .paragraph,
                    headingLevel: nil,
                    utf16Range: NSRange(location: 0, length: ReaderTextLayoutBuilder.emptySectionMessage.utf16.count),
                    chunkIndices: [],
                    isOCR: false
                ),
            ],
            runs: [],
            sentenceRanges: [],
            placeholderKind: .empty,
            hasOCRContent: false
        )
        #expect(!badRunManualPlaceholder.matches(emptyKey))
    }

    @Test("Async layout builder checks cooperative cancellation across capacity count, assembly, and final lookup passes")
    @MainActor
    func asyncBuilderCooperativeCancellationAcrossAllPasses() async {
        let chunks = (0..<256).map { SpeechChunk(index: $0, text: "Sentence \($0) with UTF-16 text.") }
        let paragraphs = (0..<256).map { ParagraphBlock(index: $0, kind: .paragraph, chunkIndices: [$0]) }
        let section = DocumentSection(index: 0, title: "Multi-Phase", paragraphs: paragraphs, chunks: chunks)

        for targetPhase in [
            ReaderTextLayoutBuilder.CancellationCheckpointPhase.capacityCount,
            .assembly,
            .chunkLookup,
        ] {
            let phaseCounts = LockedBox<[ReaderTextLayoutBuilder.CancellationCheckpointPhase: Int]>([:])
            let offMain = LockedBox(false)
            let hitTargetPhase = DispatchSemaphore(value: 0)
            let allowResume = DispatchSemaphore(value: 0)

            let task = Task {
                try await ReaderTextLayoutBuilder.buildAsync(
                    section: section,
                    onPhaseCheckpoint: { phase in
                        if !Thread.isMainThread {
                            offMain.withValue { $0 = true }
                        }
                        let phaseCount = phaseCounts.withValue { counts -> Int in
                            let next = (counts[phase] ?? 0) + 1
                            counts[phase] = next
                            return next
                        }
                        if phase == targetPhase && phaseCount == 1 {
                            hitTargetPhase.signal()
                            _ = allowResume.wait(timeout: .now() + 2.0)
                        }
                    }
                )
            }

            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = hitTargetPhase.wait(timeout: .now() + 2.0)
                    continuation.resume()
                }
            }
            task.cancel()
            allowResume.signal()

            do {
                _ = try await task.value
                Issue.record("Expected cancellation in phase \(targetPhase) to throw CancellationError")
            } catch is CancellationError {
                // Expected
            } catch {
                Issue.record("Unexpected error in phase \(targetPhase): \(error)")
            }

            #expect(offMain.value)
            let recorded = phaseCounts.value
            #expect(recorded[targetPhase] == 1)
            switch targetPhase {
            case .capacityCount:
                #expect((recorded[.assembly] ?? 0) == 0)
                #expect((recorded[.chunkLookup] ?? 0) == 0)
            case .assembly:
                #expect((recorded[.capacityCount] ?? 0) > 0)
                #expect((recorded[.chunkLookup] ?? 0) == 0)
            case .chunkLookup:
                #expect((recorded[.capacityCount] ?? 0) > 0)
                #expect((recorded[.assembly] ?? 0) > 0)
            }
        }
    }

    @Test("Async layout builder checkpoints cancellation inside chunked-paragraph capacity scan and chunk index filtering")
    @MainActor
    func asyncBuilderCancellationInCapacityAndChunkFilteringInnerScans() async throws {
        // 1. Capacity scan over many chunked paragraphs with zero chunks still hits .capacityCount
        let chunkedParagraphs = (0..<128).map {
            ParagraphBlock(index: $0, kind: .paragraph, chunkIndices: [$0])
        }
        let emptyChunksSection = DocumentSection(
            index: 0,
            title: "Many Chunked Paragraphs",
            paragraphs: chunkedParagraphs,
            chunks: []
        )
        let capacityCounts = LockedBox<[ReaderTextLayoutBuilder.CancellationCheckpointPhase: Int]>([:])
        _ = try await ReaderTextLayoutBuilder.buildAsync(
            section: emptyChunksSection,
            onPhaseCheckpoint: { phase in
                capacityCounts.withValue { counts in
                    counts[phase, default: 0] += 1
                }
            }
        )
        #expect((capacityCounts.value[.capacityCount] ?? 0) >= 8)

        // 2. Single paragraph with many out-of-range chunk indices still hits .assembly during .filter
        let singleParagraphManyIndices = DocumentSection(
            index: 1,
            title: "Dense Invalid Chunk Indices",
            paragraphs: [
                ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: Array(10..<170)),
            ],
            chunks: []
        )
        let filterCounts = LockedBox<[ReaderTextLayoutBuilder.CancellationCheckpointPhase: Int]>([:])
        let hitAssembly = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let filterTask = Task {
            try await ReaderTextLayoutBuilder.buildAsync(
                section: singleParagraphManyIndices,
                onPhaseCheckpoint: { phase in
                    let count = filterCounts.withValue { counts -> Int in
                        let next = (counts[phase] ?? 0) + 1
                        counts[phase] = next
                        return next
                    }
                    if phase == .assembly && count == 1 {
                        hitAssembly.signal()
                        _ = allowResume.wait(timeout: .now() + 2.0)
                    }
                }
            )
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = hitAssembly.wait(timeout: .now() + 2.0)
                continuation.resume()
            }
        }
        filterTask.cancel()
        allowResume.signal()

        do {
            _ = try await filterTask.value
            Issue.record("Expected cancellation inside chunkIndices.filter to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }
        #expect(filterCounts.value[.assembly] == 1)
    }
}

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    @discardableResult
    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}
