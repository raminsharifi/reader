import ReaderCore
import ReaderDesign
import SwiftUI

// MARK: - Progress Indicator

/// Slim section or active-selection progress indicator matching `QProgressBar#SectionProgress`.
public struct PlaybackProgressIndicator: View {
    public let fraction: Double
    public let isIndeterminate: Bool
    public let isSelectionProgress: Bool
    public let accessibilityLabelText: String
    public let accessibilityValueText: String

    @ResolvedControlsThemeStyle private var style

    public init(
        fraction: Double,
        isIndeterminate: Bool = false,
        isSelectionProgress: Bool = false,
        accessibilityLabelText: String = "Sentence progress",
        accessibilityValueText: String? = nil
    ) {
        let clamped = fraction.isFinite ? min(max(fraction, 0.0), 1.0) : 0.0
        self.fraction = clamped
        self.isIndeterminate = isIndeterminate
        self.isSelectionProgress = isSelectionProgress
        self.accessibilityLabelText = accessibilityLabelText
        if let accessibilityValueText {
            self.accessibilityValueText = accessibilityValueText
        } else if isIndeterminate {
            self.accessibilityValueText = "Preparing"
        } else {
            self.accessibilityValueText = "\(Int((clamped * 100.0).rounded()))%"
        }
    }

    public var body: some View {
        let barHeight: CGFloat = style.accessibility.prefersEmphasizedBorders ? 5 : 4

        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            let fillWidth = isIndeterminate
                ? width * 0.35
                : width * CGFloat(fraction)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(style.palette.border.color.opacity(0.65))

                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: style.palette.theme == .light
                                ? [style.palette.progressAccent.color, style.palette.primary.color]
                                : isSelectionProgress
                                ? [style.palette.playbackAccent.color, style.palette.foilAccent.color]
                                : [style.palette.accent.color, style.palette.auroraSecondary.color, style.palette.foilAccent.color],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(fillWidth, fraction > 0 || isIndeterminate ? barHeight : 0))
                    .opacity(isIndeterminate ? 0.72 : 1.0)
                    .animation(
                        style.accessibility.reduceMotion || isIndeterminate ? nil : .smooth(duration: 0.32),
                        value: fraction
                    )
            }
        }
        .frame(height: barHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(accessibilityValueText)
        .accessibilityIdentifier(ControlsAccessibilityID.progressBar)
    }
}

// MARK: - Active Selection Indicator

/// Non-color-dependent pill indicator surfaced whenever narration is preparing or reading a selection.
public struct ActiveSelectionIndicator: View {
    public let selection: PlaybackSelectionState

    @ResolvedControlsThemeStyle private var style

    public init(selection: PlaybackSelectionState) {
        self.selection = selection
    }

    public var body: some View {
        if let badgeTitle = selection.badgeTitle {
            let palette = style.palette
            let background = selection.isPreparing ? palette.surfaceAlt : palette.highlightBackground
            let foreground = selection.isPreparing ? palette.textMuted : palette.highlightForeground
            let border = selection.isPreparing ? palette.border : palette.accent

            HStack(spacing: 5) {
                if selection.isPreparing && !style.accessibility.reduceMotion {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "text.quote")
                        .font(style.typography.uiBadgeFont)
                        .accessibilityHidden(true)
                }

                Text(badgeTitle)
                    .font(style.typography.uiBadgeFont)
                    .monospacedDigit()
                    .playbackNumber(
                        Double(selection.clampedCurrentIndex ?? 0),
                        reduceMotion: style.accessibility.reduceMotion
                    )
                    .lineLimit(1)
            }
            .foregroundStyle(foreground.color)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(background.color)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(border.color, lineWidth: style.borderWidth)
            )
            .help(selection.previewText ?? badgeTitle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Active selection")
            .accessibilityValue(selection.accessibilityDescription ?? badgeTitle)
            .accessibilityIdentifier(ControlsAccessibilityID.selectionIndicator)
        }
    }
}

// MARK: - Live Speed Control (0.5–2.0×)

/// Live narration speed slider (`0.50×–2.00×`) with tabular readout, quick preset menu, and keyboard/VoiceOver support.
public struct PlaybackSpeedControl: View {
    public let speed: Double
    public let isEnabled: Bool
    public let supportsLiveSpeed: Bool
    public let isCompact: Bool
    public let onSpeedChange: @MainActor @Sendable (Double) -> Void
    public let onSpeedCommit: (@MainActor @Sendable (Double) -> Void)?

