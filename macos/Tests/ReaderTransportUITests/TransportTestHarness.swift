import AppKit
import ApplicationServices
import Foundation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderTransportUI
import SwiftUI
import Testing

/// Single serialized root suite preventing cross-suite interleaving of shared `NSApplication`,
/// `NSEvent` local monitors, and controller lifecycle diagnostics.
@Suite("ReaderTransportUI", .serialized)
enum ReaderTransportUITestSuites {}

// MARK: - Deterministic Async Gate

actor TransportTestGate {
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

// MARK: - Document & Section Fixtures

enum TransportTestFixtures {
    static func makeSection(
        index: Int,
        title: String,
        texts: [String],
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
            paragraphs: paragraphs,
            chunks: chunks,
            needsOCR: needsOCR,
            ocrApplied: ocrApplied
        )
    }

    static func makeDocument(
        id: DocumentID,
        path: String = "/tmp/test-book.epub",
        title: String = "Test Book",
        author: String = "Ada Lovelace",
        format: DocumentFormat = .epub,
        sections: [DocumentSection],
        lastSection: Int = 0,
        lastChunk: Int = 0
    ) -> OpenedDocument {
        let entry = LibraryEntry(
            filePath: path,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: lastSection,
            lastChunkIndex: lastChunk,
            totalSections: sections.count,
            voice: ReaderPreferences.defaultVoice,
            speed: 1.0,
            lastOpenedISO: "2026-01-01T12:00:00Z",
            bookmarks: [],
            speechIndexVersion: format.expectedSpeechIndexVersion
        )
        let toc = sections.map { TOCEntry(title: $0.title, sectionIndex: $0.index, level: 0) }
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: author,
            format: format,
            sections: sections,
            toc: toc,
            entry: entry,
            recent: [entry]
        )
    }
}

// MARK: - Deterministic Backend & Audio Test Doubles

actor TransportMockBackend: ReaderBackendServicing {
    private(set) var preferencePatches: [PreferencesPatch] = []
    private(set) var addBookmarkRequests: [AddBookmarkRequest] = []
    private(set) var ocrRequests: [OCRSectionRequest] = []
    private(set) var chunkSelectionRequests: [ChunkSelectionRequest] = []
    private(set) var openRequests: [OpenDocumentRequest] = []
    private(set) var exportRequests: [ExportAudioRequest] = []

    var initialPreferences: ReaderPreferences
    var ocrEngines: [OCREngine]
    var weightsReady: Bool
    var selectedModelCached: Bool

    var initHandler: (@Sendable () async throws -> InitResult)?
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var chunkSelectionHandler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?
    var ocrHandler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?
    var configureSpeechHandler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?
    var exportHandler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?
    var updatePreferencesHandler: (@Sendable (PreferencesPatch) async throws -> Void)?
    var addBookmarkHandler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?

    private var bookmarksByDocument: [DocumentID: [BookmarkEntry]] = [:]

    init(
        initialPreferences: ReaderPreferences = .default,
        ocrEngines: [OCREngine] = [.macOSVision],
        weightsReady: Bool = true,
        selectedModelCached: Bool = true
    ) {
        self.initialPreferences = initialPreferences
        self.ocrEngines = ocrEngines
        self.weightsReady = weightsReady
        self.selectedModelCached = selectedModelCached
    }

    func setInitHandler(_ handler: (@Sendable () async throws -> InitResult)?) {
        initHandler = handler
    }

    func setOpenHandler(_ handler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?) {
        openHandler = handler
    }

    func setChunkSelectionHandler(_ handler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?) {
        chunkSelectionHandler = handler
    }

    func setOCRHandler(_ handler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?) {
        ocrHandler = handler
    }

    func setConfigureSpeechHandler(
        _ handler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?
    ) {
        configureSpeechHandler = handler
    }

    func setExportHandler(
        _ handler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?
    ) {
        exportHandler = handler
    }

    func setUpdatePreferencesHandler(_ handler: (@Sendable (PreferencesPatch) async throws -> Void)?) {
        updatePreferencesHandler = handler
    }

    func setAddBookmarkHandler(_ handler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?) {
        addBookmarkHandler = handler
    }

    func clearPreferencePatches() {
        preferencePatches.removeAll()
    }

    func start() async throws {}

    func initialize() async throws -> InitResult {
        if let initHandler {
            return try await initHandler()
        }
        return InitResult(
            preferences: initialPreferences,
            recent: [],
            ocrEngines: ocrEngines,
            weightsReady: weightsReady,
            selectedModelCached: selectedModelCached
        )
    }

    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        openRequests.append(request)
        if let openHandler {
            let opened = try await openHandler(request)
            bookmarksByDocument[opened.id] = opened.entry.bookmarks
            return opened
        }
        return TransportTestFixtures.makeDocument(
            id: request.document,
            path: request.path,
            sections: [
                TransportTestFixtures.makeSection(
                    index: 0,
                    title: "Chapter 1",
                    texts: ["First sentence.", "Second sentence."]
                ),
            ]
        )
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        ocrRequests.append(request)
        if let ocrHandler {
            return try await ocrHandler(request)
        }
        return OCRSectionResult(
            section: TransportTestFixtures.makeSection(
                index: request.section,
                title: "Page \(request.section + 1)",
                texts: ["Recognized sentence from OCR."],
                needsOCR: false,
                ocrApplied: true,
                isOCRChunks: true
            )
        )
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        chunkSelectionRequests.append(request)
        if let chunkSelectionHandler {
            return try await chunkSelectionHandler(request)
        }
        let sentences = request.text
            .split(separator: ".")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "\($0)." }
        return ChunkSelectionResult(texts: sentences.isEmpty ? [request.text] : sentences)
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        preferencePatches.append(patch)
        if let updatePreferencesHandler {
            try await updatePreferencesHandler(patch)
        }
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {}

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        addBookmarkRequests.append(request)
        if let addBookmarkHandler {
            return try await addBookmarkHandler(request)
        }
        var current = bookmarksByDocument[request.document] ?? []
        let entry = BookmarkEntry(
            sectionIndex: request.section,
            chunkIndex: request.chunk,
            label: request.label,
            createdISO: "2026-01-01T12:00:00Z"
        )
        current.removeAll { $0.position == entry.position }
        current.append(entry)
        bookmarksByDocument[request.document] = current
        return BookmarksResult(bookmarks: current)
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        var current = bookmarksByDocument[request.document] ?? []
        current.removeAll { $0.position == request.position }
        bookmarksByDocument[request.document] = current
        return BookmarksResult(bookmarks: current)
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: Data([0x52, 0x49, 0x46, 0x46]))
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        if let configureSpeechHandler {
            return try await configureSpeechHandler(request, onProgress)
        }
        return ConfigureSpeechResult(
            preferences: try SpeechPreferencesUpdate(speechBackend: "", speechModel: nil),
            weightsReady: true
        )
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        exportRequests.append(request)
        if let exportHandler {
            return try await exportHandler(request, onProgress)
        }
        return ExportAudioResult(path: request.path)
    }
}

