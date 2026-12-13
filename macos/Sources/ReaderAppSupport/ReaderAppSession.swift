import Foundation
import Observation
import os
import ReaderAudio
import ReaderCore
import ReaderState
import ReaderWorker

/// Root `@MainActor` `@Observable` application session composing production dependencies
/// (`ReaderWorker` + `AudioPlaybackService` + `AppModel`) or injectable test doubles.
///
/// Owns launch configuration resolution, Finder / `.fileImporter` / SwiftUI drop intake,
/// startup sequencing, worker retry, and bounded async shutdown with honest active-export
/// protection while delegating document queuing, state, playback, and persistence directly
/// to ``AppModel`` without duplicating state or queues.
@MainActor
@Observable
public final class ReaderAppSession {
    /// Default maximum time budget for bounded async shutdown (stop audio, flush persistence, stop worker).
    public static let defaultShutdownTimeout: Duration = .seconds(3)

    /// Bounded fallback slice for stopping audio playback if primary shutdown timed out.
    private static let fallbackPlaybackStopTimeout: Duration = .milliseconds(300)

    /// Minimum fallback budget for worker shutdown escalation if primary shutdown timed out.
    private static let minimumFallbackWorkerStopTimeout: Duration = .milliseconds(1_500)

    // MARK: - Public Owned State & Dependencies

    /// Single source of truth for document, library, preferences, playback, search, PDF, OCR,
    /// speech settings, and export state.
    public let appModel: AppModel

    /// Resolved launch configuration and CLI document parsing result.
    public private(set) var launchContext: ReaderLaunchContext

    /// Whether ``start()`` has been invoked for this session.
    public private(set) var hasStarted: Bool = false

    /// Whether bounded shutdown is currently executing.
    public private(set) var isShuttingDown: Bool = false

    /// Most recent file-intake validation, importer, or drop error (distinct from worker/bootstrap errors).
    public private(set) var lastIntakeError: DocumentIntakeError?

    /// Outcome of the most recent ``shutdown(forceAbortActiveExport:)`` invocation.
    public private(set) var lastShutdownOutcome: ShutdownOutcome?

    /// Monotonic counter incremented whenever an external Finder/URL open batch is accepted
    /// (including duplicate deliveries targeting the already-active document).
    public private(set) var externalOpenAcceptedSequence: UInt64 = 0

    // MARK: - Private Dependencies & Coordination

    @ObservationIgnored private let services: ReaderServices
    @ObservationIgnored private let managedBackend: ManagedReaderWorkerBackend?
    @ObservationIgnored private let validator: any DocumentIntakeValidating
    @ObservationIgnored private let explicitShutdownTimeout: Duration?
    @ObservationIgnored private var activeExportTerminationHandler: ActiveExportTerminationHandler

    @ObservationIgnored private let securityScopes = SecurityScopedAccessTracker()
    @ObservationIgnored private let pendingTasks = SessionTaskRegistry()

    @ObservationIgnored private var intakeGeneration: UInt64 = 0
    @ObservationIgnored private var pendingPreReadyOpenPath: String?
    @ObservationIgnored private var pendingPreReadyOpenGeneration: UInt64?
    @ObservationIgnored private var consumedPreReadyGeneration: UInt64?
    @ObservationIgnored private var pendingScheduledOpenPath: String?
    @ObservationIgnored private var pendingScheduledOpenGeneration: UInt64?
    @ObservationIgnored private var inFlightOpenTokenCounter: UInt64 = 0
    @ObservationIgnored private var inFlightOpenPaths: [UInt64: String] = [:]
    @ObservationIgnored private var lastKnownActiveDocumentPath: String?
    @ObservationIgnored private var lastObservedActiveDocumentID: DocumentID?
    @ObservationIgnored private var inFlightTerminationRequestTask: Task<TerminationDecision, Never>?
    @ObservationIgnored private var inFlightShutdownTask: Task<ShutdownOutcome, Never>?

    // MARK: - Initialization & Teardown

    /// Production composition initializer owning `ReaderWorker`, `AudioPlaybackService`, and `AppModel`.
    ///
    /// - Parameters:
    ///   - launchOptions: Process launch inputs and overrides (defaults to live process state).
    ///   - audioOutput: Optional injectable ``AudioPlaybackOutput`` (defaults to ``AVAudioEngineOutput``
    ///     when `nil`; tests can pass a silent fake output to smoke-test the real worker without touching system audio).
    ///   - validator: Document intake validator (defaults to ``FileSystemDocumentIntakeValidator``).
    ///   - timeProvider: Injectable time/sleep provider for bounded shutdown timing.
    ///   - shutdownTimeout: Maximum time budget for bounded async shutdown.
    ///   - activeExportTerminationHandler: Policy consulted on quit while a WAV export is active.
    ///     Defaults to cancelling termination without silent data loss; pass
    ///     ``ReaderActiveExportAlert/confirmTermination(for:)`` in the macOS app shell for interactive confirmation.
    ///   - onWorkerStderr: Optional diagnostic observer for worker subprocess stderr chunks.
    public convenience init(
        launchOptions: ReaderLaunchOptions = .current(),
        audioOutput: (any AudioPlaybackOutput)? = nil,
        validator: any DocumentIntakeValidating = FileSystemDocumentIntakeValidator(),
        timeProvider: any TimeProviding = SystemTimeProvider(),
        shutdownTimeout: Duration? = nil,
        activeExportTerminationHandler: @escaping ActiveExportTerminationHandler = { _ in .cancelTermination },
        onWorkerStderr: (@Sendable (String) -> Void)? = nil
    ) {
        let context = ReaderLaunchResolver.resolve(options: launchOptions, validator: validator)
        let managedBackend = ManagedReaderWorkerBackend(
            launchOptions: launchOptions,
            initialConfiguration: context.workerConfiguration,
            onStderr: onWorkerStderr
        )
        let playback: AudioPlaybackService
        if let audioOutput {
            playback = AudioPlaybackService(speech: managedBackend, output: audioOutput)
        } else {
            playback = AudioPlaybackService(speech: managedBackend)
        }
        let services = ReaderServices(
            backend: managedBackend,
            playback: playback,
            time: timeProvider
        )
        self.init(
            services: services,
            managedBackend: managedBackend,
            launchContext: context,
            validator: validator,
            explicitShutdownTimeout: shutdownTimeout,
            activeExportTerminationHandler: activeExportTerminationHandler
        )
    }

