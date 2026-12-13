import Foundation
import Observation
import ReaderCore

/// Root `@MainActor` `@Observable` session coordinator for the macOS Phonon Reader.
///
/// Owns all feature state models and exposes public UI intents backed by injected ``ReaderServices``.
/// Respects `desktop_reader.worker`'s single-active-document model, separates operation generations
/// per asynchronous domain, prevents stale callbacks and retain cycles, and flushes pending
/// persistence on shutdown.
@MainActor
@Observable
public final class AppModel {
    private enum TaskKey {
        static let bootstrap = "bootstrap"
        static let playbackEvents = "playbackEvents"
        static let openLoop = "openLoop"
        static let search = "search"
        static let render = "render"
        static let ocr = "ocr"
        static let selectionChunk = "selectionChunk"
        static let catalog = "catalog"
        static let modelConfig = "modelConfig"
        static let export = "export"
        static let preferencesFlush = "preferencesFlush"
        static let positionFlush = "positionFlush"
        static let bookmarkQueue = "bookmarkQueue"
        static let recentQueue = "recentQueue"
    }

    private struct PendingNavigation {
        let navigationGeneration: UInt64
        let speechGeneration: UInt64
        let documentID: DocumentID
        let sessionID: UInt64
    }

    private enum PendingBookmarkMutation {
        case add(AddBookmarkRequest)
        case remove(RemoveBookmarkRequest)

        var documentID: DocumentID {
            switch self {
            case let .add(request): request.document
            case let .remove(request): request.document
            }
        }
    }

    // MARK: - Feature Models

    public let preferences: PreferencesModel
    public let library: LibraryModel
    public let document: DocumentModel
    public let playback: PlaybackModel
    public let search: SearchModel
    public let pdf: PDFViewerModel
    public let ocr: OCRModel
    public let speechSettings: SpeechSettingsModel
    public let export: ExportModel

    // MARK: - Session State

    public private(set) var bootstrapState: BootstrapState = .idle
    public private(set) var isWorkerReady: Bool = false
    public private(set) var isShutDown: Bool = false
    public private(set) var statusMessage: String = "Starting…"
    public private(set) var lastError: ReaderError?
    public private(set) var isQueuePanelVisible: Bool = true

    // MARK: - Dependencies & Internal Coordination

    @ObservationIgnored private let services: ReaderServices
    @ObservationIgnored private let tasks = CancellationRegistry()

    // Worker session & separate monotonic operation generations per domain
    @ObservationIgnored private var workerSessionID: UInt64 = 0
    @ObservationIgnored private var bootstrapGeneration: UInt64 = 0
    @ObservationIgnored private var activeBootstrapGeneration: UInt64?
    @ObservationIgnored private var playbackEventGeneration: UInt64 = 0
    @ObservationIgnored private var openGeneration: UInt64 = 0
    @ObservationIgnored private var openLoopID: UInt64 = 0
    @ObservationIgnored private var activeOpenLoopID: UInt64?
    @ObservationIgnored private var openRequestSequence: UInt64 = 0
    @ObservationIgnored private var consumedOpenRequestSequence: UInt64 = 0
    @ObservationIgnored private var navigationGeneration: UInt64 = 0
    @ObservationIgnored private var searchGeneration: UInt64 = 0
    @ObservationIgnored private var renderGeneration: UInt64 = 0
    @ObservationIgnored private var ocrGeneration: UInt64 = 0
    @ObservationIgnored private var speechGeneration: UInt64 = 0
    @ObservationIgnored private var catalogGeneration: UInt64 = 0
    @ObservationIgnored private var modelConfigGeneration: UInt64 = 0
    @ObservationIgnored private var exportGeneration: UInt64 = 0
    @ObservationIgnored private var bookmarkGeneration: UInt64 = 0
    @ObservationIgnored private var recentRevision: UInt64 = 0

    // Worker single-active-document & rapid-switch tracking
    @ObservationIgnored private var lastAllocatedDocumentID: DocumentID?
    @ObservationIgnored private var pendingOpenPath: String?
    @ObservationIgnored private var recoverableDocumentPath: String?
    @ObservationIgnored private var removedRecentPathsDuringOpen: Set<String> = []
    @ObservationIgnored private var autoOCRAttemptedSections: Set<Int> = []
    @ObservationIgnored private var deferredAutoOCRSectionIndex: Int?

    // Playback event arming, preparation & termination recovery barrier
    @ObservationIgnored private var isPlaybackArmed: Bool = false
    @ObservationIgnored private var preparingPlaybackGeneration: UInt64?
    @ObservationIgnored private var pendingNavigation: PendingNavigation?
    @ObservationIgnored private var pendingTerminationPlaybackStopTask: Task<Void, Never>?

    // Serialized persistence & mutation queues with explicit ownership tokens
    @ObservationIgnored private var isShutdownFlushActive: Bool = false
    @ObservationIgnored private var preferencesFlushTokenCounter: UInt64 = 0
    @ObservationIgnored private var activePreferencesFlushToken: UInt64?
    @ObservationIgnored private var positionFlushTokenCounter: UInt64 = 0
    @ObservationIgnored private var activePositionFlushToken: UInt64?
    @ObservationIgnored private var bookmarkQueueTokenCounter: UInt64 = 0
    @ObservationIgnored private var activeBookmarkQueueToken: UInt64?
    @ObservationIgnored private var recentQueueTokenCounter: UInt64 = 0
    @ObservationIgnored private var activeRecentQueueToken: UInt64?
    @ObservationIgnored private var pendingPreferencesPatch: PreferencesPatch?
    @ObservationIgnored private var lastPersistedVolume: Double = ReaderPreferences.defaultVolume
    @ObservationIgnored private var pendingPositionUpdate: UpdatePositionRequest?
    @ObservationIgnored private var failedPositionUpdate: UpdatePositionRequest?
    @ObservationIgnored private var pendingBookmarkMutations: [PendingBookmarkMutation] = []
    @ObservationIgnored private var pendingRecentRemovals: [String] = []

    // MARK: - Initialization & Teardown

