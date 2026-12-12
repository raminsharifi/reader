import AppKit
import ApplicationServices
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import os
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderNavigationUI
import ReaderSidebarUI
import ReaderState
import ReaderWorker
import SwiftUI
import Testing

/// Parent serialized suite ensuring all `@MainActor`, `RunLoop.main`-pumping, and hosted
/// `NSWindow` tests in `ReaderSidebarUITests` execute without cross-suite window/runloop contention.
@Suite("ReaderSidebarUI", .serialized)
@MainActor
enum ReaderSidebarUITestSuites {}

// MARK: - Deterministic Synchronization Primitives

actor SidebarTestGate {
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

// MARK: - Isolated Temporary Directory (Never Touches User Library)

struct TemporarySidebarWorkspace: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderSidebarUITests") throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let resolvedDir: URL
        if let cPath = realpath(dir.path, nil) {
            defer { free(cPath) }
            resolvedDir = URL(fileURLWithPath: String(cString: cPath), isDirectory: true)
        } else {
            resolvedDir = dir.standardizedFileURL
        }
        self.rootURL = resolvedDir
        self.libraryURL = resolvedDir.appendingPathComponent("library.json")
    }

    func fileURL(_ name: String) -> URL {
        rootURL.appendingPathComponent(name)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

// MARK: - Fixture Generators

enum SidebarTestFixtures {
    static func makePNGData(
        width: Int = 64,
        height: Int = 96,
        red: CGFloat = 0.16,
        green: CGFloat = 0.45,
        blue: CGFloat = 0.38
    ) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ReaderError.malformedPayload(detail: "Failed to allocate PNG test CGContext.")
        }
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = context.makeImage() else {
            throw ReaderError.malformedPayload(detail: "Failed to create PNG test CGImage.")
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw ReaderError.malformedPayload(detail: "Failed to create PNG destination.")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ReaderError.malformedPayload(detail: "Failed to finalize PNG test image.")
        }
        return mutableData as Data
    }

    static func createSearchablePDF(
        at url: URL,
        pages: [String]
    ) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create PDF at \(url.path)")
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for text in pages {
            context.beginPDFPage(nil)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(mediaBox)
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.textMatrix = .identity

            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func makeEntry(
        path: String,
        title: String,
        author: String = "Ada Lovelace",
        format: DocumentFormat = .epub,
        section: Int = 0,
        chunk: Int = 0,
        totalSections: Int = 3,
        lastOpenedISO: String = "2026-01-01T12:00:00Z",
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
        path: String,
        title: String,
        author: String = "Ada Lovelace",
        publisher: String = "Phonon Press",
        format: DocumentFormat = .epub,
        coverImageData: Data? = nil,
        sections: [DocumentSection],
        toc: [TOCEntry]? = nil,
        lastSection: Int = 0,
        lastChunk: Int = 0,
        bookmarks: [BookmarkEntry] = [],
        recent: [LibraryEntry]? = nil
    ) -> OpenedDocument {
        let entry = makeEntry(
            path: path,
            title: title,
            author: author,
            format: format,
            section: lastSection,
            chunk: lastChunk,
            totalSections: sections.count,
            bookmarks: bookmarks
        )
        let resolvedTOC = toc ?? sections.map { TOCEntry(title: $0.title, sectionIndex: $0.index, level: 0) }
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: author,
            publisher: publisher,
            format: format,
            coverImageData: coverImageData,
            sections: sections,
            toc: resolvedTOC,
            entry: entry,
            recent: recent ?? [entry]
        )
    }

    static func realWorkerConfiguration(libraryURL: URL) throws -> WorkerConfiguration {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ReaderSidebarUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        let candidateBackend = repoRoot.appendingPathComponent("backend", isDirectory: true)
        let backendDir: URL
        if FileManager.default.fileExists(atPath: candidateBackend.path) {
            backendDir = candidateBackend
        } else if let discovered = BackendLocator.discoverBackendDirectory() {
            backendDir = discovered
        } else {
            throw ReaderError.workerTerminated(detail: "Could not locate backend directory for integration tests.")
        }
        let pythonURL = backendDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw ReaderError.workerTerminated(detail: "Missing backend test venv python at \(pythonURL.path)")
        }
        return WorkerConfiguration(
            backendDirectory: backendDir,
            pythonExecutable: pythonURL,
            libraryPath: libraryURL,
            gracefulShutdownTimeout: .milliseconds(500),
            terminateEscalationTimeout: .milliseconds(500)
        )
    }
}

// MARK: - Hosted Window & Accessibility Helpers