    /// Injectable initializer for deterministic tests or custom dependency graphs.
    public convenience init(
        services: ReaderServices,
        launchContext: ReaderLaunchContext = ReaderLaunchContext(),
        validator: any DocumentIntakeValidating = FileSystemDocumentIntakeValidator(),
        shutdownTimeout: Duration? = nil,
        activeExportTerminationHandler: @escaping ActiveExportTerminationHandler = { _ in .cancelTermination }
    ) {
        self.init(
            services: services,
            managedBackend: nil,
            launchContext: launchContext,
            validator: validator,
            explicitShutdownTimeout: shutdownTimeout,
            activeExportTerminationHandler: activeExportTerminationHandler
        )
    }

    private init(
        services: ReaderServices,
        managedBackend: ManagedReaderWorkerBackend?,
        launchContext: ReaderLaunchContext,
        validator: any DocumentIntakeValidating,
        explicitShutdownTimeout: Duration?,
        activeExportTerminationHandler: @escaping ActiveExportTerminationHandler
    ) {
        self.services = services
        self.managedBackend = managedBackend
        self.launchContext = launchContext
        self.validator = validator
        self.explicitShutdownTimeout = explicitShutdownTimeout
        self.activeExportTerminationHandler = activeExportTerminationHandler

        let sessionHook = WeakSessionHook()
        let lifecycleProxy = SessionLifecycleProxy(
            base: services.lifecycle,
            onBeforeStart: { @MainActor in
                await sessionHook.session?.prepareForWorkerLifecycleStart()
            },
            onAfterStart: { @MainActor in
                await sessionHook.session?.syncLaunchContextFromManagedBackend()
            },
            onBeforeInitialize: { @MainActor in
                await sessionHook.session?.flushPendingPreReadyOpenIfNeeded()
            }
        )
        let documentProxy = SessionDocumentProxy(
            base: services.documents,
            onBeginOpen: { @MainActor path in
                sessionHook.session?.beginInFlightOpenRPC(path: path)
            },
            onFinishOpen: { @MainActor token, requestPath, expectedID, result in
                sessionHook.session?.finishInFlightOpenRPC(
                    token: token,
                    requestPath: requestPath,
                    expectedDocumentID: expectedID,
                    result: result
                )
            }
        )
        let playbackProxy = SessionPlaybackProxy(base: services.playback) { @MainActor in
            await sessionHook.session?.flushPendingPreReadyOpenIfNeeded()
        }
        let appServices = ReaderServices(
            lifecycle: lifecycleProxy,
            documents: documentProxy,
            library: services.library,
            speech: services.speech,
            models: services.models,
            export: services.export,
            playback: playbackProxy,
            time: services.time
        )

        self.appModel = AppModel(
            services: appServices,
            initialDocumentPath: launchContext.initialDocumentURL?.path
        )
        self.lastIntakeError = launchContext.initialDocumentError
        self.lastObservedActiveDocumentID = appModel.document.activeDocument?.id
        sessionHook.session = self

        if let initialURL = launchContext.initialDocumentURL {
            securityScopes.acquireScope(for: initialURL)
            reconcileSecurityScopes()
        }
        startObservingAppModel()
    }

    deinit {
        pendingTasks.cancelAll()
        securityScopes.releaseAll()
    }

    // MARK: - Derived Capabilities (Delegated to AppModel)

    /// Whether a WAV export is currently running in the worker.
    public var hasActiveExport: Bool {
        appModel.export.isExporting
    }

    /// Whether the worker is currently in a failed state and can be retried.
    public var canRetryWorker: Bool {
        !appModel.isShutDown && !isShuttingDown && appModel.bootstrapState.failureError != nil
    }

    /// Snapshot describing the active WAV export when one is running, or `nil` otherwise.
    public var activeExportTerminationContext: ActiveExportTerminationContext? {
        guard appModel.export.isExporting else {
            return nil
        }
        return ActiveExportTerminationContext(
            destinationPath: appModel.export.destinationPath,
            progress: appModel.export.progress,
            progressText: appModel.export.progressText
        )
    }

    /// Updates the active-export termination policy handler (e.g., when attaching a shell alert or custom sheet).
    public func setActiveExportTerminationHandler(_ handler: @escaping ActiveExportTerminationHandler) {
        activeExportTerminationHandler = handler
    }

    /// Returns the recent rolling stderr tail from the owned production ``ReaderWorker``, if present.
    public func recentWorkerStderr() async -> String {
        guard let managedBackend else { return "" }
        return await managedBackend.recentStderr
    }

    /// Number of active security-scoped resources currently held (internal diagnostic for tests).
    var activeSecurityScopeCount: Int {
        securityScopes.activeScopeCount
    }

    /// Whether a termination request or bounded shutdown task is currently executing.
    var hasInFlightTerminationOrShutdown: Bool {
        isShuttingDown || inFlightShutdownTask != nil || inFlightTerminationRequestTask != nil
    }

    /// Clears ``lastIntakeError``.
    public func dismissIntakeError() {
        lastIntakeError = nil
    }

    // MARK: - Startup, Retry & Bounded Shutdown

    /// Starts the session by bootstrapping ``AppModel`` (starting the worker, loading preferences
    /// and library recents, configuring playback, and opening any CLI or pre-bootstrap Finder document).
    ///
    /// Idempotent when already started and ready. If bootstrap previously failed, call ``retryWorker()``.
    public func start() async {
        guard !appModel.isShutDown, !isShuttingDown else { return }

        // Synchronously register any pre-ready Finder/drop URL on `appModel` before `bootstrap()`
        // begins draining `queuedOpenPath`.
        await flushPendingPreReadyOpenIfNeeded()

        guard !appModel.isShutDown, !isShuttingDown else { return }

        if hasStarted && appModel.bootstrapState.failureError != nil {
            return
        }
        hasStarted = true
        await appModel.bootstrap()
        await syncLaunchContextFromManagedBackend()
        if appModel.isWorkerReady {
            reconcileSecurityScopes()
        }
    }

    /// Retries bootstrapping the worker after a startup failure or mid-session worker crash.
    /// Automatically re-resolves backend launch configuration and drains any queued document.
    public func retryWorker() async {
        guard !appModel.isShutDown, !isShuttingDown else { return }

        await flushPendingPreReadyOpenIfNeeded()

        guard !appModel.isShutDown, !isShuttingDown else { return }
        hasStarted = true
        await appModel.retryBootstrap()
        await syncLaunchContextFromManagedBackend()
        if appModel.isWorkerReady {
            reconcileSecurityScopes()
        }
    }

