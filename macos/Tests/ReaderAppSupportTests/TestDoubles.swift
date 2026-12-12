import AppKit
import CoreGraphics
import CoreText
import Foundation
import os
import ReaderAppSupport
import ReaderAudio
import ReaderCore
import ReaderState
import ReaderWorker
import Testing

/// Temporary directory with an isolated `library.json` path so tests never touch `~/.document_reader`.
struct TemporaryAppSupportWorkspace: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderAppSupportTests") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.rootURL = base
        self.libraryURL = base.appendingPathComponent("library.json")
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func fileURL(_ name: String) -> URL {
        rootURL.appendingPathComponent(name)
    }
}

/// Deterministic controllable gate for coordinating async steps in tests without arbitrary sleeps.
actor AsyncTestGate {
    private var isOpen = false
    private var arrivedWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []
    private var arrivalCount = 0

    func wait() async {
        arrivalCount += 1
        let waiters = arrivedWaiters
        arrivedWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if isOpen { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func waitUntilArrived(count: Int = 1) async {
        while arrivalCount < count {
            await withCheckedContinuation { continuation in
                arrivedWaiters.append(continuation)
            }
        }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

/// Deterministic manual clock for testing bounded shutdown timeouts without wall-clock delays.
final class ControlledTimeProvider: TimeProviding, @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var currentDate: Date
    private var sleepers: [Sleeper] = []
    private var arrivalContinuations: [CheckedContinuation<Void, Never>] = []
    private var totalSleepCalls = 0
    private var sleepDurations: [Duration] = []

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.currentDate = now
    }

    var recordedSleepDurations: [Duration] {
        lock.withLock { sleepDurations }
    }

    func now() -> Date {
        lock.withLock { currentDate }
    }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let notify: [CheckedContinuation<Void, Never>] = lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    totalSleepCalls += 1
                    sleepDurations.append(duration)
                    sleepers.append(Sleeper(id: id, duration: duration, continuation: continuation))
                    let waiting = arrivalContinuations
                    arrivalContinuations.removeAll()
                    return waiting
                }
                for waiter in notify {
                    waiter.resume()
                }
            }
        } onCancel: { [weak self] in
            self?.cancelSleeper(id: id)
        }
    }

    func waitForSleeper(count: Int = 1) async {
        while true {
            let ready: Bool = lock.withLock { totalSleepCalls >= count }
            if ready { return }
            await withCheckedContinuation { continuation in
                let shouldResumeImmediately: Bool = lock.withLock {
                    if totalSleepCalls >= count {
                        return true
                    }
                    arrivalContinuations.append(continuation)
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        }
    }

    func triggerAllSleepers() {
        let pending: [Sleeper] = lock.withLock {
            let current = sleepers
            sleepers.removeAll()
            return current
        }
        for sleeper in pending {
            sleeper.continuation.resume()
        }
    }

    private func cancelSleeper(id: UUID) {
        let removed: Sleeper? = lock.withLock {
            guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
            return sleepers.remove(at: index)
        }
        removed?.continuation.resume(throwing: CancellationError())
    }
}

/// Silent no-op audio output allowing real-worker smoke tests to compose `AudioPlaybackService`
/// without initializing or mutating macOS system audio hardware.
final class SilentTestAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    let supportsLiveRate: Bool = true
    private let lock = NSLock()
    private var stopCount = 0

    var recordedStopCount: Int {
        lock.withLock { stopCount }
    }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {}
    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {}
    func pause() {}
    func resume() throws {}
    func stop() {
        lock.withLock { stopCount += 1 }
    }
    func setRate(_ rate: Double) {}
    func setVolume(_ volume: Double) {}
}

/// Controlled mock playback service tracking event ordering without touching system audio.
actor MockPlaybackService: AudioPlaybackServicing {
    let supportsLiveRate: Bool = true
    private(set) var state: PlaybackState = .idle
    private(set) var stopCallCount: Int = 0
    private(set) var eventsLog: [String] = []
    private let onEvent: (@Sendable (String) async -> Void)?
    private var eventsGate: AsyncTestGate?
    private var stopGate: AsyncTestGate?

    init(onEvent: (@Sendable (String) async -> Void)? = nil) {
        self.onEvent = onEvent
    }

    func configure(
        eventsGate: AsyncTestGate? = nil,
        stopGate: AsyncTestGate? = nil
    ) {
        self.eventsGate = eventsGate
        self.stopGate = stopGate
    }

    func events() async -> AsyncStream<PlaybackEvent> {
        if let eventsGate {
            await eventsGate.wait()
        }
        return AsyncStream { _ in }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        state = .playing
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {}
    func togglePlayPause() async {}

    func stop() async {
        stopCallCount += 1
        state = .idle
        eventsLog.append("playback.stop")
        await onEvent?("playback.stop")
        if let stopGate {
            await stopGate.wait()
        }
    }

    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}
    func clearCache() async {}
}

