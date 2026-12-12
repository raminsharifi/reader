import AppKit
import Foundation
import Observation
import ReaderAppSupport
import ReaderControlsUI
import ReaderCore
import ReaderNavigationUI
import ReaderSidebarUI
import ReaderSpeechUI
import ReaderState
import ReaderTransportUI
import SwiftUI

/// Thread-safe task holder allowing ``ReaderShellModel`` to track and cancel shell-level
/// asynchronous tasks safely from `nonisolated deinit` under Swift 6 strict concurrency.
private final class ShellTaskRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: Task<Void, Never>] = [:]

    func set(_ task: Task<Void, Never>?, forKey key: String) {
        let previous: Task<Void, Never>?
        lock.lock()
        previous = tasks[key]
        if let task {
            tasks[key] = task
        } else {
            tasks.removeValue(forKey: key)
        }
        lock.unlock()
        previous?.cancel()
    }

    func task(forKey key: String) -> Task<Void, Never>? {
        lock.lock()
        let current = tasks[key]
        lock.unlock()
        return current
    }

    func cancelAll() {
        let all: [Task<Void, Never>]
        lock.lock()
        all = Array(tasks.values)
        tasks.removeAll(keepingCapacity: false)
        lock.unlock()
        for task in all {
            task.cancel()
        }
    }
}

/// Root `@MainActor` `@Observable` shell coordinator uniting ``ReaderAppSession`` with all
/// feature controllers (sidebar navigation, playback transport, appearance, menu/window commands,
/// speech settings presentation, file importer, drag-and-drop, and WAV export) so SwiftUI shell
/// views remain strictly declarative with zero business logic in `View` bodies.
@MainActor
@Observable
public final class ReaderShellModel {
    private enum TaskKey {
        static let fileImporter = "shell.fileImporter"
        static let exportWAV = "shell.exportWAV"
        static let workerRetry = "shell.workerRetry"
    }

    // MARK: - Owned Session & Feature Controllers

    /// Underlying application session owning ``AppModel``, worker lifecycle, intake, and shutdown.
    public let session: ReaderAppSession

    /// Single source of truth for document, library, preferences, playback, PDF, OCR, speech, and export state.
    public var appModel: AppModel {
        session.appModel
    }

    /// Sidebar section (`Book` vs `Library`), open-book tab (`Contents`, `Bookmarks`, `Search`),
    /// and shared ``ReaderLibraryController`` state.
    public let sidebarNavigation: ReaderSidebarNavigationModel

    /// Live playback transport bar controller (Play/Pause, speed/volume drags, mute restoration, queue toggle).
    public let transportController: ReaderTransportController

    /// Live theme (`Obsidian Dark`, `Light`, `Sepia`) and typography (`11–32` pt) header controller.
    public let appearanceController: ReaderAppearanceController

    /// Native macOS menu bar (`ReaderCommands`) and window keyboard shortcut (`Space`, `Escape`, `Cmd++`) controller.
    public let commandController: ReaderCommandController

    /// WAV export destination chooser, overwrite confirmation, progress sheet, and outcome banner controller.
    public let exportController: WAVExportFlowController

    // MARK: - Shell Presentation & Layout State

    /// Whether the native SwiftUI `.fileImporter` modal is currently presented.
    public var isFileImporterPresented: Bool = false

    /// Whether the ``SpeechSettingsSheet`` modal is currently presented.
    public var isSpeechSettingsPresented: Bool = false

    /// Split-view column visibility coordinating the collapsible sidebar.
    public var columnVisibility: NavigationSplitViewVisibility = .all

    /// Whether an EPUB or PDF file drag is currently hovering over the window drop target.
    public var isDropTargeted: Bool = false

    // MARK: - Private Coordination

    @ObservationIgnored private let tasks = ShellTaskRegistry()
    @ObservationIgnored private let exportDefaultDirectory: URL?
    @ObservationIgnored private let customFileImporterTrigger: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var lastObservedDocumentID: DocumentID?
    @ObservationIgnored private var lastObservedExternalOpenSequence: UInt64 = 0
    @ObservationIgnored private var observationGeneration: UInt64 = 0

    // MARK: - Initialization & Teardown

