import AppKit
import Foundation
import Observation
import ReaderCore
import ReaderState
import UniformTypeIdentifiers

// MARK: - Save Destination Selection

/// Result of presenting a WAV save destination picker.
public enum WAVSaveDestinationResult: Hashable, Sendable {
    /// User chose a destination URL.
    ///
    /// Set `overwriteConfirmed` to `true` only when the native save panel already obtained explicit
    /// user confirmation for replacing an existing file at that exact URL (as `NSSavePanel` does).
    case selected(URL, overwriteConfirmed: Bool)
    /// User dismissed the save panel without selecting a destination.
    case cancelled
}

/// Abstraction over macOS save-panel destination selection so production uses `NSSavePanel`
/// while tests inject deterministic temporary destinations without touching real user folders.
@MainActor
public protocol WAVSavePanelPresenting: Sendable {
    func chooseDestination(
        suggestedFilename: String,
        documentFormat: DocumentFormat?,
        defaultDirectory: URL?
    ) async -> WAVSaveDestinationResult
}

/// Production macOS `NSSavePanel` presenter configured for `.wav` audio files with native
/// overwrite confirmation and directory creation.
@MainActor
public final class NativeWAVSavePanelPresenter: WAVSavePanelPresenting {
    private let presentingWindowProvider: @MainActor @Sendable () -> NSWindow?

    public init(
        presentingWindowProvider: @escaping @MainActor @Sendable () -> NSWindow? = {
            NSApp.keyWindow ?? NSApp.mainWindow
        }
    ) {
        self.presentingWindowProvider = presentingWindowProvider
    }

    public func chooseDestination(
        suggestedFilename: String,
        documentFormat: DocumentFormat?,
        defaultDirectory: URL?
    ) async -> WAVSaveDestinationResult {
        let panel = NSSavePanel()
        panel.title = WAVExportFormatting.savePanelTitle(for: documentFormat)
        panel.prompt = "Export"
        panel.allowedContentTypes = [.wav]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = WAVExportFormatting.normalizedWAVFilename(suggestedFilename)
        if let defaultDirectory {
            panel.directoryURL = defaultDirectory
        }

        let response: NSApplication.ModalResponse
        if let window = presentingWindowProvider() {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { modalResponse in
                    continuation.resume(returning: modalResponse)
                }
            }
        } else {
            response = await withCheckedContinuation { continuation in
                panel.begin { modalResponse in
                    continuation.resume(returning: modalResponse)
                }
            }
        }

        guard response == .OK, let url = panel.url else {
            return .cancelled
        }
        return .selected(url, overwriteConfirmed: true)
    }
}

// MARK: - Immutable Export Job Metadata

/// Immutable metadata captured for a WAV export job at submission time so progress sheets,
/// background dismissal/reopening, outcome banners, and retries always reflect the actual
/// document, section, voice, speed, backend, and routing of that job rather than later live edits.
public struct WAVExportJobMetadata: Hashable, Sendable {
    public let documentID: DocumentID
    public let documentPath: String
    public let documentTitle: String
    public let documentFormat: DocumentFormat
    public let sectionIndex: Int
    public let sectionTitle: String
    public let sectionProgressText: String
    public let sentenceCount: Int
    public let speed: Double
    public let voice: String
    public let speechTarget: SpeechTarget
    public let privacyRoute: SpeechPrivacyRoute
    public let destinationURL: URL?

    public init(
        documentID: DocumentID,
        documentPath: String,
        documentTitle: String,
        documentFormat: DocumentFormat,
        sectionIndex: Int,
        sectionTitle: String,
        sectionProgressText: String,
        sentenceCount: Int,
        speed: Double,
        voice: String,
        speechTarget: SpeechTarget,
        privacyRoute: SpeechPrivacyRoute,
        destinationURL: URL? = nil
    ) {
        self.documentID = documentID
        self.documentPath = documentPath
        self.documentTitle = documentTitle
        self.documentFormat = documentFormat
        self.sectionIndex = sectionIndex
        self.sectionTitle = sectionTitle
        self.sectionProgressText = sectionProgressText
        self.sentenceCount = sentenceCount
        self.speed = speed
        self.voice = voice
        self.speechTarget = speechTarget
        self.privacyRoute = privacyRoute
        self.destinationURL = destinationURL
    }

