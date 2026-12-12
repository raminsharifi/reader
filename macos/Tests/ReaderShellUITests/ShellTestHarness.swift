import AppKit
import ApplicationServices
import CoreGraphics
import CoreText
import Foundation
import os
import ReaderAppSupport
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderShellUI
import ReaderSpeechUI
import ReaderState
import ReaderText
import ReaderWorker
import SwiftUI
import Testing

/// Single serialized root suite for all end-to-end `ReaderShellUI` tests so offscreen AppKit
/// windows, accessibility queries, and worker subprocesses never contend.
@Suite("ReaderShellUI", .serialized)
enum ReaderShellUITestSuites {}

// MARK: - Temporary Isolated Workspace (Never Touches ~/.document_reader/library.json)

struct ShellTemporaryWorkspace: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderShellUITests") throws {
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

// MARK: - Deterministic Polling Helper

@MainActor
func shellWaitUntil(
    timeout: TimeInterval = 8.0,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        ShellHostedWindow.spinMainRunLoop(cycles: 1, step: 0.01)
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(15))
    }
    ShellHostedWindow.spinMainRunLoop(cycles: 2, step: 0.01)
    return condition()
}

// MARK: - Offscreen Zero-Alpha AppKit Host Window (With Synthetic Event Queue)

@MainActor
final class ShellTestEventWindow: NSWindow {
    var queuedEvents: [NSEvent] = []
    var lastDequeuedEvent: NSEvent?

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func nextEvent(
        matching mask: NSEvent.EventTypeMask,
        until expiration: Date?,
        inMode mode: RunLoop.Mode,
        dequeue deqFlag: Bool
    ) -> NSEvent? {
        if let index = queuedEvents.firstIndex(where: { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }) {
            let event = deqFlag ? queuedEvents.remove(at: index) : queuedEvents[index]
            lastDequeuedEvent = event
            return event
        }
        return nil
    }
}

@MainActor
final class ShellHostedWindow {
    private static var didInitializeApplication = false

    let window: ShellTestEventWindow
    let hostingView: NSHostingView<AnyView>

    private static func ensureApplicationInitialized() {
        guard !didInitializeApplication else { return }
        didInitializeApplication = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    init<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 1240, height: 780)
    ) {
        Self.ensureApplicationInitialized()
        let hostingView = NSHostingView(rootView: AnyView(rootView))
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = ShellTestEventWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.0
        window.contentView = hostingView
        window.orderBack(nil)

        self.window = window
        self.hostingView = hostingView
        layoutAndSettle(passes: 5)
    }

    func close() {
        for sheet in window.sheets {
            window.endSheet(sheet)
            sheet.orderOut(nil)
            sheet.close()
        }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        Self.spinMainRunLoop(cycles: 2)
    }

    func layoutAndSettle(passes: Int = 3) {
        for _ in 0..<max(1, passes) {
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            window.displayIfNeeded()
            Self.spinMainRunLoop(cycles: 1, step: 0.015)
        }
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
    }

    static func spinMainRunLoop(cycles: Int = 2, step: TimeInterval = 0.01) {
        for _ in 0..<max(1, cycles) {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(step))
        }
    }

    func findSubviews<T: NSView>(ofType type: T.Type) -> [T] {
        var found: [T] = []
        collectSubviews(in: hostingView, ofType: type, into: &found)
        return found
    }

    private func collectSubviews<T: NSView>(in view: NSView, ofType type: T.Type, into result: inout [T]) {
        if let typed = view as? T {
            result.append(typed)
        }
        for child in view.subviews {
            collectSubviews(in: child, ofType: type, into: &result)
        }
    }

    func resize(to size: NSSize, passes: Int = 4) {
        let frame = window.frameRect(forContentRect: NSRect(origin: window.frame.origin, size: size))
        window.setFrame(frame, display: true)
        hostingView.frame = NSRect(origin: .zero, size: size)
        layoutAndSettle(passes: passes)
    }

    var attachedSheetWindow: NSWindow? {
        window.attachedSheet ?? window.sheets.first
    }

    func layoutAttachedSheet(passes: Int = 3) {
        guard let sheet = attachedSheetWindow else { return }
        if sheet.alphaValue > 0 {
            sheet.alphaValue = 0.0
        }
        for _ in 0..<max(1, passes) {
            sheet.contentView?.needsLayout = true
            sheet.contentView?.layoutSubtreeIfNeeded()
            sheet.displayIfNeeded()
            Self.spinMainRunLoop(cycles: 1, step: 0.015)
        }
        sheet.contentView?.layoutSubtreeIfNeeded()
    }

    func accessibilityElements(in targetWindow: NSWindow) -> [AnyObject] {
        guard let rootView = targetWindow.contentView else { return [] }
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []
        collectAccessibilityElements(from: rootView, visited: &visited, into: &elements)
        return elements
    }

    func accessibilityElement(identifier: String, in targetWindow: NSWindow) -> AnyObject? {
        accessibilityElements(in: targetWindow).first { Self.accessibilityIdentifier(of: $0) == identifier }
    }

    @discardableResult
    func pressAccessibilityElement(identifier: String, in targetWindow: NSWindow) -> Bool {
        guard let element = accessibilityElement(identifier: identifier, in: targetWindow) else {
            return false
        }
        let result = element.accessibilityPerformPress?() ?? false
        if targetWindow === window {
            layoutAndSettle(passes: 2)
        } else {
            layoutAttachedSheet(passes: 2)
            layoutAndSettle(passes: 1)
        }
        return result
    }

    static func accessibilityFrame(of node: AnyObject) -> CGRect? {
        if let rect = node.accessibilityFrame?(), !rect.isNull, rect.width.isFinite, rect.height.isFinite {
            return rect
        }
        return nil
    }

    func allAccessibilityElements() -> [AnyObject] {
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []
        collectAccessibilityElements(from: hostingView, visited: &visited, into: &elements)
        return elements
    }

    func accessibilityElement(identifier: String) -> AnyObject? {
        allAccessibilityElements().first { Self.accessibilityIdentifier(of: $0) == identifier }
    }

    @discardableResult
    func pressAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let result = element.accessibilityPerformPress?() ?? false
        layoutAndSettle(passes: 2)
        return result
    }

    private func collectAccessibilityElements(
        from root: AnyObject,
        visited: inout Set<ObjectIdentifier>,
        into result: inout [AnyObject]
    ) {
        let oid = ObjectIdentifier(root)
        guard visited.insert(oid).inserted else { return }
        result.append(root)

        if let children = root.accessibilityChildren?() ?? nil {
            for child in children {
                collectAccessibilityElements(from: child as AnyObject, visited: &visited, into: &result)
            }
        }
        if let view = root as? NSView {
            for subview in view.subviews {
                collectAccessibilityElements(from: subview, visited: &visited, into: &result)
            }
        }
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
        return nil
    }

    static func makeMouseEvent(
        type: NSEvent.EventType,
        windowPoint: NSPoint,
        windowNumber: Int,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clickCount,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
    }
}