/// Deterministic `NSURL` subclass spying on `startAccessingSecurityScopedResource()` and
/// `stopAccessingSecurityScopedResource()` calls when bridged as a Swift `URL`.
final class SpyScopedNSURL: NSURL, @unchecked Sendable {
    private let spyLock = NSLock()
    private var _startCount: Int = 0
    private var _stopCount: Int = 0
    private var _events: [String] = []
    private let grantAccess: Bool

    init(fileURLWithPath path: String, grantAccess: Bool = true) {
        self.grantAccess = grantAccess
        super.init(fileURLWithPath: path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for SpyScopedNSURL")
    }

    @available(*, unavailable)
    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        fatalError("init(pasteboardPropertyList:ofType:) is not supported for SpyScopedNSURL")
    }

    var startCount: Int {
        spyLock.withLock { _startCount }
    }

    var stopCount: Int {
        spyLock.withLock { _stopCount }
    }

    var activeCount: Int {
        spyLock.withLock { _startCount - _stopCount }
    }

    var recordedEvents: [String] {
        spyLock.withLock { _events }
    }

    override func startAccessingSecurityScopedResource() -> Bool {
        spyLock.withLock {
            _startCount += 1
            _events.append("start")
        }
        return grantAccess
    }

    override func stopAccessingSecurityScopedResource() {
        spyLock.withLock {
            _stopCount += 1
            _events.append("stop")
        }
    }
}

/// Thread-safe event timeline recorder shared across mock services.
actor TimelineRecorder {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }
}

/// Deterministic mock backend implementing `ReaderBackendServicing` for unit tests.
actor MockReaderBackend: ReaderBackendServicing {
    var startErrors: [any Error] = []
    var initResult: InitResult = InitResult()
    var initGate: AsyncTestGate?
    var stopGate: AsyncTestGate?
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var preferencesHandler: (@Sendable (PreferencesPatch) async throws -> Void)?
    var positionHandler: (@Sendable (UpdatePositionRequest) async throws -> Void)?
    var exportHandler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?
    var searchError: (any Error)?

    private(set) var startCallCount = 0
    private(set) var initCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var openedRequests: [OpenDocumentRequest] = []
    private(set) var updatedPreferences: [PreferencesPatch] = []
    private(set) var updatedPositions: [UpdatePositionRequest] = []

    private let timeline: TimelineRecorder?

    init(timeline: TimelineRecorder? = nil) {
        self.timeline = timeline
    }

    func configure(
        startErrors: [any Error]? = nil,
        initResult: InitResult? = nil,
        initGate: AsyncTestGate? = nil,
        stopGate: AsyncTestGate? = nil,
        openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)? = nil,
        preferencesHandler: (@Sendable (PreferencesPatch) async throws -> Void)? = nil,
        positionHandler: (@Sendable (UpdatePositionRequest) async throws -> Void)? = nil,
        exportHandler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)? = nil,
        searchError: (any Error)? = nil
    ) {
        if let startErrors { self.startErrors = startErrors }
        if let initResult { self.initResult = initResult }
        if let initGate { self.initGate = initGate }
        if let stopGate { self.stopGate = stopGate }
        if let openHandler { self.openHandler = openHandler }
        if let preferencesHandler { self.preferencesHandler = preferencesHandler }
        if let positionHandler { self.positionHandler = positionHandler }
        if let exportHandler { self.exportHandler = exportHandler }
        if let searchError { self.searchError = searchError }
    }

    func clearInitGate() {
        initGate = nil
    }

    func clearSearchError() {
        searchError = nil
    }

    // MARK: - WorkerLifecycleServicing

    func start() async throws {
        startCallCount += 1
        await timeline?.record("worker.start")
        if !startErrors.isEmpty {
            throw startErrors.removeFirst()
        }
    }

    func initialize() async throws -> InitResult {
        initCallCount += 1
        await timeline?.record("worker.init.begin")
        if let initGate {
            await initGate.wait()
        }
        await timeline?.record("worker.init.end")
        return initResult
    }

    func stop() async {
        stopCallCount += 1
        await timeline?.record("worker.stop")
        if let stopGate {
            await stopGate.wait()
        }
    }

    // MARK: - DocumentServicing

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        openedRequests.append(request)
        await timeline?.record("open:\(URL(fileURLWithPath: request.path).lastPathComponent)")
        if let openHandler {
            return try await openHandler(request)
        }
        return Self.makeSampleDocument(id: request.document, path: request.path)
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        if let searchError {
            throw searchError
        }
        return SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        OCRSectionResult(
            section: DocumentSection(index: request.section, title: "OCR", chunks: [])
        )
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [request.text])
    }

    // MARK: - LibraryServicing

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        updatedPreferences.append(patch)
        await timeline?.record("library.preferences")
        if let preferencesHandler {
            try await preferencesHandler(patch)
        }
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        updatedPositions.append(request)
        await timeline?.record("library.position")
        if let positionHandler {
            try await positionHandler(request)
        }
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    // MARK: - SpeechServicing & ModelManagementServicing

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
        ConfigureSpeechResult(preferences: SpeechPreferencesUpdate(), weightsReady: true)
    }

    // MARK: - AudioExportServicing

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        await timeline?.record("export.start")
        if let exportHandler {
            return try await exportHandler(request, onProgress)
        }
        onProgress(ExportProgress(completed: request.texts.count, total: request.texts.count))
        return ExportAudioResult(path: request.path)
    }

    // MARK: - Fixture Factory

    static func makeSampleDocument(
        id: DocumentID,
        path: String,
        title: String? = nil
    ) -> OpenedDocument {
        let format = DocumentFormat.inferred(fromFilePath: path)
        let resolvedTitle = title ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let sections = [
            DocumentSection(
                index: 0,
                title: "Chapter 1",
                paragraphs: [ParagraphBlock(kind: .paragraph, chunkIndices: [0, 1])],
                chunks: [
                    SpeechChunk(text: "First sentence of \(resolvedTitle)."),
                    SpeechChunk(text: "Second sentence of \(resolvedTitle)."),
                ]
            ),
            DocumentSection(
                index: 1,
                title: "Chapter 2",
                paragraphs: [ParagraphBlock(kind: .paragraph, chunkIndices: [0, 1])],
                chunks: [
                    SpeechChunk(text: "Third sentence in section two."),
                    SpeechChunk(text: "Fourth sentence in section two."),
                ]
            ),
        ]
        let entry = LibraryEntry(
            filePath: path,
            title: resolvedTitle,
            author: "Test Author",
            format: format,
            totalSections: sections.count
        )
        return OpenedDocument(
            id: id,
            path: path,
            title: resolvedTitle,
            author: "Test Author",
            format: format,
            sections: sections,
            toc: [
                TOCEntry(title: "Chapter 1", sectionIndex: 0),
                TOCEntry(title: "Chapter 2", sectionIndex: 1),
            ],
            entry: entry,
            recent: [entry]
        )
    }
}