    /// Captures an immutable snapshot of the active document, section, voice, speed, and speech
    /// routing from ``AppModel``.
    @MainActor
    public static func capture(
        from appModel: AppModel,
        destinationURL: URL? = nil
    ) -> WAVExportJobMetadata? {
        guard let activeDoc = appModel.document.activeDocument,
              let section = appModel.document.currentSection else {
            return nil
        }
        return WAVExportJobMetadata(
            documentID: activeDoc.id,
            documentPath: activeDoc.path,
            documentTitle: activeDoc.title,
            documentFormat: activeDoc.format,
            sectionIndex: appModel.document.position.sectionIndex,
            sectionTitle: section.title,
            sectionProgressText: appModel.document.sectionProgressText,
            sentenceCount: section.chunks.count,
            speed: appModel.preferences.speed,
            voice: appModel.speechSettings.activeVoice,
            speechTarget: appModel.speechSettings.activeTarget,
            privacyRoute: SpeechPrivacyRoute.resolveActive(from: appModel.speechSettings),
            destinationURL: destinationURL
        )
    }

    public func withDestination(_ url: URL?) -> WAVExportJobMetadata {
        WAVExportJobMetadata(
            documentID: documentID,
            documentPath: documentPath,
            documentTitle: documentTitle,
            documentFormat: documentFormat,
            sectionIndex: sectionIndex,
            sectionTitle: sectionTitle,
            sectionProgressText: sectionProgressText,
            sentenceCount: sentenceCount,
            speed: speed,
            voice: voice,
            speechTarget: speechTarget,
            privacyRoute: privacyRoute,
            destinationURL: url
        )
    }

    public var sectionDisplayTitle: String {
        let trimmed = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let progressTrimmed = sectionProgressText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !progressTrimmed.isEmpty {
            return progressTrimmed
        }
        return WAVExportFormatting.sectionUnitName(for: documentFormat)
    }

    public var backendSummaryText: String {
        if speechTarget.isRemote {
            return speechTarget.backend
        }
        if let repo = speechTarget.model?.repo, !repo.isEmpty {
            return "Local (\(repo))"
        }
        return "Local"
    }

    public var privacyNoteText: String {
        privacyRoute.exportDisclosureText
    }

    /// Concise summary line for progress sheets and reopened progress views.
    public func summaryText(sentenceCountOverride: Int? = nil) -> String {
        var parts: [String] = []
        let trimmedDocTitle = documentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDocTitle.isEmpty {
            parts.append(trimmedDocTitle)
        }
        parts.append(sectionDisplayTitle)
        let count = (sentenceCountOverride ?? sentenceCount)
        if count > 0 {
            parts.append(WAVExportFormatting.sentenceCountText(count))
        }
        parts.append("Speed \(WAVExportFormatting.formattedSpeed(speed))")
        parts.append("Voice \(SpeechVoicePresentation.displayName(for: voice))")
        parts.append("Backend \(backendSummaryText)")
        return parts.joined(separator: " · ")
    }

    /// Concise context line for export completion and failure outcome banners.
    public var outcomeContextText: String {
        var parts: [String] = []
        let trimmedDocTitle = documentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDocTitle.isEmpty {
            parts.append(trimmedDocTitle)
        }
        parts.append(sectionDisplayTitle)
        parts.append(WAVExportFormatting.formattedSpeed(speed))
        parts.append(SpeechVoicePresentation.displayName(for: voice))
        parts.append(backendSummaryText)
        return parts.joined(separator: " · ")
    }
}

// MARK: - Export Outcome & Overwrite Confirmation Token

/// Terminal or interrupted presentation outcome surfaced after a WAV export finishes or cannot start.
public enum WAVExportOutcome: Hashable, Sendable, Identifiable {
    case succeeded(URL, job: WAVExportJobMetadata? = nil)
    case failed(ReaderError, destinationURL: URL?, job: WAVExportJobMetadata? = nil)
    case interrupted(String)