actor TransportMockPlayback: AudioPlaybackServicing {
    private let liveRateSupported: Bool
    private var playBehaviorState: PlaybackState = .playing
    private(set) var currentState: PlaybackState = .idle
    private(set) var playedRequests: [SynthesizeSpeechRequest] = []
    private(set) var volumeUpdates: [Double] = []
    private(set) var rateUpdates: [Double] = []
    private(set) var toggleCount: Int = 0
    private(set) var stopCount: Int = 0
    private(set) var clearCacheCount: Int = 0

    private var eventContinuation: AsyncStream<PlaybackEvent>.Continuation?
    var setVolumeHandler: (@Sendable (Double) async -> Void)?

    init(supportsLiveRate: Bool = true) {
        self.liveRateSupported = supportsLiveRate
    }

    func setVolumeHandler(_ handler: (@Sendable (Double) async -> Void)?) {
        setVolumeHandler = handler
    }

    var supportsLiveRate: Bool { liveRateSupported }
    var state: PlaybackState { currentState }

    func setPlayBehaviorState(_ state: PlaybackState) {
        playBehaviorState = state
    }

    func clearAudioLogs() {
        volumeUpdates.removeAll()
        rateUpdates.removeAll()
    }

    func events() async -> AsyncStream<PlaybackEvent> {
        AsyncStream { continuation in
            self.eventContinuation = continuation
        }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        playedRequests.append(request)
        currentState = playBehaviorState
        eventContinuation?.yield(.stateChanged(playBehaviorState))
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {}

    func togglePlayPause() async {
        toggleCount += 1
        switch currentState {
        case .playing, .buffering:
            currentState = .paused
            eventContinuation?.yield(.stateChanged(.paused))
        case .paused:
            currentState = .playing
            eventContinuation?.yield(.stateChanged(.playing))
        case .idle:
            break
        }
    }

    func stop() async {
        stopCount += 1
        currentState = .idle
        eventContinuation?.yield(.stateChanged(.idle))
    }

    func setVolume(_ volume: Double) async {
        volumeUpdates.append(volume)
        if let setVolumeHandler {
            await setVolumeHandler(volume)
        }
    }

    func setRate(_ rate: Double) async {
        rateUpdates.append(rate)
    }

    func clearCache() async {
        clearCacheCount += 1
    }

    func emitState(_ state: PlaybackState) {
        currentState = state
        eventContinuation?.yield(.stateChanged(state))
    }
}

// MARK: - Session Factory

@MainActor
struct TransportTestFixture {
    let backend: TransportMockBackend
    let playback: TransportMockPlayback
    let appModel: AppModel

    init(
        initialPreferences: ReaderPreferences = .default,
        ocrEngines: [OCREngine] = [.macOSVision],
        weightsReady: Bool = true,
        selectedModelCached: Bool = true,
        supportsLiveRate: Bool = true
    ) {
        self.backend = TransportMockBackend(
            initialPreferences: initialPreferences,
            ocrEngines: ocrEngines,
            weightsReady: weightsReady,
            selectedModelCached: selectedModelCached
        )
        self.playback = TransportMockPlayback(supportsLiveRate: supportsLiveRate)
        self.appModel = AppModel(
            services: ReaderServices(backend: backend, playback: playback)
        )
    }

    func bootstrapAndOpen(
        sections: [DocumentSection],
        path: String = "/tmp/fixture.epub",
        title: String = "Fixture Book",
        format: DocumentFormat = .epub,
        lastSection: Int = 0,
        lastChunk: Int = 0
    ) async {
        await backend.setOpenHandler { request in
            TransportTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: title,
                format: format,
                sections: sections,
                lastSection: lastSection,
                lastChunk: lastChunk
            )
        }
        await appModel.bootstrap()
        await appModel.openDocument(path: path)
    }
}

