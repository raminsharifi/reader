import CoreGraphics
import Foundation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Alias for ``PlaybackTransportViewState`` used across the live transport binding layer.
public typealias PlaybackTransportSnapshot = PlaybackTransportViewState

/// Alias for ``ReadingAppearanceViewState`` used across the live appearance binding layer.
public typealias ReadingAppearanceSnapshot = ReadingAppearanceViewState

/// Pure `@MainActor` projection helpers mapping live ``AppModel`` state onto immutable
/// `ReaderControlsUI` presentation snapshots and deterministic capability flags.
@MainActor
public enum ReaderTransportProjection {
    /// Formats a raw voice preference value for display, matching `desktop/main_window.cpp`
    /// where the sentinel `"default"` voice renders as `"Default"`.
    public static func displayVoiceName(for rawVoice: String) -> String {
        let trimmed = rawVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ReaderPreferences.defaultModelVoice {
            return "Default"
        }
        return trimmed
    }

    /// Maps session lifecycle and active document readiness onto ``PlaybackTransportAvailability``.
    public static func availability(for appModel: AppModel) -> PlaybackTransportAvailability {
        if appModel.isShutDown {
            return .unavailable(message: "Playback unavailable")
        }
        if appModel.bootstrapState.isBootstrapping {
            return .loading(message: nonEmpty(appModel.statusMessage) ?? "Starting…")
        }
        if case let .failed(error) = appModel.bootstrapState {
            return .unavailable(message: error.localizedDescription)
        }
        if !appModel.isWorkerReady {
            if appModel.bootstrapState == .idle {
                return .loading(message: nonEmpty(appModel.statusMessage) ?? "Starting…")
            }
            return .unavailable(message: nonEmpty(appModel.statusMessage) ?? "Playback unavailable")
        }
        if appModel.document.isOpening {
            return .loading(message: nonEmpty(appModel.statusMessage) ?? "Opening document…")
        }
        if !appModel.document.hasDocument {
            return .noDocument(message: "No document open")
        }
        return .ready
    }

    /// Maps live selection chunking and narration queue state onto ``PlaybackSelectionState``.
    public static func selectionState(
        for appModel: AppModel,
        preparingPreview: String? = nil
    ) -> PlaybackSelectionState {
        if appModel.playback.isChunkingSelection {
            return .preparing(preview: preparingPreview)
        }
        if appModel.playback.isNarratingSelection {
            return .active(
                currentIndex: appModel.playback.selectionIndex,
                totalCount: appModel.playback.selectionChunks.count,
                preview: appModel.playback.currentSelectionText
            )
        }
        return .none
    }

    /// Whether audio controls (speed, volume, mute, auto-advance) are currently interactive.
    public static func canAdjustAudioControls(for appModel: AppModel) -> Bool {
        availability(for: appModel).isReady
    }

    /// Whether Play/Pause is currently actionable.
    ///
    /// - Returns `false` unconditionally while selection chunking is in flight (`isChunkingSelection`).
    /// - Keeps Pause/Resume enabled whenever playback is non-idle (`.buffering`, `.playing`, `.paused`).
    /// - When idle (including after selection playback failure), requires a non-empty current section.
    public static func canPlayPause(for appModel: AppModel) -> Bool {
        guard availability(for: appModel).isReady else {
            return false
        }
        if appModel.playback.isChunkingSelection {
            return false
        }
        if appModel.playback.state != .idle {
            return true
        }
        return appModel.document.hasSections && !appModel.document.currentChunks.isEmpty
    }

    /// Whether Stop is currently actionable (enabled for active, paused, or selection-preparing states).
    public static func canStop(for appModel: AppModel) -> Bool {
        guard availability(for: appModel).isReady else {
            return false
        }
        return appModel.playback.state != .idle
            || appModel.playback.isChunkingSelection
            || appModel.playback.isNarratingSelection
    }

    /// Exact previous-sentence availability accounting for active selection queue bounds and
    /// cross-section non-empty section lookup (matching `MainWindow::nextSentence(-1, true)`).
    public static func canSkipPreviousSentence(for appModel: AppModel) -> Bool {
        guard availability(for: appModel).isReady,
              !appModel.playback.isChunkingSelection else {
            return false
        }
        if appModel.playback.isNarratingSelection {
            return appModel.playback.selectionIndex > 0
        }
        guard let activeDocument = appModel.document.activeDocument,
              !activeDocument.sections.isEmpty else {
            return false
        }
        return activeDocument.nextSentence(
            from: appModel.document.position,
            delta: -1,
            crossSection: true
        ) != nil
    }