    /// Evaluates active-export protection policy and, when allowed, executes bounded async shutdown.
    /// Used by ``ReaderTerminationCoordinator`` and ``ReaderApplicationDelegate``.
    public func requestTermination() async -> TerminationDecision {
        if let existingRequest = inFlightTerminationRequestTask {
            return await existingRequest.value
        }

        if let inFlight = inFlightShutdownTask {
            let outcome = await inFlight.value
            return .terminate(outcome)
        }

        if appModel.isShutDown {
            return .terminateNow
        }

        let task = Task<TerminationDecision, Never> { @MainActor [weak self] in
            guard let self else {
                return .terminateNow
            }
            defer {
                self.inFlightTerminationRequestTask = nil
            }
            if let inFlight = self.inFlightShutdownTask {
                let outcome = await inFlight.value
                return .terminate(outcome)
            }
            if self.appModel.isShutDown {
                return .terminateNow
            }

            if let exportContext = self.activeExportTerminationContext {
                let decision = await self.activeExportTerminationHandler(exportContext)
                if let inFlight = self.inFlightShutdownTask {
                    let outcome = await inFlight.value
                    return .terminate(outcome)
                }
                if self.appModel.isShutDown {
                    return .terminateNow
                }
                switch decision {
                case .cancelTermination:
                    if self.appModel.export.isProgressDismissed {
                        self.appModel.presentExportProgress()
                    }
                    return .cancel
                case .terminateAndAbortExport:
                    break
                }
            }

            let outcome = await self.shutdown(forceAbortActiveExport: true)
            return .terminate(outcome)
        }
        inFlightTerminationRequestTask = task
        return await task.value
    }

    /// Performs bounded async shutdown: stops audio playback, flushes pending preferences and
    /// reading position updates, and shuts down the worker subprocess before returning.
    ///
    /// When `forceAbortActiveExport` is `false` (the default) and a WAV export is currently active,
    /// shutdown is deferred honestly with ``ShutdownOutcome/deferredForActiveExport(_:)`` without
    /// stopping audio or killing the worker, and dismissed export progress is re-presented.
    @discardableResult
    public func shutdown(forceAbortActiveExport: Bool = false) async -> ShutdownOutcome {
        if let existingTask = inFlightShutdownTask {
            return await existingTask.value
        }

        if appModel.isShutDown {
            lastShutdownOutcome = .alreadyShutDown
            return .alreadyShutDown
        }

        if !forceAbortActiveExport, let exportContext = activeExportTerminationContext {
            if appModel.export.isProgressDismissed {
                appModel.presentExportProgress()
            }
            let deferred = ShutdownOutcome.deferredForActiveExport(exportContext)
            lastShutdownOutcome = deferred
            return deferred
        }

        let abortedActiveExport = appModel.export.isExporting
        isShuttingDown = true
        intakeGeneration &+= 1
        pendingPreReadyOpenPath = nil
        pendingPreReadyOpenGeneration = nil
        pendingScheduledOpenPath = nil
        pendingScheduledOpenGeneration = nil
        lastKnownActiveDocumentPath = nil
        pendingTasks.cancelAll()

        let task = Task<ShutdownOutcome, Never> { @MainActor [weak self] in
            guard let self else {
                return .alreadyShutDown
            }
            let outcome = await self.performBoundedShutdown(abortedActiveExport: abortedActiveExport)
            self.isShuttingDown = false
            self.inFlightShutdownTask = nil
            self.lastShutdownOutcome = outcome
            return outcome
        }
        inFlightShutdownTask = task
        return await task.value
    }

    /// Final safety cleanup invoked from `NSApplicationDelegate.applicationWillTerminate(_:)`.
    func handleApplicationWillTerminate() {
        intakeGeneration &+= 1
        pendingPreReadyOpenPath = nil
        pendingPreReadyOpenGeneration = nil
        pendingScheduledOpenPath = nil
        pendingScheduledOpenGeneration = nil
        lastKnownActiveDocumentPath = nil
        pendingTasks.cancelAll()
        securityScopes.releaseAll()
    }

    // MARK: - Document Intake (Finder, Direct, File Importer, SwiftUI Drops)

    /// Synchronous `@MainActor` entry point for macOS Finder `application(_:open:)` and SwiftUI `.onOpenURL`.
    ///
    /// Validates immediately and forwards the winning EPUB/PDF to ``AppModel`` (queued before
    /// bootstrap or coalesced into `AppModel`'s single-worker open loop after bootstrap).
    @discardableResult
    public func handleExternalOpenURLs(_ urls: [URL]) -> DocumentIntakeResult {
        dispatchURLsSynchronously(urls, source: .finderOpen)
    }

    /// Async variant of ``handleExternalOpenURLs(_:)`` that awaits ``AppModel/openDocument(path:)``.
    @discardableResult
    public func openExternalURLs(_ urls: [URL]) async -> DocumentIntakeResult {
        await processURLs(urls, source: .finderOpen)
    }

    /// Validates and opens a single local EPUB or PDF file URL.
    @discardableResult
    public func openDocument(
        url: URL,
        source: DocumentIntakeSource = .direct
    ) async -> DocumentIntakeResult {
        await processURLs([url], source: source)
    }

    /// Handles the completion result from SwiftUI `.fileImporter(..., allowsMultipleSelection: false)`.
    @discardableResult
    public func handleFileImporterResult(
        _ result: Result<URL, any Error>
    ) async -> DocumentIntakeResult {
        switch result {
        case let .success(url):
            return await processURLs([url], source: .fileImporter)
        case let .failure(error):
            return handleImporterFailure(error)
        }
    }

    /// Handles the completion result from SwiftUI `.fileImporter(..., allowsMultipleSelection: true)`.
    @discardableResult
    public func handleFileImporterResults(
        _ result: Result<[URL], any Error>
    ) async -> DocumentIntakeResult {
        switch result {
        case let .success(urls):
            if urls.isEmpty {
                return .cancelled
            }
            return await processURLs(urls, source: .fileImporter)
        case let .failure(error):
            return handleImporterFailure(error)
        }
    }

    /// Synchronous `@MainActor` handler for SwiftUI `.dropDestination(for: URL.self)`.
    ///
    /// Returns `true` when at least one dropped URL is a valid EPUB or PDF and was accepted.
    @discardableResult
    public func handleDroppedURLs(_ urls: [URL]) -> Bool {
        let result = dispatchURLsSynchronously(urls, source: .dragAndDrop)
        return result.isAccepted
    }

