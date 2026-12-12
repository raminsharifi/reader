import Foundation
import ReaderCore
import Testing

/// Deterministic two-party synchronization gate for race-condition tests (zero sleeps).
actor TestGate {
    private var enteredContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
    private var hasEntered = false
    private var isReleased = false

    func enterAndWait() async {
        hasEntered = true
        for continuation in enteredContinuations {
            continuation.resume()
        }
        enteredContinuations.removeAll()

        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if hasEntered {
            return
        }
        await withCheckedContinuation { continuation in
            enteredContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        for continuation in releaseContinuations {
            continuation.resume()
        }
        releaseContinuations.removeAll()
    }
}

/// Deterministic event signal that resolves once `fire()` is called.
actor TestSignal {
    private var fired = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func fire() {
        fired = true
        for continuation in continuations {
            continuation.resume()
        }
        continuations.removeAll()
    }

    func wait() async {
        if fired {
            return
        }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }
}

/// Reusable fixtures mirroring `desktop_reader.worker` payloads.
enum TestFixtures {
    static let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    static let samplePNG2 = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

    static func makeEntry(
        path: String,
        title: String = "Sample Book",
        author: String = "Ada Lovelace",
        format: DocumentFormat = .epub,
        section: Int = 0,
        chunk: Int = 0,
        totalSections: Int = 2,
        lastOpenedISO: String = "2026-01-01T00:00:00Z",
        bookmarks: [BookmarkEntry] = []
    ) -> LibraryEntry {
        LibraryEntry(
            filePath: path,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: section,
            lastChunkIndex: chunk,
            totalSections: totalSections,
            voice: ReaderPreferences.defaultVoice,
            speed: 1.0,
            lastOpenedISO: lastOpenedISO,
            bookmarks: bookmarks,
            speechIndexVersion: format.expectedSpeechIndexVersion
        )
    }

    static func makeSection(
        index: Int,
        title: String,
        texts: [String],
        pageNumber: Int? = nil,
        needsOCR: Bool = false,
        ocrApplied: Bool = false,
        isOCRChunks: Bool = false
    ) -> DocumentSection {
        let chunks = texts.enumerated().map { offset, text in
            SpeechChunk(index: offset, text: text, isOCR: isOCRChunks)
        }
        let paragraphs: [ParagraphBlock] = chunks.isEmpty
            ? []
            : [ParagraphBlock(index: 0, kind: isOCRChunks ? .ocr : .paragraph, chunkIndices: Array(chunks.indices))]
        return DocumentSection(
            index: index,
            title: title,
            pageNumber: pageNumber,
            paragraphs: paragraphs,
            chunks: chunks,
            needsOCR: needsOCR,
            ocrApplied: ocrApplied
        )
    }

    static func makeDocument(
        id: DocumentID,
        path: String,
        title: String = "Sample Book",
        author: String = "Ada Lovelace",
        format: DocumentFormat = .epub,
        language: String = "en-US",
        sections: [DocumentSection]? = nil,
        toc: [TOCEntry]? = nil,
        entry: LibraryEntry? = nil,
        recent: [LibraryEntry]? = nil
    ) -> OpenedDocument {
        let resolvedSections = sections ?? [
            makeSection(index: 0, title: "Chapter 1", texts: ["First sentence.", "Second sentence."]),
            makeSection(index: 1, title: "Chapter 2", texts: ["Third sentence."]),
        ]
        let resolvedTOC = toc ?? resolvedSections.map {
            TOCEntry(title: $0.title, sectionIndex: $0.index, level: 0)
        }
        let resolvedEntry = entry ?? makeEntry(
            path: path,
            title: title,
            author: author,
            format: format,
            totalSections: resolvedSections.count
        )
        let resolvedRecent = recent ?? [resolvedEntry]
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: author,
            publisher: "Phonon Press",
            format: format,
            language: language,
            coverImageData: nil,
            sections: resolvedSections,
            toc: resolvedTOC,
            entry: resolvedEntry,
            recent: resolvedRecent
        )
    }
}

