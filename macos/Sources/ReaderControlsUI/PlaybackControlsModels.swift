import Foundation
import ReaderCore
import ReaderDesign

// MARK: - Playback Availability & Selection

/// High-level readiness state for the playback transport bar, provided by the app shell.
public enum PlaybackTransportAvailability: Hashable, Sendable {
    /// Worker bootstrap or document opening is in progress.
    case loading(message: String = "Starting…")
    /// Backend is ready, but no document is currently open.
    case noDocument(message: String = "No document open")
    /// A document is open and playback controls can operate.
    case ready
    /// Backend or playback is temporarily unavailable.
    case unavailable(message: String = "Playback unavailable")

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var defaultStatusMessage: String? {
        switch self {
        case let .loading(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Starting…" : trimmed
        case let .noDocument(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "No document open" : trimmed
        case .ready:
            return nil
        case let .unavailable(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Playback unavailable" : trimmed
        }
    }
}

/// Active selection-reading state surfaced in the transport bar alongside section progress.
public enum PlaybackSelectionState: Hashable, Sendable {
    /// Narrating normal document chunks rather than an ad-hoc text selection.
    case none
    /// Splitting and preparing a user-selected passage for narration.
    case preparing(preview: String? = nil)
    /// Actively narrating a sequence of selection chunks (`currentIndex` is zero-based).
    case active(currentIndex: Int, totalCount: Int, preview: String? = nil)

    public var isPresent: Bool {
        if case .none = self { return false }
        return true
    }

    public var isPreparing: Bool {
        if case .preparing = self { return true }
        return false
    }

    public var isActive: Bool {
        if case let .active(_, totalCount, _) = self {
            return totalCount > 0
        }
        return false
    }

    public var clampedCurrentIndex: Int? {
        guard case let .active(currentIndex, totalCount, _) = self, totalCount > 0 else {
            return nil
        }
        return min(max(currentIndex, 0), totalCount - 1)
    }

    public var clampedTotalCount: Int {
        guard case let .active(_, totalCount, _) = self else {
            return 0
        }
        return max(0, totalCount)
    }

    public var previewText: String? {
        let raw: String? = switch self {
        case .none: nil
        case let .preparing(preview): preview
        case let .active(_, _, preview): preview
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var fractionCompleted: Double {
        guard let index = clampedCurrentIndex, clampedTotalCount > 0 else {
            return 0.0
        }
        return min(max(Double(index + 1) / Double(clampedTotalCount), 0.0), 1.0)
    }

    public var progressCounterText: String? {
        guard let index = clampedCurrentIndex, clampedTotalCount > 0 else {
            return nil
        }
        return "\(index + 1) / \(clampedTotalCount)"
    }

    public var badgeTitle: String? {
        switch self {
        case .none:
            return nil
        case .preparing:
            return "Preparing selection…"
        case .active:
            if let counter = progressCounterText {
                return "Selection · \(counter)"
            }
            return "Selection"
        }
    }

    public var accessibilityDescription: String? {
        switch self {
        case .none:
            return nil
        case .preparing:
            return "Preparing selected text for narration"
        case .active:
            if let index = clampedCurrentIndex, clampedTotalCount > 0 {
                return "Reading selection, sentence \(index + 1) of \(clampedTotalCount)"
            }
            return "Reading selection"
        }
    }
}

// MARK: - Voice / Settings Entry Point

/// Immutable presentation state for the voice and speech settings entry point in the transport bar.
///
/// Detailed speech model configuration, remote catalog browsing, and backend URL editing live in
/// a separate settings surface presented by the app shell when this entry point is activated.
public struct VoiceSettingsEntryState: Hashable, Sendable {
    public let voiceName: String
    public let modelSummary: String?
    public let statusLabel: String?
    public let statusVariant: ReaderBadgeVariant?
    public let isLoading: Bool
    public let isEnabled: Bool

    public static let `default` = VoiceSettingsEntryState()

    public init(
        voiceName: String = ReaderPreferences.defaultVoice,
        modelSummary: String? = nil,
        statusLabel: String? = nil,
        statusVariant: ReaderBadgeVariant? = nil,
        isLoading: Bool = false,
        isEnabled: Bool = true
    ) {
        let trimmedVoice = voiceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voiceName = trimmedVoice.isEmpty ? ReaderPreferences.defaultVoice : trimmedVoice
        let trimmedSummary = modelSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelSummary = (trimmedSummary?.isEmpty == false) ? trimmedSummary : nil
        let trimmedStatus = statusLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.statusLabel = (trimmedStatus?.isEmpty == false) ? trimmedStatus : nil
        self.statusVariant = statusVariant
        self.isLoading = isLoading
        self.isEnabled = isEnabled
    }

    public var displayTitle: String {
        isLoading ? "Loading…" : voiceName
    }

    public var canOpenSettings: Bool {
        isEnabled && !isLoading
    }

    public var tooltipText: String {
        var lines: [String] = ["Voice & Speech Settings"]
        lines.append("Voice: \(voiceName)")
        if let modelSummary {
            lines.append(modelSummary)
        }
        if let statusLabel {
            lines.append(statusLabel)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Playback Transport Presentation State

/// Immutable presentation snapshot driving ``PlaybackTransportBar`` and its subcontrols.
///
/// The app shell maps session, document, playback, and preference models into this value type
/// without passing mutable state objects or duplicating domain business logic inside SwiftUI views.
public struct PlaybackTransportViewState: Hashable, Sendable {
    public let availability: PlaybackTransportAvailability
    public let playbackState: PlaybackState
    public let documentFormat: DocumentFormat?
    public let currentSectionIndex: Int
    public let totalSections: Int
    public let currentChunkIndex: Int
    public let totalChunks: Int
    public let sectionTitle: String?
    public let statusMessage: String?
    public let selection: PlaybackSelectionState
    public let speed: Double
    public let supportsLiveSpeed: Bool
    public let volume: Double
    public let isMuted: Bool
    public let autoAdvanceSections: Bool
    public let isQueueVisible: Bool
    public let queueCount: Int?
    public let voiceEntry: VoiceSettingsEntryState

    // Optional explicit shell capability overrides (nil falls back to deterministic presentation defaults).
    private let explicitCanPlayPause: Bool?
    private let explicitCanStop: Bool?
    private let explicitCanPreviousSentence: Bool?
    private let explicitCanNextSentence: Bool?
    private let explicitCanPreviousSection: Bool?
    private let explicitCanNextSection: Bool?
    private let explicitCanAdjustAudioControls: Bool?
    private let explicitCanToggleQueue: Bool?

    public static let idle = PlaybackTransportViewState(availability: .noDocument())

    public init(
        availability: PlaybackTransportAvailability = .ready,
        playbackState: PlaybackState = .idle,
        documentFormat: DocumentFormat? = nil,
        currentSectionIndex: Int = 0,
        totalSections: Int = 0,
        currentChunkIndex: Int = 0,
        totalChunks: Int = 0,
        sectionTitle: String? = nil,
        statusMessage: String? = nil,
        selection: PlaybackSelectionState = .none,
        speed: Double = ReaderPreferences.defaultSpeed,
        supportsLiveSpeed: Bool = true,
        volume: Double = ReaderPreferences.defaultVolume,
        isMuted: Bool = false,
        autoAdvanceSections: Bool = true,
        isQueueVisible: Bool = true,
        queueCount: Int? = nil,
        voiceEntry: VoiceSettingsEntryState = .default,
        canPlayPause: Bool? = nil,
        canStop: Bool? = nil,
        canPreviousSentence: Bool? = nil,
        canNextSentence: Bool? = nil,
        canPreviousSection: Bool? = nil,
        canNextSection: Bool? = nil,
        canAdjustAudioControls: Bool? = nil,
        canToggleQueue: Bool? = nil
    ) {
        self.availability = availability
        self.playbackState = playbackState
        self.documentFormat = documentFormat
        let safeTotalSections = max(0, totalSections)
        self.totalSections = safeTotalSections
        self.currentSectionIndex = safeTotalSections > 0
            ? min(max(currentSectionIndex, 0), safeTotalSections - 1)
            : 0
        let safeTotalChunks = max(0, totalChunks)
        self.totalChunks = safeTotalChunks
        self.currentChunkIndex = safeTotalChunks > 0
            ? min(max(currentChunkIndex, 0), safeTotalChunks - 1)
            : 0
        let trimmedTitle = sectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sectionTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let trimmedStatus = statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.statusMessage = (trimmedStatus?.isEmpty == false) ? trimmedStatus : nil
        self.selection = selection
        self.speed = PlaybackControlFormatting.clampedSpeed(speed)
        self.supportsLiveSpeed = supportsLiveSpeed
        self.volume = PlaybackControlFormatting.clampedVolume(volume)
        self.isMuted = isMuted
        self.autoAdvanceSections = autoAdvanceSections
        self.isQueueVisible = isQueueVisible
        self.queueCount = queueCount.map { max(0, $0) }
        self.voiceEntry = voiceEntry
        self.explicitCanPlayPause = canPlayPause
        self.explicitCanStop = canStop
        self.explicitCanPreviousSentence = canPreviousSentence
        self.explicitCanNextSentence = canNextSentence
        self.explicitCanPreviousSection = canPreviousSection
        self.explicitCanNextSection = canNextSection
        self.explicitCanAdjustAudioControls = canAdjustAudioControls
        self.explicitCanToggleQueue = canToggleQueue
    }

    // MARK: - Derived Presentation Properties

    /// Mirrors `Playback::toggle()` and `MainWindow`: both `.playing` and `.buffering` are active
    /// so the user can pause immediately even while audio is still buffering.
    public var isPlayingOrBuffering: Bool {
        playbackState.isActive
    }

    public var isBuffering: Bool {
        playbackState == .buffering
    }

    public var playPauseTitle: String {
        isPlayingOrBuffering ? "Pause" : "Play"
    }

    public var playPauseSymbolName: String {
        isPlayingOrBuffering ? "pause.fill" : "play.fill"
    }

    public var playPauseAccessibilityValue: String {
        switch playbackState {
        case .idle:
            selection.isPreparing ? "Preparing selection" : "Stopped"
        case .buffering:
            "Generating narration"
        case .playing:
            "Playing"
        case .paused:
            "Paused"
        }
    }

    public var playPauseAccessibilityHint: String {
        switch playbackState {
        case .idle:
            selection.isPreparing ? "Unavailable while preparing selected text" : "Starts narration"
        case .buffering:
            "Pauses narration while audio is generating"
        case .playing:
            "Pauses narration"
        case .paused:
            selection.isPreparing ? "Unavailable while preparing selected text" : "Resumes narration"
        }
    }

    public var isEffectivelyMuted: Bool {
        isMuted || volume <= PlaybackControlFormatting.muteEpsilon
    }

    public var effectiveVolume: Double {
        isMuted ? 0.0 : volume
    }

    public var resolvedStatusText: String {
        if let statusMessage {
            return statusMessage
        }
        if let unavailableMessage = availability.defaultStatusMessage {
            return unavailableMessage
        }
        if selection.isPreparing {
            return "Preparing selection…"
        }
        switch playbackState {
        case .buffering:
            return "Generating narration…"
        case .playing:
            return "Playing"
        case .paused:
            return "Paused"
        case .idle:
            return "Ready"
        }
    }

    /// Progress fraction (`0.0...1.0`) reflecting active selection narration when present,
    /// otherwise current sentence progress inside the active section.
    public var progressFraction: Double {
        if selection.isActive {
            return selection.fractionCompleted
        }
        guard totalChunks > 0 else { return 0.0 }
        return min(max(Double(currentChunkIndex + 1) / Double(totalChunks), 0.0), 1.0)
    }

    /// Concise sentence/chunk counter matching `MainWindow` (`"3 / 24"` or `"0 / 0"`).
    public var chunkProgressText: String {
        if let selectionCounter = selection.progressCounterText {
            return selectionCounter
        }
        guard totalChunks > 0 else { return "0 / 0" }
        return "\(currentChunkIndex + 1) / \(totalChunks)"
    }

    /// Human-readable section indicator (`"Chapter 2 of 10"`, `"Page 2 of 10"`, or `nil` when empty).
    public var sectionProgressText: String? {
        guard totalSections > 0 else { return nil }
        let unit: String = switch documentFormat {
        case .pdf: "Page"
        case .epub: "Chapter"
        case nil: "Section"
        }
        return "\(unit) \(currentSectionIndex + 1) of \(totalSections)"
    }

    public var previousSectionLabel: String {
        switch documentFormat {
        case .pdf: "Previous page"
        case .epub: "Previous chapter"
        case nil: "Previous chapter or page"
        }
    }

    public var nextSectionLabel: String {
        switch documentFormat {
        case .pdf: "Next page"
        case .epub: "Next chapter"
        case nil: "Next chapter or page"
        }
    }

    public var autoAdvanceTooltip: String {
        switch documentFormat {
        case .pdf: "Automatically continue to the next page when narration finishes"
        case .epub: "Automatically continue to the next chapter when narration finishes"
        case nil: "Automatically continue to the next chapter or page when narration finishes"
        }
    }

    public var effectiveQueueCount: Int {
        queueCount ?? totalChunks
    }

    // MARK: - Enablement

    public var canPlayPause: Bool {
        if let explicitCanPlayPause {
            return explicitCanPlayPause
        }
        guard availability.isReady else { return false }
        if selection.isPreparing {
            return isPlayingOrBuffering
        }
        if playbackState != .idle || selection.isActive {
            return true
        }
        return totalSections > 0 && totalChunks > 0
    }

    public var canStop: Bool {
        if let explicitCanStop {
            return explicitCanStop
        }
        guard availability.isReady else { return false }
        return playbackState != .idle || selection.isPresent
    }

    public var canPreviousSentence: Bool {
        if let explicitCanPreviousSentence {
            return explicitCanPreviousSentence
        }
        guard availability.isReady, !selection.isPreparing else { return false }
        if selection.isActive {
            return (selection.clampedCurrentIndex ?? 0) > 0
        }
        guard totalSections > 0 else { return false }
        return currentChunkIndex > 0 || currentSectionIndex > 0
    }

    public var canNextSentence: Bool {
        if let explicitCanNextSentence {
            return explicitCanNextSentence
        }
        guard availability.isReady, !selection.isPreparing else { return false }
        if selection.isActive {
            let index = selection.clampedCurrentIndex ?? 0
            return index + 1 < selection.clampedTotalCount
        }
        guard totalSections > 0 else { return false }
        return (currentChunkIndex + 1 < totalChunks) || (currentSectionIndex + 1 < totalSections)
    }

    public var canPreviousSection: Bool {
        if let explicitCanPreviousSection {
            return explicitCanPreviousSection
        }
        guard availability.isReady, totalSections > 0 else { return false }
        return currentSectionIndex > 0
    }

    public var canNextSection: Bool {
        if let explicitCanNextSection {
            return explicitCanNextSection
        }
        guard availability.isReady, totalSections > 0 else { return false }
        return currentSectionIndex + 1 < totalSections
    }

    public var canAdjustAudioControls: Bool {
        if let explicitCanAdjustAudioControls {
            return explicitCanAdjustAudioControls
        }
        return availability.isReady
    }

    public var canToggleQueue: Bool {
        if let explicitCanToggleQueue {
            return explicitCanToggleQueue
        }
        return availability.isReady
    }
}

// MARK: - Playback Transport Actions

/// Injected action callbacks connecting ``PlaybackTransportBar`` and its subcontrols to the app shell.
public struct PlaybackTransportActions: Sendable {
    public let onPlayPause: @MainActor @Sendable () -> Void
    public let onStop: @MainActor @Sendable () -> Void
    public let onPreviousSentence: @MainActor @Sendable () -> Void
    public let onNextSentence: @MainActor @Sendable () -> Void
    public let onPreviousSection: @MainActor @Sendable () -> Void
    public let onNextSection: @MainActor @Sendable () -> Void

    /// Invoked live as narration speed changes across `0.5...2.0`.
    public let onSpeedChange: @MainActor @Sendable (Double) -> Void
    /// Optional end-of-drag / discrete commit hook for narration speed (`0.5...2.0`).
    public let onSpeedCommit: (@MainActor @Sendable (Double) -> Void)?

    /// Invoked continuously during volume slider dragging (non-persisting live audio update).
    public let onVolumeChange: @MainActor @Sendable (Double) -> Void
    /// Invoked at end-of-drag or discrete adjustment to commit/persist volume (`0.0...1.0`).
    public let onVolumeCommit: @MainActor @Sendable (Double) -> Void
    /// Invoked when the mute button is activated.
    public let onToggleMute: @MainActor @Sendable () -> Void

    public let onToggleAutoAdvance: @MainActor @Sendable (Bool) -> Void
    public let onToggleQueueVisibility: @MainActor @Sendable (Bool) -> Void
    public let onOpenVoiceSettings: @MainActor @Sendable () -> Void

    public static let none = PlaybackTransportActions()

    public init(
        onPlayPause: @escaping @MainActor @Sendable () -> Void = {},
        onStop: @escaping @MainActor @Sendable () -> Void = {},
        onPreviousSentence: @escaping @MainActor @Sendable () -> Void = {},
        onNextSentence: @escaping @MainActor @Sendable () -> Void = {},
        onPreviousSection: @escaping @MainActor @Sendable () -> Void = {},
        onNextSection: @escaping @MainActor @Sendable () -> Void = {},
        onSpeedChange: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
        onSpeedCommit: (@MainActor @Sendable (Double) -> Void)? = nil,
        onVolumeChange: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
        onVolumeCommit: @escaping @MainActor @Sendable (Double) -> Void = { _ in },
        onToggleMute: @escaping @MainActor @Sendable () -> Void = {},
        onToggleAutoAdvance: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        onToggleQueueVisibility: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        onOpenVoiceSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.onPlayPause = onPlayPause
        self.onStop = onStop
        self.onPreviousSentence = onPreviousSentence
        self.onNextSentence = onNextSentence
        self.onPreviousSection = onPreviousSection
        self.onNextSection = onNextSection
        self.onSpeedChange = onSpeedChange
        self.onSpeedCommit = onSpeedCommit
        self.onVolumeChange = onVolumeChange
        self.onVolumeCommit = onVolumeCommit
        self.onToggleMute = onToggleMute
        self.onToggleAutoAdvance = onToggleAutoAdvance
        self.onToggleQueueVisibility = onToggleQueueVisibility
        self.onOpenVoiceSettings = onOpenVoiceSettings
    }
}

// MARK: - Reading Appearance Presentation State & Actions

/// Visual style for the theme selector control.
public enum ThemeSelectorStyle: Hashable, Sendable {
    /// Adapts from segmented theme pills to a compact menu on narrow widths.
    case adaptive
    /// Inline segmented pills with live palette swatches.
    case segmented
    /// Compact drop-down menu with theme swatches.
    case menu
}

/// Immutable presentation snapshot driving ``ReadingAppearanceControlsView`` and its subcontrols.
public struct ReadingAppearanceViewState: Hashable, Sendable {
    public let theme: ReaderTheme
    public let fontSize: Int
    public let isThemeEnabled: Bool
    public let isTypographyEnabled: Bool
    public let showsTypographyControls: Bool
    public let isLoading: Bool

    public static let `default` = ReadingAppearanceViewState()

    public init(
        theme: ReaderTheme = .light,
        fontSize: Int = ReaderTypography.defaultFontSize,
        isThemeEnabled: Bool = true,
        isTypographyEnabled: Bool = true,
        showsTypographyControls: Bool = true,
        isLoading: Bool = false
    ) {
        self.theme = theme
        self.fontSize = ReaderTypography.clampedFontSize(fontSize)
        self.isThemeEnabled = isThemeEnabled
        self.isTypographyEnabled = isTypographyEnabled
        self.showsTypographyControls = showsTypographyControls
        self.isLoading = isLoading
    }

    public var canSelectTheme: Bool {
        isThemeEnabled && !isLoading
    }

    public var canDecreaseFontSize: Bool {
        isTypographyEnabled && !isLoading && ReaderTypography.canDecreaseFontSize(from: fontSize)
    }

    public var canIncreaseFontSize: Bool {
        isTypographyEnabled && !isLoading && ReaderTypography.canIncreaseFontSize(from: fontSize)
    }

    public var decreasedFontSize: Int {
        ReaderTypography.decreasedFontSize(from: fontSize)
    }

    public var increasedFontSize: Int {
        ReaderTypography.increasedFontSize(from: fontSize)
    }

    public var formattedFontSize: String {
        "\(fontSize) pt"
    }

    public var fontSizeAccessibilityValue: String {
        "\(fontSize) points"
    }
}

/// Injected action callbacks connecting ``ReadingAppearanceControlsView`` to the app shell.
public struct ReadingAppearanceActions: Sendable {
    public let onSelectTheme: @MainActor @Sendable (ReaderTheme) -> Void
    public let onChangeFontSize: @MainActor @Sendable (Int) -> Void

    public static let none = ReadingAppearanceActions()

    public init(
        onSelectTheme: @escaping @MainActor @Sendable (ReaderTheme) -> Void = { _ in },
        onChangeFontSize: @escaping @MainActor @Sendable (Int) -> Void = { _ in }
    ) {
        self.onSelectTheme = onSelectTheme
        self.onChangeFontSize = onChangeFontSize
    }
}

// MARK: - Formatting, Range Clamping & Slider Intent State

/// Pure formatting and clamping helpers shared by playback controls and tests.
public enum PlaybackControlFormatting {
    public static let speedRange: ClosedRange<Double> = ReaderPreferences.speedRange // 0.5...2.0
    public static let volumeRange: ClosedRange<Double> = ReaderPreferences.volumeRange // 0.0...1.0
    public static let speedAccessibilityStep: Double = 0.05
    public static let volumeAccessibilityStep: Double = 0.05
    public static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    public static let muteEpsilon: Double = 0.0001

    public static func clampedSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return ReaderPreferences.defaultSpeed }
        let clamped = min(max(value, speedRange.lowerBound), speedRange.upperBound)
        return (clamped * 100.0).rounded() / 100.0
    }

    public static func clampedVolume(_ value: Double) -> Double {
        guard value.isFinite else { return ReaderPreferences.defaultVolume }
        let clamped = min(max(value, volumeRange.lowerBound), volumeRange.upperBound)
        return (clamped * 100.0).rounded() / 100.0
    }

    public static func steppedSpeed(from current: Double, delta: Double) -> Double {
        guard delta.isFinite else { return clampedSpeed(current) }
        return clampedSpeed(clampedSpeed(current) + delta)
    }

    public static func steppedVolume(from current: Double, delta: Double) -> Double {
        guard delta.isFinite else { return clampedVolume(current) }
        return clampedVolume(clampedVolume(current) + delta)
    }

    /// Formats narration speed matching `desktop/main_window.cpp` (`"1.00×"`).
    public static func formattedSpeed(_ value: Double) -> String {
        String(format: "%.2f×", clampedSpeed(value))
    }

    /// Formats narration speed for VoiceOver (`"1.00 times"`).
    public static func accessibilitySpeedValue(_ value: Double) -> String {
        String(format: "%.2f times", clampedSpeed(value))
    }

    /// Formats volume percentage matching `desktop/main_window.cpp` (`"100%"`).
    public static func formattedVolumePercentage(_ value: Double, isMuted: Bool = false) -> String {
        let percent = isMuted ? 0 : Int((clampedVolume(value) * 100.0).rounded())
        return "\(percent)%"
    }

    /// Formats volume for VoiceOver (`"Muted, 0%"` or `"75%"`).
    public static func accessibilityVolumeValue(_ value: Double, isMuted: Bool = false) -> String {
        let clamped = clampedVolume(value)
        if isMuted || clamped <= muteEpsilon {
            return "Muted, 0%"
        }
        return "\(Int((clamped * 100.0).rounded()))%"
    }

    /// Resolves the appropriate SF Symbol for volume and mute state.
    public static func volumeSymbolName(volume: Double, isMuted: Bool) -> String {
        let clamped = clampedVolume(volume)
        if isMuted || clamped <= muteEpsilon {
            return "speaker.slash.fill"
        }
        if clamped < 0.34 {
            return "speaker.wave.1.fill"
        }
        if clamped < 0.67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }
}

/// Deterministic state machine distinguishing continuous drag updates from end-of-drag
/// or discrete commit intents on sliders.
public struct SliderIntentTracker: Hashable, Sendable {
    public enum UpdateKind: Hashable, Sendable {
        /// Emitted while the user is actively dragging the slider thumb.
        case continuous(Double)
        /// Emitted for non-drag discrete adjustments (keyboard arrows, VoiceOver, programmatic steps).
        case discreteCommit(Double)
    }

    public private(set) var isDragging: Bool = false
    public private(set) var draftValue: Double?
    private var hasChangedDuringDrag: Bool = false
    private let range: ClosedRange<Double>

    public init(range: ClosedRange<Double>) {
        self.range = range
    }

    public func displayedValue(fallback: Double) -> Double {
        clamp(isDragging ? (draftValue ?? fallback) : fallback)
    }

    public mutating func beginEditing(currentValue: Double) {
        isDragging = true
        draftValue = clamp(currentValue)
        hasChangedDuringDrag = false
    }

    public mutating func updateValue(_ rawValue: Double) -> UpdateKind {
        let clamped = clamp(rawValue)
        if isDragging {
            draftValue = clamped
            hasChangedDuringDrag = true
            return .continuous(clamped)
        }
        draftValue = nil
        hasChangedDuringDrag = false
        return .discreteCommit(clamped)
    }

    /// Completes an active drag interaction, returning the final committed value if it changed during drag.
    public mutating func endEditing(fallback: Double) -> Double? {
        let shouldCommit = isDragging && hasChangedDuringDrag
        let finalValue = clamp(draftValue ?? fallback)
        isDragging = false
        draftValue = nil
        hasChangedDuringDrag = false
        return shouldCommit ? finalValue : nil
    }

    private func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return range.lowerBound }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return (clamped * 100.0).rounded() / 100.0
    }
}