    @ResolvedControlsThemeStyle private var style
    @State private var tracker = SliderIntentTracker(range: PlaybackControlFormatting.speedRange)

    public init(
        speed: Double,
        isEnabled: Bool = true,
        supportsLiveSpeed: Bool = true,
        isCompact: Bool = false,
        onSpeedChange: @escaping @MainActor @Sendable (Double) -> Void,
        onSpeedCommit: (@MainActor @Sendable (Double) -> Void)? = nil
    ) {
        self.speed = PlaybackControlFormatting.clampedSpeed(speed)
        self.isEnabled = isEnabled
        self.supportsLiveSpeed = supportsLiveSpeed
        self.isCompact = isCompact
        self.onSpeedChange = onSpeedChange
        self.onSpeedCommit = onSpeedCommit
    }

    public init(
        speed: Binding<Double>,
        isEnabled: Bool = true,
        supportsLiveSpeed: Bool = true,
        isCompact: Bool = false,
        onCommit: (@MainActor @Sendable (Double) -> Void)? = nil
    ) {
        self.init(
            speed: speed.wrappedValue,
            isEnabled: isEnabled,
            supportsLiveSpeed: supportsLiveSpeed,
            isCompact: isCompact,
            onSpeedChange: { value in
                speed.wrappedValue = value
            },
            onSpeedCommit: onCommit
        )
    }

    private var displayedSpeed: Double {
        tracker.displayedValue(fallback: speed)
    }

    public var body: some View {
        let palette = style.palette
        let sliderWidth: CGFloat = isCompact ? 96 : 126

        HStack(spacing: isCompact ? 6 : 8) {
            if !isCompact {
                Text("Speed")
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
                    .fixedSize()
            }

            Slider(
                value: Binding(
                    get: { displayedSpeed },
                    set: { handleSliderValue($0) }
                ),
                in: PlaybackControlFormatting.speedRange,
                onEditingChanged: { editing in
                    handleEditingChanged(editing)
                }
            )
            .tint(palette.accent.color)
            .frame(minWidth: sliderWidth, idealWidth: sliderWidth, maxWidth: isCompact ? 136 : 148)
            .disabled(!isEnabled)
            .focusable(isEnabled)
            .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow]) { press in
                guard isEnabled else { return .ignored }
                let delta: Double = (press.key == .rightArrow || press.key == .upArrow)
                    ? PlaybackControlFormatting.speedAccessibilityStep
                    : -PlaybackControlFormatting.speedAccessibilityStep
                let stepped = PlaybackControlFormatting.steppedSpeed(from: displayedSpeed, delta: delta)
                onSpeedChange(stepped)
                onSpeedCommit?(stepped)
                return .handled
            }
            .help(supportsLiveSpeed
                ? "Narration speed (0.50× to 2.00×, updates live)"
                : "Narration speed (0.50× to 2.00×)")
            .accessibilityLabel("Narration speed")
            .accessibilityValue(PlaybackControlFormatting.accessibilitySpeedValue(displayedSpeed))
            .accessibilityIdentifier(ControlsAccessibilityID.speedSlider)
            .accessibilityAdjustableActionIfEnabled(isEnabled) { direction in
                let delta: Double = switch direction {
                case .increment: PlaybackControlFormatting.speedAccessibilityStep
                case .decrement: -PlaybackControlFormatting.speedAccessibilityStep
                @unknown default: 0
                }
                guard delta != 0 else { return }
                let stepped = PlaybackControlFormatting.steppedSpeed(from: displayedSpeed, delta: delta)
                onSpeedChange(stepped)
                onSpeedCommit?(stepped)
            }