    public init(
        services: ReaderServices,
        initialDocumentPath: String? = nil
    ) {
        self.services = services
        self.preferences = PreferencesModel()
        self.library = LibraryModel()
        self.document = DocumentModel()
        self.playback = PlaybackModel()
        self.search = SearchModel()
        self.pdf = PDFViewerModel()
        self.ocr = OCRModel()
        self.speechSettings = SpeechSettingsModel()
        self.export = ExportModel()

        if let initialDocumentPath {
            let trimmed = initialDocumentPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                document.setQueuedOpenPath(trimmed)
            }
        }
    }

    deinit {
        tasks.cancelAll()
    }

    // MARK: - Computed Capabilities (matching MainWindow::refreshControls)

    public var canOpenDocument: Bool {
        isWorkerReady && !isShutDown
    }

    public var canPlay: Bool {
        isWorkerReady && !isShutDown && !document.isOpening && document.hasSections
    }

    public var canRunOCR: Bool {
        isWorkerReady && !isShutDown && !document.isOpening && document.hasSections
            && ocr.isAvailable && !ocr.isRecognizing
    }

    public var canExportSection: Bool {
        isWorkerReady && !isShutDown && !document.isOpening && document.hasSections
            && !export.isExporting && !document.currentChunks.isEmpty
    }

    public var canConfigureSpeech: Bool {
        isWorkerReady && !isShutDown && !speechSettings.isConfiguring
    }

    public var isAnyOperationLoading: Bool {
        bootstrapState.isBootstrapping
            || document.isOpening
            || search.isSearching
            || pdf.isRendering
            || ocr.isRecognizing
            || playback.isChunkingSelection
            || speechSettings.isLoadingCatalog
            || speechSettings.isConfiguring
            || export.isExporting
    }

    public static func isSupportedDocumentURL(_ url: URL) -> Bool {
        SupportedDocumentPath.isSupportedFileURL(url)
    }

    // MARK: - Session Lifecycle

    /// Starts the background worker, loads initial preferences/recents/capabilities,
    /// configures the playback engine, subscribes to playback events, and drains any queued open.
    public func bootstrap(initialDocumentPath: String? = nil) async {
        guard !isShutDown else { return }

        if let initialDocumentPath {
            let trimmed = initialDocumentPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                document.setQueuedOpenPath(trimmed)
            }
        }

        if bootstrapState.isReady && isWorkerReady {
            await drainQueuedOpenIfReady()
            return
        }

        if activeBootstrapGeneration != nil, let existingTask = tasks.task(forKey: TaskKey.bootstrap) {
            await existingTask.value
            return
        }

        await performBootstrap(restarting: false)
    }

    /// Retries bootstrapping the worker after a startup failure or mid-session worker termination.
    /// Idempotent when the worker session is already ready.
    public func retryBootstrap() async {
        guard !isShutDown else { return }

        if bootstrapState.isReady && isWorkerReady {
            await drainQueuedOpenIfReady()
            return
        }

        if activeBootstrapGeneration != nil, let existingTask = tasks.task(forKey: TaskKey.bootstrap) {
            await existingTask.value
            return
        }

        await performBootstrap(restarting: true)
    }

    /// Stops playback, cancels in-flight non-persistence work, flushes any pending preferences
    /// and reading position updates, and cleanly stops the background worker.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        isShutdownFlushActive = true

        // Invalidate every non-persistence operation domain before cancelling so no late callbacks mutate state.
        bootstrapGeneration &+= 1
        activeBootstrapGeneration = nil
        playbackEventGeneration &+= 1
        openGeneration &+= 1
        activeOpenLoopID = nil
        navigationGeneration &+= 1
        searchGeneration &+= 1
        renderGeneration &+= 1
        ocrGeneration &+= 1
        speechGeneration &+= 1
        catalogGeneration &+= 1
        modelConfigGeneration &+= 1
        exportGeneration &+= 1
        bookmarkGeneration &+= 1
        activeBookmarkQueueToken = nil
        activeRecentQueueToken = nil

        pendingOpenPath = nil
        recoverableDocumentPath = nil
        deferredAutoOCRSectionIndex = nil
        failedPositionUpdate = nil
        pendingBookmarkMutations.removeAll()
        pendingRecentRemovals.removeAll()
        document.setQueuedOpenPath(nil)

        isPlaybackArmed = false
        preparingPlaybackGeneration = nil
        pendingNavigation = nil
        playback.clearSelection()
        playback.setRequests(active: nil, prefetched: nil)
        playback.setState(.idle)
        document.clearHighlight()

        let nonPersistenceKeys = [
            TaskKey.bootstrap,
            TaskKey.playbackEvents,
            TaskKey.openLoop,
            TaskKey.search,
            TaskKey.render,
            TaskKey.ocr,
            TaskKey.selectionChunk,
            TaskKey.catalog,
            TaskKey.modelConfig,
            TaskKey.export,
            TaskKey.bookmarkQueue,
            TaskKey.recentQueue,
        ]
        for key in nonPersistenceKeys {
            tasks.cancel(forKey: key)
        }

        document.setOpening(path: nil)
        library.setMutatingBookmarks(false)
        library.setMutatingRecent(false)
        search.clear(keepQuery: true)
        pdf.stopRenderingWithoutError()
        ocr.resetTransientState()
        speechSettings.resetTransientState()
        export.resetForShutdown()

        if let terminationStopTask = pendingTerminationPlaybackStopTask {
            pendingTerminationPlaybackStopTask = nil
            await terminationStopTask.value
        }
        await services.playback.stop()

        if isWorkerReady {
            if abs(preferences.volume - lastPersistedVolume) > 0.0001 {
                mergePendingPreferencesPatch(.volume(preferences.volume))
                lastPersistedVolume = preferences.volume
            }
            await flushPendingPersistence(allowWhenShutDown: true)
        }

        workerSessionID &+= 1
        isShutdownFlushActive = false
        activePreferencesFlushToken = nil
        activePositionFlushToken = nil
        pendingPreferencesPatch = nil
        pendingPositionUpdate = nil
        tasks.cancelAll()
        isWorkerReady = false
        await services.lifecycle.stop()
    }

    /// Flushes all pending preferences and reading position persistence updates to the worker.
    public func flushPendingPersistence() async {
        guard !isShutDown, !isShutdownFlushActive, isWorkerReady else { return }
        await flushPendingPersistence(allowWhenShutDown: false)
    }

    /// Explicitly retries the last failed reading-position persistence request without spinning.
    public func retryPositionSave() async {
        guard !isShutDown, !isShutdownFlushActive, isWorkerReady else { return }
        if pendingPositionUpdate == nil {
            guard let failed = failedPositionUpdate else { return }
            failedPositionUpdate = nil
            document.setPositionSaveError(nil)
            pendingPositionUpdate = failed
        }
        await flushPendingPositionOnly()
    }

    public func dismissError() {
        lastError = nil
    }

    /// Clears any active document open error (and clears `lastError` if it matches that open error).
    public func dismissOpenError() {
        let existingOpenError = document.openError
        document.setOpenError(nil)
        if let existingOpenError, lastError == existingOpenError {
            lastError = nil
        }
    }

    public func setQueuePanelVisible(_ visible: Bool) {
        isQueuePanelVisible = visible
    }

    // MARK: - Document Opening & Navigation

    /// Opens an EPUB or PDF file by path. If called before bootstrap finishes, queues the latest
    /// path to open immediately once ready. If called while another open is in flight, coalesces
    /// rapid switches so only the latest requested document is opened next.
    public func openDocument(path: String) async {
        guard !isShutDown else { return }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let error = ReaderError.invalidDocumentPath(path)
            document.setOpenError(error)
            recordError(error)
            return
        }

        guard isWorkerReady else {
            recoverableDocumentPath = nil
            document.setQueuedOpenPath(trimmed)
            return
        }

        recoverableDocumentPath = nil
        openRequestSequence &+= 1
        let requestSequence = openRequestSequence
        pendingOpenPath = trimmed
        document.setOpening(path: trimmed)
        document.setOpenError(nil)
        statusMessage = "Opening \(SupportedDocumentPath.displayFileName(forPath: trimmed))…"

        while consumedOpenRequestSequence < requestSequence,
              pendingOpenPath != nil,
              !isShutDown,
              isWorkerReady {
            if activeOpenLoopID != nil, let existingLoop = tasks.task(forKey: TaskKey.openLoop) {
                await existingLoop.value
                continue
            }

            openLoopID &+= 1
            let loopID = openLoopID
            let sessionID = workerSessionID
            activeOpenLoopID = loopID
            let task = Task<Void, Never> { @MainActor [weak self] in
                guard let self else { return }
                await self.runOpenLoop(loopID: loopID, sessionID: sessionID)
            }
            tasks.set(task, forKey: TaskKey.openLoop)
            await task.value
        }
    }

    /// Validates a local EPUB/PDF file URL (e.g., from drag-and-drop or file open panel) and opens it.
    public func openDocument(url: URL) async {
        guard !isShutDown else { return }
        guard Self.isSupportedDocumentURL(url) else {
            let error = ReaderError.invalidDocumentPath(url.isFileURL ? url.path : url.absoluteString)
            document.setOpenError(error)
            recordError(error)
            return
        }
        await openDocument(path: url.path)
    }

    /// Opens the most recent document from the welcome shelf, if one exists.
    public func resumeFeaturedDocument() async {
        guard let featured = library.featuredRecent else { return }
        await openDocument(path: featured.filePath)
    }

    /// Navigates to a specific `(sectionIndex, chunkIndex)` position, stopping narration and persisting position.
    public func navigate(to position: ReadingPosition, highlight: Bool = false) async {
        _ = await navigateInternal(to: position, highlight: highlight)
    }

    private func navigateInternal(to position: ReadingPosition, highlight: Bool) async -> Bool {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument, !activeDoc.sections.isEmpty else {
            return false
        }

        navigationGeneration &+= 1
        let navGeneration = navigationGeneration
        speechGeneration &+= 1
        let reservedSpeechGeneration = speechGeneration
        let docID = activeDoc.id
        let sessionID = workerSessionID

        pendingNavigation = PendingNavigation(
            navigationGeneration: navGeneration,
            speechGeneration: reservedSpeechGeneration,
            documentID: docID,
            sessionID: sessionID
        )
        defer {
            if pendingNavigation?.navigationGeneration == navGeneration,
               pendingNavigation?.sessionID == sessionID {
                pendingNavigation = nil
            }
        }

        await performStopPlayback(
            expectedGeneration: reservedSpeechGeneration,
            sessionID: sessionID,
            updateStatus: true
        )

        guard !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              !document.isOpening,
              navigationGeneration == navGeneration,
              speechGeneration == reservedSpeechGeneration,
              let currentDoc = document.activeDocument,
              currentDoc.id == docID,
              !currentDoc.sections.isEmpty else {
            return false
        }

        let clamped = currentDoc.clampedPosition(position)
        if clamped.sectionIndex == document.position.sectionIndex {
            document.setPosition(clamped, highlight: highlight)
        } else {
            showSection(clamped, highlight: highlight, allowAutoOCR: true)
        }
        schedulePositionPersistence(for: currentDoc.path, position: document.position)
        return true
    }

    public func navigate(toSection sectionIndex: Int, chunk chunkIndex: Int = 0, highlight: Bool = false) async {
        await navigate(
            to: ReadingPosition(sectionIndex: sectionIndex, chunkIndex: chunkIndex),
            highlight: highlight
        )
    }

    public func selectTOCEntry(_ entry: TOCEntry) async {
        await navigate(toSection: entry.sectionIndex, chunk: 0, highlight: false)
    }

    public func selectBookmark(_ bookmark: BookmarkEntry) async {
        await navigate(to: bookmark.position, highlight: true)
    }

    public func selectSearchHit(_ hit: SearchHit) async {
        await navigate(to: hit.position, highlight: true)
    }

    /// Shifts forward or backward by `delta` sections, resuming narration at chunk 0 if currently active.
    public func shiftSection(by delta: Int) async {
        guard !isShutDown, isWorkerReady, !document.isOpening, delta != 0, let activeDoc = document.activeDocument else {
            return
        }
        let targetSection = document.position.sectionIndex + delta
        guard activeDoc.sections.indices.contains(targetSection) else {
            return
        }
        let docID = activeDoc.id
        let sessionID = workerSessionID
        let wasPlaying = playback.isActive
        let committed = await navigateInternal(
            to: ReadingPosition(sectionIndex: targetSection, chunkIndex: 0),
            highlight: false
        )
        guard committed,
              wasPlaying,
              !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              !document.isOpening,
              document.activeDocument?.id == docID,
              document.position.sectionIndex == targetSection else {
            return
        }
        await readFrom(chunkIndex: 0)
    }

    /// Shifts forward or backward by `delta` sentences within the active selection or document.
    public func shiftSentence(by delta: Int) async {
        guard !isShutDown, isWorkerReady, !document.isOpening, delta != 0,
              let activeDoc = document.activeDocument, !activeDoc.sections.isEmpty else {
            return
        }

        if playback.isNarratingSelection {
            let clamped = min(max(playback.selectionIndex + delta, 0), playback.selectionChunks.count - 1)
            await startSelectionChunkPlayback(
                at: clamped,
                documentID: activeDoc.id,
                sessionID: workerSessionID
            )
            return
        }

        guard let nextPos = activeDoc.nextSentence(from: document.position, delta: delta, crossSection: true) else {
            return
        }
        if nextPos.sectionIndex != document.position.sectionIndex {
            navigationGeneration &+= 1
            showSection(nextPos, highlight: false, allowAutoOCR: false)
        }
        await readFrom(chunkIndex: nextPos.chunkIndex)
    }

    // MARK: - Playback & Selection Narration

    public func playPause() async {
        guard !isShutDown, isWorkerReady, !document.isOpening, document.hasSections else {
            return
        }
        if playback.state == .idle {
            await readFrom(chunkIndex: document.position.chunkIndex)
        } else {
            let generation = speechGeneration
            let sessionID = workerSessionID
            let docID = document.activeDocument?.id
            await services.playback.togglePlayPause()
            guard !isShutDown,
                  isWorkerReady,
                  workerSessionID == sessionID,
                  speechGeneration == generation,
                  document.activeDocument?.id == docID else {
                return
            }
            let updatedState = await services.playback.state
            guard !isShutDown,
                  isWorkerReady,
                  workerSessionID == sessionID,
                  speechGeneration == generation,
                  document.activeDocument?.id == docID else {
                return
            }
            playback.setState(updatedState)
        }
    }

    /// Starts narration from a specific chunk in the current section (e.g., clicking a sentence or queue item).
    public func readFrom(chunkIndex: Int) async {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument,
              let section = activeDoc.section(at: document.position.sectionIndex) else {
            return
        }

        if section.chunks.isEmpty {
            statusMessage = section.needsOCR
                ? "Run offline OCR to read this page."
                : "There is no readable text in this section."
            return
        }

        navigationGeneration &+= 1
        speechGeneration &+= 1
        let generation = speechGeneration
        let sessionID = workerSessionID
        let docID = activeDoc.id
        tasks.cancel(forKey: TaskKey.selectionChunk)
        playback.clearSelection()

        let clampedChunk = min(max(chunkIndex, 0), section.chunks.count - 1)
        let target = ReadingPosition(sectionIndex: document.position.sectionIndex, chunkIndex: clampedChunk)
        document.setPosition(target, highlight: true)
        await playActive(
            expectedGeneration: generation,
            expectedDocumentID: docID,
            sessionID: sessionID,
            replaceExistingPlayback: true
        )
    }

    /// Starts or replays narration from an exact zero-based chunk index in the active selection queue
    /// without clearing selection, re-chunking, or changing/persisting `document.position`.
    ///
    /// Pass `selectionRevision` when dispatching from a snapshot (such as
    /// `SentenceQueuePresentation.selection`) so obsolete clicks from a prior selection are ignored.
    public func readSelectionChunk(
        at index: Int,
        selectionRevision expectedRevision: Int? = nil
    ) async {
        guard !isShutDown,
              isWorkerReady,
              !document.isOpening,
              let activeDoc = document.activeDocument,
              !activeDoc.sections.isEmpty,
              !hasActivePendingNavigation(forDocumentID: activeDoc.id, sessionID: workerSessionID),
              !playback.isChunkingSelection,
              playback.isNarratingSelection,
              playback.selectionChunks.indices.contains(index) else {
            return
        }
        if let expectedRevision, playback.selectionRevision != expectedRevision {
            return
        }

        await startSelectionChunkPlayback(
            at: index,
            documentID: activeDoc.id,
            sessionID: workerSessionID
        )
    }

    /// Chunks and narrates arbitrary user-selected text without changing `document.position`
    /// or persisting a reading position change.
    public func readSelection(_ text: String) async {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument, !activeDoc.sections.isEmpty else {
            return
        }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let error = ReaderError.emptySelection
            playback.setError(error)
            recordError(error)
            return
        }

        speechGeneration &+= 1
        let generation = speechGeneration
        let docID = activeDoc.id
        let sessionID = workerSessionID

        await performStopPlayback(
            expectedGeneration: generation,
            sessionID: sessionID,
            updateStatus: false
        )

        guard !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              !document.isOpening,
              speechGeneration == generation,
              document.activeDocument?.id == docID else {
            return
        }

        playback.setChunkingSelection(true)
        playback.setError(nil)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.speechGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.selectionChunk)
                }
            }
            do {
                let result = try await self.services.documents.chunkSelection(ChunkSelectionRequest(text: text))
                guard self.speechGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.isWorkerReady,
                      !self.document.isOpening,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }
                self.playback.setChunkingSelection(false)
                let chunks = result.texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !chunks.isEmpty else {
                    self.statusMessage = "There is no readable text in this selection."
                    return
                }
                self.playback.setSelection(chunks: chunks, index: 0)
                await self.playActive(
                    expectedGeneration: generation,
                    expectedDocumentID: docID,
                    sessionID: sessionID,
                    replaceExistingPlayback: true
                )
            } catch {
                guard self.speechGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown else {
                    return
                }
                self.playback.setChunkingSelection(false)
                let readerError = ErrorNormalizer.normalize(error, operation: .chunkSelection)
                if readerError == .cancelled { return }
                self.playback.setError(readerError)
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                self.recordError(readerError)
            }
        }
        tasks.set(task, forKey: TaskKey.selectionChunk)
        await task.value
    }

    /// Stops narration, clears any selection narration queue, and removes sentence highlight.
    public func stopPlayback() async {
        guard !isShutDown, isWorkerReady else { return }
        speechGeneration &+= 1
        let generation = speechGeneration
        let sessionID = workerSessionID
        await performStopPlayback(
            expectedGeneration: generation,
            sessionID: sessionID,
            updateStatus: true
        )
    }

    private func performStopPlayback(
        expectedGeneration: UInt64,
        sessionID: UInt64,
        updateStatus: Bool
    ) async {
        tasks.cancel(forKey: TaskKey.selectionChunk)
        isPlaybackArmed = false
        preparingPlaybackGeneration = nil
        stopPlaybackEventMonitoring()
        playback.clearSelection()
        playback.setRequests(active: nil, prefetched: nil)
        playback.setState(.idle)
        document.clearHighlight()

        await services.playback.stop()
        guard speechGeneration == expectedGeneration,
              workerSessionID == sessionID,
              !isShutDown else {
            return
        }
        playback.setState(.idle)
        if updateStatus && document.hasSections && !document.isOpening {
            statusMessage = "Stopped"
        }
    }

    // MARK: - Bookmarks & Recent Documents

    public func addBookmark(atChunk chunkIndex: Int? = nil) async {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument,
              let section = activeDoc.section(at: document.position.sectionIndex) else {
            return
        }

        let targetChunk: Int
        if let chunkIndex {
            targetChunk = section.chunks.isEmpty ? 0 : min(max(chunkIndex, 0), section.chunks.count - 1)
        } else {
            targetChunk = document.position.chunkIndex
        }
        let chunkText = section.chunks.indices.contains(targetChunk) ? section.chunks[targetChunk].text : nil
        let label = BookmarkLabelFormatter.makeLabel(sectionTitle: section.title, chunkText: chunkText)

        let request = AddBookmarkRequest(
            document: activeDoc.id,
            section: document.position.sectionIndex,
            chunk: targetChunk,
            label: label
        )
        pendingBookmarkMutations.append(.add(request))
        await drainBookmarkQueue()
    }

    public func removeBookmark(at position: ReadingPosition) async {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument else {
            return
        }
        let request = RemoveBookmarkRequest(document: activeDoc.id, position: position)
        pendingBookmarkMutations.append(.remove(request))
        await drainBookmarkQueue()
    }

    public func removeBookmark(_ bookmark: BookmarkEntry) async {
        await removeBookmark(at: bookmark.position)
    }

    public func removeRecent(path: String) async {
        guard !isShutDown, isWorkerReady else { return }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        pendingRecentRemovals.append(trimmed)
        await drainRecentRemovalQueue()
    }

    public func removeRecent(_ entry: LibraryEntry) async {
        await removeRecent(path: entry.filePath)
    }

    // MARK: - Search

    public func updateSearchQuery(_ query: String) {
        search.setQuery(query)
    }

    public func clearSearch() {
        searchGeneration &+= 1
        tasks.cancel(forKey: TaskKey.search)
        search.clear(keepQuery: false)
    }

    public func search(query: String? = nil) async {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument, !activeDoc.sections.isEmpty else {
            return
        }

        if let query {
            search.setQuery(query)
        }

        let trimmed = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration &+= 1
        let generation = searchGeneration
        let docID = activeDoc.id
        let sessionID = workerSessionID
        tasks.cancel(forKey: TaskKey.search)

        guard !trimmed.isEmpty else {
            search.clear(keepQuery: true)
            return
        }

        search.beginSearch(submittedQuery: trimmed)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.searchGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.search)
                }
            }
            do {
                let result = try await self.services.documents.searchDocument(
                    SearchDocumentRequest(document: docID, query: trimmed)
                )
                guard self.searchGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }
                self.search.completeSearch(hits: result.hits)
            } catch {
                guard self.searchGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(error, operation: .search)
                if readerError == .cancelled { return }
                self.search.failSearch(readerError)
                if case .documentChanged = readerError {
                    return
                }
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                self.recordError(readerError)
            }
        }
        tasks.set(task, forKey: TaskKey.search)
        await task.value
    }

    // MARK: - PDF Mode, Zoom, Fit Width & Rendering

    public func setPDFViewMode(_ mode: PDFViewMode) async {
        guard !isShutDown else { return }
        if preferences.pdfViewMode != mode {
            applyPreferencePatch(.pdfViewMode(mode))
        }
        pdf.setViewMode(mode)

        if !pdf.showsPagePane {
            renderGeneration &+= 1
            tasks.cancel(forKey: TaskKey.render)
            pdf.stopRenderingWithoutError()
            return
        }

        if pdf.renderedImageData == nil || pdf.renderedSectionIndex != document.position.sectionIndex {
            await performPDFPageRender()
        }
    }

    public func zoomInPDF() async {
        await setPDFZoom(pdf.zoom + PDFViewerModel.zoomStep)
    }

    public func zoomOutPDF() async {
        await setPDFZoom(pdf.zoom - PDFViewerModel.zoomStep)
    }

    public func setPDFZoom(_ zoom: Double) async {
        guard !isShutDown, zoom.isFinite else { return }
        pdf.setFitWidth(false)
        pdf.setZoom(zoom)
        if pdf.showsPagePane && (pdf.renderedImageData == nil || pdf.needsHigherResolutionRender) {
            await performPDFPageRender()
        }
    }

    public func setPDFFitWidth(_ fitWidth: Bool) async {
        guard !isShutDown else { return }
        pdf.setFitWidth(fitWidth)
        if pdf.showsPagePane && (pdf.renderedImageData == nil || pdf.needsHigherResolutionRender) {
            await performPDFPageRender()
        }
    }

    public func togglePDFFitWidth() async {
        await setPDFFitWidth(!pdf.isFitWidth)
    }

    public func updatePDFViewport(width: Double?, backingScale: Double) async {
        guard !isShutDown else { return }
        pdf.setViewport(width: width, backingScale: backingScale)
        if pdf.showsPagePane && (pdf.renderedImageData == nil || pdf.needsHigherResolutionRender) {
            await performPDFPageRender()
        }
    }

    public func reloadPDFPage() async {
        guard !isShutDown, pdf.showsPagePane else { return }
        await performPDFPageRender()
    }

    // MARK: - Offline OCR

    public func runOCR() async {
        await runOCR(isAutomatic: false)
    }

    public func setAutoOCRScannedPDF(_ enabled: Bool) async {
        guard !isShutDown else { return }
        if preferences.autoOCRScannedPDF != enabled {
            applyPreferencePatch(.autoOCRScannedPDF(enabled))
        }
        if !enabled {
            deferredAutoOCRSectionIndex = nil
            return
        }
        if let activeDoc = document.activeDocument,
           activeDoc.isPDF,
           let section = document.currentSection,
           section.needsOCR,
           !section.ocrApplied,
           ocr.isAvailable {
            if ocr.isRecognizing {
                if !autoOCRAttemptedSections.contains(document.position.sectionIndex) {
                    deferredAutoOCRSectionIndex = document.position.sectionIndex
                }
            } else {
                await runOCR(isAutomatic: true)
            }
        }
    }

    // MARK: - Preferences, Volume, Rate & Voice

    public func setTheme(_ theme: ReaderTheme) async {
        guard !isShutDown, preferences.theme != theme else { return }
        applyPreferencePatch(.theme(theme))
    }

    public func setFontSize(_ size: Int) async {
        guard !isShutDown else { return }
        let clamped = min(max(size, ReaderPreferences.fontSizeRange.lowerBound), ReaderPreferences.fontSizeRange.upperBound)
        guard preferences.fontSize != clamped else { return }
        applyPreferencePatch(.fontSize(clamped))
    }

    public func adjustFontSize(by delta: Int) async {
        await setFontSize(preferences.fontSize + delta)
    }

    public func setAutoAdvanceSections(_ enabled: Bool) async {
        guard !isShutDown, preferences.autoAdvanceSections != enabled else { return }
        applyPreferencePatch(.autoAdvanceSections(enabled))
        await refreshLookaheadIfPlaying()
    }

    /// Updates live playback volume immediately without mutating `preferences.volume` or
    /// `lastPersistedVolume` so cancelled or interrupted slider drags never leak uncommitted
    /// values into preferences or `shutdown()` flushes.
    public func previewPlaybackVolume(_ volume: Double) async {
        guard !isShutDown, volume.isFinite else { return }
        let clamped = min(max(volume, ReaderPreferences.volumeRange.lowerBound), ReaderPreferences.volumeRange.upperBound)
        await services.playback.setVolume(clamped)
    }

    /// Updates live playback rate immediately without mutating `preferences.speed` or enqueueing
    /// persistence when the audio service supports live pitch-compensated rate updates.
    public func previewPlaybackRate(_ speed: Double) async {
        guard !isShutDown, speed.isFinite, playback.supportsLiveRate else { return }
        let clamped = min(max(speed, ReaderPreferences.speedRange.lowerBound), ReaderPreferences.speedRange.upperBound)
        await services.playback.setRate(clamped)
    }

    /// Updates playback volume immediately. Set `persist: false` while dragging a slider and
    /// `persist: true` on release to match legacy desktop behavior.
    public func setVolume(_ volume: Double, persist: Bool = true) async {
        guard !isShutDown, volume.isFinite else { return }
        let clamped = min(max(volume, ReaderPreferences.volumeRange.lowerBound), ReaderPreferences.volumeRange.upperBound)
        preferences.apply(.volume(clamped))
        await services.playback.setVolume(clamped)

        if persist && abs(clamped - lastPersistedVolume) > 0.0001 {
            lastPersistedVolume = clamped
            enqueuePreferencesPersistence(.volume(clamped))
        }
    }

    /// Updates narration speed. When live playback rate is supported, adjusts rate without
    /// re-synthesizing; otherwise restarts active playback or stops paused stale-rate audio.
    public func setSpeed(_ speed: Double) async {
        guard !isShutDown, speed.isFinite else { return }
        let clamped = min(max(speed, ReaderPreferences.speedRange.lowerBound), ReaderPreferences.speedRange.upperBound)
        if abs(preferences.speed - clamped) <= 0.0001 {
            if playback.supportsLiveRate {
                await services.playback.setRate(clamped)
            }
            return
        }

        applyPreferencePatch(.speed(clamped))

        if playback.supportsLiveRate {
            await services.playback.setRate(clamped)
            return
        }

        let sessionID = workerSessionID
        if hasActiveOrPreparingPlayback, let docID = document.activeDocument?.id, !document.isOpening {
            speechGeneration &+= 1
            await playActive(
                expectedGeneration: speechGeneration,
                expectedDocumentID: docID,
                sessionID: sessionID,
                replaceExistingPlayback: true
            )
        } else if playback.isPaused {
            speechGeneration &+= 1
            await stopPausedAudioForInvalidation(expectedGeneration: speechGeneration, sessionID: sessionID)
        }
    }

    /// Updates active voice for the current speech target, invalidating cached audio and
    /// restarting active playback or stopping paused audio.
    public func setVoice(_ voice: String) async {
        guard !isShutDown else { return }
        let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = preferences.speechTarget
        if !target.supportsCustomVoice && !target.availableVoices.contains(trimmed) {
            return
        }
        guard preferences.activeVoice != trimmed else { return }

        applyPreferencePatch(.voice(trimmed, for: target))
        speechSettings.syncFromPreferences(preferences.current)

        let sessionID = workerSessionID
        let docID = document.activeDocument?.id
        let wasActive = hasActiveOrPreparingPlayback
        let wasPaused = !wasActive && playback.isPaused
        let reservedSpeechGen: UInt64?
        if wasActive || wasPaused {
            speechGeneration &+= 1
            reservedSpeechGen = speechGeneration
            isPlaybackArmed = false
            preparingPlaybackGeneration = wasActive ? reservedSpeechGen : nil
            stopPlaybackEventMonitoring()
        } else {
            reservedSpeechGen = nil
        }
        defer {
            if let reservedSpeechGen, preparingPlaybackGeneration == reservedSpeechGen {
                preparingPlaybackGeneration = nil
            }
        }

        await services.playback.clearCache()
        guard !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              let reservedSpeechGen,
              speechGeneration == reservedSpeechGen else {
            return
        }
        if wasActive, let docID, document.activeDocument?.id == docID, !document.isOpening {
            await playActive(
                expectedGeneration: reservedSpeechGen,
                expectedDocumentID: docID,
                sessionID: sessionID,
                replaceExistingPlayback: true
            )
        } else if wasPaused {
            await stopPausedAudioForInvalidation(expectedGeneration: reservedSpeechGen, sessionID: sessionID)
        }
    }

    // MARK: - Speech Model Catalog & Configuration

    public func setSpeechBackendDraft(_ backend: String) {
        let changed = speechSettings.backendURLDraft != backend
        speechSettings.setBackendURLDraft(backend)
        if changed {
            invalidateSpeechCatalog()
        }
    }

    public func setSpeechModelRepoDraft(_ repo: String) {
        speechSettings.setModelRepoDraft(repo)
    }

    public func listSpeechModels(backend: String? = nil) async {
        guard !isShutDown, isWorkerReady else { return }
        if let backend {
            setSpeechBackendDraft(backend)
        }

        let rawBackend = speechSettings.backendURLDraft
        let validated: ListSpeechModelsRequest
        do {
            validated = try ListSpeechModelsRequest(backend: rawBackend).validated()
        } catch {
            speechSettings.failLoadingCatalog(error)
            recordError(error)
            return
        }

        catalogGeneration &+= 1
        let generation = catalogGeneration
        let sessionID = workerSessionID
        tasks.cancel(forKey: TaskKey.catalog)
        speechSettings.beginLoadingCatalog()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.catalogGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.catalog)
                }
            }
            do {
                let result = try await self.services.models.listSpeechModels(validated)
                guard self.catalogGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }
                let currentNormalized = SpeechSettingsModel.normalizedBackendKey(self.speechSettings.backendURLDraft)
                guard currentNormalized == validated.backend else {
                    self.speechSettings.invalidateCatalog()
                    return
                }
                if result.models.isEmpty {
                    let emptyError = ReaderError.modelConfigurationFailed(
                        message: "The server has no offline text-to-speech models."
                    )
                    self.speechSettings.completeLoadingCatalog([], emptyMessageError: emptyError)
                    self.statusMessage = emptyError.localizedDescription
                } else {
                    self.speechSettings.completeLoadingCatalog(result.models)
                }
            } catch {
                guard self.catalogGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown else {
                    return
                }
                let currentNormalized = SpeechSettingsModel.normalizedBackendKey(self.speechSettings.backendURLDraft)
                guard currentNormalized == validated.backend else {
                    self.speechSettings.invalidateCatalog()
                    return
                }
                let readerError = ErrorNormalizer.normalize(
                    error,
                    operation: .listSpeechModels,
                    fallback: { .modelConfigurationFailed(message: $0) }
                )
                if readerError == .cancelled { return }
                self.speechSettings.failLoadingCatalog(readerError)
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                self.recordError(readerError)
            }
        }
        tasks.set(task, forKey: TaskKey.catalog)
        await task.value
    }

    public func configureSpeech(backend: String? = nil, repo: String? = nil) async {
        guard !isShutDown, isWorkerReady, !speechSettings.isConfiguring else {
            return
        }

        let rawBackend = backend ?? speechSettings.backendURLDraft
        let rawRepo = repo ?? speechSettings.modelRepoDraft

        let validated: ConfigureSpeechRequest
        do {
            validated = try ConfigureSpeechRequest(backend: rawBackend, repo: rawRepo).validated()
        } catch {
            speechSettings.failConfiguring(error)
            recordError(error)
            return
        }

        let currentBackendKey = SpeechSettingsModel.normalizedBackendKey(speechSettings.backendURLDraft)
        let targetBackendKey = SpeechSettingsModel.normalizedBackendKey(validated.backend)
        if targetBackendKey != currentBackendKey {
            invalidateSpeechCatalog()
        }

        modelConfigGeneration &+= 1
        let generation = modelConfigGeneration
        let sessionID = workerSessionID
        tasks.cancel(forKey: TaskKey.modelConfig)
        speechSettings.beginConfiguring()
        statusMessage = "Preparing speech model…"

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.modelConfigGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.modelConfig)
                }
            }
            do {
                let result = try await self.services.models.configureSpeech(validated) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.modelConfigGeneration == generation,
                              self.workerSessionID == sessionID,
                              self.speechSettings.isConfiguring,
                              !self.isShutDown else {
                            return
                        }
                        self.speechSettings.updateConfigurationProgress(progress)
                        if let progressMessage = self.speechSettings.progressMessage {
                            self.statusMessage = progressMessage
                        }
                    }
                }
                guard self.modelConfigGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                let priorTarget = self.preferences.speechTarget
                let priorActiveVoice = self.preferences.activeVoice
                let priorModelVoice = self.preferences.current.speechModelVoice
                let nextTarget = result.preferences.speechTarget

                let shouldPreservePriorModelVoice: Bool = {
                    guard let priorModel = priorTarget.model,
                          let nextModel = nextTarget.model,
                          SpeechSettingsModel.normalizedBackendKey(priorTarget.backend)
                              == SpeechSettingsModel.normalizedBackendKey(nextTarget.backend),
                          priorModel.repo == nextModel.repo,
                          result.preferences.speechModelVoice == ReaderPreferences.defaultModelVoice,
                          priorModelVoice != ReaderPreferences.defaultModelVoice,
                          (nextModel.supportsCustomVoice || nextModel.availableVoices.contains(priorModelVoice))
                    else {
                        return false
                    }
                    return true
                }()

                self.preferences.apply(result.preferences)
                if shouldPreservePriorModelVoice {
                    let preserveVoicePatch = PreferencesPatch.voice(priorModelVoice, for: nextTarget)
                    self.preferences.apply(preserveVoicePatch)
                    self.enqueuePreferencesPersistence(preserveVoicePatch)
                }

                let backendChanged = self.speechSettings.completeConfiguring(
                    preferences: self.preferences.current,
                    weightsReady: result.weightsReady
                )
                if backendChanged {
                    self.invalidateSpeechCatalog()
                }

                if let model = result.preferences.speechModel {
                    let device = model.device.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.statusMessage = device.isEmpty
                        ? "Using \(model.repo)"
                        : "Using \(model.repo) on \(device.uppercased())"
                } else {
                    self.statusMessage = "Using the default local model"
                }

                let targetOrVoiceChanged = self.preferences.speechTarget != priorTarget
                    || self.preferences.activeVoice != priorActiveVoice
                guard targetOrVoiceChanged else {
                    return
                }

                let wasActive = self.hasActiveOrPreparingPlayback
                let wasPaused = !wasActive && self.playback.isPaused
                let docID = self.document.activeDocument?.id
                let reservedSpeechGen: UInt64?
                if wasActive || wasPaused {
                    self.speechGeneration &+= 1
                    reservedSpeechGen = self.speechGeneration
                    self.isPlaybackArmed = false
                    self.preparingPlaybackGeneration = wasActive ? reservedSpeechGen : nil
                    self.stopPlaybackEventMonitoring()
                } else {
                    reservedSpeechGen = nil
                }
                defer {
                    if let reservedSpeechGen, self.preparingPlaybackGeneration == reservedSpeechGen {
                        self.preparingPlaybackGeneration = nil
                    }
                }

                await self.services.playback.clearCache()
                guard self.workerSessionID == sessionID,
                      self.isWorkerReady,
                      !self.isShutDown,
                      let reservedSpeechGen,
                      self.speechGeneration == reservedSpeechGen else {
                    return
                }
                if wasActive, let docID, self.document.activeDocument?.id == docID, !self.document.isOpening {
                    await self.playActive(
                        expectedGeneration: reservedSpeechGen,
                        expectedDocumentID: docID,
                        sessionID: sessionID,
                        replaceExistingPlayback: true
                    )
                } else if wasPaused {
                    await self.stopPausedAudioForInvalidation(
                        expectedGeneration: reservedSpeechGen,
                        sessionID: sessionID
                    )
                }
            } catch {
                guard self.modelConfigGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(
                    error,
                    operation: .configureSpeech,
                    fallback: { .modelConfigurationFailed(message: $0) }
                )
                if readerError == .cancelled { return }
                self.speechSettings.failConfiguring(readerError)
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                self.recordError(readerError)
            }
        }
        tasks.set(task, forKey: TaskKey.modelConfig)
        await task.value
    }

    public func selectCatalogModel(_ entry: SpeechCatalogEntry) async {
        speechSettings.setModelRepoDraft(entry.id)
        await configureSpeech(backend: speechSettings.backendURLDraft, repo: entry.id)
    }

    public func resetSpeechToLocalDefault() async {
        await configureSpeech(backend: "", repo: "")
    }

    // MARK: - Audio WAV Export

    public func exportCurrentSection(to destinationPath: String) async {
        guard !isShutDown, isWorkerReady, !document.isOpening, !export.isExporting,
              let activeDoc = document.activeDocument,
              let section = document.currentSection else {
            return
        }

        let texts = section.chunks.map(\.text)
        let rawRequest = ExportAudioRequest(
            path: destinationPath,
            texts: texts,
            preferences: preferences.current,
            documentLanguage: activeDoc.language
        )
        let validated: ExportAudioRequest
        do {
            validated = try rawRequest.validated()
        } catch {
            export.failExport(error)
            recordError(error)
            return
        }

        exportGeneration &+= 1
        let generation = exportGeneration
        let sessionID = workerSessionID
        tasks.cancel(forKey: TaskKey.export)
        export.beginExport(destinationPath: validated.path, totalChunks: texts.count)
        statusMessage = "Exporting WAV…"

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.exportGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.export)
                }
            }
            do {
                let result = try await self.services.export.exportAudio(validated) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.exportGeneration == generation,
                              self.workerSessionID == sessionID,
                              self.export.isExporting,
                              !self.isShutDown else {
                            return
                        }
                        self.export.updateProgress(progress)
                        if self.export.isProgressPresented, let text = self.export.progressText {
                            self.statusMessage = text
                        }
                    }
                }
                guard self.exportGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }
                self.export.completeExport(path: result.path, totalChunks: texts.count)
                let filename = SupportedDocumentPath.displayFileName(forPath: result.path)
                self.statusMessage = "Exported \(filename)"
            } catch {
                guard self.exportGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(
                    error,
                    operation: .export,
                    fallback: { .exportFailed(message: $0) }
                )
                if readerError == .cancelled { return }
                self.export.failExport(readerError)
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                self.recordError(readerError)
            }
        }
        tasks.set(task, forKey: TaskKey.export)
        await task.value
    }

    /// Dismisses the export progress presentation while continuing to track the active worker
    /// export job through completion or error. Conflicting exports remain disallowed until the
    /// tracked job finishes.
    public func dismissExportProgress() {
        guard export.isExporting, export.isProgressPresented else { return }
        export.dismissProgress()
        statusMessage = "Export continuing in background…"
    }

    /// Re-presents the progress UI for an in-flight export whose progress sheet was dismissed.
    public func presentExportProgress() {
        guard export.isExporting, !export.isProgressPresented else { return }
        export.presentProgress()
        if let text = export.progressText {
            statusMessage = text
        }
    }

    // MARK: - Private Bootstrap & Playback Stream

    private func invalidateSpeechCatalog() {
        catalogGeneration &+= 1
        tasks.cancel(forKey: TaskKey.catalog)
        speechSettings.invalidateCatalog()
    }

    private func performBootstrap(restarting: Bool) async {
        bootstrapGeneration &+= 1
        let generation = bootstrapGeneration
        activeBootstrapGeneration = generation
        workerSessionID &+= 1
        let sessionID = workerSessionID

        bootstrapState = .bootstrapping
        isWorkerReady = false
        lastError = nil
        statusMessage = "Starting…"

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeBootstrapGeneration == generation {
                    self.activeBootstrapGeneration = nil
                    self.tasks.clear(forKey: TaskKey.bootstrap)
                }
            }
            do {
                // Recovery barrier: ensure any termination-triggered playback stop completes
                // before starting a recovered worker session or allowing recovered playback.
                if let terminationStopTask = self.pendingTerminationPlaybackStopTask {
                    await terminationStopTask.value
                    if self.pendingTerminationPlaybackStopTask == terminationStopTask {
                        self.pendingTerminationPlaybackStopTask = nil
                    }
                }
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                if restarting {
                    await self.services.lifecycle.stop()
                }
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                try await self.services.lifecycle.start()
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                let initResult = try await self.services.lifecycle.initialize()
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                let liveRate = await self.services.playback.supportsLiveRate
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                self.preferences.replace(initResult.preferences)
                self.lastPersistedVolume = initResult.preferences.clampedVolume
                self.library.setRecent(initResult.recent)
                self.recentRevision &+= 1
                self.ocr.setAvailableEngines(initResult.ocrEngines)
                self.invalidateSpeechCatalog()
                self.speechSettings.applyInitial(
                    preferences: initResult.preferences,
                    weightsReady: initResult.weightsReady,
                    selectedModelCached: initResult.selectedModelCached
                )
                self.pdf.setViewMode(initResult.preferences.pdfViewMode)
                self.playback.setSupportsLiveRate(liveRate)

                await self.services.playback.setRate(initResult.preferences.clampedSpeed)
                await self.services.playback.setVolume(initResult.preferences.clampedVolume)

                let subscribed = await self.startPlaybackEventMonitoring(
                    sessionID: sessionID,
                    boundSpeechGeneration: nil
                )
                guard subscribed,
                      self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                self.isWorkerReady = true
                self.bootstrapState = .ready
                self.statusMessage = "Ready"

                if self.document.queuedOpenPath != nil {
                    self.recoverableDocumentPath = nil
                    await self.drainQueuedOpenIfReady()
                } else if restarting, let previousActivePath = self.recoverableDocumentPath {
                    self.recoverableDocumentPath = nil
                    await self.openDocument(path: previousActivePath)
                }
            } catch {
                guard self.bootstrapGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(error, operation: .initialize)
                if readerError == .cancelled { return }
                self.isWorkerReady = false
                self.bootstrapState = .failed(readerError)
                self.recordError(readerError)
            }
        }

        tasks.set(task, forKey: TaskKey.bootstrap)
        await task.value
    }

    private func drainQueuedOpenIfReady() async {
        guard isWorkerReady, !isShutDown, let queued = document.queuedOpenPath else {
            return
        }
        document.setQueuedOpenPath(nil)
        await openDocument(path: queued)
    }

    private func stopPlaybackEventMonitoring() {
        playbackEventGeneration &+= 1
        tasks.cancel(forKey: TaskKey.playbackEvents)
    }

    private func startPlaybackEventMonitoring(
        sessionID: UInt64,
        boundSpeechGeneration: UInt64?
    ) async -> Bool {
        playbackEventGeneration &+= 1
        let generation = playbackEventGeneration
        tasks.cancel(forKey: TaskKey.playbackEvents)

        let stream = await services.playback.events()
        guard playbackEventGeneration == generation,
              workerSessionID == sessionID,
              !isShutDown,
              !Task.isCancelled,
              (boundSpeechGeneration == nil || speechGeneration == boundSpeechGeneration) else {
            return false
        }

        let listener = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self,
                      self.playbackEventGeneration == generation,
                      self.workerSessionID == sessionID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    break
                }
                if let boundSpeechGeneration, self.speechGeneration != boundSpeechGeneration {
                    break
                }
                await self.handlePlaybackEvent(
                    event,
                    sessionID: sessionID,
                    expectedSpeechGeneration: boundSpeechGeneration
                )
            }
            if let self, self.playbackEventGeneration == generation {
                self.tasks.clear(forKey: TaskKey.playbackEvents)
            }
        }
        tasks.set(listener, forKey: TaskKey.playbackEvents)
        return true
    }

    private func handlePlaybackEvent(
        _ event: PlaybackEvent,
        sessionID: UInt64,
        expectedSpeechGeneration: UInt64?
    ) async {
        guard workerSessionID == sessionID, !isShutDown else { return }
        if let expectedSpeechGeneration, speechGeneration != expectedSpeechGeneration {
            return
        }

        switch event {
        case let .stateChanged(newState):
            playback.setState(newState)
            switch newState {
            case .buffering:
                statusMessage = "Generating narration…"
            case .playing:
                statusMessage = "Playing"
            case .paused:
                statusMessage = "Paused"
            case .idle:
                break
            }

        case .finished:
            await handlePlaybackFinished(
                sessionID: sessionID,
                expectedSpeechGeneration: expectedSpeechGeneration ?? speechGeneration
            )

        case let .failed(error):
            guard isPlaybackArmed || playback.isActive || playback.isPaused else {
                return
            }
            isPlaybackArmed = false
            playback.setRequests(active: nil, prefetched: nil)
            playback.setState(.idle)
            playback.setError(error)
            handleWorkerTerminationIfNeeded(error, sessionID: sessionID)
            recordError(error)
        }
    }

    private func handlePlaybackFinished(
        sessionID: UInt64,
        expectedSpeechGeneration: UInt64
    ) async {
        guard !isShutDown,
              isWorkerReady,
              !document.isOpening,
              workerSessionID == sessionID,
              speechGeneration == expectedSpeechGeneration,
              isPlaybackArmed,
              let activeDoc = document.activeDocument else {
            return
        }

        if playback.isNarratingSelection {
            if playback.selectionIndex + 1 < playback.selectionChunks.count {
                playback.setSelectionIndex(playback.selectionIndex + 1)
                await playActive(
                    expectedGeneration: expectedSpeechGeneration,
                    expectedDocumentID: activeDoc.id,
                    sessionID: sessionID,
                    replaceExistingPlayback: false
                )
            } else {
                isPlaybackArmed = false
                playback.clearSelection()
                playback.setRequests(active: nil, prefetched: nil)
                statusMessage = "Finished selection"
            }
            return
        }

        guard let nextPos = activeDoc.nextSentence(
            from: document.position,
            delta: 1,
            crossSection: preferences.autoAdvanceSections
        ) else {
            isPlaybackArmed = false
            playback.setRequests(active: nil, prefetched: nil)
            statusMessage = "Finished narration"
            return
        }

        if nextPos.sectionIndex != document.position.sectionIndex {
            showSection(nextPos, highlight: false, allowAutoOCR: false)
        } else {
            document.setPosition(nextPos, highlight: false)
        }
        await playActive(
            expectedGeneration: expectedSpeechGeneration,
            expectedDocumentID: activeDoc.id,
            sessionID: sessionID,
            replaceExistingPlayback: false
        )
    }

    // MARK: - Private Open Loop & Reconciliation

    private func allocateNextDocumentID() -> DocumentID {
        let next = lastAllocatedDocumentID?.next() ?? DocumentID(rawValue: 1)
        lastAllocatedDocumentID = next
        return next
    }

    private func runOpenLoop(loopID: UInt64, sessionID: UInt64) async {
        var intermediateCommittedDoc: OpenedDocument?

        defer {
            // Relinquish ownership and clear opening state strictly for the owning loop & session.
            if activeOpenLoopID == loopID && workerSessionID == sessionID {
                activeOpenLoopID = nil
                tasks.clear(forKey: TaskKey.openLoop)
                if pendingOpenPath == nil || isShutDown || !isWorkerReady {
                    document.setOpening(path: nil)
                }
            }
        }

        while let nextPath = pendingOpenPath,
              !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              activeOpenLoopID == loopID,
              !Task.isCancelled {
            pendingOpenPath = nil
            consumedOpenRequestSequence = openRequestSequence
            openGeneration &+= 1
            navigationGeneration &+= 1
            document.setOpening(path: nextPath)
            document.setOpenError(nil)
            statusMessage = "Opening \(SupportedDocumentPath.displayFileName(forPath: nextPath))…"

            speechGeneration &+= 1
            await performStopPlayback(
                expectedGeneration: speechGeneration,
                sessionID: sessionID,
                updateStatus: false
            )
            await flushPendingPositionOnly()
            guard !isShutDown,
                  isWorkerReady,
                  workerSessionID == sessionID,
                  activeOpenLoopID == loopID,
                  !Task.isCancelled else {
                break
            }

            removedRecentPathsDuringOpen.removeAll()
            let requestedID = allocateNextDocumentID()

            do {
                let opened = try await services.documents.openDocument(
                    OpenDocumentRequest(path: nextPath, document: requestedID)
                )
                guard !isShutDown,
                      isWorkerReady,
                      workerSessionID == sessionID,
                      activeOpenLoopID == loopID,
                      !Task.isCancelled else {
                    break
                }
                guard opened.id == requestedID else {
                    throw ReaderError.malformedPayload(
                        detail: "OpenedDocument id mismatch: expected \(requestedID), received \(opened.id)."
                    )
                }

                // Invalidate all document-scoped operations from any prior document.
                invalidateDocumentScopedOperations()

                // Reconcile recents against any removals that completed while `open` was in flight.
                let reconciledRecent = opened.recent.filter { entry in
                    entry.filePath == opened.path || !removedRecentPathsDuringOpen.contains(entry.filePath)
                }
                library.setRecent(reconciledRecent)
                recentRevision &+= 1
                library.setBookmarks(opened.entry.bookmarks)
                document.setActiveDocument(opened)
                search.clear(keepQuery: false)
                pdf.setIsPDFDocument(opened.isPDF)
                pdf.clearRenderedPage()
                ocr.resetForDocumentChange()

                if pendingOpenPath != nil {
                    // Worker's active document is now `opened`, but a newer switch is already queued.
                    // Hold `opened` without firing wasted PDF renders or auto-OCR until the switch settles.
                    intermediateCommittedDoc = opened
                    continue
                }

                intermediateCommittedDoc = nil
                document.setOpening(path: nil)
                activateOpenedDocumentSection(opened)
                if !ocr.isRecognizing {
                    statusMessage = "Opened \(opened.title)"
                }
            } catch {
                guard !isShutDown,
                      workerSessionID == sessionID,
                      activeOpenLoopID == loopID else {
                    break
                }
                let readerError = ErrorNormalizer.normalize(error, operation: .open)
                if readerError == .cancelled { break }

                if handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID) {
                    intermediateCommittedDoc = nil
                    pendingOpenPath = nil
                    document.setOpening(path: nil)
                    document.setOpenError(readerError)
                    recordError(readerError)
                    break
                }

                if pendingOpenPath != nil {
                    // A newer open request supersedes this transient failure.
                    continue
                }

                document.setOpening(path: nil)
                if let intermediate = intermediateCommittedDoc {
                    // Worker switched to `intermediate` before the final open failed;
                    // activate `intermediate` so UI matches the worker's single active document.
                    intermediateCommittedDoc = nil
                    activateOpenedDocumentSection(intermediate)
                }
                document.setOpenError(readerError)
                recordError(readerError)
            }
        }
    }

    private func invalidateDocumentScopedOperations() {
        navigationGeneration &+= 1
        searchGeneration &+= 1
        renderGeneration &+= 1
        ocrGeneration &+= 1
        bookmarkGeneration &+= 1
        activeBookmarkQueueToken = nil
        speechGeneration &+= 1
        preparingPlaybackGeneration = nil
        pendingNavigation = nil
        autoOCRAttemptedSections.removeAll()
        deferredAutoOCRSectionIndex = nil
        pendingBookmarkMutations.removeAll()

        stopPlaybackEventMonitoring()
        tasks.cancel(forKey: TaskKey.search)
        tasks.cancel(forKey: TaskKey.render)
        tasks.cancel(forKey: TaskKey.ocr)
        tasks.cancel(forKey: TaskKey.selectionChunk)
        tasks.cancel(forKey: TaskKey.bookmarkQueue)
        library.setMutatingBookmarks(false)
    }

    private func activateOpenedDocumentSection(_ opened: OpenedDocument) {
        guard !opened.sections.isEmpty else {
            document.setPosition(.start, highlight: false)
            return
        }
        let resumed = opened.clampedPosition(opened.entry.lastPosition)
        showSection(resumed, highlight: resumed.chunkIndex > 0, allowAutoOCR: true)
    }

    private func showSection(_ target: ReadingPosition, highlight: Bool, allowAutoOCR: Bool) {
        guard let activeDoc = document.activeDocument, !activeDoc.sections.isEmpty else {
            document.setPosition(.start, highlight: false)
            return
        }

        let clamped = activeDoc.clampedPosition(target)
        document.setPosition(clamped, highlight: highlight)
        deferredAutoOCRSectionIndex = nil

        renderGeneration &+= 1
        tasks.cancel(forKey: TaskKey.render)
        pdf.setIsPDFDocument(activeDoc.isPDF)
        pdf.clearRenderedPage()

        if pdf.showsPagePane {
            _ = startPDFPageRenderTask()
        }

        if allowAutoOCR,
           activeDoc.isPDF,
           preferences.autoOCRScannedPDF,
           let section = activeDoc.section(at: clamped.sectionIndex),
           section.needsOCR,
           !section.ocrApplied,
           !autoOCRAttemptedSections.contains(clamped.sectionIndex),
           ocr.isAvailable {
            if ocr.isRecognizing {
                deferredAutoOCRSectionIndex = clamped.sectionIndex
            } else {
                _ = startOCRTask(isAutomatic: true)
            }
        }
    }

    // MARK: - Private PDF Render & OCR Execution

    private func performPDFPageRender() async {
        guard let task = startPDFPageRenderTask() else { return }
        await task.value
    }

    private func startPDFPageRenderTask() -> Task<Void, Never>? {
        guard !isShutDown, isWorkerReady, !document.isOpening,
              let activeDoc = document.activeDocument,
              activeDoc.isPDF,
              pdf.showsPagePane,
              activeDoc.sections.indices.contains(document.position.sectionIndex) else {
            return nil
        }

        renderGeneration &+= 1
        let generation = renderGeneration
        let docID = activeDoc.id
        let sessionID = workerSessionID
        let pageIndex = document.position.sectionIndex
        let scale = pdf.targetRenderScale

        pdf.beginRendering()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.renderGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.render)
                }
            }
            do {
                let result = try await self.services.documents.renderPage(
                    RenderPageRequest(document: docID, section: pageIndex, scale: scale)
                )
                guard self.renderGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      self.document.position.sectionIndex == pageIndex,
                      self.pdf.showsPagePane,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }
                guard !result.isEmpty else {
                    let error = ReaderError.malformedPayload(detail: "Unable to render page.")
                    self.pdf.failRendering(error)
                    return
                }
                self.pdf.completeRendering(imageData: result.imageData, sectionIndex: pageIndex, scale: scale)
            } catch {
                guard self.renderGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      self.document.position.sectionIndex == pageIndex,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(error, operation: .render)
                if readerError == .cancelled { return }
                self.pdf.failRendering(readerError)
                if case .documentChanged = readerError {
                    return
                }
                self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
            }
        }
        tasks.set(task, forKey: TaskKey.render)
        return task
    }

    private func runOCR(isAutomatic: Bool) async {
        guard let task = startOCRTask(isAutomatic: isAutomatic) else { return }
        await task.value
    }

    private func startOCRTask(isAutomatic: Bool) -> Task<Void, Never>? {
        guard !isShutDown, isWorkerReady, !document.isOpening, !ocr.isRecognizing,
              let activeDoc = document.activeDocument,
              activeDoc.sections.indices.contains(document.position.sectionIndex) else {
            return nil
        }

        let docID = activeDoc.id
        let sectionIndex = document.position.sectionIndex

        guard ocr.isAvailable else {
            if !isAutomatic {
                let error = ReaderError.ocrUnavailable
                ocr.failRecognition(error, sectionIndex: sectionIndex, documentID: docID)
                recordError(error)
            }
            return nil
        }

        ocrGeneration &+= 1
        let generation = ocrGeneration
        let sessionID = workerSessionID
        autoOCRAttemptedSections.insert(sectionIndex)
        if deferredAutoOCRSectionIndex == sectionIndex {
            deferredAutoOCRSectionIndex = nil
        }

        ocr.beginRecognition(sectionIndex: sectionIndex)
        statusMessage = "Running offline OCR…"

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.ocrGeneration == generation {
                    self.tasks.clear(forKey: TaskKey.ocr)
                }
            }
            do {
                let result = try await self.services.documents.runOCR(
                    OCRSectionRequest(document: docID, section: sectionIndex)
                )
                guard self.ocrGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.isWorkerReady,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown,
                      !Task.isCancelled else {
                    return
                }

                try self.document.replaceSection(at: sectionIndex, with: result.section)
                let recognized = result.section.recognizedOCRChunkCount
                self.ocr.completeRecognition(recognizedChunkCount: recognized)

                if sectionIndex == self.document.position.sectionIndex {
                    if self.hasActivePendingNavigation(forDocumentID: docID, sessionID: sessionID) {
                        // Pending navigation already stopped playback and owns `speechGeneration`;
                        // keep position valid in place without bumping `speechGeneration` or
                        // issuing a redundant stop that would drop the user's navigation.
                        let clamped = self.document.activeDocument?.clampedPosition(self.document.position) ?? .start
                        self.document.setPosition(clamped, highlight: false)
                    } else {
                        let navGenBeforeStop = self.navigationGeneration
                        self.speechGeneration &+= 1
                        let stopGen = self.speechGeneration
                        await self.performStopPlayback(
                            expectedGeneration: stopGen,
                            sessionID: sessionID,
                            updateStatus: false
                        )
                        guard self.ocrGeneration == generation,
                              self.workerSessionID == sessionID,
                              self.isWorkerReady,
                              self.document.activeDocument?.id == docID,
                              !self.isShutDown else {
                            return
                        }
                        if self.navigationGeneration == navGenBeforeStop,
                           self.document.position.sectionIndex == sectionIndex {
                            let clamped = self.document.activeDocument?.clampedPosition(self.document.position) ?? .start
                            self.document.setPosition(clamped, highlight: false)
                        }
                    }
                }

                if recognized > 0 {
                    self.statusMessage = recognized == 1
                        ? "OCR recognized 1 sentence"
                        : "OCR recognized \(recognized) sentences"
                } else {
                    self.statusMessage = "OCR found no readable text"
                }

                self.maybeStartDeferredAutoOCR(sessionID: sessionID, documentID: docID)
            } catch {
                guard self.ocrGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.document.activeDocument?.id == docID,
                      !self.isShutDown else {
                    return
                }
                let readerError = ErrorNormalizer.normalize(
                    error,
                    operation: .ocr,
                    fallback: { .ocrFailed(message: $0) }
                )
                if readerError == .cancelled { return }
                self.ocr.failRecognition(
                    readerError,
                    sectionIndex: sectionIndex,
                    documentID: docID
                )
                if case .documentChanged = readerError {
                    return
                }
                if !self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID) {
                    self.recordError(readerError)
                    self.maybeStartDeferredAutoOCR(sessionID: sessionID, documentID: docID)
                } else {
                    self.recordError(readerError)
                }
            }
        }
        tasks.set(task, forKey: TaskKey.ocr)
        return task
    }

    private func maybeStartDeferredAutoOCR(sessionID: UInt64, documentID: DocumentID) {
        guard !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID,
              !document.isOpening,
              !ocr.isRecognizing,
              preferences.autoOCRScannedPDF,
              ocr.isAvailable,
              let deferredSection = deferredAutoOCRSectionIndex,
              let activeDoc = document.activeDocument,
              activeDoc.id == documentID,
              activeDoc.isPDF,
              document.position.sectionIndex == deferredSection,
              let section = activeDoc.section(at: deferredSection),
              section.needsOCR,
              !section.ocrApplied,
              !autoOCRAttemptedSections.contains(deferredSection) else {
            return
        }
        deferredAutoOCRSectionIndex = nil
        _ = startOCRTask(isAutomatic: true)
    }

    // MARK: - Private Playback Helpers

    private func hasActivePendingNavigation(forDocumentID docID: DocumentID, sessionID: UInt64) -> Bool {
        guard let pending = pendingNavigation else {
            return false
        }
        return pending.sessionID == sessionID
            && pending.documentID == docID
            && pending.navigationGeneration == navigationGeneration
            && pending.speechGeneration == speechGeneration
            && workerSessionID == sessionID
            && isWorkerReady
            && !isShutDown
            && !document.isOpening
    }

    private var hasActiveOrPreparingPlayback: Bool {
        playback.isActive || preparingPlaybackGeneration == speechGeneration
    }

    private func makeSpeechRequest(text: String, documentLanguage: String) -> SynthesizeSpeechRequest {
        SynthesizeSpeechRequest(
            text: text,
            preferences: preferences.current,
            documentLanguage: documentLanguage,
            usesLivePlaybackRate: playback.supportsLiveRate
        )
    }

    private func startSelectionChunkPlayback(
        at index: Int,
        documentID: DocumentID,
        sessionID: UInt64
    ) async {
        let currentRevision = playback.selectionRevision
        let navGeneration = navigationGeneration
        playback.setSelectionIndex(index)
        speechGeneration &+= 1
        await playActive(
            expectedGeneration: speechGeneration,
            expectedDocumentID: documentID,
            sessionID: sessionID,
            replaceExistingPlayback: true,
            expectedNavigationGeneration: navGeneration,
            expectedSelectionRevision: currentRevision
        )
    }

    private func playActive(
        expectedGeneration: UInt64,
        expectedDocumentID: DocumentID,
        sessionID: UInt64,
        replaceExistingPlayback: Bool,
        expectedNavigationGeneration: UInt64? = nil,
        expectedSelectionRevision: Int? = nil
    ) async {
        func isContextStillValid() -> Bool {
            guard !isShutDown,
                  isWorkerReady,
                  !document.isOpening,
                  workerSessionID == sessionID,
                  speechGeneration == expectedGeneration,
                  document.activeDocument?.id == expectedDocumentID else {
                return false
            }
            if let expectedNavigationGeneration, navigationGeneration != expectedNavigationGeneration {
                return false
            }
            if let expectedSelectionRevision,
               (!playback.isNarratingSelection
                   || playback.isChunkingSelection
                   || playback.selectionRevision != expectedSelectionRevision) {
                return false
            }
            return true
        }

        guard isContextStillValid(), let activeDoc = document.activeDocument else {
            return
        }

        preparingPlaybackGeneration = expectedGeneration
        defer {
            if preparingPlaybackGeneration == expectedGeneration {
                preparingPlaybackGeneration = nil
            }
        }

        playback.setError(nil)

        let request: SynthesizeSpeechRequest
        let nextRequest: SynthesizeSpeechRequest?

        if playback.isNarratingSelection {
            guard let currentText = playback.currentSelectionText else {
                return
            }
            request = makeSpeechRequest(text: currentText, documentLanguage: activeDoc.language)
            let nextIndex = playback.selectionIndex + 1
            if playback.selectionChunks.indices.contains(nextIndex) {
                nextRequest = makeSpeechRequest(
                    text: playback.selectionChunks[nextIndex],
                    documentLanguage: activeDoc.language
                )
            } else {
                nextRequest = nil
            }
        } else {
            guard let currentChunk = activeDoc.chunk(at: document.position) else {
                return
            }
            document.setHighlightedChunk(document.position.chunkIndex)
            schedulePositionPersistence(for: activeDoc.path, position: document.position)

            request = makeSpeechRequest(text: currentChunk.text, documentLanguage: activeDoc.language)
            let nextPos = activeDoc.nextSentence(
                from: document.position,
                delta: 1,
                crossSection: preferences.autoAdvanceSections
            )
            nextRequest = nextPos
                .flatMap { activeDoc.chunk(at: $0) }
                .map { makeSpeechRequest(text: $0.text, documentLanguage: activeDoc.language) }
        }

        if replaceExistingPlayback {
            isPlaybackArmed = false
            stopPlaybackEventMonitoring()
            playback.setState(.idle)
            await services.playback.stop()
            guard isContextStillValid() else {
                return
            }

            let subscribed = await startPlaybackEventMonitoring(
                sessionID: sessionID,
                boundSpeechGeneration: expectedGeneration
            )
            guard subscribed, isContextStillValid() else {
                return
            }
        }

        isPlaybackArmed = true
        playback.setRequests(active: request, prefetched: nextRequest)
        await services.playback.play(request)
        guard isContextStillValid(), isPlaybackArmed else {
            return
        }

        let updatedState = await services.playback.state
        guard isContextStillValid(), isPlaybackArmed else {
            return
        }

        if updatedState != .idle {
            playback.setState(updatedState)
            switch updatedState {
            case .buffering:
                statusMessage = "Generating narration…"
            case .playing:
                statusMessage = "Playing"
            case .paused:
                statusMessage = "Paused"
            case .idle:
                break
            }
            if let nextRequest {
                await services.playback.prefetch(nextRequest)
            }
        }
    }

    private func refreshLookaheadIfPlaying() async {
        guard !isShutDown, isWorkerReady, playback.isActive, !playback.isNarratingSelection,
              let activeDoc = document.activeDocument else {
            return
        }
        let nextPos = activeDoc.nextSentence(
            from: document.position,
            delta: 1,
            crossSection: preferences.autoAdvanceSections
        )
        let nextRequest = nextPos
            .flatMap { activeDoc.chunk(at: $0) }
            .map { makeSpeechRequest(text: $0.text, documentLanguage: activeDoc.language) }
        playback.setPrefetchedRequest(nextRequest)
        if let nextRequest {
            await services.playback.prefetch(nextRequest)
        }
    }

    private func stopPausedAudioForInvalidation(expectedGeneration: UInt64, sessionID: UInt64) async {
        isPlaybackArmed = false
        preparingPlaybackGeneration = nil
        stopPlaybackEventMonitoring()
        playback.setRequests(active: nil, prefetched: nil)
        playback.setState(.idle)
        await services.playback.stop()
        guard speechGeneration == expectedGeneration,
              workerSessionID == sessionID,
              !isShutDown else {
            return
        }
        playback.setState(.idle)
    }

    // MARK: - Private Serialized Persistence & Mutation Queues

    private func applyPreferencePatch(_ patch: PreferencesPatch) {
        guard !patch.isEmpty else { return }
        preferences.apply(patch)
        enqueuePreferencesPersistence(patch)
    }

    private func mergePendingPreferencesPatch(_ patch: PreferencesPatch) {
        if let existing = pendingPreferencesPatch {
            pendingPreferencesPatch = existing.merging(patch)
        } else {
            pendingPreferencesPatch = patch
        }
    }

    private func enqueuePreferencesPersistence(_ patch: PreferencesPatch) {
        guard isWorkerReady, !isShutDown, !isShutdownFlushActive, !patch.isEmpty else { return }
        mergePendingPreferencesPatch(patch)
        startPreferencesFlushTaskIfNeeded()
    }

    private func startPreferencesFlushTaskIfNeeded() {
        guard isWorkerReady, !isShutDown, !isShutdownFlushActive,
              pendingPreferencesPatch != nil,
              activePreferencesFlushToken == nil else {
            return
        }

        preferencesFlushTokenCounter &+= 1
        let token = preferencesFlushTokenCounter
        let sessionID = workerSessionID
        activePreferencesFlushToken = token
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.runPreferencesFlushLoop(
                allowWhenShutDown: false,
                sessionID: sessionID,
                ownerToken: token
            )
        }
        tasks.set(task, forKey: TaskKey.preferencesFlush)
    }

    private func runPreferencesFlushLoop(
        allowWhenShutDown: Bool,
        sessionID: UInt64,
        ownerToken: UInt64?
    ) async {
        defer {
            if let ownerToken, activePreferencesFlushToken == ownerToken {
                activePreferencesFlushToken = nil
                tasks.clear(forKey: TaskKey.preferencesFlush)
            }
            if activePreferencesFlushToken == nil && (!isShutdownFlushActive || allowWhenShutDown) {
                preferences.setSaving(false)
            }
        }

        preferences.setSaving(true)
        while let nextPatch = pendingPreferencesPatch,
              isWorkerReady,
              workerSessionID == sessionID,
              (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) {
            if let ownerToken, activePreferencesFlushToken != ownerToken {
                break
            }
            pendingPreferencesPatch = nil
            do {
                try await services.library.updatePreferences(nextPatch)
                guard workerSessionID == sessionID else { break }
                preferences.setSaveError(nil)
            } catch {
                guard workerSessionID == sessionID else { break }
                let readerError = ErrorNormalizer.normalize(error, operation: .preferences)
                if readerError != .cancelled {
                    preferences.setSaveError(readerError)
                    if !allowWhenShutDown && !isShutDown && !isShutdownFlushActive {
                        handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                        recordError(readerError)
                    } else if case .workerTerminated = readerError {
                        isWorkerReady = false
                    }
                }
                if !isWorkerReady {
                    pendingPreferencesPatch = nil
                    break
                }
            }
            if !allowWhenShutDown && (isShutDown || isShutdownFlushActive) {
                break
            }
        }
    }

    private func schedulePositionPersistence(for path: String, position: ReadingPosition) {
        library.updateRecentPosition(path: path, position: position)
        guard isWorkerReady, !isShutDown, !isShutdownFlushActive else { return }

        failedPositionUpdate = nil
        document.setPositionSaveError(nil)
        pendingPositionUpdate = UpdatePositionRequest(path: path, position: position)
        startPositionFlushTaskIfNeeded()
    }

    private func startPositionFlushTaskIfNeeded() {
        guard isWorkerReady, !isShutDown, !isShutdownFlushActive,
              pendingPositionUpdate != nil,
              activePositionFlushToken == nil else {
            return
        }

        positionFlushTokenCounter &+= 1
        let token = positionFlushTokenCounter
        let sessionID = workerSessionID
        activePositionFlushToken = token
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.runPositionFlushLoop(
                allowWhenShutDown: false,
                sessionID: sessionID,
                ownerToken: token
            )
        }
        tasks.set(task, forKey: TaskKey.positionFlush)
    }

    private func runPositionFlushLoop(
        allowWhenShutDown: Bool,
        sessionID: UInt64,
        ownerToken: UInt64?
    ) async {
        defer {
            if let ownerToken, activePositionFlushToken == ownerToken {
                activePositionFlushToken = nil
                tasks.clear(forKey: TaskKey.positionFlush)
            }
        }

        while let nextRequest = pendingPositionUpdate,
              isWorkerReady,
              workerSessionID == sessionID,
              (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) {
            if let ownerToken, activePositionFlushToken != ownerToken {
                break
            }
            pendingPositionUpdate = nil
            do {
                try await services.library.updatePosition(nextRequest)
                guard workerSessionID == sessionID else { break }
                if pendingPositionUpdate == nil {
                    failedPositionUpdate = nil
                    document.setPositionSaveError(nil)
                }
            } catch {
                guard workerSessionID == sessionID else { break }
                let readerError = ErrorNormalizer.normalize(error, operation: .position)
                if readerError != .cancelled {
                    if !allowWhenShutDown && !isShutDown && !isShutdownFlushActive {
                        if pendingPositionUpdate == nil {
                            failedPositionUpdate = nextRequest
                            document.setPositionSaveError(readerError)
                        }
                        handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                        recordError(readerError)
                    } else if case .workerTerminated = readerError {
                        isWorkerReady = false
                    }
                }
                if !isWorkerReady {
                    pendingPositionUpdate = nil
                    failedPositionUpdate = nil
                    break
                }
            }
            if !allowWhenShutDown && (isShutDown || isShutdownFlushActive) {
                break
            }
        }
    }

    private func flushPendingPositionOnly() async {
        let sessionID = workerSessionID
        while isWorkerReady,
              workerSessionID == sessionID,
              !isShutDown,
              !isShutdownFlushActive {
            if activePositionFlushToken != nil, let existing = tasks.task(forKey: TaskKey.positionFlush) {
                await existing.value
                continue
            }
            guard pendingPositionUpdate != nil else {
                break
            }
            startPositionFlushTaskIfNeeded()
            if let existing = tasks.task(forKey: TaskKey.positionFlush) {
                await existing.value
            } else {
                break
            }
        }
    }

    private func flushPendingPersistence(allowWhenShutDown: Bool) async {
        let sessionID = workerSessionID

        while true {
            guard isWorkerReady,
                  workerSessionID == sessionID,
                  (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) else {
                break
            }

            if activePreferencesFlushToken != nil, let prefsTask = tasks.task(forKey: TaskKey.preferencesFlush) {
                await prefsTask.value
                guard isWorkerReady,
                      workerSessionID == sessionID,
                      (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) else {
                    break
                }
            }
            if pendingPreferencesPatch != nil, activePreferencesFlushToken == nil {
                if allowWhenShutDown {
                    await runPreferencesFlushLoop(
                        allowWhenShutDown: true,
                        sessionID: sessionID,
                        ownerToken: nil
                    )
                } else {
                    startPreferencesFlushTaskIfNeeded()
                    if let prefsTask = tasks.task(forKey: TaskKey.preferencesFlush) {
                        await prefsTask.value
                    }
                }
                guard isWorkerReady,
                      workerSessionID == sessionID,
                      (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) else {
                    break
                }
            }

            if activePositionFlushToken != nil, let posTask = tasks.task(forKey: TaskKey.positionFlush) {
                await posTask.value
                guard isWorkerReady,
                      workerSessionID == sessionID,
                      (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) else {
                    break
                }
            }
            if pendingPositionUpdate != nil, activePositionFlushToken == nil {
                if allowWhenShutDown {
                    await runPositionFlushLoop(
                        allowWhenShutDown: true,
                        sessionID: sessionID,
                        ownerToken: nil
                    )
                } else {
                    startPositionFlushTaskIfNeeded()
                    if let posTask = tasks.task(forKey: TaskKey.positionFlush) {
                        await posTask.value
                    }
                }
                guard isWorkerReady,
                      workerSessionID == sessionID,
                      (allowWhenShutDown || (!isShutDown && !isShutdownFlushActive)) else {
                    break
                }
            }

            let done = pendingPreferencesPatch == nil
                && pendingPositionUpdate == nil
                && activePreferencesFlushToken == nil
                && activePositionFlushToken == nil
            if done {
                break
            }
        }
    }

    private func drainBookmarkQueue() async {
        let sessionID = workerSessionID
        while !pendingBookmarkMutations.isEmpty,
              !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID {
            if activeBookmarkQueueToken != nil, let existing = tasks.task(forKey: TaskKey.bookmarkQueue) {
                await existing.value
                continue
            }

            let generation = bookmarkGeneration
            bookmarkQueueTokenCounter &+= 1
            let token = bookmarkQueueTokenCounter
            activeBookmarkQueueToken = token

            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.activeBookmarkQueueToken == token {
                        self.activeBookmarkQueueToken = nil
                        self.library.setMutatingBookmarks(false)
                        self.tasks.clear(forKey: TaskKey.bookmarkQueue)
                    }
                }
                self.library.setMutatingBookmarks(true)
                while !self.pendingBookmarkMutations.isEmpty,
                      self.bookmarkGeneration == generation,
                      self.workerSessionID == sessionID,
                      self.activeBookmarkQueueToken == token,
                      !self.isShutDown,
                      self.isWorkerReady {
                    let mutation = self.pendingBookmarkMutations.removeFirst()
                    guard self.document.activeDocument?.id == mutation.documentID else {
                        continue
                    }
                    do {
                        let result: BookmarksResult
                        let wasAdd: Bool
                        switch mutation {
                        case let .add(request):
                            result = try await self.services.library.addBookmark(request)
                            wasAdd = true
                        case let .remove(request):
                            result = try await self.services.library.removeBookmark(request)
                            wasAdd = false
                        }
                        guard self.bookmarkGeneration == generation,
                              self.workerSessionID == sessionID,
                              let activeDoc = self.document.activeDocument,
                              activeDoc.id == mutation.documentID,
                              !self.isShutDown,
                              !Task.isCancelled else {
                            continue
                        }
                        self.document.updateBookmarks(result.bookmarks)
                        self.library.setBookmarks(result.bookmarks)
                        self.library.updateRecentBookmarks(path: activeDoc.path, bookmarks: result.bookmarks)
                        self.library.setError(nil)
                        if wasAdd {
                            self.statusMessage = "Passage bookmarked"
                        }
                    } catch {
                        guard self.bookmarkGeneration == generation,
                              self.workerSessionID == sessionID,
                              self.document.activeDocument?.id == mutation.documentID,
                              !self.isShutDown else {
                            continue
                        }
                        let readerError = ErrorNormalizer.normalize(
                            error,
                            operation: {
                                switch mutation {
                                case .add: .bookmark
                                case .remove: .removeBookmark
                                }
                            }()
                        )
                        if readerError == .cancelled { continue }
                        if case .documentChanged = readerError { continue }
                        self.library.setError(readerError)
                        self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                        self.recordError(readerError)
                    }
                }
            }
            tasks.set(task, forKey: TaskKey.bookmarkQueue)
            await task.value
        }
    }

    private func drainRecentRemovalQueue() async {
        let sessionID = workerSessionID
        while !pendingRecentRemovals.isEmpty,
              !isShutDown,
              isWorkerReady,
              workerSessionID == sessionID {
            if activeRecentQueueToken != nil, let existing = tasks.task(forKey: TaskKey.recentQueue) {
                await existing.value
                continue
            }

            recentQueueTokenCounter &+= 1
            let token = recentQueueTokenCounter
            activeRecentQueueToken = token

            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.activeRecentQueueToken == token {
                        self.activeRecentQueueToken = nil
                        self.library.setMutatingRecent(false)
                        self.tasks.clear(forKey: TaskKey.recentQueue)
                    }
                }
                self.library.setMutatingRecent(true)
                while !self.pendingRecentRemovals.isEmpty,
                      self.workerSessionID == sessionID,
                      self.activeRecentQueueToken == token,
                      !self.isShutDown,
                      self.isWorkerReady {
                    let path = self.pendingRecentRemovals.removeFirst()
                    let revisionAtStart = self.recentRevision
                    do {
                        let result = try await self.services.library.removeRecent(RemoveRecentRequest(path: path))
                        guard self.workerSessionID == sessionID, !self.isShutDown, !Task.isCancelled else { break }
                        if self.document.isOpening {
                            self.removedRecentPathsDuringOpen.insert(path)
                        }
                        if self.recentRevision == revisionAtStart {
                            self.library.setRecent(result.recent)
                        } else {
                            // A document open or init updated `recent` while this removal was in flight;
                            // reconcile by removing the deleted path without losing the newly opened entry.
                            self.library.removeRecentLocally(path: path)
                        }
                        self.recentRevision &+= 1
                        self.library.setError(nil)
                    } catch {
                        guard self.workerSessionID == sessionID, !self.isShutDown else { break }
                        let readerError = ErrorNormalizer.normalize(error, operation: .removeRecent)
                        if readerError == .cancelled { continue }
                        self.library.setError(readerError)
                        self.handleWorkerTerminationIfNeeded(readerError, sessionID: sessionID)
                        self.recordError(readerError)
                    }
                }
            }
            tasks.set(task, forKey: TaskKey.recentQueue)
            await task.value
        }
    }

    // MARK: - Private Error Handling

    private func recordError(_ error: ReaderError) {
        lastError = error
        statusMessage = error.localizedDescription
    }

    @discardableResult
    private func handleWorkerTerminationIfNeeded(_ error: ReaderError, sessionID: UInt64) -> Bool {
        guard case .workerTerminated = error else {
            return false
        }
        guard workerSessionID == sessionID else {
            return false
        }

        if document.queuedOpenPath == nil, let activePath = document.activeDocument?.path {
            recoverableDocumentPath = activePath
        }

        // Advance session & invalidate every operation domain bound to the terminated worker.
        workerSessionID &+= 1
        isWorkerReady = false
        bootstrapState = .failed(error)
        playbackEventGeneration &+= 1
        openGeneration &+= 1
        activeOpenLoopID = nil
        navigationGeneration &+= 1
        searchGeneration &+= 1
        renderGeneration &+= 1
        ocrGeneration &+= 1
        speechGeneration &+= 1
        catalogGeneration &+= 1
        modelConfigGeneration &+= 1
        exportGeneration &+= 1
        bookmarkGeneration &+= 1
        activePreferencesFlushToken = nil
        activePositionFlushToken = nil
        activeBookmarkQueueToken = nil
        activeRecentQueueToken = nil

        pendingOpenPath = nil
        pendingPreferencesPatch = nil
        pendingPositionUpdate = nil
        failedPositionUpdate = nil
        pendingBookmarkMutations.removeAll()
        pendingRecentRemovals.removeAll()
        autoOCRAttemptedSections.removeAll()
        deferredAutoOCRSectionIndex = nil

        isPlaybackArmed = false
        preparingPlaybackGeneration = nil
        pendingNavigation = nil
        playback.clearSelection()
        playback.setRequests(active: nil, prefetched: nil)
        playback.setState(.idle)

        // Invalidate the worker-bound active document so document capabilities stay disabled
        // until a fresh open succeeds on a recovered worker session.
        document.clearActiveDocument()
        library.setBookmarks([])
        library.setMutatingBookmarks(false)
        library.setMutatingRecent(false)
        search.clear(keepQuery: true)
        pdf.setIsPDFDocument(false)
        pdf.clearRenderedPage()
        ocr.resetForDocumentChange()
        speechSettings.invalidateCatalog()
        speechSettings.resetTransientState()
        if export.isExporting {
            export.failExport(error)
        }
        tasks.cancelAll()

        let previousStopTask = pendingTerminationPlaybackStopTask
        let playbackService = services.playback
        pendingTerminationPlaybackStopTask = Task {
            if let previousStopTask {
                await previousStopTask.value
            }
            await playbackService.stop()
        }
        return true
    }
}
