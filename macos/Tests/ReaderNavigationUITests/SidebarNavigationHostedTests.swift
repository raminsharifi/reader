import AppKit
import Foundation
import Observation
import ReaderCore
import ReaderDesign
@testable import ReaderNavigationUI
import SwiftUI
import Testing

@Suite("ReaderNavigationUI Hosted Sidebar, Metadata, TOC, Bookmarks & Search", .serialized)
@MainActor
struct SidebarNavigationHostedTests {
    @Observable
    @MainActor
    fileprivate final class SidebarHostModel {
        var presentation: DocumentNavigationPresentation
        var selectedTab: ReaderSidebarTab
        var searchQuery: String
        var theme: ReaderTheme

        init(
            presentation: DocumentNavigationPresentation,
            selectedTab: ReaderSidebarTab = .contents,
            searchQuery: String = "",
            theme: ReaderTheme = .dark
        ) {
            self.presentation = presentation
            self.selectedTab = selectedTab
            self.searchQuery = searchQuery
            self.theme = theme
        }
    }

    private struct SidebarHostView: View {
        @Bindable var model: SidebarHostModel
        let actions: DocumentNavigationActions

        var body: some View {
            DocumentNavigationSidebarView(
                presentation: model.presentation,
                selectedTab: $model.selectedTab,
                searchQuery: $model.searchQuery,
                actions: actions
            )
            .readerTheme(model.theme)
        }
    }

    private static func sampleDocument(coverData: Data? = nil) -> OpenedDocument {
        let sections = [
            DocumentSection(
                index: 0,
                title: "Prologue",
                chunks: [SpeechChunk(index: 0, text: "Opening line.")]
            ),
            DocumentSection(
                index: 1,
                title: "Chapter 1",
                chunks: [
                    SpeechChunk(index: 0, text: "First sentence."),
                    SpeechChunk(index: 1, text: "Second sentence."),
                ]
            ),
            DocumentSection(
                index: 2,
                title: "Chapter 2",
                chunks: [
                    SpeechChunk(index: 0, text: "Repeated anchor sentence."),
                    SpeechChunk(index: 1, text: "Repeated anchor sentence."),
                    SpeechChunk(index: 2, text: "Final sentence."),
                ]
            ),
        ]
        let toc = [
            TOCEntry(
                title: "Part I",
                sectionIndex: 0,
                level: 0,
                children: [
                    TOCEntry(title: "Notes", sectionIndex: 1, level: 1),
                    TOCEntry(title: "Notes", sectionIndex: 2, level: 1),
                ]
            ),
            TOCEntry(title: "Epilogue", sectionIndex: 2, level: 0),
        ]
        let bookmarks = [
            BookmarkEntry(sectionIndex: 1, chunkIndex: 1, label: "Favorite Quote"),
            BookmarkEntry(sectionIndex: 2, chunkIndex: 2, label: "Favorite Quote"),
        ]
        let entry = LibraryEntry(
            filePath: "/books/sample.epub",
            title: "The Ocean Reader",
            author: "Ada Lovelace",
            format: .epub,
            lastSectionIndex: 1,
            lastChunkIndex: 1,
            totalSections: sections.count,
            bookmarks: bookmarks
        )
        return OpenedDocument(
            id: DocumentID(rawValue: 10),
            path: "/books/sample.epub",
            title: "The Ocean Reader",
            author: "Ada Lovelace",
            publisher: "Analytical Press",
            format: .epub,
            coverImageData: coverData,
            sections: sections,
            toc: toc,
            entry: entry
        )
    }

    @Test("A live or injected motion preference suppresses navigation springs and animated scrolling")
    func navigationMotionPreferences() {
        for injected in [false, true] {
            for system in [false, true] {
                let motion = NavigationMotion(
                    preferences: ReaderAccessibilityPreferences(reduceMotion: injected),
                    systemReduceMotion: system
                )
                #expect((motion.glide == nil) == (system || injected))
                #expect((motion.response == nil) == (system || injected))
                #expect((motion.scroll == nil) == (system || injected))
            }
        }
    }

    @Test("Rapid tab presses commit immediately without animating the selection binding", arguments: [false, true])
    func tabAnimationIsLocal(reduced: Bool) throws {
        let presentation = DocumentNavigationPresentation(
            document: Self.sampleDocument(),
            position: ReadingPosition(sectionIndex: 1, chunkIndex: 0)
        )
        let model = SidebarHostModel(presentation: presentation)
        var animatedWrites: [ReaderSidebarTab] = []
        let selection = Binding<ReaderSidebarTab>(
            get: { model.selectedTab },
            set: { tab, transaction in
                if transaction.animation != nil { animatedWrites.append(tab) }
                model.selectedTab = tab
            }
        )
        let style = ReaderThemeStyle(theme: .light, accessibility: .init(reduceMotion: reduced))
        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: DocumentNavigationSidebarView(
                presentation: presentation,
                selectedTab: selection,
                searchQuery: .constant("")
            ).readerThemeStyle(style)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        for tab in [ReaderSidebarTab.search, .bookmarks, .contents] {
            let identifier = ReaderNavigationAccessibilityID.tabButton(tab)
            let button = try #require(HostedTestHelpers.findElement(in: hosting, identifier: identifier))
            #expect(HostedTestHelpers.performAccessibilityPress(on: button))
            #expect(model.selectedTab == tab)
            hosting.layoutSubtreeIfNeeded()
            let selected = try #require(HostedTestHelpers.findElement(in: hosting, identifier: identifier))
            #expect(HostedTestHelpers.isAccessibilitySelected(selected))
        }
        #expect(animatedWrites.isEmpty)
    }