            Menu {
                ForEach(PlaybackControlFormatting.speedPresets, id: \.self) { preset in
                    Button {
                        let clamped = PlaybackControlFormatting.clampedSpeed(preset)
                        onSpeedChange(clamped)
                        onSpeedCommit?(clamped)
                    } label: {
                        HStack {
                            Text(PlaybackControlFormatting.formattedSpeed(preset))
                            if abs(displayedSpeed - preset) < 0.005 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(PlaybackControlFormatting.formattedSpeed(displayedSpeed))
                    .font(style.typography.uiMutedFont)
                    .monospacedDigit()
                    .playbackNumber(
                        displayedSpeed * 100,
                        reduceMotion: style.accessibility.reduceMotion || tracker.isDragging
                    )
                    .foregroundStyle(isEnabled ? palette.text.color : palette.textMuted.color)
                    .frame(minWidth: 42, alignment: .trailing)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!isEnabled)
            .help("Choose a preset narration speed")
            .accessibilityLabel("Narration speed presets")
            .accessibilityValue(PlaybackControlFormatting.accessibilitySpeedValue(displayedSpeed))
            .accessibilityIdentifier(ControlsAccessibilityID.speedValueLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ControlsAccessibilityID.speedControl)
    }

    private func handleEditingChanged(_ editing: Bool) {
        if editing {
            tracker.beginEditing(currentValue: speed)
        } else if let finalSpeed = tracker.endEditing(fallback: speed) {
            onSpeedCommit?(finalSpeed)
        }
    }

    private func handleSliderValue(_ rawValue: Double) {
        switch tracker.updateValue(rawValue) {
        case let .continuous(value):
            onSpeedChange(value)
        case let .discreteCommit(value):
            onSpeedChange(value)
            onSpeedCommit?(value)
        }
    }
}

// MARK: - Volume & Mute Control

/// Volume slider (`0%–100%`) and mute toggle separating continuous drag updates from end-of-drag commit intents.
public struct PlaybackVolumeControl: View {
    public let volume: Double
    public let isMuted: Bool
    public let isEnabled: Bool
    public let isCompact: Bool
    public let onVolumeChange: @MainActor @Sendable (Double) -> Void
    public let onVolumeCommit: @MainActor @Sendable (Double) -> Void
    public let onToggleMute: @MainActor @Sendable () -> Void

    @ResolvedControlsThemeStyle private var style
    @State private var tracker = SliderIntentTracker(range: PlaybackControlFormatting.volumeRange)

    public init(
        volume: Double,
        isMuted: Bool = false,
        isEnabled: Bool = true,
        isCompact: Bool = false,
        onVolumeChange: @escaping @MainActor @Sendable (Double) -> Void,
        onVolumeCommit: @escaping @MainActor @Sendable (Double) -> Void,
        onToggleMute: @escaping @MainActor @Sendable () -> Void
    ) {
        self.volume = PlaybackControlFormatting.clampedVolume(volume)
        self.isMuted = isMuted
        self.isEnabled = isEnabled
        self.isCompact = isCompact
        self.onVolumeChange = onVolumeChange
        self.onVolumeCommit = onVolumeCommit
        self.onToggleMute = onToggleMute
    }

    private var effectiveInputVolume: Double {
        isMuted ? 0.0 : volume
    }

    private var displayedVolume: Double {
        tracker.displayedValue(fallback: effectiveInputVolume)
    }

    private var isDisplayedMuted: Bool {
        if tracker.isDragging {
            return displayedVolume <= PlaybackControlFormatting.muteEpsilon
        }
        return isMuted || displayedVolume <= PlaybackControlFormatting.muteEpsilon
    }

    public var body: some View {
        let palette = style.palette
        let sliderWidth: CGFloat = isCompact ? 84 : 112

        HStack(spacing: isCompact ? 6 : 8) {
            Button(action: onToggleMute) {
                Image(systemName: PlaybackControlFormatting.volumeSymbolName(
                    volume: displayedVolume,
                    isMuted: isDisplayedMuted
                ))
                .accessibilityHidden(true)
            }
            .buttonStyle(CompactControlButtonStyle(isChecked: isDisplayedMuted, isSquare: true))
            .disabled(!isEnabled)
            .help(isDisplayedMuted ? "Unmute narration" : "Mute narration")
            .accessibilityLabel(isDisplayedMuted ? "Unmute" : "Mute")
            .accessibilityValue(PlaybackControlFormatting.accessibilityVolumeValue(
                displayedVolume,
                isMuted: isDisplayedMuted
            ))
            .accessibilityAddTraits(isDisplayedMuted ? .isSelected : [])
            .accessibilityIdentifier(ControlsAccessibilityID.muteButton)

            Slider(
                value: Binding(
                    get: { displayedVolume },
                    set: { handleSliderValue($0) }
                ),
                in: PlaybackControlFormatting.volumeRange,
                onEditingChanged: { editing in
                    handleEditingChanged(editing)
                }
            )
            .tint(palette.accent.color)
            .frame(minWidth: sliderWidth, idealWidth: sliderWidth, maxWidth: isCompact ? 124 : 132)
            .disabled(!isEnabled)
            .focusable(isEnabled)
            .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow]) { press in
                guard isEnabled else { return .ignored }
                let delta: Double = (press.key == .rightArrow || press.key == .upArrow)
                    ? PlaybackControlFormatting.volumeAccessibilityStep
                    : -PlaybackControlFormatting.volumeAccessibilityStep
                let stepped = PlaybackControlFormatting.steppedVolume(from: displayedVolume, delta: delta)
                onVolumeCommit(stepped)
                return .handled
            }
            .help("Narration volume")
            .accessibilityLabel("Volume")
            .accessibilityValue(PlaybackControlFormatting.accessibilityVolumeValue(
                displayedVolume,
                isMuted: isDisplayedMuted
            ))
            .accessibilityIdentifier(ControlsAccessibilityID.volumeSlider)
            .accessibilityAdjustableActionIfEnabled(isEnabled) { direction in
                let delta: Double = switch direction {
                case .increment: PlaybackControlFormatting.volumeAccessibilityStep
                case .decrement: -PlaybackControlFormatting.volumeAccessibilityStep
                @unknown default: 0
                }
                guard delta != 0 else { return }
                let stepped = PlaybackControlFormatting.steppedVolume(from: displayedVolume, delta: delta)
                onVolumeCommit(stepped)
            }

            Text(PlaybackControlFormatting.formattedVolumePercentage(
                displayedVolume,
                isMuted: isDisplayedMuted
            ))
            .font(style.typography.uiMutedFont)
            .monospacedDigit()
            .playbackNumber(
                isDisplayedMuted ? 0 : displayedVolume * 100,
                reduceMotion: style.accessibility.reduceMotion || tracker.isDragging
            )
            .lineLimit(1)
            .foregroundStyle(palette.textMuted.color)
            .frame(minWidth: 36, alignment: .trailing)
            .accessibilityHidden(true)
            .accessibilityIdentifier(ControlsAccessibilityID.volumeValueLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ControlsAccessibilityID.volumeControl)
    }

    private func handleEditingChanged(_ editing: Bool) {
        if editing {
            tracker.beginEditing(currentValue: effectiveInputVolume)
        } else if let finalVolume = tracker.endEditing(fallback: effectiveInputVolume) {
            onVolumeCommit(finalVolume)
        }
    }

    private func handleSliderValue(_ rawValue: Double) {
        switch tracker.updateValue(rawValue) {
        case let .continuous(value):
            onVolumeChange(value)
        case let .discreteCommit(value):
            onVolumeCommit(value)
        }
    }
}

// MARK: - Auto-Advance Toggle

/// Native macOS checkbox toggle controlling automatic chapter/page advancement.
public struct AutoAdvanceToggle: View {
    public let isOn: Bool
    public let isEnabled: Bool
    public let tooltip: String
    public let onToggle: @MainActor @Sendable (Bool) -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        isOn: Bool,
        isEnabled: Bool = true,
        tooltip: String = "Automatically continue to the next chapter or page when narration finishes",
        onToggle: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        self.isOn = isOn
        self.isEnabled = isEnabled
        self.tooltip = tooltip
        self.onToggle = onToggle
    }

