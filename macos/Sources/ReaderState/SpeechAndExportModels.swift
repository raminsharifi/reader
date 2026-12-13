import Foundation
import Observation
import ReaderCore

/// High-level readiness badge matching `MainWindow::refreshSpeechControls()`.
public enum SpeechReadinessBadge: String, Hashable, Sendable {
    case starting
    case offlineReady
    case modelNotCached
    case speechServer
}

/// Observable speech model catalog, configuration progress, readiness, and voice state.
@MainActor
@Observable
public final class SpeechSettingsModel {
    public private(set) var backendURLDraft: String = ""
    public private(set) var modelRepoDraft: String = ""
    public private(set) var catalogModels: [SpeechCatalogEntry] = []
    public private(set) var isLoadingCatalog: Bool = false
    public private(set) var catalogError: ReaderError?
    public private(set) var isConfiguring: Bool = false
    public private(set) var configurationProgress: ModelConfigurationProgress?
    public private(set) var configurationError: ReaderError?
    public private(set) var isInitialized: Bool = false
    public private(set) var defaultWeightsReady: Bool = false
    public private(set) var selectedModelCached: Bool = false
    public private(set) var activeTarget: SpeechTarget = .localDefault
    public private(set) var activeVoice: String = ReaderPreferences.defaultVoice

    public init() {}

    public var isSelectedModelCached: Bool {
        activeTarget.model == nil ? defaultWeightsReady : selectedModelCached
    }

    public var readinessBadge: SpeechReadinessBadge {
        guard isInitialized else { return .starting }
        if activeTarget.isRemote {
            return .speechServer
        }
        return isSelectedModelCached ? .offlineReady : .modelNotCached
    }

    public var readinessLabel: String {
        switch readinessBadge {
        case .starting: "Starting…"
        case .offlineReady: "Offline ready"
        case .modelNotCached: "Model not cached"
        case .speechServer: "Speech server"
        }
    }

    public var modelSummary: String {
        guard let model = activeTarget.model else {
            return "Bundled Phonon model"
        }
        let device = model.device.trimmingCharacters(in: .whitespacesAndNewlines)
        if device.isEmpty {
            return model.repo
        }
        return "\(model.repo) · \(device.uppercased())"
    }

    public var availableVoices: [String] {
        activeTarget.availableVoices
    }

    public var supportsCustomVoice: Bool {
        activeTarget.supportsCustomVoice
    }

    public var isUsingCustomVoice: Bool {
        supportsCustomVoice && !availableVoices.contains(activeVoice)
    }

    public var canListCatalog: Bool {
        !backendURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isLoadingCatalog
    }

    public var progressMessage: String? {
        guard isConfiguring else { return nil }
        guard let progress = configurationProgress else {
            return "Preparing speech model…"
        }
        switch progress.phase {
        case .sshHandshake:
            return "Connecting to CUDA machine over SSH…"
        case .verifyingCudaGPU:
            return "Verifying NVIDIA CUDA GPU on remote machine…"
        case .startingRemoteServer:
            return "Bootstrapping remote CUDA speech server…"
        case .forwardingTunnel:
            return "Forwarding encrypted SSH localhost tunnel…"
        case .downloading:
            return "Downloading model on the server…"
        default:
            return "Loading speech model…"
        }
    }

