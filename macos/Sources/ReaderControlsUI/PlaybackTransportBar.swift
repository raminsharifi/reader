import ReaderCore
import ReaderDesign
import SwiftUI

/// Production reusable native macOS playback transport bar matching Phonon themes and `desktop/main_window.cpp`.
///
/// Consumes immutable ``PlaybackTransportViewState`` and dispatches user intents through
/// ``PlaybackTransportActions`` without depending on `ReaderState` or embedding domain business logic.
/// The enclosing app shell owns global menu commands and keyboard shortcuts.
public struct PlaybackTransportBar: View {
    public let state: PlaybackTransportViewState
    public let actions: PlaybackTransportActions
    public let layoutMode: ControlsLayoutMode

    @ResolvedControlsThemeStyle private var style
    @State private var measuredWidth: CGFloat = ControlsLayoutTier.compactWidthThreshold

    public init(
        state: PlaybackTransportViewState,
        actions: PlaybackTransportActions = .none,
        layoutMode: ControlsLayoutMode = .adaptive
    ) {
        self.state = state
        self.actions = actions
        self.layoutMode = layoutMode
    }

    private var activeTier: ControlsLayoutTier {
        layoutMode.resolvedTier(
            availableWidth: measuredWidth,
            dynamicTypeSize: style.accessibility.dynamicTypeSize
        )
    }

    public var body: some View {
        let palette = style.palette
        let tier = activeTier

        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: style.borderWidth)