    public init(
        isOn: Binding<Bool>,
        isEnabled: Bool = true,
        tooltip: String = "Automatically continue to the next chapter or page when narration finishes"
    ) {
        self.init(
            isOn: isOn.wrappedValue,
            isEnabled: isEnabled,
            tooltip: tooltip,
            onToggle: { isOn.wrappedValue = $0 }
        )
    }

    public var body: some View {
        Toggle(
            isOn: Binding(
                get: { isOn },
                set: { onToggle($0) }
            )
        ) {
            Text("Auto-advance")
                .font(style.typography.uiBodyFont)
                .foregroundStyle(isEnabled ? style.palette.text.color : style.palette.textMuted.color)
                .lineLimit(1)
                .fixedSize()
        }
        .toggleStyle(.checkbox)
        .tint(style.palette.accent.color)
        .disabled(!isEnabled)
        .help(tooltip)
        .accessibilityLabel("Auto-advance")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityIdentifier(ControlsAccessibilityID.autoAdvanceToggle)
    }
}

// MARK: - Queue Visibility Toggle

/// Checkable button toggling visibility of the Speech Queue panel, matching `MainWindow` queue control.
public struct QueueVisibilityToggle: View {
    public let isVisible: Bool
    public let itemCount: Int?
    public let isEnabled: Bool
    public let isCompact: Bool
    public let onToggle: @MainActor @Sendable (Bool) -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        isVisible: Bool,
        itemCount: Int? = nil,
        isEnabled: Bool = true,
        isCompact: Bool = false,
        onToggle: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        self.isVisible = isVisible
        self.itemCount = itemCount.map { max(0, $0) }
        self.isEnabled = isEnabled
        self.isCompact = isCompact
        self.onToggle = onToggle
    }

    public init(
        isVisible: Binding<Bool>,
        itemCount: Int? = nil,
        isEnabled: Bool = true,
        isCompact: Bool = false
    ) {
        self.init(
            isVisible: isVisible.wrappedValue,
            itemCount: itemCount,
            isEnabled: isEnabled,
            isCompact: isCompact,
            onToggle: { isVisible.wrappedValue = $0 }
        )
    }

    public var body: some View {
        Button {
            onToggle(!isVisible)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isVisible && style.accessibility.differentiateWithoutColor
                    ? "checkmark.circle.fill"
                    : "list.bullet")
                    .accessibilityHidden(true)

                Text("Queue")
                    .lineLimit(1)

                if !isCompact, let itemCount, itemCount > 0 {
                    Text("\(itemCount)")
                        .font(style.typography.uiBadgeFont)
                        .monospacedDigit()
                        .opacity(0.86)
                }
            }
        }
        .buttonStyle(CompactControlButtonStyle(isChecked: isVisible))
        .disabled(!isEnabled)
        .help(isVisible ? "Hide speech queue" : "Show speech queue")
        .accessibilityLabel("Speech queue")
        .accessibilityValue(accessibilityValueText)
        .accessibilityAddTraits(isVisible ? .isSelected : [])
        .accessibilityIdentifier(ControlsAccessibilityID.queueVisibilityToggle)
    }

    private var accessibilityValueText: String {
        let visibility = isVisible ? "Shown" : "Hidden"
        if let itemCount {
            let unit = itemCount == 1 ? "sentence" : "sentences"
            return "\(visibility), \(itemCount) \(unit)"
        }
        return visibility
    }
}