    /// Async variant of ``handleDroppedURLs(_:)`` returning the full ``DocumentIntakeResult``.
    @discardableResult
    public func openDroppedURLs(_ urls: [URL]) async -> DocumentIntakeResult {
        await processURLs(urls, source: .dragAndDrop)
    }

    /// Checks whether a SwiftUI `.onDrop` `[NSItemProvider]` batch can supply file URLs or documents.
    public static func canAcceptDrop(providers: [NSItemProvider]) -> Bool {
        DropItemProviderLoader.canAccept(providers)
    }

    /// Synchronous `@MainActor` handler for SwiftUI `.onDrop(of: ReaderDocumentTypes.dropContentTypes, ...)`.
    ///
    /// Returns `true` when at least one provider advertises a supported file-URL or document payload,
    /// then asynchronously loads URLs and routes them through ``openDroppedURLs(_:)``.
    @discardableResult
    public func handleDroppedItemProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !appModel.isShutDown, !isShuttingDown else {
            lastIntakeError = .sessionShutDown
            return false
        }
        guard !providers.isEmpty else {
            return false
        }
        guard Self.canAcceptDrop(providers: providers) else {
            lastIntakeError = .dropFailed(message: "Drop a local EPUB or PDF file to open it.")
            return false
        }

        intakeGeneration &+= 1
        let generation = intakeGeneration
        let registry = pendingTasks
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer {
                registry.clear(forKey: TaskKey.dropProviders, matchingToken: generation)
            }
            let urls = await DropItemProviderLoader.extractURLs(from: providers)
            guard let self,
                  self.intakeGeneration == generation,
                  !self.appModel.isShutDown,
                  !self.isShuttingDown
            else {
                return
            }
            if urls.isEmpty {
                self.lastIntakeError = .dropFailed(message: "Could not read a file URL from the dropped item.")
                return
            }
            _ = await self.processURLs(urls, source: .dragAndDrop, expectedGeneration: generation)
        }
        pendingTasks.set(task, token: generation, forKey: TaskKey.dropProviders)
        return true
    }

    /// Awaits any in-flight asynchronous intake or drop-provider task (useful in deterministic tests).
    public func waitForPendingIntake() async {
        if let dropTask = pendingTasks.task(forKey: TaskKey.dropProviders) {
            await dropTask.value
        }
        if let intakeTask = pendingTasks.task(forKey: TaskKey.intake) {
            await intakeTask.value
        }
    }

    // MARK: - Private Intake Implementation

    private func handleImporterFailure(_ error: any Error) -> DocumentIntakeResult {
        if Self.isUserCancellationError(error) {
            return .cancelled
        }
        let intakeError = DocumentIntakeError.importerFailed(message: error.localizedDescription)
        lastIntakeError = intakeError
        return .rejected(intakeError)
    }

    private func dispatchURLsSynchronously(
        _ urls: [URL],
        source: DocumentIntakeSource
    ) -> DocumentIntakeResult {
        guard !appModel.isShutDown, !isShuttingDown else {
            let error = DocumentIntakeError.sessionShutDown
            lastIntakeError = error
            return .rejected(error)
        }
        guard !urls.isEmpty else {
            return .cancelled
        }

        let validation = validator.validateBatch(urls)
        guard let acceptedURL = validation.acceptedURL else {
            let primaryError = validation.errors.first
                ?? .dropFailed(message: "Select a local EPUB or PDF file to open.")
            lastIntakeError = primaryError
            return .rejected(primaryError)
        }

        lastIntakeError = nil
        if source == .finderOpen {
            externalOpenAcceptedSequence &+= 1
        }

        if source == .finderOpen && isDuplicateExternalOpen(for: acceptedURL) {
            return .accepted(
                url: acceptedURL,
                skippedURLs: validation.skippedURLs,
                skippedErrors: validation.errors
            )
        }

        let originalURL = Self.originalScopedURL(for: acceptedURL, in: urls)
        intakeGeneration &+= 1
        let generation = intakeGeneration
        let acceptedPath = acceptedURL.path
        let registry = pendingTasks

        if !appModel.isWorkerReady {
            pendingPreReadyOpenPath = acceptedPath
            pendingPreReadyOpenGeneration = generation
            pendingScheduledOpenPath = nil
            pendingScheduledOpenGeneration = nil
            lastKnownActiveDocumentPath = nil
            securityScopes.acquireScope(for: originalURL)
            reconcileSecurityScopes()

            let task = Task<Void, Never> { @MainActor [weak self] in
                defer {
                    registry.clear(forKey: TaskKey.intake, matchingToken: generation)
                }
                guard let self,
                      !self.appModel.isShutDown,
                      !self.isShuttingDown
                else {
                    return
                }
                if self.consumedPreReadyGeneration == generation {
                    return
                }
                guard self.intakeGeneration == generation else {
                    self.reconcileSecurityScopes()
                    return
                }
                if !self.appModel.isWorkerReady {
                    await self.flushPendingPreReadyOpenIfNeeded()
                } else {
                    if self.pendingPreReadyOpenGeneration == generation {
                        self.pendingPreReadyOpenPath = nil
                        self.pendingPreReadyOpenGeneration = nil
                    }
                    await self.executeTrackedOpen(path: acceptedPath, originalURL: originalURL)
                }
            }
            pendingTasks.set(task, token: generation, forKey: TaskKey.intake)
        } else {
            pendingPreReadyOpenPath = nil
            pendingPreReadyOpenGeneration = nil
            pendingScheduledOpenPath = acceptedPath
            pendingScheduledOpenGeneration = generation
            securityScopes.acquireScope(for: originalURL)
            reconcileSecurityScopes()

            let task = Task<Void, Never> { @MainActor [weak self] in
                defer {
                    registry.clear(forKey: TaskKey.intake, matchingToken: generation)
                }
                guard let self else { return }
                if self.pendingScheduledOpenGeneration == generation {
                    self.pendingScheduledOpenPath = nil
                    self.pendingScheduledOpenGeneration = nil
                }
                guard self.intakeGeneration == generation,
                      !self.appModel.isShutDown,
                      !self.isShuttingDown
                else {
                    self.reconcileSecurityScopes()
                    return
                }
                await self.executeTrackedOpen(path: acceptedPath, originalURL: originalURL)
            }
            pendingTasks.set(task, token: generation, forKey: TaskKey.intake)
        }

        return .accepted(
            url: acceptedURL,
            skippedURLs: validation.skippedURLs,
            skippedErrors: validation.errors
        )
    }

    private func processURLs(
        _ urls: [URL],
        source: DocumentIntakeSource,
        expectedGeneration: UInt64? = nil
    ) async -> DocumentIntakeResult {
        guard !appModel.isShutDown, !isShuttingDown else {
            let error = DocumentIntakeError.sessionShutDown
            lastIntakeError = error
            return .rejected(error)
        }
        guard !urls.isEmpty else {
            return .cancelled
        }

        let validation = validator.validateBatch(urls)
        guard let acceptedURL = validation.acceptedURL else {
            let primaryError = validation.errors.first
                ?? .dropFailed(message: "Select a local EPUB or PDF file to open.")
            lastIntakeError = primaryError
            return .rejected(primaryError)
        }

        if let expectedGeneration, intakeGeneration != expectedGeneration {
            return .cancelled
        }

        lastIntakeError = nil
        if source == .finderOpen {
            externalOpenAcceptedSequence &+= 1
        }

        if source == .finderOpen && isDuplicateExternalOpen(for: acceptedURL) {
            return .accepted(
                url: acceptedURL,
                skippedURLs: validation.skippedURLs,
                skippedErrors: validation.errors
            )
        }

        let originalURL = Self.originalScopedURL(for: acceptedURL, in: urls)
        if expectedGeneration == nil {
            intakeGeneration &+= 1
        }
        let generation = intakeGeneration
        pendingScheduledOpenPath = nil
        pendingScheduledOpenGeneration = nil

        if !appModel.isWorkerReady {
            pendingPreReadyOpenPath = acceptedURL.path
            pendingPreReadyOpenGeneration = generation
            lastKnownActiveDocumentPath = nil
            securityScopes.acquireScope(for: originalURL)
            reconcileSecurityScopes()
            await appModel.openDocument(path: acceptedURL.path)
            if pendingPreReadyOpenGeneration == generation {
                pendingPreReadyOpenPath = nil
                pendingPreReadyOpenGeneration = nil
            }
            reconcileSecurityScopes()
        } else {
            pendingPreReadyOpenPath = nil
            pendingPreReadyOpenGeneration = nil
            await executeTrackedOpen(path: acceptedURL.path, originalURL: originalURL)
        }

        return .accepted(
            url: acceptedURL,
            skippedURLs: validation.skippedURLs,
            skippedErrors: validation.errors
        )
    }

    /// Synchronizes session bookkeeping before `services.lifecycle.start()` runs (whether
    /// initiated through `ReaderAppSession` or directly via `AppModel.bootstrap()` / `retryBootstrap()`).
    private func prepareForWorkerLifecycleStart() async {
        guard !appModel.isShutDown, !isShuttingDown else { return }
        hasStarted = true
        await flushPendingPreReadyOpenIfNeeded()
    }

    /// Flushes any synchronously recorded pre-ready external/dropped open path directly into
    /// `AppModel`'s queued open slot before `AppModel.bootstrap()` flips `isWorkerReady = true`.
    private func flushPendingPreReadyOpenIfNeeded() async {
        guard !appModel.isShutDown, !isShuttingDown, !appModel.isWorkerReady else {
            return
        }
        guard let pendingPath = pendingPreReadyOpenPath else {
            return
        }
        let generation = pendingPreReadyOpenGeneration
        pendingPreReadyOpenPath = nil
        pendingPreReadyOpenGeneration = nil
        consumedPreReadyGeneration = generation
        await appModel.openDocument(path: pendingPath)
        reconcileSecurityScopes()
    }

    private func beginInFlightOpenRPC(path: String) -> UInt64 {
        inFlightOpenTokenCounter &+= 1
        let token = inFlightOpenTokenCounter
        inFlightOpenPaths[token] = path
        lastIntakeError = nil
        return token
    }

    private func finishInFlightOpenRPC(
        token: UInt64,
        requestPath: String,
        expectedDocumentID: DocumentID,
        result: Result<OpenedDocument, any Error>
    ) {
        inFlightOpenPaths.removeValue(forKey: token)
        guard !appModel.isShutDown, !isShuttingDown else {
            return
        }

        switch result {
        case let .success(opened):
            let willCommitAsActive = appModel.isWorkerReady
                && !Task.isCancelled
                && opened.id == expectedDocumentID
            if willCommitAsActive {
                lastKnownActiveDocumentPath = opened.path
                let willClearOpeningPath = appModel.document.openingPath == requestPath
                reconcileSecurityScopes(
                    overrideActiveDocumentPath: opened.path,
                    excludingOpeningPath: willClearOpeningPath ? requestPath : nil
                )
            } else {
                reconcileSecurityScopes()
            }

        case let .failure(error):
            if error is CancellationError {
                return
            }
            if let readerError = error as? ReaderError {
                if case .workerTerminated = readerError {
                    // Worker crash preserves the previously active document in `AppModel.recoverableDocumentPath`
                    // so a subsequent retry can reopen it; avoid revoking its scope before retry.
                    return
                }
                if readerError == .cancelled {
                    return
                }
            }
            if appModel.document.activeDocument == nil {
                lastKnownActiveDocumentPath = nil
            }
            let shouldExcludeFailedOpeningPath = appModel.document.openingPath == requestPath
            reconcileSecurityScopes(
                excludingOpeningPath: shouldExcludeFailedOpeningPath ? requestPath : nil
            )
        }
    }

    private func startObservingAppModel() {
        guard !appModel.isShutDown, !isShuttingDown else { return }
        withObservationTracking {
            _ = appModel.document.activeDocument?.id
            _ = appModel.document.activeDocument?.path
            _ = appModel.document.openingPath
            _ = appModel.document.queuedOpenPath
            _ = appModel.isWorkerReady
            _ = appModel.bootstrapState
        } onChange: { [weak self] in
            Task<Void, Never> { @MainActor [weak self] in
                guard let self, !self.appModel.isShutDown, !self.isShuttingDown else {
                    return
                }
                self.handleObservedAppModelChange()
                self.startObservingAppModel()
            }
        }
    }

    private func handleObservedAppModelChange() {
        guard !appModel.isShutDown, !isShuttingDown else { return }

        let currentActiveDocumentID = appModel.document.activeDocument?.id
        let activeDocumentIDChanged = currentActiveDocumentID != lastObservedActiveDocumentID
        lastObservedActiveDocumentID = currentActiveDocumentID

        if appModel.document.openingPath != nil || (activeDocumentIDChanged && currentActiveDocumentID != nil) {
            lastIntakeError = nil
        }

        if let activePath = appModel.document.activeDocument?.path {
            lastKnownActiveDocumentPath = activePath
        } else if appModel.isWorkerReady
            && appModel.document.openingPath == nil
            && appModel.document.queuedOpenPath == nil
            && pendingPreReadyOpenPath == nil
            && pendingScheduledOpenPath == nil
            && inFlightOpenPaths.isEmpty
        {
            lastKnownActiveDocumentPath = nil
        }

        if pendingPreReadyOpenPath != nil || appModel.document.queuedOpenPath != nil {
            lastKnownActiveDocumentPath = nil
        }

        if appModel.isWorkerReady || pendingPreReadyOpenPath != nil || appModel.document.queuedOpenPath != nil {
            reconcileSecurityScopes()
        }
    }

    private func executeTrackedOpen(path: String, originalURL: URL) async {
        inFlightOpenTokenCounter &+= 1
        let token = inFlightOpenTokenCounter
        inFlightOpenPaths[token] = path
        securityScopes.acquireScope(for: originalURL)
        reconcileSecurityScopes()
        defer {
            inFlightOpenPaths.removeValue(forKey: token)
            reconcileSecurityScopes()
        }
        await appModel.openDocument(path: path)
    }

    private func reconcileSecurityScopes(
        overrideActiveDocumentPath: String? = nil,
        excludingOpeningPath: String? = nil
    ) {
        guard !appModel.isShutDown, !isShuttingDown else { return }
        var keepPaths: Set<String> = []
        if let activePath = overrideActiveDocumentPath ?? appModel.document.activeDocument?.path {
            keepPaths.insert(activePath)
        }
        if let openingPath = appModel.document.openingPath, openingPath != excludingOpeningPath {
            keepPaths.insert(openingPath)
        }
        if let pendingPreReady = pendingPreReadyOpenPath {
            // A pending pre-ready open supersedes any earlier CLI, queued, or crash-recoverable open path.
            keepPaths.insert(pendingPreReady)
        } else if let queuedPath = appModel.document.queuedOpenPath {
            keepPaths.insert(queuedPath)
        } else if !appModel.isWorkerReady, let recoverablePath = lastKnownActiveDocumentPath {
            // Preserve the previously active document's scope across a mid-session worker crash
            // until either retry reopens it or a newer open supersedes it.
            keepPaths.insert(recoverablePath)
        }
        if let scheduledPath = pendingScheduledOpenPath {
            keepPaths.insert(scheduledPath)
        }
        for inFlightPath in inFlightOpenPaths.values {
            keepPaths.insert(inFlightPath)
        }
        securityScopes.reconcile(keepingPaths: keepPaths)
    }

    private func isDuplicateExternalOpen(for url: URL) -> Bool {
        if !appModel.isWorkerReady {
            if let target = pendingPreReadyOpenPath ?? appModel.document.queuedOpenPath {
                return pathsMatchCanonically(url, path: target)
            }
            return false
        }

        if let scheduledPath = pendingScheduledOpenPath {
            return pathsMatchCanonically(url, path: scheduledPath)
        }

        if appModel.document.isOpening, let openingPath = appModel.document.openingPath {
            return pathsMatchCanonically(url, path: openingPath)
        }

        if let queuedPath = appModel.document.queuedOpenPath {
            return pathsMatchCanonically(url, path: queuedPath)
        }

        if let activePath = appModel.document.activeDocument?.path {
            return pathsMatchCanonically(url, path: activePath)
        }

        return false
    }

    private func pathsMatchCanonically(_ url: URL, path: String) -> Bool {
        let candidateStandardized = url.standardizedFileURL.path
        let targetStandardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if candidateStandardized == targetStandardized {
            return true
        }

        let trackedTargetPaths = securityScopes.knownMatchPaths(for: targetStandardized)
        if trackedTargetPaths.contains(candidateStandardized) {
            return true
        }
        let trackedCandidatePaths = securityScopes.knownMatchPaths(for: candidateStandardized)
        if !trackedCandidatePaths.isDisjoint(with: trackedTargetPaths) {
            return true
        }

        let candidateResolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let targetResolved = URL(fileURLWithPath: targetStandardized).resolvingSymlinksInPath().standardizedFileURL.path
        return candidateResolved == targetResolved
            || trackedTargetPaths.contains(candidateResolved)
            || trackedCandidatePaths.contains(targetResolved)
    }

    private static func originalScopedURL(for acceptedURL: URL, in rawURLs: [URL]) -> URL {
        let targetPath = acceptedURL.standardizedFileURL.path
        if let matched = rawURLs.first(where: { $0.isFileURL && $0.standardizedFileURL.path == targetPath }) {
            return matched
        }
        return acceptedURL
    }

    private func syncLaunchContextFromManagedBackend() async {
        guard let managedBackend else { return }
        let updatedConfig = await managedBackend.resolvedWorkerConfiguration
        if updatedConfig != launchContext.workerConfiguration {
            launchContext = launchContext.updatingWorkerConfiguration(updatedConfig)
        }
    }

    private static func isUserCancellationError(_ error: any Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let readerError = error as? ReaderError, readerError == .cancelled {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.userCancelled.rawValue {
            return true
        }
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }
        return false
    }

    // MARK: - Private Bounded Shutdown

    private enum RaceResult: Sendable {
        case completed
        case timedOut
    }

    private func performBoundedShutdown(abortedActiveExport: Bool) async -> ShutdownOutcome {
        let shutdownTask = Task<Void, Never> { @MainActor [appModel] in
            await appModel.shutdown()
        }

        let primaryResult = await Self.raceTask(
            shutdownTask,
            againstTimeout: effectiveShutdownTimeout,
            sleep: { [time = services.time] duration in
                try await time.sleep(for: duration)
            }
        )

        switch primaryResult {
        case .completed:
            securityScopes.releaseAll()
            return .completed(abortedActiveExport: abortedActiveExport)

        case .timedOut:
            shutdownTask.cancel()

            // Best-effort bounded fallback using the injected clock:
            // 1. Stop audio playback first within its own bounded slice so audio cannot starve
            //    worker subprocess signal escalation.
            let playbackStopTask = Task<Void, Never> { [services] in
                await services.playback.stop()
            }
            _ = await Self.raceTask(
                playbackStopTask,
                againstTimeout: Self.fallbackPlaybackStopTimeout,
                sleep: { [time = services.time] duration in
                    try await time.sleep(for: duration)
                }
            )
            playbackStopTask.cancel()

            // 2. Stop the worker subprocess with enough budget for ReaderWorker's full
            //    graceful (stdin EOF) -> SIGTERM -> SIGKILL + reap escalation sequence.
            let workerStopTask = Task<Void, Never> { [services] in
                await services.lifecycle.stop()
            }
            _ = await Self.raceTask(
                workerStopTask,
                againstTimeout: fallbackWorkerStopTimeout,
                sleep: { [time = services.time] duration in
                    try await time.sleep(for: duration)
                }
            )
            workerStopTask.cancel()

            securityScopes.releaseAll()
            return .timedOut(abortedActiveExport: abortedActiveExport)
        }
    }

    private var effectiveShutdownTimeout: Duration {
        if let explicitShutdownTimeout {
            return explicitShutdownTimeout
        }
        let workerGraceful = launchContext.workerConfiguration.gracefulShutdownTimeout
        if workerGraceful > .zero {
            return max(Self.defaultShutdownTimeout, workerGraceful + .seconds(2))
        }
        return Self.defaultShutdownTimeout
    }

    private var fallbackWorkerStopTimeout: Duration {
        let config = launchContext.workerConfiguration
        let graceful = config.gracefulShutdownTimeout > .zero ? config.gracefulShutdownTimeout : .zero
        let escalation = config.terminateEscalationTimeout > .zero ? config.terminateEscalationTimeout : .zero
        // Exceed ReaderWorker's full EOF -> SIGTERM -> SIGKILL + 500ms reap sequence plus margin.
        let computed = graceful + escalation + .seconds(1)
        return max(computed, Self.minimumFallbackWorkerStopTimeout)
    }

    private static func raceTask(
        _ target: Task<Void, Never>,
        againstTimeout timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> RaceResult {
        if timeout <= .zero {
            return .timedOut
        }

        let slot = OneShotRaceSlot<RaceResult>()
        let completionWatcher = Task {
            await target.value
            slot.resolve(.completed)
        }
        let timeoutWatcher = Task {
            do {
                try await sleep(timeout)
                slot.resolve(.timedOut)
            } catch {
                // Cancelled when `target` completed within the budget.
            }
        }

        let outcome = await withCheckedContinuation { continuation in
            slot.arm(continuation)
        }

        completionWatcher.cancel()
        timeoutWatcher.cancel()
        return outcome
    }

    private enum TaskKey {
        static let intake = "intake"
        static let dropProviders = "dropProviders"
    }
}

