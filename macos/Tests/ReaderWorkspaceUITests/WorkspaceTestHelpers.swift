import AppKit
import ApplicationServices
import CoreGraphics
import CoreText
import Foundation
import os
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderText
import ReaderWorker
import ReaderWorkspaceUI
import SwiftUI
import Testing

// MARK: - Deterministic Synchronization Primitives

actor WorkspaceTestGate {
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

// MARK: - Temporary Isolated Workspace (Never Touches User Library)

struct TemporaryWorkspaceDirectory: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderWorkspaceUITests") throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.rootURL = dir
        self.libraryURL = dir.appendingPathComponent("library.json")
    }

    func fileURL(_ name: String) -> URL {
        rootURL.appendingPathComponent(name)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

// MARK: - Hosted Window & Accessibility Helpers

@MainActor
private final class OffscreenHostedTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
enum HostedWorkspaceHelpers {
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
        size: NSSize = NSSize(width: 980, height: 680)
    ) -> (window: NSWindow, hosting: NSHostingView<Content>) {
        ensureApplicationInitialized()
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = OffscreenHostedTestWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.0
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        spinMainRunLoop(cycles: 5)
        return (window, hosting)
    }

    static func tearDownHostedWindow(_ window: NSWindow) {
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
        timeout: TimeInterval = 5.0,
        until condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinMainRunLoop(cycles: 1, step: 0.01)
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(15))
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

    static func findTextViews(in view: NSView) -> [ReaderPlatformTextView] {
        var found: [ReaderPlatformTextView] = []
        if let tv = view as? ReaderPlatformTextView {
            found.append(tv)
        }
        for subview in view.subviews {
            found.append(contentsOf: findTextViews(in: subview))
        }
        return found
    }

    static func findScrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let sv = view as? NSScrollView {
            found.append(sv)
        }
        for subview in view.subviews {
            found.append(contentsOf: findScrollViews(in: subview))
        }
        return found
    }
}

// MARK: - Fixture Generators (PNG, Searchable PDF, Scanned PDF, Domain Documents)