// MARK: - Voice / Settings Entry Point

/// Compact entry point button surfacing the active voice and opening the shell's speech/voice settings sheet.
public struct VoiceSettingsEntryButton: View {
    public let state: VoiceSettingsEntryState
    public let isCompact: Bool
    public let onOpenSettings: @MainActor @Sendable () -> Void

    @ResolvedControlsThemeStyle private var style

    public init(
        state: VoiceSettingsEntryState,
        isCompact: Bool = false,
        onOpenSettings: @escaping @MainActor @Sendable () -> Void
    ) {
        self.state = state
        self.isCompact = isCompact
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        let isWarning = !state.isLoading && state.statusVariant == .warning

        Button(action: onOpenSettings) {
            HStack(spacing: 5) {
                if state.isLoading {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityHidden(true)
                    }
                } else {
                    Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "waveform")
                        .accessibilityHidden(true)
                }

                Text(state.displayTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: isCompact ? 96 : 140, alignment: .leading)

                if !state.isLoading {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(0.75)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(CompactControlButtonStyle(isChecked: false, isWarning: isWarning))
        .disabled(!state.canOpenSettings)
        .help(state.tooltipText)
        .accessibilityLabel("Voice and speech settings")
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint("Opens voice and speech model settings")
        .accessibilityIdentifier(ControlsAccessibilityID.voiceSettingsButton)
    }

    private var accessibilityValueText: String {
        if state.isLoading {
            return "Loading speech model"
        }
        var parts = [state.voiceName]
        if let statusLabel = state.statusLabel {
            parts.append(statusLabel)
        } else if let modelSummary = state.modelSummary {
            parts.append(modelSummary)
        }
        return parts.joined(separator: ", ")
    }
}