// MARK: - Headless Audio Output & Stub Save Panel

/// Headless in-memory `AudioPlaybackOutput` that never opens system audio hardware.
final class ShellHeadlessAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    private struct State {
        var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?
        var playCalls: Int = 0
        var lastRate: Double = 1.0
        var lastVolume: Double = 1.0
        var rateHistory: [Double] = []
        var isPlaying: Bool = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    let supportsLiveRate: Bool

    init(supportsLiveRate: Bool = true) {
        self.supportsLiveRate = supportsLiveRate
    }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        lock.withLock { $0.eventHandler = handler }
    }

    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        lock.withLock { state in
            state.playCalls += 1
            state.lastRate = rate
            state.lastVolume = volume
            state.rateHistory.append(rate)
            state.isPlaying = true
        }
    }

    func pause() {
        lock.withLock { $0.isPlaying = false }
    }

    func resume() throws {
        lock.withLock { $0.isPlaying = true }
    }

    func stop() {
        lock.withLock { $0.isPlaying = false }
    }

    func setRate(_ rate: Double) {
        lock.withLock { state in
            state.lastRate = rate
            state.rateHistory.append(rate)
        }
    }

    func setVolume(_ volume: Double) {
        lock.withLock { $0.lastVolume = volume }
    }

    var playCalls: Int { lock.withLock { $0.playCalls } }
    var lastRate: Double { lock.withLock { $0.lastRate } }
    var lastVolume: Double { lock.withLock { $0.lastVolume } }
    var rateHistory: [Double] { lock.withLock { $0.rateHistory } }
}

@MainActor
final class ShellStubSavePanelPresenter: WAVSavePanelPresenting {
    var nextResult: WAVSaveDestinationResult
    private(set) var requestCount: Int = 0
    private(set) var lastDefaultDirectory: URL?

    init(result: WAVSaveDestinationResult) {
        self.nextResult = result
    }

    func chooseDestination(
        suggestedFilename: String,
        documentFormat: DocumentFormat?,
        defaultDirectory: URL?
    ) async -> WAVSaveDestinationResult {
        requestCount += 1
        lastDefaultDirectory = defaultDirectory
        return nextResult
    }
}

