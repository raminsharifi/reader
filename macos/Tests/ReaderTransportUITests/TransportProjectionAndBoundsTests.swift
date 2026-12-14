import Foundation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
import ReaderTransportUI
import Testing

extension ReaderTransportUITestSuites {
@MainActor
@Suite("Transport & Appearance State Projection", .serialized)
struct TransportProjectionAndBoundsTests {
    @Test("Projects lifecycle availability from bootstrapping through ready, opening, error, and shutdown")
    func lifecycleAvailabilityProjection() async {
        let initGate = TransportTestGate()
        let fixture = TransportTestFixture(weightsReady: false, selectedModelCached: false)
        await fixture.backend.setInitHandler {
            await initGate.enterAndWait()
            return InitResult(
                preferences: .default,
                recent: [],
                ocrEngines: [.macOSVision],
                weightsReady: false,
                selectedModelCached: false
            )
        }

        // Before bootstrap starts: loading, controls disabled
        let initial = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(initial.availability.isLoading)
        #expect(!initial.canPlayPause)
        #expect(!initial.canStop)
        #expect(!initial.canAdjustAudioControls)
        #expect(!initial.voiceEntry.canOpenSettings)

        // During bootstrap
        let bootstrapTask = Task { await fixture.appModel.bootstrap() }
        await initGate.waitUntilEntered()

        let booting = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(booting.availability.isLoading)
        #expect(booting.voiceEntry.isLoading)
        #expect(!booting.voiceEntry.canOpenSettings)

        let bootingAppearance = ReaderTransportProjection.appearanceSnapshot(for: fixture.appModel)
        #expect(bootingAppearance.isLoading)
        #expect(!bootingAppearance.canSelectTheme)
        #expect(!bootingAppearance.canIncreaseFontSize)

        await initGate.release()
        await bootstrapTask.value

        // Ready with no document open
        let noDoc = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(noDoc.availability == .noDocument(message: "No document open"))
        #expect(noDoc.resolvedStatusText == "No document open")
        #expect(!noDoc.canPlayPause)
        #expect(!noDoc.canStop)
        #expect(!noDoc.canAdjustAudioControls)
        #expect(!noDoc.canToggleQueue)
        // Voice/model settings stay enabled once worker is ready even without an open document
        #expect(noDoc.voiceEntry.canOpenSettings)
        #expect(noDoc.voiceEntry.statusLabel == "Model not cached")
        #expect(noDoc.voiceEntry.statusVariant == .warning)

        let readyAppearance = ReaderTransportProjection.appearanceSnapshot(for: fixture.appModel)
        #expect(!readyAppearance.isLoading)
        #expect(readyAppearance.canSelectTheme)
        #expect(readyAppearance.canIncreaseFontSize)
        #expect(readyAppearance.canDecreaseFontSize)

        // While opening a document
        let openGate = TransportTestGate()
        await fixture.backend.setOpenHandler { request in
            await openGate.enterAndWait()
            return TransportTestFixtures.makeDocument(
                id: request.document,
                path: request.path,
                title: "Guide",
                format: .pdf,
                sections: [
                    TransportTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Hello PDF."]),
                ]
            )
        }
        let openTask = Task { await fixture.appModel.openDocument(path: "/tmp/guide.pdf") }
        await openGate.waitUntilEntered()

        let opening = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(opening.availability.isLoading)
        #expect(!opening.canPlayPause)
        #expect(!opening.canAdjustAudioControls)

        await openGate.release()
        await openTask.value

        let loaded = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(loaded.availability == .ready)
        #expect(loaded.documentFormat == .pdf)
        #expect(loaded.sectionProgressText == "Page 1 of 1")
        #expect(loaded.canPlayPause)
        #expect(!loaded.canStop)
        #expect(loaded.canAdjustAudioControls)
        #expect(loaded.canToggleQueue)
        #expect(loaded.queueCount == 1)

        // After shutdown
        await fixture.appModel.shutdown()
        let shutDown = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(!shutDown.availability.isReady)
        #expect(!shutDown.canPlayPause)
        #expect(!shutDown.canAdjustAudioControls)
        #expect(!shutDown.voiceEntry.canOpenSettings)

        let shutDownAppearance = ReaderTransportProjection.appearanceSnapshot(for: fixture.appModel)
        #expect(!shutDownAppearance.canSelectTheme)
        #expect(!shutDownAppearance.canIncreaseFontSize)
        #expect(!shutDownAppearance.canDecreaseFontSize)
    }