/// Deterministic `ReaderBackendServicing` test double enforcing worker single-active-document semantics.
actor MockBackendService: ReaderBackendServicing {
    // Call logs
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var initCount = 0
    private(set) var openRequests: [OpenDocumentRequest] = []
    private(set) var searchRequests: [SearchDocumentRequest] = []
    private(set) var renderRequests: [RenderPageRequest] = []
    private(set) var ocrRequests: [OCRSectionRequest] = []
    private(set) var chunkSelectionRequests: [ChunkSelectionRequest] = []
    private(set) var preferencesPatches: [PreferencesPatch] = []
    private(set) var positionRequests: [UpdatePositionRequest] = []
    private(set) var removeRecentRequests: [RemoveRecentRequest] = []
    private(set) var addBookmarkRequests: [AddBookmarkRequest] = []
    private(set) var removeBookmarkRequests: [RemoveBookmarkRequest] = []
    private(set) var synthesizeRequests: [SynthesizeSpeechRequest] = []
    private(set) var listSpeechModelsRequests: [ListSpeechModelsRequest] = []
    private(set) var configureSpeechRequests: [ConfigureSpeechRequest] = []
    private(set) var exportRequests: [ExportAudioRequest] = []
    private(set) var eventLog: [String] = []

    // Stateful worker emulation
    private(set) var activeWorkerDocumentID: DocumentID?
    private(set) var recentEntries: [LibraryEntry] = []
    private(set) var bookmarksByPath: [String: [BookmarkEntry]] = [:]

    // Configurable defaults & handlers
    var initResult: InitResult
    var startHandler: (@Sendable () async throws -> Void)?
    var initHandler: (@Sendable () async throws -> InitResult)?
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var searchHandler: (@Sendable (SearchDocumentRequest) async throws -> SearchDocumentResult)?
    var renderHandler: (@Sendable (RenderPageRequest) async throws -> RenderPageResult)?
    var ocrHandler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?
    var chunkSelectionHandler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?
    var updatePreferencesHandler: (@Sendable (PreferencesPatch) async throws -> Void)?
    var updatePositionHandler: (@Sendable (UpdatePositionRequest) async throws -> Void)?
    var removeRecentHandler: (@Sendable (RemoveRecentRequest) async throws -> RecentDocumentsResult)?
    var addBookmarkHandler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?
    var removeBookmarkHandler: (@Sendable (RemoveBookmarkRequest) async throws -> BookmarksResult)?
    var listSpeechModelsHandler: (@Sendable (ListSpeechModelsRequest) async throws -> ListSpeechModelsResult)?
    var configureSpeechHandler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?
    var exportAudioHandler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?

    init(initResult: InitResult = InitResult(ocrEngines: [.macOSVision], weightsReady: true)) {
        self.initResult = initResult
        self.recentEntries = initResult.recent
    }

    // Mutators for test configuration
    func setStartHandler(_ handler: (@Sendable () async throws -> Void)?) { startHandler = handler }
    func setInitHandler(_ handler: (@Sendable () async throws -> InitResult)?) { initHandler = handler }
    func setInitResult(_ result: InitResult) {
        initResult = result
        recentEntries = result.recent
    }
    func setOpenHandler(_ handler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?) { openHandler = handler }
    func setSearchHandler(_ handler: (@Sendable (SearchDocumentRequest) async throws -> SearchDocumentResult)?) { searchHandler = handler }
    func setRenderHandler(_ handler: (@Sendable (RenderPageRequest) async throws -> RenderPageResult)?) { renderHandler = handler }
    func setOCRHandler(_ handler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?) { ocrHandler = handler }
    func setChunkSelectionHandler(_ handler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?) { chunkSelectionHandler = handler }
    func setUpdatePreferencesHandler(_ handler: (@Sendable (PreferencesPatch) async throws -> Void)?) { updatePreferencesHandler = handler }
    func setUpdatePositionHandler(_ handler: (@Sendable (UpdatePositionRequest) async throws -> Void)?) { updatePositionHandler = handler }
    func setRemoveRecentHandler(_ handler: (@Sendable (RemoveRecentRequest) async throws -> RecentDocumentsResult)?) { removeRecentHandler = handler }
    func setAddBookmarkHandler(_ handler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?) { addBookmarkHandler = handler }
    func setRemoveBookmarkHandler(_ handler: (@Sendable (RemoveBookmarkRequest) async throws -> BookmarksResult)?) { removeBookmarkHandler = handler }
    func setListSpeechModelsHandler(_ handler: (@Sendable (ListSpeechModelsRequest) async throws -> ListSpeechModelsResult)?) { listSpeechModelsHandler = handler }
    func setConfigureSpeechHandler(_ handler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?) { configureSpeechHandler = handler }
    func setExportAudioHandler(_ handler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?) { exportAudioHandler = handler }

    // MARK: - WorkerLifecycleServicing

    func start() async throws {
        startCount += 1
        eventLog.append("start")
        if let startHandler {
            try await startHandler()
        }
    }

    func initialize() async throws -> InitResult {
        initCount += 1
        eventLog.append("init")
        if let initHandler {
            let res = try await initHandler()
            recentEntries = res.recent
            return res
        }
        return initResult
    }

    func stop() async {
        stopCount += 1
        activeWorkerDocumentID = nil
        eventLog.append("stop")
    }

    // MARK: - DocumentServicing

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        openRequests.append(request)
        eventLog.append("open:\(request.path)#\(request.document.rawValue)")
        let opened: OpenedDocument
        if let openHandler {
            opened = try await openHandler(request)
        } else {
            let format = DocumentFormat.inferred(fromFilePath: request.path)
            opened = TestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: URL(fileURLWithPath: request.path).deletingPathExtension().lastPathComponent,
                format: format
            )
        }
        activeWorkerDocumentID = opened.id
        recentEntries = opened.recent
        return opened
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        searchRequests.append(request)
        eventLog.append("search:\(request.query)#\(request.document.rawValue)")
        if let searchHandler {
            return try await searchHandler(request)
        }
        guard activeWorkerDocumentID == request.document else {
            throw ReaderError.documentChanged(expected: activeWorkerDocumentID, message: "The document has changed.")
        }
        return SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        renderRequests.append(request)
        eventLog.append("render:\(request.section)@\(request.scale)#\(request.document.rawValue)")
        if let renderHandler {
            return try await renderHandler(request)
        }
        guard activeWorkerDocumentID == request.document else {
            throw ReaderError.documentChanged(expected: activeWorkerDocumentID, message: "The document has changed.")
        }
        return RenderPageResult(imageData: TestFixtures.samplePNG)
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        ocrRequests.append(request)
        eventLog.append("ocr:\(request.section)#\(request.document.rawValue)")
        if let ocrHandler {
            return try await ocrHandler(request)
        }
        guard activeWorkerDocumentID == request.document else {
            throw ReaderError.documentChanged(expected: activeWorkerDocumentID, message: "The document has changed.")
        }
        let updated = TestFixtures.makeSection(
            index: request.section,
            title: "Page \(request.section + 1)",
            texts: ["Recovered sentence one.", "Recovered sentence two."],
            pageNumber: request.section + 1,
            needsOCR: false,
            ocrApplied: true,
            isOCRChunks: true
        )
        return OCRSectionResult(section: updated)
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        chunkSelectionRequests.append(request)
        eventLog.append("chunk_selection")
        if let chunkSelectionHandler {
            return try await chunkSelectionHandler(request)
        }
        let sentences = request.text
            .split(separator: ".")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "\($0)." }
        return ChunkSelectionResult(texts: sentences)
    }

    // MARK: - LibraryServicing

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        preferencesPatches.append(patch)
        eventLog.append("preferences")
        if let updatePreferencesHandler {
            try await updatePreferencesHandler(patch)
        }
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        positionRequests.append(request)
        eventLog.append("position:\(request.path):\(request.section):\(request.chunk)")
        if let updatePositionHandler {
            try await updatePositionHandler(request)
        }
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        removeRecentRequests.append(request)
        eventLog.append("remove_recent:\(request.path)")
        if let removeRecentHandler {
            return try await removeRecentHandler(request)
        }
        recentEntries.removeAll { $0.filePath == request.path }
        return RecentDocumentsResult(recent: recentEntries)
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        addBookmarkRequests.append(request)
        eventLog.append("bookmark:\(request.section):\(request.chunk)#\(request.document.rawValue)")
        if let addBookmarkHandler {
            return try await addBookmarkHandler(request)
        }
        guard activeWorkerDocumentID == request.document else {
            throw ReaderError.documentChanged(expected: activeWorkerDocumentID, message: "The document has changed.")
        }
        let key = String(request.document.rawValue)
        var list = bookmarksByPath[key] ?? []
        let entry = BookmarkEntry(sectionIndex: request.section, chunkIndex: request.chunk, label: request.label)
        list.removeAll { $0.position == entry.position }
        list.append(entry)
        bookmarksByPath[key] = list
        return BookmarksResult(bookmarks: list)
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        removeBookmarkRequests.append(request)
        eventLog.append("remove_bookmark:\(request.section):\(request.chunk)#\(request.document.rawValue)")
        if let removeBookmarkHandler {
            return try await removeBookmarkHandler(request)
        }
        guard activeWorkerDocumentID == request.document else {
            throw ReaderError.documentChanged(expected: activeWorkerDocumentID, message: "The document has changed.")
        }
        let key = String(request.document.rawValue)
        var list = bookmarksByPath[key] ?? []
        list.removeAll { $0.position == request.position }
        bookmarksByPath[key] = list
        return BookmarksResult(bookmarks: list)
    }

    // MARK: - SpeechServicing

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        synthesizeRequests.append(request)
        return SynthesizeSpeechResult(wavData: Data("RIFF0000WAVE".utf8))
    }

    // MARK: - ModelManagementServicing

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        listSpeechModelsRequests.append(request)
        eventLog.append("list_speech_models:\(request.backend)")
        if let listSpeechModelsHandler {
            return try await listSpeechModelsHandler(request)
        }
        return ListSpeechModelsResult(models: [
            SpeechCatalogEntry(id: "kitten_tts_2_mini_f32", name: "Kitten TTS Mini", isInstalled: false),
            SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "Pocket TTS English", isInstalled: true),
        ])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        configureSpeechRequests.append(request)
        eventLog.append("configure_speech:\(request.backend)|\(request.repo)")
        if let configureSpeechHandler {
            return try await configureSpeechHandler(request, onProgress)
        }
        if request.backend.isEmpty && request.repo.isEmpty {
            return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
        }
        let model = SpeechModel(
            repo: request.repo.isEmpty ? "owner/model" : request.repo,
            engine: .transformers,
            path: request.backend.isEmpty ? "/models/local" : nil,
            device: "cuda",
            voices: ["default", "narrator"]
        )
        let update = try SpeechPreferencesUpdate(
            speechBackend: request.backend,
            speechModel: model,
            speechModelVoice: "default"
        )
        return ConfigureSpeechResult(preferences: update, weightsReady: true)
    }

    // MARK: - AudioExportServicing

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        exportRequests.append(request)
        eventLog.append("export:\(request.path)")
        if let exportAudioHandler {
            return try await exportAudioHandler(request, onProgress)
        }
        for index in 0..<request.texts.count {
            onProgress(ExportProgress(completed: index + 1, total: request.texts.count))
        }
        return ExportAudioResult(path: request.path)
    }
}

