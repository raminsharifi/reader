import Foundation
import ReaderCore
import ReaderState
import Testing

@Suite("Selection Queue Absolute-Index Playback, Revision & Guards")
@MainActor
struct SelectionQueuePlaybackTests {
    @Test("Exact selection index dispatch handles repeated strings, same-index replay from playing/paused/cache-hit, lookahead, relative shift, revision stability, and zero document persistence")
    func exactSelectionDispatchReplayAndNoPersistence() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService(supportsLiveRate: false)
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/repeat.epub")
        await app.navigate(toSection: 1, chunk: 0, highlight: true)
        await app.flushPendingPersistence()

        let baselinePositionSaves = await backend.positionRequests.count
        #expect(app.playback.selectionRevision == 0)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // Start selection containing repeated identical strings.
        await app.readSelection("Echo. Echo. Tail.")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionChunks == ["Echo.", "Echo.", "Tail."])
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.state == .playing)
        #expect(app.playback.activeRequest?.text == "Echo.")
        #expect(app.playback.prefetchedRequest?.text == "Echo.")
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == nil)
        #expect(await backend.chunkSelectionRequests.count == 1)

        // Dispatch exact index 1 (second identical "Echo.") -> lookahead MUST be "Tail.", not "Echo."!
        await app.readSelectionChunk(at: 1, selectionRevision: 1)
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.state == .playing)
        #expect(app.playback.activeRequest?.text == "Echo.")
        #expect(app.playback.prefetchedRequest?.text == "Tail.")
        #expect(await backend.chunkSelectionRequests.count == 1)
        #expect(await backend.positionRequests.count == baselinePositionSaves)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == nil)

        // Replay SAME current index 1 while playing, including cache-hit path that omits `.playing` event.
        await playback.setCachedTexts(["Echo."])
        await playback.setOmitPlayingEventOnCacheHit(true)
        let playsBeforeSameReplay = await playback.playedRequests.count
        await app.readSelectionChunk(at: 1, selectionRevision: 1)
        #expect(await playback.playedRequests.count == playsBeforeSameReplay + 1)
        #expect(await playback.playedRequests.last?.text == "Echo.")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.state == .playing)
        #expect(app.statusMessage == "Playing")
        #expect(app.playback.prefetchedRequest?.text == "Tail.")
        #expect(await backend.chunkSelectionRequests.count == 1)

        // Pause playback, then replay SAME current index 1 from `.paused` without clearing selection or re-chunking.
        await app.playPause()
        #expect(app.playback.state == .paused)
        #expect(app.playback.selectionIndex == 1)
        let playsBeforePausedReplay = await playback.playedRequests.count

        await app.readSelectionChunk(at: 1)
        #expect(await playback.playedRequests.count == playsBeforePausedReplay + 1)
        #expect(await playback.playedRequests.last?.text == "Echo.")
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.state == .playing)
        #expect(app.statusMessage == "Playing")
        #expect(app.playback.prefetchedRequest?.text == "Tail.")
        #expect(await backend.chunkSelectionRequests.count == 1)

        // Click index 0 (first identical "Echo.") -> lookahead MUST be index 1 ("Echo.").
        await app.readSelectionChunk(at: 0, selectionRevision: 1)
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.activeRequest?.text == "Echo.")
        #expect(app.playback.prefetchedRequest?.text == "Echo.")

        // Preserve relative shift semantics (zero delta rejected, +1/-1 move within selection, revision stable).
        let playsBeforeZeroShift = await playback.playedRequests.count
        await app.shiftSentence(by: 0)
        #expect(await playback.playedRequests.count == playsBeforeZeroShift)
        #expect(app.playback.selectionIndex == 0)

        await app.shiftSentence(by: 1)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.selectionRevision == 1)
        #expect(app.playback.prefetchedRequest?.text == "Tail.")

        // Jump directly to last chunk (index 2) -> nil lookahead, completion finishes selection cleanly.
        await app.readSelectionChunk(at: 2, selectionRevision: 1)
        #expect(app.playback.selectionIndex == 2)
        #expect(app.playback.activeRequest?.text == "Tail.")
        #expect(app.playback.prefetchedRequest == nil)

        await playback.emitEndOfMedia()
        let finished = await waitUntil { app.statusMessage == "Finished selection" }
        #expect(finished)
        #expect(!app.playback.isNarratingSelection)
        // Revision remains monotonic after clear (never resets to 0).
        #expect(app.playback.selectionRevision == 1)

        // Document position & highlight untouched and zero document persistence issued during entire selection flow.
        await app.flushPendingPersistence()
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
        #expect(app.document.highlightedChunkIndex == nil)
        #expect(await backend.positionRequests.count == baselinePositionSaves)
        #expect(await backend.chunkSelectionRequests.count == 1)

        // Starting a fresh selection with identical text increments selectionRevision for distinct row identity.
        await app.readSelection("Echo. Echo. Tail.")
        #expect(app.playback.selectionRevision == 2)
        #expect(app.playback.selectionIndex == 0)
        #expect(await backend.chunkSelectionRequests.count == 2)

        await app.shutdown()
    }

    @Test("Selection absolute-index playback preserves live speed, non-live speed, and paused invalidation recovery")
    func selectionPlaybackPreservesLiveAndNonLiveSpeed() async {
        // Case A: supportsLiveRate == true
        do {
            let backend = MockBackendService()
            let playback = MockPlaybackService(supportsLiveRate: true)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/live-sel.epub")
            await app.readSelection("One. Two. Three.")
            #expect(app.playback.activeRequest?.speed == 1.0)
            let revision = app.playback.selectionRevision

            await app.setSpeed(1.5)
            #expect(await playback.rates.last == 1.5)
            let playsAfterSpeed = await playback.playedRequests.count

            // Absolute click synthesizes at 1.0 (live rate) and preserves lookahead & revision.
            await app.readSelectionChunk(at: 1, selectionRevision: revision)
            #expect(await playback.playedRequests.count == playsAfterSpeed + 1)
            #expect(app.playback.selectionIndex == 1)
            #expect(app.playback.selectionRevision == revision)
            #expect(app.playback.activeRequest?.text == "Two.")
            #expect(app.playback.activeRequest?.speed == 1.0)
            #expect(app.playback.prefetchedRequest?.text == "Three.")
            #expect(app.playback.prefetchedRequest?.speed == 1.0)

            // Subsequent live speed change while playing clicked selection chunk does not re-synthesize.
            let playsBeforeLiveAdjust = await playback.playedRequests.count
            await app.setSpeed(1.75)
            #expect(await playback.rates.last == 1.75)
            #expect(await playback.playedRequests.count == playsBeforeLiveAdjust)
            #expect(app.playback.isNarratingSelection)
            #expect(app.playback.selectionIndex == 1)

            await app.shutdown()
        }

        // Case B: supportsLiveRate == false
        do {
            let backend = MockBackendService()
            let playback = MockPlaybackService(supportsLiveRate: false)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/nonlive-sel.epub")
            await app.readSelection("One. Two. Three.")
            let revision = app.playback.selectionRevision

            await app.setSpeed(1.5)
            #expect(app.playback.activeRequest?.speed == 1.5)
            #expect(app.playback.selectionRevision == revision)

            await app.readSelectionChunk(at: 1, selectionRevision: revision)
            #expect(app.playback.selectionIndex == 1)
            #expect(app.playback.activeRequest?.text == "Two.")
            #expect(app.playback.activeRequest?.speed == 1.5)
            #expect(app.playback.prefetchedRequest?.text == "Three.")
            #expect(app.playback.prefetchedRequest?.speed == 1.5)

            // Pause then change speed -> stops paused stale-rate audio while keeping selection queue.
            await app.playPause()
            #expect(app.playback.state == .paused)
            await app.setSpeed(0.75)
            #expect(app.playback.state == .idle)
            #expect(app.playback.isNarratingSelection)

            // Clicking selection chunk replays immediately at the updated speed without re-chunking.
            await app.readSelectionChunk(at: 1, selectionRevision: revision)
            #expect(app.playback.state == .playing)
            #expect(app.playback.selectionIndex == 1)
            #expect(app.playback.activeRequest?.text == "Two.")
            #expect(app.playback.activeRequest?.speed == 0.75)
            #expect(app.playback.prefetchedRequest?.text == "Three.")
            #expect(app.playback.prefetchedRequest?.speed == 0.75)
            #expect(await backend.chunkSelectionRequests.count == 1)

            await app.shutdown()
        }
    }

    @Test("Invalid indices, missing/preparing selection, and obsolete selection revisions are ignored without disrupting playback")
    func invalidAndObsoleteSelectionActionsIgnored() async {
        let chunkGate = TestGate()
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        // Before bootstrap -> ignored.
        await app.readSelectionChunk(at: 0)
        #expect(await playback.stopCount == 0)
        #expect(await playback.playedRequests.isEmpty)

        await app.bootstrap()
        // Before any document is open -> ignored.
        await app.readSelectionChunk(at: 0)
        #expect(await playback.stopCount == 0)

        await app.openDocument(path: "/books/guards.epub")
        // No active selection -> ignored.
        await app.readSelectionChunk(at: 0)
        #expect(await playback.playedRequests.isEmpty)

        // Start Selection 1 (revision 1).
        await app.readSelection("Alpha. Beta.")
        #expect(app.playback.selectionRevision == 1)
        let stopsAfterSelection1 = await playback.stopCount
        let playsAfterSelection1 = await playback.playedRequests.count

        // Negative, out-of-bounds, and mismatched-revision calls are pure no-ops.
        await app.readSelectionChunk(at: -1)
        await app.readSelectionChunk(at: 2)
        await app.readSelectionChunk(at: 99)
        await app.readSelectionChunk(at: 0, selectionRevision: 0)
        await app.readSelectionChunk(at: 1, selectionRevision: 2)
        await app.readSelectionChunk(at: 0, selectionRevision: -1)

        #expect(await playback.stopCount == stopsAfterSelection1)
        #expect(await playback.playedRequests.count == playsAfterSelection1)
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.state == .playing)
        #expect(app.playback.activeRequest?.text == "Alpha.")
        #expect(app.playback.prefetchedRequest?.text == "Beta.")
        #expect(app.playback.error == nil)

        // Start Selection 2 while chunkSelection is suspended (`isChunkingSelection == true`).
        await backend.setChunkSelectionHandler { _ in
            await chunkGate.enterAndWait()
            return ChunkSelectionResult(texts: ["Gamma.", "Delta."])
        }
        let selection2Task = Task { await app.readSelection("Gamma. Delta.") }
        await chunkGate.waitUntilEntered()
        #expect(app.playback.isChunkingSelection)
        #expect(!app.playback.isNarratingSelection)

        let stopsDuringChunking = await playback.stopCount
        let playsDuringChunking = await playback.playedRequests.count

        // Selection clicks during chunking MUST be ignored and MUST NOT cancel chunking.
        await app.readSelectionChunk(at: 0)
        await app.readSelectionChunk(at: 0, selectionRevision: 1)
        #expect(await playback.stopCount == stopsDuringChunking)
        #expect(await playback.playedRequests.count == playsDuringChunking)
        #expect(app.playback.isChunkingSelection)

        await chunkGate.release()
        await selection2Task.value

        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionRevision == 2)
        #expect(app.playback.selectionChunks == ["Gamma.", "Delta."])
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.activeRequest?.text == "Gamma.")

        // Obsolete click from Selection 1 (revision 1) MUST be ignored while Selection 2 (revision 2) is active.
        let stopsAfterSelection2 = await playback.stopCount
        let playsAfterSelection2 = await playback.playedRequests.count
        await app.readSelectionChunk(at: 1, selectionRevision: 1)
        #expect(await playback.stopCount == stopsAfterSelection2)
        #expect(await playback.playedRequests.count == playsAfterSelection2)
        #expect(app.playback.selectionIndex == 0)
        #expect(app.playback.activeRequest?.text == "Gamma.")

        // `readFrom` clears selection (preserving behavior); subsequent selection click is ignored.
        await app.readFrom(chunkIndex: 1)
        #expect(!app.playback.isNarratingSelection)
        #expect(app.playback.activeRequest?.text == "Second sentence.")
        let playsAfterReadFrom = await playback.playedRequests.count
        await app.readSelectionChunk(at: 0)
        await app.readSelectionChunk(at: 0, selectionRevision: 2)
        #expect(await playback.playedRequests.count == playsAfterReadFrom)
        #expect(app.playback.activeRequest?.text == "Second sentence.")

        await app.shutdown()
        // Post-shutdown click is ignored.
        await app.readSelectionChunk(at: 0)
        #expect(await playback.playedRequests.count == playsAfterReadFrom)
    }

    @Test("Stale finished and failed events from prior selection playback never advance or disarm replaced selection chunk")
    func stalePlaybackEventsIgnoredAcrossSelectionReplacement() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/events.epub")
        await app.readSelection("S0. S1. S2.")
        #expect(app.playback.selectionIndex == 0)

        // Emit stale `.finished` and `.failed` inside `beforeStopHandler` (while old playback is stopping)
        // to simulate buffered events from the superseded chunk racing with `readSelectionChunk(at: 1)`.
        await playback.setBeforeStopHandler {
            await playback.emitEndOfMedia()
            await playback.emitFailure(.playbackFailed(message: "stale selection failure"))
        }

        await app.readSelectionChunk(at: 1, selectionRevision: 1)
        await playback.setBeforeStopHandler(nil)
        await playback.waitForAllEventsConsumed()

        // Stale events MUST NOT have advanced past 1, cleared error/state, or disarmed playback!
        #expect(app.playback.isNarratingSelection)
        #expect(app.playback.selectionIndex == 1)
        #expect(app.playback.state == .playing)
        #expect(app.playback.activeRequest?.text == "S1.")
        #expect(app.playback.prefetchedRequest?.text == "S2.")
        #expect(app.playback.error == nil)
        #expect(app.lastError == nil)

        // Genuine completion of S1 DOES advance to S2!
        let playsBeforeAdvance = await playback.playedRequests.count
        await playback.emitEndOfMedia()
        await playback.waitForPlayCount(playsBeforeAdvance + 1)
        let advancedToS2 = await waitUntil {
            app.playback.selectionIndex == 2 && app.playback.activeRequest?.text == "S2."
        }
        #expect(advancedToS2)
        #expect(app.playback.prefetchedRequest == nil)

        await app.shutdown()
    }

    @Test("Suspended selection chunk click is cleanly superseded by newer click, readFrom, navigate, readSelection, openDocument, and worker termination")
    func selectionChunkSupersessionAndLifecycleGuards() async {
        // Subcase 1: Newer selection click supersedes older click suspended in `stop()`.
        do {
            let stopGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/sup1.epub")
            await app.readSelection("S0. S1. S2.")
            #expect(app.playback.selectionIndex == 0)

            let firstStopOnly = StopOnceGate(gate: stopGate)
            await playback.setStopHandler {
                await firstStopOnly.waitIfFirst()
            }

            let olderClick = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await stopGate.waitUntilEntered()

            // Newer click targets index 2 while older click (index 1) is suspended in `stop()`.
            await app.readSelectionChunk(at: 2, selectionRevision: 1)
            #expect(app.playback.selectionIndex == 2)
            #expect(app.playback.activeRequest?.text == "S2.")
            #expect(app.playback.prefetchedRequest == nil)

            await stopGate.release()
            await olderClick.value

            #expect(app.playback.selectionIndex == 2)
            #expect(app.playback.activeRequest?.text == "S2.")
            let playedTexts = await playback.playedRequests.map(\.text)
            #expect(playedTexts == ["S0.", "S2."])

            await app.shutdown()
        }

        // Subcase 2: `navigate(to:)` supersedes selection click suspended in `stop()`.
        do {
            let stopGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/sup2.epub")
            await app.readSelection("S0. S1.")

            let firstStopOnly = StopOnceGate(gate: stopGate)
            await playback.setStopHandler {
                await firstStopOnly.waitIfFirst()
            }

            let clickTask = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await stopGate.waitUntilEntered()

            await app.navigate(toSection: 1, chunk: 0, highlight: true)
            #expect(!app.playback.isNarratingSelection)
            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == 0)

            await stopGate.release()
            await clickTask.value

            #expect(!app.playback.isNarratingSelection)
            #expect(app.playback.state == .idle)
            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == 0)
            #expect(await playback.playedRequests.map(\.text) == ["S0."])

            await app.shutdown()
        }

        // Subcase 3a: `readFrom` supersedes suspended selection click and clears selection.
        do {
            let stopGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/sup3a.epub")
            await app.readSelection("Old0. Old1.")

            let firstStopOnly = StopOnceGate(gate: stopGate)
            await playback.setStopHandler {
                await firstStopOnly.waitIfFirst()
            }

            let clickTask = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await stopGate.waitUntilEntered()

            await app.readFrom(chunkIndex: 1)
            #expect(!app.playback.isNarratingSelection)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.playback.activeRequest?.text == "Second sentence.")

            await stopGate.release()
            await clickTask.value

            #expect(!app.playback.isNarratingSelection)
            #expect(app.playback.activeRequest?.text == "Second sentence.")
            #expect(await playback.playedRequests.map(\.text) == ["Old0.", "Second sentence."])

            await app.shutdown()
        }

        // Subcase 3b: `readSelection` replacement supersedes suspended selection click.
        do {
            let stopGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/sup3b.epub")
            await app.readSelection("Old0. Old1.")

            let firstStopOnly = StopOnceGate(gate: stopGate)
            await playback.setStopHandler {
                await firstStopOnly.waitIfFirst()
            }

            let clickTask = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await stopGate.waitUntilEntered()

            await app.readSelection("New0. New1.")
            #expect(app.playback.selectionRevision == 2)
            #expect(app.playback.activeRequest?.text == "New0.")
            #expect(app.playback.prefetchedRequest?.text == "New1.")

            await stopGate.release()
            await clickTask.value

            #expect(app.playback.selectionRevision == 2)
            #expect(app.playback.selectionIndex == 0)
            #expect(app.playback.activeRequest?.text == "New0.")
            #expect(await playback.playedRequests.map(\.text) == ["Old0.", "New0."])

            await app.shutdown()
        }

        // Subcase 4: `openDocument` guards block selection click both during opening and upon stale resume.
        do {
            let stopGate = TestGate()
            let openGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/doc1.epub")
            await app.readSelection("S0. S1.")

            let firstStopOnly = StopOnceGate(gate: stopGate)
            await playback.setStopHandler {
                await firstStopOnly.waitIfFirst()
            }
            await backend.setOpenHandler { req in
                await openGate.enterAndWait()
                return TestFixtures.makeDocument(id: req.document, path: req.path)
            }

            let clickTask = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await stopGate.waitUntilEntered()

            let openTask = Task { await app.openDocument(path: "/books/doc2.epub") }
            await openGate.waitUntilEntered()
            #expect(app.document.isOpening)

            // Direct selection click while opening MUST be ignored.
            await app.readSelectionChunk(at: 0)

            // Releasing the suspended selection click while opening MUST NOT play on doc1 or doc2.
            await stopGate.release()
            await clickTask.value
            #expect(app.playback.state == .idle)
            #expect(await playback.playedRequests.map(\.text) == ["S0."])

            await openGate.release()
            await openTask.value
            #expect(app.document.activeDocument?.path == "/books/doc2.epub")
            #expect(!app.playback.isNarratingSelection)
            #expect(app.playback.state == .idle)
            #expect(await playback.playedRequests.map(\.text) == ["S0."])

            await app.shutdown()
        }

        // Subcase 5: Worker termination during suspended `play()` prevents stale selection click from mutating recovered session.
        do {
            let playGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            await app.openDocument(path: "/books/term.epub")
            await app.readSelection("S0. S1. S2.")

            await playback.setPlayHandler { request in
                if request.text == "S1." {
                    await playGate.enterAndWait()
                }
            }

            let clickTask = Task { await app.readSelectionChunk(at: 1, selectionRevision: 1) }
            await playGate.waitUntilEntered()

            // Trigger worker termination while selection click is suspended inside `play("S1.")`.
            await backend.setSearchHandler { _ in
                throw ReaderError.workerTerminated(detail: "Worker exited")
            }
            await app.search(query: "boom")
            #expect(!app.isWorkerReady)
            #expect(!app.playback.isNarratingSelection)

            // Recover session and reopen document cleanly.
            await playback.setPlayHandler(nil)
            await backend.setSearchHandler(nil)
            await app.retryBootstrap()
            #expect(app.isWorkerReady)
            #expect(app.document.activeDocument?.path == "/books/term.epub")

            let prefetchesBeforeStaleResume = await playback.prefetchedRequests.count
            await playGate.release()
            await clickTask.value

            // Stale click from terminated session MUST NOT mutate playback state or prefetch on recovered session!
            #expect(app.playback.state == .idle)
            #expect(!app.playback.isNarratingSelection)
            #expect(await playback.prefetchedRequests.count == prefetchesBeforeStaleResume)

            await app.shutdown()
        }
    }
}

private actor StopOnceGate {
    private let gate: TestGate
    private var didWait = false

    init(gate: TestGate) {
        self.gate = gate
    }

    func waitIfFirst() async {
        guard !didWait else { return }
        didWait = true
        await gate.enterAndWait()
    }
}
