import Foundation

/// Lifecycle and session bootstrap contract for the background worker (`ReaderWorker`).
public protocol WorkerLifecycleServicing: Sendable {
    func start() async throws
    func initialize() async throws -> InitResult
    func stop() async
}

/// Document loading, search, PDF page rendering, OCR, and selection chunking operations.
public protocol DocumentServicing: Sendable {
    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument
    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult
    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult
    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult
    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult
}

/// Persistent preferences, reading position, recent list, and bookmark operations.
public protocol LibraryServicing: Sendable {
    func updatePreferences(_ patch: PreferencesPatch) async throws
    func updatePosition(_ request: UpdatePositionRequest) async throws
    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult
    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult
    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult
}

/// On-demand speech synthesis service (`synthesize`).
public protocol SpeechServicing: Sendable {
    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult
}

/// Speech model catalog discovery and configuration service (`list_speech_models`, `configure_speech`).
public protocol ModelManagementServicing: Sendable {
    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult
    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult
}

/// Audio WAV export service (`export`).
public protocol AudioExportServicing: Sendable {
    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult
}

/// Composite protocol satisfied by the unified worker implementation (`ReaderWorker`).
public typealias ReaderBackendServicing =
    WorkerLifecycleServicing
    & DocumentServicing
    & LibraryServicing
    & SpeechServicing
    & ModelManagementServicing
    & AudioExportServicing

/// Audio narration playback engine contract (`ReaderAudio`).
public protocol AudioPlaybackServicing: Sendable {
    var supportsLiveRate: Bool { get async }
    var state: PlaybackState { get async }
    func events() async -> AsyncStream<PlaybackEvent>
    func play(_ request: SynthesizeSpeechRequest) async
    func prefetch(_ request: SynthesizeSpeechRequest) async
    func togglePlayPause() async
    func stop() async
    func setVolume(_ volume: Double) async
    func setRate(_ rate: Double) async
    func clearCache() async
}

/// Injectable clock and sleep abstraction for deterministic state and debounce tests.
public protocol TimeProviding: Sendable {
    func now() -> Date
    func sleep(for duration: Duration) async throws
}

/// Production ``TimeProviding`` implementation backed by `Date.now` and `Task.sleep`.
public struct SystemTimeProvider: TimeProviding {
    public init() {}

    public func now() -> Date {
        Date.now
    }

    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Immutable single-session dependency container injected into future `ReaderState` and UI modules.
public struct ReaderServices: Sendable {
    public let lifecycle: any WorkerLifecycleServicing
    public let documents: any DocumentServicing
    public let library: any LibraryServicing
    public let speech: any SpeechServicing
    public let models: any ModelManagementServicing
    public let export: any AudioExportServicing
    public let playback: any AudioPlaybackServicing
    public let time: any TimeProviding

    public init(
        lifecycle: any WorkerLifecycleServicing,
        documents: any DocumentServicing,
        library: any LibraryServicing,
        speech: any SpeechServicing,
        models: any ModelManagementServicing,
        export: any AudioExportServicing,
        playback: any AudioPlaybackServicing,
        time: any TimeProviding = SystemTimeProvider()
    ) {
        self.lifecycle = lifecycle
        self.documents = documents
        self.library = library
        self.speech = speech
        self.models = models
        self.export = export
        self.playback = playback
        self.time = time
    }

    public init(
        backend: any ReaderBackendServicing,
        playback: any AudioPlaybackServicing,
        time: any TimeProviding = SystemTimeProvider()
    ) {
        self.init(
            lifecycle: backend,
            documents: backend,
            library: backend,
            speech: backend,
            models: backend,
            export: backend,
            playback: playback,
            time: time
        )
    }
}