/// Lock-protected one-shot continuation slot preventing Swift TaskGroup stalls when a raced task
/// ignores cancellation.
private final class OneShotRaceSlot<Value: Sendable>: Sendable {
    private enum State {
        case pending
        case armed(CheckedContinuation<Value, Never>)
        case resolved(Value)
        case finished
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

    func arm(_ continuation: CheckedContinuation<Value, Never>) {
        let immediate: Value? = state.withLock { current in
            switch current {
            case .pending:
                current = .armed(continuation)
                return nil
            case let .resolved(value):
                current = .finished
                return value
            case .armed, .finished:
                return nil
            }
        }
        if let immediate {
            continuation.resume(returning: immediate)
        }
    }

    func resolve(_ value: Value) {
        let continuation: CheckedContinuation<Value, Never>? = state.withLock { current in
            switch current {
            case .pending:
                current = .resolved(value)
                return nil
            case let .armed(cont):
                current = .finished
                return cont
            case .resolved, .finished:
                return nil
            }
        }
        continuation?.resume(returning: value)
    }
}

/// Lock-protected task table enabling `@MainActor` ``ReaderAppSession`` to cancel transient intake
/// tasks safely from `nonisolated deinit` under Swift 6 strict concurrency while pruning finished
/// tasks immediately so captured payloads (such as `NSItemProvider` arrays) are released promptly.
private final class SessionTaskRegistry: Sendable {
    private struct Entry {
        let token: UInt64
        let task: Task<Void, Never>
    }

