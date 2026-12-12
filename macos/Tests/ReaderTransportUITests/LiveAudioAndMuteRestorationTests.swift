import Foundation
import ReaderControlsUI
import ReaderCore
import ReaderState
import ReaderTransportUI
import Testing

extension ReaderTransportUITestSuites {
@MainActor
@Suite("Live Audio Controls, Persistence Coalescing & Mute Restoration", .serialized)
struct LiveAudioAndMuteRestorationTests {
    @Test("Volume drag updates live audio immediately without mutating preferences or persistence flood, committing once on release")
    func volumeDragVsSingleCommit() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.90))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()
        await fixture.playback.clearAudioLogs()

        let controller = ReaderTransportController(appModel: fixture.appModel)

        // Simulate multiple drag ticks
        controller.previewVolume(0.75)
        #expect(abs((controller.liveVolumeDraft ?? -1) - 0.75) < 0.001)
        #expect(abs(controller.snapshot.volume - 0.75) < 0.001)
        await controller.waitForPendingVolumeUpdates()
        controller.previewVolume(0.55)
        await controller.waitForPendingVolumeUpdates()
        controller.previewVolume(0.40)
        await controller.waitForPendingVolumeUpdates()
        await fixture.appModel.flushPendingPersistence()

        // Live audio and snapshot updated on every drag tick; AppModel.preferences.volume stays untouched!
        let liveVolumes = await fixture.playback.volumeUpdates
        #expect(liveVolumes == [0.75, 0.55, 0.40])
        let patchesDuringDrag = await fixture.backend.preferencePatches
        #expect(patchesDuringDrag.isEmpty)
        #expect(abs(controller.snapshot.volume - 0.40) < 0.001)
        #expect(abs(fixture.appModel.preferences.volume - 0.90) < 0.001)

        // Release slider -> single preference commit and draft clears
        controller.commitVolume(0.40)
        await controller.waitForPendingVolumeUpdates()
        await fixture.appModel.flushPendingPersistence()

        #expect(controller.liveVolumeDraft == nil)
        #expect(abs(fixture.appModel.preferences.volume - 0.40) < 0.001)
        let patchesAfterRelease = await fixture.backend.preferencePatches
        #expect(patchesAfterRelease == [.volume(0.40)])

        await fixture.appModel.shutdown()
    }

    @Test("Speed drag updates live pitch-compensated playback without persistence flood, committing once on release")
    func speedDragVsSingleCommitAndDiscretePreset() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(speed: 1.0), supportsLiveRate: true)
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()
        await fixture.playback.clearAudioLogs()

        let playback = fixture.playback
        let controller = ReaderTransportController(
            appModel: fixture.appModel,
            liveRatePreview: { rate in
                await playback.setRate(rate)
            }
        )

        // Drag ticks: live rate updates immediately, snapshot displays draft speed, ZERO persistence patches
        controller.previewSpeed(1.25)
        await controller.waitForPendingSpeedUpdates()
        #expect(abs(controller.snapshot.speed - 1.25) < 0.001)

        controller.previewSpeed(1.50)
        await controller.waitForPendingSpeedUpdates()
        #expect(abs(controller.snapshot.speed - 1.50) < 0.001)

        await fixture.appModel.flushPendingPersistence()
        #expect(await fixture.playback.rateUpdates == [1.25, 1.50])
        #expect(await fixture.backend.preferencePatches.isEmpty)
        #expect(abs(fixture.appModel.preferences.speed - 1.0) < 0.001)

        // Release drag -> single preference commit and draft clears
        controller.commitSpeed(1.50)
        await controller.waitForPendingSpeedUpdates()
        await fixture.appModel.flushPendingPersistence()

        #expect(controller.liveSpeedDraft == nil)
        #expect(abs(fixture.appModel.preferences.speed - 1.50) < 0.001)
        #expect(await fixture.backend.preferencePatches == [.speed(1.50)])

        // Discrete preset / keyboard arrow (PlaybackSpeedControl calls onSpeedChange + onSpeedCommit back-to-back)
        await fixture.backend.clearPreferencePatches()
        await fixture.playback.clearAudioLogs()
        let actions = controller.makeActions()
        actions.onSpeedChange(1.75)
        actions.onSpeedCommit?(1.75)
        await controller.waitForPendingSpeedUpdates()
        await fixture.appModel.flushPendingPersistence()

        #expect(abs(fixture.appModel.preferences.speed - 1.75) < 0.001)
        #expect(await fixture.backend.preferencePatches == [.speed(1.75)])
        // Preview was superseded by synchronous commit -> single setRate call!
        #expect(await fixture.playback.rateUpdates == [1.75])

        await fixture.appModel.shutdown()
    }

    @Test("Mid-drag disablement guards reject stale end-of-drag volume and speed commits")
    func midDragDisablementGuard() async {
        let openGate = TransportTestGate()
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(speed: 1.0, volume: 0.80))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()
        await fixture.playback.clearAudioLogs()

        let playback = fixture.playback
        let controller = ReaderTransportController(
            appModel: fixture.appModel,
            liveRatePreview: { rate in
                await playback.setRate(rate)
            }
        )

        // Start dragging both sliders while ready
        controller.previewSpeed(1.65)
        controller.previewVolume(0.35)
        await controller.waitForPendingSpeedUpdates()
        await controller.waitForPendingVolumeUpdates()
        #expect(abs(controller.snapshot.speed - 1.65) < 0.001)

        // Controls become unavailable mid-drag because another document starts opening
        await fixture.backend.setOpenHandler { request in
            await openGate.enterAndWait()
            return TransportTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                sections: [TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Next."])]
            )
        }
        let openTask = Task { await fixture.appModel.openDocument(path: "/tmp/second.epub") }
        await openGate.waitUntilEntered()

        #expect(!controller.canAdjustAudioControls)
        // Snapshot ignores stale speed draft immediately once controls disable
        #expect(abs(controller.snapshot.speed - 1.0) < 0.001)

        // Stale end-of-drag release events arrive while disabled
        controller.commitSpeed(1.65)
        controller.commitVolume(0.35)
        await controller.waitForPendingSpeedUpdates()
        await controller.waitForPendingVolumeUpdates()
        await fixture.appModel.flushPendingPersistence()

        // Zero preference commits for either stale release, and tracked serialized reverts restore live audio!
        #expect(controller.liveSpeedDraft == nil)
        #expect(controller.liveVolumeDraft == nil)
        #expect(abs(fixture.appModel.preferences.speed - 1.0) < 0.001)
        #expect(abs(fixture.appModel.preferences.volume - 0.80) < 0.001)
        #expect(await fixture.backend.preferencePatches.isEmpty)
        #expect(await fixture.playback.rateUpdates == [1.65, 1.0])
        #expect(await fixture.playback.volumeUpdates == [0.35, 0.80])

        await openGate.release()
        await openTask.value
        await fixture.appModel.shutdown()
        #expect(await fixture.backend.preferencePatches.isEmpty)
    }

    @Test("Speed drag round-trip (1.00x -> 1.50x -> 1.00x) reconciles live audio for both default AppModel preview and custom preview closure")
    func speedDragRoundTripRestoresInitialRate() async {
        // Case 1: Default AppModel.previewPlaybackRate (liveRatePreview == nil)
        do {
            let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(speed: 1.0), supportsLiveRate: true)
            await fixture.bootstrapAndOpen(sections: [
                TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
            ])
            await fixture.backend.clearPreferencePatches()
            await fixture.playback.clearAudioLogs()

            let controller = ReaderTransportController(appModel: fixture.appModel)
            controller.previewSpeed(1.50)
            await controller.waitForPendingSpeedUpdates()
            #expect(await fixture.playback.rateUpdates == [1.50])
            #expect(abs(fixture.appModel.preferences.speed - 1.0) < 0.001)

            controller.commitSpeed(1.0)
            await controller.waitForPendingSpeedUpdates()
            await fixture.appModel.flushPendingPersistence()

            #expect(controller.liveSpeedDraft == nil)
            #expect(await fixture.playback.rateUpdates == [1.50, 1.0])
            #expect(await fixture.backend.preferencePatches.isEmpty)
            await fixture.appModel.shutdown()
        }

        // Case 2: Custom liveRatePreview closure (separate spy target)
        do {
            actor PreviewRecorder {
                private(set) var values: [Double] = []
                func record(_ value: Double) { values.append(value) }
            }
            let recorder = PreviewRecorder()
            let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(speed: 1.0), supportsLiveRate: true)
            await fixture.bootstrapAndOpen(sections: [
                TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
            ])
            await fixture.backend.clearPreferencePatches()
            await fixture.playback.clearAudioLogs()

            let controller = ReaderTransportController(
                appModel: fixture.appModel,
                liveRatePreview: { rate in
                    await recorder.record(rate)
                }
            )
            controller.previewSpeed(1.50)
            await controller.waitForPendingSpeedUpdates()
            #expect(await recorder.values == [1.50])

            controller.commitSpeed(1.0)
            await controller.waitForPendingSpeedUpdates()
            await fixture.appModel.flushPendingPersistence()

            // Both custom preview target AND AppModel playback service reconciled back to 1.00x!
            #expect(await recorder.values == [1.50, 1.0])
            #expect(await fixture.playback.rateUpdates == [1.0])
            #expect(await fixture.backend.preferencePatches.isEmpty)
            await fixture.appModel.shutdown()
        }
    }

    @Test("Mid-drag volume preview followed directly by AppModel.shutdown flushes zero uncommitted volume to worker")
    func midDragVolumePreviewFollowedByShutdownDoesNotFlush() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.85))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()
        await fixture.playback.clearAudioLogs()

        let controller = ReaderTransportController(appModel: fixture.appModel)
        controller.previewVolume(0.25)
        await controller.waitForPendingVolumeUpdates()

        #expect(await fixture.playback.volumeUpdates == [0.25])
        #expect(abs(controller.snapshot.volume - 0.25) < 0.001)
        #expect(abs(fixture.appModel.preferences.volume - 0.85) < 0.001)

        // Shutdown immediately while volume drag is uncommitted -> worker must receive ZERO patches!
        await fixture.appModel.shutdown()
        #expect(await fixture.backend.preferencePatches.isEmpty)
        #expect(abs(fixture.appModel.preferences.volume - 0.85) < 0.001)
    }

    @Test("External AppModel.setVolume updates rememberedPreMuteVolume before smooth drag-to-zero and unmute")
    func externalVolumeUpdateTrackedBeforeDragToZero() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.80))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        let controller = ReaderTransportController(appModel: fixture.appModel)
        #expect(abs((controller.rememberedPreMuteVolume ?? 0) - 0.80) < 0.001)

        // External caller updates AppModel volume directly
        await fixture.appModel.setVolume(0.55)
        // Allow observation tracking wakeup to settle
        await Task.yield()
        #expect(abs((controller.rememberedPreMuteVolume ?? 0) - 0.55) < 0.001)

        // Smooth drag down to 0% preserves 0.55 (NOT 0.80 and NOT intermediate drag ticks)
        controller.previewVolume(0.20)
        await controller.waitForPendingVolumeUpdates()
        controller.previewVolume(0.02)
        await controller.waitForPendingVolumeUpdates()
        controller.commitVolume(0.0)
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)

        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        #expect(!controller.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.55) < 0.001)

        await fixture.appModel.shutdown()
    }

    @Test("Rapid back-to-back toggleMute calls deterministically invert mute -> unmute -> mute before async queue drains")
    func rapidBackToBackToggleMuteInvertsDeterministically() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.72))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        let controller = ReaderTransportController(appModel: fixture.appModel)

        // Synchronous double toggle (mute -> unmute) before drain loop starts
        controller.toggleMute()
        #expect(controller.isMuted)
        controller.toggleMute()
        #expect(!controller.isMuted)
        await controller.waitForPendingVolumeUpdates()
        #expect(!controller.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.72) < 0.001)

        // Synchronous triple toggle (mute -> unmute -> mute) before drain loop starts
        controller.toggleMute()
        #expect(controller.isMuted)
        controller.toggleMute()
        #expect(!controller.isMuted)
        controller.toggleMute()
        #expect(controller.isMuted)
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.0) < 0.001)

        // Rapid second toggle arriving WHILE first toggle's setVolume is mid-await
        let volumeGate = TransportTestGate()
        await fixture.playback.setVolumeHandler { value in
            if abs(value - 0.72) < 0.001 {
                await volumeGate.enterAndWait()
            }
        }
        controller.toggleMute() // unmute -> 0.72 (blocks on gate)
        await volumeGate.waitUntilEntered()
        #expect(!controller.isMuted)

        controller.toggleMute() // mute -> 0.0 while 0.72 is in-flight!
        #expect(controller.isMuted)
        await volumeGate.release()
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.0) < 0.001)

        await fixture.appModel.shutdown()
    }

    @Test("Mid-drag worker termination and shutdown discard stale volume and speed commits")
    func midDragWorkerTerminationAndShutdownGuard() async {
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(speed: 1.0, volume: 0.75))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()

        let controller = ReaderTransportController(appModel: fixture.appModel)

        // Start dragging speed and volume
        controller.previewSpeed(1.45)
        controller.previewVolume(0.30)
        await controller.waitForPendingSpeedUpdates()
        await controller.waitForPendingVolumeUpdates()

        // Worker crashes mid-drag during an OCR request
        await fixture.backend.setOCRHandler { _ in
            throw ReaderError.workerTerminated(detail: "Simulated crash")
        }
        await fixture.appModel.runOCR()
        #expect(!fixture.appModel.isWorkerReady)
        #expect(!controller.canAdjustAudioControls)

        // Stale drag releases arrive after worker crash
        controller.commitSpeed(1.45)
        controller.commitVolume(0.30)
        await controller.waitForPendingSpeedUpdates()
        await controller.waitForPendingVolumeUpdates()

        #expect(controller.liveSpeedDraft == nil)
        #expect(abs(fixture.appModel.preferences.speed - 1.0) < 0.001)
        #expect(await fixture.backend.preferencePatches.isEmpty)

        // Also guard after shutdown
        await fixture.appModel.shutdown()
        controller.commitSpeed(1.80)
        controller.commitVolume(0.10)
        controller.toggleMute()
        await controller.waitForPendingSpeedUpdates()
        await controller.waitForPendingVolumeUpdates()
        #expect(abs(fixture.appModel.preferences.speed - 1.0) < 0.001)
        #expect(await fixture.backend.preferencePatches.isEmpty)
    }

    @Test("Mute remembers last non-zero volume, restores on unmute, handles launch-at-zero and manual updates")
    func statefulMuteAndUnmuteRestoration() async {
        // Case 1: Normal mute -> unmute restores exact prior volume
        let fixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.72))
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello."]),
        ])
        await fixture.backend.clearPreferencePatches()
        let controller = ReaderTransportController(appModel: fixture.appModel)

        #expect(!controller.isMuted)
        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        await fixture.appModel.flushPendingPersistence()

        #expect(controller.isMuted)
        #expect(controller.snapshot.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.0) < 0.001)
        #expect(abs((controller.rememberedPreMuteVolume ?? 0) - 0.72) < 0.001)

        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        await fixture.appModel.flushPendingPersistence()

        #expect(!controller.isMuted)
        #expect(abs(fixture.appModel.preferences.volume - 0.72) < 0.001)

        // Case 2: Mute again, then manually set volume > 0 -> updates remembered pre-mute volume
        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)

        controller.commitVolume(0.42)
        await controller.waitForPendingVolumeUpdates()
        #expect(!controller.isMuted)
        #expect(abs((controller.rememberedPreMuteVolume ?? 0) - 0.42) < 0.001)

        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)

        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        #expect(abs(fixture.appModel.preferences.volume - 0.42) < 0.001)

        // Case 3: Dragging smoothly down to 0% keeps pre-drag non-zero volume (0.42) for unmute
        controller.previewVolume(0.20)
        await controller.waitForPendingVolumeUpdates()
        controller.previewVolume(0.02)
        await controller.waitForPendingVolumeUpdates()
        controller.commitVolume(0.0)
        await controller.waitForPendingVolumeUpdates()
        #expect(controller.isMuted)

        controller.toggleMute()
        await controller.waitForPendingVolumeUpdates()
        #expect(abs(fixture.appModel.preferences.volume - 0.42) < 0.001)

        await fixture.appModel.shutdown()

        // Case 4: Launch initialized at volume 0.0 with no prior non-zero volume -> unmute falls back to 1.0
        let zeroFixture = TransportTestFixture(initialPreferences: ReaderPreferences(volume: 0.0))
        await zeroFixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Silent start."]),
        ])
        let zeroController = ReaderTransportController(appModel: zeroFixture.appModel)

        #expect(zeroController.isMuted)
        #expect(zeroController.rememberedPreMuteVolume == nil)
        #expect(abs(zeroController.resolvedUnmuteVolume - 1.0) < 0.001)

        zeroController.toggleMute()
        await zeroController.waitForPendingVolumeUpdates()
        await zeroFixture.appModel.flushPendingPersistence()

        #expect(!zeroController.isMuted)
        #expect(abs(zeroFixture.appModel.preferences.volume - 1.0) < 0.001)
        #expect(await zeroFixture.backend.preferencePatches == [.volume(1.0)])

        await zeroFixture.appModel.shutdown()
    }

    @Test("Binds voice selection, auto-advance toggle, Model… sheet callback, theme picker, and typography stepper")
    func voiceAutoAdvanceModelCallbackAndAppearanceBindings() async {
        let fixture = TransportTestFixture(
            initialPreferences: ReaderPreferences(theme: .dark, fontSize: 16, voice: "Easton", autoAdvanceSections: true)
        )
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Sentence one."]),
        ])
        await fixture.backend.clearPreferencePatches()

        var openedSpeechSettingsCount = 0
        let transportController = ReaderTransportController(
            appModel: fixture.appModel,
            onOpenSpeechSettings: {
                openedSpeechSettingsCount += 1
            }
        )
        let appearanceController = ReaderAppearanceController(appModel: fixture.appModel)

        // Voice selection
        #expect(transportController.canSelectVoice)
        #expect(transportController.activeVoice == "Easton")
        await transportController.selectVoice("custom-narrator")
        #expect(fixture.appModel.preferences.activeVoice == "custom-narrator")
        #expect(transportController.activeVoiceDisplayName == "custom-narrator")
        #expect(await fixture.playback.clearCacheCount == 1)

        // Auto-advance toggle
        await transportController.setAutoAdvanceSections(false)
        #expect(fixture.appModel.preferences.autoAdvanceSections == false)
        #expect(transportController.snapshot.autoAdvanceSections == false)

        // Model… speech settings callback
        transportController.openSpeechSettings()
        #expect(openedSpeechSettingsCount == 1)

        // Theme picker (Obsidian Dark -> Light -> Sepia)
        await appearanceController.selectTheme(.light)
        #expect(fixture.appModel.preferences.theme == .light)
        #expect(appearanceController.snapshot.theme == .light)

        await appearanceController.selectTheme(.sepia)
        #expect(fixture.appModel.preferences.theme == .sepia)
        #expect(appearanceController.snapshot.theme == .sepia)

        // Typography stepper (11...32 pt in 2 pt steps)
        await appearanceController.increaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 18)

        await appearanceController.setFontSize(32)
        #expect(fixture.appModel.preferences.fontSize == 32)
        #expect(!appearanceController.snapshot.canIncreaseFontSize)
        #expect(appearanceController.snapshot.canDecreaseFontSize)

        await appearanceController.setFontSize(11)
        #expect(fixture.appModel.preferences.fontSize == 11)
        #expect(!appearanceController.snapshot.canDecreaseFontSize)
        #expect(appearanceController.snapshot.canIncreaseFontSize)

        await appearanceController.increaseFontSize()
        #expect(fixture.appModel.preferences.fontSize == 13)

        await fixture.appModel.shutdown()
    }
}
}