/// Real document generator for temporary-library subprocess smoke tests.
enum SmokeDocumentFixtures {
    static func createSampleEPUB(
        at destinationURL: URL,
        title: String = "Harbor Signal",
        author: String = "Grace Hopper"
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

        let chapters: [(String, String)] = [
            ("Chapter One", "First sentence of chapter one. Second sentence tests persisted reading position."),
            ("Chapter Two", "Chapter two starts cleanly. Second sentence in chapter two confirms navigation."),
        ]

        var manifestItems = [
            #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
        ]
        var spineItems: [String] = []
        var navEntries: [String] = []

        for (index, chapter) in chapters.enumerated() {
            let fileName = "chapter\(index + 1).xhtml"
            let itemID = "ch\(index + 1)"
            manifestItems.append(#"<item id="\#(itemID)" href="\#(fileName)" media-type="application/xhtml+xml"/>"#)
            spineItems.append(#"<itemref idref="\#(itemID)"/>"#)
            navEntries.append(#"<li><a href="\#(fileName)">\#(chapter.0)</a></li>"#)

            let html = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
              <head><title>\(chapter.0)</title></head>
              <body><h1>\(chapter.0)</h1><p>\(chapter.1)</p></body>
            </html>
            """
            try html.write(to: oebps.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
        }

        let navHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <head><title>Contents</title></head>
          <body><nav epub:type="toc"><ol>\(navEntries.joined())</ol></nav></body>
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
          <manifest>\(manifestItems.joined())</manifest>
          <spine>\(spineItems.joined())</spine>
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

    static func createSamplePDF(
        at destinationURL: URL,
        pages: [String] = [
            "Page one verifies real PDF parsing through ReaderAppSession.",
            "Page two confirms multi-page document support.",
        ]
    ) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create PDF context")
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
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
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let framePath = CGPath(rect: CGRect(x: 54, y: 54, width: 504, height: 684), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }
        context.closePDF()
    }
}