    public var id: String {
        switch self {
        case let .succeeded(url, job):
            "succeeded:\(url.path):\(job?.documentID.rawValue ?? 0):\(job?.sectionIndex ?? -1)"
        case let .failed(error, url, job):
            "failed:\(error.localizedDescription):\(url?.path ?? ""):\(job?.documentID.rawValue ?? 0):\(job?.sectionIndex ?? -1)"
        case let .interrupted(message):
            "interrupted:\(message)"
        }
    }

    public var destinationURL: URL? {
        switch self {
        case let .succeeded(url, _):
            url
        case let .failed(_, url, _):
            url
        case .interrupted:
            nil
        }
    }

    public var job: WAVExportJobMetadata? {
        switch self {
        case let .succeeded(_, job):
            job
        case let .failed(_, _, job):
            job
        case .interrupted:
            nil
        }
    }

    public var error: ReaderError? {
        if case let .failed(error, _, _) = self {
            return error
        }
        return nil
    }
}

/// Synchronously consumed overwrite confirmation payload that cannot be cleared by SwiftUI alert
/// dismissal racing an asynchronous `Task`.
public struct ConfirmedWAVOverwriteRequest: Hashable, Sendable {
    public let destinationURL: URL
    public let snapshot: WAVExportJobMetadata
    fileprivate let token: UUID
    fileprivate let isRetry: Bool
}

// MARK: - Export Flow Controller

/// Lightweight `@MainActor` UI presentation coordinator bridging macOS save-panel destination
/// selection, overwrite confirmation, immutable job metadata, source-document protection, and
/// idempotent outcome notifications onto ``AppModel``.
///
/// Does not duplicate worker export tracking or business logic: ``AppModel`` remains the sole
/// owner of export execution, progress state, anti-conflict locking, and dismissal tracking.
@MainActor
@Observable
public final class WAVExportFlowController {
    private struct TrackedExportJob {
        let id: UUID
        var metadata: WAVExportJobMetadata?
        var destinationURL: URL?
        let isManaged: Bool
        let previousLastExportedPath: String?
        var didHandleTerminalOutcome: Bool = false
    }

    private struct ExternalTerminalFingerprint: Equatable {
        let error: ReaderError?
        let lastExportedPath: String?

        var isEmpty: Bool {
            error == nil && lastExportedPath == nil
        }
    }

    public private(set) var isChoosingDestination: Bool = false
    public private(set) var pendingOverwriteURL: URL?
    public private(set) var pendingOverwriteSnapshot: WAVExportJobMetadata?
    public private(set) var activeJob: WAVExportJobMetadata?
    public private(set) var lastFailedJob: WAVExportJobMetadata?
    public private(set) var presentedOutcome: WAVExportOutcome?
    public private(set) var lastAttemptedDestinationURL: URL?

    private var isSubmittingConfirmedOverwrite: Bool = false

    @ObservationIgnored private let savePanelPresenter: any WAVSavePanelPresenting
    @ObservationIgnored private let fileExists: @Sendable (URL) -> Bool
    @ObservationIgnored private let revealHandler: @MainActor @Sendable (URL) -> Void
    @ObservationIgnored private let onExportSucceeded: (@MainActor @Sendable (URL) -> Void)?
    @ObservationIgnored private let onExportFailed: (@MainActor @Sendable (ReaderError) -> Void)?
    @ObservationIgnored private var pendingOverwriteIsRetry: Bool = false
    @ObservationIgnored private var activeConfirmationToken: UUID?
    @ObservationIgnored private var isExecutingManagedExport: Bool = false
    @ObservationIgnored private var lastFailedError: ReaderError?
    @ObservationIgnored private var trackedJob: TrackedExportJob?
    @ObservationIgnored private var handledExternalTerminalFingerprint: ExternalTerminalFingerprint?
    @ObservationIgnored private var observationGeneration: UInt64 = 0
    @ObservationIgnored private var observedAppModelID: ObjectIdentifier?

    public init(
        savePanelPresenter: (any WAVSavePanelPresenting)? = nil,
        fileExists: @escaping @Sendable (URL) -> Bool = { url in
            FileManager.default.fileExists(atPath: url.path)
        },
        revealInFinder: @escaping @MainActor @Sendable (URL) -> Void = { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        },
        onExportSucceeded: (@MainActor @Sendable (URL) -> Void)? = nil,
        onExportFailed: (@MainActor @Sendable (ReaderError) -> Void)? = nil
    ) {
        self.savePanelPresenter = savePanelPresenter ?? NativeWAVSavePanelPresenter()
        self.fileExists = fileExists
        self.revealHandler = revealInFinder
        self.onExportSucceeded = onExportSucceeded
        self.onExportFailed = onExportFailed
    }