    public init(
        session: ReaderAppSession,
        savePanelPresenter: (any WAVSavePanelPresenting)? = nil,
        fileExistenceProbe: @escaping LibraryFileExistenceProbe = LibraryFileAvailabilityMonitor.defaultFileExistenceProbe,
        revealInFinder: @escaping @MainActor @Sendable (URL) -> Void = { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        },
        exportDefaultDirectory: URL? = nil,
        onRequestFileImporter: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.session = session
        self.exportDefaultDirectory = exportDefaultDirectory
        self.customFileImporterTrigger = onRequestFileImporter

        let model = session.appModel
        let hasInitialDocument = model.document.hasDocument
        let libraryController = ReaderLibraryController(fileExistenceProbe: fileExistenceProbe)

        self.sidebarNavigation = ReaderSidebarNavigationModel(
            selectedSection: hasInitialDocument ? .document : .library,
            selectedDocumentTab: .contents,
            libraryController: libraryController
        )
        self.transportController = ReaderTransportController(appModel: model)
        self.appearanceController = ReaderAppearanceController(
            appModel: model,
            showsTypographyControls: hasInitialDocument
        )
        self.exportController = WAVExportFlowController(
            savePanelPresenter: savePanelPresenter,
            revealInFinder: revealInFinder
        )
        self.commandController = ReaderCommandController(appModel: model)
        self.lastObservedDocumentID = model.document.activeDocument?.id
        self.lastObservedExternalOpenSequence = session.externalOpenAcceptedSequence

        configureCrossControllerBindings()
        startObservingDocumentLifecycle()
    }

    deinit {
        tasks.cancelAll()
    }

    // MARK: - Derived Shell State (Zero Logic in Views)

    /// Optional default directory override forwarded to WAV export destination pickers and outcome banner retries.
    public var defaultExportDirectory: URL? {
        exportDefaultDirectory
    }

    /// Read-only sidebar/welcome/bookmark/section capabilities derived from ``AppModel``.
    public var sidebarCapabilities: ReaderSidebarShellCapabilities {
        ReaderSidebarShellCapabilities(
            appModel: appModel,
            libraryController: sidebarNavigation.libraryController
        )
    }

    /// Read-only speech settings and WAV export capabilities derived from ``AppModel`` and ``exportController``.
    public var speechCapabilities: SpeechShellCapabilities {
        SpeechShellCapabilities(
            appModel: appModel,
            exportController: exportController
        )
    }

    /// Whether the main detail area should display ``ReaderWelcomeView`` instead of ``ReadingWorkspace``.
    public var shouldShowWelcome: Bool {
        sidebarCapabilities.shouldShowWelcome
    }

    /// Whether the sidebar column is currently visible.
    public var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    /// Whether the narration sentence queue panel toggle is currently actionable.
    public var canToggleQueuePanel: Bool {
        sidebarCapabilities.canToggleQueuePanel
    }

    /// Whether the narration sentence queue inspector is currently displayed beside ``ReadingWorkspace``.
    public var isQueuePanelVisible: Bool {
        appModel.document.hasDocument && appModel.isQueuePanelVisible
    }

    /// Whether opening a document via `.fileImporter` is currently actionable.
    public var canOpenDocument: Bool {
        sidebarCapabilities.canOpenDocument
    }

    /// Window title reflecting the active document or app name.
    public var windowTitle: String {
        if let activeDocument = appModel.document.activeDocument {
            let trimmed = activeDocument.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Phonon Document Reader"
    }

    /// Primary headline shown in the shell top header bar.
    public var headerTitle: String {
        if let activeDocument = appModel.document.activeDocument {
            let trimmed = activeDocument.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? URL(fileURLWithPath: activeDocument.path).lastPathComponent : trimmed
        }
        return "Phonon Document Reader"
    }

    /// Concise secondary metadata line shown under ``headerTitle``.
    public var headerSubtitle: String {
        if let activeDocument = appModel.document.activeDocument {
            var parts: [String] = []
            let author = activeDocument.author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !author.isEmpty {
                parts.append(author)
            }
            parts.append(activeDocument.format.rawValue.uppercased())
            let progress = appModel.document.sectionProgressText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !progress.isEmpty {
                parts.append(progress)
            }
            return parts.joined(separator: " · ")
        }
        if appModel.bootstrapState.isBootstrapping {
            return "Starting offline speech backend…"
        }
        let recentCount = appModel.library.recent.count
        if recentCount > 0 {
            return "\(recentCount) recent \(recentCount == 1 ? "document" : "documents") in library"
        }
        return "Offline EPUB and PDF audiobook reader"
    }

    /// User-facing intake validation/drop/importer error text, if any.
    public var intakeErrorMessage: String? {
        session.lastIntakeError?.localizedDescription
    }

    /// Whether the top-level worker failure recovery banner should be shown.
    ///
    /// Suppressed whenever ``shouldShowWelcome`` is `true` because ``ReaderWelcomeView`` already
    /// presents the primary `Reader Engine Unavailable` hero card and `Retry` action.
    public var shouldShowWorkerFailureBanner: Bool {
        session.canRetryWorker && !shouldShowWelcome
    }

    /// User-facing worker failure description when ``shouldShowWorkerFailureBanner`` is `true`.
    public var workerFailureMessage: String? {
        appModel.bootstrapState.failureError?.localizedDescription
    }

    // MARK: - Session Lifecycle & Recovery

    /// Starts the underlying ``ReaderAppSession`` if not yet started.
    public func startSessionIfNeeded() async {
        guard !session.hasStarted else { return }
        await session.start()
        syncDocumentLifecycleState()
    }

    /// Retries worker bootstrap after a startup failure or mid-session worker crash.
    public func retryWorker() {
        guard session.canRetryWorker else { return }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.retryWorkerAsync()
        }
        tasks.set(task, forKey: TaskKey.workerRetry)
    }