enum WorkspaceTestFixtures {
    /// Generates valid deterministic PNG image bytes using CoreGraphics (thread-safe, Sendable).
    static func makePNGData(
        width: Int = 612,
        height: Int = 792,
        red: CGFloat = 0.96,
        green: CGFloat = 0.95,
        blue: CGFloat = 0.92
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
            throw ReaderError.malformedPayload(detail: "Failed to allocate test CGContext.")
        }
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1.0)
        context.fill(CGRect(x: 24, y: 24, width: max(10, width - 48), height: 24))
        guard let cgImage = context.makeImage() else {
            throw ReaderError.malformedPayload(detail: "Failed to create test CGImage.")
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
            throw ReaderError.malformedPayload(detail: "Failed to finalize PNG data.")
        }
        return mutableData as Data
    }

    /// Generates a real multi-page searchable PDF via CoreGraphics + CoreText.
    static func createSearchablePDF(
        at url: URL,
        pages: [String] = [
            "First sentence. Second sentence.",
            "A different page with more reading prose.",
        ]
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

    /// Generates a real image-only scanned PDF with no embedded text layer (for real local OCR testing).
    static func createScannedImagePDF(
        at url: URL,
        scannedText: String = "The scanner recovered this sentence."
    ) throws {
        let imageWidth = 1100
        let imageHeight = 280
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let bitmapContext = CGContext(
            data: nil,
            width: imageWidth,
            height: imageHeight,
            bitsPerComponent: 8,
            bytesPerRow: imageWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ReaderError.malformedPayload(detail: "Could not allocate scanned bitmap context.")
        }

        bitmapContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        bitmapContext.fill(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
        bitmapContext.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        bitmapContext.textMatrix = .identity

        let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]
        let attributed = NSAttributedString(string: scannedText, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        bitmapContext.textPosition = CGPoint(x: 36, y: 120)
        CTLineDraw(line, bitmapContext)

        guard let rasterImage = bitmapContext.makeImage() else {
            throw ReaderError.malformedPayload(detail: "Could not rasterize scanned text image.")
        }

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let pdfContext = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create scanned PDF at \(url.path)")
        }

        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        pdfContext.fill(mediaBox)
        pdfContext.draw(rasterImage, in: CGRect(x: 36, y: 560, width: 540, height: 137))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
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
        id: DocumentID = 1,
        path: String,
        title: String,
        format: DocumentFormat,
        sections: [DocumentSection],
        lastSection: Int = 0,
        lastChunk: Int = 0
    ) -> OpenedDocument {
        let entry = LibraryEntry(
            filePath: path,
            title: title,
            author: "Test Author",
            format: format,
            lastSectionIndex: lastSection,
            lastChunkIndex: lastChunk,
            totalSections: sections.count,
            lastOpenedISO: "2026-01-01T00:00:00Z",
            speechIndexVersion: format.expectedSpeechIndexVersion
        )
        let toc = sections.map { TOCEntry(title: $0.title, sectionIndex: $0.index, level: 0) }
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: "Test Author",
            format: format,
            sections: sections,
            toc: toc,
            entry: entry,
            recent: [entry]
        )
    }

    static func realWorkerConfiguration(libraryURL: URL) throws -> WorkerConfiguration {
        guard let backendDir = BackendLocator.discoverBackendDirectory() else {
            throw ReaderError.workerTerminated(detail: "Could not discover backend directory for integration tests.")
        }
        let pythonURL = backendDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw ReaderError.workerTerminated(detail: "Missing test venv python at \(pythonURL.path)")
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

// MARK: - Deterministic Backend & Audio Test Doubles (Zero Hardware Devices)

actor WorkspaceMockBackend: ReaderBackendServicing {
    private(set) var openRequests: [OpenDocumentRequest] = []
    private(set) var renderRequests: [RenderPageRequest] = []
    private(set) var ocrRequests: [OCRSectionRequest] = []
    private(set) var addBookmarkRequests: [AddBookmarkRequest] = []
    private(set) var chunkSelectionRequests: [ChunkSelectionRequest] = []
    private(set) var preferencesPatches: [PreferencesPatch] = []
    private(set) var positionRequests: [UpdatePositionRequest] = []

    var initResult: InitResult
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var renderHandler: (@Sendable (RenderPageRequest) async throws -> RenderPageResult)?
    var ocrHandler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?
    var chunkSelectionHandler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?
    var addBookmarkHandler: (@Sendable (AddBookmarkRequest) async throws -> BookmarksResult)?

    private var bookmarks: [BookmarkEntry] = []

    init(initResult: InitResult = InitResult(ocrEngines: [.macOSVision], weightsReady: true)) {
        self.initResult = initResult
    }

    func setOpenHandler(_ handler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?) {
        openHandler = handler
    }

    func setRenderHandler(_ handler: (@Sendable (RenderPageRequest) async throws -> RenderPageResult)?) {
        renderHandler = handler
    }

    func setOCRHandler(_ handler: (@Sendable (OCRSectionRequest) async throws -> OCRSectionResult)?) {
        ocrHandler = handler
    }

    func setChunkSelectionHandler(_ handler: (@Sendable (ChunkSelectionRequest) async throws -> ChunkSelectionResult)?) {
        chunkSelectionHandler = handler
    }

    func start() async throws {}
    func initialize() async throws -> InitResult { initResult }
    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        openRequests.append(request)
        if let openHandler {
            return try await openHandler(request)
        }
        let format = DocumentFormat.inferred(fromFilePath: request.path)
        return WorkspaceTestFixtures.makeDocument(
            id: request.document,
            path: request.path,
            title: URL(fileURLWithPath: request.path).deletingPathExtension().lastPathComponent,
            format: format,
            sections: [
                WorkspaceTestFixtures.makeSection(
                    index: 0,
                    title: format == .pdf ? "Page 1" : "Chapter 1",
                    texts: ["First sentence.", "Second sentence."],
                    pageNumber: format == .pdf ? 1 : nil
                ),
            ]
        )
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        renderRequests.append(request)
        if let renderHandler {
            return try await renderHandler(request)
        }
        let width = Int((612.0 * request.scale).rounded())
        let height = Int((792.0 * request.scale).rounded())
        let data = try WorkspaceTestFixtures.makePNGData(width: width, height: height)
        return RenderPageResult(imageData: data)
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        ocrRequests.append(request)
        if let ocrHandler {
            return try await ocrHandler(request)
        }
        let recognized = WorkspaceTestFixtures.makeSection(
            index: request.section,
            title: "Page \(request.section + 1)",
            texts: ["Recognized OCR sentence."],
            pageNumber: request.section + 1,
            needsOCR: false,
            ocrApplied: true,
            isOCRChunks: true
        )
        return OCRSectionResult(section: recognized)
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        chunkSelectionRequests.append(request)
        if let chunkSelectionHandler {
            return try await chunkSelectionHandler(request)
        }
        return ChunkSelectionResult(texts: [request.text])
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        preferencesPatches.append(patch)
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        positionRequests.append(request)
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        addBookmarkRequests.append(request)
        if let addBookmarkHandler {
            return try await addBookmarkHandler(request)
        }
        let entry = BookmarkEntry(sectionIndex: request.section, chunkIndex: request.chunk, label: request.label)
        bookmarks.removeAll { $0.position == entry.position }
        bookmarks.append(entry)
        return BookmarksResult(bookmarks: bookmarks)
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        bookmarks.removeAll { $0.position == request.position }
        return BookmarksResult(bookmarks: bookmarks)
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: Data())
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        try ConfigureSpeechResult(
            preferences: SpeechPreferencesUpdate(speechBackend: "", speechModel: nil),
            weightsReady: true
        )
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        ExportAudioResult(path: request.path)
    }
}

actor WorkspaceMockPlayback: AudioPlaybackServicing {
    private(set) var playedRequests: [SynthesizeSpeechRequest] = []
    private(set) var prefetchedRequests: [SynthesizeSpeechRequest] = []
    private(set) var stopCount: Int = 0
    private(set) var state: PlaybackState = .idle
    var supportsLiveRate: Bool { true }

    private var continuations: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]

    func events() async -> AsyncStream<PlaybackEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        playedRequests.append(request)
        state = .playing
        for continuation in continuations.values {
            continuation.yield(.stateChanged(.playing))
        }
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {
        prefetchedRequests.append(request)
    }

    func togglePlayPause() async {
        state = state == .playing ? .paused : .playing
        for continuation in continuations.values {
            continuation.yield(.stateChanged(state))
        }
    }

    func stop() async {
        stopCount += 1
        state = .idle
    }

    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}
}

/// Headless in-memory `AudioPlaybackOutput` allowing tests to exercise real `AudioPlaybackService`
/// without ever opening macOS audio hardware devices.
final class HeadlessMockAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    private struct State {
        var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?
        var scheduledCount: Int = 0
        var rate: Double = 1.0
        var volume: Double = 1.0
    }

    var supportsLiveRate: Bool { true }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        lock.withLock { $0.eventHandler = handler }
    }

    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        lock.withLock { state in
            state.scheduledCount += 1
            state.rate = rate
            state.volume = volume
        }
    }

    func pause() {}
    func resume() throws {}
    func stop() {}

    func setRate(_ rate: Double) {
        lock.withLock { $0.rate = rate }
    }

    func setVolume(_ volume: Double) {
        lock.withLock { $0.volume = volume }
    }
}