    /// True when the controller is actively showing a save panel, awaiting overwrite confirmation,
    /// or transitioning a synchronously confirmed overwrite into export submission.
    public var hasPendingDestinationInteraction: Bool {
        isChoosingDestination || pendingOverwriteURL != nil || isSubmittingConfirmedOverwrite
    }

    /// Starts observing `appModel.export` via `Observation.withObservationTracking` so externally
    /// initiated exports immediately capture their destination URL and immutable job metadata
    /// before `ExportModel.failExport` clears `destinationPath`, while keeping terminal callbacks
    /// idempotent.
    public func startObserving(_ appModel: AppModel) {
        let modelID = ObjectIdentifier(appModel)
        if observedAppModelID == modelID && observationGeneration > 0 {
            observeExportState(from: appModel)
            return
        }
        observedAppModelID = modelID
        observationGeneration &+= 1
        let generation = observationGeneration
        observeExportState(from: appModel)
        armExportObservation(for: appModel, generation: generation)
    }

    /// Stops background `Observation` tracking on any previously attached ``AppModel``.
    public func stopObserving() {
        observationGeneration &+= 1
        observedAppModelID = nil
    }

    /// Initiates a WAV export flow for the current section/page, or reopens progress if an export
    /// is already running in the background. Guarantees no conflicting writes or duplicate panels.
    public func beginExport(
        using appModel: AppModel,
        defaultDirectory: URL? = nil
    ) async {
        if appModel.export.isExporting {
            if appModel.export.isProgressDismissed {
                appModel.presentExportProgress()
            }
            return
        }

        guard !hasPendingDestinationInteraction else {
            return
        }

        guard appModel.canExportSection,
              let snapshot = WAVExportJobMetadata.capture(from: appModel),
              snapshot.sentenceCount > 0 else {
            return
        }

        let suggestedFilename = WAVExportFormatting.normalizedWAVFilename(
            appModel.document.suggestedExportFilename
        )
        let format = snapshot.documentFormat

        isChoosingDestination = true
        presentedOutcome = nil
        pendingOverwriteSnapshot = snapshot
        pendingOverwriteIsRetry = false

        let selection = await savePanelPresenter.chooseDestination(
            suggestedFilename: suggestedFilename,
            documentFormat: format,
            defaultDirectory: defaultDirectory
        )

        isChoosingDestination = false

        guard case let .selected(rawURL, overwriteConfirmed) = selection else {
            pendingOverwriteSnapshot = nil
            pendingOverwriteIsRetry = false
            return
        }

        let destinationURL = WAVExportFormatting.normalizedWAVURL(rawURL)

        guard validateExportPreconditions(
            against: snapshot,
            appModel: appModel,
            requireUnchangedVoiceAndSpeed: true
        ) else {
            pendingOverwriteSnapshot = nil
            pendingOverwriteIsRetry = false
            return
        }

        guard !rejectSourceDocumentCollisionIfNeeded(
            destinationURL: destinationURL,
            appModel: appModel,
            snapshot: snapshot
        ) else {
            pendingOverwriteSnapshot = nil
            pendingOverwriteIsRetry = false
            return
        }

        let alreadyExists = destinationFileExists(destinationURL)
        let exactPathConfirmed = overwriteConfirmed
            && WAVExportFormatting.urlsReferToSameLocation(destinationURL, rawURL)

        if alreadyExists && !exactPathConfirmed {
            pendingOverwriteURL = destinationURL
            pendingOverwriteSnapshot = snapshot.withDestination(destinationURL)
            pendingOverwriteIsRetry = false
            return
        }

        pendingOverwriteSnapshot = nil
        pendingOverwriteIsRetry = false
        await performExport(to: destinationURL, using: appModel)
    }