    /// Async variant of ``retryWorker()`` for deterministic tests.
    public func retryWorkerAsync() async {
        await session.retryWorker()
        syncDocumentLifecycleState()
    }

    // MARK: - File Intake (Importer, External URLs, Drag & Drop)

    /// Opens the native macOS EPUB/PDF file importer when opening is currently allowed.
    public func presentFileImporter() {
        guard canOpenDocument else { return }
        if let customFileImporterTrigger {
            customFileImporterTrigger()
        } else {
            isFileImporterPresented = true
        }
    }

    /// Dispatches a SwiftUI `.fileImporter` completion asynchronously onto ``ReaderAppSession``.
    public func dispatchFileImporterResult(_ result: Result<URL, any Error>) {
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.handleFileImporterResult(result)
        }
        tasks.set(task, forKey: TaskKey.fileImporter)
    }

    /// Awaits handling of a `.fileImporter` completion result through ``ReaderAppSession``.
    @discardableResult
    public func handleFileImporterResult(_ result: Result<URL, any Error>) async -> DocumentIntakeResult {
        let outcome = await session.handleFileImporterResult(result)
        syncDocumentLifecycleState()
        if outcome.isAccepted && appModel.document.hasDocument {
            sidebarNavigation.focusOpenedDocument()
        }
        return outcome
    }

    /// Forwards a single SwiftUI `.onOpenURL` event onto ``ReaderAppSession``.
    @discardableResult
    public func handleOpenURL(_ url: URL) -> DocumentIntakeResult {
        handleOpenURLs([url])
    }

    /// Forwards external Finder / LaunchServices URLs onto ``ReaderAppSession``.
    @discardableResult
    public func handleOpenURLs(_ urls: [URL]) -> DocumentIntakeResult {
        let outcome = session.handleExternalOpenURLs(urls)
        syncDocumentLifecycleState()
        if outcome.isAccepted && appModel.document.hasDocument {
            sidebarNavigation.focusOpenedDocument()
        }
        return outcome
    }

    /// Handles dropped local EPUB/PDF URLs synchronously through ``ReaderAppSession``.
    @discardableResult
    public func handleDroppedURLs(_ urls: [URL]) -> Bool {
        session.handleDroppedURLs(urls)
    }

    /// Async variant of ``handleDroppedURLs(_:)`` for deterministic end-to-end tests.
    @discardableResult
    public func openDroppedURLs(_ urls: [URL]) async -> DocumentIntakeResult {
        let outcome = await session.openDroppedURLs(urls)
        syncDocumentLifecycleState()
        if outcome.isAccepted && appModel.document.hasDocument {
            sidebarNavigation.focusOpenedDocument()
        }
        return outcome
    }

    /// Handles SwiftUI `.onDrop(of: ReaderDocumentTypes.dropContentTypes, ...)` providers.
    @discardableResult
    public func handleDroppedItemProviders(_ providers: [NSItemProvider]) -> Bool {
        session.handleDroppedItemProviders(providers)
    }

    /// Dismisses the active intake validation/drop error banner.
    public func dismissIntakeError() {
        session.dismissIntakeError()
    }

    /// Handles sidebar/welcome recent document activation by switching sidebar focus to `Book`.
    public func handleDocumentOpened(path: String) {
        _ = path
        sidebarNavigation.focusOpenedDocument()
    }

    // MARK: - Workspace Selection, Speech Settings, WAV Export & Layout Toggles

    /// Synchronizes live text selection from ``ReadingWorkspace`` into ``ReaderCommandController``
    /// so `Playback -> Read Selection` updates immediately as the user drags across prose.
    public func handleWorkspaceSelectionChange(_ text: String) {
        commandController.updateSelectedText(text)
    }

    /// Presents ``SpeechSettingsSheet`` when the speech backend is interactive.
    public func presentSpeechSettings() {
        guard speechCapabilities.canPresentSpeechSettings else { return }
        isSpeechSettingsPresented = true
    }

    /// Dismisses ``SpeechSettingsSheet``.
    public func dismissSpeechSettings() {
        isSpeechSettingsPresented = false
    }

    /// Triggers WAV export for the current section (or reopens active background export progress).
    public func triggerExportSectionWAV() {
        guard speechCapabilities.canTriggerExportCommand else { return }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.triggerExportSectionWAVAsync()
        }
        tasks.set(task, forKey: TaskKey.exportWAV)
    }

    /// Async variant of ``triggerExportSectionWAV()`` for deterministic tests.
    public func triggerExportSectionWAVAsync() async {
        await exportController.beginExport(
            using: appModel,
            defaultDirectory: exportDefaultDirectory
        )
    }

    /// Toggles sidebar visibility in the `NavigationSplitView`.
    public func toggleSidebarVisibility() {
        columnVisibility = isSidebarVisible ? .detailOnly : .all
    }

    /// Toggles the narration sentence queue inspector visibility when a document is open.
    public func toggleQueuePanelVisibility() {
        sidebarCapabilities.toggleQueuePanel()
    }

    /// Awaits any in-flight shell-initiated file importer, WAV export, or worker retry task.
    public func waitForPendingShellTasks() async {
        await session.waitForPendingIntake()
        if let retryTask = tasks.task(forKey: TaskKey.workerRetry) {
            await retryTask.value
        }
        if let importerTask = tasks.task(forKey: TaskKey.fileImporter) {
            await importerTask.value
        }
        if let exportTask = tasks.task(forKey: TaskKey.exportWAV) {
            await exportTask.value
        }
    }

    /// Cancels shell-owned background tasks and observation loops cleanly on teardown.
    public func cancelPendingTasks() {
        observationGeneration &+= 1
        tasks.cancelAll()
        transportController.cancelPendingTasks()
        appearanceController.cancelPendingTasks()
        exportController.stopObserving()
    }

    // MARK: - Private Cross-Controller Wiring & Observation

    private func configureCrossControllerBindings() {
        transportController.onOpenSpeechSettings = { [weak self] in
            self?.presentSpeechSettings()
        }

        commandController.setCallbacks(
            ReaderCommandCallbacks(
                onOpenDocument: { [weak self] in
                    self?.presentFileImporter()
                },
                onExportSectionWAV: { [weak self] in
                    self?.triggerExportSectionWAV()
                },
                onOpenSpeechSettings: { [weak self] in
                    self?.presentSpeechSettings()
                },
                canExportSectionWAVOverride: { [weak self] in
                    guard let self else { return false }
                    return self.speechCapabilities.canTriggerExportCommand
                },
                canOpenSpeechSettingsOverride: { [weak self] in
                    guard let self else { return false }
                    return self.speechCapabilities.canPresentSpeechSettings
                },
                exportSectionWAVTitleOverride: { [weak self] in
                    guard let self else { return "Export Section WAV…" }
                    return self.speechCapabilities.exportCommandTitle
                },
                speechSettingsTitleOverride: { [weak self] in
                    guard let self else { return "Speech Model and Backend…" }
                    return self.speechCapabilities.speechSettingsTitleOverrideValue
                }
            )
        )
    }

    private func startObservingDocumentLifecycle() {
        observationGeneration &+= 1
        let generation = observationGeneration
        syncDocumentLifecycleState()
        armDocumentObservation(generation: generation)
    }

    private func armDocumentObservation(generation: UInt64) {
        guard observationGeneration == generation, !appModel.isShutDown else {
            return
        }
        withObservationTracking {
            _ = appModel.document.activeDocument?.id
            _ = appModel.isShutDown
            _ = session.externalOpenAcceptedSequence
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == generation else {
                    return
                }
                self.syncDocumentLifecycleState()
                self.armDocumentObservation(generation: generation)
            }
        }
    }

    private func syncDocumentLifecycleState() {
        let currentDocID = appModel.document.activeDocument?.id
        let hasDocument = currentDocID != nil
        if appearanceController.showsTypographyControls != hasDocument {
            appearanceController.showsTypographyControls = hasDocument
        }

        let currentExternalSequence = session.externalOpenAcceptedSequence
        let externalOpenAccepted = currentExternalSequence != lastObservedExternalOpenSequence
        if externalOpenAccepted {
            lastObservedExternalOpenSequence = currentExternalSequence
        }

        if currentDocID != lastObservedDocumentID {
            lastObservedDocumentID = currentDocID
            if !commandController.selectedText.isEmpty {
                commandController.updateSelectedText("")
            }
            if hasDocument {
                sidebarNavigation.focusOpenedDocument()
            }
        } else if externalOpenAccepted && hasDocument {
            sidebarNavigation.focusOpenedDocument()
        }
    }
}

private extension SpeechShellCapabilities {
    var speechSettingsTitleOverrideValue: String {
        speechSettingsCommandTitle
    }
}