/// Thread-safe FIFO event stream backing `MockPlaybackService.events()` with deterministic
/// drain/consumption synchronization for tests (zero actor reentrancy on `broadcast`).
private final class PlaybackSubscriberStream: @unchecked Sendable {
    struct DiagnosticState: Sendable {
        let queueCount: Int
        let isFinished: Bool
        let isCancelled: Bool
        let isWaitingForNext: Bool
    }

    private let lock = NSLock()
    private var queue: [PlaybackEvent] = []
    private var isFinished = false
    private var isCancelled = false
    private var isWaitingForNext = false
    private var nextContinuation: CheckedContinuation<PlaybackEvent?, Never>?
    private var drainedWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var didNotifyTerminate = false
    private let onTerminate: @Sendable () -> Void

    init(onTerminate: @escaping @Sendable () -> Void) {
        self.onTerminate = onTerminate
    }

    func enqueue(_ event: PlaybackEvent) {
        let resumeNext: CheckedContinuation<PlaybackEvent?, Never>?
        lock.lock()
        guard !isFinished && !isCancelled else {
            lock.unlock()
            return
        }
        if let continuation = nextContinuation {
            nextContinuation = nil
            isWaitingForNext = false
            resumeNext = continuation
        } else {
            queue.append(event)
            resumeNext = nil
        }
        lock.unlock()
        resumeNext?.resume(returning: event)
    }