    /// Synchronously consumes the pending overwrite destination and preflight snapshot before
    /// scheduling asynchronous export submission.
    ///
    /// SwiftUI alert dismissal mutates `isPresented` to `false` synchronously right after a button
    /// action runs; consuming the confirmed request synchronously prevents dismissal from clearing
    /// the pending destination before an async `Task` begins executing.
    public func consumePendingOverwriteForConfirmation() -> ConfirmedWAVOverwriteRequest? {
        guard let destinationURL = pendingOverwriteURL,
              let snapshot = pendingOverwriteSnapshot else {
            return nil
        }
        let isRetry = pendingOverwriteIsRetry
        let token = UUID()
        pendingOverwriteURL = nil
        pendingOverwriteSnapshot = nil
        pendingOverwriteIsRetry = false
        isSubmittingConfirmedOverwrite = true
        activeConfirmationToken = token
        return ConfirmedWAVOverwriteRequest(
            destinationURL: destinationURL,
            snapshot: snapshot,
            token: token,
            isRetry: isRetry
        )
    }

    /// Validates and submits a synchronously consumed overwrite confirmation request.
    public func submitConfirmedOverwrite(
        _ request: ConfirmedWAVOverwriteRequest,
        using appModel: AppModel
    ) async {
        defer {
            if activeConfirmationToken == request.token {
                isSubmittingConfirmedOverwrite = false
                activeConfirmationToken = nil
            }
        }

        if appModel.export.isExporting {
            if appModel.export.isProgressDismissed {
                appModel.presentExportProgress()
            }
            return
        }

        guard validateExportPreconditions(
            against: request.snapshot,
            appModel: appModel,
            requireUnchangedVoiceAndSpeed: true
        ) else {
            return
        }

        let normalizedDestination = WAVExportFormatting.normalizedWAVURL(request.destinationURL)
        guard !rejectSourceDocumentCollisionIfNeeded(
            destinationURL: normalizedDestination,
            appModel: appModel,
            snapshot: request.snapshot
        ) else {
            return
        }

        if activeConfirmationToken == request.token {
            isSubmittingConfirmedOverwrite = false
            activeConfirmationToken = nil
        }

        await performExport(to: normalizedDestination, using: appModel)
    }

    /// Convenience async helper that synchronously consumes and submits ``pendingOverwriteURL``.
    public func confirmPendingOverwrite(using appModel: AppModel) async {
        guard let request = consumePendingOverwriteForConfirmation() else { return }
        await submitConfirmedOverwrite(request, using: appModel)
    }

    /// Cancels an unconfirmed pending overwrite prompt without writing to disk.
    public func cancelPendingOverwrite() {
        pendingOverwriteURL = nil
        pendingOverwriteSnapshot = nil
        pendingOverwriteIsRetry = false
    }

    /// Retries the most recently failed WAV export using its preserved job snapshot.
    ///
    /// Rejects retries when the active document, section, or speech routing/target changed since
    /// the failed job, protects the source document against canonicalized alias or extension
    /// collisions, and requires fresh overwrite confirmation whenever the retry destination
    /// already exists (including files newly created after the failure).
    public func retryLastExport(
        using appModel: AppModel,
        defaultDirectory: URL? = nil
    ) async {
        if appModel.export.isExporting {
            if appModel.export.isProgressDismissed {
                appModel.presentExportProgress()
            }
            return
        }
        guard !hasPendingDestinationInteraction else { return }

        guard let failedJob = lastFailedJob,
              let rawDestination = failedJob.destinationURL else {
            await beginExport(using: appModel, defaultDirectory: defaultDirectory)
            return
        }

        let allowReopenedSameDocumentAfterCrash: Bool = {
            if case .workerTerminated = lastFailedError {
                return true
            }
            return false
        }()

        guard validateExportPreconditions(
            against: failedJob,
            appModel: appModel,
            requireUnchangedVoiceAndSpeed: false,
            isRetry: true,
            allowReopenedSameDocument: allowReopenedSameDocumentAfterCrash
        ) else {
            return
        }

        let destinationURL = WAVExportFormatting.normalizedWAVURL(rawDestination)

        guard !rejectSourceDocumentCollisionIfNeeded(
            destinationURL: destinationURL,
            appModel: appModel,
            snapshot: failedJob
        ) else {
            return
        }

        // Always require fresh overwrite approval when retrying onto an existing or newly created file.
        if destinationFileExists(destinationURL) {
            let confirmationSnapshot = WAVExportJobMetadata.capture(
                from: appModel,
                destinationURL: destinationURL
            ) ?? failedJob.withDestination(destinationURL)
            pendingOverwriteURL = destinationURL
            pendingOverwriteSnapshot = confirmationSnapshot
            pendingOverwriteIsRetry = true
            return
        }

        presentedOutcome = nil
        await performExport(to: destinationURL, using: appModel)
    }