    @Test("Cross-section sentence skip boundaries skip empty sections and disable at true document edges")
    func crossSectionEmptySectionSkipBoundaries() async {
        // Section 0: empty (cover)
        // Section 1: 2 chunks
        // Section 2: empty (illustration page)
        // Section 3: 1 chunk
        // Section 4: empty (colophon)
        let sections = [
            TransportTestFixtures.makeSection(index: 0, title: "Cover", texts: []),
            TransportTestFixtures.makeSection(index: 1, title: "Chapter 1", texts: ["One.", "Two."]),
            TransportTestFixtures.makeSection(index: 2, title: "Plate", texts: []),
            TransportTestFixtures.makeSection(index: 3, title: "Chapter 2", texts: ["Three."]),
            TransportTestFixtures.makeSection(index: 4, title: "End", texts: []),
        ]
        let fixture = TransportTestFixture()
        await fixture.bootstrapAndOpen(sections: sections, lastSection: 1, lastChunk: 0)

        // At (1, 0): section 0 is empty -> NO previous sentence! Next is (1, 1) -> YES!
        let s1c0 = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(!s1c0.canPreviousSentence)
        #expect(s1c0.canNextSentence)
        #expect(s1c0.canPreviousSection) // section 0 exists even though empty
        #expect(s1c0.canNextSection)

        // At (1, 1): previous is (1, 0), next skips empty section 2 to (3, 0) -> BOTH enabled!
        await fixture.appModel.navigate(toSection: 1, chunk: 1)
        let s1c1 = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(s1c1.canPreviousSentence)
        #expect(s1c1.canNextSentence)

        // At empty middle section (2, 0): Play disabled (no chunks in section),
        // but previous reaches (1, 1) and next reaches (3, 0)!
        await fixture.appModel.navigate(toSection: 2, chunk: 0)
        let s2c0 = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(!s2c0.canPlayPause)
        #expect(s2c0.canPreviousSentence)
        #expect(s2c0.canNextSentence)

        // At (3, 0): previous skips empty section 2 to (1, 1), next sees only empty section 4 -> disabled!
        await fixture.appModel.navigate(toSection: 3, chunk: 0)
        let s3c0 = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(s3c0.canPreviousSentence)
        #expect(!s3c0.canNextSentence)
        #expect(s3c0.canNextSection) // section 4 exists even though empty

        // At trailing empty section (4, 0): previous reaches (3, 0), next disabled, play disabled
        await fixture.appModel.navigate(toSection: 4, chunk: 0)
        let s4c0 = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(!s4c0.canPlayPause)
        #expect(s4c0.canPreviousSentence)
        #expect(!s4c0.canNextSentence)

        await fixture.appModel.shutdown()
    }

    @Test("Active selection narration bounds sentence skip to selection queue and does not leak to document")
    func selectionQueueSentenceSkipBounds() async {
        let sections = [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Doc A.", "Doc B."]),
            TransportTestFixtures.makeSection(index: 1, title: "Ch 2", texts: ["Doc C."]),
        ]
        let fixture = TransportTestFixture()
        await fixture.bootstrapAndOpen(sections: sections, lastSection: 0, lastChunk: 1)

        // Read a 2-sentence selection
        await fixture.appModel.readSelection("Selected one. Selected two.")

        let atFirstSelection = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(atFirstSelection.selection == .active(currentIndex: 0, totalCount: 2, preview: "Selected one."))
        #expect(!atFirstSelection.canPreviousSentence)
        #expect(atFirstSelection.canNextSentence)
        #expect(atFirstSelection.canPlayPause)
        #expect(atFirstSelection.canStop)
        #expect(atFirstSelection.queueCount == 2)

        // Advance to final selection sentence
        await fixture.appModel.shiftSentence(by: 1)
        let atLastSelection = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(atLastSelection.selection == .active(currentIndex: 1, totalCount: 2, preview: "Selected two."))
        #expect(atLastSelection.canPreviousSentence)
        #expect(!atLastSelection.canNextSentence) // Must not leak into Ch 2!

        await fixture.appModel.shutdown()
    }