    func finish() {
        let resumeNext: CheckedContinuation<PlaybackEvent?, Never>?
        let waiters: [CheckedContinuation<Bool, Never>]
        let shouldTerminate: Bool
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        if queue.isEmpty, let continuation = nextContinuation {
            nextContinuation = nil
            isWaitingForNext = false
            resumeNext = continuation
            shouldTerminate = markTerminatedLocked()
        } else {
            resumeNext = nil
            shouldTerminate = false
        }
        waiters = takeDrainedWaitersIfReadyLocked()
        lock.unlock()

        resumeNext?.resume(returning: nil)
        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if shouldTerminate {
            onTerminate()
        }
    }

    func cancel() {
        let resumeNext: CheckedContinuation<PlaybackEvent?, Never>?
        let waiters: [CheckedContinuation<Bool, Never>]
        let shouldTerminate: Bool
        lock.lock()
        isCancelled = true
        isFinished = true
        queue.removeAll()
        resumeNext = nextContinuation
        nextContinuation = nil
        isWaitingForNext = false
        shouldTerminate = markTerminatedLocked()
        waiters = takeDrainedWaitersIfReadyLocked()
        lock.unlock()

        resumeNext?.resume(returning: nil)
        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if shouldTerminate {
            onTerminate()
        }
    }

