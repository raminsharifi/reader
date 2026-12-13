import AppKit
import ApplicationServices
import Foundation
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import SwiftUI

// MARK: - Synchronization Primitives

actor SpeechTestGate {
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
        if isReleased { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if hasEntered { return }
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

@MainActor
func waitUntil(
    timeout: Duration = .seconds(3),
    pollInterval: Duration = .milliseconds(10),
    condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline {
            return false
        }
        await Task.yield()
        try? await Task.sleep(for: pollInterval)
    }
    return true
}

// MARK: - Temporary Workspace

struct TemporarySpeechTestDirectory: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderSpeechUITests") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.rootURL = base
        self.libraryURL = base.appendingPathComponent("library.json")
    }

    func fileURL(_ name: String) -> URL {
        rootURL.appendingPathComponent(name)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

// MARK: - AppKit Hosting Fixture

/// Deterministic headless AppKit hosting fixture for testing `ReaderSpeechUI` views inside a real
/// `NSWindow` and `NSHostingView` without launching a GUI app bundle.
@MainActor
final class HostedSpeechFixture {
    private static var didInitializeApp = false

    let window: NSWindow
    let hostingView: NSHostingView<AnyView>

    private static func ensureApplicationInitialized() {
        guard !didInitializeApp else { return }
        didInitializeApp = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private static func primeAccessibilityTree() {
        let axApp = AXUIElementCreateApplication(getpid())
        var axWindows: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &axWindows)
    }

    init<Content: View>(
        rootView: Content,
        size: NSSize = NSSize(width: 640, height: 720),
        style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
    ) {
        Self.ensureApplicationInitialized()
        let wrapped = AnyView(
            rootView
                .readerThemeStyle(style)
        )
        let hostingView = NSHostingView(rootView: wrapped)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = hostingView
        window.orderBack(nil)

        self.window = window
        self.hostingView = hostingView
        layoutAndSettle()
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
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }

    @discardableResult
    func performKeyEquivalent(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return false
        }
        let handled = window.performKeyEquivalent(with: event)
        layoutAndSettle(passes: 2)
        return handled
    }

    func presentedSheetWindows() -> [NSWindow] {
        var sheets: [NSWindow] = []
        if let attached = window.attachedSheet {
            sheets.append(attached)
        }
        for sheet in window.sheets where !sheets.contains(where: { $0 === sheet }) {
            sheets.append(sheet)
        }
        for candidate in NSApp.windows where candidate !== window && candidate.isVisible {
            if candidate.sheetParent === window && !sheets.contains(where: { $0 === candidate }) {
                sheets.append(candidate)
            }
        }
        return sheets
    }

    func sheetButtons() -> [NSButton] {
        var buttons: [NSButton] = []
        for sheet in presentedSheetWindows() {
            if let contentView = sheet.contentView {
                collectButtons(from: contentView, into: &buttons)
            }
        }
        return buttons
    }

    @discardableResult
    func pressSheetButton(titled title: String) -> Bool {
        layoutAndSettle(passes: 2)
        if let button = sheetButtons().first(where: {
            $0.title == title || $0.accessibilityTitle() == title || $0.accessibilityLabel() == title
        }) {
            guard button.isEnabled else { return false }
            button.performClick(nil)
            layoutAndSettle(passes: 2)
            return true
        }
        for sheet in presentedSheetWindows() {
            if let contentView = sheet.contentView {
                var visited = Set<ObjectIdentifier>()
                var elements: [AnyObject] = []
                collectAccessibilityElements(from: contentView, visited: &visited, into: &elements)
                if let match = elements.first(where: {
                    Self.accessibilityLabel(of: $0) == title
                }) {
                    let pressed = Self.performPress(on: match)
                    layoutAndSettle(passes: 2)
                    return pressed
                }
            }
        }
        return false
    }

    private func collectButtons(from view: NSView, into result: inout [NSButton]) {
        if let button = view as? NSButton {
            result.append(button)
        }
        for subview in view.subviews {
            collectButtons(from: subview, into: &result)
        }
    }

    func update<Content: View>(
        rootView: Content,
        style: ReaderThemeStyle = ReaderThemeStyle(theme: .dark, fontSize: 16)
    ) {
        hostingView.rootView = AnyView(
            rootView
                .readerThemeStyle(style)
        )
        layoutAndSettle()
    }

    func resize(to size: NSSize) {
        window.setContentSize(size)
        hostingView.frame = NSRect(origin: .zero, size: size)
        layoutAndSettle()
    }

    func layoutAndSettle(passes: Int = 3) {
        for _ in 0..<passes {
            window.layoutIfNeeded()
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            Self.primeAccessibilityTree()
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.012))
        }
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
    }

    var fittingSize: NSSize {
        hostingView.fittingSize
    }

    func allAccessibilityElements() -> [AnyObject] {
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []
        collectAccessibilityElements(from: hostingView, visited: &visited, into: &elements)
        return elements
    }

    func accessibilityElement(identifier: String) -> AnyObject? {
        allAccessibilityElements().first { element in
            Self.accessibilityIdentifier(of: element) == identifier
        }
    }

    func accessibilityElements(identifier: String) -> [AnyObject] {
        allAccessibilityElements().filter { element in
            Self.accessibilityIdentifier(of: element) == identifier
        }
    }

    func allAccessibilityText() -> [String] {
        var texts: [String] = []
        for element in allAccessibilityElements() {
            if let label = Self.accessibilityLabel(of: element), !label.isEmpty {
                texts.append(label)
            }
            if let value = Self.accessibilityValueString(of: element), !value.isEmpty {
                texts.append(value)
            }
        }
        return texts
    }

    @discardableResult
    func pressAccessibilityElement(identifier: String) -> Bool {
        guard let element = accessibilityElement(identifier: identifier) else {
            return false
        }
        let performed = Self.performPress(on: element)
        layoutAndSettle(passes: 2)
        return performed
    }

    @discardableResult
    func setAccessibilityText(identifier: String, value: String) -> Bool {
        let textField: NSTextField? = {
            if let direct = findTextField(in: hostingView, identifier: identifier) {
                return direct
            }
            if let element = accessibilityElement(identifier: identifier) {
                if let tf = element as? NSTextField {
                    return tf
                }
                var visited = Set<ObjectIdentifier>()
                var descendants: [AnyObject] = []
                collectAccessibilityElements(from: element, visited: &visited, into: &descendants)
                if let tf = descendants.compactMap({ $0 as? NSTextField }).first {
                    return tf
                }
                if let label = Self.accessibilityLabel(of: element) {
                    return findTextField(in: hostingView, matchingLabelOrPlaceholder: label)
                }
            }
            return nil
        }()
        if let textField {
            textField.stringValue = value
            let notification = Notification(
                name: NSControl.textDidChangeNotification,
                object: textField
            )
            textField.delegate?.controlTextDidChange?(notification)
            NotificationCenter.default.post(notification)
            layoutAndSettle(passes: 3)
            return true
        }
        return false
    }

    private func findTextField(in view: NSView, identifier: String) -> NSTextField? {
        if let textField = view as? NSTextField,
           textField.accessibilityIdentifier() == identifier {
            return textField
        }
        for subview in view.subviews {
            if let found = findTextField(in: subview, identifier: identifier) {
                return found
            }
        }
        return nil
    }

    private func findTextField(in view: NSView, matchingLabelOrPlaceholder label: String) -> NSTextField? {
        if let textField = view as? NSTextField,
           textField.accessibilityLabel() == label || textField.placeholderString == label {
            return textField
        }
        for subview in view.subviews {
            if let found = findTextField(in: subview, matchingLabelOrPlaceholder: label) {
                return found
            }
        }
        return nil
    }

    private func collectAccessibilityElements(
        from root: AnyObject,
        visited: inout Set<ObjectIdentifier>,
        into result: inout [AnyObject]
    ) {
        let id = ObjectIdentifier(root)
        guard visited.insert(id).inserted else { return }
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

    static func accessibilityIdentifier(of object: AnyObject) -> String? {
        if let identifier = object.accessibilityIdentifier?(), !identifier.isEmpty {
            return identifier
        }
        return nil
    }

    static func accessibilityLabel(of object: AnyObject) -> String? {
        if let label = object.accessibilityLabel?(), !label.isEmpty {
            return label
        }
        if let title = object.accessibilityTitle?(), !title.isEmpty {
            return title
        }
        return nil
    }

    static func accessibilityValueString(of object: AnyObject) -> String? {
        let rawValue: Any?
        if let element = object as? NSAccessibilityProtocol {
            rawValue = element.accessibilityValue()
        } else if let nsObject = object as? NSObject,
                  nsObject.responds(to: NSSelectorFromString("accessibilityValue")) {
            rawValue = nsObject.value(forKey: "accessibilityValue")
        } else {
            rawValue = nil
        }
        guard let value = rawValue else { return nil }
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return String(describing: value)
    }

    static func accessibilityEnabled(of object: AnyObject) -> Bool {
        object.isAccessibilityEnabled?() ?? true
    }

    static func performPress(on object: AnyObject) -> Bool {
        guard accessibilityEnabled(of: object) else { return false }
        if let button = object as? NSButton {
            button.performClick(nil)
            return true
        }
        if let result = object.accessibilityPerformPress?() {
            return result
        }
        return false
    }
}