    /// Exact next-sentence availability accounting for active selection queue bounds and
    /// cross-section non-empty section lookup (matching `MainWindow::nextSentence(1, true)`).
    public static func canSkipNextSentence(for appModel: AppModel) -> Bool {
        guard availability(for: appModel).isReady,
              !appModel.playback.isChunkingSelection else {
            return false
        }
        if appModel.playback.isNarratingSelection {
            return appModel.playback.selectionIndex + 1 < appModel.playback.selectionChunks.count
        }
        guard let activeDocument = appModel.document.activeDocument,
              !activeDocument.sections.isEmpty else {
            return false
        }
        return activeDocument.nextSentence(
            from: appModel.document.position,
            delta: 1,
            crossSection: true
        ) != nil
    }

    /// Whether navigating to the previous chapter/page is currently available.
    public static func canSkipPreviousSection(for appModel: AppModel) -> Bool {
        availability(for: appModel).isReady && appModel.document.canNavigatePreviousSection
    }

    /// Whether navigating to the next chapter/page is currently available.
    public static func canSkipNextSection(for appModel: AppModel) -> Bool {
        availability(for: appModel).isReady && appModel.document.canNavigateNextSection
    }

    /// Whether toggling Speech Queue visibility is currently available.
    public static func canToggleQueue(for appModel: AppModel) -> Bool {
        !appModel.isShutDown && appModel.document.hasDocument
    }

    /// Maps ``SpeechSettingsModel`` and active voice preferences onto ``VoiceSettingsEntryState``.
    public static func voiceEntryState(for appModel: AppModel) -> VoiceSettingsEntryState {
        let settings = appModel.speechSettings
        let isConfiguring = settings.isConfiguring
        let isStarting = !settings.isInitialized && (appModel.bootstrapState.isBootstrapping || appModel.bootstrapState == .idle)
        let isLoading = isConfiguring || isStarting
        let isEnabled = appModel.isWorkerReady && !appModel.isShutDown && !isConfiguring

        let statusLabel: String
        let statusVariant: ReaderBadgeVariant
        if isConfiguring {
            statusLabel = settings.progressMessage ?? "Preparing speech model…"
            statusVariant = .neutral
        } else {
            statusLabel = settings.readinessLabel
            switch settings.readinessBadge {
            case .starting:
                statusVariant = .neutral
            case .offlineReady, .speechServer:
                statusVariant = .ok
            case .modelNotCached:
                statusVariant = .warning
            }
        }

        let summary: String
        if settings.activeTarget.isRemote, !settings.activeTarget.backend.isEmpty {
            summary = "\(settings.modelSummary)\n\(settings.activeTarget.backend)"
        } else {
            summary = settings.modelSummary
        }

        return VoiceSettingsEntryState(
            voiceName: displayVoiceName(for: appModel.preferences.activeVoice),
            modelSummary: summary,
            statusLabel: statusLabel,
            statusVariant: statusVariant,
            isLoading: isLoading,
            isEnabled: isEnabled
        )
    }

    /// Resolves the transport bar status text prioritizing active errors, lifecycle loading,
    /// speech model configuration, OCR, WAV export progress, and live playback state.
    public static func resolvedStatusMessage(
        for appModel: AppModel,
        availability: PlaybackTransportAvailability
    ) -> String? {
        if appModel.isShutDown {
            return "Playback unavailable"
        }
        if case let .failed(error) = appModel.bootstrapState {
            return error.localizedDescription
        }
        if appModel.bootstrapState.isBootstrapping {
            return nonEmpty(appModel.statusMessage) ?? "Starting…"
        }
        if appModel.document.isOpening {
            return nonEmpty(appModel.statusMessage) ?? "Opening document…"
        }
        if appModel.speechSettings.isConfiguring {
            return appModel.speechSettings.progressMessage
                ?? nonEmpty(appModel.statusMessage)
                ?? "Preparing speech model…"
        }
        if appModel.export.isExporting {
            if appModel.export.isProgressPresented, let progressText = appModel.export.progressText {
                return progressText
            }
            return nonEmpty(appModel.statusMessage) ?? "Export continuing in background…"
        }
        if appModel.ocr.isRecognizing {
            return "Running offline OCR…"
        }
        if appModel.playback.isChunkingSelection {
            return "Preparing selection…"
        }
        if case .noDocument = availability {
            if let openError = appModel.document.openError {
                return openError.localizedDescription
            }
            if let lastError = appModel.lastError {
                return lastError.localizedDescription
            }
            let message = nonEmpty(appModel.statusMessage)
            if message == nil || message == "Ready" {
                return nil
            }
            return message
        }
        if let message = nonEmpty(appModel.statusMessage) {
            return message
        }
        if let lastError = appModel.lastError {
            return lastError.localizedDescription
        }
        return nil
    }