    static func normalizedBackendKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let normalized = try? SpeechTarget.normalizeComputeBackend(trimmed) {
            return normalized
        }
        return trimmed
    }

    func applyInitial(
        preferences: ReaderPreferences,
        weightsReady: Bool,
        selectedModelCached: Bool
    ) {
        isInitialized = true
        defaultWeightsReady = weightsReady
        self.selectedModelCached = selectedModelCached
        activeTarget = preferences.speechTarget
        activeVoice = preferences.activeVoice
        backendURLDraft = preferences.speechBackend
        modelRepoDraft = preferences.speechModel?.repo ?? ""
        invalidateCatalog()
        configurationError = nil
    }

    func syncFromPreferences(_ preferences: ReaderPreferences) {
        activeTarget = preferences.speechTarget
        activeVoice = preferences.activeVoice
    }

    func setBackendURLDraft(_ value: String) {
        if backendURLDraft != value {
            backendURLDraft = value
            invalidateCatalog()
        }
    }

    func invalidateCatalog() {
        catalogModels = []
        catalogError = nil
        isLoadingCatalog = false
    }

    func setModelRepoDraft(_ value: String) {
        modelRepoDraft = value
    }

    func beginLoadingCatalog() {
        isLoadingCatalog = true
        catalogError = nil
    }

    func completeLoadingCatalog(_ models: [SpeechCatalogEntry], emptyMessageError: ReaderError? = nil) {
        isLoadingCatalog = false
        catalogModels = models
        catalogError = emptyMessageError
    }

    func failLoadingCatalog(_ error: ReaderError) {
        isLoadingCatalog = false
        catalogModels = []
        catalogError = error
    }

    func beginConfiguring() {
        isConfiguring = true
        configurationProgress = nil
        configurationError = nil
    }

    func updateConfigurationProgress(_ progress: ModelConfigurationProgress) {
        guard isConfiguring else { return }
        configurationProgress = progress
    }

    @discardableResult
    func completeConfiguring(
        preferences: ReaderPreferences,
        weightsReady: Bool
    ) -> Bool {
        let previousBackend = Self.normalizedBackendKey(backendURLDraft)
        let nextBackend = Self.normalizedBackendKey(preferences.speechBackend)
        let backendChanged = previousBackend != nextBackend

        isConfiguring = false
        configurationProgress = nil
        configurationError = nil
        defaultWeightsReady = weightsReady
        selectedModelCached = true
        activeTarget = preferences.speechTarget
        activeVoice = preferences.activeVoice
        backendURLDraft = preferences.speechBackend
        modelRepoDraft = preferences.speechModel?.repo ?? ""

        if backendChanged {
            invalidateCatalog()
        }
        return backendChanged
    }

    func failConfiguring(_ error: ReaderError) {
        isConfiguring = false
        configurationProgress = nil
        configurationError = error
    }

    func resetTransientState() {
        isLoadingCatalog = false
        isConfiguring = false
        configurationProgress = nil
    }
}

/// Observable WAV export progress and completion state.
///
/// Export runs to completion inside `desktop_reader.worker` once submitted; UI may dismiss the
/// progress presentation while the job remains active and tracked through its terminal result.
@MainActor
@Observable
public final class ExportModel {
    public private(set) var isExporting: Bool = false
    public private(set) var isProgressPresented: Bool = false
    public private(set) var destinationPath: String?
    public private(set) var progress: ExportProgress?
    public private(set) var lastExportedPath: String?
    public private(set) var error: ReaderError?

    public init() {}

    public var isProgressDismissed: Bool {
        isExporting && !isProgressPresented
    }

    public var canDismissProgress: Bool {
        isExporting && isProgressPresented
    }

    public var progressText: String? {
        guard isExporting else { return nil }
        if let progress, progress.completed > 0, progress.total > 0 {
            return "Exporting WAV · \(progress.completed) of \(progress.total)"
        }
        return "Exporting WAV…"
    }

    func beginExport(destinationPath: String, totalChunks: Int) {
        isExporting = true
        isProgressPresented = true
        self.destinationPath = destinationPath
        progress = ExportProgress(completed: 0, total: totalChunks)
        error = nil
    }

    func dismissProgress() {
        guard isExporting else { return }
        isProgressPresented = false
    }

    func presentProgress() {
        guard isExporting else { return }
        isProgressPresented = true
    }

    func updateProgress(_ progress: ExportProgress) {
        guard isExporting else { return }
        self.progress = progress
    }

    func completeExport(path: String, totalChunks: Int) {
        isExporting = false
        isProgressPresented = false
        destinationPath = nil
        progress = ExportProgress(completed: totalChunks, total: totalChunks)
        lastExportedPath = path
        error = nil
    }

    func failExport(_ error: ReaderError) {
        isExporting = false
        isProgressPresented = false
        destinationPath = nil
        progress = nil
        self.error = error
    }

    func resetForShutdown() {
        isExporting = false
        isProgressPresented = false
        destinationPath = nil
        progress = nil
    }
}
