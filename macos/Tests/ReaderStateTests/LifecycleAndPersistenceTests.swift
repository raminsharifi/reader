import Foundation
import ReaderCore
import ReaderState
import Testing

@Suite("Lifecycle, Bootstrap, Retry, Persistence & Shutdown Flush")
@MainActor
struct LifecycleAndPersistenceTests {
    @Test("Bootstraps worker, syncs preferences/playback, and opens latest queued document")
    func bootstrapAndQueuedOpens() async {
        let recentEntry = TestFixtures.makeEntry(path: "/books/previous.epub", title: "Previous")
        let savedPrefs = ReaderPreferences(
            theme: .sepia,
            fontSize: 20,
            voice: "Easton",
            speed: 1.25,
            volume: 0.6,
            autoAdvanceSections: false,
            autoOCRScannedPDF: true,
            pdfViewMode: .page
        )
        let backend = MockBackendService(
            initResult: InitResult(
                preferences: savedPrefs,
                recent: [recentEntry],
                ocrEngines: [.macOSVision],
                weightsReady: true,
                selectedModelCached: false
            )
        )
        let playback = MockPlaybackService(supportsLiveRate: true)
        let initGate = TestGate()
        await backend.setInitHandler {
            await initGate.enterAndWait()
            return InitResult(
                preferences: savedPrefs,
                recent: [recentEntry],
                ocrEngines: [.macOSVision],
                weightsReady: true,
                selectedModelCached: false
            )
        }

        let app = AppModel(
            services: makeTestServices(backend: backend, playback: playback),
            initialDocumentPath: "/books/first-queued.epub"
        )
        #expect(app.bootstrapState == .idle)
        #expect(app.document.queuedOpenPath == "/books/first-queued.epub")

        let bootstrapTask = Task { await app.bootstrap() }
        await initGate.waitUntilEntered()
        #expect(app.bootstrapState == .bootstrapping)

        // Rapid opens before bootstrap finishes coalesce to the latest queued path.
        await app.openDocument(path: "/books/second-queued.epub")
        await app.openDocument(path: "/books/final-queued.epub")
        #expect(app.document.queuedOpenPath == "/books/final-queued.epub")

        await initGate.release()
        await bootstrapTask.value

        #expect(app.bootstrapState == .ready)
        #expect(app.isWorkerReady)
        #expect(app.preferences.theme == .sepia)
        #expect(app.preferences.fontSize == 20)
        #expect(app.preferences.speed == 1.25)
        #expect(app.preferences.volume == 0.6)
        #expect(app.preferences.autoAdvanceSections == false)
        #expect(app.preferences.autoOCRScannedPDF == true)
        #expect(app.pdf.viewMode == .page)
        #expect(app.ocr.isAvailable)
        #expect(app.playback.supportsLiveRate)
        #expect(app.speechSettings.readinessBadge == .offlineReady)

        // Only the latest queued open ran once worker became ready.
        let opens = await backend.openRequests
        #expect(opens.map(\.path) == ["/books/final-queued.epub"])
        #expect(app.document.activeDocument?.path == "/books/final-queued.epub")
        #expect(app.document.queuedOpenPath == nil)

        // Playback received initial speed & volume sync.
        #expect(await playback.rates == [1.25])
        #expect(await playback.volumes == [0.6])

        await app.shutdown()
    }

    @Test("Bootstrap failure preserves queued open and retryBootstrap recovers cleanly")
    func bootstrapFailureAndRetry() async {
        actor AttemptCounter {
            var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }
        }
        let counter = AttemptCounter()
        let backend = MockBackendService()
        await backend.setStartHandler {
            let attempt = await counter.next()
            if attempt == 1 {
                throw ReaderError.workerTerminated(detail: "Could not start the reader backend.")
            }
        }

        let app = AppModel(
            services: makeTestServices(backend: backend),
            initialDocumentPath: "/books/recover.epub"
        )

        await app.bootstrap()
        #expect(!app.isWorkerReady)
        #expect(app.bootstrapState == .failed(.workerTerminated(detail: "Could not start the reader backend.")))
        #expect(app.document.queuedOpenPath == "/books/recover.epub")

        await app.retryBootstrap()
        #expect(app.isWorkerReady)
        #expect(app.bootstrapState == .ready)
        #expect(app.document.activeDocument?.path == "/books/recover.epub")
        #expect(await backend.stopCount == 1)
        #expect(await backend.startCount == 2)