    @Test("Selection preparing disables Play and sentence skip while keeping Stop enabled to cancel")
    func selectionPreparingPlayDisableAndStopCancellation() async {
        let chunkGate = TransportTestGate()
        let fixture = TransportTestFixture()
        await fixture.backend.setChunkSelectionHandler { request in
            await chunkGate.enterAndWait()
            return ChunkSelectionResult(texts: [request.text])
        }
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Sentence one.", "Sentence two."]),
        ])

        let controller = ReaderTransportController(appModel: fixture.appModel)

        let selectionTask = Task { await fixture.appModel.readSelection("Preparing passage.") }
        await chunkGate.waitUntilEntered()

        let preparing = controller.snapshot
        #expect(preparing.selection.isPreparing)
        #expect(!preparing.canPlayPause)
        #expect(preparing.canStop)
        #expect(!preparing.canPreviousSentence)
        #expect(!preparing.canNextSentence)
        #expect(preparing.resolvedStatusText == "Preparing selection…")

        // Attempting Play/Pause while preparing is a no-op
        await controller.playPause()
        #expect(await fixture.playback.playedRequests.isEmpty)

        // Stop cancels preparing selection cleanly
        await controller.stopPlayback()
        await chunkGate.release()
        await selectionTask.value

        let afterStop = controller.snapshot
        #expect(afterStop.selection == .none)
        #expect(afterStop.playbackState == .idle)
        #expect(afterStop.canPlayPause)
        #expect(!afterStop.canStop)

        // Even if playback is actively .playing when a new selection begins chunking,
        // canPlayPause must unconditionally return false while isChunkingSelection == true.
        let secondGate = TransportTestGate()
        await fixture.backend.setChunkSelectionHandler { request in
            await secondGate.enterAndWait()
            return ChunkSelectionResult(texts: [request.text])
        }
        await controller.playPause()
        #expect(fixture.appModel.playback.state == .playing)

        let activeSelectionTask = Task { await fixture.appModel.readSelection("Interrupting selection.") }
        await secondGate.waitUntilEntered()
        #expect(fixture.appModel.playback.isChunkingSelection)
        #expect(!ReaderTransportProjection.canPlayPause(for: fixture.appModel))

        await controller.stopPlayback()
        await secondGate.release()
        await activeSelectionTask.value