            VStack(spacing: tier == .narrow ? 7 : 9) {
                progressIndicator

                if tier != .regular {
                    compactOscilloscopeRibbon
                }

                switch tier {
                case .regular:
                    regularLayout
                case .compact:
                    compactLayout
                case .narrow:
                    narrowLayout
                }
            }
            .padding(.horizontal, tier == .narrow ? 12 : (tier == .compact ? 16 : 20))
            .padding(.top, 9)
            .padding(.bottom, 11)
        }
        .background(
            LinearGradient(
                colors: [
                    palette.surface.color,
                    palette.highlightBackground.color.opacity(palette.colorScheme == .dark ? 0.14 : 0.08),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .observeContainerWidth($measuredWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback controls")
        .accessibilityIdentifier(ControlsAccessibilityID.transportBarRoot)
    }

    // MARK: - Progress Bar

    private var progressIndicator: some View {
        let label = state.selection.isPresent
            ? "Selection narration progress"
            : "Sentence progress"
        let value: String = if state.selection.isPreparing {
            "Preparing selection"
        } else if let selectionDescription = state.selection.accessibilityDescription {
            selectionDescription
        } else if state.totalChunks > 0 {
            "Sentence \(state.currentChunkIndex + 1) of \(state.totalChunks), \(Int((state.progressFraction * 100.0).rounded()))%"
        } else {
            "No readable sentences"
        }

        return PlaybackProgressIndicator(
            fraction: state.progressFraction,
            isIndeterminate: state.selection.isPreparing,
            isSelectionProgress: state.selection.isPresent,
            accessibilityLabelText: label,
            accessibilityValueText: value
        )
        .resetProgressMotion(for: state)
    }

    private var regularOscilloscopeDeck: some View {
        let palette = style.palette
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        return LiveHarmonicOscilloscopeView(
            playbackState: state.availability.isReady ? state.playbackState : .idle,
            speed: state.speed,
            isMuted: state.isEffectivelyMuted
        )
        .readerThemeStyle(style)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(minWidth: 76, idealWidth: 146, maxWidth: 210)
        .frame(height: 28)
        .background(shape.fill(palette.surfaceAlt.color.opacity(0.72)))
        .overlay(
            shape.strokeBorder(
                state.playbackState == .playing && !state.isEffectivelyMuted
                    ? palette.accent.color.opacity(0.55)
                    : palette.border.color.opacity(0.75),
                lineWidth: style.borderWidth
            )
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var compactOscilloscopeRibbon: some View {
        LiveHarmonicOscilloscopeView(
            playbackState: state.availability.isReady ? state.playbackState : .idle,
            speed: state.speed,
            isMuted: state.isEffectivelyMuted
        )
        .readerThemeStyle(style)
        .frame(maxWidth: .infinity)
        .frame(height: 15)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Responsive Layouts

    private var regularLayout: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                transportButtons(isCompact: false)

                statusAndProgressCluster(alignment: .leading)
                    .frame(minWidth: 96, maxWidth: .infinity, alignment: .leading)

                ViewThatFits(in: .horizontal) {
                    regularOscilloscopeDeck
                    Color.clear.frame(width: 0, height: 1)
                }

                HStack(spacing: 8) {
                    VoiceSettingsEntryButton(
                        state: state.voiceEntry,
                        isCompact: false,
                        onOpenSettings: actions.onOpenVoiceSettings
                    )

                    QueueVisibilityToggle(
                        isVisible: state.isQueueVisible,
                        itemCount: state.effectiveQueueCount > 0 ? state.effectiveQueueCount : nil,
                        isEnabled: state.canToggleQueue,
                        isCompact: false,
                        onToggle: actions.onToggleQueueVisibility
                    )
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    Spacer(minLength: 0)

                    regularSpeedControl

                    Divider()
                        .frame(height: 16)
                        .overlay(style.palette.border.color)

                    regularVolumeControl

                    Divider()
                        .frame(height: 16)
                        .overlay(style.palette.border.color)

                    autoAdvanceControl

                    Spacer(minLength: 0)
                }

                HStack(spacing: 12) {
                    compactSpeedControl
                    compactVolumeControl
                    autoAdvanceControl
                }

                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        compactSpeedControl
                        compactVolumeControl
                    }
                    autoAdvanceControl
                }
            }
        }
    }

    private var compactLayout: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                transportButtons(isCompact: false)

                statusAndProgressCluster(alignment: .leading)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    compactSpeedControl
                    compactVolumeControl
                    Spacer(minLength: 4)
                    autoAdvanceControl
                    compactVoiceControl
                    compactQueueControl
                }

                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        compactSpeedControl
                        Spacer(minLength: 4)
                        compactVolumeControl
                    }

                    HStack(spacing: 10) {
                        autoAdvanceControl
                        Spacer(minLength: 4)
                        compactVoiceControl
                        compactQueueControl
                    }
                }

                narrowSecondaryControls
            }
        }
    }

    private var narrowLayout: some View {
        VStack(spacing: 8) {
            transportButtons(isCompact: true)
                .frame(maxWidth: .infinity, alignment: .center)

            statusAndProgressCluster(alignment: .center)
                .frame(maxWidth: .infinity, alignment: .center)

            narrowSecondaryControls
        }
    }

    private var narrowSecondaryControls: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    compactSpeedControl
                    compactVolumeControl
                }

                VStack(spacing: 6) {
                    compactSpeedControl
                    compactVolumeControl
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    autoAdvanceControl
                    Spacer(minLength: 4)
                    compactVoiceControl
                    compactQueueControl
                }

                VStack(spacing: 6) {
                    autoAdvanceControl

                    HStack(spacing: 8) {
                        compactVoiceControl
                        compactQueueControl
                    }
                }
            }
        }
    }

    private var regularSpeedControl: some View {
        PlaybackSpeedControl(
            speed: state.speed,
            isEnabled: state.canAdjustAudioControls,
            supportsLiveSpeed: state.supportsLiveSpeed,
            isCompact: false,
            onSpeedChange: actions.onSpeedChange,
            onSpeedCommit: actions.onSpeedCommit
        )
    }

    private var compactSpeedControl: some View {
        PlaybackSpeedControl(
            speed: state.speed,
            isEnabled: state.canAdjustAudioControls,
            supportsLiveSpeed: state.supportsLiveSpeed,
            isCompact: true,
            onSpeedChange: actions.onSpeedChange,
            onSpeedCommit: actions.onSpeedCommit
        )
    }

    private var regularVolumeControl: some View {
        PlaybackVolumeControl(
            volume: state.volume,
            isMuted: state.isMuted,
            isEnabled: state.canAdjustAudioControls,
            isCompact: false,
            onVolumeChange: actions.onVolumeChange,
            onVolumeCommit: actions.onVolumeCommit,
            onToggleMute: actions.onToggleMute
        )
    }

    private var compactVolumeControl: some View {
        PlaybackVolumeControl(
            volume: state.volume,
            isMuted: state.isMuted,
            isEnabled: state.canAdjustAudioControls,
            isCompact: true,
            onVolumeChange: actions.onVolumeChange,
            onVolumeCommit: actions.onVolumeCommit,
            onToggleMute: actions.onToggleMute
        )
    }

    private var autoAdvanceControl: some View {
        AutoAdvanceToggle(
            isOn: state.autoAdvanceSections,
            isEnabled: state.canAdjustAudioControls,
            tooltip: state.autoAdvanceTooltip,
            onToggle: actions.onToggleAutoAdvance
        )
    }

    private var compactVoiceControl: some View {
        VoiceSettingsEntryButton(
            state: state.voiceEntry,
            isCompact: true,
            onOpenSettings: actions.onOpenVoiceSettings
        )
    }

    private var compactQueueControl: some View {
        QueueVisibilityToggle(
            isVisible: state.isQueueVisible,
            itemCount: nil,
            isEnabled: state.canToggleQueue,
            isCompact: true,
            onToggle: actions.onToggleQueueVisibility
        )
    }

    // MARK: - Transport Cluster

    private func transportButtons(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 5 : 6) {
            Button(action: actions.onPreviousSection) {
                Image(systemName: "backward.end.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportIconButtonStyle(isCompact: isCompact))
            .disabled(!state.canPreviousSection)
            .help(state.previousSectionLabel)
            .accessibilityLabel(state.previousSectionLabel)
            .accessibilityIdentifier(ControlsAccessibilityID.previousSectionButton)

            Button(action: actions.onPreviousSentence) {
                Image(systemName: "chevron.backward")
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportIconButtonStyle(isCompact: isCompact))
            .disabled(!state.canPreviousSentence)
            .help("Previous sentence")
            .accessibilityLabel("Previous sentence")
            .accessibilityIdentifier(ControlsAccessibilityID.previousSentenceButton)

            playPauseButton(isCompact: isCompact)

            Button(action: actions.onStop) {
                Image(systemName: "stop.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportIconButtonStyle(isCompact: isCompact))
            .disabled(!state.canStop)
            .help("Stop narration")
            .accessibilityLabel("Stop")
            .accessibilityIdentifier(ControlsAccessibilityID.stopButton)

            Button(action: actions.onNextSentence) {
                Image(systemName: "chevron.forward")
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportIconButtonStyle(isCompact: isCompact))
            .disabled(!state.canNextSentence)
            .help("Next sentence")
            .accessibilityLabel("Next sentence")
            .accessibilityIdentifier(ControlsAccessibilityID.nextSentenceButton)

            Button(action: actions.onNextSection) {
                Image(systemName: "forward.end.fill")
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportIconButtonStyle(isCompact: isCompact))
            .disabled(!state.canNextSection)
            .help(state.nextSectionLabel)
            .accessibilityLabel(state.nextSectionLabel)
            .accessibilityIdentifier(ControlsAccessibilityID.nextSectionButton)
        }
    }

    private func playPauseButton(isCompact: Bool) -> some View {
        Button(action: actions.onPlayPause) {
            HStack(spacing: 6) {
                PlaybackActionIcon(
                    state: state.playbackState,
                    size: (16 * min(style.typography.dynamicTypeScale, 1.4)).rounded(),
                    reduceMotion: style.accessibility.reduceMotion
                )

                // Reserve the longer title's width even when the action is Play.
                Text(verbatim: "Pause")
                    .hidden()
                    .overlay(alignment: .leading) {
                        Text(state.playPauseTitle)
                            .contentTransition(style.accessibility.reduceMotion ? .identity : .opacity)
                            .animation(style.accessibility.transitionAnimation, value: state.playPauseTitle)
                    }
                    .lineLimit(1)
            }
        }
        .buttonStyle(TransportPlayPauseButtonStyle(isCompact: isCompact))
        .disabled(!state.canPlayPause)
        .help(state.isBuffering ? "Pause while generating narration" : "Play or pause narration")
        .accessibilityLabel(state.playPauseTitle)
        .accessibilityValue(state.playPauseAccessibilityValue)
        .accessibilityHint(state.playPauseAccessibilityHint)
        .accessibilityIdentifier(ControlsAccessibilityID.playPauseButton)
    }

    // MARK: - Status, Selection & Position Cluster

    private func statusAndProgressCluster(alignment: HorizontalAlignment) -> some View {
        let palette = style.palette

        return VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 6) {
                statusWave

                if state.selection.isPresent {
                    ActiveSelectionIndicator(selection: state.selection)
                }

                Text(state.resolvedStatusText)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(state.resolvedStatusText)
                    .accessibilityLabel("Playback status")
                    .accessibilityValue(state.resolvedStatusText)
                    .accessibilityIdentifier(ControlsAccessibilityID.statusLabel)
            }

            if let positionSummary = formattedPositionSummary {
                Text(positionSummary)
                    .font(style.typography.uiBadgeFont)
                    .monospacedDigit()
                    .playbackNumber(
                        Double(state.selection.clampedCurrentIndex ?? state.currentChunkIndex),
                        reduceMotion: style.accessibility.reduceMotion
                    )
                    .resetProgressMotion(for: state)
                    .foregroundStyle(palette.textMuted.color.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(state.sectionTitle ?? positionSummary)
                    .accessibilityLabel("Reading position")
                    .accessibilityValue(positionSummary)
                    .accessibilityIdentifier(ControlsAccessibilityID.positionLabel)
            }
        }
    }

    @ViewBuilder
    private var statusWave: some View {
        let wave = PlaybackWave(state: state)
        let indicator = PlaybackWaveView(wave: wave, reduceMotion: style.accessibility.reduceMotion)
            .foregroundStyle(wave == .resting ? style.palette.textMuted.color : style.palette.accent.color)

        if wave == .waiting {
            indicator
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.availability.isLoading ? "Loading" : "Generating narration")
                .accessibilityIdentifier(ControlsAccessibilityID.bufferingIndicator)
        } else if state.availability.isReady {
            indicator.accessibilityHidden(true)
        }
    }

    private var formattedPositionSummary: String? {
        guard state.availability.isReady else { return nil }
        var parts: [String] = []
        if let sectionText = state.sectionProgressText {
            parts.append(sectionText)
        }
        if state.selection.isActive, let selectionCounter = state.selection.progressCounterText {
            parts.append("Selection \(selectionCounter)")
        } else if state.totalChunks > 0 {
            parts.append("Sentence \(state.chunkProgressText)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
