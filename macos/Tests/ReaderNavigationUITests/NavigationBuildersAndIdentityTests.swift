import AppKit
import Foundation
import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import SwiftUI
import Testing

@Suite("ReaderNavigationUI Builders, Identity & Keyboard Resolution")
struct NavigationBuildersAndIdentityTests {
    @Test("BookMetadataPresentation formats EPUB/PDF summaries, progress, and blank fallbacks")
    func metadataPresentationFormatting() {
        let epubMeta = BookMetadataPresentation(
            documentID: DocumentID(rawValue: 3),
            title: "  Moby-Dick  ",
            author: "  Herman Melville  ",
            publisher: "Harper & Brothers",
            format: .epub,
            sectionCount: 1,
            currentSectionIndex: 0,
            coverImageData: Data()
        )
        #expect(epubMeta.resolvedTitle == "Moby-Dick")
        #expect(epubMeta.resolvedAuthor == "Herman Melville")
        #expect(epubMeta.resolvedPublisher == "Harper & Brothers")
        #expect(epubMeta.detailsText == "EPUB · 1 chapter")
        #expect(epubMeta.sectionProgressText == "Chapter 1 of 1")
        #expect(epubMeta.coverFallbackText == "EPUB")
        #expect(epubMeta.coverImageData == nil)
        #expect(epubMeta.accessibilitySummary.contains("Moby-Dick"))
        #expect(epubMeta.accessibilitySummary.contains("Herman Melville"))
        #expect(epubMeta.accessibilitySummary.contains("Chapter 1 of 1"))

        let pdfMeta = BookMetadataPresentation(
            title: "   ",
            author: "",
            format: .pdf,
            sectionCount: 42,
            currentSectionIndex: 99 // Clamped to last valid section
        )
        #expect(pdfMeta.resolvedTitle == "Untitled Document")
        #expect(pdfMeta.detailsText == "PDF · 42 pages")
        #expect(pdfMeta.sectionProgressText == "Page 42 of 42")
        #expect(pdfMeta.coverFallbackText == "PDF")
    }

    @Test("BookCoverDecoder accepts valid PNG bytes and safely rejects empty or corrupt data")
    @MainActor
    func coverDecoderValidation() throws {
        let validPNG = try HostedTestHelpers.makeTestPNGData(width: 20, height: 30)
        let decoded = BookCoverDecoder.decodeImage(from: validPNG)
        #expect(decoded != nil)
        #expect((decoded?.size.width ?? 0) > 0)
        #expect((decoded?.size.height ?? 0) > 0)

        #expect(BookCoverDecoder.decodeImage(from: nil) == nil)
        #expect(BookCoverDecoder.decodeImage(from: Data()) == nil)
        #expect(BookCoverDecoder.decodeImage(from: Data("not-an-image".utf8)) == nil)
    }