    /// Reveals an exported WAV file in Finder (injectable for headless tests).
    public func revealInFinder(_ url: URL) {
        revealHandler(url)
    }

    /// Dismisses the currently presented export completion or error banner.
    public func dismissOutcome() {
        presentedOutcome = nil
    }

    /// Idempotent observation entrypoint synchronized across `Observation`, SwiftUI `.onChange`,
    /// and direct external callers so every export job invokes terminal callbacks at most once and
    /// externally initiated failures retain their destination URL and job metadata.
    public func observeExportState(from appModel: AppModel) {
        guard !appModel.isShutDown else {
            activeJob = nil
            return
        }

        if appModel.export.isExporting {
            guard !isExecutingManagedExport else {
                return
            }
            let currentDestination = appModel.export.destinationPath.flatMap { path -> URL? in
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed)
            }

            if var existing = trackedJob, !existing.didHandleTerminalOutcome, !existing.isManaged {
                if existing.destinationURL == nil, let currentDestination {
                    existing.destinationURL = currentDestination
                    existing.metadata = existing.metadata?.withDestination(currentDestination)
                        ?? WAVExportJobMetadata.capture(from: appModel, destinationURL: currentDestination)
                    trackedJob = existing
                    activeJob = existing.metadata
                    lastAttemptedDestinationURL = currentDestination
                }
                return
            }

            let metadata = WAVExportJobMetadata.capture(from: appModel, destinationURL: currentDestination)
            let job = TrackedExportJob(
                id: UUID(),
                metadata: metadata,
                destinationURL: currentDestination,
                isManaged: false,
                previousLastExportedPath: appModel.export.lastExportedPath
            )
            trackedJob = job
            activeJob = metadata
            if let currentDestination {
                lastAttemptedDestinationURL = currentDestination
            }
            presentedOutcome = nil
            handledExternalTerminalFingerprint = nil
            return
        }

        guard !isExecutingManagedExport else {
            return
        }

        if let job = trackedJob, !job.didHandleTerminalOutcome {
            finalizeTrackedJobIfNeeded(jobID: job.id, from: appModel)
            return
        }

        // Untracked external completion/failure (e.g., validation error before isExporting became true
        // or manual synchronizeExternalCompletion call without prior observation).
        let fingerprint = ExternalTerminalFingerprint(
            error: appModel.export.error,
            lastExportedPath: appModel.export.lastExportedPath
        )
        guard !fingerprint.isEmpty, fingerprint != handledExternalTerminalFingerprint else {
            return
        }
        handledExternalTerminalFingerprint = fingerprint