// MARK: - Stub Save Panel Presenter

@MainActor
final class StubWAVSavePanelPresenter: WAVSavePanelPresenting {
    struct Invocation: Hashable, Sendable {
        let suggestedFilename: String
        let documentFormat: DocumentFormat?
        let defaultDirectory: URL?
    }

    private(set) var invocations: [Invocation] = []
    var handler: @MainActor (Invocation) async -> WAVSaveDestinationResult

    init(
        result: WAVSaveDestinationResult = .cancelled
    ) {
        self.handler = { _ in result }
    }

    init(
        handler: @escaping @MainActor (Invocation) async -> WAVSaveDestinationResult
    ) {
        self.handler = handler
    }

    func chooseDestination(
        suggestedFilename: String,
        documentFormat: DocumentFormat?,
        defaultDirectory: URL?
    ) async -> WAVSaveDestinationResult {
        let invocation = Invocation(
            suggestedFilename: suggestedFilename,
            documentFormat: documentFormat,
            defaultDirectory: defaultDirectory
        )
        invocations.append(invocation)
        return await handler(invocation)
    }
}

// MARK: - Mock Backend & Playback Services

actor MockSpeechBackend: ReaderBackendServicing {
    private(set) var startCount = 0
    private(set) var initCount = 0
    private(set) var preferencesPatches: [PreferencesPatch] = []
    private(set) var synthesizeRequests: [SynthesizeSpeechRequest] = []
    private(set) var listSpeechModelsRequests: [ListSpeechModelsRequest] = []
    private(set) var configureSpeechRequests: [ConfigureSpeechRequest] = []
    private(set) var exportRequests: [ExportAudioRequest] = []

    var initResult: InitResult
    var startHandler: (@Sendable () async throws -> Void)?
    var initHandler: (@Sendable () async throws -> InitResult)?
    var openHandler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?
    var listSpeechModelsHandler: (@Sendable (ListSpeechModelsRequest) async throws -> ListSpeechModelsResult)?
    var configureSpeechHandler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?
    var exportAudioHandler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?

    init(initResult: InitResult = InitResult(weightsReady: true)) {
        self.initResult = initResult
    }

    func setStartHandler(_ handler: (@Sendable () async throws -> Void)?) { startHandler = handler }
    func setInitHandler(_ handler: (@Sendable () async throws -> InitResult)?) { initHandler = handler }
    func setOpenHandler(_ handler: (@Sendable (OpenDocumentRequest) async throws -> OpenedDocument)?) { openHandler = handler }
    func setListSpeechModelsHandler(_ handler: (@Sendable (ListSpeechModelsRequest) async throws -> ListSpeechModelsResult)?) { listSpeechModelsHandler = handler }
    func setConfigureSpeechHandler(_ handler: (@Sendable (ConfigureSpeechRequest, @escaping @Sendable (ModelConfigurationProgress) -> Void) async throws -> ConfigureSpeechResult)?) { configureSpeechHandler = handler }
    func setExportAudioHandler(_ handler: (@Sendable (ExportAudioRequest, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportAudioResult)?) { exportAudioHandler = handler }

    func start() async throws {
        startCount += 1
        if let startHandler { try await startHandler() }
    }

    func initialize() async throws -> InitResult {
        initCount += 1
        if let initHandler { return try await initHandler() }
        return initResult
    }

    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        if let openHandler { return try await openHandler(request) }
        return SpeechTestFixtures.makeDocument(id: request.document, path: request.path)
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        OCRSectionResult(section: SpeechTestFixtures.makeSection(index: request.section, title: "Page 1", texts: ["OCR text."]))
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [request.text])
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        preferencesPatches.append(patch)
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {}

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        synthesizeRequests.append(request)
        return SynthesizeSpeechResult(wavData: SpeechTestFixtures.makeMinimalWAVData())
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        listSpeechModelsRequests.append(request)
        if let listSpeechModelsHandler {
            return try await listSpeechModelsHandler(request)
        }
        return ListSpeechModelsResult(models: [
            SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "PocketTTS English Q8_0 GGUF", isInstalled: true),
            SpeechCatalogEntry(id: "kitten_tts_2_mini_f32", name: "KittenTTS 2 Mini F32 GGUF", isInstalled: false),
        ])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        configureSpeechRequests.append(request)
        if let configureSpeechHandler {
            return try await configureSpeechHandler(request, onProgress)
        }
        if request.backend.isEmpty && request.repo.isEmpty {
            return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
        }
        let model: SpeechModel
        if request.backend.isEmpty {
            model = SpeechModel(
                repo: request.repo,
                engine: .phonon,
                path: "/tmp/cached-hf-model",
                device: "mps",
                voices: ["default", "custom_narrator"],
                isManaged: false
            )
        } else {
            model = SpeechModel(
                repo: request.repo.isEmpty ? "gradium_phonon_31m_en_q8_0" : request.repo,
                engine: .audioCpp,
                path: nil,
                device: "cuda",
                voices: ["default"],
                isManaged: true
            )
        }
        let update = try SpeechPreferencesUpdate(
            speechBackend: request.backend,
            speechModel: model,
            speechModelVoice: "default"
        )
        return ConfigureSpeechResult(preferences: update, weightsReady: true)
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        exportRequests.append(request)
        if let exportAudioHandler {
            return try await exportAudioHandler(request, onProgress)
        }
        for idx in 0..<request.texts.count {
            onProgress(ExportProgress(completed: idx + 1, total: request.texts.count))
        }
        return ExportAudioResult(path: request.path)
    }
}

