import Foundation
import Observation
import ReaderCore
import ReaderState

/// Asynchronous file-existence probe executed off the main actor to detect missing recent documents.
public typealias LibraryFileExistenceProbe = @Sendable (String) async -> Bool

/// Error domains tracked independently by ``ReaderLibraryController`` so dismissing or starting
/// an operation in one domain never resurrects or masks errors in another domain.
public enum LibraryErrorDomain: Hashable, Sendable {
    case bootstrap
    case open
    case library
}

/// Thread-safe handle allowing `@MainActor` monitors to cancel in-flight tasks safely from `nonisolated deinit`.
private final class TaskCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(with newTask: Task<Void, Never>?) {
        let previous: Task<Void, Never>?
        lock.lock()
        previous = task
        task = newTask
        lock.unlock()
        previous?.cancel()
    }

    func clear(ifMatching expected: Task<Void, Never>) {
        lock.lock()
        if task == expected {
            task = nil
        }
        lock.unlock()
    }

    func cancel() {
        replace(with: nil)
    }
}

/// Thread-safe bitset recording which library-domain observation tracks fired synchronously
/// inside `withObservationTracking`'s `onChange` callback before the MainActor reconciliation task runs.
private final class LibraryObservationSignalBox: @unchecked Sendable {
    struct Signals: Sendable {
        var libraryErrorFired: Bool = false
        var bookmarkMutationFired: Bool = false
        var recentMutationFired: Bool = false
    }

    private let lock = NSLock()
    private var signals = Signals()

    func markLibraryError() {
        lock.lock()
        signals.libraryErrorFired = true
        lock.unlock()
    }

    func markBookmarkMutation() {
        lock.lock()
        signals.bookmarkMutationFired = true
        lock.unlock()
    }

    func markRecentMutation() {
        lock.lock()
        signals.recentMutationFired = true
        lock.unlock()
    }

    func consume() -> Signals {
        lock.lock()
        let snapshot = signals
        signals = Signals()
        lock.unlock()
        return snapshot
    }

    func reset() {
        lock.lock()
        signals = Signals()
        lock.unlock()
    }
}

/// Non-blocking asynchronous missing-file detector for recent library documents.
///
/// Runs file-existence probes off the main actor, propagates structured cancellation into
/// detached probes, coalesces repeated path lists, discards stale probe results via monotonic
/// generation tracking, and cancels in-flight work cleanly on update or deallocation without
/// ever blocking SwiftUI view rendering.
@MainActor
@Observable
public final class LibraryFileAvailabilityMonitor {
    public private(set) var unavailablePaths: Set<String> = []
    public private(set) var isChecking: Bool = false

    @ObservationIgnored private let probe: LibraryFileExistenceProbe
    @ObservationIgnored private let activeTask = TaskCancellationBox()
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var monitoredPathSet: Set<String> = []
    @ObservationIgnored private var monitoredPathsOrdered: [String] = []