// MARK: - Real Worker Proxy With Deterministic In-Memory Synthesis

/// Wraps a real `ReaderWorker` subprocess so EPUB/PDF parsing, chunking, PDF rendering, Vision OCR,
/// and `library.json` persistence run through the real Python backend while `synthesize` returns
/// valid instant 24 kHz PCM WAV data without downloading or loading neural weights.
actor RealWorkerWithDeterministicSpeechProxy: ReaderBackendServicing {
    private let worker: ReaderWorker
    private(set) var synthesizeRequests: [SynthesizeSpeechRequest] = []

    init(worker: ReaderWorker) {
        self.worker = worker
    }

    func start() async throws { try await worker.start() }
    func initialize() async throws -> InitResult { try await worker.initialize() }
    func stop() async { await worker.stop() }

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        try await worker.openDocument(request)
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        try await worker.searchDocument(request)
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        try await worker.renderPage(request)
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        try await worker.runOCR(request)
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        try await worker.chunkSelection(request)
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        try await worker.updatePreferences(patch)
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        try await worker.updatePosition(request)
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        try await worker.removeRecent(request)
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        try await worker.addBookmark(request)
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        try await worker.removeBookmark(request)
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        synthesizeRequests.append(request)
        return SynthesizeSpeechResult(wavData: ShellDocumentFixtures.makeDeterministicPCM24kWAV())
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        try await worker.listSpeechModels(request)
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        try await worker.configureSpeech(request, onProgress: onProgress)
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        try await worker.exportAudio(request, onProgress: onProgress)
    }
}

// MARK: - Document & Backend Fixture Generators