        await app.shutdown()
    }

    @Test("Mid-session worker termination stops playback and retryBootstrap re-opens active document")
    func midSessionWorkerTerminationAndRecovery() async {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

        await app.bootstrap()
        await app.openDocument(path: "/books/story.epub")
        await app.playPause()
        #expect(app.playback.state == .playing)

        // Inject worker crash on search
        await backend.setSearchHandler { _ in
            throw ReaderError.workerTerminated(detail: "Backend crashed.")
        }
        await app.search(query: "sentence")

        #expect(!app.isWorkerReady)
        #expect(app.bootstrapState == .failed(.workerTerminated(detail: "Backend crashed.")))
        #expect(app.playback.state == .idle)

        // Restore handler and retry
        await backend.setSearchHandler(nil)
        await app.retryBootstrap()

        #expect(app.isWorkerReady)
        #expect(app.bootstrapState == .ready)
        // Worker re-opened the active document with a fresh DocumentID so worker state matches UI.
        let openRequests = await backend.openRequests
        #expect(openRequests.count == 2)
        #expect(openRequests[1].path == "/books/story.epub")
        #expect(app.document.activeDocument?.id == openRequests[1].document)

        // Document-scoped search now succeeds against the recovered worker!
        await app.search(query: "sentence")
        #expect(app.search.error == nil)

        await app.shutdown()
    }

    @Test("Preferences coalesce rapid updates and shutdown flushes uncommitted volume, preferences, and position before stopping worker")
    func persistenceCoalescingAndShutdownFlush() async throws {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let prefsGate = TestGate()
        let positionGate = TestGate()
        actor GateFlags {
            var firstPrefBlocked = false
            var firstPosBlocked = false
            func takePrefBlock() -> Bool {
                if firstPrefBlocked { return false }
                firstPrefBlocked = true
                return true
            }
            func takePosBlock() -> Bool {
                if firstPosBlocked { return false }
                firstPosBlocked = true
                return true
            }
        }
        let flags = GateFlags()

        await backend.setUpdatePreferencesHandler { _ in
            if await flags.takePrefBlock() {
                await prefsGate.enterAndWait()
            }
        }
        await backend.setUpdatePositionHandler { _ in
            if await flags.takePosBlock() {
                await positionGate.enterAndWait()
            }
        }

        let app = AppModel(services: makeTestServices(backend: backend, playback: playback))
        await app.bootstrap()
        await app.openDocument(path: "/books/novel.epub")

        // First preference update blocks in flight; subsequent rapid updates coalesce.
        await app.setTheme(.light)
        await prefsGate.waitUntilEntered()
        await app.setFontSize(18)
        await app.setFontSize(22)
        await app.setFontSize(99) // Clamped to 32
        #expect(app.preferences.fontSize == 32)

        // Live volume drag without persist updates playback immediately and defers persistence until release/shutdown.
        await app.setVolume(0.4, persist: false)
        await app.setVolume(0.35, persist: false)
        #expect(app.preferences.volume == 0.35)
        #expect(await playback.volumes.last == 0.35)

        // Rapid navigations coalesce position persistence.
        await app.navigate(toSection: 0, chunk: 1, highlight: true)
        await positionGate.waitUntilEntered()
        await app.navigate(toSection: 1, chunk: 0, highlight: false)

        // Start shutdown while both persistence tasks are blocked; release gates so flush completes before stop!
        let shutdownTask = Task { await app.shutdown() }
        await Task.yield()
        await prefsGate.release()
        await positionGate.release()
        await shutdownTask.value

        #expect(app.isShutDown)
        #expect(!app.isWorkerReady)

        // Verify all final values were flushed BEFORE `stop` in backend event log.
        let log = await backend.eventLog
        let stopIndex = try #require(log.lastIndex(of: "stop"))
        let lastPrefIndex = try #require(log.lastIndex(of: "preferences"))
        let lastPosIndex = try #require(log.lastIndex(of: "position:/books/novel.epub:1:0"))
        #expect(lastPrefIndex < stopIndex)
        #expect(lastPosIndex < stopIndex)

        let patches = await backend.preferencesPatches
        #expect(patches.contains(where: { $0.fontSize == 32 }))
        #expect(patches.contains(where: { $0.volume == 0.35 }))

        // Post-shutdown calls are ignored.
        await app.setTheme(.dark)
        #expect(app.preferences.theme == .light)
    }

    @Test("AppModel deallocates cleanly with no retain cycles (with and without explicit shutdown)")
    func noRetainCycles() async {
        // Case 1: after explicit shutdown
        do {
            final class WeakBox {
                weak var value: AppModel?
                init(_ value: AppModel?) { self.value = value }
            }
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            var app: AppModel? = AppModel(services: makeTestServices(backend: backend, playback: playback))
            let weakBox = WeakBox(app)
            await app?.bootstrap()
            await app?.openDocument(path: "/books/memory.epub")
            await app?.shutdown()
            app = nil
            #expect(weakBox.value == nil)
        }

        // Case 2: dropped without calling shutdown (playback event stream still open!)
        do {
            final class WeakBox {
                weak var value: AppModel?
                init(_ value: AppModel?) { self.value = value }
            }
            let backend = MockBackendService()
            let playback = MockPlaybackService()
            var app: AppModel? = AppModel(services: makeTestServices(backend: backend, playback: playback))
            let weakBox = WeakBox(app)
            await app?.bootstrap()
            app = nil
            // Allow background event listener task cancellation from `deinit` to settle.
            let released = await waitUntil { weakBox.value == nil }
            #expect(released)
            await playback.finishEventStream()
        }
    }

    @Test("Live playback rate and volume previews do not mutate preferences or flush on shutdown, and round-trip commits restore live audio")
    func livePlaybackPreviewsRoundTripAndShutdownIsolation() async {
        // Case 1: supportsLiveRate == true
        do {
            let backend = MockBackendService(
                initResult: InitResult(preferences: ReaderPreferences(speed: 1.0, volume: 0.80))
            )
            let playback = MockPlaybackService(supportsLiveRate: true)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()

            // Preview rate with clamping and non-finite guards
            await app.previewPlaybackRate(1.50)
            await app.previewPlaybackRate(5.0)
            await app.previewPlaybackRate(.nan)
            #expect(abs(app.preferences.speed - 1.0) < 0.0001)
            #expect(await playback.rates == [1.0, 1.50, ReaderPreferences.speedRange.upperBound])

            // Round-trip commit back to initial 1.0x still restores live playback rate without writing a patch
            await app.setSpeed(1.0)
            #expect(abs(app.preferences.speed - 1.0) < 0.0001)
            #expect(await playback.rates == [1.0, 1.50, ReaderPreferences.speedRange.upperBound, 1.0])

            // Preview volume with clamping and non-finite guards
            await app.previewPlaybackVolume(0.35)
            await app.previewPlaybackVolume(-1.0)
            await app.previewPlaybackVolume(.infinity)
            #expect(abs(app.preferences.volume - 0.80) < 0.0001)
            #expect(await playback.volumes == [0.80, 0.35, ReaderPreferences.volumeRange.lowerBound])

            // Round-trip setVolume back to initial 0.80 restores audio engine volume without redundant patch
            await app.setVolume(0.80, persist: true)
            #expect(await playback.volumes == [0.80, 0.35, ReaderPreferences.volumeRange.lowerBound, 0.80])

            // Preview another uncommitted volume right before shutdown -> shutdown must NOT persist it!
            await app.previewPlaybackVolume(0.22)
            #expect(abs(app.preferences.volume - 0.80) < 0.0001)

            await app.shutdown()
            #expect(await backend.preferencesPatches.isEmpty)

            // Post-shutdown previews are ignored
            let rateCountAfterShutdown = await playback.rates.count
            let volumeCountAfterShutdown = await playback.volumes.count
            await app.previewPlaybackRate(1.25)
            await app.previewPlaybackVolume(0.50)
            #expect(await playback.rates.count == rateCountAfterShutdown)
            #expect(await playback.volumes.count == volumeCountAfterShutdown)
        }

        // Case 2: supportsLiveRate == false ignores previewPlaybackRate and no-op same-speed commit
        do {
            let backend = MockBackendService(
                initResult: InitResult(preferences: ReaderPreferences(speed: 1.0, volume: 0.75))
            )
            let playback = MockPlaybackService(supportsLiveRate: false)
            let app = AppModel(services: makeTestServices(backend: backend, playback: playback))

            await app.bootstrap()
            let initialRates = await playback.rates

            await app.previewPlaybackRate(1.40)
            await app.setSpeed(1.0)
            #expect(await playback.rates == initialRates)
            #expect(await backend.preferencesPatches.isEmpty)

            await app.shutdown()
        }
    }
}
