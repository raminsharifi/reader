import Foundation
import ReaderCore
import ReaderState
import Testing

@Suite("Navigation, Playback, Lookahead, Auto-Advance, Selection & Invalidation")
@MainActor
struct NavigationPlaybackAndSelectionTests {
    @Test("Event-driven audio completion prefetches one ahead and auto-advances across empty sections")
    func lookaheadAndAutoAdvanceAcrossEmptySections() async {
        let sections = [
            TestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["S1.", "S2."]),
            TestFixtures.makeSection(index: 1, title: "Blank 1", texts: []),
            TestFixtures.makeSection(index: 2, title: "Blank 2", texts: []),
            TestFixtures.makeSection(index: 3, title: "Ch 4", texts: ["S3."]),
        ]
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, sections: sections)
        }
        let playback = MockPlaybackService(supportsLiveRate: false)
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/gaps.epub")

        // Start playing at (0, 0) -> plays "S1.", prefetches "S2."
        await app.playPause()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == 0)
        #expect(app.playback.activeRequest?.text == "S1.")
        #expect(app.playback.prefetchedRequest?.text == "S2.")

        // End of S1 -> advances to (0, 1) "S2.", lookahead skips empty sections 1 & 2 and prefetches (3, 0) "S3."!
        await playback.emitEndOfMedia()
        await playback.waitForPlayCount(2)
        let reachedS2 = await waitUntil { app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1) && app.playback.prefetchedRequest?.text == "S3." }
        #expect(reachedS2)
        #expect(app.document.highlightedChunkIndex == 1)

        // End of S2 -> auto-advances across empty sections 1 & 2 directly to (3, 0) "S3.", with no further prefetch!
        await playback.emitEndOfMedia()
        await playback.waitForPlayCount(3)
        let reachedS3 = await waitUntil { app.document.position == ReadingPosition(sectionIndex: 3, chunkIndex: 0) && app.playback.activeRequest?.text == "S3." }
        #expect(reachedS3)
        #expect(app.playback.prefetchedRequest == nil)

        // End of S3 -> finishes narration cleanly.
        await playback.emitEndOfMedia()
        let finished = await waitUntil { app.statusMessage == "Finished narration" }
        #expect(finished)
        #expect(app.playback.state == .idle)

        let playedTexts = await playback.playedRequests.map(\.text)
        let prefetchedTexts = await playback.prefetchedRequests.map(\.text)
        #expect(playedTexts == ["S1.", "S2.", "S3."])
        #expect(prefetchedTexts == ["S2.", "S3."])

        await app.shutdown()
    }

    @Test("Auto-advance disabled stops at end of section and toggling it on refreshes lookahead prefetch")
    func autoAdvanceDisabledAndDynamicToggle() async {
        let sections = [
            TestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Only sentence."]),
            TestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["Next chapter."]),
        ]
        let backend = MockBackendService(
            initResult: InitResult(preferences: ReaderPreferences(autoAdvanceSections: false))
        )
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, sections: sections)
        }
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/two.epub")

        await app.playPause()
        #expect(app.playback.activeRequest?.text == "Only sentence.")
        #expect(app.playback.prefetchedRequest == nil)

        // End of Ch 1 stops without advancing to Ch 2.
        await playback.emitEndOfMedia()
        let finished = await waitUntil { app.statusMessage == "Finished narration" }
        #expect(finished)
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

        // Play again, then enable auto-advance while playing -> prefetches Ch 2 immediately!
        await app.playPause()
        #expect(app.playback.prefetchedRequest == nil)
        await app.setAutoAdvanceSections(true)
        #expect(app.playback.prefetchedRequest?.text == "Next chapter.")
        #expect(await playback.prefetchedRequests.last?.text == "Next chapter.")

        await app.shutdown()
    }

    @Test("TOC, bookmark, search, queue, section shift and sentence shift navigation work seamlessly")
    func navigationIntents() async throws {
        let sections = [
            TestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["A1.", "A2."]),
            TestFixtures.makeSection(index: 1, title: "Empty", texts: []),
            TestFixtures.makeSection(index: 2, title: "Ch 3", texts: ["C1.", "C2."]),
        ]
        let toc = [
            TOCEntry(title: "Part I", sectionIndex: 0, level: 0, children: [
                TOCEntry(title: "Chapter 3", sectionIndex: 2, level: 1),
            ]),
        ]
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, sections: sections, toc: toc)
        }
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/nav.epub")

        // TOC selection
        let childTOC = try #require(app.document.flattenedTOC.last)
        await app.selectTOCEntry(childTOC)
        #expect(app.document.position == ReadingPosition(sectionIndex: 2, chunkIndex: 0))
        #expect(app.document.activeTOCEntry?.title == "Chapter 3")
        #expect(app.document.highlightedChunkIndex == nil)

        // Queue navigation (`readFrom`) starts playback and highlights
        await app.readFrom(chunkIndex: 1)
        #expect(app.document.position == ReadingPosition(sectionIndex: 2, chunkIndex: 1))
        #expect(app.document.highlightedChunkIndex == 1)
        #expect(app.playback.activeRequest?.text == "C2.")

        // Sentence shift backwards across empty section 1 lands on (0, 1) "A2."
        await app.shiftSentence(by: -1) // (2, 0)
        #expect(app.document.position == ReadingPosition(sectionIndex: 2, chunkIndex: 0))
        await app.shiftSentence(by: -1) // skips empty section 1 -> (0, 1)
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(app.playback.activeRequest?.text == "A2.")

        // Bookmark & Search hit navigation highlight target chunk and stop playback
        await app.selectBookmark(BookmarkEntry(sectionIndex: 2, chunkIndex: 1, label: "Mark"))
        #expect(app.document.position == ReadingPosition(sectionIndex: 2, chunkIndex: 1))
        #expect(app.document.highlightedChunkIndex == 1)
        #expect(app.playback.state == .idle)

        await app.selectSearchHit(SearchHit(sectionIndex: 0, sectionTitle: "Ch 1", chunkIndex: 0, snippet: "A1."))
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == 0)

        // Section shift while playing resumes reading at chunk 0 of target section (or reports empty section message)
        await app.readFrom(chunkIndex: 0)
        #expect(app.playback.isActive)
        await app.shiftSection(by: 1) // Section 1 is empty
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.statusMessage == "There is no readable text in this section.")

        await app.shutdown()
    }

    @Test("Selection narration chunks and plays with lookahead without changing reading position or persisting position")
    func selectionNarrationPreservesPosition() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/select.epub")
        await app.navigate(toSection: 1, chunk: 0, highlight: true)
        await app.flushPendingPersistence()
        let posCountBeforeSelection = await backend.positionRequests.count

        // Empty selection surfaces error and does not touch position.
        await app.readSelection("   ")
        #expect(app.playback.error == .emptySelection)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // Narrate a 3-sentence selection
        await app.readSelection("Alpha. Beta. Gamma.")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionChunks == ["Alpha.", "Beta.", "Gamma."])
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.activeRequest?.text == "Alpha.")
        #expect(app.playback.prefetchedRequest?.text == "Beta.")
        // Document position MUST NOT change and highlight is cleared!
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == nil)

        // Shift forward within selection
        await app.shiftSentence(by: 1)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.activeRequest?.text == "Beta.")
        #expect(app.playback.prefetchedRequest?.text == "Gamma.")

        // Finish Beta -> auto-advances to Gamma
        await playback.emitEndOfMedia()
        let atGamma = await waitUntil { app.playback.selectionIndex == 2 && app.playback.activeRequest?.text == "Gamma." }
        #expect(atGamma)
        #expect(app.playback.prefetchedRequest == nil)

        // Finish Gamma -> finishes selection cleanly without touching document position!
        await playback.emitEndOfMedia()
        let finished = await waitUntil { app.statusMessage == "Finished selection" }
        #expect(finished)
        #expect(!app.playback.isNarratingSelection)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(await backend.positionRequests.count == posCountBeforeSelection)

        await app.shutdown()
    }

    @Test("Stale selection chunking and stale playback finished events are ignored after stop or readFrom")
    func staleSelectionAndPlaybackEventGuards() async {
        let chunkGate = TestGate()
        let backend = MockBackendService()
        await backend.setChunkSelectionHandler { _ in
            await chunkGate.enterAndWait()
            return ChunkSelectionResult(texts: ["Stale chunk."])
        }
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/race.epub")

        let selectionTask = Task { await app.readSelection("Slow selection.") }
        await chunkGate.waitUntilEntered()
        #expect(app.playback.isChunkingSelection)

        // User cancels selection by clicking sentence 1 instead
        await app.readFrom(chunkIndex: 1)
        #expect(app.playback.activeRequest?.text == "Second sentence.")

        // Release stale selection chunking callback -> MUST be discarded!
        await chunkGate.release()
        await selectionTask.value
        #expect(!app.playback.isNarratingSelection)
        #expect(app.playback.activeRequest?.text == "Second sentence.")

        // User stops playback, then a late `.finished` arrives -> MUST NOT advance!
        await app.stopPlayback()
        await playback.emit(.finished)
        await Task.yield()
        await Task.yield()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(app.playback.state == .idle)
        #expect(app.statusMessage == "Stopped")

        await app.shutdown()
    }

    @Test("Live rate avoids re-synthesis; non-live rate and voice change invalidate playback and cache")
    func rateAndVoiceInvalidation() async {
        // Case A: supportsLiveRate == true
        do {
            let backend = MockBackendService()
            let playback = MockPlaybackService(supportsLiveRate: true)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/live.epub")
            await app.playPause()

            // Synthesize speed is 1.0 when live rate is supported.
            #expect(app.playback.activeRequest?.speed == 1.0)
            let playsBefore = await playback.playedRequests.count

            await app.setSpeed(1.5)
            #expect(await playback.rates.last == 1.5)
            #expect(await playback.playedRequests.count == playsBefore) // No re-synthesis!
            #expect(await playback.clearCacheCount == 0)

            // Voice change ALWAYS clears cache and restarts active playback!
            await app.setVoice("CustomVoice")
            #expect(app.preferences.activeVoice == "CustomVoice")
            #expect(await playback.clearCacheCount == 1)
            #expect(await playback.playedRequests.count == playsBefore + 1)
            #expect(app.playback.activeRequest?.voice == "CustomVoice")

            // Pause then change voice -> stops paused stale buffer instead of resuming stale audio!
            await app.playPause()
            let paused = await waitUntil { app.playback.state == .paused }
            #expect(paused)
            await app.setVoice("Easton")
            #expect(await playback.clearCacheCount == 2)
            #expect(app.playback.state == .idle)

            await app.shutdown()
        }

        // Case B: supportsLiveRate == false
        do {
            let backend = MockBackendService()
            let playback = MockPlaybackService(supportsLiveRate: false)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/nonlive.epub")
            await app.playPause()

            #expect(app.playback.activeRequest?.speed == 1.0)
            await app.setSpeed(1.75)
            #expect(app.playback.activeRequest?.speed == 1.75)

            // Pause then change speed -> stops paused stale-speed buffer!
            await app.playPause()
            let paused = await waitUntil { app.playback.state == .paused }
            #expect(paused)
            await app.setSpeed(0.75)
            #expect(app.playback.state == .idle)

            await app.shutdown()
        }
    }
}