/// Headless deterministic `AudioPlaybackOutput` for real `AudioPlaybackService` integration tests
/// (never opens audio hardware or changes system volume).
final class HeadlessAudioPlaybackOutput: AudioPlaybackOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?
    private(set) var playedIDs: [UInt64] = []
    private(set) var stopCount: Int = 0
    private(set) var currentRate: Double = 1.0
    private(set) var currentVolume: Double = 1.0

    let supportsLiveRate: Bool

    init(supportsLiveRate: Bool = true) {
        self.supportsLiveRate = supportsLiveRate
    }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        lock.withLock { eventHandler = handler }
    }

    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        lock.withLock {
            playedIDs.append(playbackID)
            currentRate = rate
            currentVolume = volume
        }
    }

    func pause() {}
    func resume() throws {}

    func stop() {
        lock.withLock { stopCount += 1 }
    }

    func setRate(_ rate: Double) {
        lock.withLock { currentRate = rate }
    }

    func setVolume(_ volume: Double) {
        lock.withLock { currentVolume = volume }
    }

    func playedCount() -> Int {
        lock.withLock { playedIDs.count }
    }

    func emitFinishedForLatest() {
        let (id, handler) = lock.withLock { (playedIDs.last, eventHandler) }
        if let id {
            handler?(.finished(playbackID: id))
        }
    }
}