        if let error = appModel.export.error {
            let destinationURL = appModel.export.destinationPath.flatMap { path -> URL? in
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed)
            }
            let metadata = WAVExportJobMetadata.capture(from: appModel, destinationURL: destinationURL)
            if let metadata, destinationURL != nil {
                lastFailedJob = metadata
                lastFailedError = error
            } else {
                lastFailedJob = nil
                lastFailedError = nil
            }
            presentedOutcome = .failed(error, destinationURL: destinationURL, job: metadata)
            onExportFailed?(error)
        } else if let exportedPath = appModel.export.lastExportedPath {
            let url = URL(fileURLWithPath: exportedPath)
            let metadata = WAVExportJobMetadata.capture(from: appModel, destinationURL: url)
            lastFailedJob = nil
            lastFailedError = nil
            presentedOutcome = .succeeded(url, job: metadata)
            onExportSucceeded?(url)
        }
    }

    /// Synchronizes terminal completion or error state for exports started outside ``beginExport``.
    public func synchronizeExternalCompletion(from appModel: AppModel) {
        observeExportState(from: appModel)
    }

    // MARK: - Private

    private func armExportObservation(for appModel: AppModel, generation: UInt64) {
        guard observationGeneration == generation, !appModel.isShutDown else {
            return
        }
        withObservationTracking {
            _ = appModel.export.isExporting
            _ = appModel.export.destinationPath
            _ = appModel.export.error
            _ = appModel.export.lastExportedPath
            _ = appModel.isShutDown
        } onChange: { [weak self, weak appModel] in
            Task { @MainActor [weak self, weak appModel] in
                guard let self, let appModel, self.observationGeneration == generation else {
                    return
                }
                self.observeExportState(from: appModel)
                self.armExportObservation(for: appModel, generation: generation)
            }
        }
    }

    private func destinationFileExists(_ url: URL) -> Bool {
        if fileExists(url) {
            return true
        }
        let canonical = WAVExportFormatting.canonicalFileURL(url)
        if canonical.path != url.path, fileExists(canonical) {
            return true
        }
        return false
    }

    private func collidesWithSourceDocument(
        destinationURL: URL,
        appModel: AppModel,
        snapshot: WAVExportJobMetadata?
    ) -> Bool {
        var sourcePaths: [String] = []
        if let activeDoc = appModel.document.activeDocument {
            sourcePaths.append(activeDoc.path)
            if activeDoc.entry.filePath != activeDoc.path {
                sourcePaths.append(activeDoc.entry.filePath)
            }
        }
        if let snapshotPath = snapshot?.documentPath, !sourcePaths.contains(snapshotPath) {
            sourcePaths.append(snapshotPath)
        }

        let normalizedDestination = WAVExportFormatting.normalizedWAVURL(destinationURL)
        for rawSourcePath in sourcePaths {
            let trimmed = rawSourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let sourceURL = URL(fileURLWithPath: trimmed)
            if WAVExportFormatting.urlsReferToSameLocation(normalizedDestination, sourceURL) {
                return true
            }
        }
        return false
    }

    @discardableResult
    private func rejectSourceDocumentCollisionIfNeeded(
        destinationURL: URL,
        appModel: AppModel,
        snapshot: WAVExportJobMetadata?
    ) -> Bool {
        guard collidesWithSourceDocument(
            destinationURL: destinationURL,
            appModel: appModel,
            snapshot: snapshot
        ) else {
            return false
        }
        presentedOutcome = .interrupted(
            "Export destination resolves to the active source document. Choose a different file name or folder to avoid overwriting the source file."
        )
        return true
    }

    private func validateExportPreconditions(
        against snapshot: WAVExportJobMetadata,
        appModel: AppModel,
        requireUnchangedVoiceAndSpeed: Bool,
        isRetry: Bool = false,
        allowReopenedSameDocument: Bool = false
    ) -> Bool {
        guard !appModel.isShutDown else {
            return false
        }
        if appModel.export.isExporting {
            if appModel.export.isProgressDismissed {
                appModel.presentExportProgress()
            }
            return false
        }
        guard appModel.isWorkerReady else {
            presentedOutcome = .interrupted("The reader backend became unavailable before export started.")
            return false
        }
        guard let currentDoc = appModel.document.activeDocument,
              let currentSection = appModel.document.currentSection,
              WAVExportFormatting.urlsReferToSameLocation(
                  URL(fileURLWithPath: currentDoc.path),
                  URL(fileURLWithPath: snapshot.documentPath)
              ),
              currentDoc.format == snapshot.documentFormat,
              appModel.document.position.sectionIndex == snapshot.sectionIndex,
              (currentDoc.id == snapshot.documentID
                  || (allowReopenedSameDocument
                      && currentSection.title == snapshot.sectionTitle
                      && currentSection.chunks.count == snapshot.sentenceCount)) else {
            presentedOutcome = .interrupted(
                isRetry
                    ? "The active document, chapter, or page changed since the failed export. Choose Export WAV again to export the current section."
                    : "The active chapter or page changed before export started. Choose Export WAV again to export the current section."
            )
            return false
        }
        guard appModel.canExportSection else {
            presentedOutcome = .interrupted("There is no readable text in this section to export.")
            return false
        }

        let currentTarget = appModel.speechSettings.activeTarget
        let currentRoute = SpeechPrivacyRoute.resolveActive(from: appModel.speechSettings)
        let routeChanged = currentTarget != snapshot.speechTarget
            || currentRoute.usesConfiguredServer != snapshot.privacyRoute.usesConfiguredServer
            || currentRoute.leavesMac != snapshot.privacyRoute.leavesMac
        if routeChanged {
            presentedOutcome = .interrupted(
                isRetry
                    ? "The speech backend or model changed since the failed export. Choose Export WAV again to confirm exporting with the current routing."
                    : "The speech backend or model changed before export started. Choose Export WAV again to confirm exporting with the current routing."
            )
            return false
        }

        if requireUnchangedVoiceAndSpeed {
            let voiceChanged = appModel.speechSettings.activeVoice != snapshot.voice
            let speedChanged = abs(appModel.preferences.speed - snapshot.speed) > 0.0001
            if voiceChanged || speedChanged {
                presentedOutcome = .interrupted(
                    "Narration voice or speed changed before export started. Choose Export WAV again to export with the updated settings."
                )
                return false
            }
        }

        return true
    }

    private func performExport(to destinationURL: URL, using appModel: AppModel) async {
        let normalizedDestination = WAVExportFormatting.normalizedWAVURL(destinationURL)
        guard appModel.canExportSection,
              !appModel.export.isExporting,
              !appModel.isShutDown,
              let jobMetadata = WAVExportJobMetadata.capture(
                  from: appModel,
                  destinationURL: normalizedDestination
              ) else {
            return
        }

        // Final defense-in-depth source document protection before every submission.
        guard !rejectSourceDocumentCollisionIfNeeded(
            destinationURL: normalizedDestination,
            appModel: appModel,
            snapshot: jobMetadata
        ) else {
            return
        }

        let jobID = UUID()
        let job = TrackedExportJob(
            id: jobID,
            metadata: jobMetadata,
            destinationURL: normalizedDestination,
            isManaged: true,
            previousLastExportedPath: appModel.export.lastExportedPath
        )
        trackedJob = job
        activeJob = jobMetadata
        lastAttemptedDestinationURL = normalizedDestination
        presentedOutcome = nil
        handledExternalTerminalFingerprint = nil
        isExecutingManagedExport = true
        defer { isExecutingManagedExport = false }

        await appModel.exportCurrentSection(to: normalizedDestination.path)

        guard !appModel.isShutDown else {
            activeJob = nil
            return
        }

        finalizeTrackedJobIfNeeded(jobID: jobID, from: appModel)
    }

    /// Single idempotent terminal handler shared across managed and externally observed exports.
    private func finalizeTrackedJobIfNeeded(jobID: UUID, from appModel: AppModel) {
        guard var job = trackedJob,
              job.id == jobID,
              !job.didHandleTerminalOutcome else {
            return
        }

        job.didHandleTerminalOutcome = true
        trackedJob = job
        activeJob = nil
        handledExternalTerminalFingerprint = ExternalTerminalFingerprint(
            error: appModel.export.error,
            lastExportedPath: appModel.export.lastExportedPath
        )

        if let error = appModel.export.error {
            let finalMetadata = job.metadata?.withDestination(job.destinationURL)
            if let finalMetadata, job.destinationURL != nil {
                lastFailedJob = finalMetadata
                lastFailedError = error
            } else {
                lastFailedJob = nil
                lastFailedError = nil
            }
            presentedOutcome = .failed(
                error,
                destinationURL: job.destinationURL,
                job: finalMetadata
            )
            onExportFailed?(error)
        } else if let exportedPath = appModel.export.lastExportedPath {
            let exportedURL = URL(fileURLWithPath: exportedPath)
            let matchesDestination = job.destinationURL.map {
                WAVExportFormatting.urlsReferToSameLocation($0, exportedURL)
            } ?? true
            let completedProgress = appModel.export.progress.map {
                $0.total > 0 && $0.completed >= $0.total
            } ?? false
            let pathChanged = exportedPath != job.previousLastExportedPath
            guard matchesDestination || completedProgress || pathChanged else {
                return
            }
            let finalMetadata = job.metadata?.withDestination(exportedURL)
            lastFailedJob = nil
            lastFailedError = nil
            presentedOutcome = .succeeded(exportedURL, job: finalMetadata)
            onExportSucceeded?(exportedURL)
        }
    }
}
