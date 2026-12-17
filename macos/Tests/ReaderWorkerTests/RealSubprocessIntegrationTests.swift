import Foundation
import ReaderCore
import ReaderWorker
import Testing

@Suite("Real Subprocess Integration (Temporary Library Only)")
struct RealSubprocessIntegrationTests {
    @Test("Real backend init, EPUB open, search, bookmarks, chunking, and persistence across restart")
    func realEPUBOpenAndPersistenceAcrossRestart() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "RealEPUB")
        defer { workspace.cleanup() }

        let epubURL = workspace.fileURL("sample.epub")
        try TestBackendFixtures.createSampleEPUB(at: epubURL)

        let config = try TestBackendFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
        let worker = ReaderWorker(configuration: config)
        defer {
            Task { await worker.stop() }
        }

        // Calling an RPC before start() throws workerNotReady.
        await #expect(throws: ReaderError.workerNotReady) {
            _ = try await worker.initialize()
        }

        try await worker.start()
        // start() is idempotent when already running.
        try await worker.start()
        #expect(await worker.isRunning)

        let initial = try await worker.initialize()
        #expect(initial.recent.isEmpty)
        #expect(initial.preferences.theme == .light)

        // Open real EPUB document.
        let opened = try await worker.openDocument(
            OpenDocumentRequest(path: epubURL.path, document: 1)
        )
        #expect(opened.id == 1)
        #expect(opened.format == .epub)
        #expect(opened.title == "The Signal and the Shelf")
        #expect(opened.author == "Ada Lovelace")
        #expect(opened.sections.count == 2)
        #expect(opened.recent.count == 1)
        #expect(FileManager.default.fileExists(atPath: workspace.libraryURL.path))

        // Search opened document.
        let searchResult = try await worker.searchDocument(
            SearchDocumentRequest(document: 1, query: "lantern")
        )
        #expect(!searchResult.hits.isEmpty)
        #expect(searchResult.hits[0].sectionIndex == 0)

        // Chunk selection on real backend.
        let selection = try await worker.chunkSelection(
            ChunkSelectionRequest(text: "Hello world. Second sentence here.")
        )
        #expect(selection.texts.count == 2)

        // Persist preferences, position, and bookmarks into temporary library.json.
        try await worker.updatePreferences(
            PreferencesPatch(
                theme: .sepia,
                fontSize: 20,
                speed: 1.25,
                volume: 0.8,
                autoAdvanceSections: false,
                pdfViewMode: .text
            )
        )
        try await worker.updatePosition(
            UpdatePositionRequest(path: opened.path, section: 1, chunk: 1)
        )
        let afterAdd = try await worker.addBookmark(
            AddBookmarkRequest(document: 1, section: 0, chunk: 1, label: "Lantern passage")
        )
        #expect(afterAdd.bookmarks.count == 1)
        #expect(afterAdd.bookmarks[0].label == "Lantern passage")

        let afterSecondAdd = try await worker.addBookmark(
            AddBookmarkRequest(document: 1, section: 1, chunk: 0, label: "Chapter two start")
        )
        #expect(afterSecondAdd.bookmarks.count == 2)

        let afterRemove = try await worker.removeBookmark(
            RemoveBookmarkRequest(document: 1, section: 0, chunk: 1)
        )
        #expect(afterRemove.bookmarks.count == 1)
        #expect(afterRemove.bookmarks[0].label == "Chapter two start")

        // Stale document ID is mapped to ReaderError.documentChanged.
        do {
            _ = try await worker.searchDocument(SearchDocumentRequest(document: 99, query: "lantern"))
            Issue.record("Expected stale document ID to fail with ReaderError.documentChanged.")
        } catch let error as ReaderError {
            guard case let .documentChanged(expected, _) = error else {
                Issue.record("Expected documentChanged, got \(error)")
                return
            }
            #expect(expected == 99)
        }

        // Restart worker and verify full disk persistence in the temporary library.
        try await worker.restart()
        #expect(await worker.isRunning)

        let reloadedInit = try await worker.initialize()
        #expect(reloadedInit.preferences.theme == .sepia)
        #expect(reloadedInit.preferences.fontSize == 20)
        #expect(reloadedInit.preferences.speed == 1.25)
        #expect(reloadedInit.preferences.volume == 0.8)
        #expect(reloadedInit.preferences.autoAdvanceSections == false)
        #expect(reloadedInit.preferences.pdfViewMode == .text)
        #expect(reloadedInit.recent.count == 1)
        #expect(reloadedInit.recent[0].lastSectionIndex == 1)
        #expect(reloadedInit.recent[0].lastChunkIndex == 1)
        #expect(reloadedInit.recent[0].bookmarks.count == 1)
        #expect(reloadedInit.recent[0].bookmarks[0].label == "Chapter two start")

        // Remove recent entry and confirm it disappears.
        let afterRemoveRecent = try await worker.removeRecent(
            RemoveRecentRequest(path: opened.path)
        )
        #expect(afterRemoveRecent.recent.isEmpty)

        await worker.stop()
        #expect(await worker.isRunning == false)
    }

    @Test("Real backend PDF open, search, and page PNG rendering")
    func realPDFOpenAndRenderPage() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "RealPDF")
        defer { workspace.cleanup() }

        let pdfURL = workspace.fileURL("sample.pdf")
        try TestBackendFixtures.createSamplePDF(at: pdfURL)

        let config = try TestBackendFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
        let worker = ReaderWorker(configuration: config)
        defer {
            Task { await worker.stop() }
        }

        try await worker.start()
        _ = try await worker.initialize()

        let opened = try await worker.openDocument(
            OpenDocumentRequest(path: pdfURL.path, document: 1)
        )
        #expect(opened.format == .pdf)
        #expect(opened.sections.count == 2)

        let search = try await worker.searchDocument(
            SearchDocumentRequest(document: 1, query: "compass")
        )
        #expect(!search.hits.isEmpty)
        #expect(search.hits[0].sectionIndex == 0)

        let rendered = try await worker.renderPage(
            RenderPageRequest(document: 1, section: 0, scale: 1.0)
        )
        #expect(!rendered.isEmpty)
        // Standard 8-byte PNG signature.
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        #expect(Array(rendered.imageData.prefix(8)) == pngSignature)

        await worker.stop()
    }

    @Test("Launches real backend with default WorkerConfiguration independently of cwd using temp library")
    func defaultConfigurationDiscoveryEndToEnd() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "DefaultDiscovery")
        defer { workspace.cleanup() }

        // Do not specify backendDirectory or pythonExecutable — rely on independent-of-cwd discovery.
        let worker = ReaderWorker(configuration: WorkerConfiguration(libraryPath: workspace.libraryURL))
        defer {
            Task { await worker.stop() }
        }

        try await worker.start()
        let result = try await worker.initialize()
        #expect(result.recent.isEmpty)
        #expect(result.preferences.fontSize == ReaderPreferences.defaultFontSize)

        await worker.stop()
    }

    @Test("Client-side request validation and ReaderServices injection")
    func clientValidationAndServiceContainer() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "Validation")
        defer { workspace.cleanup() }

        let config = try TestBackendFixtures.realWorkerConfiguration(libraryURL: workspace.libraryURL)
        let worker = ReaderWorker(configuration: config)
        defer {
            Task { await worker.stop() }
        }

        // Verify ReaderWorker satisfies ReaderBackendServicing and can wire ReaderServices.
        let services = ReaderServices(backend: worker, playback: StubPlaybackService())
        #expect(services.lifecycle is ReaderWorker)

        try await worker.start()

        await #expect(throws: ReaderError.invalidDocumentPath("   ")) {
            _ = try await worker.openDocument(OpenDocumentRequest(path: "   ", document: 1))
        }
        await #expect(throws: ReaderError.invalidBackendURL("")) {
            _ = try await worker.listSpeechModels(ListSpeechModelsRequest(backend: ""))
        }
        await #expect(throws: ReaderError.invalidModelRepository("not-a-valid-repo")) {
            _ = try await worker.configureSpeech(
                ConfigureSpeechRequest(backend: "", repo: "not-a-valid-repo"),
                onProgress: { _ in }
            )
        }
        await #expect(throws: ReaderError.emptyExportText) {
            _ = try await worker.exportAudio(
                ExportAudioRequest(path: workspace.fileURL("out.wav").path, texts: [], voice: "Easton"),
                onProgress: { _ in }
            )
        }

        await worker.stop()
    }
}

private actor StubPlaybackService: AudioPlaybackServicing {
    var supportsLiveRate: Bool { true }
    var state: PlaybackState { .idle }
    func events() async -> AsyncStream<PlaybackEvent> { AsyncStream { $0.finish() } }
    func play(_ request: SynthesizeSpeechRequest) async {}
    func prefetch(_ request: SynthesizeSpeechRequest) async {}
    func togglePlayPause() async {}
    func stop() async {}
    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}
}