enum ShellDocumentFixtures {
    static func resolveRealBackendDirectory() throws -> (backendDir: URL, pythonURL: URL) {
        let resolvedFileURL = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = resolvedFileURL
            .deletingLastPathComponent() // ReaderShellUITests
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
            throw ReaderError.workerTerminated(detail: "Could not locate backend/ directory.")
        }
        let pythonURL = backendDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw ReaderError.workerTerminated(detail: "Missing backend venv python at \(pythonURL.path)")
        }
        return (backendDir, pythonURL)
    }

    static func realWorkerLaunchOptions(libraryURL: URL) throws -> ReaderLaunchOptions {
        let (backendDir, pythonURL) = try resolveRealBackendDirectory()
        return ReaderLaunchOptions(
            arguments: ["phonon-reader"],
            environment: [:],
            backendDirectoryOverride: backendDir,
            pythonExecutableOverride: pythonURL,
            libraryPathOverride: libraryURL,
            gracefulShutdownTimeout: .milliseconds(500),
            terminateEscalationTimeout: .milliseconds(500)
        )
    }

    static func realWorkerConfiguration(libraryURL: URL) throws -> WorkerConfiguration {
        let (backendDir, pythonURL) = try resolveRealBackendDirectory()
        return WorkerConfiguration(
            backendDirectory: backendDir,
            pythonExecutable: pythonURL,
            libraryPath: libraryURL,
            gracefulShutdownTimeout: .milliseconds(500),
            terminateEscalationTimeout: .milliseconds(500)
        )
    }

    static func resolveSystemPythonExecutable() -> URL {
        for path in ["/opt/homebrew/bin/python3", "/usr/bin/python3", "/usr/local/bin/python3"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    /// Generates a valid 24 kHz mono 16-bit PCM WAV buffer in memory.
    static func makeDeterministicPCM24kWAV(sampleCount: Int = 4_800) -> Data {
        let sampleRate: UInt32 = 24_000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(sampleCount * Int(blockAlign))
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        var leChunkSize = chunkSize.littleEndian
        data.append(Data(bytes: &leChunkSize, count: 4))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        var subchunk1Size = UInt32(16).littleEndian
        data.append(Data(bytes: &subchunk1Size, count: 4))
        var audioFormat = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFormat, count: 2))
        var leChannels = channels.littleEndian
        data.append(Data(bytes: &leChannels, count: 2))
        var leSampleRate = sampleRate.littleEndian
        data.append(Data(bytes: &leSampleRate, count: 4))
        var leByteRate = byteRate.littleEndian
        data.append(Data(bytes: &leByteRate, count: 4))
        var leBlockAlign = blockAlign.littleEndian
        data.append(Data(bytes: &leBlockAlign, count: 2))
        var leBitsPerSample = bitsPerSample.littleEndian
        data.append(Data(bytes: &leBitsPerSample, count: 2))
        data.append(contentsOf: Array("data".utf8))
        var leDataSize = dataSize.littleEndian
        data.append(Data(bytes: &leDataSize, count: 4))
        var sample = Int16(256).littleEndian
        for _ in 0..<sampleCount {
            data.append(Data(bytes: &sample, count: 2))
        }
        return data
    }

    /// Creates a real valid EPUB containing 30 paragraphs x 2 sentences = 60 sentences in Chapter 1
    /// (plus Chapter 2) mirroring the Qt 60-sentence scroll/click/drag test.
    static func createSixtySentenceEPUB(
        at destinationURL: URL,
        title: String = "Sixty Sentence Chronicle",
        author: String = "Ada Lovelace"
    ) throws {
        let staging = destinationURL.deletingLastPathComponent()
            .appendingPathComponent("epub-staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let metaInf = staging.appendingPathComponent("META-INF", isDirectory: true)
        let oebps = staging.appendingPathComponent("OEBPS", isDirectory: true)
        try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)

        try "application/epub+zip".write(
            to: staging.appendingPathComponent("mimetype"),
            atomically: true,
            encoding: .utf8
        )

        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        try containerXML.write(
            to: metaInf.appendingPathComponent("container.xml"),
            atomically: true,
            encoding: .utf8
        )

        var paragraphHTML: [String] = []
        for idx in 1...30 {
            paragraphHTML.append(
                "<p>Paragraph \(idx) opening sentence. Paragraph \(idx) closing sentence.</p>"
            )
        }

        let chapter1HTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
          <head><title>Long Chapter</title></head>
          <body>
            \(paragraphHTML.joined(separator: "\n"))
          </body>
        </html>
        """
        try chapter1HTML.write(
            to: oebps.appendingPathComponent("chapter1.xhtml"),
            atomically: true,
            encoding: .utf8
        )

        let chapter2HTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
          <head><title>Second Chapter</title></head>
          <body>
            <p>Second chapter opens cleanly. Final verification sentence.</p>
          </body>
        </html>
        """
        try chapter2HTML.write(
            to: oebps.appendingPathComponent("chapter2.xhtml"),
            atomically: true,
            encoding: .utf8
        )

        let navHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <head><title>Contents</title></head>
          <body>
            <nav epub:type="toc">
              <ol>
                <li><a href="chapter1.xhtml">Long Chapter</a></li>
                <li><a href="chapter2.xhtml">Second Chapter</a></li>
              </ol>
            </nav>
          </body>
        </html>
        """
        try navHTML.write(to: oebps.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)

        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/opf" version="3.0" unique-identifier="bookid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">urn:uuid:\(UUID().uuidString)</dc:identifier>
            <dc:title>\(title)</dc:title>
            <dc:creator>\(author)</dc:creator>
            <dc:language>en</dc:language>
            <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """
        try opf.write(to: oebps.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)

        try? FileManager.default.removeItem(at: destinationURL)
        let zip1 = Process()
        zip1.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip1.currentDirectoryURL = staging
        zip1.arguments = ["-X0q", destinationURL.path, "mimetype"]
        try zip1.run()
        zip1.waitUntilExit()
        try #require(zip1.terminationStatus == 0)

        let zip2 = Process()
        zip2.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip2.currentDirectoryURL = staging
        zip2.arguments = ["-Xr9Dq", destinationURL.path, "META-INF", "OEBPS"]
        try zip2.run()
        zip2.waitUntilExit()
        try #require(zip2.terminationStatus == 0)
    }

    /// Creates a real multi-page searchable PDF using CoreGraphics + CoreText.
    static func createSearchablePDF(
        at destinationURL: URL,
        pages: [String] = [
            "First PDF sentence. Second PDF sentence for resume verification.",
            "Second PDF page with additional text.",
        ]
    ) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create PDF at \(destinationURL.path)")
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for text in pages {
            context.beginPDFPage(nil)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(mediaBox)
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.textMatrix = .identity
            let attributed = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Creates a real image-only scanned PDF with zero embedded text layer for offline Apple Vision OCR.
    static func createScannedImagePDF(
        at destinationURL: URL,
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
        let attributed = NSAttributedString(
            string: scannedText,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        bitmapContext.textPosition = CGPoint(x: 36, y: 120)
        CTLineDraw(line, bitmapContext)

        guard let rasterImage = bitmapContext.makeImage() else {
            throw ReaderError.malformedPayload(detail: "Could not rasterize scanned text image.")
        }

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let pdfContext = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create scanned PDF at \(destinationURL.path)")
        }

        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        pdfContext.fill(mediaBox)
        pdfContext.draw(rasterImage, in: CGRect(x: 36, y: 560, width: 540, height: 137))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
    }
}
