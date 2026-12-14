import Foundation
import ReaderCore
import ReaderNavigationUI
import ReaderSidebarUI
import ReaderState
import Testing

extension ReaderSidebarUITestSuites {
@Suite("Document Navigation Adapter & Stale Callback Rejection", .serialized)
@MainActor
struct DocumentNavigationAndStaleRejectionTests {
    @Test("Projects active metadata, cover, TOC, bookmarks, and search state accurately and wires live actions")
    func activeMetadataNavigationBookmarksAndSearch() async throws {
        let coverData = try SidebarTestFixtures.makePNGData(red: 0.1, green: 0.6, blue: 0.4)
        let bookmark0 = BookmarkEntry(sectionIndex: 1, chunkIndex: 1, label: "Chapter Two — Second line")
        let searchHit = SearchHit(sectionIndex: 1, sectionTitle: "Chapter Two", chunkIndex: 0, snippet: "Found whale here.")

        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Moby-Dick",
                author: "Herman Melville",
                publisher: "Classic House",
                format: .epub,
                coverImageData: coverData,
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Chapter One", texts: ["Call me Ishmael.", "Some years ago."]),
                    SidebarTestFixtures.makeSection(index: 1, title: "Chapter Two", texts: ["Found whale here.", "Second line."]),
                ],
                bookmarks: [bookmark0]
            )
        }
        await backend.setSearchHandler { _ in
            SearchDocumentResult(hits: [searchHit])
        }

        let playback = SidebarMockPlayback()
        let model = AppModel(services: ReaderServices(backend: backend, playback: playback))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/moby.epub")

        let (presentation, snapshot) = ReaderDocumentNavigationAdapter.makePresentationAndSnapshot(from: model)
        #expect(presentation.documentID == model.document.activeDocument?.id)
        #expect(presentation.metadata?.title == "Moby-Dick")
        #expect(presentation.metadata?.author == "Herman Melville")
        #expect(presentation.metadata?.publisher == "Classic House")
        #expect(presentation.metadata?.coverImageData == coverData)
        #expect(presentation.metadata?.detailsText == "EPUB · 2 chapters")
        #expect(presentation.metadata?.sectionProgressText == "Chapter 1 of 2")
        #expect(presentation.toc.count == 2)
        #expect(presentation.bookmarks == [bookmark0])
        #expect(!presentation.canNavigatePreviousSection)
        #expect(presentation.canNavigateNextSection)
        #expect(presentation.canAddBookmark)
        #expect(presentation.isSearchEnabled)
        #expect(!presentation.isPlaying)
        #expect(!ReaderDocumentNavigationAdapter.isAudioPlaying(in: model))
        #expect(!ReaderSidebarShellCapabilities(appModel: model).isPlaying)

        let actions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshot)
        let queryBinding = ReaderDocumentNavigationAdapter.makeSearchQueryBinding(for: model, snapshot: snapshot)

        // TOC select section 1 -> navigates to (1, 0) without highlight
        actions.onSelectSection(1)
        let movedToSec1 = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0)
        }
        #expect(movedToSec1)
        #expect(model.document.highlightedChunkIndex == nil)

        // Step section -1 while playing -> shifts to section 0 and resumes playback (matching MainWindow::shiftSection)
        await model.readFrom(chunkIndex: 0)
        #expect(model.playback.isActive)
        #expect(ReaderDocumentNavigationAdapter.isAudioPlaying(in: model))
        #expect(ReaderSidebarShellCapabilities(appModel: model).isPlaying)
        let snapshotAtSec1 = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let actionsAtSec1 = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshotAtSec1)
        actionsAtSec1.onStepSection(-1)
        let steppedBackPlaying = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0)
                && model.playback.isActive
        }
        #expect(steppedBackPlaying)

        // Add bookmark at (0, 0)
        let snapshotAtSec0 = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let actionsAtSec0 = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshotAtSec0)
        actionsAtSec0.onAddBookmark()
        let addedBookmark = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.library.bookmarks.count == 2
        }
        #expect(addedBookmark)

        // Jump to existing bookmark (1, 1) -> navigates with highlight
        let snapshotWithBookmarks = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let actionsWithBookmarks = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshotWithBookmarks)
        actionsWithBookmarks.onJumpToBookmark(bookmark0.position)
        let jumped = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == bookmark0.position && model.document.highlightedChunkIndex == 1
        }
        #expect(jumped)

        // Remove bookmark (1, 1)
        actionsWithBookmarks.onRemoveBookmark(bookmark0.position)
        let removed = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            !model.library.bookmarks.contains(where: { $0.position == bookmark0.position })
        }
        #expect(removed)

        // Search query binding + submit + hit selection + clear
        queryBinding.wrappedValue = "whale"
        #expect(model.search.query == "whale")

        let searchSnapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let searchActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: searchSnapshot)
        searchActions.onSubmitSearch("whale")
        let searched = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.search.hits == [searchHit] && !model.search.isSearching
        }
        #expect(searched)

        let (postSearchPresentation, postSearchSnapshot) = ReaderDocumentNavigationAdapter.makePresentationAndSnapshot(from: model)
        #expect(postSearchPresentation.search == .loaded(query: "whale", hits: [searchHit]))
        let postSearchActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: postSearchSnapshot)
        postSearchActions.onSelectSearchHit(searchHit)
        let jumpedToHit = await HostedSidebarHelpers.pumpMainRunLoop(timeout: 2.0) {
            model.document.position == searchHit.position && model.document.highlightedChunkIndex == 0
        }
        #expect(jumpedToHit)

        postSearchActions.onClearSearch()
        #expect(model.search.query.isEmpty)
        #expect(model.search.hits.isEmpty)

        await model.shutdown()
    }

    @Test("Rejects stale document, section, bookmark, and search callbacks before dispatch")
    func rejectsStaleCallbacksBeforeDispatch() async {
        let bookmarkDoc1 = BookmarkEntry(sectionIndex: 0, chunkIndex: 1, label: "Doc1 Mark")
        let hitDoc1 = SearchHit(sectionIndex: 1, sectionTitle: "Doc1 Ch2", chunkIndex: 0, snippet: "Alpha match")

        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            if req.path == "/tmp/doc1.epub" {
                return SidebarTestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    title: "Doc One",
                    sections: [
                        SidebarTestFixtures.makeSection(index: 0, title: "Doc1 Ch1", texts: ["One.", "Two."]),
                        SidebarTestFixtures.makeSection(index: 1, title: "Doc1 Ch2", texts: ["Alpha match.", "Beta."]),
                    ],
                    bookmarks: [bookmarkDoc1]
                )
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Doc Two",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Doc2 Ch1", texts: ["Gamma.", "Delta."]),
                    SidebarTestFixtures.makeSection(index: 1, title: "Doc2 Ch2", texts: ["Epsilon.", "Zeta."]),
                ],
                bookmarks: [BookmarkEntry(sectionIndex: 0, chunkIndex: 0, label: "Doc2 Mark")]
            )
        }
        await backend.setSearchHandler { _ in
            SearchDocumentResult(hits: [hitDoc1])
        }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/doc1.epub")
        await model.search(query: "Alpha")

        // Capture render-time snapshot & actions for Doc 1 (section 0, bookmarkDoc1, search "Alpha" -> [hitDoc1])
        let doc1Snapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let doc1Actions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: doc1Snapshot)
        let doc1QueryBinding = ReaderDocumentNavigationAdapter.makeSearchQueryBinding(for: model, snapshot: doc1Snapshot)

        // 1. Stale section callbacks within Doc 1: move to section 1, then fire stale section-0 step & addBookmark
        await model.navigate(toSection: 1, chunk: 0, highlight: false)
        let addCountBeforeStaleSection = await backend.addBookmarkRequests.count
        #expect(!ReaderDocumentNavigationAdapter.validateSectionStep(delta: 1, snapshot: doc1Snapshot, model: model))
        #expect(!ReaderDocumentNavigationAdapter.validateBookmarkAdd(snapshot: doc1Snapshot, model: model))
        doc1Actions.onStepSection(1)
        doc1Actions.onAddBookmark()
        await Task.yield()
        #expect(model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(await backend.addBookmarkRequests.count == addCountBeforeStaleSection)

        // 2. Stale bookmark callbacks within Doc 1: remove bookmarkDoc1, then fire stale jump & remove
        await model.removeBookmark(bookmarkDoc1)
        let removeCountBeforeStale = await backend.removeBookmarkRequests.count
        #expect(!ReaderDocumentNavigationAdapter.validateBookmarkJump(to: bookmarkDoc1.position, snapshot: doc1Snapshot, model: model))
        #expect(!ReaderDocumentNavigationAdapter.validateBookmarkRemoval(at: bookmarkDoc1.position, snapshot: doc1Snapshot, model: model))
        doc1Actions.onJumpToBookmark(bookmarkDoc1.position)
        doc1Actions.onRemoveBookmark(bookmarkDoc1.position)
        await Task.yield()
        #expect(model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(await backend.removeBookmarkRequests.count == removeCountBeforeStale)

        // 3. Stale search hit callback within Doc 1: clear search (or start new search), then click old hitDoc1
        model.clearSearch()
        #expect(!ReaderDocumentNavigationAdapter.validateSearchHitSelection(hitDoc1, snapshot: doc1Snapshot, model: model))
        doc1Actions.onSelectSearchHit(hitDoc1)
        await Task.yield()
        #expect(model.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // 4. Stale document callbacks after switching to Doc 2: EVERY callback from doc1Actions must be rejected!
        await model.openDocument(path: "/tmp/doc2.epub")
        #expect(model.document.activeDocument?.id != doc1Snapshot.documentID)
        model.updateSearchQuery("live query")
        let searchCountBeforeStaleDoc = await backend.searchRequests.count
        let addCountBeforeStaleDoc = await backend.addBookmarkRequests.count
        let removeCountBeforeStaleDoc = await backend.removeBookmarkRequests.count

        doc1QueryBinding.wrappedValue = "stale overwrite"
        #expect(model.search.query == "live query")

        doc1Actions.onSelectSection(1)
        doc1Actions.onStepSection(1)
        doc1Actions.onJumpToBookmark(ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        doc1Actions.onAddBookmark()
        doc1Actions.onRemoveBookmark(ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        doc1Actions.onSubmitSearch("stale")
        doc1Actions.onClearSearch()
        doc1Actions.onSelectSearchHit(hitDoc1)
        await Task.yield()

        #expect(model.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(model.search.query == "live query")
        #expect(await backend.searchRequests.count == searchCountBeforeStaleDoc)
        #expect(await backend.addBookmarkRequests.count == addCountBeforeStaleDoc)
        #expect(await backend.removeBookmarkRequests.count == removeCountBeforeStaleDoc)

        await model.shutdown()
    }

    @Test("Gates search query binding writes and search clear while a document open is in progress, and enforces post-hop Task guards")
    func gatesSearchWhileOpeningAndPostHopGuards() async {
        let openGate = SidebarTestGate()
        let hit = SearchHit(sectionIndex: 0, sectionTitle: "Ch 1", chunkIndex: 1, snippet: "Target match.")

        let backend = SidebarMockBackend()
        await backend.setOpenHandler { req in
            if req.path == "/tmp/second.epub" {
                await openGate.enterAndWait()
            }
            return SidebarTestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Doc",
                sections: [
                    SidebarTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["First.", "Target match."]),
                    SidebarTestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["Third."]),
                ],
                bookmarks: [BookmarkEntry(sectionIndex: 0, chunkIndex: 0, label: "Ch 1 — First.")]
            )
        }
        await backend.setSearchHandler { _ in SearchDocumentResult(hits: [hit]) }

        let model = AppModel(services: ReaderServices(backend: backend, playback: SidebarMockPlayback()))
        await model.bootstrap()
        await model.openDocument(path: "/tmp/first.epub")
        await model.search(query: "Target")

        let snapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let actions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshot)
        let queryBinding = ReaderDocumentNavigationAdapter.makeSearchQueryBinding(for: model, snapshot: snapshot)

        // Start opening a second document so model.document.isOpening == true
        let openTask = Task { @MainActor in
            await model.openDocument(path: "/tmp/second.epub")
        }
        await openGate.waitUntilEntered()
        #expect(model.document.isOpening)

        // While isOpening == true, query binding writes and search clear MUST be rejected!
        queryBinding.wrappedValue = "blocked-while-opening"
        #expect(model.search.query == "Target")
        #expect(!ReaderDocumentNavigationAdapter.validateSearchClear(snapshot: snapshot, model: model))
        actions.onClearSearch()
        #expect(model.search.query == "Target")
        #expect(model.search.hits == [hit])

        await openGate.release()
        await openTask.value

        // Post-hop Task guard test: invoke navigation/bookmark/search actions synchronously,
        // then mutate AppModel to shut down in the SAME synchronous turn before inner Tasks run!
        let liveSnapshot = ReaderDocumentNavigationAdapter.makeSnapshot(from: model)
        let liveActions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: liveSnapshot)
        let addBefore = await backend.addBookmarkRequests.count
        let removeBefore = await backend.removeBookmarkRequests.count
        let searchBefore = await backend.searchRequests.count

        liveActions.onSelectSection(1)
        liveActions.onStepSection(1)
        liveActions.onAddBookmark()
        liveActions.onRemoveBookmark(ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        liveActions.onSubmitSearch("post-hop")

        // Synchronously sets isShutDown = true before awaiting shutdown teardown
        await model.shutdown()
        await Task.yield()

        #expect(model.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(await backend.addBookmarkRequests.count == addBefore)
        #expect(await backend.removeBookmarkRequests.count == removeBefore)
        #expect(await backend.searchRequests.count == searchBefore)
    }
}
}