    /// Default live probe that checks local filesystem presence on a `.utility` detached task
    /// while propagating structured cancellation from the caller.
    public static let defaultFileExistenceProbe: LibraryFileExistenceProbe = { path in
        let detached = Task.detached(priority: .utility) { () -> Bool in
            guard !Task.isCancelled else { return true }
            return FileManager.default.fileExists(atPath: path)
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    public init(probe: @escaping LibraryFileExistenceProbe = LibraryFileAvailabilityMonitor.defaultFileExistenceProbe) {
        self.probe = probe
    }

    deinit {
        activeTask.cancel()
    }

    /// Updates the set of monitored recent document paths and starts an asynchronous background
    /// check whenever the set changes (or immediately when `forceRefresh` is `true`).
    public func updateMonitoredPaths(_ paths: [String], forceRefresh: Bool = false) {
        let normalized = Self.deduplicatedNonEmpty(paths)
        let nextSet = Set(normalized)

        if !forceRefresh && nextSet == monitoredPathSet {
            return
        }

        monitoredPathSet = nextSet
        monitoredPathsOrdered = normalized
        unavailablePaths.formIntersection(nextSet)

        generation &+= 1
        let currentGeneration = generation

        guard !normalized.isEmpty else {
            activeTask.cancel()
            isChecking = false
            return
        }

        isChecking = true
        let probeClosure = probe

        let task = Task<Void, Never> { @MainActor [weak self] in
            let missing = await Self.probeMissingPaths(normalized, using: probeClosure)
            guard let self, self.generation == currentGeneration else {
                return
            }
            if Task.isCancelled {
                self.isChecking = false
                return
            }
            self.unavailablePaths = missing
            self.isChecking = false
        }
        activeTask.replace(with: task)
    }

    /// Re-checks all currently monitored paths asynchronously.
    public func refresh() {
        updateMonitoredPaths(monitoredPathsOrdered, forceRefresh: true)
    }

    /// Awaits a fresh asynchronous availability check for `paths`, primarily useful for
    /// deterministic integration testing and explicit shell refreshes.
    public func checkAvailability(for paths: [String]) async {
        let normalized = Self.deduplicatedNonEmpty(paths)
        let nextSet = Set(normalized)

        monitoredPathSet = nextSet
        monitoredPathsOrdered = normalized
        unavailablePaths.formIntersection(nextSet)

        generation &+= 1
        let currentGeneration = generation

        guard !normalized.isEmpty else {
            activeTask.cancel()
            isChecking = false
            return
        }

        isChecking = true
        let probeClosure = probe

        let task = Task<Void, Never> { @MainActor [weak self] in
            let missing = await Self.probeMissingPaths(normalized, using: probeClosure)
            guard let self, self.generation == currentGeneration else {
                return
            }
            if Task.isCancelled {
                self.isChecking = false
                return
            }
            self.unavailablePaths = missing
            self.isChecking = false
        }
        activeTask.replace(with: task)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        activeTask.clear(ifMatching: task)
    }

    /// Cancels any in-flight background file probe.
    public func cancel() {
        generation &+= 1
        activeTask.cancel()
        isChecking = false
    }

    private nonisolated static func probeMissingPaths(
        _ paths: [String],
        using probe: @escaping LibraryFileExistenceProbe
    ) async -> Set<String> {
        let detached = Task.detached(priority: .utility) { () -> Set<String> in
            var missing: Set<String> = []
            for path in paths {
                if Task.isCancelled {
                    return missing
                }
                let exists = await probe(path)
                if Task.isCancelled {
                    return missing
                }
                if !exists {
                    missing.insert(path)
                }
            }
            return missing
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    private static func deduplicatedNonEmpty(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(paths.count)
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}

/// Shared UI-presentation controller coordinating transient library view state that does not belong
/// in ``AppModel``: asynchronous missing-file detection, per-row in-flight removal indicators,
/// bounded in-memory cover image caching for recently opened documents, `Observation`-backed
/// open-path tracking, and per-domain inline error banner dismissal/retry context.
///
/// A single instance may be shared by the enclosing shell across ``ReaderWelcomeView`` and
/// ``ReaderSidebarView`` so both surfaces share availability probes, observation tracking,
/// and cached covers.
@MainActor
@Observable
public final class ReaderLibraryController {
    private static let maxCachedCovers = LibraryEntry.maxRecentEntries

    public let availabilityMonitor: LibraryFileAvailabilityMonitor

    public private(set) var removingDocumentPaths: Set<String> = []
    public private(set) var coverImagesByPath: [String: Data] = [:]
    public private(set) var lastAttemptedOpenPath: String?
    public private(set) var lastFailedRemovalPath: String?
    public private(set) var dismissedBootstrapError: ReaderError?
    public private(set) var dismissedOpenError: ReaderError?
    public private(set) var dismissedLibraryError: ReaderError?

    private(set) var latestBannerErrorDomain: LibraryErrorDomain?
    private(set) var libraryErrorOriginatedFromBookmark: Bool = false

    @ObservationIgnored private var coverCacheOrder: [String] = []
    @ObservationIgnored private var lastAttemptedOpenDocumentID: DocumentID?
    @ObservationIgnored private var hasRecordedOpenDocumentID: Bool = false
    @ObservationIgnored private var isAwaitingOpenOutcome: Bool = false

    @ObservationIgnored private weak var observedModel: AppModel?
    @ObservationIgnored private var lastAttachedModelIdentifier: ObjectIdentifier?
    @ObservationIgnored private var observationGeneration: UInt64 = 0
    @ObservationIgnored private let openAttemptObservationTaskBox = TaskCancellationBox()
    @ObservationIgnored private let activeDocumentObservationTaskBox = TaskCancellationBox()
    @ObservationIgnored private let libraryObservationTaskBox = TaskCancellationBox()
    @ObservationIgnored private let libraryObservationSignals = LibraryObservationSignalBox()
    @ObservationIgnored private var lastObservedDocumentID: DocumentID?
    @ObservationIgnored private var lastObservedOpeningPath: String?
    @ObservationIgnored private var lastObservedOpenError: ReaderError?
    @ObservationIgnored private var lastObservedLibraryError: ReaderError?
    @ObservationIgnored private var wasMutatingBookmarks: Bool = false
    @ObservationIgnored private var wasMutatingRecent: Bool = false

    public init(
        availabilityMonitor: LibraryFileAvailabilityMonitor = LibraryFileAvailabilityMonitor()
    ) {
        self.availabilityMonitor = availabilityMonitor
    }

    public convenience init(fileExistenceProbe: @escaping LibraryFileExistenceProbe) {
        self.init(availabilityMonitor: LibraryFileAvailabilityMonitor(probe: fileExistenceProbe))
    }

    deinit {
        openAttemptObservationTaskBox.cancel()
        activeDocumentObservationTaskBox.cancel()
        libraryObservationTaskBox.cancel()
    }

    public var unavailableDocumentPaths: Set<String> {
        availabilityMonitor.unavailablePaths
    }

    /// Attaches live `Observation` tracking to `model` so external document opens, open successes,
    /// open failures, and bookmark-vs-library error origins are tracked reliably regardless of
    /// which sidebar section is currently visible.
    ///
    /// Re-attaching to the same `AppModel` instance is a no-op; switching from a previous
    /// `AppModel` instance to a distinct instance resets transient per-session state first.
    public func attach(to model: AppModel) {
        if observedModel === model {
            return
        }
        let modelIdentifier = ObjectIdentifier(model)
        let isSwitchingModels = observedModel != nil
            || (lastAttachedModelIdentifier != nil && lastAttachedModelIdentifier != modelIdentifier)
        detach()
        if isSwitchingModels {
            resetTransientSessionState()
        }
        observedModel = model
        lastAttachedModelIdentifier = modelIdentifier
        lastObservedDocumentID = model.document.activeDocument?.id
        lastObservedOpeningPath = model.document.openingPath
        lastObservedOpenError = model.document.openError
        lastObservedLibraryError = model.library.error
        wasMutatingBookmarks = model.library.isMutatingBookmarks
        wasMutatingRecent = model.library.isMutatingRecent

        if let existingLibraryError = model.library.error,
           ReaderLibraryAdapter.isBookmarkError(existingLibraryError) {
            libraryErrorOriginatedFromBookmark = true
        }

        if let openingPath = model.document.openingPath {
            recordOpeningPath(openingPath, activeDocumentID: model.document.activeDocument?.id)
        }
        syncActiveDocumentCover(from: model.document.activeDocument)

        let currentGeneration = observationGeneration
        registerOpenAttemptObservation(for: model, generation: currentGeneration)
        registerActiveDocumentObservation(for: model, generation: currentGeneration)
        registerLibraryObservation(for: model, generation: currentGeneration)
    }

    /// Detaches any active `Observation` tracking from the previously attached ``AppModel``.
    public func detach() {
        observationGeneration &+= 1
        openAttemptObservationTaskBox.cancel()
        activeDocumentObservationTaskBox.cancel()
        libraryObservationTaskBox.cancel()
        libraryObservationSignals.reset()
        observedModel = nil
        lastObservedDocumentID = nil
        lastObservedOpeningPath = nil
        lastObservedOpenError = nil
        lastObservedLibraryError = nil
        wasMutatingBookmarks = false
        wasMutatingRecent = false
    }

    private func resetTransientSessionState() {
        lastAttemptedOpenPath = nil
        lastAttemptedOpenDocumentID = nil
        hasRecordedOpenDocumentID = false
        isAwaitingOpenOutcome = false
        lastFailedRemovalPath = nil
        removingDocumentPaths.removeAll()
        latestBannerErrorDomain = nil
        libraryErrorOriginatedFromBookmark = false
        dismissedBootstrapError = nil
        dismissedOpenError = nil
        dismissedLibraryError = nil
    }

    /// Schedules asynchronous missing-file detection for the current recent paths and prunes
    /// stale cover cache entries no longer referenced by recents or the active document.
    public func syncRecentPaths(
        _ recentPaths: [String],
        activeDocumentPath: String? = nil
    ) {
        availabilityMonitor.updateMonitoredPaths(recentPaths)

        var retained = Set(recentPaths)
        if let activeDocumentPath {
            retained.insert(activeDocumentPath)
        }
        if !coverImagesByPath.isEmpty {
            let obsolete = coverImagesByPath.keys.filter { !retained.contains($0) }
            for path in obsolete {
                coverImagesByPath.removeValue(forKey: path)
            }
            if !obsolete.isEmpty {
                coverCacheOrder.removeAll { !retained.contains($0) }
            }
        }
        if let failedRemoval = lastFailedRemovalPath, !retained.contains(failedRemoval) {
            lastFailedRemovalPath = nil
        }
    }

    /// Caches valid cover image data from the currently opened document for reuse in recent lists.
    public func syncActiveDocumentCover(from document: OpenedDocument?) {
        guard let document,
              let coverData = document.coverImageData,
              !coverData.isEmpty else {
            return
        }
        recordCover(coverData, forPath: document.path)
    }

    /// Records cover image bytes for a document path within the bounded in-memory cache.
    public func recordCover(_ data: Data, forPath path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !data.isEmpty else { return }

        if coverImagesByPath[trimmed] == data {
            return
        }
        coverImagesByPath[trimmed] = data
        coverCacheOrder.removeAll { $0 == trimmed }
        coverCacheOrder.append(trimmed)

        while coverCacheOrder.count > Self.maxCachedCovers {
            let evicted = coverCacheOrder.removeFirst()
            coverImagesByPath.removeValue(forKey: evicted)
        }
    }

    /// Records a path that started opening (whether initiated from library UI or external picker)
    /// so transient open failures can offer a truthful Retry action. Resets only open-domain dismissal.
    public func recordOpeningPath(_ path: String?) {
        if let observedModel {
            recordOpeningPath(path, activeDocumentID: observedModel.document.activeDocument?.id)
        } else {
            guard let path else { return }
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            lastAttemptedOpenPath = trimmed
            lastAttemptedOpenDocumentID = nil
            hasRecordedOpenDocumentID = false
            isAwaitingOpenOutcome = true
            dismissedOpenError = nil
        }
    }

    func recordOpeningPath(_ path: String?, activeDocumentID: DocumentID?) {
        guard let path else { return }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastAttemptedOpenPath = trimmed
        lastAttemptedOpenDocumentID = activeDocumentID
        hasRecordedOpenDocumentID = true
        isAwaitingOpenOutcome = true
        dismissedOpenError = nil
    }

    func recordOpenSucceeded(activeDocument: OpenedDocument) {
        lastAttemptedOpenPath = nil
        lastAttemptedOpenDocumentID = nil
        hasRecordedOpenDocumentID = false
        isAwaitingOpenOutcome = false
        dismissedOpenError = nil
        syncActiveDocumentCover(from: activeDocument)
    }

    func retryableAttemptedOpenPath(for model: AppModel) -> String? {
        guard let path = lastAttemptedOpenPath,
              !path.isEmpty,
              !unavailableDocumentPaths.contains(path) else {
            return nil
        }
        if hasRecordedOpenDocumentID,
           model.document.activeDocument?.id != lastAttemptedOpenDocumentID {
            return nil
        }
        return path
    }

    func beginRemoving(path: String) {
        removingDocumentPaths.insert(path)
        if lastFailedRemovalPath == path {
            lastFailedRemovalPath = nil
        }
        dismissedLibraryError = nil
    }

    func finishRemoving(path: String, failed: Bool) {
        removingDocumentPaths.remove(path)
        if failed {
            lastFailedRemovalPath = path
            libraryErrorOriginatedFromBookmark = false
            latestBannerErrorDomain = .library
            dismissedLibraryError = nil
        } else if lastFailedRemovalPath == path {
            lastFailedRemovalPath = nil
        }
    }

    /// Returns whether `error` is currently dismissed in `domain`.
    public func isErrorDismissed(_ error: ReaderError, in domain: LibraryErrorDomain) -> Bool {
        switch domain {
        case .bootstrap:
            dismissedBootstrapError == error
        case .open:
            dismissedOpenError == error
        case .library:
            dismissedLibraryError == error
        }
    }

    /// Marks `error` as dismissed within its specific error domain until that domain's error changes
    /// or a new operation in that domain starts.
    public func dismissBannerError(_ error: ReaderError, in domain: LibraryErrorDomain) {
        switch domain {
        case .bootstrap:
            dismissedBootstrapError = error
        case .open:
            dismissedOpenError = error
        case .library:
            dismissedLibraryError = error
        }
    }

    /// Clears local banner dismissal for a specific error domain, or all domains when `domain` is `nil`.
    public func clearErrorDismissal(for domain: LibraryErrorDomain? = nil) {
        switch domain {
        case .bootstrap:
            dismissedBootstrapError = nil
        case .open:
            dismissedOpenError = nil
        case .library:
            dismissedLibraryError = nil
        case nil:
            dismissedBootstrapError = nil
            dismissedOpenError = nil
            dismissedLibraryError = nil
        }
    }

    /// Triggers an immediate asynchronous availability re-check for currently monitored recent files.
    public func refreshFileAvailability() {
        availabilityMonitor.refresh()
    }

    // MARK: - Private AppModel Observation

    private func registerOpenAttemptObservation(for model: AppModel, generation: UInt64) {
        guard observationGeneration == generation, observedModel === model else { return }
        let taskBox = openAttemptObservationTaskBox
        withObservationTracking {
            _ = model.document.openingPath
            _ = model.document.openError
        } onChange: { [weak self] in
            let task = Task<Void, Never> { @MainActor [weak self] in
                self?.handleOpenAttemptMutation(generation: generation)
            }
            taskBox.replace(with: task)
        }
    }

    private func handleOpenAttemptMutation(generation: UInt64) {
        guard observationGeneration == generation, let model = observedModel else {
            return
        }

        let currentDocumentID = model.document.activeDocument?.id
        let currentOpeningPath = model.document.openingPath
        let currentOpenError = model.document.openError

        let documentChanged = currentDocumentID != lastObservedDocumentID
        let openingPathChanged = currentOpeningPath != lastObservedOpeningPath
        let openErrorChanged = currentOpenError != lastObservedOpenError
        let wasAwaitingOpenOutcome = isAwaitingOpenOutcome

        // 1. Reconcile document identity transition if open succeeded before the document track ran.
        if documentChanged {
            lastObservedDocumentID = currentDocumentID
            if let activeDoc = model.document.activeDocument {
                if currentOpeningPath == nil {
                    recordOpenSucceeded(activeDocument: activeDoc)
                } else {
                    syncActiveDocumentCover(from: activeDoc)
                }
            }
        }

        // 2. Track openingPath transitions (including external opens while on the Book tab).
        if openingPathChanged {
            if let newPath = currentOpeningPath {
                recordOpeningPath(newPath, activeDocumentID: currentDocumentID)
            }
            lastObservedOpeningPath = currentOpeningPath
        }

        // Unconditionally clear awaitingOpenOutcome whenever an open-domain wakeup sees openingPath == nil.
        if currentOpeningPath == nil {
            isAwaitingOpenOutcome = false
        }

        // 3. Reconcile openError transitions and reject stale retry targets from prior books.
        if openErrorChanged {
            lastObservedOpenError = currentOpenError
            if let newOpenError = currentOpenError {
                if dismissedOpenError != newOpenError {
                    dismissedOpenError = nil
                }
                if currentOpeningPath == nil, !wasAwaitingOpenOutcome {
                    // Open failed without a captured openingPath for this attempt; suppress
                    // Retry rather than risking reopening an unrelated previous book.
                    lastAttemptedOpenPath = nil
                    lastAttemptedOpenDocumentID = nil
                    hasRecordedOpenDocumentID = false
                }
                latestBannerErrorDomain = .open
            } else {
                dismissedOpenError = nil
            }
        } else if !model.isShutDown,
                  model.isWorkerReady,
                  currentOpeningPath == nil,
                  currentOpenError != nil {
            if wasAwaitingOpenOutcome {
                dismissedOpenError = nil
                latestBannerErrorDomain = .open
            } else {
                // An uncaptured fast open cycle (`nil -> otherPath -> nil`) or repeated invalid-path
                // open reproduced the same openError before the observation task ran; clear stale
                // path and open dismissal so Retry never targets an unrelated previous book.
                lastAttemptedOpenPath = nil
                lastAttemptedOpenDocumentID = nil
                hasRecordedOpenDocumentID = false
                dismissedOpenError = nil
                latestBannerErrorDomain = .open
            }
        }

        registerOpenAttemptObservation(for: model, generation: generation)
    }

    private func registerActiveDocumentObservation(for model: AppModel, generation: UInt64) {
        guard observationGeneration == generation, observedModel === model else { return }
        let taskBox = activeDocumentObservationTaskBox
        withObservationTracking {
            _ = model.document.activeDocument
        } onChange: { [weak self] in
            let task = Task<Void, Never> { @MainActor [weak self] in
                self?.handleActiveDocumentMutation(generation: generation)
            }
            taskBox.replace(with: task)
        }
    }

    private func handleActiveDocumentMutation(generation: UInt64) {
        guard observationGeneration == generation, let model = observedModel else {
            return
        }

        let currentDocumentID = model.document.activeDocument?.id
        if currentDocumentID != lastObservedDocumentID {
            lastObservedDocumentID = currentDocumentID
            if let activeDoc = model.document.activeDocument {
                if model.document.openingPath == nil {
                    recordOpenSucceeded(activeDocument: activeDoc)
                } else {
                    syncActiveDocumentCover(from: activeDoc)
                }
            }
        }
        // In-place `activeDocument` mutations with an unchanged `DocumentID` (such as offline
        // PDF OCR section replacement or bookmark updates) do not alter open-attempt tracking,
        // open-error dismissal, or banner error domain priority.

        registerActiveDocumentObservation(for: model, generation: generation)
    }

    private func registerLibraryObservation(for model: AppModel, generation: UInt64) {
        registerLibraryErrorObservation(for: model, generation: generation)
        registerBookmarkMutationObservation(for: model, generation: generation)
        registerRecentMutationObservation(for: model, generation: generation)
    }

    private func registerLibraryErrorObservation(for model: AppModel, generation: UInt64) {
        guard observationGeneration == generation, observedModel === model else { return }
        let taskBox = libraryObservationTaskBox
        let signalBox = libraryObservationSignals
        withObservationTracking {
            _ = model.library.error
        } onChange: { [weak self] in
            signalBox.markLibraryError()
            let task = Task<Void, Never> { @MainActor [weak self] in
                self?.handleLibraryMutation(generation: generation)
            }
            taskBox.replace(with: task)
        }
    }

    private func registerBookmarkMutationObservation(for model: AppModel, generation: UInt64) {
        guard observationGeneration == generation, observedModel === model else { return }
        let taskBox = libraryObservationTaskBox
        let signalBox = libraryObservationSignals
        withObservationTracking {
            _ = model.library.isMutatingBookmarks
        } onChange: { [weak self] in
            signalBox.markBookmarkMutation()
            let task = Task<Void, Never> { @MainActor [weak self] in
                self?.handleLibraryMutation(generation: generation)
            }
            taskBox.replace(with: task)
        }
    }

    private func registerRecentMutationObservation(for model: AppModel, generation: UInt64) {
        guard observationGeneration == generation, observedModel === model else { return }
        let taskBox = libraryObservationTaskBox
        let signalBox = libraryObservationSignals
        withObservationTracking {
            _ = model.library.isMutatingRecent
        } onChange: { [weak self] in
            signalBox.markRecentMutation()
            let task = Task<Void, Never> { @MainActor [weak self] in
                self?.handleLibraryMutation(generation: generation)
            }
            taskBox.replace(with: task)
        }
    }

    private func handleLibraryMutation(generation: UInt64) {
        guard observationGeneration == generation, let model = observedModel else {
            return
        }

        let signals = libraryObservationSignals.consume()
        let currentLibraryError = model.library.error
        let currentMutatingBookmarks = model.library.isMutatingBookmarks
        let currentMutatingRecent = model.library.isMutatingRecent

        let libraryErrorChanged = currentLibraryError != lastObservedLibraryError
        let libraryErrorWritten = libraryErrorChanged || (signals.libraryErrorFired && !model.isShutDown)

        if libraryErrorWritten {
            lastObservedLibraryError = currentLibraryError
            if let newLibraryError = currentLibraryError {
                if libraryErrorChanged && dismissedLibraryError != newLibraryError {
                    dismissedLibraryError = nil
                }
                let staticIsBookmark = ReaderLibraryAdapter.isBookmarkError(newLibraryError)
                let staticIsRecent = ReaderLibraryAdapter.isRecentRemovalError(newLibraryError)
                if staticIsBookmark {
                    libraryErrorOriginatedFromBookmark = true
                } else if staticIsRecent {
                    libraryErrorOriginatedFromBookmark = false
                } else {
                    let bookmarkContext = wasMutatingBookmarks
                        || currentMutatingBookmarks
                        || signals.bookmarkMutationFired
                    let recentContext = wasMutatingRecent
                        || currentMutatingRecent
                        || signals.recentMutationFired
                        || !removingDocumentPaths.isEmpty
                    libraryErrorOriginatedFromBookmark = bookmarkContext && !recentContext
                }
                if !libraryErrorOriginatedFromBookmark {
                    dismissedLibraryError = nil
                    latestBannerErrorDomain = .library
                }
            } else {
                dismissedLibraryError = nil
                libraryErrorOriginatedFromBookmark = false
            }
        }

        wasMutatingBookmarks = currentMutatingBookmarks
        wasMutatingRecent = currentMutatingRecent

        if signals.libraryErrorFired {
            registerLibraryErrorObservation(for: model, generation: generation)
        }
        if signals.bookmarkMutationFired {
            registerBookmarkMutationObservation(for: model, generation: generation)
        }
        if signals.recentMutationFired {
            registerRecentMutationObservation(for: model, generation: generation)
        }
    }
}