        await fixture.appModel.shutdown()
    }

    @Test("Pause stays enabled during real buffering and playing states")
    func pauseEnabledDuringBufferingAndPlaying() async {
        let fixture = TransportTestFixture()
        await fixture.playback.setPlayBehaviorState(.buffering)
        await fixture.bootstrapAndOpen(sections: [
            TransportTestFixtures.makeSection(index: 0, title: "Ch 1", texts: ["Hello world."]),
        ])
        let controller = ReaderTransportController(appModel: fixture.appModel)

        // Start playback -> enters .buffering
        await controller.playPause()
        let buffering = controller.snapshot
        #expect(buffering.playbackState == .buffering)
        #expect(buffering.isPlayingOrBuffering)
        #expect(buffering.playPauseTitle == "Pause")
        #expect(buffering.canPlayPause)
        #expect(buffering.canStop)

        // Pause while buffering -> transitions to .paused
        await controller.playPause()
        let paused = controller.snapshot
        #expect(paused.playbackState == .paused)
        #expect(paused.playPauseTitle == "Play")
        #expect(paused.canPlayPause)
        #expect(paused.canStop)

        // Resume -> transitions to .playing
        await controller.playPause()
        let playing = controller.snapshot
        #expect(playing.playbackState == .playing)
        #expect(playing.playPauseTitle == "Pause")
        #expect(playing.canPlayPause)
        #expect(playing.canStop)

        await fixture.appModel.shutdown()
    }

    @Test("Status projection surfaces OCR, export progress, and speech configuration truthfully")
    func operationStatusAndVoiceBadgeProjection() async {
        let ocrGate = TransportTestGate()
        let exportGate = TransportTestGate()
        let configGate = TransportTestGate()
        let fixture = TransportTestFixture()

        await fixture.backend.setOCRHandler { request in
            await ocrGate.enterAndWait()
            return OCRSectionResult(
                section: TransportTestFixtures.makeSection(
                    index: request.section,
                    title: "Page 1",
                    texts: ["OCR text."],
                    needsOCR: false,
                    ocrApplied: true,
                    isOCRChunks: true
                )
            )
        }
        await fixture.backend.setExportHandler { request, onProgress in
            onProgress(ExportProgress(completed: 1, total: 3))
            await exportGate.enterAndWait()
            return ExportAudioResult(path: request.path)
        }
        await fixture.backend.setConfigureSpeechHandler { _, onProgress in
            onProgress(ModelConfigurationProgress(phase: .downloading, percent: 40))
            await configGate.enterAndWait()
            return ConfigureSpeechResult(
                preferences: try SpeechPreferencesUpdate(
                    speechBackend: "https://speech.example.ts.net",
                    speechModel: SpeechModel(repo: "gradium/phonon-31m-en", engine: "audiocpp", device: "cuda"),
                    speechModelVoice: "default"
                ),
                weightsReady: true
            )
        }

        await fixture.bootstrapAndOpen(
            sections: [
                TransportTestFixtures.makeSection(index: 0, title: "Page 1", texts: ["Alpha.", "Beta."]),
            ],
            format: .pdf
        )

        // OCR in progress
        let ocrTask = Task { await fixture.appModel.runOCR() }
        await ocrGate.waitUntilEntered()
        #expect(ReaderTransportProjection.transportSnapshot(for: fixture.appModel).resolvedStatusText == "Running offline OCR…")
        await ocrGate.release()
        await ocrTask.value

        // WAV Export in progress
        let exportTask = Task { await fixture.appModel.exportCurrentSection(to: "/tmp/out.wav") }
        await exportGate.waitUntilEntered()
        let exportingSnapshot = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(exportingSnapshot.resolvedStatusText.contains("Exporting WAV"))
        await exportGate.release()
        await exportTask.value

        // Speech model configuring -> voice entry shows loading and disables settings button
        let configTask = Task {
            await fixture.appModel.configureSpeech(
                backend: "https://speech.example.ts.net",
                repo: "gradium/phonon-31m-en"
            )
        }
        await configGate.waitUntilEntered()
        let configuringSnapshot = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(configuringSnapshot.voiceEntry.isLoading)
        #expect(!configuringSnapshot.voiceEntry.canOpenSettings)
        await configGate.release()
        await configTask.value

        // After remote model configuration: "default" displays as "Default" and readiness is "Speech server"
        let configuredSnapshot = ReaderTransportProjection.transportSnapshot(for: fixture.appModel)
        #expect(configuredSnapshot.voiceEntry.voiceName == "Default")
        #expect(configuredSnapshot.voiceEntry.statusLabel == "Speech server")
        #expect(configuredSnapshot.voiceEntry.statusVariant == .ok)
        #expect(configuredSnapshot.voiceEntry.canOpenSettings)

        await fixture.appModel.shutdown()
    }

    @Test("Appearance layout tier resolution adapts cleanly without expanding in shared headers")
    func appearanceLayoutTierResolution() {
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: nil) == .regular)
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: 460) == .regular)
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: 448) == .regular)
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: 440) == .compact)
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: 340) == .compact)
        #expect(ReaderTransportProjection.resolveAppearanceLayoutTier(availableWidth: 260) == .narrow)

        // Without typography controls (8-palette gem strip + Palette Studio button alone ~305 pt)
        #expect(
            ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: 320,
                showsTypographyControls: false
            ) == .regular
        )
        #expect(
            ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: 312,
                showsTypographyControls: false
            ) == .regular
        )
        #expect(
            ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: 305,
                showsTypographyControls: false
            ) == .compact
        )
        #expect(
            ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: 210,
                showsTypographyControls: false
            ) == .narrow
        )

        #expect(
            ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: 800,
                dynamicTypeSize: .accessibility2
            ) == .narrow
        )
    }
}
}