actor MockSpeechPlaybackService: AudioPlaybackServicing {
    let supportsLiveRateValue: Bool
    private(set) var state: PlaybackState = .idle
    private(set) var clearCacheCount = 0

    init(supportsLiveRate: Bool = true) {
        self.supportsLiveRateValue = supportsLiveRate
    }

    var supportsLiveRate: Bool { supportsLiveRateValue }

    func events() async -> AsyncStream<PlaybackEvent> {
        AsyncStream { _ in }
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        state = .playing
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {}

    func togglePlayPause() async {
        state = state == .playing ? .paused : .playing
    }

    func stop() async {
        state = .idle
    }

    func setVolume(_ volume: Double) async {}
    func setRate(_ rate: Double) async {}

    func clearCache() async {
        clearCacheCount += 1
    }
}

enum SpeechTestFixtures {
    static func makeSection(
        index: Int,
        title: String,
        texts: [String],
        pageNumber: Int? = nil
    ) -> DocumentSection {
        let chunks = texts.enumerated().map { SpeechChunk(index: $0.offset, text: $0.element) }
        let paragraphs: [ParagraphBlock] = chunks.isEmpty
            ? []
            : [ParagraphBlock(index: 0, kind: .paragraph, chunkIndices: Array(chunks.indices))]
        return DocumentSection(
            index: index,
            title: title,
            pageNumber: pageNumber,
            paragraphs: paragraphs,
            chunks: chunks
        )
    }

    static func makeDocument(
        id: DocumentID = 1,
        path: String = "/tmp/sample.epub",
        title: String = "The Signal and the Shelf",
        format: DocumentFormat = .epub,
        language: String = "en-US",
        sections: [DocumentSection]? = nil
    ) -> OpenedDocument {
        let resolvedSections = sections ?? [
            makeSection(index: 0, title: "Chapter 1 / Intro", texts: ["First sentence.", "Second sentence."]),
            makeSection(index: 1, title: "Chapter 2", texts: ["Third sentence."]),
        ]
        let entry = LibraryEntry(
            filePath: path,
            title: title,
            author: "Ada Lovelace",
            format: format,
            lastSectionIndex: 0,
            lastChunkIndex: 0,
            totalSections: resolvedSections.count,
            voice: ReaderPreferences.defaultVoice,
            speed: 1.0,
            lastOpenedISO: "2026-01-01T00:00:00Z",
            bookmarks: [],
            speechIndexVersion: format.expectedSpeechIndexVersion
        )
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: "Ada Lovelace",
            format: format,
            language: language,
            sections: resolvedSections,
            toc: resolvedSections.map { TOCEntry(title: $0.title, sectionIndex: $0.index) },
            entry: entry,
            recent: [entry]
        )
    }

    /// Generates a valid minimal 24kHz mono PCM16 RIFF/WAVE payload.
    static func makeMinimalWAVData(sampleCount: Int = 240) -> Data {
        let sampleRate: UInt32 = 24_000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataSize = UInt32(sampleCount * 2)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append(littleEndian: chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1)) // PCM
        data.append(littleEndian: channels)
        data.append(littleEndian: sampleRate)
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.append(littleEndian: dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    @MainActor
    static func makeAppModel(
        backend: MockSpeechBackend = MockSpeechBackend(),
        playback: any AudioPlaybackServicing = MockSpeechPlaybackService()
    ) -> AppModel {
        AppModel(services: ReaderServices(backend: backend, playback: playback))
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { bytes in
            append(contentsOf: bytes)
        }
    }
}