    /// Projects live ``AppModel`` state onto an immutable ``PlaybackTransportSnapshot``.
    public static func transportSnapshot(
        for appModel: AppModel,
        liveSpeedOverride: Double? = nil,
        liveVolumeOverride: Double? = nil,
        preparingSelectionPreview: String? = nil
    ) -> PlaybackTransportSnapshot {
        let currentAvailability = availability(for: appModel)
        let currentSelection = selectionState(
            for: appModel,
            preparingPreview: preparingSelectionPreview
        )
        let audioControlsEnabled = canAdjustAudioControls(for: appModel)
        let effectiveSpeed = audioControlsEnabled
            ? (liveSpeedOverride ?? appModel.preferences.speed)
            : appModel.preferences.speed
        let effectiveVolume = audioControlsEnabled
            ? (liveVolumeOverride ?? appModel.preferences.volume)
            : appModel.preferences.volume
        let clampedVolume = PlaybackControlFormatting.clampedVolume(effectiveVolume)
        let isMuted = clampedVolume <= PlaybackControlFormatting.muteEpsilon

        let activeDoc = appModel.document.activeDocument
        let section = appModel.document.currentSection
        let queueCount: Int? = if appModel.playback.isNarratingSelection {
            appModel.playback.selectionChunks.count
        } else if appModel.document.hasDocument {
            appModel.document.currentChunks.count
        } else {
            nil
        }

        return PlaybackTransportSnapshot(
            availability: currentAvailability,
            playbackState: appModel.playback.state,
            documentFormat: activeDoc?.format,
            currentSectionIndex: appModel.document.position.sectionIndex,
            totalSections: appModel.document.sectionCount,
            currentChunkIndex: appModel.document.position.chunkIndex,
            totalChunks: appModel.document.currentChunks.count,
            sectionTitle: section?.title,
            statusMessage: resolvedStatusMessage(for: appModel, availability: currentAvailability),
            selection: currentSelection,
            speed: effectiveSpeed,
            supportsLiveSpeed: appModel.playback.supportsLiveRate,
            volume: clampedVolume,
            isMuted: isMuted,
            autoAdvanceSections: appModel.preferences.autoAdvanceSections,
            isQueueVisible: appModel.isQueuePanelVisible,
            queueCount: queueCount,
            voiceEntry: voiceEntryState(for: appModel),
            canPlayPause: canPlayPause(for: appModel),
            canStop: canStop(for: appModel),
            canPreviousSentence: canSkipPreviousSentence(for: appModel),
            canNextSentence: canSkipNextSentence(for: appModel),
            canPreviousSection: canSkipPreviousSection(for: appModel),
            canNextSection: canSkipNextSection(for: appModel),
            canAdjustAudioControls: audioControlsEnabled,
            canToggleQueue: canToggleQueue(for: appModel)
        )
    }

    /// Projects live ``AppModel`` preferences and lifecycle readiness onto ``ReadingAppearanceSnapshot``.
    public static func appearanceSnapshot(
        for appModel: AppModel,
        showsTypographyControls: Bool = true
    ) -> ReadingAppearanceSnapshot {
        let isLoading = !appModel.isShutDown
            && (appModel.bootstrapState.isBootstrapping || (!appModel.isWorkerReady && appModel.bootstrapState == .idle))
        let isInteractive = appModel.isWorkerReady && !appModel.isShutDown
        return ReadingAppearanceSnapshot(
            theme: appModel.preferences.theme,
            fontSize: appModel.preferences.fontSize,
            isThemeEnabled: isInteractive,
            isTypographyEnabled: isInteractive,
            showsTypographyControls: showsTypographyControls,
            isLoading: isLoading
        )
    }

    /// Resolves an explicit ``ControlsLayoutTier`` for ``ReadingAppearanceControlsView`` from
    /// parent-owned width and Dynamic Type size so embedded header controls never claim
    /// `maxWidth: .infinity` or fight sibling flexible spacers.
    public static func resolveAppearanceLayoutTier(
        availableWidth: CGFloat?,
        showsTypographyControls: Bool = true,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> ControlsLayoutTier {
        if dynamicTypeSize.isAccessibilitySize {
            return .narrow
        }
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
            return .regular
        }
        let scale = max(ReaderTypography.dynamicTypeMultiplier(for: dynamicTypeSize), 1.0)
        let narrowThreshold = ReadingAppearanceControlsView.narrowWidthThreshold(
            showsTypographyControls: showsTypographyControls
        ) * scale
        let compactThreshold = ReadingAppearanceControlsView.compactWidthThreshold(
            showsTypographyControls: showsTypographyControls
        ) * scale
        if availableWidth < narrowThreshold {
            return .narrow
        }
        if availableWidth < compactThreshold {
            return .compact
        }
        return .regular
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