    private let tasks = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

    init() {}

    func set(_ task: Task<Void, Never>, token: UInt64, forKey key: String) {
        let previous = tasks.withLock { table -> Task<Void, Never>? in
            let old = table[key]?.task
            table[key] = Entry(token: token, task: task)
            return old
        }
        previous?.cancel()
    }

    func clear(forKey key: String, matchingToken token: UInt64) {
        tasks.withLock { table in
            if table[key]?.token == token {
                table.removeValue(forKey: key)
            }
        }
    }

    func task(forKey key: String) -> Task<Void, Never>? {
        tasks.withLock { $0[key]?.task }
    }

    func cancelAll() {
        let all = tasks.withLock { table -> [Task<Void, Never>] in
            let values = table.values.map(\.task)
            table.removeAll(keepingCapacity: false)
            return values
        }
        for task in all {
            task.cancel()
        }
    }
}

/// Weak `@MainActor` indirection allowing session service proxies to coordinate with
/// ``ReaderAppSession`` without creating retain cycles.
@MainActor
private final class WeakSessionHook {
    weak var session: ReaderAppSession?
}

/// Thin `WorkerLifecycleServicing` proxy ensuring direct `AppModel.bootstrap()` and
/// `AppModel.retryBootstrap()` calls flush pending pre-ready external opens and synchronize
/// ``ReaderAppSession/launchContext`` with ``ManagedReaderWorkerBackend``.
private final class SessionLifecycleProxy: WorkerLifecycleServicing, @unchecked Sendable {
    private let base: any WorkerLifecycleServicing
    private let onBeforeStart: @MainActor @Sendable () async -> Void
    private let onAfterStart: @MainActor @Sendable () async -> Void
    private let onBeforeInitialize: @MainActor @Sendable () async -> Void