private final class OffscreenTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
enum HostedSidebarHelpers {
    private static var didInitializeApplication = false

    static func ensureApplicationInitialized() {
        guard !didInitializeApplication else { return }
        didInitializeApplication = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    static func makeHostedWindow<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 960, height: 700)
    ) -> (window: NSWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let offscreenOrigin = NSPoint(x: -10_000, y: -10_000)
        let window = OffscreenTestWindow(
            contentRect: NSRect(origin: offscreenOrigin, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.setFrameOrigin(offscreenOrigin)
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        spinMainRunLoop(cycles: 5)
        return (window, hosting)
    }

    static func closeWindow(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        spinMainRunLoop(cycles: 1)
    }

    static func focusAccessibilityElement(_ node: AnyObject, in window: NSWindow) {
        window.makeKey()
        node.setAccessibilityFocused?(true)
        spinMainRunLoop(cycles: 2)
    }

    static func sendKeyDown(
        to window: NSWindow,
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags = []
    ) {
        window.makeKey()
        guard let keyDown = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return
        }
        window.sendEvent(keyDown)
        if let keyUp = NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) {
            window.sendEvent(keyUp)
        }
        spinMainRunLoop(cycles: 3)
    }

    static func spinMainRunLoop(cycles: Int = 2, step: TimeInterval = 0.01) {
        for _ in 0..<max(1, cycles) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(step))
        }
    }

    static func pumpMainRunLoop(
        timeout: TimeInterval = 3.0,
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

    static func accessibilityIdentifier(of node: AnyObject) -> String? {
        if let id = node.accessibilityIdentifier?(), !id.isEmpty {
            return id
        }
        return nil
    }

    static func accessibilityLabel(of node: AnyObject) -> String? {
        if let label = node.accessibilityLabel?() ?? nil, !label.isEmpty {
            return label
        }
        if let title = node.accessibilityTitle?() ?? nil, !title.isEmpty {
            return title
        }
        let valueSelector = #selector(NSAccessibilityProtocol.accessibilityValue)
        if let obj = node as? NSObject,
           obj.responds(to: valueSelector),
           let value = obj.perform(valueSelector)?.takeUnretainedValue() as? String,
           !value.isEmpty {
            return value
        }
        return nil
    }

    static func isAccessibilityEnabled(_ node: AnyObject) -> Bool {
        if let enabled = node.isAccessibilityEnabled?() {
            return enabled
        }
        return true
    }

    static func isAccessibilitySelected(_ node: AnyObject) -> Bool {
        if let selected = node.isAccessibilitySelected?() {
            return selected
        }
        return false
    }

    @discardableResult
    static func performAccessibilityPress(on node: AnyObject) -> Bool {
        if let pressed = node.accessibilityPerformPress?() {
            spinMainRunLoop(cycles: 3)
            return pressed
        }
        return false
    }

    static func findElement(in root: AnyObject, identifier: String) -> AnyObject? {
        allAccessibilityElements(in: root).first {
            accessibilityIdentifier(of: $0) == identifier
        }
    }

    static func findAllTexts(in root: AnyObject) -> [String] {
        allAccessibilityElements(in: root).compactMap { accessibilityLabel(of: $0) }
    }
}

// MARK: - Deterministic Backend & Audio Test Doubles