    func next() async -> PlaybackEvent? {
        if Task.isCancelled {
            cancel()
            return nil
        }

        enum ImmediateResult {
            case element(PlaybackEvent)
            case end
            case wait
        }

        let (immediate, waiters, shouldTerminate): (ImmediateResult, [CheckedContinuation<Bool, Never>], Bool) = lock.withLock {
            if isCancelled {
                return (.end, takeDrainedWaitersIfReadyLocked(), markTerminatedLocked())
            } else if !queue.isEmpty {
                return (.element(queue.removeFirst()), [], false)
            } else if isFinished {
                return (.end, takeDrainedWaitersIfReadyLocked(), markTerminatedLocked())
            } else {
                return (.wait, [], false)
            }
        }

        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if shouldTerminate {
            onTerminate()
        }

        switch immediate {
        case let .element(event):
            return event
        case .end:
            return nil
        case .wait:
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let (immediateElement, immediateEnd, readyWaiters, terminateNow): (PlaybackEvent?, Bool, [CheckedContinuation<Bool, Never>], Bool) = lock.withLock {
                        if Task.isCancelled || isCancelled {
                            isCancelled = true
                            isFinished = true
                            queue.removeAll()
                            return (nil, true, takeDrainedWaitersIfReadyLocked(), markTerminatedLocked())
                        } else if !queue.isEmpty {
                            return (queue.removeFirst(), false, [], false)
                        } else if isFinished {
                            return (nil, true, takeDrainedWaitersIfReadyLocked(), markTerminatedLocked())
                        } else {
                            isWaitingForNext = true
                            nextContinuation = continuation
                            return (nil, false, takeDrainedWaitersIfReadyLocked(), false)
                        }
                    }

                    for waiter in readyWaiters {
                        waiter.resume(returning: true)
                    }
                    if terminateNow {
                        onTerminate()
                    }
                    if let immediateElement {
                        continuation.resume(returning: immediateElement)
                    } else if immediateEnd {
                        continuation.resume(returning: nil)
                    }
                }
            } onCancel: {
                self.cancel()
            }
        }
    }

    func diagnosticState() -> DiagnosticState {
        lock.withLock {
            DiagnosticState(
                queueCount: queue.count,
                isFinished: isFinished,
                isCancelled: isCancelled,
                isWaitingForNext: isWaitingForNext
            )
        }
    }

    func waitUntilDrained(timeout: Duration = .seconds(5)) async -> Bool {
        if lock.withLock({ isDrainedLocked }) {
            return true
        }

        let waiterID = UUID()
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        enum WaitDecision {
                            case drained
                            case cancelled
                            case parked
                        }
                        let decision: WaitDecision = self.lock.withLock {
                            if self.isDrainedLocked {
                                return .drained
                            }
                            if Task.isCancelled {
                                return .cancelled
                            }
                            self.drainedWaiters[waiterID] = continuation
                            return .parked
                        }
                        switch decision {
                        case .drained:
                            continuation.resume(returning: true)
                        case .cancelled:
                            continuation.resume(returning: false)
                        case .parked:
                            break
                        }
                    }
                } onCancel: {
                    let removed: CheckedContinuation<Bool, Never>? = self.lock.withLock {
                        self.drainedWaiters.removeValue(forKey: waiterID)
                    }
                    removed?.resume(returning: false)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }

            let drained = await group.next() ?? false
            group.cancelAll()
            return drained
        }
    }

    private var isDrainedLocked: Bool {
        if isCancelled {
            return true
        }
        if isFinished {
            return queue.isEmpty
        }
        return queue.isEmpty && isWaitingForNext
    }

    private func takeDrainedWaitersIfReadyLocked() -> [CheckedContinuation<Bool, Never>] {
        guard isDrainedLocked else { return [] }
        let waiters = Array(drainedWaiters.values)
        drainedWaiters.removeAll()
        return waiters
    }

    private func markTerminatedLocked() -> Bool {
        guard !didNotifyTerminate else { return false }
        didNotifyTerminate = true
        return true
    }
}

