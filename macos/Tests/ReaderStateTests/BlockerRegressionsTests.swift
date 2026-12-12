import Foundation
import Observation
import ReaderCore
import ReaderState
import Testing

@Suite("Blocker Regressions & Coordination Invariants")
@MainActor
struct BlockerRegressionsTests {
    // MARK: - Blocker 1: Playback Subscription, Buffered Sequences & Cache-Hit Omitted `.playing`

    @Test("MockPlaybackService models multicast, no initial replay, deduplicated states, idle before finished/failed, and cache-hit omitting playing")
    func mockPlaybackServiceProductionSemantics() async {
        let playback = MockPlaybackService()
        await playback.setCachedTexts(["Cached sentence."])

        let req1 = SynthesizeSpeechRequest(text: "First.", preferences: .default, documentLanguage: "en-US", usesLivePlaybackRate: false)
        let reqCached = SynthesizeSpeechRequest(text: "Cached sentence.", preferences: .default, documentLanguage: "en-US", usesLivePlaybackRate: false)

        let streamA = await playback.events()
        await playback.play(req1)

        // Second subscriber joins AFTER playback started -> must NOT receive initial replay of `.playing`!
        let streamB = await playback.events()
        #expect(await playback.activeSubscriberCount == 2)

        // Duplicate `.playing` state must be deduplicated (no event emitted).
        await playback.emit(.stateChanged(.playing))
        // End of media emits `.stateChanged(.idle)` then `.finished` to BOTH subscribers.
        await playback.emitEndOfMedia()

        // Cache-hit playback omits `.stateChanged(.playing)`, then failure emits `.stateChanged(.idle)` + `.failed`.
        await playback.play(reqCached)
        #expect(await playback.state == .playing)
        await playback.emitFailure(.playbackFailed(message: "Audio output lost."))
        await playback.finishEventStream()

        var eventsA: [PlaybackEvent] = []
        for await event in streamA {
            eventsA.append(event)
        }
        var eventsB: [PlaybackEvent] = []
        for await event in streamB {
            eventsB.append(event)
        }

        #expect(eventsA == [
            .stateChanged(.playing),
            .stateChanged(.idle),
            .finished,
            .stateChanged(.idle),
            .failed(.playbackFailed(message: "Audio output lost.")),
        ])
        #expect(eventsB == [
            .stateChanged(.idle),
            .finished,
            .stateChanged(.idle),
            .failed(.playbackFailed(message: "Audio output lost.")),
        ])
    }

    @Test("Buffered idle+finished and idle+failed from obsolete playback never advance or disarm cached replacement, while genuine completion still advances")
    func bufferedObsoletePlaybackSequencesDoNotPoisonCachedReplacement() async {
        let sections = [
            TestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Zero.", "One.", "Two."]),
        ]
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, sections: sections)
        }
        let playback = MockPlaybackService()
        await playback.setCachedTexts(["One.", "Two."])

        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/buffered.epub")

        // 1) Start playing chunk 0.
        await app.readFrom(chunkIndex: 0)
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(app.playback.state == .playing)

        // Inject buffered `.idle` + `.finished` into obsolete stream right as replacement stops old playback!
        actor OneShotFlag {
            var used = false
            func take() -> Bool {
                if used { return false }
                used = true
                return true
            }
        }
        let finishedFlag = OneShotFlag()
        await playback.setBeforeStopHandler {
            if await finishedFlag.take() {
                await playback.emitEndOfMedia()
            }
        }

        // Replace with cached chunk 1 (which omits `.stateChanged(.playing)`!).
        await app.readFrom(chunkIndex: 1)
        await playback.waitForActiveSubscriberCount(1)
        await playback.waitForAllEventsConsumed()

        // Obsolete buffered `.idle` + `.finished` must NOT have advanced past chunk 1!
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(app.playback.activeRequest?.text == "One.")
        #expect(app.playback.state == .playing)
        #expect(app.lastError == nil)

        // 2) Now inject buffered `.idle` + `.failed` during next replacement to cached chunk 0!
        let failedFlag = OneShotFlag()
        await playback.setBeforeStopHandler {
            if await failedFlag.take() {
                await playback.emitFailure(.speechSynthesisFailed(message: "Obsolete failure."))
            }
        }
        await playback.setCachedTexts(["Zero.", "One.", "Two."])
        await app.readFrom(chunkIndex: 0)
        await playback.waitForActiveSubscriberCount(1)
        await playback.waitForAllEventsConsumed()

        // Obsolete buffered `.idle` + `.failed` must NOT disarm or surface an error on replacement!
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(app.playback.activeRequest?.text == "Zero.")
        #expect(app.playback.state == .playing)
        #expect(app.playback.error == nil)
        #expect(app.lastError == nil)

        // 3) Genuine completion of cached chunk 0 (even though `.playing` event was omitted) MUST advance to cached chunk 1,
        //    and cached chunk 1's completion (also omitting `.playing`) MUST advance to chunk 2!
        await playback.setBeforeStopHandler(nil)
        await playback.emitEndOfMedia()
        await playback.waitForAllEventsConsumed()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        #expect(app.playback.activeRequest?.text == "One.")

        await playback.emitEndOfMedia()
        await playback.waitForAllEventsConsumed()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 2))
        #expect(app.playback.activeRequest?.text == "Two.")

        // 4) Direct buffered `.idle` + `.finished` already in stream right before `readFrom` also must NOT advance replacement!
        await playback.emitEndOfMedia()
        await app.readFrom(chunkIndex: 0)
        await playback.waitForActiveSubscriberCount(1)
        await playback.waitForAllEventsConsumed()
        #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
        #expect(app.playback.activeRequest?.text == "Zero.")
        #expect(app.playback.state == .playing)

        await app.shutdown()
    }

    @Test("Genuine immediate completion without playing transition still advances narration")
    func immediateCompletionWithoutPlayingTransitionAdvances() async {
        let sections = [
            TestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Instant.", "Next."]),
        ]
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(id: req.document, path: req.path, sections: sections)
        }
        let playback = MockPlaybackService()
        await playback.setPlayHandler { req in
            if req.text == "Instant." {
                // Completes immediately without emitting `.stateChanged(.playing)`.
                await playback.emitEndOfMedia()
            } else {
                await playback.emit(.stateChanged(.playing))
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/instant.epub")

        await app.readFrom(chunkIndex: 0)
        let advanced = await waitUntil {
            app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1)
                && app.playback.activeRequest?.text == "Next."
                && app.playback.state == .playing
        }
        #expect(advanced)

        await app.shutdown()
    }

    // MARK: - Blocker 2: Suspended Navigation, Selection, Clicks, Stop & Document Switches

    @Test("Gated stop prevents suspended navigation from overwriting newer navigation, sentence click, or switched document")
    func gatedStopNavigationRaces() async {
        let sectionsDoc1 = [
            TestFixtures.makeSection(index: 0, title: "D1 Ch 1", texts: ["D1 S1.", "D1 S2."]),
            TestFixtures.makeSection(index: 1, title: "D1 Ch 2", texts: ["D1 S3."]),
        ]
        let sectionsDoc2 = [
            TestFixtures.makeSection(index: 0, title: "D2 Ch 1", texts: ["D2 S1.", "D2 S2."]),
            TestFixtures.makeSection(index: 1, title: "D2 Ch 2", texts: ["D2 S3."]),
        ]
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            if req.path == "/books/doc2.epub" {
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Doc 2", sections: sectionsDoc2)
            }
            return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Doc 1", sections: sectionsDoc1)
        }
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/doc1.epub")

        // Case A: Overlapping navigations -> newer navigation (1, 0) wins over suspended (0, 1).
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleNav = Task { await app.navigate(toSection: 0, chunk: 1, highlight: true) }
            await stopGate.waitUntilEntered()
            await app.navigate(toSection: 1, chunk: 0, highlight: false)
            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

            await stopGate.release()
            await staleNav.value
            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == nil)
        }

        // Case B: Navigation suspended at stop, then user clicks sentence (readFrom) -> click wins!
        do {
            await playback.setStopHandler(nil)
            await app.navigate(toSection: 0, chunk: 0)
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleNav = Task { await app.navigate(toSection: 1, chunk: 0, highlight: false) }
            await stopGate.waitUntilEntered()
            await app.readFrom(chunkIndex: 1)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.playback.state == .playing)

            await stopGate.release()
            await staleNav.value
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.document.highlightedChunkIndex == 1)
            #expect(app.playback.state == .playing)
        }

        // Case C: Navigation suspended at stop, then document switches to doc2 -> stale nav must NOT mutate doc2!
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleNav = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGate.waitUntilEntered()
            await app.openDocument(path: "/books/doc2.epub")
            #expect(app.document.activeDocument?.path == "/books/doc2.epub")
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

            await stopGate.release()
            await staleNav.value
            #expect(app.document.activeDocument?.path == "/books/doc2.epub")
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == nil)
            let doc1PositionsAfterSwitch = await backend.positionRequests.filter {
                $0.path == "/books/doc1.epub" && $0.section == 1 && $0.chunk == 0
            }
            // Note: Case A wrote (1, 0) once; stale nav in Case C must NOT write another doc1 (1, 0).
            #expect(doc1PositionsAfterSwitch.count == 1)
        }

        await playback.setStopHandler(nil)
        await app.shutdown()
    }

    @Test("Gated stop prevents suspended readSelection and stopPlayback from adopting newer intents or clobbering state")
    func gatedStopSelectionAndStopPlaybackRaces() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/selrace.epub")

        // Case A: Overlapping readSelection -> first selection must NOT adopt second's generation!
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let firstSelection = Task { await app.readSelection("Stale first selection.") }
            await stopGate.waitUntilEntered()
            await app.readSelection("Winning second selection.")
            #expect(app.playback.activeRequest?.text == "Winning second selection.")

            await stopGate.release()
            await firstSelection.value

            #expect(app.playback.activeRequest?.text == "Winning second selection.")
            let chunkedTexts = await backend.chunkSelectionRequests.map(\.text)
            #expect(chunkedTexts == ["Winning second selection."])
        }

        // Case B: readSelection suspended at stop, then user clicks sentence (readFrom) -> click wins!
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleSelection = Task { await app.readSelection("Aborted by click.") }
            await stopGate.waitUntilEntered()
            await app.readFrom(chunkIndex: 1)
            #expect(app.playback.activeRequest?.text == "Second sentence.")

            await stopGate.release()
            await staleSelection.value
            #expect(!app.playback.isNarratingSelection)
            #expect(app.playback.activeRequest?.text == "Second sentence.")
            #expect(app.playback.state == .playing)
        }

        // Case C: stopPlayback suspended at stop, then readFrom starts -> resuming stopPlayback must NOT clobber playing state!
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleStop = Task { await app.stopPlayback() }
            await stopGate.waitUntilEntered()
            await app.readFrom(chunkIndex: 0)
            #expect(app.playback.state == .playing)

            await stopGate.release()
            await staleStop.value
            #expect(app.playback.state == .playing)
            #expect(app.statusMessage == "Playing")
        }

        // Case D: readSelection suspended at stop, then document switches to doc2 -> selection does NOT chunk or mutate doc2!
        do {
            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let chunksBefore = await backend.chunkSelectionRequests.count
            let staleSelection = Task { await app.readSelection("Aborted by doc switch.") }
            await stopGate.waitUntilEntered()
            await app.openDocument(path: "/books/switched-during-selection.epub")
            #expect(app.document.activeDocument?.path == "/books/switched-during-selection.epub")

            await stopGate.release()
            await staleSelection.value
            #expect(app.document.activeDocument?.path == "/books/switched-during-selection.epub")
            #expect(!app.playback.isNarratingSelection)
            #expect(await backend.chunkSelectionRequests.count == chunksBefore)
        }

        // Case E: shiftSection while playing suspended at stop, superseded by navigate -> does NOT resume playback on superseded section!
        do {
            await playback.setStopHandler(nil)
            await app.readFrom(chunkIndex: 0)
            #expect(app.playback.isActive)

            let stopGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleShift = Task { await app.shiftSection(by: 1) }
            await stopGate.waitUntilEntered()
            await app.navigate(toSection: 0, chunk: 1, highlight: true)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.playback.state == .idle)

            await stopGate.release()
            await staleShift.value
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.playback.state == .idle)
        }

        await playback.setStopHandler(nil)
        await app.shutdown()
    }

    // MARK: - Blocker 3: Atomic Open Loop Ownership Handoff

    @Test("Open request arriving right as previous open loop completes is never stranded")
    func completedOpenLoopDoesNotStrandNextRequest() async {
        let openAGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            if req.path == "/books/first.epub" {
                await openAGate.enterAndWait()
            }
            return TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: URL(fileURLWithPath: req.path).deletingPathExtension().lastPathComponent
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        let openFirst = Task { await app.openDocument(path: "/books/first.epub") }
        await openAGate.waitUntilEntered()
        #expect(app.document.isOpening)

        // Observe the exact synchronous transition `isOpening: true -> false` inside `runOpenLoop`
        // (before `openFirst` resumes from `await task.value`) and immediately enqueue `second.epub`.
        @MainActor
        final class TaskBox {
            var task: Task<Void, Never>?
        }
        let secondBox = TaskBox()
        withObservationTracking {
            _ = app.document.isOpening
        } onChange: {
            Task { @MainActor in
                secondBox.task = Task { @MainActor in
                    await app.openDocument(path: "/books/second.epub")
                }
            }
        }

        await openAGate.release()
        await openFirst.value
        let spawned = await waitUntil { secondBox.task != nil }
        #expect(spawned)
        await secondBox.task?.value

        #expect(app.document.activeDocument?.path == "/books/second.epub")
        #expect(!app.document.isOpening)
        let paths = await backend.openRequests.map(\.path)
        #expect(paths == ["/books/first.epub", "/books/second.epub"])

        await app.shutdown()
    }

    // MARK: - Blocker 4: Worker Termination Document Invalidation & Session Isolation

    @Test("Worker termination invalidates document and keeps capabilities disabled on failed reopen and failed queued replacement")
    func workerTerminationInvalidatesDocumentOnFailedReopenAndReplacement() async {
        let backend = MockBackendService()
        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/original.epub")

        #expect(app.canPlay)
        #expect(app.canRunOCR)
        #expect(app.canExportSection)

        // Trigger mid-session termination
        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Worker died.")
        }
        await app.search(query: "First")

        // Immediately invalidated!
        #expect(!app.isWorkerReady)
        #expect(app.document.activeDocument == nil)
        #expect(!app.canOpenDocument)
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)

        // Case A: Reopen of previous document fails on retryBootstrap -> capabilities MUST remain disabled!
        await backend.setSearchHandler(nil)
        await backend.setOpenHandler { req in
            if req.path == "/books/original.epub" {
                throw ReaderError.workerFailure(operation: .open, message: "File deleted.")
            }
            return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Fresh")
        }
        await app.retryBootstrap()

        #expect(app.isWorkerReady)
        #expect(app.canOpenDocument)
        #expect(app.document.activeDocument == nil)
        #expect(app.document.openError == .workerFailure(operation: .open, message: "File deleted."))
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)

        // Opening a valid document restores capabilities.
        await app.openDocument(path: "/books/fresh.epub")
        #expect(app.document.activeDocument?.path == "/books/fresh.epub")
        #expect(app.canPlay)
        #expect(app.canRunOCR)
        #expect(app.canExportSection)

        // Case B: Terminate again, queue a replacement path that fails -> old document NOT retained or reopened!
        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Worker died again.")
        }
        await app.search(query: "First")
        #expect(app.document.activeDocument == nil)

        await app.openDocument(path: "/books/broken-replacement.epub")
        #expect(app.document.queuedOpenPath == "/books/broken-replacement.epub")

        await backend.setSearchHandler(nil)
        await backend.setOpenHandler { req in
            if req.path == "/books/broken-replacement.epub" {
                throw ReaderError.workerFailure(operation: .open, message: "Unreadable replacement.")
            }
            return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Other")
        }
        await app.retryBootstrap()

        #expect(app.isWorkerReady)
        #expect(app.canOpenDocument)
        #expect(app.document.activeDocument == nil)
        #expect(app.document.openError == .workerFailure(operation: .open, message: "Unreadable replacement."))
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)
        let openPaths = await backend.openRequests.map(\.path)
        #expect(openPaths == [
            "/books/original.epub",
            "/books/original.epub",
            "/books/fresh.epub",
            "/books/broken-replacement.epub",
        ])

        await app.shutdown()
    }

    @Test("Late callbacks and errors from previous worker session cannot mutate or terminate recovered session")
    func latePreviousSessionCallbacksAreIsolated() async {
        let searchGate = TestGate()
        let catalogGate = TestGate()
        let ocrGate = TestGate()
        let exportGate = TestGate()

        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: req.path.contains("session2") ? "Session 2" : "Session 1",
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Original text."], pageNumber: 1, needsOCR: true),
                ]
            )
        }
        await backend.setSearchHandler { req in
            if req.query == "session1" {
                await searchGate.enterAndWait()
                return SearchDocumentResult(hits: [
                    SearchHit(sectionIndex: 0, sectionTitle: "Page 1", chunkIndex: 0, snippet: "Stale S1 Hit"),
                ])
            }
            return SearchDocumentResult(hits: [
                SearchHit(sectionIndex: 0, sectionTitle: "Page 1", chunkIndex: 0, snippet: "Fresh S2 Hit"),
            ])
        }
        await backend.setListSpeechModelsHandler { req in
            if req.backend == "https://s1.example.ts.net" {
                await catalogGate.enterAndWait()
                throw ReaderError.workerTerminated(detail: "Late S1 termination!")
            }
            return ListSpeechModelsResult(models: [
                SpeechCatalogEntry(id: "s2_model", name: "S2 Model", isInstalled: true),
            ])
        }
        await backend.setOCRHandler { req in
            if req.document == 1 {
                await ocrGate.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(index: 0, title: "Stale OCR", texts: ["Stale OCR."], ocrApplied: true, isOCRChunks: true)
                )
            }
            return OCRSectionResult(
                section: TestFixtures.makeSection(index: 0, title: "S2 OCR", texts: ["S2 OCR."], ocrApplied: true, isOCRChunks: true)
            )
        }
        await backend.setExportAudioHandler { req, _ in
            if req.path == "/tmp/s1-export.wav" {
                await exportGate.enterAndWait()
                return ExportAudioResult(path: req.path)
            }
            return ExportAudioResult(path: req.path)
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/session1.pdf")

        // Launch in-flight operations on Session 1
        let s1Search = Task { await app.search(query: "session1") }
        let s1Catalog = Task { await app.listSpeechModels(backend: "https://s1.example.ts.net") }
        let s1OCR = Task { await app.runOCR() }
        let s1Export = Task { await app.exportCurrentSection(to: "/tmp/s1-export.wav") }
        await searchGate.waitUntilEntered()
        await catalogGate.waitUntilEntered()
        await ocrGate.waitUntilEntered()
        await exportGate.waitUntilEntered()

        // Terminate Session 1 via another operation (bookmark)
        await backend.setAddBookmarkHandler { _ in
            throw ReaderError.workerTerminated(detail: "Session 1 crashed.")
        }
        await app.addBookmark()
        #expect(!app.isWorkerReady)
        #expect(app.document.activeDocument == nil)
        #expect(!app.export.isExporting)
        #expect(app.export.error == .workerTerminated(detail: "Session 1 crashed."))

        // Recover on Session 2 and open a fresh document
        await backend.setAddBookmarkHandler(nil)
        await app.openDocument(path: "/books/session2.pdf")
        await app.retryBootstrap()
        #expect(app.isWorkerReady)
        #expect(app.document.activeDocument?.path == "/books/session2.pdf")
        await app.search(query: "session2")
        #expect(app.search.hits.map(\.snippet) == ["Fresh S2 Hit"])
        await app.listSpeechModels(backend: "https://s2.example.ts.net")
        #expect(app.speechSettings.catalogModels.map(\.id) == ["s2_model"])

        // Release ALL late Session 1 callbacks (including a late `.workerTerminated` error!)
        await searchGate.release()
        await catalogGate.release()
        await ocrGate.release()
        await exportGate.release()
        await s1Search.value
        await s1Catalog.value
        await s1OCR.value
        await s1Export.value

        // Session 2 must be completely unharmed!
        #expect(app.isWorkerReady)
        #expect(app.bootstrapState == .ready)
        #expect(app.lastError == nil)
        #expect(app.document.activeDocument?.path == "/books/session2.pdf")
        #expect(app.document.currentChunks.map(\.text) == ["Original text."])
        #expect(app.search.hits.map(\.snippet) == ["Fresh S2 Hit"])
        #expect(app.speechSettings.catalogModels.map(\.id) == ["s2_model"])
        #expect(app.export.lastExportedPath == nil)

        await app.shutdown()
    }

    // MARK: - Blocker 5: Honest Export Dismissal & Eventual Disk Contents

    @Test("Dismissing export progress keeps tracking job through eventual overwrite of existing file and surfaces terminal completion or error")
    func exportProgressDismissalTracksEventualDiskOverwriteAndErrors() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderStateExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let existingFileURL = tempDir.appendingPathComponent("chapter1.wav")
        let conflictFileURL = tempDir.appendingPathComponent("conflict.wav")
        let failingFileURL = tempDir.appendingPathComponent("failing.wav")
        let oldContents = Data("OLD_EXISTING_WAV_DATA".utf8)
        let newContents = Data("NEW_WORKER_EXPORTED_WAV_DATA".utf8)
        try oldContents.write(to: existingFileURL)

        let exportGate = TestGate()
        let backend = MockBackendService()
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await exportGate.enterAndWait()
            try newContents.write(to: URL(fileURLWithPath: req.path), options: .atomic)
            onProgress(ExportProgress(completed: req.texts.count, total: req.texts.count))
            return ExportAudioResult(path: req.path)
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/export.epub")

        // Start export over existing file, dismiss progress, verify conflicting export is blocked
        let exportTask = Task { await app.exportCurrentSection(to: existingFileURL.path) }
        await exportGate.waitUntilEntered()
        #expect(app.export.isExporting)
        #expect(app.export.isProgressPresented)
        #expect(app.export.canDismissProgress)

        app.dismissExportProgress()
        #expect(app.export.isExporting)
        #expect(!app.export.isProgressPresented)
        #expect(app.export.isProgressDismissed)
        #expect(!app.export.canDismissProgress)
        #expect(app.export.destinationPath == existingFileURL.path)
        #expect(!app.canExportSection)
        #expect(app.statusMessage == "Export continuing in background…")

        // Re-present and dismiss again
        app.presentExportProgress()
        #expect(app.export.isProgressPresented)
        app.dismissExportProgress()
        #expect(!app.export.isProgressPresented)

        // Conflicting export while dismissed is disallowed!
        await app.exportCurrentSection(to: conflictFileURL.path)
        #expect(await backend.exportRequests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: conflictFileURL.path))

        // Release worker export -> existing file is replaced on disk and actual completion is surfaced!
        await exportGate.release()
        await exportTask.value

        #expect(!app.export.isExporting)
        #expect(!app.export.isProgressPresented)
        #expect(app.export.lastExportedPath == existingFileURL.path)
        #expect(app.export.error == nil)
        #expect(app.statusMessage == "Exported chapter1.wav")
        #expect(app.canExportSection)
        let eventualData = try Data(contentsOf: existingFileURL)
        #expect(eventualData == newContents)

        // Dismissed export that fails MUST surface its actual error and re-enable exports!
        let failGate = TestGate()
        await backend.setExportAudioHandler { req, onProgress in
            onProgress(ExportProgress(completed: 1, total: req.texts.count))
            await failGate.enterAndWait()
            throw ReaderError.exportFailed(message: "No space left on device.")
        }
        let failingTask = Task { await app.exportCurrentSection(to: failingFileURL.path) }
        await failGate.waitUntilEntered()
        app.dismissExportProgress()
        #expect(app.export.isExporting)
        #expect(!app.canExportSection)

        await failGate.release()
        await failingTask.value

        #expect(!app.export.isExporting)
        #expect(app.export.error == .exportFailed(message: "No space left on device."))
        #expect(app.lastError == .exportFailed(message: "No space left on device."))
        #expect(app.canExportSection)

        await app.shutdown()
    }

    // MARK: - Blocker 6: Ordinary Flush vs Shutdown Exclusive Ownership (No Spin)

    @Test("Ordinary flush exits cleanly without spinning when shutdown takes over with pending second preference and position updates")
    func ordinaryFlushExitsWhenShutdownTakesOverWithPendingUpdates() async throws {
        let prefsGate = TestGate()
        let posGate = TestGate()
        actor FirstWriteFlags {
            var prefsBlocked = false
            var posBlocked = false
            func takePrefs() -> Bool {
                if prefsBlocked { return false }
                prefsBlocked = true
                return true
            }
            func takePos() -> Bool {
                if posBlocked { return false }
                posBlocked = true
                return true
            }
        }
        let flags = FirstWriteFlags()
        let backend = MockBackendService()
        await backend.setUpdatePreferencesHandler { _ in
            if await flags.takePrefs() {
                await prefsGate.enterAndWait()
            }
        }
        await backend.setUpdatePositionHandler { _ in
            if await flags.takePos() {
                await posGate.enterAndWait()
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/flush-race.epub")

        // Queue first gated pref write + second pending pref write
        await app.setTheme(.sepia)
        await prefsGate.waitUntilEntered()
        await app.setFontSize(24)

        // Queue first gated position write + second pending position write
        await app.navigate(toSection: 0, chunk: 1)
        await posGate.waitUntilEntered()
        await app.navigate(toSection: 1, chunk: 0)

        // Start ordinary flush (suspends awaiting gated writes)
        let ordinaryFlush = Task { await app.flushPendingPersistence() }
        await Task.yield()

        // Start shutdown (takes exclusive flush ownership while second updates are pending!)
        let shutdownTask = Task { await app.shutdown() }
        await Task.yield()

        // Release both gates -> ordinaryFlush MUST exit promptly without spinning, shutdown flushes all second updates before stop!
        await prefsGate.release()
        await posGate.release()

        await ordinaryFlush.value
        await shutdownTask.value

        #expect(app.isShutDown)
        #expect(!app.isWorkerReady)
        let patches = await backend.preferencesPatches
        #expect(patches.contains(where: { $0.fontSize == 24 }))
        let positions = await backend.positionRequests
        #expect(positions.last == UpdatePositionRequest(path: "/books/flush-race.epub", section: 1, chunk: 0))

        let log = await backend.eventLog
        let stopIndex = try #require(log.lastIndex(of: "stop"))
        let lastPosIndex = try #require(log.lastIndex(of: "position:/books/flush-race.epub:1:0"))
        let lastPrefIndex = try #require(log.lastIndex(of: "preferences"))
        #expect(lastPosIndex < stopIndex)
        #expect(lastPrefIndex < stopIndex)
    }

    // MARK: - Blocker 7: Consistent Speech Catalog & Loading Invalidation

    @Test("Configure and local reset invalidate in-flight catalog listing and discard stale success and error replies")
    func speechCatalogInvalidatedOnConfigureAndResetDuringListing() async throws {
        let backend = MockBackendService()
        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()

        // Case A: Local reset during in-flight catalog listing -> clears loading & discards stale success reply!
        do {
            let listGate = TestGate()
            await backend.setListSpeechModelsHandler { _ in
                await listGate.enterAndWait()
                return ListSpeechModelsResult(models: [
                    SpeechCatalogEntry(id: "stale_a", name: "Stale A", isInstalled: true),
                ])
            }

            let listTask = Task { await app.listSpeechModels(backend: "https://server-a.example.ts.net") }
            await listGate.waitUntilEntered()
            #expect(app.speechSettings.isLoadingCatalog)

            await app.resetSpeechToLocalDefault()
            #expect(!app.speechSettings.isLoadingCatalog)
            #expect(app.speechSettings.catalogModels.isEmpty)
            #expect(app.speechSettings.backendURLDraft.isEmpty)

            await listGate.release()
            await listTask.value
            #expect(!app.speechSettings.isLoadingCatalog)
            #expect(app.speechSettings.catalogModels.isEmpty)
            #expect(app.speechSettings.catalogError == nil)
        }

        // Case B: Local reset during in-flight catalog listing that FAILS -> discards stale error reply!
        do {
            let listGate = TestGate()
            await backend.setListSpeechModelsHandler { _ in
                await listGate.enterAndWait()
                throw ReaderError.modelConfigurationFailed(message: "Stale server A timeout.")
            }

            let listTask = Task { await app.listSpeechModels(backend: "https://server-a.example.ts.net") }
            await listGate.waitUntilEntered()

            await app.resetSpeechToLocalDefault()
            await listGate.release()
            await listTask.value

            #expect(!app.speechSettings.isLoadingCatalog)
            #expect(app.speechSettings.catalogError == nil)
            #expect(app.lastError == nil)
        }

        // Case C: Existing catalog for server A is cleared when configureSpeech switches to server B!
        do {
            await backend.setListSpeechModelsHandler { _ in
                ListSpeechModelsResult(models: [
                    SpeechCatalogEntry(id: "server_a_model", name: "Server A Model", isInstalled: true),
                ])
            }
            await app.listSpeechModels(backend: "https://server-a.example.ts.net")
            #expect(app.speechSettings.catalogModels.map(\.id) == ["server_a_model"])

            await app.configureSpeech(backend: "https://server-b.example.ts.net", repo: "owner/server-b-model")
            #expect(app.speechSettings.backendURLDraft == "https://server-b.example.ts.net")
            #expect(app.speechSettings.catalogModels.isEmpty)
            #expect(!app.speechSettings.isLoadingCatalog)
        }

        // Case D: In-flight listing for server A invalidated when configureSpeech switches to server B!
        do {
            let listGate = TestGate()
            await backend.setListSpeechModelsHandler { _ in
                await listGate.enterAndWait()
                return ListSpeechModelsResult(models: [
                    SpeechCatalogEntry(id: "stale_from_a", name: "Stale A", isInstalled: false),
                ])
            }
            let listTask = Task { await app.listSpeechModels(backend: "https://server-a.example.ts.net") }
            await listGate.waitUntilEntered()

            await app.configureSpeech(backend: "https://server-b.example.ts.net", repo: "owner/server-b-model")
            #expect(!app.speechSettings.isLoadingCatalog)

            await listGate.release()
            await listTask.value
            #expect(app.speechSettings.catalogModels.isEmpty)
            #expect(!app.speechSettings.isLoadingCatalog)
        }

        await app.shutdown()
    }

    // MARK: - Suggestions: Position Save Retry, Capped PDF Target Scale, OCR Count Reset & Deferred Auto-OCR

    @Test("Position save failure surfaces error without spinning and supports explicit retryPositionSave")
    func positionSaveFailureAndExplicitRetryWithoutSpin() async {
        actor FailureSwitch {
            var shouldFail = true
            func setFail(_ value: Bool) { shouldFail = value }
            func check() -> Bool { shouldFail }
        }
        let failureSwitch = FailureSwitch()
        let backend = MockBackendService()
        await backend.setUpdatePositionHandler { _ in
            if await failureSwitch.check() {
                throw ReaderError.workerFailure(operation: .position, message: "Database locked.")
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/pos-retry.epub")

        await app.navigate(toSection: 1, chunk: 0)
        await app.flushPendingPersistence()

        // Failed once without spinning!
        #expect(await backend.positionRequests.count == 1)
        #expect(app.document.positionSaveError == .workerFailure(operation: .position, message: "Database locked."))
        #expect(app.lastError == .workerFailure(operation: .position, message: "Database locked."))

        // Explicit retry persists the exact failed position and clears the error!
        await failureSwitch.setFail(false)
        await app.retryPositionSave()
        #expect(await backend.positionRequests.count == 2)
        #expect(await backend.positionRequests.last == UpdatePositionRequest(path: "/books/pos-retry.epub", section: 1, chunk: 0))
        #expect(app.document.positionSaveError == nil)

        await app.shutdown()
    }

    @Test("PDF zoom past maxRenderScale compares capped targetRenderScale and avoids redundant re-renders")
    func cappedPDFTargetRenderScaleAvoidsRedundantRenders() async {
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                format: .pdf,
                sections: [TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Text."], pageNumber: 1)]
            )
        }
        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/capped.pdf")
        let initialRendered = await waitUntil { app.pdf.renderedImageData != nil }
        #expect(initialRendered)

        // Zoom to 2.0 at 2x backing scale -> targetRenderScale reaches cap (4.0) and renders once.
        await app.setPDFZoom(2.0)
        #expect(app.pdf.renderedScale == PDFViewerModel.maxRenderScale)
        let rendersAtCap = await backend.renderRequests.count

        // Further zoom steps (2.25, 2.5, 3.0) stay at capped targetRenderScale 4.0 -> ZERO extra renders!
        await app.zoomInPDF()
        await app.zoomInPDF()
        await app.setPDFZoom(3.0)
        #expect(!app.pdf.needsHigherResolutionRender)
        #expect(await backend.renderRequests.count == rendersAtCap)

        await app.shutdown()
    }

    @Test("OCR count clears on document replacement and auto-OCR defers cleanly for newly visited scanned page")
    func ocrCountResetAndDeferredAutoOCR() async {
        let page0Gate = TestGate()
        let backend = MockBackendService(
            initResult: InitResult(
                preferences: ReaderPreferences(autoOCRScannedPDF: true),
                ocrEngines: [.macOSVision]
            )
        )
        await backend.setOpenHandler { req in
            if req.path == "/books/scanned-two-pages.pdf" {
                return TestFixtures.makeDocument(
                    id: req.document,
                    path: req.path,
                    format: .pdf,
                    sections: [
                        TestFixtures.makeSection(index: 0, title: "Page 1", texts: [], pageNumber: 1, needsOCR: true),
                        TestFixtures.makeSection(index: 1, title: "Page 2", texts: [], pageNumber: 2, needsOCR: true),
                    ]
                )
            }
            return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Replacement")
        }
        await backend.setOCRHandler { req in
            if req.section == 0 {
                await page0Gate.enterAndWait()
            }
            return OCRSectionResult(
                section: TestFixtures.makeSection(
                    index: req.section,
                    title: "Page \(req.section + 1)",
                    texts: ["OCR page \(req.section + 1) sentence."],
                    pageNumber: req.section + 1,
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }

        let app = AppModel(services: makeTestServices(backend: backend))
        await app.bootstrap()
        await app.openDocument(path: "/books/scanned-two-pages.pdf")

        // Page 0 auto-OCR starts and blocks in gate.
        await page0Gate.waitUntilEntered()
        #expect(app.ocr.isRecognizing)
        #expect(app.ocr.recognizingSectionIndex == 0)

        // User visits scanned Page 1 while Page 0 OCR is running -> Page 1 auto-OCR is deferred!
        await app.navigate(toSection: 1, chunk: 0)
        #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // Release Page 0 -> Page 0 finishes AND deferred auto-OCR automatically runs for Page 1!
        await page0Gate.release()
        let bothRecognized = await waitUntil {
            app.document.activeDocument?.section(at: 0)?.ocrApplied == true
                && app.document.activeDocument?.section(at: 1)?.ocrApplied == true
                && !app.ocr.isRecognizing
        }
        #expect(bothRecognized)
        #expect(app.ocr.lastRecognizedChunkCount == 1)
        #expect(await backend.ocrRequests.map(\.section) == [0, 1])

        // Replacing document clears lastRecognizedChunkCount!
        await app.openDocument(path: "/books/other.epub")
        #expect(app.ocr.lastRecognizedChunkCount == nil)

        await app.shutdown()
    }

    // MARK: - Second Revision Blocker 1: Obsolete Open-Loop Defer Cleanup Ownership

    @Test("Obsolete open loop defer released after worker recovery does not clear active opening indicator or guard")
    func obsoleteOpenLoopDeferDoesNotClearRecoveredOpeningState() async {
        let oldOpenGate = TestGate()
        let newOpenGate = TestGate()
        let oldFailOpenGate = TestGate()
        let newOpenGate2 = TestGate()

        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            switch req.path {
            case "/books/s1-slow.epub":
                await oldOpenGate.enterAndWait()
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "S1 Slow")
            case "/books/s2-new.epub":
                await newOpenGate.enterAndWait()
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "S2 New")
            case "/books/s2-slow-fail.epub":
                await oldFailOpenGate.enterAndWait()
                throw ReaderError.workerFailure(operation: .open, message: "Stale S2 open error.")
            case "/books/s3-new.epub":
                await newOpenGate2.enterAndWait()
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "S3 New")
            default:
                return TestFixtures.makeDocument(id: req.document, path: req.path, title: "Loaded")
            }
        }

        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/s1-initial.epub")

        // Case A: Session 1 open completes after Session 2 recovery while Session 2's new open is gated.
        let oldOpenTask = Task { await app.openDocument(path: "/books/s1-slow.epub") }
        await oldOpenGate.waitUntilEntered()
        #expect(app.document.isOpening)
        #expect(app.document.openingPath == "/books/s1-slow.epub")

        // Terminate Session 1 while `s1-slow.epub` is gated.
        await backend.setListSpeechModelsHandler { _ in
            throw ReaderError.workerTerminated(detail: "Session 1 crashed mid-open.")
        }
        await app.listSpeechModels(backend: "https://s1.example.ts.net")
        #expect(!app.isWorkerReady)
        #expect(app.document.activeDocument == nil)
        #expect(!app.document.isOpening)

        // Recover Session 2, load an active document so guards (`canPlay`, `canRunOCR`, `canExportSection`) are meaningful,
        // then start a gated new open on Session 2.
        await backend.setListSpeechModelsHandler(nil)
        await app.openDocument(path: "/books/s2-loaded.epub")
        await app.retryBootstrap()
        #expect(app.isWorkerReady)
        #expect(app.document.activeDocument?.path == "/books/s2-loaded.epub")
        #expect(app.canPlay)
        #expect(app.canRunOCR)
        #expect(app.canExportSection)

        let newOpenTask = Task { await app.openDocument(path: "/books/s2-new.epub") }
        await newOpenGate.waitUntilEntered()
        #expect(app.document.isOpening)
        #expect(app.document.openingPath == "/books/s2-new.epub")
        #expect(app.isAnyOperationLoading)
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)

        // Release old Session 1 open while Session 2's new open is STILL gated!
        await oldOpenGate.release()
        await oldOpenTask.value

        // Opening indicator and command guards MUST remain completely intact!
        #expect(app.document.isOpening)
        #expect(app.document.openingPath == "/books/s2-new.epub")
        #expect(app.isAnyOperationLoading)
        #expect(!app.canPlay)
        #expect(!app.canRunOCR)
        #expect(!app.canExportSection)

        // Attempt guarded commands while new open is still gated -> MUST remain blocked!
        await app.playPause()
        await app.navigate(toSection: 1, chunk: 0, highlight: true)
        #expect(app.playback.state == .idle)
        #expect(await playback.playedRequests.isEmpty)
        #expect(app.document.position == .start)

        // Release Session 2's new open -> completes normally and re-enables capabilities.
        await newOpenGate.release()
        await newOpenTask.value
        #expect(app.document.activeDocument?.path == "/books/s2-new.epub")
        #expect(!app.document.isOpening)
        #expect(app.document.openingPath == nil)
        #expect(app.canPlay)

        // Case B: Obsolete open throwing an error after recovery while Session 3's new open is gated.
        let oldFailOpenTask = Task { await app.openDocument(path: "/books/s2-slow-fail.epub") }
        await oldFailOpenGate.waitUntilEntered()

        await backend.setListSpeechModelsHandler { _ in
            throw ReaderError.workerTerminated(detail: "Session 2 crashed mid-open.")
        }
        await app.listSpeechModels(backend: "https://s2.example.ts.net")
        await backend.setListSpeechModelsHandler(nil)
        await app.openDocument(path: "/books/s3-loaded.epub")
        await app.retryBootstrap()
        #expect(app.document.activeDocument?.path == "/books/s3-loaded.epub")

        let newOpenTask2 = Task { await app.openDocument(path: "/books/s3-new.epub") }
        await newOpenGate2.waitUntilEntered()

        await oldFailOpenGate.release()
        await oldFailOpenTask.value

        #expect(app.document.isOpening)
        #expect(app.document.openingPath == "/books/s3-new.epub")
        #expect(!app.canPlay)
        #expect(app.document.openError == nil)
        #expect(app.lastError == nil)

        await newOpenGate2.release()
        await newOpenTask2.value
        #expect(app.document.activeDocument?.path == "/books/s3-new.epub")
        #expect(!app.document.isOpening)
        #expect(app.canPlay)

        await app.shutdown()
    }

    // MARK: - Second Revision Blocker 2: Play/Pause vs Older Navigation & Selection Post-Stop Suspension

    @Test("Play/Pause during older navigation or selection post-stop suspension starts fresh playback and supersedes older command")
    func playPauseSupersedesSuspendedNavigationAndSelectionPostStop() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/playpause-race.epub")

        actor GateOnce {
            var gated = false
            func take() -> Bool {
                if gated { return false }
                gated = true
                return true
            }
        }

        // Case A: Playing -> older navigate suspended post-stop -> playPause() must start playback at current position
        // without toggling the idle engine and must supersede the older navigation.
        do {
            await app.readFrom(chunkIndex: 0)
            #expect(app.playback.state == .playing)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

            let stopGate = TestGate()
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleNav = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGate.waitUntilEntered()
            // Stopped state must already be published before post-stop suspension!
            #expect(app.playback.state == .idle)
            #expect(await playback.state == .idle)

            await app.playPause()
            #expect(await playback.toggleCount == 0)
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "First sentence.")
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

            await stopGate.release()
            await staleNav.value

            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == 0)
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "First sentence.")
            #expect(app.statusMessage == "Playing")
            #expect(await playback.toggleCount == 0)
        }

        // Case B: Playing -> older readSelection suspended post-stop -> playPause() must start document playback
        // without toggling the idle engine and must supersede the older selection before chunking.
        do {
            let stopGate = TestGate()
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleSelection = Task { await app.readSelection("Stale selection text.") }
            await stopGate.waitUntilEntered()
            #expect(app.playback.state == .idle)
            #expect(await playback.state == .idle)

            await app.playPause()
            #expect(await playback.toggleCount == 0)
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "First sentence.")

            await stopGate.release()
            await staleSelection.value

            #expect(!app.playback.isNarratingSelection)
            #expect(await backend.chunkSelectionRequests.isEmpty)
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "First sentence.")
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.statusMessage == "Playing")
            #expect(await playback.toggleCount == 0)
        }

        // Case C: Paused -> older navigate suspended post-stop -> playPause() must start playback cleanly
        // without calling togglePlayPause on the idle engine and must supersede the older navigation.
        do {
            await playback.setStopHandler(nil)
            await app.playPause() // playing -> paused (toggleCount becomes 1)
            await playback.waitForAllEventsConsumed()
            #expect(app.playback.state == .paused)
            #expect(await playback.toggleCount == 1)

            let stopGate = TestGate()
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let staleNav = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGate.waitUntilEntered()
            #expect(app.playback.state == .idle)

            await app.playPause()
            await stopGate.release()
            await staleNav.value

            #expect(await playback.toggleCount == 1)
            #expect(app.playback.state == .playing)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.playback.activeRequest?.text == "First sentence.")
        }

        await playback.setStopHandler(nil)
        await app.shutdown()
    }

    // MARK: - Second Revision Blocker 3: Idempotent retryBootstrap When Already Ready

    @Test("retryBootstrap while ready is idempotent and preserves worker session identity, active document, and command readiness")
    func retryBootstrapWhenReadyIsIdempotent() async {
        let searchGate = TestGate()
        let backend = MockBackendService()
        await backend.setOpenHandler { req in
            TestFixtures.makeDocument(
                id: req.document,
                path: req.path,
                title: "Active PDF",
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(index: 0, title: "Page 1", texts: ["First sentence.", "Second sentence."], pageNumber: 1, needsOCR: true),
                ]
            )
        }
        await backend.setSearchHandler { req in
            if req.query == "session-identity" {
                await searchGate.enterAndWait()
                return SearchDocumentResult(hits: [
                    SearchHit(sectionIndex: 0, sectionTitle: "Page 1", chunkIndex: 0, snippet: "Same session hit"),
                ])
            }
            return SearchDocumentResult(hits: [
                SearchHit(sectionIndex: 0, sectionTitle: "Page 1", chunkIndex: 0, snippet: "Post-retry hit"),
            ])
        }

        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/active.pdf")

        #expect(await backend.startCount == 1)
        #expect(await backend.stopCount == 0)
        #expect(await backend.initCount == 1)
        #expect(await backend.activeWorkerDocumentID == 1)
        #expect(app.document.activeDocument?.id == 1)
        let subscriptionsBefore = await playback.totalSubscriptionCount

        // Gate an in-flight search BEFORE calling retryBootstrap() so we verify workerSessionID did NOT advance!
        let inFlightSearch = Task { await app.search(query: "session-identity") }
        await searchGate.waitUntilEntered()

        // Calling retryBootstrap() while already ready MUST be a complete no-op on worker & session identity!
        await app.retryBootstrap()

        #expect(await backend.startCount == 1)
        #expect(await backend.stopCount == 0)
        #expect(await backend.initCount == 1)
        #expect(await backend.activeWorkerDocumentID == 1)
        #expect(await playback.totalSubscriptionCount == subscriptionsBefore)
        #expect(app.isWorkerReady)
        #expect(app.bootstrapState == .ready)
        #expect(app.document.activeDocument?.id == 1)
        #expect(app.canOpenDocument)
        #expect(app.canPlay)
        #expect(app.canRunOCR)
        #expect(app.canExportSection)
        #expect(app.canConfigureSpeech)

        // Releasing the pre-retry in-flight search commits its hit -> proves workerSessionID was untouched!
        await searchGate.release()
        await inFlightSearch.value
        #expect(app.search.hits.map(\.snippet) == ["Same session hit"])
        #expect(app.search.error == nil)

        // Document-scoped commands still succeed against DocumentID == 1 with zero errors!
        await app.addBookmark()
        #expect(app.library.bookmarks.count == 1)
        #expect(await backend.addBookmarkRequests.last?.document == 1)

        await app.search(query: "after-retry")
        #expect(app.search.hits.map(\.snippet) == ["Post-retry hit"])
        #expect(app.search.error == nil)
        #expect(await backend.searchRequests.last?.document == 1)

        await app.playPause()
        #expect(app.playback.state == .playing)

        // Even while playing, retryBootstrap() while ready remains idempotent and preserves playback!
        await app.retryBootstrap()
        #expect(await backend.startCount == 1)
        #expect(await backend.stopCount == 0)
        #expect(app.playback.state == .playing)
        #expect(app.document.activeDocument?.id == 1)

        // After an actual termination, retryBootstrap() DOES restart and recover cleanly!
        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Genuine worker crash.")
        }
        await app.search(query: "crash")
        #expect(!app.isWorkerReady)
        #expect(app.document.activeDocument == nil)

        await backend.setSearchHandler(nil)
        await app.retryBootstrap()
        #expect(app.isWorkerReady)
        #expect(await backend.stopCount == 1)
        #expect(await backend.startCount == 2)
        #expect(app.document.activeDocument?.id == 2)
        #expect(await backend.activeWorkerDocumentID == 2)
        #expect(app.canPlay)

        await app.shutdown()
    }

    // MARK: - Suggestions: Voice Change During Initial Playback Preparation & Termination Recovery Barrier

    @Test("Voice change during initial playback preparation before active state supersedes stale voice and plays new voice")
    func voiceChangeDuringInitialPlaybackPreparation() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/prep-voice.epub")
        #expect(app.preferences.activeVoice == "Easton")

        actor GateOnce {
            var gated = false
            func take() -> Bool {
                if gated { return false }
                gated = true
                return true
            }
        }

        // Case A: Voice changes while initial playback is suspended in pre-play stop (state still `.idle`).
        do {
            let stopGate = TestGate()
            let gateOnce = GateOnce()
            await playback.setStopHandler {
                if await gateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let initialPlay = Task { await app.playPause() }
            await stopGate.waitUntilEntered()
            #expect(app.playback.state == .idle)
            #expect(!app.playback.isActive)

            await app.setVoice("Nova")

            await stopGate.release()
            await initialPlay.value

            #expect(app.preferences.activeVoice == "Nova")
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.voice == "Nova")
            #expect(app.playback.prefetchedRequest?.voice == "Nova")
            #expect(await playback.playedRequests.map(\.voice) == ["Nova"])
            #expect(await playback.clearCacheCount == 1)
        }

        // Case B: Voice changes while initial `play()` is suspended synthesizing before transitioning to `.playing` (state still `.idle`).
        do {
            await playback.setStopHandler(nil)
            await app.stopPlayback()
            #expect(app.playback.state == .idle)

            let playGate = TestGate()
            await playback.setPlayHandler { req in
                if req.voice == "Nova" {
                    let stopsAtEntry = await playback.stopCount
                    await playGate.enterAndWait()
                    // Mirrors production AudioPlaybackService cancelling in-flight synthesis when stop() runs.
                    if await playback.stopCount == stopsAtEntry {
                        await playback.emit(.stateChanged(.playing))
                    }
                } else {
                    await playback.emit(.stateChanged(.playing))
                }
            }

            let initialPlay = Task { await app.readFrom(chunkIndex: 0) }
            await playGate.waitUntilEntered()
            #expect(app.playback.state == .idle)
            #expect(!app.playback.isActive)

            await app.setVoice("Easton")

            await playGate.release()
            await initialPlay.value

            #expect(app.preferences.activeVoice == "Easton")
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.voice == "Easton")
            #expect(app.playback.prefetchedRequest?.voice == "Easton")
            #expect(await playback.clearCacheCount == 2)
        }

        await playback.setPlayHandler(nil)
        await app.shutdown()
    }

    @Test("Termination-triggered playback stop completes before recovery barrier and cannot stop recovered playback")
    func terminationTriggeredStopCannotStopRecoveredPlayback() async throws {
        actor OrderRecorder {
            var events: [String] = []
            func record(_ event: String) {
                events.append(event)
            }
        }
        actor GateOnce {
            var gated = false
            func take() -> Bool {
                if gated { return false }
                gated = true
                return true
            }
        }

        let order = OrderRecorder()
        let terminationStopGate = TestGate()
        let gateOnce = GateOnce()

        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/barrier.epub")
        await app.playPause()
        #expect(app.playback.state == .playing)

        // Instrument termination-triggered playback stop and recovered worker start / playback start.
        await playback.setStopHandler {
            if await gateOnce.take() {
                await order.record("term_stop_entered")
                await terminationStopGate.enterAndWait()
                await order.record("term_stop_completed")
            }
        }
        await backend.setStartHandler {
            await order.record("recovered_start")
        }
        await playback.setPlayHandler { _ in
            await order.record("recovered_play")
            await playback.emit(.stateChanged(.playing))
        }

        // Trigger mid-session worker termination; its async playback stop blocks on `terminationStopGate`.
        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Worker died while playing.")
        }
        await app.search(query: "trigger")
        await terminationStopGate.waitUntilEntered()
        #expect(!app.isWorkerReady)

        // Start recovery while termination-triggered stop is still gated -> barrier MUST hold recovery!
        await backend.setSearchHandler(nil)
        let recoveryTask = Task { await app.retryBootstrap() }
        let enteredBootstrapping = await waitUntil { app.bootstrapState == .bootstrapping }
        #expect(enteredBootstrapping)
        #expect(!app.isWorkerReady)
        #expect(await backend.startCount == 1)

        // Release termination-triggered stop -> barrier clears, recovery finishes, recovered playback succeeds!
        await terminationStopGate.release()
        await recoveryTask.value
        #expect(app.isWorkerReady)
        #expect(app.document.activeDocument?.path == "/books/barrier.epub")

        await app.playPause()
        #expect(app.playback.state == .playing)
        #expect(await playback.state == .playing)
        #expect(app.playback.activeRequest?.text == "First sentence.")

        let events = await order.events
        let termStopDoneIdx = try #require(events.firstIndex(of: "term_stop_completed"))
        let recoveredStartIdx = try #require(events.firstIndex(of: "recovered_start"))
        let recoveredPlayIdx = try #require(events.firstIndex(of: "recovered_play"))
        #expect(termStopDoneIdx < recoveredStartIdx)
        #expect(recoveredStartIdx < recoveredPlayIdx)

        await playback.setStopHandler(nil)
        await playback.setPlayHandler(nil)
        await app.shutdown()
    }

    // MARK: - Third Revision Blocker 1: Ordinary Stop During Bootstrap Subscription

    @Test("Ordinary stop during gated bootstrap and recovery events subscription does not stall startup or queued open, while shutdown cleanup still aborts")
    func ordinaryStopDuringBootstrapSubscriptionDoesNotStallStartupOrRecovery() async {
        // Case A: Initial bootstrap gated at playback.events() with queued open -> ordinary stopPlayback() must NOT invalidate subscription!
        do {
            let eventsGate = TestGate()
            actor GateOnce {
                var gated = false
                func take() -> Bool {
                    if gated { return false }
                    gated = true
                    return true
                }
            }
            let gateOnce = GateOnce()

            let backend = MockBackendService()
            let playback = MockPlaybackService()
            await playback.setEventsHandler {
                if await gateOnce.take() {
                    await eventsGate.enterAndWait()
                }
            }

            let app = AppModel(
                services: makeTestServices(backend: backend, playback: playback),
                initialDocumentPath: "/books/queued-at-startup.epub"
            )
            let bootstrapTask = Task { await app.bootstrap() }
            await eventsGate.waitUntilEntered()

            #expect(app.bootstrapState == .bootstrapping)
            #expect(!app.isWorkerReady)
            #expect(app.document.queuedOpenPath == "/books/queued-at-startup.epub")

            // Ordinary Stop while bootstrap awaits playback events subscription MUST be a guarded no-op!
            await app.stopPlayback()
            #expect(await playback.stopCount == 0)
            #expect(app.bootstrapState == .bootstrapping)

            // Queue a newer open before subscription releases to verify latest queued open drains too.
            await app.openDocument(path: "/books/queued-latest.epub")
            #expect(app.document.queuedOpenPath == "/books/queued-latest.epub")

            await eventsGate.release()
            await bootstrapTask.value

            #expect(app.bootstrapState == .ready)
            #expect(app.isWorkerReady)
            #expect(app.document.queuedOpenPath == nil)
            #expect(app.document.activeDocument?.path == "/books/queued-latest.epub")
            #expect(await backend.openRequests.map(\.path) == ["/books/queued-latest.epub"])
            #expect(await playback.totalSubscriptionCount == 1)
            #expect(app.canPlay)
            await app.playPause()
            #expect(app.playback.state == .playing)
            #expect(await playback.activeSubscriberCount == 1)

            // Case B: Recovery via retryBootstrap() after worker termination gated at playback.events() -> ordinary Stop does NOT stall recovery!
            await backend.setSearchHandler { _ in
                throw ReaderError.workerTerminated(detail: "Worker crashed.")
            }
            await app.search(query: "trigger-crash")
            #expect(!app.isWorkerReady)
            #expect(app.document.activeDocument == nil)

            await backend.setSearchHandler(nil)
            await app.openDocument(path: "/books/queued-after-crash.epub")
            #expect(app.document.queuedOpenPath == "/books/queued-after-crash.epub")

            let recoveryEventsGate = TestGate()
            let recoveryGateOnce = GateOnce()
            await playback.setEventsHandler {
                if await recoveryGateOnce.take() {
                    await recoveryEventsGate.enterAndWait()
                }
            }

            let recoveryTask = Task { await app.retryBootstrap() }
            await recoveryEventsGate.waitUntilEntered()
            #expect(app.bootstrapState == .bootstrapping)
            #expect(!app.isWorkerReady)

            let stopsBeforeOrdinaryStop = await playback.stopCount
            await app.stopPlayback()
            #expect(await playback.stopCount == stopsBeforeOrdinaryStop)

            await recoveryEventsGate.release()
            await recoveryTask.value

            #expect(app.bootstrapState == .ready)
            #expect(app.isWorkerReady)
            #expect(app.document.queuedOpenPath == nil)
            #expect(app.document.activeDocument?.path == "/books/queued-after-crash.epub")
            #expect(await playback.totalSubscriptionCount == 3)
            #expect(app.canPlay)
            await app.playPause()
            #expect(app.playback.state == .playing)
            #expect(await playback.activeSubscriberCount == 1)

            await playback.setEventsHandler(nil)
            await app.shutdown()
        }

        // Case C: shutdown() while bootstrap is gated at playback.events() MUST still abort startup and clean up!
        do {
            let shutdownEventsGate = TestGate()
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            await playback.setEventsHandler {
                await shutdownEventsGate.enterAndWait()
            }

            let app = AppModel(
                services: makeTestServices(backend: backend, playback: playback),
                initialDocumentPath: "/books/never-opened-on-shutdown.epub"
            )
            let bootstrapTask = Task { await app.bootstrap() }
            await shutdownEventsGate.waitUntilEntered()
            #expect(app.bootstrapState == .bootstrapping)

            await app.shutdown()
            await shutdownEventsGate.release()
            await bootstrapTask.value

            #expect(app.isShutDown)
            #expect(!app.isWorkerReady)
            #expect(app.bootstrapState != .ready)
            #expect(app.document.activeDocument == nil)
            #expect(app.document.queuedOpenPath == nil)
            #expect(await backend.openRequests.isEmpty)
            #expect(await backend.stopCount == 1)
            #expect(await playback.stopCount >= 1)
            await playback.waitForActiveSubscriberCount(0)
            #expect(await playback.activeSubscriberCount == 0)
        }
    }

    // MARK: - Third Revision Blocker 2: OCR Completion During Post-Stop Navigation Suspension

    @Test("OCR completing during post-stop navigation suspension preserves destination and OCR section, distinguishes committed navigation, and protects newer playback and sessions")
    func ocrDuringPostStopNavigationSuspensionPreservesNavigationAndGuards() async {
        actor GateOnce {
            var gated = false
            func take() -> Bool {
                if gated { return false }
                gated = true
                return true
            }
        }

        @Sendable func makeScannedPDF(id: DocumentID, path: String, title: String = "Scanned PDF") -> OpenedDocument {
            TestFixtures.makeDocument(
                id: id,
                path: path,
                title: title,
                format: .pdf,
                sections: [
                    TestFixtures.makeSection(
                        index: 0,
                        title: "Page 1",
                        texts: ["Pre-OCR A.", "Pre-OCR B."],
                        pageNumber: 1,
                        needsOCR: true
                    ),
                    TestFixtures.makeSection(
                        index: 1,
                        title: "Page 2",
                        texts: ["Page 2 text."],
                        pageNumber: 2,
                        needsOCR: false
                    ),
                ]
            )
        }

        // Case A: Cross-section navigation (0,0) -> (1,0) suspended post-stop while OCR completes for visible section 0.
        do {
            let ocrGate = TestGate()
            let stopGate = TestGate()
            let stopGateOnce = GateOnce()

            let backend = MockBackendService()
            await backend.setOpenHandler { req in
                makeScannedPDF(id: req.document, path: req.path)
            }
            await backend.setOCRHandler { req in
                await ocrGate.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["OCR 1.", "OCR 2."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/ocr-nav-cross.pdf")
            await app.playPause()
            #expect(app.playback.state == .playing)

            let ocrTask = Task { await app.runOCR() }
            await ocrGate.waitUntilEntered()
            #expect(app.ocr.isRecognizing)

            let stopsBeforeNav = await playback.stopCount
            await playback.setStopHandler {
                if await stopGateOnce.take() {
                    await stopGate.enterAndWait()
                }
            }

            let navTask = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGate.waitUntilEntered()
            // Post-stop suspension: engine and state are already `.idle`, navigation has not committed yet.
            #expect(app.playback.state == .idle)
            #expect(await playback.state == .idle)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))

            // Complete OCR while navigation is suspended post-stop!
            await ocrGate.release()
            await ocrTask.value

            #expect(!app.ocr.isRecognizing)
            #expect(app.ocr.lastRecognizedChunkCount == 2)
            #expect(app.document.activeDocument?.section(at: 0)?.ocrApplied == true)
            #expect(app.document.activeDocument?.section(at: 0)?.chunks.map(\.text) == ["OCR 1.", "OCR 2."])
            // OCR MUST NOT perform a second stop while navigation already owns the stop!
            #expect(await playback.stopCount == stopsBeforeNav + 1)

            // Release post-stop navigation suspension -> user's destination (1, 0) commits cleanly!
            await stopGate.release()
            await navTask.value
            await app.flushPendingPersistence()

            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == 0)
            #expect(app.document.activeDocument?.section(at: 0)?.ocrApplied == true)
            #expect(app.document.activeDocument?.section(at: 0)?.chunks.map(\.text) == ["OCR 1.", "OCR 2."])
            #expect(await playback.stopCount == stopsBeforeNav + 1)
            #expect(await backend.positionRequests.last == UpdatePositionRequest(path: "/books/ocr-nav-cross.pdf", section: 1, chunk: 0))

            await playback.setStopHandler(nil)
            await app.shutdown()
        }

        // Case B: Same-section navigation (0,0) -> (0,1) AND shiftSection(by: 1) while playing, both suspended post-stop while OCR completes.
        do {
            let backend = MockBackendService()
            await backend.setOpenHandler { req in
                makeScannedPDF(id: req.document, path: req.path)
            }
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/ocr-nav-same-and-shift.pdf")

            // B1: Same-section navigation (0,0) -> (0,1) with highlight: true
            let ocrGate1 = TestGate()
            let stopGate1 = TestGate()
            let stopGateOnce1 = GateOnce()
            await backend.setOCRHandler { req in
                await ocrGate1.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Same-Sec OCR 0.", "Same-Sec OCR 1."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }

            let ocrTask1 = Task { await app.runOCR() }
            await ocrGate1.waitUntilEntered()
            let stopsBefore1 = await playback.stopCount
            await playback.setStopHandler {
                if await stopGateOnce1.take() {
                    await stopGate1.enterAndWait()
                }
            }

            let sameSecNav = Task { await app.navigate(toSection: 0, chunk: 1, highlight: true) }
            await stopGate1.waitUntilEntered()
            await ocrGate1.release()
            await ocrTask1.value
            #expect(await playback.stopCount == stopsBefore1 + 1)

            await stopGate1.release()
            await sameSecNav.value

            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            #expect(app.document.highlightedChunkIndex == 1)
            #expect(app.document.currentChunks.map(\.text) == ["Same-Sec OCR 0.", "Same-Sec OCR 1."])
            #expect(await playback.stopCount == stopsBefore1 + 1)

            // B2: shiftSection(by: 1) while playing suspended post-stop -> commits (1, 0) AND resumes playback on section 1!
            await playback.setStopHandler(nil)
            await app.readFrom(chunkIndex: 0)
            #expect(app.playback.isActive)

            let ocrGate2 = TestGate()
            let stopGate2 = TestGate()
            let stopGateOnce2 = GateOnce()
            await backend.setOCRHandler { req in
                await ocrGate2.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Shift OCR 0."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            let ocrTask2 = Task { await app.runOCR() }
            await ocrGate2.waitUntilEntered()
            await playback.setStopHandler {
                if await stopGateOnce2.take() {
                    await stopGate2.enterAndWait()
                }
            }

            let shiftTask = Task { await app.shiftSection(by: 1) }
            await stopGate2.waitUntilEntered()
            await ocrGate2.release()
            await ocrTask2.value

            await stopGate2.release()
            await shiftTask.value

            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "Page 2 text.")
            #expect(app.document.activeDocument?.section(at: 0)?.chunks.map(\.text) == ["Shift OCR 0."])

            await playback.setStopHandler(nil)
            await app.shutdown()
        }

        // Case C: Distinguish from ALREADY COMMITTED navigation!
        do {
            let backend = MockBackendService()
            await backend.setOpenHandler { req in
                makeScannedPDF(id: req.document, path: req.path)
            }
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/ocr-committed-nav.pdf")

            // C1: Already committed same-section navigation to (0, 1) + active playback ->
            // OCR completing for visible section 0 (with 1 chunk) MUST still stop stale pre-OCR playback and clamp to (0, 0)!
            let ocrGateC1 = TestGate()
            await backend.setOCRHandler { req in
                await ocrGateC1.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Only 1 OCR chunk."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            let ocrTaskC1 = Task { await app.runOCR() }
            await ocrGateC1.waitUntilEntered()

            // Navigation commits completely, then user starts playing pre-OCR chunk 1.
            await app.navigate(toSection: 0, chunk: 1, highlight: true)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
            await app.playPause()
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "Pre-OCR B.")

            let stopsBeforeOCRC1 = await playback.stopCount
            await ocrGateC1.release()
            await ocrTaskC1.value

            #expect(app.playback.state == .idle)
            #expect(await playback.stopCount == stopsBeforeOCRC1 + 1)
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == nil)
            #expect(app.document.currentChunks.map(\.text) == ["Only 1 OCR chunk."])

            // C2: Already committed cross-section navigation to (1, 0) + active playback ->
            // OCR completing for section 0 updates section 0 in background without interrupting section 1 playback!
            let ocrGateC2 = TestGate()
            await backend.setOCRHandler { req in
                await ocrGateC2.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Background updated OCR."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            let ocrTaskC2 = Task { await app.runOCR() }
            await ocrGateC2.waitUntilEntered()

            await app.navigate(toSection: 1, chunk: 0, highlight: false)
            await app.playPause()
            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.playback.state == .playing)
            let stopsBeforeOCRC2 = await playback.stopCount

            await ocrGateC2.release()
            await ocrTaskC2.value

            #expect(app.document.position == ReadingPosition(sectionIndex: 1, chunkIndex: 0))
            #expect(app.playback.state == .playing)
            #expect(await playback.stopCount == stopsBeforeOCRC2)
            #expect(app.document.activeDocument?.section(at: 0)?.chunks.map(\.text) == ["Background updated OCR."])

            await app.shutdown()
        }

        // Case D: Retain protection against newer user playback commands and stale sessions!
        do {
            // D1: Navigation suspended post-stop -> OCR completes (preserving nav ownership) ->
            // THEN user invokes playPause() before stop gate releases -> playPause() MUST win on updated OCR section!
            let ocrGateD1 = TestGate()
            let stopGateD1 = TestGate()
            let stopGateOnceD1 = GateOnce()
            let backend = MockBackendService()
            await backend.setOpenHandler { req in
                makeScannedPDF(id: req.document, path: req.path)
            }
            await backend.setOCRHandler { req in
                await ocrGateD1.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Updated OCR 1.", "Updated OCR 2."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }
            let playback = MockPlaybackService()
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
            await app.bootstrap()
            await app.openDocument(path: "/books/ocr-nav-guards.pdf")

            let ocrTaskD1 = Task { await app.runOCR() }
            await ocrGateD1.waitUntilEntered()
            await playback.setStopHandler {
                if await stopGateOnceD1.take() {
                    await stopGateD1.enterAndWait()
                }
            }

            let navTaskD1 = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGateD1.waitUntilEntered()

            await ocrGateD1.release()
            await ocrTaskD1.value

            // Newer user playback command arrives before navTaskD1 resumes!
            await app.playPause()
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "Updated OCR 1.")

            await stopGateD1.release()
            await navTaskD1.value

            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.document.highlightedChunkIndex == 0)
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "Updated OCR 1.")

            // D2: Navigation suspended post-stop -> newer user playPause() supersedes navigation FIRST (playing pre-OCR text) ->
            // THEN OCR completes -> OCR MUST stop stale pre-OCR playback, and superseded nav stays aborted!
            await playback.setStopHandler(nil)
            await app.openDocument(path: "/books/ocr-nav-d2.pdf")

            let ocrGateD2 = TestGate()
            let stopGateD2 = TestGate()
            let stopGateOnceD2 = GateOnce()
            await backend.setOCRHandler { req in
                await ocrGateD2.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Fresh D2 OCR."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }

            let ocrTaskD2 = Task { await app.runOCR() }
            await ocrGateD2.waitUntilEntered()
            await playback.setStopHandler {
                if await stopGateOnceD2.take() {
                    await stopGateD2.enterAndWait()
                }
            }

            let navTaskD2 = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGateD2.waitUntilEntered()

            // Newer playPause supersedes pending nav FIRST and starts playing Pre-OCR A!
            await app.playPause()
            #expect(app.playback.state == .playing)
            #expect(app.playback.activeRequest?.text == "Pre-OCR A.")

            // Now OCR completes -> navTaskD2 is already superseded, so OCR MUST stop stale Pre-OCR A playback!
            await ocrGateD2.release()
            await ocrTaskD2.value
            #expect(app.playback.state == .idle)
            #expect(app.document.currentChunks.map(\.text) == ["Fresh D2 OCR."])

            // Releasing superseded navTaskD2 must NOT navigate to section 1!
            await stopGateD2.release()
            await navTaskD2.value
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.playback.state == .idle)

            // D3: Stale session (worker termination while nav & OCR are suspended) -> late completions cannot affect Session 2!
            await playback.setStopHandler(nil)
            await app.openDocument(path: "/books/ocr-nav-s1.pdf")

            let ocrGateD3 = TestGate()
            let stopGateD3 = TestGate()
            let stopGateOnceD3 = GateOnce()
            await backend.setOCRHandler { req in
                await ocrGateD3.enterAndWait()
                return OCRSectionResult(
                    section: TestFixtures.makeSection(
                        index: req.section,
                        title: "Page 1",
                        texts: ["Stale Session 1 OCR."],
                        pageNumber: 1,
                        needsOCR: false,
                        ocrApplied: true,
                        isOCRChunks: true
                    )
                )
            }

            let ocrTaskD3 = Task { await app.runOCR() }
            await ocrGateD3.waitUntilEntered()
            await playback.setStopHandler {
                if await stopGateOnceD3.take() {
                    await stopGateD3.enterAndWait()
                }
            }

            let navTaskD3 = Task { await app.navigate(toSection: 1, chunk: 0, highlight: true) }
            await stopGateD3.waitUntilEntered()

            // Terminate Session 1 while both OCR and navigation are suspended!
            await backend.setSearchHandler { _ in
                throw ReaderError.workerTerminated(detail: "Session 1 terminated.")
            }
            await app.search(query: "crash-s1")
            #expect(!app.isWorkerReady)
            #expect(app.document.activeDocument == nil)

            // Recover Session 2 with a fresh document and play!
            await backend.setSearchHandler(nil)
            await playback.setStopHandler(nil)
            await app.openDocument(path: "/books/ocr-nav-s2.pdf")
            await app.retryBootstrap()
            #expect(app.isWorkerReady)
            #expect(app.document.activeDocument?.path == "/books/ocr-nav-s2.pdf")
            await app.playPause()
            #expect(app.playback.state == .playing)

            // Release stale Session 1 OCR and navigation gates -> Session 2 must remain completely untouched!
            await ocrGateD3.release()
            await stopGateD3.release()
            await ocrTaskD3.value
            await navTaskD3.value

            #expect(app.isWorkerReady)
            #expect(app.document.activeDocument?.path == "/books/ocr-nav-s2.pdf")
            #expect(app.document.position == ReadingPosition(sectionIndex: 0, chunkIndex: 0))
            #expect(app.document.currentChunks.map(\.text) == ["Pre-OCR A.", "Pre-OCR B."])
            #expect(app.playback.state == .playing)

            await app.shutdown()
        }
    }
}