    init(
        base: any WorkerLifecycleServicing,
        onBeforeStart: @escaping @MainActor @Sendable () async -> Void,
        onAfterStart: @escaping @MainActor @Sendable () async -> Void,
        onBeforeInitialize: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.base = base
        self.onBeforeStart = onBeforeStart
        self.onAfterStart = onAfterStart
        self.onBeforeInitialize = onBeforeInitialize
    }

    @MainActor
    func start() async throws {
        await onBeforeStart()
        do {
            try await base.start()
            await onAfterStart()
        } catch {
            await onAfterStart()
            throw error
        }
    }

    @MainActor
    func initialize() async throws -> InitResult {
        await onBeforeInitialize()
        return try await base.initialize()
    }

    func stop() async {
        await base.stop()
    }
}

/// Thin `DocumentServicing` proxy that brackets every worker `openDocument` RPC with in-flight
/// security-scope protection and post-open reconciliation, including pre-bootstrap drains,
/// crash-recovery reopens, and direct `AppModel.openDocument(...)` calls.
private final class SessionDocumentProxy: DocumentServicing, @unchecked Sendable {
    private let base: any DocumentServicing
    private let onBeginOpen: @MainActor @Sendable (String) -> UInt64?
    private let onFinishOpen:
        @MainActor @Sendable (UInt64, String, DocumentID, Result<OpenedDocument, any Error>) -> Void