// MARK: - Offscreen Hosted NSWindow Helpers (alphaValue = 0, explicit teardown)

@MainActor
enum OffscreenHostedWindow {
    private static var didInitializeApp = false

    static func ensureApplicationInitialized() {
        guard !didInitializeApp else { return }
        didInitializeApp = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    static func makeWindow<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 960, height: 420)
    ) -> (window: NSWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let offscreenOrigin = NSPoint(x: -10_000, y: -10_000)
        let window = NSWindow(
            contentRect: NSRect(origin: offscreenOrigin, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.0
        window.contentView = hosting
        window.setFrameOrigin(offscreenOrigin)
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        spinMainRunLoop(cycles: 4)
        return (window, hosting)
    }

    static func close(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        spinMainRunLoop(cycles: 2)
    }

    static func spinMainRunLoop(cycles: Int = 2, step: TimeInterval = 0.01) {
        for _ in 0..<max(1, cycles) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(step))
        }
    }

    static func pumpMainRunLoop(
        timeout: TimeInterval = 2.0,
        until condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinMainRunLoop(cycles: 1, step: 0.01)
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        spinMainRunLoop(cycles: 1, step: 0.01)
        return condition()
    }

    static func allAccessibilityElements(in root: AnyObject) -> [AnyObject] {
        var visited: Set<ObjectIdentifier> = []
        var result: [AnyObject] = []

        func walk(_ node: AnyObject) {
            let oid = ObjectIdentifier(node)
            guard visited.insert(oid).inserted else { return }
            result.append(node)

            if let children = node.accessibilityChildren?() ?? nil {
                for child in children {
                    walk(child as AnyObject)
                }
            }
            if let view = node as? NSView {
                for subview in view.subviews {
                    walk(subview)
                }
            }
        }

        walk(root)
        return result
    }

    static func findElement(in root: AnyObject, identifier: String) -> AnyObject? {
        allAccessibilityElements(in: root).first { node in
            guard let id = node.accessibilityIdentifier?(), !id.isEmpty else {
                return false
            }
            return id == identifier
        }
    }

    static func isAccessibilityEnabled(_ node: AnyObject) -> Bool {
        node.isAccessibilityEnabled?() ?? true
    }

    @discardableResult
    static func performAccessibilityPress(on node: AnyObject) -> Bool {
        guard let pressed = node.accessibilityPerformPress?() else {
            return false
        }
        spinMainRunLoop(cycles: 3)
        return pressed
    }

    static func makeKeyDownEvent(
        window: NSWindow,
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifierFlags: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false,
        keyCode: UInt16
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
            isARepeat: isRepeat,
            keyCode: keyCode
        )
    }
}
