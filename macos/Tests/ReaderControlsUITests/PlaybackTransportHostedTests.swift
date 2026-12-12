import AppKit
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import SwiftUI
import Testing

extension ReaderControlsUITestSuites {
@Suite("PlaybackTransportBar & Audio Controls Hosted Tests", .serialized)
@MainActor
struct PlaybackTransportHostedTests {
    // MARK: - Transport Callbacks & Pause While Buffering

    @Test("Transport buttons invoke callbacks and support pausing while buffering")
    func transportCallbacksAndPauseWhileBuffering() throws {
        var playPauseCount = 0
        var stopCount = 0
        var prevSentenceCount = 0
        var nextSentenceCount = 0
        var prevSectionCount = 0
        var nextSectionCount = 0
        var autoAdvanceValues: [Bool] = []
        var queueValues: [Bool] = []
        var voiceSettingsCount = 0

        let actions = PlaybackTransportActions(
            onPlayPause: { playPauseCount += 1 },
            onStop: { stopCount += 1 },
            onPreviousSentence: { prevSentenceCount += 1 },
            onNextSentence: { nextSentenceCount += 1 },
            onPreviousSection: { prevSectionCount += 1 },
            onNextSection: { nextSectionCount += 1 },
            onToggleAutoAdvance: { autoAdvanceValues.append($0) },
            onToggleQueueVisibility: { queueValues.append($0) },
            onOpenVoiceSettings: { voiceSettingsCount += 1 }
        )

        let bufferingState = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .buffering,
            documentFormat: .epub,
            currentSectionIndex: 2,
            totalSections: 6,
            currentChunkIndex: 4,
            totalChunks: 20,
            sectionTitle: "Chapter 3",
            speed: 1.15,
            volume: 0.8,
            isMuted: false,
            autoAdvanceSections: true,
            isQueueVisible: true,
            voiceEntry: VoiceSettingsEntryState(
                voiceName: "Easton",
                modelSummary: "Bundled Phonon model",
                statusLabel: "Offline ready",
                statusVariant: .ok
            )
        )

        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: bufferingState, actions: actions, layoutMode: .fixed(.regular))
        )
        defer { fixture.close() }

        // Buffering state MUST present Pause, stay enabled, show buffering indicator, and invoke onPlayPause
        let playPauseElement = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(HostedControlsFixture.accessibilityEnabled(of: playPauseElement))
        #expect(HostedControlsFixture.accessibilityLabel(of: playPauseElement) == "Pause")
        #expect(HostedControlsFixture.accessibilityValueString(of: playPauseElement) == "Generating narration")
        #expect(fixture.accessibilityElement(identifier: ControlsAccessibilityID.bufferingIndicator) != nil)

        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(playPauseCount == 1)

        // All navigation, stop, queue, auto-advance, and voice settings controls fire callbacks
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.nextSentenceButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.previousSectionButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.nextSectionButton))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.autoAdvanceToggle))
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.voiceSettingsButton))

        #expect(stopCount == 1)
        #expect(prevSentenceCount == 1)
        #expect(nextSentenceCount == 1)
        #expect(prevSectionCount == 1)
        #expect(nextSectionCount == 1)
        #expect(queueValues == [false])
        #expect(autoAdvanceValues == [false])
        #expect(voiceSettingsCount == 1)

        // Verify EPUB section labels
        let prevSection = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.previousSectionButton))
        let nextSection = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.nextSectionButton))
        #expect(HostedControlsFixture.accessibilityLabel(of: prevSection) == "Previous chapter")
        #expect(HostedControlsFixture.accessibilityLabel(of: nextSection) == "Next chapter")
    }

    @Test("PDF documents surface page terminology and boundary navigation buttons disable cleanly")
    func pdfTerminologyAndNavigationBoundaries() throws {
        var prevSectionCount = 0
        var prevSentenceCount = 0
        var stopCount = 0

        let actions = PlaybackTransportActions(
            onStop: { stopCount += 1 },
            onPreviousSentence: { prevSentenceCount += 1 },
            onPreviousSection: { prevSectionCount += 1 }
        )

        let firstPageIdle = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .idle,
            documentFormat: .pdf,
            currentSectionIndex: 0,
            totalSections: 5,
            currentChunkIndex: 0,
            totalChunks: 10
        )

        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: firstPageIdle, actions: actions, layoutMode: .fixed(.regular))
        )
        defer { fixture.close() }

        let prevSection = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.previousSectionButton))
        let nextSection = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.nextSectionButton))
        let prevSentence = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))
        let nextSentence = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.nextSentenceButton))
        let stopButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        let playPause = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))

        #expect(HostedControlsFixture.accessibilityLabel(of: prevSection) == "Previous page")
        #expect(HostedControlsFixture.accessibilityLabel(of: nextSection) == "Next page")
        #expect(HostedControlsFixture.accessibilityLabel(of: playPause) == "Play")
        #expect(!HostedControlsFixture.accessibilityEnabled(of: prevSection))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: prevSentence))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: stopButton))
        #expect(HostedControlsFixture.accessibilityEnabled(of: nextSection))
        #expect(HostedControlsFixture.accessibilityEnabled(of: nextSentence))
        #expect(HostedControlsFixture.accessibilityEnabled(of: playPause))

        // Disabled controls must not fire actions
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.previousSectionButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        #expect(prevSectionCount == 0)
        #expect(prevSentenceCount == 0)
        #expect(stopCount == 0)
    }

    // MARK: - Loading & Disabled States

    @Test("Loading, no-document, and unavailable states disable playback controls and voice loading disables entry")
    func loadingAndDisabledStates() throws {
        var playPauseCount = 0
        var voiceCount = 0
        var queueCount = 0

        let actions = PlaybackTransportActions(
            onPlayPause: { playPauseCount += 1 },
            onToggleQueueVisibility: { _ in queueCount += 1 },
            onOpenVoiceSettings: { voiceCount += 1 }
        )

        let loadingState = PlaybackTransportViewState(
            availability: .loading(message: "Opening Book.epub…"),
            playbackState: .idle,
            voiceEntry: VoiceSettingsEntryState(
                voiceName: "Easton",
                isLoading: true,
                isEnabled: true
            )
        )

        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: loadingState, actions: actions, layoutMode: .fixed(.regular))
        )
        defer { fixture.close() }

        let playPause = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        let stop = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        let queue = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        let voice = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.voiceSettingsButton))
        let status = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.statusLabel))
        let speedSlider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        let volumeSlider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))

        #expect(!HostedControlsFixture.accessibilityEnabled(of: playPause))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: stop))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: queue))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: voice))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: speedSlider))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: volumeSlider))
        #expect(HostedControlsFixture.accessibilityValueString(of: status) == "Opening Book.epub…")
        #expect(HostedControlsFixture.accessibilityValueString(of: voice) == "Loading speech model")

        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.voiceSettingsButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(!fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(!fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(!fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(!fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(playPauseCount == 0)
        #expect(voiceCount == 0)
        #expect(queueCount == 0)

        // Unavailable state also disables transport
        let unavailableState = PlaybackTransportViewState(
            availability: .unavailable(message: "Speech worker offline"),
            voiceEntry: VoiceSettingsEntryState(voiceName: "Easton", isEnabled: false)
        )
        fixture.update(rootView: PlaybackTransportBar(state: unavailableState, actions: actions, layoutMode: .fixed(.regular)))
        let updatedStatus = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.statusLabel))
        #expect(HostedControlsFixture.accessibilityValueString(of: updatedStatus) == "Speech worker offline")
        #expect(!HostedControlsFixture.accessibilityEnabled(of: try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))))
    }

    // MARK: - Progress & Active Selection Indication

    @Test("Progress bar and active selection badge reflect preparing and active selection narration")
    func progressAndActiveSelectionIndication() throws {
        let preparingState = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .idle,
            documentFormat: .epub,
            currentSectionIndex: 0,
            totalSections: 3,
            currentChunkIndex: 1,
            totalChunks: 12,
            selection: .preparing(preview: "Selected passage…")
        )

        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: preparingState, actions: .none, layoutMode: .fixed(.regular))
        )
        defer { fixture.close() }

        let prepBadge = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.selectionIndicator))
        #expect(HostedControlsFixture.accessibilityValueString(of: prepBadge) == "Preparing selected text for narration")
        let prepProgress = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.progressBar))
        #expect(HostedControlsFixture.accessibilityLabel(of: prepProgress) == "Selection narration progress")
        #expect(HostedControlsFixture.accessibilityValueString(of: prepProgress) == "Preparing selection")
        // Stop is enabled while preparing selection so user can cancel,
        // while Play is disabled even though the document has chunks (AppModel idle Play cancels selection).
        var playPauseCount = 0
        var stopCount = 0
        var prevSentenceCount = 0
        var nextSentenceCount = 0
        let actions = PlaybackTransportActions(
            onPlayPause: { playPauseCount += 1 },
            onStop: { stopCount += 1 },
            onPreviousSentence: { prevSentenceCount += 1 },
            onNextSentence: { nextSentenceCount += 1 }
        )
        fixture.update(rootView: PlaybackTransportBar(state: preparingState, actions: actions, layoutMode: .fixed(.regular)))

        #expect(!preparingState.canPlayPause)
        #expect(preparingState.canStop)
        let prepPlayPause = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        let prepStop = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        let prepPrevSentence = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))
        let prepNextSentence = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.nextSentenceButton))

        #expect(!HostedControlsFixture.accessibilityEnabled(of: prepPlayPause))
        #expect(HostedControlsFixture.accessibilityLabel(of: prepPlayPause) == "Play")
        #expect(HostedControlsFixture.accessibilityValueString(of: prepPlayPause) == "Preparing selection")
        #expect(HostedControlsFixture.accessibilityEnabled(of: prepStop))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: prepPrevSentence))
        #expect(!HostedControlsFixture.accessibilityEnabled(of: prepNextSentence))

        // Direct disabled actions without pre-filtering must not fire callbacks
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))
        #expect(!fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.nextSentenceButton))
        #expect(playPauseCount == 0)
        #expect(prevSentenceCount == 0)
        #expect(nextSentenceCount == 0)

        // Stop remains active so user can cancel selection preparation
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.stopButton))
        #expect(stopCount == 1)

        // Paused + selection preparing also disables Play while keeping Stop
        let pausedPreparingState = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .paused,
            documentFormat: .epub,
            currentSectionIndex: 0,
            totalSections: 3,
            currentChunkIndex: 1,
            totalChunks: 12,
            selection: .preparing(preview: "Selected passage…")
        )
        #expect(!pausedPreparingState.canPlayPause)
        #expect(pausedPreparingState.canStop)

        // Actual buffering keeps Pause enabled (both normal and active selection buffering)
        let bufferingSelectionState = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .buffering,
            documentFormat: .epub,
            currentSectionIndex: 0,
            totalSections: 3,
            currentChunkIndex: 0,
            totalChunks: 12,
            selection: .active(currentIndex: 0, totalCount: 4, preview: "First selected sentence.")
        )
        fixture.update(rootView: PlaybackTransportBar(state: bufferingSelectionState, actions: actions, layoutMode: .fixed(.regular)))
        let bufferingPlayPause = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(HostedControlsFixture.accessibilityEnabled(of: bufferingPlayPause))
        #expect(HostedControlsFixture.accessibilityLabel(of: bufferingPlayPause) == "Pause")
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(playPauseCount == 1)

        // Active selection chunk 2 of 4 (0-based index 1)
        let activeSelectionState = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .playing,
            documentFormat: .epub,
            currentSectionIndex: 0,
            totalSections: 3,
            currentChunkIndex: 0,
            totalChunks: 12,
            selection: .active(currentIndex: 1, totalCount: 4, preview: "Second selected sentence.")
        )
        fixture.update(rootView: PlaybackTransportBar(state: activeSelectionState, actions: .none, layoutMode: .fixed(.regular)))

        let activeBadge = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.selectionIndicator))
        #expect(HostedControlsFixture.accessibilityValueString(of: activeBadge) == "Reading selection, sentence 2 of 4")
        let activeProgress = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.progressBar))
        #expect(HostedControlsFixture.accessibilityValueString(of: activeProgress) == "Reading selection, sentence 2 of 4")
        #expect(activeSelectionState.progressFraction == 0.5)
        // Within active selection (index 1 of 4), both previous and next sentence are enabled even though doc chunkIndex == 0
        #expect(HostedControlsFixture.accessibilityEnabled(of: try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.previousSentenceButton))))
        #expect(HostedControlsFixture.accessibilityEnabled(of: try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.nextSentenceButton))))
    }

    // MARK: - Speed 0.5–2.0 Live & Range Clamping

    @Test("Live speed control clamps 0.5–2.0 and fires live updates on adjustment")
    func liveSpeedControlRangeAndCallbacks() throws {
        var liveSpeeds: [Double] = []
        var committedSpeeds: [Double] = []

        // Out-of-range inputs are clamped cleanly to 0.5...2.0
        #expect(PlaybackControlFormatting.clampedSpeed(0.1) == 0.5)
        #expect(PlaybackControlFormatting.clampedSpeed(3.5) == 2.0)
        #expect(PlaybackControlFormatting.clampedSpeed(.nan) == 1.0)
        #expect(PlaybackControlFormatting.formattedSpeed(1.25) == "1.25×")

        let fixture = HostedControlsFixture(
            rootView: PlaybackSpeedControl(
                speed: 1.0,
                isEnabled: true,
                onSpeedChange: { liveSpeeds.append($0) },
                onSpeedCommit: { committedSpeeds.append($0) }
            ),
            size: NSSize(width: 320, height: 60)
        )
        defer { fixture.close() }

        let slider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(HostedControlsFixture.accessibilityLabel(of: slider) == "Narration speed")
        #expect(HostedControlsFixture.accessibilityValueString(of: slider) == "1.00 times")

        #expect(fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(liveSpeeds.last == 1.05)
        #expect(committedSpeeds.last == 1.05)

        // Clamp upper bound at 2.0
        fixture.update(
            rootView: PlaybackSpeedControl(
                speed: 2.0,
                isEnabled: true,
                onSpeedChange: { liveSpeeds.append($0) },
                onSpeedCommit: { committedSpeeds.append($0) }
            )
        )
        #expect(fixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(liveSpeeds.last == 2.0)

        // Clamp lower bound at 0.5
        fixture.update(
            rootView: PlaybackSpeedControl(
                speed: 0.5,
                isEnabled: true,
                onSpeedChange: { liveSpeeds.append($0) },
                onSpeedCommit: { committedSpeeds.append($0) }
            )
        )
        #expect(fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(liveSpeeds.last == 0.5)
    }

    // MARK: - Volume Continuous vs End-of-Drag Intents & Mute

    @Test("SliderIntentTracker distinguishes continuous drag intents from end-of-drag and discrete commits")
    func sliderIntentTrackerContinuousVsEndOfDrag() {
        var tracker = SliderIntentTracker(range: PlaybackControlFormatting.volumeRange)

        // Drag session: continuous updates during drag, single commit on release
        tracker.beginEditing(currentValue: 0.8)
        #expect(tracker.isDragging)
        #expect(tracker.updateValue(0.65) == .continuous(0.65))
        #expect(tracker.displayedValue(fallback: 0.8) == 0.65)
        #expect(tracker.updateValue(0.42) == .continuous(0.42))
        #expect(tracker.updateValue(-0.5) == .continuous(0.0)) // Clamped to lower bound
        #expect(tracker.updateValue(1.4) == .continuous(1.0))  // Clamped to upper bound
        #expect(tracker.updateValue(0.35) == .continuous(0.35))

        let committed = tracker.endEditing(fallback: 0.8)
        #expect(committed == 0.35)
        #expect(!tracker.isDragging)

        // Clicking and releasing without changing value emits no spurious commit
        tracker.beginEditing(currentValue: 0.35)
        #expect(tracker.endEditing(fallback: 0.35) == nil)

        // Non-drag discrete adjustment (e.g. keyboard/VoiceOver) emits immediate discreteCommit
        #expect(tracker.updateValue(0.55) == .discreteCommit(0.55))
    }

    @Test("Hosted volume and mute control exposes mute state, invokes mute callback, and commits discrete adjustments")
    func hostedVolumeAndMuteControl() throws {
        var continuousValues: [Double] = []
        var committedValues: [Double] = []
        var muteToggleCount = 0

        let fixture = HostedControlsFixture(
            rootView: PlaybackVolumeControl(
                volume: 0.75,
                isMuted: false,
                isEnabled: true,
                onVolumeChange: { continuousValues.append($0) },
                onVolumeCommit: { committedValues.append($0) },
                onToggleMute: { muteToggleCount += 1 }
            ),
            size: NSSize(width: 320, height: 60)
        )
        defer { fixture.close() }

        let muteButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.muteButton))
        let slider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(HostedControlsFixture.accessibilityLabel(of: muteButton) == "Mute")
        #expect(HostedControlsFixture.accessibilityValueString(of: slider) == "75%")

        // Press mute button
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.muteButton))
        #expect(muteToggleCount == 1)

        // Discrete accessibility decrement commits without firing continuous-only drag path
        #expect(fixture.decrementAccessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(committedValues.last == 0.70)
        #expect(continuousValues.isEmpty)

        // Muted presentation shows Unmute and Muted, 0%
        fixture.update(
            rootView: PlaybackVolumeControl(
                volume: 0.75,
                isMuted: true,
                isEnabled: true,
                onVolumeChange: { continuousValues.append($0) },
                onVolumeCommit: { committedValues.append($0) },
                onToggleMute: { muteToggleCount += 1 }
            )
        )
        let unmuteButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.muteButton))
        let mutedSlider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(HostedControlsFixture.accessibilityLabel(of: unmuteButton) == "Unmute")
        #expect(HostedControlsFixture.accessibilityValueString(of: mutedSlider) == "Muted, 0%")
    }

    @Test("Hosted volume slider mouse drag emits continuous changes during drag and commits once on release")
    func hostedVolumeSliderContinuousDragVsEndOfDragCommit() throws {
        var events: [(kind: String, value: Double)] = []
        var continuousCount = 0
        var commitCount = 0

        let fixture = HostedControlsFixture(
            rootView: PlaybackVolumeControl(
                volume: 0.25,
                isMuted: false,
                isEnabled: true,
                onVolumeChange: { value in
                    continuousCount += 1
                    events.append(("live", value))
                },
                onVolumeCommit: { value in
                    commitCount += 1
                    events.append(("commit", value))
                },
                onToggleMute: {}
            ),
            size: NSSize(width: 320, height: 60)
        )
        defer { fixture.close() }

        #expect(
            fixture.dragAccessibilitySlider(
                identifier: ControlsAccessibilityID.volumeSlider,
                from: 0.25,
                through: [0.45, 0.65],
                to: 0.80
            )
        )

        #expect(continuousCount >= 2)
        #expect(commitCount == 1)
        #expect(events.last?.kind == "commit")
        let finalCommitted = try #require(events.last?.value)
        #expect(finalCommitted >= 0.0 && finalCommitted <= 1.0)
        #expect(finalCommitted > 0.5)
    }

    @Test("Hosted live speed slider drag emits continuous 0.5–2.0 updates and commits on release")
    func hostedSpeedSliderLiveDrag() throws {
        var liveValues: [Double] = []
        var committedValues: [Double] = []

        let fixture = HostedControlsFixture(
            rootView: PlaybackSpeedControl(
                speed: 1.0,
                isEnabled: true,
                onSpeedChange: { liveValues.append($0) },
                onSpeedCommit: { committedValues.append($0) }
            ),
            size: NSSize(width: 320, height: 60)
        )
        defer { fixture.close() }

        #expect(
            fixture.dragAccessibilitySlider(
                identifier: ControlsAccessibilityID.speedSlider,
                from: 0.35,
                through: [0.55, 0.75],
                to: 0.90
            )
        )

        #expect(liveValues.count >= 2)
        #expect(liveValues.allSatisfy { PlaybackControlFormatting.speedRange.contains($0) })
        #expect(committedValues.count == 1)
        #expect(committedValues.last == liveValues.last)
    }

    @Test("Hosted sliders preserve live drag and single end-of-drag commit under live parent state feedback")
    func hostedSlidersWithLiveParentStateFeedbackDuringDrag() throws {
        final class FeedbackRecorder {
            var volumeEvents: [(kind: String, value: Double)] = []
            var speedEvents: [(kind: String, value: Double)] = []
            var finalVolume: Double = 0.25
            var finalMuted: Bool = true
            var finalSpeed: Double = 1.0
        }

        struct StatefulAudioHost: View {
            let recorder: FeedbackRecorder
            @State private var volume: Double = 0.25
            @State private var isMuted: Bool = true
            @State private var speed: Double = 1.0

            var body: some View {
                HStack(spacing: 16) {
                    PlaybackSpeedControl(
                        speed: speed,
                        isEnabled: true,
                        onSpeedChange: { value in
                            speed = value
                            recorder.finalSpeed = value
                            recorder.speedEvents.append(("live", value))
                        },
                        onSpeedCommit: { value in
                            speed = value
                            recorder.finalSpeed = value
                            recorder.speedEvents.append(("commit", value))
                        }
                    )

                    PlaybackVolumeControl(
                        volume: volume,
                        isMuted: isMuted,
                        isEnabled: true,
                        onVolumeChange: { value in
                            volume = value
                            isMuted = value <= PlaybackControlFormatting.muteEpsilon
                            recorder.finalVolume = value
                            recorder.finalMuted = isMuted
                            recorder.volumeEvents.append(("live", value))
                        },
                        onVolumeCommit: { value in
                            volume = value
                            isMuted = value <= PlaybackControlFormatting.muteEpsilon
                            recorder.finalVolume = value
                            recorder.finalMuted = isMuted
                            recorder.volumeEvents.append(("commit", value))
                        },
                        onToggleMute: {
                            isMuted.toggle()
                            recorder.finalMuted = isMuted
                        }
                    )
                }
                .padding(8)
            }
        }

        let recorder = FeedbackRecorder()
        let fixture = HostedControlsFixture(
            rootView: StatefulAudioHost(recorder: recorder),
            size: NSSize(width: 620, height: 80)
        )
        defer { fixture.close() }

        #expect(
            fixture.dragAccessibilitySlider(
                identifier: ControlsAccessibilityID.volumeSlider,
                from: 0.20,
                through: [0.45, 0.70],
                to: 0.85
            )
        )

        let volumeLives = recorder.volumeEvents.filter { $0.kind == "live" }
        let volumeCommits = recorder.volumeEvents.filter { $0.kind == "commit" }
        #expect(volumeLives.count >= 2)
        #expect(volumeCommits.count == 1)
        #expect(recorder.volumeEvents.last?.kind == "commit")
        #expect(!recorder.finalMuted)
        #expect(recorder.finalVolume > 0.5)
        let volumeSlider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        let expectedVolumeLabel = PlaybackControlFormatting.accessibilityVolumeValue(recorder.finalVolume, isMuted: false)
        #expect(HostedControlsFixture.accessibilityValueString(of: volumeSlider) == expectedVolumeLabel)

        #expect(
            fixture.dragAccessibilitySlider(
                identifier: ControlsAccessibilityID.speedSlider,
                from: 0.30,
                through: [0.55, 0.75],
                to: 0.90
            )
        )

        let speedLives = recorder.speedEvents.filter { $0.kind == "live" }
        let speedCommits = recorder.speedEvents.filter { $0.kind == "commit" }
        #expect(speedLives.count >= 2)
        #expect(speedCommits.count == 1)
        #expect(recorder.speedEvents.last?.kind == "commit")
        #expect(recorder.finalSpeed > 1.2)
        let speedSlider = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        let expectedSpeedLabel = PlaybackControlFormatting.accessibilitySpeedValue(recorder.finalSpeed)
        #expect(HostedControlsFixture.accessibilityValueString(of: speedSlider) == expectedSpeedLabel)
    }

    @Test("Focused hosted sliders respond to keyboard arrow keys and commit adjustments cleanly")
    func hostedSlidersKeyboardArrowKeys() throws {
        final class ArrowRecorder {
            var volumeChanges: [Double] = []
            var volumeCommits: [Double] = []
            var speedChanges: [Double] = []
            var speedCommits: [Double] = []
        }

        struct StatefulArrowHost: View {
            let recorder: ArrowRecorder
            @State private var volume: Double = 0.50
            @State private var speed: Double = 1.00

            var body: some View {
                HStack(spacing: 16) {
                    PlaybackSpeedControl(
                        speed: speed,
                        isEnabled: true,
                        onSpeedChange: {
                            speed = $0
                            recorder.speedChanges.append($0)
                        },
                        onSpeedCommit: {
                            speed = $0
                            recorder.speedCommits.append($0)
                        }
                    )

                    PlaybackVolumeControl(
                        volume: volume,
                        isMuted: false,
                        isEnabled: true,
                        onVolumeChange: {
                            volume = $0
                            recorder.volumeChanges.append($0)
                        },
                        onVolumeCommit: {
                            volume = $0
                            recorder.volumeCommits.append($0)
                        },
                        onToggleMute: {}
                    )
                }
                .padding(8)
            }
        }

        let recorder = ArrowRecorder()
        let fixture = HostedControlsFixture(
            rootView: StatefulArrowHost(recorder: recorder),
            size: NSSize(width: 620, height: 80)
        )
        defer { fixture.close() }

        let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let leftArrow = String(UnicodeScalar(NSLeftArrowFunctionKey)!)

        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(fixture.sendKeyDown(keyCode: 124, characters: rightArrow))
        let speedAfterRight = try #require(recorder.speedCommits.last)
        #expect(speedAfterRight > 1.0)
        #expect(PlaybackControlFormatting.speedRange.contains(speedAfterRight))

        #expect(fixture.sendKeyDown(keyCode: 123, characters: leftArrow))
        let speedAfterLeft = try #require(recorder.speedCommits.last)
        #expect(speedAfterLeft < speedAfterRight)

        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(fixture.sendKeyDown(keyCode: 124, characters: rightArrow))
        let volumeAfterRight = try #require(recorder.volumeCommits.last)
        #expect(volumeAfterRight > 0.5)
        #expect(PlaybackControlFormatting.volumeRange.contains(volumeAfterRight))

        #expect(fixture.sendKeyDown(keyCode: 123, characters: leftArrow))
        let volumeAfterLeft = try #require(recorder.volumeCommits.last)
        #expect(volumeAfterLeft < volumeAfterRight)

        // Disabled sliders cannot take focus or mutate via arrow keys
        var disabledCallbacks = 0
        let disabledFixture = HostedControlsFixture(
            rootView: HStack {
                PlaybackSpeedControl(speed: 1.0, isEnabled: false, onSpeedChange: { _ in disabledCallbacks += 1 })
                PlaybackVolumeControl(
                    volume: 0.5,
                    isMuted: false,
                    isEnabled: false,
                    onVolumeChange: { _ in disabledCallbacks += 1 },
                    onVolumeCommit: { _ in disabledCallbacks += 1 },
                    onToggleMute: {}
                )
            },
            size: NSSize(width: 620, height: 80)
        )
        defer { disabledFixture.close() }
        #expect(!disabledFixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(!disabledFixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.volumeSlider))
        #expect(disabledFixture.sendKeyDown(keyCode: 124, characters: rightArrow))
        #expect(disabledCallbacks == 0)
    }

    @Test("All playback lifecycle states and queue visibility transitions update accessible semantics cleanly")
    func playbackLifecycleStatesAndQueueBindings() throws {
        let baseState: (PlaybackState, Bool) -> PlaybackTransportViewState = { playback, queueVisible in
            PlaybackTransportViewState(
                availability: .ready,
                playbackState: playback,
                documentFormat: .epub,
                currentSectionIndex: 1,
                totalSections: 4,
                currentChunkIndex: 2,
                totalChunks: 10,
                isQueueVisible: queueVisible
            )
        }

        var queueToggles: [Bool] = []
        let actions = PlaybackTransportActions(
            onToggleQueueVisibility: { queueToggles.append($0) }
        )

        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: baseState(.idle, false), actions: actions, layoutMode: .fixed(.regular))
        )
        defer { fixture.close() }

        // Idle + hidden queue
        let idleButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        let hiddenQueue = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(HostedControlsFixture.accessibilityLabel(of: idleButton) == "Play")
        #expect(HostedControlsFixture.accessibilityValueString(of: idleButton) == "Stopped")
        #expect(HostedControlsFixture.accessibilityValueString(of: hiddenQueue) == "Hidden, 10 sentences")
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(queueToggles == [true])

        // Playing + shown queue
        fixture.update(rootView: PlaybackTransportBar(state: baseState(.playing, true), actions: actions, layoutMode: .fixed(.regular)))
        let playingButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        let shownQueue = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(HostedControlsFixture.accessibilityLabel(of: playingButton) == "Pause")
        #expect(HostedControlsFixture.accessibilityValueString(of: playingButton) == "Playing")
        #expect(HostedControlsFixture.accessibilityValueString(of: shownQueue) == "Shown, 10 sentences")
        #expect(fixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(queueToggles == [true, false])

        // Paused
        fixture.update(rootView: PlaybackTransportBar(state: baseState(.paused, true), actions: actions, layoutMode: .fixed(.regular)))
        let pausedButton = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
        #expect(HostedControlsFixture.accessibilityLabel(of: pausedButton) == "Play")
        #expect(HostedControlsFixture.accessibilityValueString(of: pausedButton) == "Paused")

        // Binding initializers for AutoAdvanceToggle, QueueVisibilityToggle, and PlaybackSpeedControl
        final class ControlBox {
            var autoAdvance = true
            var queueVisible = false
            var speed = 1.0
        }
        let box = ControlBox()
        let bindingFixture = HostedControlsFixture(
            rootView: HStack {
                AutoAdvanceToggle(isOn: Binding(get: { box.autoAdvance }, set: { box.autoAdvance = $0 }))
                QueueVisibilityToggle(isVisible: Binding(get: { box.queueVisible }, set: { box.queueVisible = $0 }))
                PlaybackSpeedControl(speed: Binding(get: { box.speed }, set: { box.speed = $0 }))
            },
            size: NSSize(width: 600, height: 60)
        )
        defer { bindingFixture.close() }
        #expect(bindingFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.autoAdvanceToggle))
        #expect(bindingFixture.pressAccessibilityElement(identifier: ControlsAccessibilityID.queueVisibilityToggle))
        #expect(bindingFixture.incrementAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(box.autoAdvance == false)
        #expect(box.queueVisible == true)
        #expect(box.speed == 1.05)
    }

    // MARK: - Responsive Narrow Layout, Dynamic Type & Reduced Motion

    @Test("Layout tiers adapt across widths and accessibility Dynamic Type sizes")
    func layoutTierResolution() {
        #expect(ControlsLayoutTier.resolve(width: 1080, dynamicTypeSize: .large) == .regular)
        #expect(ControlsLayoutTier.resolve(width: 700, dynamicTypeSize: .large) == .compact)
        #expect(ControlsLayoutTier.resolve(width: 420, dynamicTypeSize: .large) == .narrow)
        // Accessibility Dynamic Type forces spacious narrow stacking even on wide containers
        #expect(ControlsLayoutTier.resolve(width: 1200, dynamicTypeSize: .accessibility2) == .narrow)
    }

    @Test("Hosted PlaybackTransportBar stays within bounds on narrow width, large Dynamic Type, Reduced Motion, and all themes")
    func hostedNarrowLayoutThemesAndAccessibility() throws {
        let state = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .buffering,
            documentFormat: .epub,
            currentSectionIndex: 1,
            totalSections: 8,
            currentChunkIndex: 3,
            totalChunks: 15,
            selection: .active(currentIndex: 0, totalCount: 3),
            speed: 1.25,
            volume: 0.65,
            autoAdvanceSections: true,
            isQueueVisible: true,
            voiceEntry: VoiceSettingsEntryState(
                voiceName: "Easton",
                modelSummary: "Bundled Phonon model",
                statusLabel: "Model not cached",
                statusVariant: .warning
            )
        )

        let accessiblePreferences = ReaderAccessibilityPreferences(
            contrast: .increased,
            reduceMotion: true,
            differentiateWithoutColor: true,
            dynamicTypeSize: .accessibility1,
            legibilityWeight: .bold
        )

        for theme in ReaderTheme.allCases {
            let style = ReaderThemeStyle(theme: theme, fontSize: 18, accessibility: accessiblePreferences)
            let narrowWidth: CGFloat = 380
            let fixture = HostedControlsFixture(
                rootView: PlaybackTransportBar(state: state, actions: .none, layoutMode: .adaptive),
                size: NSSize(width: narrowWidth, height: 260),
                style: style
            )
            defer { fixture.close() }

            // Verify key controls exist and stay strictly within BOTH left and right host bounds
            let requiredIDs = [
                ControlsAccessibilityID.transportBarRoot,
                ControlsAccessibilityID.progressBar,
                ControlsAccessibilityID.previousSectionButton,
                ControlsAccessibilityID.previousSentenceButton,
                ControlsAccessibilityID.playPauseButton,
                ControlsAccessibilityID.stopButton,
                ControlsAccessibilityID.nextSentenceButton,
                ControlsAccessibilityID.nextSectionButton,
                ControlsAccessibilityID.selectionIndicator,
                ControlsAccessibilityID.statusLabel,
                ControlsAccessibilityID.positionLabel,
                ControlsAccessibilityID.speedSlider,
                ControlsAccessibilityID.speedValueLabel,
                ControlsAccessibilityID.volumeSlider,
                ControlsAccessibilityID.muteButton,
                ControlsAccessibilityID.autoAdvanceToggle,
                ControlsAccessibilityID.queueVisibilityToggle,
                ControlsAccessibilityID.voiceSettingsButton,
            ]

            let hostBounds = fixture.hostBoundsInWindow
            for id in requiredIDs {
                let element = try #require(fixture.accessibilityElement(identifier: id), "Missing element \(id) for theme \(theme)")
                let frame = fixture.windowFrame(of: element)
                #expect(frame.width > 0, "Element \(id) collapsed horizontally in narrow layout")
                #expect(frame.height > 0, "Element \(id) collapsed vertically in narrow layout")
                #expect(frame.minX >= hostBounds.minX - 1.5, "Element \(id) overflowed left edge (\(frame.minX) < \(hostBounds.minX)) for theme \(theme)")
                #expect(frame.maxX <= hostBounds.maxX + 1.5, "Element \(id) overflowed right edge (\(frame.maxX) > \(hostBounds.maxX)) for theme \(theme)")
            }

            // Resize dynamically to regular width and verify layout settles cleanly within host bounds
            fixture.resize(to: NSSize(width: 1020, height: 220))
            let wideBounds = fixture.hostBoundsInWindow
            let playPause = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.playPauseButton))
            let widePlayPauseFrame = fixture.windowFrame(of: playPause)
            #expect(widePlayPauseFrame.width > 0)
            #expect(widePlayPauseFrame.minX >= wideBounds.minX - 1.5)
            #expect(widePlayPauseFrame.maxX <= wideBounds.maxX + 1.5)
        }
    }

    @Test("Hosted PlaybackTransportBar stays within left and right host bounds across compact boundary widths and increased Dynamic Type")
    func hostedCompactBoundaryWidthsNormalAndIncreasedType() throws {
        let state = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .buffering,
            documentFormat: .epub,
            currentSectionIndex: 2,
            totalSections: 12,
            currentChunkIndex: 5,
            totalChunks: 30,
            selection: .active(currentIndex: 1, totalCount: 4, preview: "Selected passage"),
            speed: 1.25,
            volume: 0.75,
            autoAdvanceSections: true,
            isQueueVisible: true,
            voiceEntry: VoiceSettingsEntryState(
                voiceName: "Alexandria Neural",
                modelSummary: "Bundled Phonon model",
                statusLabel: "Offline ready",
                statusVariant: .ok
            )
        )

        let checkedIDs = [
            ControlsAccessibilityID.transportBarRoot,
            ControlsAccessibilityID.progressBar,
            ControlsAccessibilityID.previousSectionButton,
            ControlsAccessibilityID.previousSentenceButton,
            ControlsAccessibilityID.playPauseButton,
            ControlsAccessibilityID.stopButton,
            ControlsAccessibilityID.nextSentenceButton,
            ControlsAccessibilityID.nextSectionButton,
            ControlsAccessibilityID.selectionIndicator,
            ControlsAccessibilityID.statusLabel,
            ControlsAccessibilityID.positionLabel,
            ControlsAccessibilityID.speedSlider,
            ControlsAccessibilityID.speedValueLabel,
            ControlsAccessibilityID.muteButton,
            ControlsAccessibilityID.volumeSlider,
            ControlsAccessibilityID.autoAdvanceToggle,
            ControlsAccessibilityID.voiceSettingsButton,
            ControlsAccessibilityID.queueVisibilityToggle,
        ]

        // Exact compact boundaries for normal and increased Dynamic Type sizes, plus regular lower boundaries
        let cases: [(width: CGFloat, typeSize: DynamicTypeSize, legibility: LegibilityWeight?, expectedTier: ControlsLayoutTier)] = [
            (540, .large, nil, .compact),
            (600, .large, nil, .compact),
            (720, .large, nil, .compact),
            (819, .large, nil, .compact),
            (820, .large, nil, .regular),
            (584, .xLarge, nil, .compact),
            (627, .xxLarge, nil, .compact),
            (675, .xxxLarge, .bold, .compact),
            (800, .xxxLarge, .bold, .compact),
            (1025, .xxxLarge, .bold, .regular),
        ]

        for testCase in cases {
            #expect(
                ControlsLayoutTier.resolve(width: testCase.width, dynamicTypeSize: testCase.typeSize) == testCase.expectedTier,
                "Unexpected tier for width \(testCase.width) and typeSize \(testCase.typeSize)"
            )

            let prefs = ReaderAccessibilityPreferences(
                contrast: .standard,
                reduceMotion: true,
                differentiateWithoutColor: false,
                dynamicTypeSize: testCase.typeSize,
                legibilityWeight: testCase.legibility
            )
            let style = ReaderThemeStyle(theme: .dark, fontSize: 16, accessibility: prefs)
            let fixture = HostedControlsFixture(
                rootView: PlaybackTransportBar(state: state, actions: .none, layoutMode: .adaptive),
                size: NSSize(width: testCase.width, height: 260),
                style: style
            )
            defer { fixture.close() }

            let hostBounds = fixture.hostBoundsInWindow
            for id in checkedIDs {
                let element = try #require(
                    fixture.accessibilityElement(identifier: id),
                    "Missing \(id) at width \(testCase.width), typeSize \(testCase.typeSize)"
                )
                let frame = fixture.windowFrame(of: element)
                #expect(frame.width > 0, "\(id) collapsed horizontally at width \(testCase.width), \(testCase.typeSize)")
                #expect(frame.height > 0, "\(id) collapsed vertically at width \(testCase.width), \(testCase.typeSize)")
                #expect(
                    frame.minX >= hostBounds.minX - 1.5,
                    "\(id) overflowed left edge (\(frame.minX) < \(hostBounds.minX)) at width \(testCase.width), \(testCase.typeSize)"
                )
                #expect(
                    frame.maxX <= hostBounds.maxX + 1.5,
                    "\(id) overflowed right edge (\(frame.maxX) > \(hostBounds.maxX)) at width \(testCase.width), \(testCase.typeSize)"
                )
            }
        }
    }

    @Test("PlaybackTransportBar preserves focus within tier and keeps controls focusable across tier resizes")
    func playbackTransportFocusAcrossResizing() throws {
        var speedChanges: [Double] = []
        let state = PlaybackTransportViewState(
            availability: .ready,
            playbackState: .playing,
            documentFormat: .epub,
            currentSectionIndex: 0,
            totalSections: 4,
            currentChunkIndex: 1,
            totalChunks: 10,
            speed: 1.0,
            volume: 0.7
        )
        let actions = PlaybackTransportActions(
            onSpeedChange: { speedChanges.append($0) }
        )
        let fixture = HostedControlsFixture(
            rootView: PlaybackTransportBar(state: state, actions: actions, layoutMode: .adaptive),
            size: NSSize(width: 1040, height: 240)
        )
        defer { fixture.close() }

        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        let focusedBeforeResize = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(HostedControlsFixture.accessibilityFocused(of: focusedBeforeResize))

        // Resize within regular tier -> focus remains directly on the speed slider
        fixture.resize(to: NSSize(width: 900, height: 240))
        let focusedWithinRegular = try #require(fixture.accessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        #expect(HostedControlsFixture.accessibilityFocused(of: focusedWithinRegular))

        // Resize across compact -> narrow -> regular tiers -> controls stay cleanly focusable and interactive
        fixture.resize(to: NSSize(width: 600, height: 240))
        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))

        fixture.resize(to: NSSize(width: 400, height: 260))
        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))

        fixture.resize(to: NSSize(width: 1040, height: 240))
        #expect(fixture.focusAccessibilityElement(identifier: ControlsAccessibilityID.speedSlider))
        let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        #expect(fixture.sendKeyDown(keyCode: 124, characters: rightArrow))
        #expect(!speedChanges.isEmpty)
    }
}
}