actor SidebarMockBackend: ReaderBackendServicing {
    private(set) var startCount: Int = 0
    private(set) var initCount: Int = 0
    private(set) var stopCount: Int = 0
    private(set) var openRequests: [OpenDocumentRequest] = []
    private(set) var removeRecentRequests: [RemoveRecentRequest] = []
    private(set) var searchRequests: [SearchDocumentRequest] = []
    private(set) var addBookmarkRequests: [AddBookmarkRequest] = []
    private(set) var removeBookmarkRequests: [RemoveBookmarkRequest] = []
    private(set) var chunkSelectionRequests: [ChunkSelectionRequest] = []
    private(set) var positionRequests: [UpdatePositionRequest] = []

    var initHandler: (@Sendable () async throws -> InitResult)?
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var removeRecentHandler: (@Sendable (RemoveRecentRequest) async throws -> RecentDocumentsResult)?
    var searchHandler: (@Sendable (SearchDocumentRequest) async throws -> SearchDocumentResult)?
    var addBookmarkHandler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?
    var removeBookmarkHandler: (@Sendable (RemoveBookmarkRequest) async throws -> BookmarksResult)?
    var chunkSelectionHandler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?
    var ocrHandler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?

    private var recentEntries: [LibraryEntry]
    private var bookmarksByDocument: [DocumentID: [BookmarkEntry]] = [:]

    init(recent: [LibraryEntry] = []) {
        self.recentEntries = recent
    }

    func setRecent(_ entries: [LibraryEntry]) {
        self.recentEntries = entries
    }

    func setInitHandler(_ handler: (@Sendable () async throws -> InitResult)?) {
        self.initHandler = handler
    }

    func setOpenHandler(_ handler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?) {
        self.openHandler = handler
    }

    func setRemoveRecentHandler(_ handler: (@Sendable (RemoveRecentRequest) async throws -> RecentDocumentsResult)?) {
        self.removeRecentHandler = handler
    }

    func setSearchHandler(_ handler: (@Sendable (SearchDocumentRequest) async throws -> SearchDocumentResult)?) {
        self.searchHandler = handler
    }

    func setAddBookmarkHandler(_ handler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?) {
        self.addBookmarkHandler = handler
    }

    func setRemoveBookmarkHandler(_ handler: (@Sendable (RemoveBookmarkRequest) async throws -> BookmarksResult)?) {
        self.removeBookmarkHandler = handler
    }

    func setChunkSelectionHandler(_ handler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?) {
        self.chunkSelectionHandler = handler
    }

    func setOCRHandler(_ handler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?) {
        self.ocrHandler = handler
    }

    func start() async throws {
        startCount += 1
    }

    func initialize() async throws -> InitResult {
        initCount += 1
        if let initHandler {
            return try await initHandler()
        }
        return InitResult(
            preferences: .default,
            recent: recentEntries,
            ocrEngines: [.macOSVision],
            weightsReady: true,
            selectedModelCached: true
        )
    }

    func stop() async {
        stopCount += 1
    }

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        openRequests.append(request)
        if let openHandler {
            let opened = try await openHandler(request)
            bookmarksByDocument[opened.id] = opened.entry.bookmarks
            if !opened.recent.isEmpty {
                recentEntries = opened.recent
            }
            return opened
        }
        throw ReaderError.workerFailure(operation: .open, message: "No openHandler configured for \(request.path)")
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        searchRequests.append(request)
        if let searchHandler {
            return try await searchHandler(request)
        }
        return SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data())
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        if let ocrHandler {
            return try await ocrHandler(request)
        }
        throw ReaderError.ocrUnavailable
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

    func updatePreferences(_ patch: PreferencesPatch) async throws {}

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        positionRequests.append(request)
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        removeRecentRequests.append(request)
        if let removeRecentHandler {
            let result = try await removeRecentHandler(request)
            recentEntries = result.recent
            return result
        }
        recentEntries.removeAll { $0.filePath == request.path }
        return RecentDocumentsResult(recent: recentEntries)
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
        removeBookmarkRequests.append(request)
        if let removeBookmarkHandler {
            return try await removeBookmarkHandler(request)
        }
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
        ConfigureSpeechResult(preferences: try SpeechPreferencesUpdate(speechBackend: "", speechModel: nil), weightsReady: true)
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        ExportAudioResult(path: request.path)
    }
}

actor SidebarMockPlayback: AudioPlaybackServicing {
    private(set) var currentState: PlaybackState = .idle
    private(set) var playedRequests: [SynthesizeSpeechRequest] = []
    private(set) var prefetchedRequests: [SynthesizeSpeechRequest] = []
    private(set) var stopCount: Int = 0

    private var eventContinuation: AsyncStream<PlaybackEvent>.Continuation?

    var supportsLiveRate: Bool { true }
    var state: PlaybackState { currentState }

    func events() async -> AsyncStream<PlaybackEvent> {
        AsyncStream { continuation in
            self.eventContinuation = continuation
        }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        playedRequests.append(request)
        currentState = .playing
        eventContinuation?.yield(.stateChanged(.playing))
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {
        prefetchedRequests.append(request)
    }

    func togglePlayPause() async {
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

    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}

    func emitFinished() {
        eventContinuation?.yield(.finished)
    }
}

/// Deterministic zero-hardware audio output for real `ReaderWorker` + `AudioPlaybackService` integration tests.
final class HeadlessSidebarAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?
    private var playedCount = 0

    var supportsLiveRate: Bool { true }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        lock.lock()
        eventHandler = handler
        lock.unlock()
    }

    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        lock.lock()
        playedCount += 1
        lock.unlock()
    }

    func pause() {}

    func resume() throws {}

    func stop() {}

    func setRate(_ rate: Double) {}

    func setVolume(_ volume: Double) {}

    var totalPlayedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return playedCount
    }
}
