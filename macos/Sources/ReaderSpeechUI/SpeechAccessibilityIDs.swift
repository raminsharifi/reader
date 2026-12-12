import Foundation

/// Stable, deterministic accessibility identifiers for speech settings, voice controls,
/// and WAV export surfaces across the macOS Phonon Reader.
public enum SpeechAccessibilityID {
    // MARK: - Speech Status & Trigger

    public static let statusBadge = "reader.speech.statusBadge"
    public static let settingsTriggerButton = "reader.speech.settingsTrigger"

    // MARK: - Speech Settings Sheet

    public static let settingsSheetRoot = "reader.speech.settings"
    public static let settingsHeaderTitle = "reader.speech.settings.title"
    public static let settingsModelSummary = "reader.speech.settings.modelSummary"
    public static let settingsModeChip = "reader.speech.settings.modeChip"

    public static let unavailableBanner = "reader.speech.settings.unavailableBanner"
    public static let unavailableRetryButton = "reader.speech.settings.unavailableRetry"

    public static let privacyNoticeBanner = "reader.speech.settings.privacyNotice"
    public static let privacyPendingChangeBanner = "reader.speech.settings.privacyPendingChange"

    public static let voiceSection = "reader.speech.settings.voiceSection"
    public static let voicePicker = "reader.speech.settings.voicePicker"
    public static let customVoiceField = "reader.speech.settings.customVoiceField"
    public static let customVoiceApplyButton = "reader.speech.settings.customVoiceApply"
    public static let voiceSeparationNote = "reader.speech.settings.voiceSeparationNote"

    public static let engineSection = "reader.speech.settings.engineSection"
    public static let backendURLField = "reader.speech.settings.backendURL"
    public static let backendURLValidationMessage = "reader.speech.settings.backendURLValidation"
    public static let modelRepoField = "reader.speech.settings.modelRepo"
    public static let modelRepoValidationMessage = "reader.speech.settings.modelRepoValidation"
    public static let listServerModelsButton = "reader.speech.settings.listServerModels"

    public static let catalogSection = "reader.speech.settings.catalog"
    public static let catalogLoadingIndicator = "reader.speech.settings.catalog.loading"
    public static let catalogFilterField = "reader.speech.settings.catalog.filter"
    public static let catalogClearFilterButton = "reader.speech.settings.catalog.clearFilter"
    public static let catalogErrorBanner = "reader.speech.settings.catalog.error"
    public static let catalogRetryButton = "reader.speech.settings.catalog.retry"
    public static let catalogEmptyFilterMessage = "reader.speech.settings.catalog.emptyFilter"

    public static func catalogRow(for modelID: String, occurrence: Int = 0) -> String {
        let base = "reader.speech.settings.catalog.row.\(stableToken(for: modelID))"
        return occurrence > 0 ? "\(base).\(occurrence)" : base
    }

    public static let configProgressCard = "reader.speech.settings.configProgress"
    public static let configProgressBar = "reader.speech.settings.configProgress.bar"
    public static let configProgressMessage = "reader.speech.settings.configProgress.message"
    public static let configErrorBanner = "reader.speech.settings.configError"
    public static let configRetryButton = "reader.speech.settings.configError.retry"

    public static let resetLocalButton = "reader.speech.settings.resetLocal"
    public static let applyButton = "reader.speech.settings.apply"
    public static let doneButton = "reader.speech.settings.done"

    // MARK: - WAV Export Controls & Progress

    public static let exportButton = "reader.export.button"
    public static let exportProgressSheetRoot = "reader.export.progressSheet"
    public static let exportProgressDestination = "reader.export.progressSheet.destination"
    public static let exportProgressSummary = "reader.export.progressSheet.summary"
    public static let exportProgressBar = "reader.export.progressSheet.bar"
    public static let exportProgressText = "reader.export.progressSheet.text"
    public static let exportProgressPrivacyNote = "reader.export.progressSheet.privacyNote"
    public static let exportProgressNonCancelNote = "reader.export.progressSheet.nonCancelNote"
    public static let exportHideProgressButton = "reader.export.progressSheet.hideProgress"

    public static let exportBackgroundBanner = "reader.export.backgroundBanner"
    public static let exportReopenProgressButton = "reader.export.backgroundBanner.reopen"

    public static let exportOutcomeBanner = "reader.export.outcomeBanner"
    public static let exportOutcomeMetadata = "reader.export.outcomeBanner.metadata"
    public static let exportOutcomeRevealButton = "reader.export.outcomeBanner.reveal"
    public static let exportOutcomeRetryButton = "reader.export.outcomeBanner.retry"
    public static let exportOutcomeChooseDestinationButton = "reader.export.outcomeBanner.chooseDestination"
    public static let exportOutcomeReconnectButton = "reader.export.outcomeBanner.reconnect"
    public static let exportOutcomeDismissButton = "reader.export.outcomeBanner.dismiss"

    public static let exportOverwriteDialog = "reader.export.overwrite"
    public static let exportOverwriteReplaceButton = "reader.export.overwrite.replace"
    public static let exportOverwriteCancelButton = "reader.export.overwrite.cancel"

    /// Deterministic FNV-1a 64-bit hex token matching sibling UI modules.
    public static func stableToken(for value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