    @Test("TOCOutlineBuilder assigns unique structural IDs for repeated titles and repeated section indices")
    func tocRepeatedTitlesAndSectionIndices() throws {
        let toc: [TOCEntry] = [
            TOCEntry(
                title: "Part I",
                sectionIndex: 0,
                level: 0,
                children: [
                    TOCEntry(title: "Notes", sectionIndex: 1, level: 1),
                    TOCEntry(title: "Notes", sectionIndex: 1, level: 1, children: [
                        TOCEntry(title: "Notes", sectionIndex: 2, level: 2),
                    ]),
                ]
            ),
            TOCEntry(title: "Part I", sectionIndex: 3, level: 0),
        ]

        let nodes = TOCOutlineBuilder.buildNodes(from: toc)
        let defaultExpanded = TOCOutlineBuilder.defaultExpandedIDs(for: nodes)
        #expect(defaultExpanded == Set([TOCNodeID(path: [0])]))

        // Active section 1 matches the FIRST pre-order occurrence [0, 0], not [0, 1]
        let activeFor1 = TOCOutlineBuilder.activeNodeID(in: nodes, forSectionIndex: 1)
        #expect(activeFor1 == TOCNodeID(path: [0, 0]))

        // Deep active section 2 discovers all ancestors [0] and [0, 1]
        let activeFor2 = try #require(TOCOutlineBuilder.activeNodeID(in: nodes, forSectionIndex: 2))
        #expect(activeFor2 == TOCNodeID(path: [0, 1, 0]))
        #expect(TOCOutlineBuilder.ancestorIDs(of: activeFor2) == Set([
            TOCNodeID(path: [0]),
            TOCNodeID(path: [0, 1]),
        ]))

        // Expanding all reveals every node with unique IDs
        let allExpanded = defaultExpanded.union(TOCOutlineBuilder.ancestorIDs(of: activeFor2))
        let rows = TOCOutlineBuilder.flattenedVisibleRows(
            from: nodes,
            expandedIDs: allExpanded,
            activeNodeID: activeFor2
        )
        #expect(rows.count == 5)
        #expect(Set(rows.map(\.id)).count == 5)
        #expect(rows.filter(\.isActive).map(\.id) == [TOCNodeID(path: [0, 1, 0])])
        #expect(rows.map(\.depth) == [0, 1, 1, 2, 0])
    }

    @Test("TOCOutlineBuilder keyboard navigation resolves expand, descend, collapse, ascend, and activation")
    func tocKeyboardNavigationStateMachine() {
        let toc: [TOCEntry] = [
            TOCEntry(
                title: "Part 1",
                sectionIndex: 0,
                children: [
                    TOCEntry(title: "Chapter 1", sectionIndex: 1),
                    TOCEntry(title: "Chapter 2", sectionIndex: 2),
                ]
            ),
            TOCEntry(title: "Appendix", sectionIndex: 3),
        ]
        let nodes = TOCOutlineBuilder.buildNodes(from: toc)
        var expanded: Set<TOCNodeID> = []

        // Collapsed view has 2 rows: [0] and [1]
        var rows = TOCOutlineBuilder.flattenedVisibleRows(from: nodes, expandedIDs: expanded, activeNodeID: nil)
        #expect(rows.map(\.id) == [TOCNodeID(path: [0]), TOCNodeID(path: [1])])

        // Right arrow on collapsed parent [0] -> expand [0]
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.expandOrDescend, focusedID: TOCNodeID(path: [0]), rows: rows, expandedIDs: expanded)
                == .expand(TOCNodeID(path: [0]))
        )
        expanded.insert(TOCNodeID(path: [0]))
        rows = TOCOutlineBuilder.flattenedVisibleRows(from: nodes, expandedIDs: expanded, activeNodeID: nil)
        #expect(rows.count == 4)

        // Right arrow on expanded parent [0] -> descend to first child [0, 0]
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.expandOrDescend, focusedID: TOCNodeID(path: [0]), rows: rows, expandedIDs: expanded)
                == .focus(TOCNodeID(path: [0, 0]))
        )

        // Down arrow from [0, 0] -> [0, 1], then Return activates section 2
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.move(.next), focusedID: TOCNodeID(path: [0, 0]), rows: rows, expandedIDs: expanded)
                == .focus(TOCNodeID(path: [0, 1]))
        )
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.activate, focusedID: TOCNodeID(path: [0, 1]), rows: rows, expandedIDs: expanded)
                == .selectSection(2)
        )

        // Left arrow on child [0, 1] -> ascend to parent [0]
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.collapseOrAscend, focusedID: TOCNodeID(path: [0, 1]), rows: rows, expandedIDs: expanded)
                == .focus(TOCNodeID(path: [0]))
        )

        // Left arrow on expanded parent [0] -> collapse [0]
        #expect(
            TOCOutlineBuilder.resolveKeyboardAction(.collapseOrAscend, focusedID: TOCNodeID(path: [0]), rows: rows, expandedIDs: expanded)
                == .collapse(TOCNodeID(path: [0]))
        )
    }

    @Test("BookmarkListBuilder preserves exact coordinates and unique IDs for repeated labels")
    func bookmarkListBuilderIdentityAndLocation() {
        let entries = [
            BookmarkEntry(sectionIndex: 1, chunkIndex: 4, label: "Key Passage"),
            BookmarkEntry(sectionIndex: 3, chunkIndex: 0, label: "Key Passage"),
            BookmarkEntry(sectionIndex: 1, chunkIndex: 4, label: "Duplicate Coord Fallback"),
        ]
        let items = BookmarkListBuilder.buildItems(
            from: entries,
            format: .pdf,
            currentPosition: ReadingPosition(sectionIndex: 3, chunkIndex: 0)
        )

        #expect(items.count == 3)
        #expect(Set(items.map(\.id)).count == 3)
        #expect(items[0].locationSummary == "Page 2 · Sentence 5")
        #expect(items[0].isCurrentPosition == false)
        #expect(items[1].locationSummary == "Page 4 · Sentence 1")
        #expect(items[1].isCurrentPosition == true)
        #expect(items[2].id.occurrenceIndex == 1)
    }

    @Test("SearchPresentationState and SearchPresentationBuilder handle states, repeated hits, and snippet highlighting")
    func searchStatesRepeatedHitsAndHighlighting() {
        #expect(SearchPresentationBuilder.normalizedSubmissionQuery(from: "   \n ") == nil)
        #expect(SearchPresentationBuilder.normalizedSubmissionQuery(from: "  whale  ") == "whale")

        let loading = SearchPresentationState(submittedQuery: "whale", hits: [], isSearching: true, error: nil)
        #expect(loading == .loading(query: "whale"))
        #expect(loading.statusSummary == "Searching…")

        let failed = SearchPresentationState(
            submittedQuery: "whale",
            hits: [],
            isSearching: false,
            error: .workerFailure(operation: .search, message: "Search index unavailable.")
        )
        #expect(failed == .failed(query: "whale", message: "Search index unavailable."))
        #expect(failed.errorMessage == "Search index unavailable.")

        let repeatedHits = [
            SearchHit(sectionIndex: 0, sectionTitle: "Chapter 1", chunkIndex: 2, snippet: "Call me Ishmael. Call again."),
            SearchHit(sectionIndex: 0, sectionTitle: "Chapter 1", chunkIndex: 2, snippet: "Call me Ishmael. Call again."),
            SearchHit(sectionIndex: 2, sectionTitle: "Chapter 3", chunkIndex: 5, snippet: "Another call across the deck."),
        ]
        let loaded = SearchPresentationState(submittedQuery: "call", hits: repeatedHits, isSearching: false, error: nil)
        #expect(loaded.statusSummary == "3 matches")

        let items = SearchPresentationBuilder.buildHitItems(from: repeatedHits, format: .epub)
        #expect(items.count == 3)
        #expect(Set(items.map(\.id)).count == 3)
        #expect(items[0].position == ReadingPosition(sectionIndex: 0, chunkIndex: 2))
        #expect(items[1].resultIndex == 1)
        #expect(items[2].locationSummary == "Chapter 3 · Sentence 6")

        let highContrastStyle = ReaderThemeStyle(
            theme: .sepia,
            fontSize: 16,
            accessibility: ReaderAccessibilityPreferences(contrast: .increased, differentiateWithoutColor: true)
        )
        let highlighted = SearchPresentationBuilder.highlightedSnippet(
            snippet: "Café and cafe again.",
            query: "cafe",
            style: highContrastStyle
        )
        let highlightedRuns = highlighted.runs.filter { $0.backgroundColor != nil }
        #expect(highlightedRuns.count == 2)
        #expect(highlightedRuns.allSatisfy { $0.underlineStyle == .single })
    }

    @Test("SentenceQueueBuilder guarantees unique IDs across repeated text, sections, documents, and selection revisions")
    func sentenceQueueIdentityAndFormatting() {
        var repeatedChunks: [SpeechChunk] = []
        for idx in 0..<60 {
            repeatedChunks.append(
                SpeechChunk(
                    index: idx,
                    text: idx.isMultiple(of: 2) ? "First sentence." : "Second sentence.",
                    isOCR: idx == 59
                )
            )
        }
        let section0 = DocumentSection(index: 0, title: "Long Chapter", chunks: repeatedChunks)
        let section1 = DocumentSection(index: 1, title: "Next Chapter", chunks: repeatedChunks)

        let queueDoc1Sec0 = SentenceQueuePresentation.section(
            documentID: DocumentID(rawValue: 1),
            section: section0,
            activeChunkIndex: 59,
            playbackState: .playing
        )
        let queueDoc1Sec1 = SentenceQueuePresentation.section(
            documentID: DocumentID(rawValue: 1),
            section: section1,
            activeChunkIndex: 0
        )
        let queueDoc2Sec0 = SentenceQueuePresentation.section(
            documentID: DocumentID(rawValue: 2),
            section: section0,
            activeChunkIndex: 0
        )
        let queueSelectionRev1 = SentenceQueuePresentation.selection(
            documentID: DocumentID(rawValue: 1),
            chunks: ["First sentence.", "First sentence."],
            activeIndex: 1,
            selectionRevision: 1
        )
        let queueSelectionRev2 = SentenceQueuePresentation.selection(
            documentID: DocumentID(rawValue: 1),
            chunks: ["First sentence.", "First sentence."],
            activeIndex: 1,
            selectionRevision: 2
        )

        let items0 = queueDoc1Sec0.items
        #expect(items0.count == 60)
        #expect(Set(items0.map(\.id)).count == 60)
        #expect(queueDoc1Sec0.countText == "60 / 60")
        #expect(items0[59].isActive)
        #expect(items0[59].isOCR)
        #expect(items0[0].id != queueDoc1Sec1.items[0].id)
        #expect(items0[0].id != queueDoc2Sec0.items[0].id)
        #expect(items0[0].id != queueSelectionRev1.items[0].id)
        #expect(queueSelectionRev1.items[0].id != queueSelectionRev1.items[1].id)
        #expect(queueSelectionRev1.items[0].id != queueSelectionRev2.items[0].id)
        #expect(queueSelectionRev1.countText == "2 / 2")

        // Preview truncation collapses newlines and respects 145-char cap
        let longText = String(repeating: "Word ", count: 40) + "\nTail"
        let preview = SentenceQueueBuilder.previewText(for: longText)
        #expect(preview.count == 143) // 142 prefix + "…"
        #expect(preview.hasSuffix("…"))
        #expect(!preview.contains("\n"))

        // Empty and out-of-range active counts
        #expect(SentenceQueueBuilder.countText(activeIndex: nil, totalCount: 0) == "0 / 0")
        #expect(SentenceQueueBuilder.countText(activeIndex: nil, totalCount: 5) == "0 / 5")
        #expect(SentenceQueueBuilder.countText(activeIndex: 9, totalCount: 5) == "0 / 5")
    }
}