    @Test("BookMetadataCardView renders empty state, valid cover image, and corrupt cover fallback")
    func hostedMetadataCardCoverAndFallback() throws {
        // 1. Empty state (no open document)
        let (emptyWindow, emptyHost) = HostedTestHelpers.makeHostedWindow(
            rootView: BookMetadataCardView(metadata: nil).readerTheme(.dark),
            size: NSSize(width: 300, height: 140)
        )
        defer { HostedTestHelpers.closeWindow(emptyWindow) }
        let emptyCard = try #require(
            HostedTestHelpers.findElement(in: emptyHost, identifier: ReaderNavigationAccessibilityID.metadataCard)
        )
        let emptySummary = HostedTestHelpers.accessibilityLabel(of: emptyCard) ?? ""
        #expect(emptySummary.contains("No document open"))

        // 2. Valid PNG cover image
        let pngData = try HostedTestHelpers.makeTestPNGData(width: 40, height: 60)
        let validMeta = BookMetadataPresentation(document: Self.sampleDocument(coverData: pngData), currentSectionIndex: 1)
        let (coverWindow, coverHost) = HostedTestHelpers.makeHostedWindow(
            rootView: BookMetadataCardView(metadata: validMeta).readerTheme(.light),
            size: NSSize(width: 300, height: 140)
        )
        defer { HostedTestHelpers.closeWindow(coverWindow) }
        let coverCard = try #require(
            HostedTestHelpers.findElement(in: coverHost, identifier: ReaderNavigationAccessibilityID.metadataCard)
        )
        let coverSummary = HostedTestHelpers.accessibilityLabel(of: coverCard) ?? ""
        #expect(coverSummary.contains("The Ocean Reader"))
        #expect(coverSummary.contains("Ada Lovelace"))
        #expect(coverSummary.contains("EPUB · 3 chapters"))
        #expect(coverSummary.contains("Chapter 2 of 3"))

        // 3. Corrupt cover bytes safely fall back without crashing
        let corruptMeta = BookMetadataPresentation(
            document: Self.sampleDocument(coverData: Data([0x00, 0xFF, 0x42])),
            currentSectionIndex: 0
        )
        let (corruptWindow, corruptHost) = HostedTestHelpers.makeHostedWindow(
            rootView: BookMetadataCardView(metadata: corruptMeta).readerTheme(.sepia),
            size: NSSize(width: 300, height: 140)
        )
        defer { HostedTestHelpers.closeWindow(corruptWindow) }
        let corruptCard = try #require(
            HostedTestHelpers.findElement(in: corruptHost, identifier: ReaderNavigationAccessibilityID.metadataCard)
        )
        #expect((HostedTestHelpers.accessibilityLabel(of: corruptCard) ?? "").contains("The Ocean Reader"))
    }

    @Test("Hosted TOC dispatches exact section indices for repeated titles, disclosure toggling, and step buttons")
    func hostedTOCNavigationDisclosureAndStepping() async throws {
        var selectedSections: [Int] = []
        var steppedDeltas: [Int] = []
        let doc = Self.sampleDocument()
        let presentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 1, chunkIndex: 0)
        )
        let model = SidebarHostModel(presentation: presentation, selectedTab: .contents)
        let actions = DocumentNavigationActions(
            onSelectSection: { selectedSections.append($0) },
            onStepSection: { steppedDeltas.append($0) }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: actions)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // All 4 rows are visible initially (depth-0 parent [0] is expanded by default)
        let firstNotesRow = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 0]))
            )
        )
        let secondNotesRow = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 1]))
            )
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(firstNotesRow))
        #expect(!HostedTestHelpers.isAccessibilitySelected(secondNotesRow))

        // Activating the second repeated "Notes" entry jumps to section 2 (not section 1)
        #expect(HostedTestHelpers.performAccessibilityPress(on: secondNotesRow))
        #expect(selectedSections == [2])

        // Collapse parent [0] via disclosure control and verify child rows hide
        let disclosure = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocDisclosure(TOCNodeID(path: [0]))
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: disclosure))
        let collapsed = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 0]))
            ) == nil
        }
        #expect(collapsed)

        // Expand parent [0] again and verify children reappear
        let disclosureAgain = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocDisclosure(TOCNodeID(path: [0]))
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: disclosureAgain))
        let expanded = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 1]))
            ) != nil
        }
        #expect(expanded)

        // Step previous and next buttons fire exact deltas
        let prevButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocPreviousButton)
        )
        let nextButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocNextButton)
        )
        #expect(HostedTestHelpers.isAccessibilityEnabled(prevButton))
        #expect(HostedTestHelpers.isAccessibilityEnabled(nextButton))
        #expect(HostedTestHelpers.performAccessibilityPress(on: prevButton))
        #expect(HostedTestHelpers.performAccessibilityPress(on: nextButton))
        #expect(steppedDeltas == [-1, 1])

        // At section 0 with empty TOC, empty state renders and Previous button is disabled
        model.presentation = DocumentNavigationPresentation(
            documentID: DocumentID(rawValue: 99),
            metadata: BookMetadataPresentation(title: "No Outline", format: .pdf, sectionCount: 1, currentSectionIndex: 0),
            toc: [],
            currentPosition: ReadingPosition(sectionIndex: 0, chunkIndex: 0),
            canNavigatePreviousSection: false,
            canNavigateNextSection: false
        )
        let emptyShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocEmptyState
            ) != nil
        }
        #expect(emptyShown)
        let disabledPrev = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocPreviousButton)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(disabledPrev))
    }

    @Test("Hosted bookmarks support jump, add, remove, VoiceOver custom removal, error banner, and empty state")
    func hostedBookmarksAddJumpRemoveAndStates() async throws {
        var jumpedPositions: [ReadingPosition] = []
        var removedPositions: [ReadingPosition] = []
        var addCount = 0

        let doc = Self.sampleDocument()
        let model = SidebarHostModel(
            presentation: DocumentNavigationPresentation(
                document: doc,
                position: ReadingPosition(sectionIndex: 1, chunkIndex: 1)
            ),
            selectedTab: .bookmarks
        )
        let actions = DocumentNavigationActions(
            onJumpToBookmark: { jumpedPositions.append($0) },
            onAddBookmark: { addCount += 1 },
            onRemoveBookmark: { removedPositions.append($0) }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: actions)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // Add button invokes onAddBookmark
        let addButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksAddButton)
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: addButton))
        #expect(addCount == 1)

        // Two bookmarks with identical labels ("Favorite Quote") jump to distinct coordinates
        let firstID = BookmarkItemID(position: ReadingPosition(sectionIndex: 1, chunkIndex: 1), occurrenceIndex: 0)
        let secondID = BookmarkItemID(position: ReadingPosition(sectionIndex: 2, chunkIndex: 2), occurrenceIndex: 0)

        let firstRow = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarkRow(firstID))
        )
        let secondRow = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarkRow(secondID))
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(firstRow))
        #expect(!HostedTestHelpers.isAccessibilitySelected(secondRow))

        #expect(HostedTestHelpers.performAccessibilityPress(on: secondRow))
        #expect(jumpedPositions == [ReadingPosition(sectionIndex: 2, chunkIndex: 2)])

        // Inline remove button invokes onRemoveBookmark with exact ReadingPosition
        let removeSecond = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRemoveButton(secondID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: removeSecond))
        #expect(removedPositions == [ReadingPosition(sectionIndex: 2, chunkIndex: 2)])

        // VoiceOver custom action "Remove Bookmark" on first row invokes onRemoveBookmark with first coordinate
        let customActions = HostedTestHelpers.accessibilityCustomActions(of: firstRow)
        let voRemove = try #require(customActions.first { $0.name == "Remove Bookmark" })
        #expect(voRemove.handler?() == true)
        #expect(removedPositions == [
            ReadingPosition(sectionIndex: 2, chunkIndex: 2),
            ReadingPosition(sectionIndex: 1, chunkIndex: 1),
        ])

        // Mutation loading disables add/remove and error banner surfaces error message
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 1, chunkIndex: 1),
            bookmarks: [],
            isMutatingBookmarks: true,
            bookmarkErrorMessage: "Could not persist bookmark."
        )
        let emptyAndErrorShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksEmptyState) != nil
                && HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksErrorBanner) != nil
        }
        #expect(emptyAndErrorShown)
        let disabledAdd = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.bookmarksAddButton)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(disabledAdd))
    }

    @Test("Hosted search handles idle, loading, error+retry, empty results, repeated hits, and tab switching")
    func hostedSearchLifecycleAndExactHitCoordinates() async throws {
        var submittedQueries: [String] = []
        var clearCount = 0
        var selectedHits: [SearchHit] = []

        let doc = Self.sampleDocument()
        let model = SidebarHostModel(
            presentation: DocumentNavigationPresentation(
                document: doc,
                position: ReadingPosition(sectionIndex: 0, chunkIndex: 0),
                search: .idle
            ),
            selectedTab: .contents,
            searchQuery: "  anchor  "
        )
        let actions = DocumentNavigationActions(
            onSubmitSearch: { submittedQueries.append($0) },
            onClearSearch: { clearCount += 1 },
            onSelectSearchHit: { selectedHits.append($0) }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: actions)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // Switch from Contents tab to Search tab via tab bar button
        let searchTabButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tabButton(.search))
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: searchTabButton))
        let idleVisible = await HostedTestHelpers.pumpMainRunLoop {
            model.selectedTab == .search
                && HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchIdleState) != nil
        }
        #expect(idleVisible)

        // Submit trimmed query via Search button
        let submitButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton)
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: submitButton))
        #expect(submittedQueries == ["anchor"])

        // Loading state displays spinner and disables Search button
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loading(query: "anchor")
        )
        let loadingVisible = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchLoadingState) != nil
        }
        #expect(loadingVisible)
        let disabledSubmit = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(disabledSubmit))

        // Empty results state
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loaded(query: "anchor", hits: [])
        )
        let emptyVisible = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchEmptyState) != nil
        }
        #expect(emptyVisible)

        // Error state with Try Again button re-submitting failed query
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .failed(query: "anchor", message: "Backend disconnected.")
        )
        let errorVisible = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchRetryButton) != nil
        }
        #expect(errorVisible)
        let retryButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchRetryButton)
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: retryButton))
        #expect(submittedQueries == ["anchor", "anchor"])

        // Loaded hits with repeated identical snippets at distinct chunk coordinates
        let hits = [
            SearchHit(sectionIndex: 2, sectionTitle: "Chapter 2", chunkIndex: 0, snippet: "Repeated anchor sentence."),
            SearchHit(sectionIndex: 2, sectionTitle: "Chapter 2", chunkIndex: 1, snippet: "Repeated anchor sentence."),
        ]
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loaded(query: "anchor", hits: hits)
        )
        let secondHitID = SearchHitID(position: ReadingPosition(sectionIndex: 2, chunkIndex: 1), resultIndex: 1)
        let hitsVisible = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(secondHitID)
            ) != nil
        }
        #expect(hitsVisible)

        let secondHitRow = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(secondHitID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: secondHitRow))
        #expect(selectedHits == [hits[1]])
        #expect(selectedHits.first?.sectionIndex == 2)
        #expect(selectedHits.first?.chunkIndex == 1)

        // Clear button clears injected searchQuery binding and calls onClearSearch
        let clearButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchClearButton)
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: clearButton))
        #expect(model.searchQuery.isEmpty)
        #expect(clearCount == 1)

        // Single match uses singular "1 match" status and whitespace-only query disables Submit
        model.searchQuery = "   "
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loaded(query: "opening", hits: [hits[0]])
        )
        let singularShown = await HostedTestHelpers.pumpMainRunLoop {
            guard let status = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.searchStatusLabel
            ) else {
                return false
            }
            return HostedTestHelpers.accessibilityLabel(of: status) == "1 match"
        }
        #expect(singularShown)
        let whitespaceDisabledSubmit = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(whitespaceDisabledSubmit))

        // No-document presentation disables search controls and renders empty guidance
        model.presentation = .empty
        let disabledIdleShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchIdleState) != nil
        }
        #expect(disabledIdleShown)
        let disabledField = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchField)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(disabledField))
    }

    @Test("Hosted TOC auto-expands deep active ancestors, resets across empty TOC document switch, and exposes VoiceOver disclosure actions")
    func hostedTOCDeepAutoExpandDocumentResetAndVoiceOverActions() async throws {
        let deepTOC: [TOCEntry] = [
            TOCEntry(
                title: "Part I",
                sectionIndex: 0,
                level: 0,
                children: [
                    TOCEntry(
                        title: "Subpart A",
                        sectionIndex: 1,
                        level: 1,
                        children: [
                            TOCEntry(title: "Deep Section", sectionIndex: 2, level: 2),
                        ]
                    ),
                ]
            ),
        ]
        let docA = OpenedDocument(
            id: DocumentID(rawValue: 101),
            path: "/books/deep.epub",
            title: "Deep Book",
            format: .epub,
            sections: [
                DocumentSection(index: 0, title: "Part I"),
                DocumentSection(index: 1, title: "Subpart A"),
                DocumentSection(index: 2, title: "Deep Section"),
            ],
            toc: deepTOC,
            entry: LibraryEntry(filePath: "/books/deep.epub", title: "Deep Book", format: .epub, totalSections: 3)
        )

        let model = SidebarHostModel(
            presentation: DocumentNavigationPresentation(document: docA, position: ReadingPosition(sectionIndex: 0, chunkIndex: 0)),
            selectedTab: .contents
        )
        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: .none)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // Initially depth-0 ("Part I") is expanded, depth-1 ("Subpart A") is collapsed, so depth-2 ("Deep Section") is hidden
        let deepID = TOCNodeID(path: [0, 0, 0])
        #expect(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocRow(deepID)) == nil
        )

        // Moving active section to index 2 auto-expands [0, 0] and selects [0, 0, 0]
        model.presentation = DocumentNavigationPresentation(
            document: docA,
            position: ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        )
        let deepRevealed = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocRow(deepID)) != nil
        }
        #expect(deepRevealed)
        let deepRow = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocRow(deepID))
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(deepRow))

        // VoiceOver custom action "Collapse" on parent [0, 0] collapses its child [0, 0, 0]
        let parentRow = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 0]))
            )
        )
        let collapseAction = try #require(
            HostedTestHelpers.accessibilityCustomActions(of: parentRow).first { $0.name == "Collapse" }
        )
        #expect(collapseAction.handler?() == true)
        let collapsedViaVO = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocRow(deepID)) == nil
        }
        #expect(collapsedViaVO)

        // Switching through an empty-TOC document to a new document cleanly resets disclosure state to defaults
        model.presentation = .empty
        let emptyShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocEmptyState) != nil
        }
        #expect(emptyShown)

        let docC = OpenedDocument(
            id: DocumentID(rawValue: 202),
            path: "/books/fresh.epub",
            title: "Fresh Book",
            format: .epub,
            sections: docA.sections,
            toc: deepTOC,
            entry: LibraryEntry(filePath: "/books/fresh.epub", title: "Fresh Book", format: .epub, totalSections: 3)
        )
        model.presentation = DocumentNavigationPresentation(
            document: docC,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 0)
        )
        let resetApplied = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0, 0]))
            ) != nil
        }
        #expect(resetApplied)
        #expect(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.tocRow(deepID)) == nil
        )
    }

    @Observable
    @MainActor
    fileprivate final class StandaloneBookmarksHostModel {
        var documentID: DocumentID?
        var bookmarks: [BookmarkEntry]

        init(documentID: DocumentID?, bookmarks: [BookmarkEntry]) {
            self.documentID = documentID
            self.bookmarks = bookmarks
        }
    }

    private struct StandaloneBookmarksHostView: View {
        @Bindable var model: StandaloneBookmarksHostModel
        let onJump: @MainActor @Sendable (ReadingPosition) -> Void
        let onRemove: @MainActor @Sendable (ReadingPosition) -> Void

        var body: some View {
            DocumentBookmarksView(
                documentID: model.documentID,
                bookmarks: model.bookmarks,
                format: .epub,
                currentPosition: nil,
                canAddBookmark: true,
                onJump: onJump,
                onRemove: onRemove
            )
            .readerTheme(.dark)
        }
    }

    @Test("Switching books with identical bookmark coordinates clears focus and prevents unintended Delete removal")
    func hostedBookmarkDocumentSwitchPreventsUnintendedDeletion() async throws {
        let sharedCoord = ReadingPosition(sectionIndex: 1, chunkIndex: 1)
        let secondCoord = ReadingPosition(sectionIndex: 2, chunkIndex: 2)
        let sharedBookmarkID = BookmarkItemID(position: sharedCoord, occurrenceIndex: 0)

        let docA = OpenedDocument(
            id: DocumentID(rawValue: 501),
            path: "/books/book-a.epub",
            title: "Book A",
            format: .epub,
            sections: Self.sampleDocument().sections,
            toc: Self.sampleDocument().toc,
            entry: LibraryEntry(
                filePath: "/books/book-a.epub",
                title: "Book A",
                format: .epub,
                totalSections: 3,
                bookmarks: [
                    BookmarkEntry(sectionIndex: sharedCoord.sectionIndex, chunkIndex: sharedCoord.chunkIndex, label: "Book A Passage"),
                    BookmarkEntry(sectionIndex: secondCoord.sectionIndex, chunkIndex: secondCoord.chunkIndex, label: "Book A Second"),
                ]
            )
        )
        let docB = OpenedDocument(
            id: DocumentID(rawValue: 502),
            path: "/books/book-b.epub",
            title: "Book B",
            format: .epub,
            sections: Self.sampleDocument().sections,
            toc: Self.sampleDocument().toc,
            entry: LibraryEntry(
                filePath: "/books/book-b.epub",
                title: "Book B",
                format: .epub,
                totalSections: 3,
                bookmarks: [
                    BookmarkEntry(sectionIndex: sharedCoord.sectionIndex, chunkIndex: sharedCoord.chunkIndex, label: "Book B Passage"),
                    BookmarkEntry(sectionIndex: secondCoord.sectionIndex, chunkIndex: secondCoord.chunkIndex, label: "Book B Second"),
                ]
            )
        )

        // Part A: Sidebar host switching from Book A -> Book B at identical bookmark coordinates
        var sidebarJumps: [ReadingPosition] = []
        var sidebarRemovals: [ReadingPosition] = []
        let sidebarModel = SidebarHostModel(
            presentation: DocumentNavigationPresentation(document: docA, position: sharedCoord),
            selectedTab: .bookmarks
        )
        let sidebarActions = DocumentNavigationActions(
            onJumpToBookmark: { sidebarJumps.append($0) },
            onRemoveBookmark: { sidebarRemovals.append($0) }
        )
        let (sidebarWindow, sidebarHosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: sidebarModel, actions: sidebarActions)
        )
        defer { HostedTestHelpers.closeWindow(sidebarWindow) }

        // Press Book A's shared-coordinate bookmark row to focus the list and row, then confirm Delete works in Book A
        let rowA = try #require(
            HostedTestHelpers.findElement(
                in: sidebarHosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRow(sharedBookmarkID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: rowA))
        #expect(sidebarJumps == [sharedCoord])
        HostedTestHelpers.focusHostingView(sidebarHosting, in: sidebarWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 51, characters: String(KeyEquivalent.delete.character), to: sidebarWindow)
        #expect(sidebarRemovals == [sharedCoord])
        sidebarRemovals.removeAll()
        sidebarJumps.removeAll()

        // Switch to Book B which has a bookmark at the exact same ReadingPosition(1, 1)
        sidebarModel.presentation = DocumentNavigationPresentation(document: docB, position: sharedCoord)
        let bookBShown = await HostedTestHelpers.pumpMainRunLoop {
            guard let row = HostedTestHelpers.findElement(
                in: sidebarHosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRow(sharedBookmarkID)
            ) else {
                return false
            }
            return (HostedTestHelpers.accessibilityLabel(of: row) ?? "").contains("Book B Passage")
        }
        #expect(bookBShown)

        // Pressing Delete, Forward Delete, or Return without focusing a Book B row must NOT delete or jump Book B
        HostedTestHelpers.focusHostingView(sidebarHosting, in: sidebarWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 51, characters: String(KeyEquivalent.delete.character), to: sidebarWindow)
        #expect(sidebarRemovals.isEmpty, "after delete")
        #expect(sidebarJumps.isEmpty, "after delete jump")
        HostedTestHelpers.sendKeyPress(keyCode: 117, characters: String(KeyEquivalent.deleteForward.character), to: sidebarWindow)
        #expect(sidebarRemovals.isEmpty, "after forward delete")
        #expect(sidebarJumps.isEmpty, "after forward delete jump")
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: sidebarWindow)
        #expect(sidebarRemovals.isEmpty, "after return remove")
        #expect(sidebarJumps.isEmpty, "after return jump")

        // Explicitly focusing a row in Book B re-enables Delete on Book B
        let rowB = try #require(
            HostedTestHelpers.findElement(
                in: sidebarHosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRow(sharedBookmarkID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: rowB))
        HostedTestHelpers.focusHostingView(sidebarHosting, in: sidebarWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 51, characters: String(KeyEquivalent.delete.character), to: sidebarWindow)
        #expect(sidebarRemovals == [sharedCoord])

        // Part B: Standalone DocumentBookmarksView (without external .id wrapper) also scopes focus to documentID
        var standaloneRemovals: [ReadingPosition] = []
        let standaloneModel = StandaloneBookmarksHostModel(
            documentID: docA.id,
            bookmarks: docA.entry.bookmarks
        )
        let (standaloneWindow, standaloneHosting) = HostedTestHelpers.makeHostedWindow(
            rootView: StandaloneBookmarksHostView(
                model: standaloneModel,
                onJump: { _ in },
                onRemove: { standaloneRemovals.append($0) }
            )
        )
        defer { HostedTestHelpers.closeWindow(standaloneWindow) }

        let standaloneRowA = try #require(
            HostedTestHelpers.findElement(
                in: standaloneHosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRow(sharedBookmarkID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: standaloneRowA))
        HostedTestHelpers.focusHostingView(standaloneHosting, in: standaloneWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 51, characters: String(KeyEquivalent.delete.character), to: standaloneWindow)
        #expect(standaloneRemovals == [sharedCoord])
        standaloneRemovals.removeAll()

        // Switch documentID on the same view instance to Book B with identical coordinates
        standaloneModel.documentID = docB.id
        standaloneModel.bookmarks = docB.entry.bookmarks
        let standaloneSwitched = await HostedTestHelpers.pumpMainRunLoop {
            guard let row = HostedTestHelpers.findElement(
                in: standaloneHosting,
                identifier: ReaderNavigationAccessibilityID.bookmarkRow(sharedBookmarkID)
            ) else {
                return false
            }
            return (HostedTestHelpers.accessibilityLabel(of: row) ?? "").contains("Book B Passage")
        }
        #expect(standaloneSwitched)

        HostedTestHelpers.focusHostingView(standaloneHosting, in: standaloneWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 51, characters: String(KeyEquivalent.delete.character), to: standaloneWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 117, characters: String(KeyEquivalent.deleteForward.character), to: standaloneWindow)
        #expect(standaloneRemovals.isEmpty, "standalone after switch")

        // Part C: Search hit focus is also scoped to documentID across same-coordinate book switches
        let hitA = SearchHit(sectionIndex: 2, sectionTitle: "Book A Ch 2", chunkIndex: 0, snippet: "Shared anchor A.")
        let hitB = SearchHit(sectionIndex: 2, sectionTitle: "Book B Ch 2", chunkIndex: 0, snippet: "Shared anchor B.")
        let sharedHitID = SearchHitID(position: hitA.position, resultIndex: 0)
        var searchSelections: [SearchHit] = []
        let searchSwitchModel = SidebarHostModel(
            presentation: DocumentNavigationPresentation(
                document: docA,
                position: .start,
                search: .loaded(query: "anchor", hits: [hitA])
            ),
            selectedTab: .search,
            searchQuery: "anchor"
        )
        let (searchWindow, searchHosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(
                model: searchSwitchModel,
                actions: DocumentNavigationActions(onSelectSearchHit: { searchSelections.append($0) })
            )
        )
        defer { HostedTestHelpers.closeWindow(searchWindow) }

        let hitRowA = try #require(
            HostedTestHelpers.findElement(
                in: searchHosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(sharedHitID)
            )
        )
        #expect(HostedTestHelpers.performAccessibilityPress(on: hitRowA))
        #expect(searchSelections == [hitA])
        HostedTestHelpers.focusHostingView(searchHosting, in: searchWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: searchWindow)
        #expect(searchSelections == [hitA, hitA])
        searchSelections.removeAll()

        // Switch to Book B with a search hit at the identical coordinate (2, 0)#0
        searchSwitchModel.presentation = DocumentNavigationPresentation(
            document: docB,
            position: .start,
            search: .loaded(query: "anchor", hits: [hitB])
        )
        let bookBHitShown = await HostedTestHelpers.pumpMainRunLoop {
            guard let row = HostedTestHelpers.findElement(
                in: searchHosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(sharedHitID)
            ) else {
                return false
            }
            return (HostedTestHelpers.accessibilityLabel(of: row) ?? "").contains("Shared anchor B.")
        }
        #expect(bookBHitShown)

        HostedTestHelpers.focusHostingView(searchHosting, in: searchWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: searchWindow)
        HostedTestHelpers.sendKeyPress(keyCode: 49, characters: " ", to: searchWindow)
        #expect(searchSelections.isEmpty)
    }

    @Test("Retained search hits are non-actionable while disabled during opening and Return submission respects loading policy")
    func hostedSearchDisabledRetainedHitsAndLoadingSubmitPolicy() async throws {
        var submittedQueries: [String] = []
        var clearCount = 0
        var selectedHits: [SearchHit] = []

        let doc = Self.sampleDocument()
        let hits = [
            SearchHit(sectionIndex: 2, sectionTitle: "Chapter 2", chunkIndex: 0, snippet: "Repeated anchor sentence."),
            SearchHit(sectionIndex: 2, sectionTitle: "Chapter 2", chunkIndex: 1, snippet: "Repeated anchor sentence."),
        ]
        let hit0ID = SearchHitID(position: hits[0].position, resultIndex: 0)
        let hit1ID = SearchHitID(position: hits[1].position, resultIndex: 1)

        let model = SidebarHostModel(
            presentation: DocumentNavigationPresentation(
                document: doc,
                position: .start,
                search: .loaded(query: "anchor", hits: hits),
                isOpening: false
            ),
            selectedTab: .search,
            searchQuery: "anchor"
        )
        let actions = DocumentNavigationActions(
            onSubmitSearch: { submittedQueries.append($0) },
            onClearSearch: { clearCount += 1 },
            onSelectSearchHit: { selectedHits.append($0) }
        )

        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: actions)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        // Control check while enabled: accessibility press, keyboard activation, and Return submission all work
        let enabledHit0 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchHitRow(hit0ID))
        )
        #expect(HostedTestHelpers.isAccessibilityEnabled(enabledHit0))
        #expect(HostedTestHelpers.performAccessibilityPress(on: enabledHit0))
        #expect(selectedHits == [hits[0]])

        HostedTestHelpers.focusHostingView(hosting, in: window)
        HostedTestHelpers.sendKeyPress(keyCode: 125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), to: window)
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        #expect(selectedHits == [hits[0], hits[1]])

        let searchTextField = try #require(HostedTestHelpers.findTextFields(in: hosting).first)
        HostedTestHelpers.focusView(searchTextField, in: window)
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        #expect(submittedQueries == ["anchor"])

        // Reset counters and transition to opening state while retaining previous search hits (isSearchEnabled == false)
        selectedHits.removeAll()
        submittedQueries.removeAll()
        clearCount = 0
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loaded(query: "anchor", hits: hits),
            isOpening: true
        )

        let retainedHitsDisabled = await HostedTestHelpers.pumpMainRunLoop {
            guard let row0 = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(hit0ID)
            ),
            let row1 = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.searchHitRow(hit1ID)
            ) else {
                return false
            }
            return !HostedTestHelpers.isAccessibilityEnabled(row0)
                && !HostedTestHelpers.isAccessibilityEnabled(row1)
        }
        #expect(retainedHitsDisabled)

        let disabledHit0 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchHitRow(hit0ID))
        )
        let disabledHit1 = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchHitRow(hit1ID))
        )

        // Accessibility press, pointer click, and keyboard navigation/activation must all be ignored on retained hits
        HostedTestHelpers.performAccessibilityPress(on: disabledHit0)
        HostedTestHelpers.performAccessibilityPress(on: disabledHit1)
        HostedTestHelpers.performPointerClick(on: disabledHit0, in: window)
        HostedTestHelpers.performPointerClick(on: disabledHit1, in: window)
        if let disabledScroll = HostedTestHelpers.findScrollViews(in: hosting).first {
            HostedTestHelpers.focusView(disabledScroll, in: window)
        }
        HostedTestHelpers.sendKeyPress(keyCode: 125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), to: window)
        HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        HostedTestHelpers.sendKeyPress(keyCode: 49, characters: " ", to: window)
        #expect(selectedHits.isEmpty)
        #expect(submittedQueries.isEmpty)
        #expect(clearCount == 0)

        // Loading state: Return submission must align with disabled Search button (no duplicate onSubmit or onClear)
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loading(query: "anchor"),
            isOpening: false
        )
        let loadingShown = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchLoadingState) != nil
        }
        #expect(loadingShown)

        let loadingSubmitButton = try #require(
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchSubmitButton)
        )
        #expect(!HostedTestHelpers.isAccessibilityEnabled(loadingSubmitButton))

        if let fieldDuringLoad = HostedTestHelpers.findTextFields(in: hosting).first {
            HostedTestHelpers.focusView(fieldDuringLoad, in: window)
            HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        }
        #expect(submittedQueries.isEmpty)
        #expect(clearCount == 0)

        // Even with whitespace query while loading, Return must not spuriously clear
        model.searchQuery = "   "
        HostedTestHelpers.spinMainRunLoop(cycles: 2)
        if let fieldDuringLoad = HostedTestHelpers.findTextFields(in: hosting).first {
            HostedTestHelpers.focusView(fieldDuringLoad, in: window)
            HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        }
        #expect(submittedQueries.isEmpty)
        #expect(clearCount == 0)

        // Once loading finishes, Return submits again
        model.searchQuery = "whale"
        model.presentation = DocumentNavigationPresentation(
            document: doc,
            position: .start,
            search: .loaded(query: "anchor", hits: hits),
            isOpening: false
        )
        let finishedLoading = await HostedTestHelpers.pumpMainRunLoop {
            HostedTestHelpers.findElement(in: hosting, identifier: ReaderNavigationAccessibilityID.searchHitRow(hit0ID)) != nil
        }
        #expect(finishedLoading)
        if let fieldAfterLoad = HostedTestHelpers.findTextFields(in: hosting).first {
            HostedTestHelpers.focusView(fieldAfterLoad, in: window)
            HostedTestHelpers.sendKeyPress(keyCode: 36, characters: "\r", to: window)
        }
        #expect(submittedQueries == ["whale"])
    }

    @Test("Hosted TOC expands and scrolls a long offscreen nested destination into visible viewport")
    func hostedTOCLongOffscreenNestedDestinationScrollsIntoView() async throws {
        // Build a 45-section document with 30 depth-1 chapters under Part I (so chapter 29 is far offscreen)
        // and a collapsed nested depth-2 -> depth-3 destination inside chapter 29.
        let totalSections = 45
        let sections = (0..<totalSections).map { idx in
            DocumentSection(
                index: idx,
                title: "Section \(idx)",
                chunks: [SpeechChunk(index: 0, text: "Text for section \(idx).")]
            )
        }

        let targetSectionIndex = 32
        var partIChildren: [TOCEntry] = []
        for chapterIdx in 0..<30 {
            if chapterIdx == 28 {
                partIChildren.append(
                    TOCEntry(
                        title: "Chapter 29 (Collapsed Parent)",
                        sectionIndex: 29,
                        level: 1,
                        children: [
                            TOCEntry(
                                title: "Subchapter 29.1",
                                sectionIndex: 31,
                                level: 2,
                                children: [
                                    TOCEntry(
                                        title: "Deep Offscreen Destination",
                                        sectionIndex: targetSectionIndex,
                                        level: 3
                                    ),
                                ]
                            ),
                        ]
                    )
                )
            } else {
                partIChildren.append(
                    TOCEntry(title: "Chapter \(chapterIdx + 1)", sectionIndex: chapterIdx + 1, level: 1)
                )
            }
        }
        let longTOC: [TOCEntry] = [
            TOCEntry(title: "Part I", sectionIndex: 0, level: 0, children: partIChildren),
            TOCEntry(title: "Part II", sectionIndex: 35, level: 0, children: [
                TOCEntry(title: "Appendix A", sectionIndex: 36, level: 1),
                TOCEntry(title: "Appendix B", sectionIndex: 40, level: 1),
            ]),
        ]

        let longDoc = OpenedDocument(
            id: DocumentID(rawValue: 801),
            path: "/books/long-toc.epub",
            title: "Long Treatise",
            format: .epub,
            sections: sections,
            toc: longTOC,
            entry: LibraryEntry(
                filePath: "/books/long-toc.epub",
                title: "Long Treatise",
                format: .epub,
                totalSections: totalSections
            )
        )

        let model = SidebarHostModel(
            presentation: DocumentNavigationPresentation(
                document: longDoc,
                position: ReadingPosition(sectionIndex: 0, chunkIndex: 0)
            ),
            selectedTab: .contents
        )
        let style = ReaderThemeStyle(
            theme: .dark,
            fontSize: 16,
            accessibility: ReaderAccessibilityPreferences(reduceMotion: true)
        )

        // Host with compact viewport so chapter 29 and its nested destination are far offscreen
        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: .none)
                .readerThemeStyle(style),
            size: NSSize(width: 320, height: 340)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        let deepTargetID = TOCNodeID(path: [0, 28, 0, 0])
        let scrollView = try #require(HostedTestHelpers.findScrollViews(in: hosting).first)

        // Initially at the top and the nested destination is collapsed/absent
        #expect(scrollView.documentVisibleRect.origin.y <= 1)
        #expect(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(deepTargetID)
            ) == nil
        )

        // Move active section to the deeply nested offscreen destination (section 32)
        model.presentation = DocumentNavigationPresentation(
            document: longDoc,
            position: ReadingPosition(sectionIndex: targetSectionIndex, chunkIndex: 0)
        )

        let destinationScrolledIntoView = await HostedTestHelpers.pumpMainRunLoop(timeout: 3.0) {
            guard let targetRow = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(deepTargetID)
            ) else {
                return false
            }
            let viewportScreenRect = HostedTestHelpers.screenFrame(of: scrollView)
            let rowScreenRect = HostedTestHelpers.accessibilityFrame(of: targetRow)
            return scrollView.documentVisibleRect.origin.y > 100
                && rowScreenRect.height > 0
                && viewportScreenRect.intersects(rowScreenRect)
        }
        #expect(destinationScrolledIntoView)

        let targetRow = try #require(
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(deepTargetID)
            )
        )
        #expect(HostedTestHelpers.isAccessibilitySelected(targetRow))
        #expect(scrollView.documentVisibleRect.origin.y > 100)
        let viewportRect = HostedTestHelpers.screenFrame(of: scrollView)
        let rowRect = HostedTestHelpers.accessibilityFrame(of: targetRow)
        #expect(viewportRect.intersects(rowRect))

        // Switching to a second long document whose initial active section is a deep offscreen nested node
        // also expands and scrolls that destination into the visible viewport.
        let secondDoc = OpenedDocument(
            id: DocumentID(rawValue: 802),
            path: "/books/long-toc-2.epub",
            title: "Second Treatise",
            format: .epub,
            sections: sections,
            toc: longTOC,
            entry: LibraryEntry(
                filePath: "/books/long-toc-2.epub",
                title: "Second Treatise",
                format: .epub,
                totalSections: totalSections
            )
        )
        model.presentation = DocumentNavigationPresentation(
            document: secondDoc,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 0)
        )
        let resetToTop = await HostedTestHelpers.pumpMainRunLoop(timeout: 2.0) {
            HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(deepTargetID)
            ) == nil
                && scrollView.documentVisibleRect.origin.y <= 1
        }
        #expect(resetToTop)

        let thirdDoc = OpenedDocument(
            id: DocumentID(rawValue: 803),
            path: "/books/long-toc-3.epub",
            title: "Third Treatise",
            format: .epub,
            sections: sections,
            toc: longTOC,
            entry: LibraryEntry(
                filePath: "/books/long-toc-3.epub",
                title: "Third Treatise",
                format: .epub,
                totalSections: totalSections
            )
        )
        model.presentation = DocumentNavigationPresentation(
            document: thirdDoc,
            position: ReadingPosition(sectionIndex: targetSectionIndex, chunkIndex: 0)
        )
        let docSwitchScrolledIntoView = await HostedTestHelpers.pumpMainRunLoop(timeout: 3.0) {
            guard let row = HostedTestHelpers.findElement(
                in: hosting,
                identifier: ReaderNavigationAccessibilityID.tocRow(deepTargetID)
            ) else {
                return false
            }
            let currentScroll = HostedTestHelpers.findScrollViews(in: hosting).first ?? scrollView
            let viewportScreenRect = HostedTestHelpers.screenFrame(of: currentScroll)
            let rowScreenRect = HostedTestHelpers.accessibilityFrame(of: row)
            return currentScroll.documentVisibleRect.origin.y > 100
                && rowScreenRect.height > 0
                && viewportScreenRect.intersects(rowScreenRect)
        }
        #expect(docSwitchScrolledIntoView)
    }

    @Test("DocumentTOCView and DocumentNavigationPresentation default isPlaying to false and toggle live TOC playback state cleanly")
    func tocPlaybackWaveAnimationStateDefaultsToIdle() throws {
        let doc = Self.sampleDocument()
        let idlePresentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 0)
        )
        #expect(!idlePresentation.isPlaying)
        #expect(!DocumentNavigationPresentation.empty.isPlaying)

        let playingPresentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 0),
            isPlaying: true
        )
        #expect(playingPresentation.isPlaying)

        let openingPresentation = DocumentNavigationPresentation(
            document: doc,
            position: ReadingPosition(sectionIndex: 0, chunkIndex: 0),
            isOpening: true,
            isPlaying: true
        )
        #expect(!openingPresentation.isPlaying)

        let model = SidebarHostModel(presentation: idlePresentation, selectedTab: .contents)
        let (window, hosting) = HostedTestHelpers.makeHostedWindow(
            rootView: SidebarHostView(model: model, actions: .none),
            size: NSSize(width: 280, height: 420)
        )
        defer { HostedTestHelpers.closeWindow(window) }

        let activeRowID = ReaderNavigationAccessibilityID.tocRow(TOCNodeID(path: [0]))
        let idleRow = try #require(HostedTestHelpers.findElement(in: hosting, identifier: activeRowID))
        #expect(HostedTestHelpers.accessibilityLabel(of: idleRow)?.contains("Current") == true)

        model.presentation = playingPresentation
        HostedTestHelpers.spinMainRunLoop()
        let playingRow = try #require(HostedTestHelpers.findElement(in: hosting, identifier: activeRowID))
        #expect(HostedTestHelpers.accessibilityLabel(of: playingRow)?.contains("Current") == true)
    }
}