    init(
        base: any DocumentServicing,
        onBeginOpen: @escaping @MainActor @Sendable (String) -> UInt64?,
        onFinishOpen: @escaping @MainActor @Sendable (UInt64, String, DocumentID, Result<OpenedDocument, any Error>) -> Void
    ) {
        self.base = base
        self.onBeginOpen = onBeginOpen
        self.onFinishOpen = onFinishOpen
    }

    @MainActor
    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        let token = onBeginOpen(request.path)
        do {
            let opened = try await base.openDocument(request)
            if let token {
                onFinishOpen(token, request.path, request.document, .success(opened))
            }
            return opened
        } catch {
            if let token {
                onFinishOpen(token, request.path, request.document, .failure(error))
            }
            throw error
        }
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        try await base.searchDocument(request)
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        try await base.renderPage(request)
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        try await base.runOCR(request)
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        try await base.chunkSelection(request)
    }
}

/// Thin `AudioPlaybackServicing` proxy that flushes pending pre-ready external opens on `@MainActor`
/// at `AppModel.bootstrap()`'s final suspension point (`events()`) without altering playback semantics.
private final class SessionPlaybackProxy: AudioPlaybackServicing, @unchecked Sendable {
    private let base: any AudioPlaybackServicing
    private let onBeforeEventsDelivered: @MainActor @Sendable () async -> Void

    init(
        base: any AudioPlaybackServicing,
        onBeforeEventsDelivered: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.base = base
        self.onBeforeEventsDelivered = onBeforeEventsDelivered
    }

    var supportsLiveRate: Bool {
        get async { await base.supportsLiveRate }
    }

    var state: PlaybackState {
        get async { await base.state }
    }

    @MainActor
    func events() async -> AsyncStream<PlaybackEvent> {
        let stream = await base.events()
        await onBeforeEventsDelivered()
        return stream
    }

    func play(_ request: SynthesizeSpeechRequest) async {
        await base.play(request)
    }

    func prefetch(_ request: SynthesizeSpeechRequest) async {
        await base.prefetch(request)
    }

    func togglePlayPause() async {
        await base.togglePlayPause()
    }

    func stop() async {
        await base.stop()
    }

    func setVolume(_ volume: Double) async {
        await base.setVolume(volume)
    }

    func setRate(_ rate: Double) async {
        await base.setRate(rate)
    }

    func clearCache() async {
        await base.clearCache()
    }
}

/// Production ``ReaderBackendServicing`` supervisor wrapping ``ReaderWorker`` so startup and
/// retry always re-resolve ``ReaderLaunchOptions`` through ``ReaderLaunchResolver`` and never
/// delegate into `BackendLocator.resolveLaunch` with `backendDirectory == nil`.
private actor ManagedReaderWorkerBackend: ReaderBackendServicing {
    private static let missingBackendDetail =
        "Could not start the reader backend. Run ./setup.sh first. Could not locate the backend directory containing desktop_reader/worker.py."

    private let launchOptions: ReaderLaunchOptions
    private let onStderr: (@Sendable (String) -> Void)?
    private var currentConfiguration: WorkerConfiguration
    private var currentWorker: ReaderWorker?
    private var lastStderrTail: String = ""

    init(
        launchOptions: ReaderLaunchOptions,
        initialConfiguration: WorkerConfiguration,
        onStderr: (@Sendable (String) -> Void)?
    ) {
        self.launchOptions = launchOptions
        self.currentConfiguration = initialConfiguration
        self.onStderr = onStderr
    }

    var resolvedWorkerConfiguration: WorkerConfiguration {
        currentConfiguration
    }

    var recentStderr: String {
        get async {
            if let currentWorker {
                return await currentWorker.recentStderr
            }
            return lastStderrTail
        }
    }

    // MARK: - WorkerLifecycleServicing

    func start() async throws {
        if let currentWorker, await currentWorker.isRunning {
            return
        }

        let resolvedConfig = ReaderLaunchResolver.resolveWorkerConfiguration(options: launchOptions)
        currentConfiguration = resolvedConfig

        guard resolvedConfig.backendDirectory != nil else {
            if let existing = currentWorker {
                lastStderrTail = await existing.recentStderr
                await existing.stop()
                currentWorker = nil
            }
            throw ReaderError.workerTerminated(detail: Self.missingBackendDetail)
        }

        let worker: ReaderWorker
        if let existing = currentWorker, existing.configuration == resolvedConfig {
            worker = existing
        } else {
            if let existing = currentWorker {
                lastStderrTail = await existing.recentStderr
                await existing.stop()
            }
            let created = ReaderWorker(configuration: resolvedConfig, onStderr: onStderr)
            currentWorker = created
            worker = created
        }

        try await worker.start()
    }

    func initialize() async throws -> InitResult {
        try await activeWorker().initialize()
    }

    func stop() async {
        if let worker = currentWorker {
            await worker.stop()
            lastStderrTail = await worker.recentStderr
        }
    }

    // MARK: - DocumentServicing

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        try await activeWorker().openDocument(request)
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        try await activeWorker().searchDocument(request)
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        try await activeWorker().renderPage(request)
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        try await activeWorker().runOCR(request)
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        try await activeWorker().chunkSelection(request)
    }

    // MARK: - LibraryServicing

    func updatePreferences(_ patch: PreferencesPatch) async throws {
        try await activeWorker().updatePreferences(patch)
    }

    func updatePosition(_ request: UpdatePositionRequest) async throws {
        try await activeWorker().updatePosition(request)
    }

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        try await activeWorker().removeRecent(request)
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        try await activeWorker().addBookmark(request)
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        try await activeWorker().removeBookmark(request)
    }

    // MARK: - SpeechServicing & ModelManagementServicing

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        try await activeWorker().synthesize(request)
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        try await activeWorker().listSpeechModels(request)
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        try await activeWorker().configureSpeech(request, onProgress: onProgress)
    }

    // MARK: - AudioExportServicing

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        try await activeWorker().exportAudio(request, onProgress: onProgress)
    }

    private func activeWorker() throws(ReaderError) -> ReaderWorker {
        guard let currentWorker else {
            throw .workerTerminated(detail: Self.missingBackendDetail)
        }
        return currentWorker
    }
}
