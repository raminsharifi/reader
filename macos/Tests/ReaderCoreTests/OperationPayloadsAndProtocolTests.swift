import Foundation
import ReaderCore
import Testing

@Suite("Operation Payloads & Injectable Service Protocols")
struct OperationPayloadsAndProtocolTests {
    @Test("Asserts independent wire keys and values across all 15 worker operations and explicit empty-result fixtures")
    func operationPayloadRoundTrips() throws {
        let encoder = ReaderJSON.makeEncoder(sortedKeys: true)
        let decoder = ReaderJSON.makeDecoder()

        func jsonDict<T: Encodable>(_ value: T) throws -> [String: Any] {
            let data = try encoder.encode(value)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        // Verify all 15 WorkerOperation wire names match desktop_reader.worker
        let expectedOperations: Set<String> = [
            "init",
            "configure_speech",
            "list_speech_models",
            "chunk_selection",
            "preferences",
            "position",
            "remove_recent",
            "open",
            "bookmark",
            "remove_bookmark",
            "search",
            "render",
            "ocr",
            "synthesize",
            "export",
        ]
        #expect(WorkerOperation.allCases.count == 15)
        #expect(Set(WorkerOperation.allCases.map(\.rawValue)) == expectedOperations)

        // 1. init
        let initFixture = try FixtureLoader.decode(InitResult.self, named: "init_default")
        let initDict = try jsonDict(initFixture)
        #expect(Set(initDict.keys) == ["ocr_engines", "preferences", "recent", "selected_model_cached", "weights_ready"])
        #expect((initDict["weights_ready"] as? Bool) == true)
        #expect((initDict["selected_model_cached"] as? Bool) == false)

        // 2. configure_speech
        let configReq = ConfigureSpeechRequest(backend: "https://reader.example.ts.net", repo: "kitten_tts_2_mini_f32")
        let configReqDict = try jsonDict(configReq)
        #expect(Set(configReqDict.keys) == ["backend", "repo"])
        #expect((configReqDict["backend"] as? String) == "https://reader.example.ts.net")
        #expect((configReqDict["repo"] as? String) == "kitten_tts_2_mini_f32")
        let configRes = try FixtureLoader.decode(ConfigureSpeechResult.self, named: "configure_speech_audio_cpp")
        let configResDict = try jsonDict(configRes)
        #expect(Set(configResDict.keys) == ["preferences", "weights_ready"])
        let configPrefsDict = try #require(configResDict["preferences"] as? [String: Any])
        #expect(Set(configPrefsDict.keys) == ["speech_backend", "speech_model", "speech_model_voice"])

        // 3. list_speech_models
        let listReq = ListSpeechModelsRequest(backend: "https://reader.example.ts.net")
        let listReqDict = try jsonDict(listReq)
        #expect(Set(listReqDict.keys) == ["backend"])
        #expect((listReqDict["backend"] as? String) == "https://reader.example.ts.net")
        let listRes = try FixtureLoader.decode(ListSpeechModelsResult.self, named: "list_speech_models")
        let listResDict = try jsonDict(listRes)
        #expect(Set(listResDict.keys) == ["models"])
        let modelItems = try #require(listResDict["models"] as? [[String: Any]])
        #expect(Set(modelItems[0].keys) == ["id", "installed", "name"])
        let emptyModelsRes = try decoder.decode(ListSpeechModelsResult.self, from: Data(#"{"models":[]}"#.utf8))
        #expect(emptyModelsRes.models.isEmpty)

        // 4. chunk_selection
        let chunkReq = ChunkSelectionRequest(text: "First. Second.")
        let chunkReqDict = try jsonDict(chunkReq)
        #expect(Set(chunkReqDict.keys) == ["text"])
        #expect((chunkReqDict["text"] as? String) == "First. Second.")
        let chunkRes = try decoder.decode(ChunkSelectionResult.self, from: Data(#"{"texts":["First.","Second."]}"#.utf8))
        #expect(chunkRes.texts == ["First.", "Second."])
        #expect(Set(try jsonDict(chunkRes).keys) == ["texts"])
        let emptyChunkRes = try decoder.decode(ChunkSelectionResult.self, from: Data(#"{"texts":[]}"#.utf8))
        #expect(emptyChunkRes.texts.isEmpty)

        // 5. preferences (+ explicit empty-result fixture `{}`)
        let prefPatch = PreferencesPatch(
            theme: .sepia,
            fontSize: 18,
            voice: "Easton",
            speed: 1.25,
            volume: 0.75,
            autoAdvanceSections: false,
            autoOCRScannedPDF: true,
            pdfViewMode: .page,
            speechModelVoice: "default"
        )
        let prefPatchDict = try jsonDict(prefPatch)
        #expect(Set(prefPatchDict.keys) == [
            "auto_advance_sections",
            "auto_ocr_scanned_pdf",
            "font_size",
            "pdf_view_mode",
            "speech_model_voice",
            "speed",
            "theme",
            "voice",
            "volume",
        ])
        let emptyResultFromFixture = try FixtureLoader.decode(EmptyOperationResult.self, named: "empty_result")
        #expect(emptyResultFromFixture == EmptyOperationResult())
        #expect((try jsonDict(emptyResultFromFixture)).isEmpty)

        // 6. position (+ explicit empty-result fixture `{}`)
        let posReq = UpdatePositionRequest(path: "/books/sample.epub", position: ReadingPosition(sectionIndex: 2, chunkIndex: 5))
        let posDict = try jsonDict(posReq)
        #expect(Set(posDict.keys) == ["chunk", "path", "section"])
        #expect((posDict["path"] as? String) == "/books/sample.epub")
        #expect((posDict["section"] as? Int) == 2)
        #expect((posDict["chunk"] as? Int) == 5)
        let positionEmptyRes = try FixtureLoader.decode(EmptyOperationResult.self, named: "empty_result")
        #expect(positionEmptyRes == EmptyOperationResult())

        // 7. remove_recent
        let removeRecent = RemoveRecentRequest(path: "/books/sample.epub")
        let removeRecentDict = try jsonDict(removeRecent)
        #expect(Set(removeRecentDict.keys) == ["path"])
        #expect((removeRecentDict["path"] as? String) == "/books/sample.epub")
        let emptyRecentRes = try decoder.decode(RecentDocumentsResult.self, from: Data(#"{"recent":[]}"#.utf8))
        #expect(emptyRecentRes.recent.isEmpty)
        #expect(Set(try jsonDict(emptyRecentRes).keys) == ["recent"])

        // 8. open
        let openReq = OpenDocumentRequest(path: "/books/sample.epub", document: 3)
        let openDict = try jsonDict(openReq)
        #expect(Set(openDict.keys) == ["document", "path"])
        #expect((openDict["document"] as? Int) == 3)
        #expect((openDict["path"] as? String) == "/books/sample.epub")
        let openedDoc = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")
        let openedDict = try jsonDict(openedDoc)
        #expect(Set(openedDict.keys) == [
            "author",
            "cover",
            "entry",
            "format",
            "id",
            "language",
            "path",
            "publisher",
            "recent",
            "sections",
            "title",
            "toc",
        ])

        // 9. bookmark
        let addBM = AddBookmarkRequest(document: 3, position: ReadingPosition(sectionIndex: 1, chunkIndex: 4), label: "Key passage")
        let addBMDict = try jsonDict(addBM)
        #expect(Set(addBMDict.keys) == ["chunk", "document", "label", "section"])
        #expect((addBMDict["document"] as? Int) == 3)
        #expect((addBMDict["section"] as? Int) == 1)
        #expect((addBMDict["chunk"] as? Int) == 4)
        #expect((addBMDict["label"] as? String) == "Key passage")
        let bookmarksRes = try decoder.decode(
            BookmarksResult.self,
            from: Data(#"{"bookmarks":[{"section_index":1,"chunk_index":4,"label":"Key passage","created_iso":"2026-12-12T10:00:00+00:00"}]}"#.utf8)
        )
        #expect(bookmarksRes.bookmarks.count == 1)
        let bookmarksResDict = try jsonDict(bookmarksRes)
        #expect(Set(bookmarksResDict.keys) == ["bookmarks"])
        let bookmarkItems = try #require(bookmarksResDict["bookmarks"] as? [[String: Any]])
        #expect(Set(bookmarkItems[0].keys) == ["chunk_index", "created_iso", "label", "section_index"])

        // 10. remove_bookmark
        let removeBM = RemoveBookmarkRequest(document: 3, position: ReadingPosition(sectionIndex: 1, chunkIndex: 4))
        let removeBMDict = try jsonDict(removeBM)
        #expect(Set(removeBMDict.keys) == ["chunk", "document", "section"])
        #expect((removeBMDict["document"] as? Int) == 3)
        #expect((removeBMDict["section"] as? Int) == 1)
        #expect((removeBMDict["chunk"] as? Int) == 4)
        let emptyBookmarksRes = try decoder.decode(BookmarksResult.self, from: Data(#"{"bookmarks":[]}"#.utf8))
        #expect(emptyBookmarksRes.bookmarks.isEmpty)

        // 11. search
        let searchReq = SearchDocumentRequest(document: 3, query: "café")
        let searchReqDict = try jsonDict(searchReq)
        #expect(Set(searchReqDict.keys) == ["document", "query"])
        #expect((searchReqDict["document"] as? Int) == 3)
        #expect((searchReqDict["query"] as? String) == "café")
        let searchResult = try FixtureLoader.decode(SearchDocumentResult.self, named: "search_hits")
        #expect(searchResult.hits.count == 2)
        #expect(searchResult.hits[0].position == ReadingPosition(sectionIndex: 0, chunkIndex: 1))
        let searchResDict = try jsonDict(searchResult)
        #expect(Set(searchResDict.keys) == ["hits"])
        let hitItems = try #require(searchResDict["hits"] as? [[String: Any]])
        #expect(Set(hitItems[0].keys) == ["chunk_index", "section_index", "section_title", "snippet"])
        let emptySearchRes = try decoder.decode(SearchDocumentResult.self, from: Data(#"{"hits":[]}"#.utf8))
        #expect(emptySearchRes.hits.isEmpty)

        // 12. render
        let renderReq = RenderPageRequest(document: 3, section: 0, scale: 2.0)
        let renderReqDict = try jsonDict(renderReq)
        #expect(Set(renderReqDict.keys) == ["document", "scale", "section"])
        #expect((renderReqDict["document"] as? Int) == 3)
        #expect((renderReqDict["section"] as? Int) == 0)
        #expect((renderReqDict["scale"] as? Double) == 2.0)
        let renderRes = try decoder.decode(RenderPageResult.self, from: Data(#"{"image":"iVBORw0KGgo="}"#.utf8))
        #expect(!renderRes.isEmpty)
        #expect(renderRes.imageData == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        #expect(Set(try jsonDict(renderRes).keys) == ["image"])
        let emptyRenderRes = try decoder.decode(RenderPageResult.self, from: Data(#"{"image":""}"#.utf8))
        #expect(emptyRenderRes.isEmpty)

        // 13. ocr
        let ocrReq = OCRSectionRequest(document: 3, section: 1)
        let ocrReqDict = try jsonDict(ocrReq)
        #expect(Set(ocrReqDict.keys) == ["document", "section"])
        #expect((ocrReqDict["document"] as? Int) == 3)
        #expect((ocrReqDict["section"] as? Int) == 1)
        let ocrRes = try FixtureLoader.decode(OCRSectionResult.self, named: "ocr_section_result")
        let ocrResDict = try jsonDict(ocrRes)
        #expect(Set(ocrResDict.keys) == ["section"])

        // 14. synthesize (live rate forces speed = 1.0, nil model encodes `{}`)
        let prefs = ReaderPreferences(speed: 1.5)
        let synthLive = SynthesizeSpeechRequest(
            text: "Hello world.",
            preferences: prefs,
            documentLanguage: "en-US",
            usesLivePlaybackRate: true
        )
        #expect(synthLive.speed == 1.0)
        #expect(synthLive.language == "en")
        let synthDict = try jsonDict(synthLive)
        #expect(Set(synthDict.keys) == ["backend", "lang", "model", "speed", "text", "voice"])
        #expect((synthDict["lang"] as? String) == "en")
        #expect((synthDict["speed"] as? Double) == 1.0)
        #expect((synthDict["backend"] as? String) == "")
        #expect((synthDict["model"] as? [String: Any])?.isEmpty == true)
        #expect(try decoder.decode(SynthesizeSpeechRequest.self, from: try encoder.encode(synthLive)) == synthLive)

        let synthBaked = SynthesizeSpeechRequest(
            text: "Hello world.",
            preferences: prefs,
            documentLanguage: "en-US",
            usesLivePlaybackRate: false
        )
        #expect(synthBaked.speed == 1.5)
        #expect(synthLive != synthBaked)

        let riffHeader = Data("RIFF\u{24}\u{00}\u{00}\u{00}WAVEfmt ".utf8)
        let wavRes = try decoder.decode(
            SynthesizeSpeechResult.self,
            from: Data(#"{"wav":"\#(riffHeader.base64EncodedString())"}"#.utf8)
        )
        #expect(wavRes.isValidRIFFWave)
        #expect(Set(try jsonDict(wavRes).keys) == ["wav"])
        let emptyWavRes = try decoder.decode(SynthesizeSpeechResult.self, from: Data(#"{"wav":""}"#.utf8))
        #expect(emptyWavRes.isEmpty)
        #expect(!emptyWavRes.isValidRIFFWave)

        // 15. export
        let exportReq = ExportAudioRequest(
            path: "/tmp/out.wav",
            texts: ["One.", "Two."],
            preferences: prefs,
            documentLanguage: "en-US"
        )
        #expect(try exportReq.validated() == exportReq)
        let exportReqDict = try jsonDict(exportReq)
        #expect(Set(exportReqDict.keys) == ["backend", "lang", "model", "path", "speed", "texts", "voice"])
        #expect((exportReqDict["path"] as? String) == "/tmp/out.wav")
        #expect((exportReqDict["texts"] as? [String]) == ["One.", "Two."])
        #expect((exportReqDict["lang"] as? String) == "en")
        #expect((exportReqDict["model"] as? [String: Any])?.isEmpty == true)
        let exportRes = try decoder.decode(ExportAudioResult.self, from: Data(#"{"path":"/tmp/out.wav"}"#.utf8))
        #expect(exportRes.path == "/tmp/out.wav")
        #expect(Set(try jsonDict(exportRes).keys) == ["path"])
        #expect(throws: ReaderError.emptyExportText) {
            _ = try ExportAudioRequest(path: "/tmp/out.wav", texts: [], voice: "Easton").validated()
        }
        #expect(throws: ReaderError.invalidDocumentPath("   ")) {
            _ = try ExportAudioRequest(path: "   ", texts: ["Hello"], voice: "Easton").validated()
        }
    }

    @Test("Single-session DI container and actor-backed service protocols work under Swift 6 strict concurrency")
    func singleSessionDIProtocols() async throws {
        let backend = MockBackendService()
        let playback = MockPlaybackService()
        let time = MockTimeProvider(fixedDate: Date(timeIntervalSince1970: 1_700_000_000))
        let services = ReaderServices(backend: backend, playback: playback, time: time)

        try await services.lifecycle.start()
        let initResult = try await services.lifecycle.initialize()
        #expect(initResult.weightsReady)

        let opened = try await services.documents.openDocument(OpenDocumentRequest(path: "/books/test.epub", document: 1))
        #expect(opened.id == 1)

        try await services.library.updatePreferences(.theme(.sepia))
        try await services.library.updatePosition(UpdatePositionRequest(path: opened.path, position: .start))

        let synth = try await services.speech.synthesize(SynthesizeSpeechRequest(text: "Hello.", voice: "Easton"))
        #expect(synth.isValidRIFFWave)

        let exportProgressBox = ProgressRecorder<ExportProgress>()
        let exported = try await services.export.exportAudio(
            ExportAudioRequest(path: "/tmp/chapter.wav", texts: ["Hello."], voice: "Easton")
        ) { progress in
            exportProgressBox.record(progress)
        }
        #expect(exported.path == "/tmp/chapter.wav")
        #expect(exportProgressBox.values == [ExportProgress(completed: 1, total: 1)])

        let modelProgressBox = ProgressRecorder<ModelConfigurationProgress>()
        let configured = try await services.models.configureSpeech(ConfigureSpeechRequest()) { progress in
            modelProgressBox.record(progress)
        }
        #expect(configured.weightsReady)
        #expect(modelProgressBox.values == [ModelConfigurationProgress(phase: .loading, percent: nil)])

        let stream = await services.playback.events()
        await services.playback.play(SynthesizeSpeechRequest(text: "Hello.", voice: "Easton"))
        #expect(await services.playback.state == .playing)
        var received: [PlaybackEvent] = []
        for await event in stream {
            received.append(event)
            if received.count == 1 { break }
        }
        #expect(received == [.stateChanged(.playing)])
        #expect(services.time.now() == Date(timeIntervalSince1970: 1_700_000_000))

        await services.lifecycle.stop()
    }
}

private final class ProgressRecorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] {
        lock.withLock { storage }
    }

    func record(_ value: Value) {
        lock.withLock { storage.append(value) }
    }
}

private struct MockTimeProvider: TimeProviding {
    let fixedDate: Date

    func now() -> Date { fixedDate }

    func sleep(for duration: Duration) async throws {}
}

private actor MockBackendService: ReaderBackendServicing {
    func start() async throws {}

    func initialize() async throws -> InitResult {
        InitResult(weightsReady: true)
    }

    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        OpenedDocument(
            id: request.document,
            path: request.path,
            title: "Test Book",
            format: .epub,
            sections: [DocumentSection(index: 0, title: "Chapter 1")],
            entry: LibraryEntry(filePath: request.path, title: "Test Book", format: .epub)
        )
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data())
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        OCRSectionResult(section: DocumentSection(index: request.section, title: "OCR", ocrApplied: true))
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [request.text])
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {}
    func updatePosition(_ request: UpdatePositionRequest) async throws {}

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [BookmarkEntry(sectionIndex: request.section, chunkIndex: request.chunk, label: request.label)])
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: Data("RIFF\u{24}\u{00}\u{00}\u{00}WAVEfmt ".utf8))
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        onProgress(ModelConfigurationProgress(phase: .loading, percent: nil))
        return ConfigureSpeechResult(preferences: SpeechPreferencesUpdate(), weightsReady: true)
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        onProgress(ExportProgress(completed: request.texts.count, total: request.texts.count))
        return ExportAudioResult(path: request.path)
    }
}

private actor MockPlaybackService: AudioPlaybackServicing {
    let supportsLiveRate: Bool = true
    private(set) var state: PlaybackState = .idle
    private var continuation: AsyncStream<PlaybackEvent>.Continuation?

    func events() async -> AsyncStream<PlaybackEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        state = .playing
        continuation?.yield(.stateChanged(.playing))
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {}
    func togglePlayPause() async {}

    func stop() async {
        state = .idle
        continuation?.yield(.stateChanged(.idle))
    }

    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}
}