/// Cancels `PlaybackSubscriberStream` when the owning `AsyncStream` iterator is released
/// (for example when a `for await` loop exits via `break` after dequeuing a buffered event).
private final class PlaybackSubscriberLifetimeToken: @unchecked Sendable {
    private let subscriber: PlaybackSubscriberStream

    init(_ subscriber: PlaybackSubscriberStream) {
        self.subscriber = subscriber
    }

    deinit {
        subscriber.cancel()
    }
}

/// Deterministic `AudioPlaybackServicing` test double modeling production multicast streams,
/// no initial replay, deduplicated state transitions, `.idle` before `.finished`/`.failed`,
/// and cache-hit playback that may omit a `.playing` transition.
actor MockPlaybackService: AudioPlaybackServicing {
    private(set) var supportsLiveRateValue: Bool
    private(set) var currentState: PlaybackState = .idle
    private(set) var playedRequests: [SynthesizeSpeechRequest] = []
    private(set) var prefetchedRequests: [SynthesizeSpeechRequest] = []
    private(set) var toggleCount = 0
    private(set) var stopCount = 0
    private(set) var volumes: [Double] = []
    private(set) var rates: [Double] = []
    private(set) var clearCacheCount = 0
    private(set) var totalSubscriptionCount = 0
    var autoTransitionOnPlay: Bool = true
    var cachedTexts: Set<String> = []
    var omitPlayingEventOnCacheHit: Bool = true
    var eventsHandler: (@Sendable () async -> Void)?
    var beforeStopHandler: (@Sendable () async -> Void)?
    var stopHandler: (@Sendable () async -> Void)?
    var playHandler: (@Sendable (SynthesizeSpeechRequest) async -> Void)?
    var clearCacheHandler: (@Sendable () async -> Void)?

    private var subscribers: [UUID: PlaybackSubscriberStream] = [:]
    private var subscriberCountWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var playWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    init(supportsLiveRate: Bool = false) {
        self.supportsLiveRateValue = supportsLiveRate
    }

    var supportsLiveRate: Bool {
        supportsLiveRateValue
    }

    var state: PlaybackState {
        currentState
    }

    var activeSubscriberCount: Int {
        subscribers.count
    }

    func setCachedTexts(_ texts: Set<String>) {
        cachedTexts = texts
    }

    func setOmitPlayingEventOnCacheHit(_ omit: Bool) {
        omitPlayingEventOnCacheHit = omit
    }

    func setAutoTransitionOnPlay(_ enabled: Bool) {
        autoTransitionOnPlay = enabled
    }

    func setEventsHandler(_ handler: (@Sendable () async -> Void)?) {
        eventsHandler = handler
    }

    func setBeforeStopHandler(_ handler: (@Sendable () async -> Void)?) {
        beforeStopHandler = handler
    }

    func setStopHandler(_ handler: (@Sendable () async -> Void)?) {
        stopHandler = handler
    }

    func setPlayHandler(_ handler: (@Sendable (SynthesizeSpeechRequest) async -> Void)?) {
        playHandler = handler
    }

    func setClearCacheHandler(_ handler: (@Sendable () async -> Void)?) {
        clearCacheHandler = handler
    }

    func events() async -> AsyncStream<PlaybackEvent> {
        if let eventsHandler {
            await eventsHandler()
        }
        totalSubscriptionCount += 1
        let id = UUID()
        let subscriber = PlaybackSubscriberStream { [weak self] in
            Task {
                await self?.removeSubscriber(id: id)
            }
        }
        subscribers[id] = subscriber
        notifySubscriberCountWaiters()
        let lifetimeToken = PlaybackSubscriberLifetimeToken(subscriber)
        return AsyncStream {
            _ = lifetimeToken
            return await subscriber.next()
        } onCancel: {
            subscriber.cancel()
        }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        playedRequests.append(request)
        if let playHandler {
            await playHandler(request)
        } else if autoTransitionOnPlay {
            let isCacheHit = cachedTexts.contains(request.text)
            if isCacheHit && omitPlayingEventOnCacheHit {
                currentState = .playing
            } else {
                transitionState(to: .playing)
            }
        }
        let count = playedRequests.count
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (target, waiter) in playWaiters {
            if count >= target {
                waiter.resume()
            } else {
                remaining.append((target, waiter))
            }
        }
        playWaiters = remaining
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {
        prefetchedRequests.append(request)
    }

    func togglePlayPause() async {
        toggleCount += 1
        switch currentState {
        case .playing, .buffering:
            transitionState(to: .paused)
        case .paused:
            transitionState(to: .playing)
        case .idle:
            break
        }
    }

    func stop() async {
        stopCount += 1
        if let beforeStopHandler {
            await beforeStopHandler()
        }
        transitionState(to: .idle)
        if let stopHandler {
            await stopHandler()
        }
    }

    func setVolume(_ volume: Double) async {
        volumes.append(volume)
    }

    func setRate(_ rate: Double) async {
        rates.append(rate)
    }

    func clearCache() async {
        clearCacheCount += 1
        if let clearCacheHandler {
            await clearCacheHandler()
        }
    }

    // Test triggers
    func emit(_ event: PlaybackEvent) {
        switch event {
        case let .stateChanged(newState):
            transitionState(to: newState)
        case .finished:
            transitionState(to: .idle)
            broadcast(.finished)
        case let .failed(error):
            transitionState(to: .idle)
            broadcast(.failed(error))
        }
    }

    /// Mirrors production `AudioPlaybackService` completion sequence: deduplicated `.stateChanged(.idle)` then `.finished`.
    func emitEndOfMedia() {
        transitionState(to: .idle)
        broadcast(.finished)
    }

    /// Mirrors production `AudioPlaybackService` failure sequence: deduplicated `.stateChanged(.idle)` then `.failed`.
    func emitFailure(_ error: ReaderError) {
        transitionState(to: .idle)
        broadcast(.failed(error))
    }

    func finishEventStream() {
        let active = Array(subscribers.values)
        subscribers.removeAll()
        notifySubscriberCountWaiters()
        for subscriber in active {
            subscriber.finish()
        }
    }

    func waitForActiveSubscriberCount(_ expected: Int) async {
        if subscribers.count == expected {
            return
        }
        await withCheckedContinuation { continuation in
            subscriberCountWaiters.append((expected, continuation))
        }
    }

    /// Deterministically waits until every active subscriber has dequeued and finished handling
    /// all currently queued events (and is parked awaiting the next event or terminated), bounded
    /// by `timeout` with structured diagnostics if a subscriber stalls.
    @discardableResult
    func waitForAllEventsConsumed(
        timeout: Duration = .seconds(5),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let snapshot = Array(subscribers)
        var allDrained = true
        for (id, subscriber) in snapshot {
            let drained = await subscriber.waitUntilDrained(timeout: timeout)
            if !drained {
                allDrained = false
                let state = subscriber.diagnosticState()
                Issue.record(
                    "Timed out after \(timeout) waiting for MockPlaybackService subscriber \(id) to drain (queueCount=\(state.queueCount), isWaitingForNext=\(state.isWaitingForNext), isFinished=\(state.isFinished), isCancelled=\(state.isCancelled), activeSubscribers=\(subscribers.count)).",
                    sourceLocation: sourceLocation
                )
            }
        }
        return allDrained
    }

    func waitForPlayCount(_ expected: Int) async {
        if playedRequests.count >= expected {
            return
        }
        await withCheckedContinuation { continuation in
            playWaiters.append((expected, continuation))
        }
    }

    private func transitionState(to newState: PlaybackState) {
        guard newState != currentState else { return }
        currentState = newState
        broadcast(.stateChanged(newState))
    }

    private func broadcast(_ event: PlaybackEvent) {
        for subscriber in subscribers.values {
            subscriber.enqueue(event)
        }
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
        notifySubscriberCountWaiters()
    }

    private func notifySubscriberCountWaiters() {
        let count = subscribers.count
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (target, waiter) in subscriberCountWaiters {
            if count == target {
                waiter.resume()
            } else {
                remaining.append((target, waiter))
            }
        }
        subscriberCountWaiters = remaining
    }
}

/// Deterministic mock clock.
final class MockTimeProvider: TimeProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var currentNow: Date

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.currentNow = now
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return currentNow
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

func makeTestServices(
    backend: MockBackendService = MockBackendService(),
    playback: MockPlaybackService = MockPlaybackService(),
    time: MockTimeProvider = MockTimeProvider()
) -> ReaderServices {
    ReaderServices(backend: backend, playback: playback, time: time)
}

@MainActor
func waitUntil(
    maxYields: Int = 200,
    condition: @MainActor () -> Bool
) async -> Bool {
    for _ in 0..<maxYields {
        if condition() {
            return true
        }
        await Task.yield()
    }
    return condition()
}
