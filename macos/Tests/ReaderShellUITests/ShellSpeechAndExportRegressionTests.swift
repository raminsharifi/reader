import AppKit
import Foundation
import ReaderAppSupport
import ReaderAudio
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderShellUI
import ReaderSpeechUI
import ReaderState
import ReaderTransportUI
import ReaderWorker
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
@Suite("Shell Speech Backend Routing, Live Speed Without Re-Synthesis & WAV Export Protection", .serialized)
@MainActor
struct ShellSpeechAndExportRegressionTests {
    // MARK: - Scenario 5: Speech Backend Routing Parity

    @Test("Scenario 5: Legacy speech server, preconfigured audio.cpp server, and downloadable audio.cpp package configure cleanly through SpeechSettingsSheet/AppModel and route synthesis requests accurately")
    func speechBackendRoutingParityThroughShell() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario5")
        defer { temp.cleanup() }

        let scriptURL = temp.fileURL("protocol_worker.py")
        try Self.protocolWorkerScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let workerConfig = WorkerConfiguration(
            backendDirectory: temp.rootURL,
            pythonExecutable: ShellDocumentFixtures.resolveSystemPythonExecutable(),
            libraryPath: temp.libraryURL,
            arguments: ["-u", scriptURL.path],
            gracefulShutdownTimeout: .milliseconds(300),
            terminateEscalationTimeout: .milliseconds(300)
        )
        let worker = ReaderWorker(configuration: workerConfig)
        let audioOutput = ShellHeadlessAudioOutput(supportsLiveRate: true)
        let playback = AudioPlaybackService(speech: worker, output: audioOutput)
        let services = ReaderServices(backend: worker, playback: playback)
        let session = ReaderAppSession(
            services: services,
            validator: SyntacticDocumentIntakeValidator()
        )
        let shellModel = ReaderShellModel(session: session)
        defer { shellModel.cancelPendingTasks() }

        let hostedShell = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            )
        )
        defer { hostedShell.close() }

        await shellModel.startSessionIfNeeded()
        #expect(shellModel.appModel.isWorkerReady)

        let docURL = temp.fileURL("routing-demo.epub")
        _ = await shellModel.handleFileImporterResult(.success(docURL))
        #expect(shellModel.appModel.document.hasSections)

        // Open SpeechSettingsSheet as the ACTUAL sheet attached to the hosted ReaderWindowView window
        hostedShell.layoutAndSettle(passes: 3)
        #expect(hostedShell.pressAccessibilityElement(identifier: ControlsAccessibilityID.voiceSettingsButton))
        #expect(shellModel.isSpeechSettingsPresented)

        let sheetAttached = await shellWaitUntil {
            guard let sheet = hostedShell.attachedSheetWindow else { return false }
            hostedShell.layoutAttachedSheet(passes: 1)
            return hostedShell.accessibilityElement(identifier: SpeechAccessibilityID.applyButton, in: sheet) != nil
        }
        #expect(sheetAttached)
        let sheetWindow = try #require(hostedShell.attachedSheetWindow)
        hostedShell.layoutAttachedSheet(passes: 3)

        // 1. Legacy Phonon speech server routing
        shellModel.appModel.setSpeechBackendDraft("http://127.0.0.1:18440")
        shellModel.appModel.setSpeechModelRepoDraft("")
        hostedShell.layoutAttachedSheet(passes: 2)
        #expect(hostedShell.pressAccessibilityElement(identifier: SpeechAccessibilityID.applyButton, in: sheetWindow))

        let legacyReady = await shellWaitUntil {
            !shellModel.appModel.speechSettings.isConfiguring
                && shellModel.appModel.speechSettings.activeTarget.backend == "http://127.0.0.1:18440"
                && shellModel.appModel.speechSettings.activeTarget.model?.engine == "legacy"
        }
        #expect(legacyReady)
        #expect(shellModel.appModel.speechSettings.readinessBadge == .speechServer)

        await shellModel.appModel.readFrom(chunkIndex: 0)
        #expect(await shellWaitUntil { shellModel.appModel.playback.state == .playing })
        await shellModel.appModel.stopPlayback()

        // 2. Preconfigured audio.cpp server routing via catalog browsing + selecting an installed model
        //    WITHOUT triggering any unwanted package downloads
        shellModel.appModel.setSpeechBackendDraft("http://127.0.0.1:18441")
        shellModel.appModel.setSpeechModelRepoDraft("")
        hostedShell.layoutAttachedSheet(passes: 2)
        #expect(hostedShell.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton, in: sheetWindow))
        #expect(await shellWaitUntil {
            shellModel.appModel.speechSettings.catalogModels.count == 2
                && shellModel.appModel.speechSettings.catalogModels.contains(where: { $0.id == "preconfigured_audio_cpp_en" && $0.isInstalled })
        })
        hostedShell.layoutAttachedSheet(passes: 3)

        let preconfiguredRowID = SpeechAccessibilityID.catalogRow(for: "preconfigured_audio_cpp_en")
        #expect(hostedShell.pressAccessibilityElement(identifier: preconfiguredRowID, in: sheetWindow))

        let preconfiguredReady = await shellWaitUntil {
            !shellModel.appModel.speechSettings.isConfiguring
                && shellModel.appModel.speechSettings.activeTarget.backend == "http://127.0.0.1:18441"
                && shellModel.appModel.speechSettings.activeTarget.model?.repo == "preconfigured_audio_cpp_en"
                && shellModel.appModel.speechSettings.activeTarget.model?.engine == "audio.cpp"
                && shellModel.appModel.speechSettings.activeTarget.model?.isManaged == false
        }
        #expect(preconfiguredReady)

        // Confirm preconfigured audio.cpp catalog browse + selection triggered ZERO package downloads
        let configLogURL = temp.fileURL("config_log.json")
        let preconfiguredConfigEntries = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: configLogURL)
        ) as? [[String: Any]] ?? []
        let preconfiguredDownloads = preconfiguredConfigEntries.filter {
            ($0["backend"] as? String) == "http://127.0.0.1:18441" && ($0["download_started"] as? Bool) == true
        }
        #expect(preconfiguredDownloads.isEmpty)

        await shellModel.appModel.readFrom(chunkIndex: 0)
        #expect(await shellWaitUntil { shellModel.appModel.playback.state == .playing })
        await shellModel.appModel.stopPlayback()

        // 3. Downloadable audio.cpp package via catalog discovery + managed installation
        shellModel.appModel.setSpeechBackendDraft("http://127.0.0.1:18442")
        shellModel.appModel.setSpeechModelRepoDraft("")
        hostedShell.layoutAttachedSheet(passes: 2)
        #expect(hostedShell.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton, in: sheetWindow))
        #expect(await shellWaitUntil {
            shellModel.appModel.speechSettings.catalogModels.count == 2
                && shellModel.appModel.speechSettings.catalogModels.contains(where: { $0.id == "kitten_tts_2_mini_f32" })
        })
        hostedShell.layoutAttachedSheet(passes: 3)

        let downloadableRowID = SpeechAccessibilityID.catalogRow(for: "kitten_tts_2_mini_f32")
        #expect(hostedShell.pressAccessibilityElement(identifier: downloadableRowID, in: sheetWindow))

        let managedReady = await shellWaitUntil {
            !shellModel.appModel.speechSettings.isConfiguring
                && shellModel.appModel.speechSettings.activeTarget.backend == "http://127.0.0.1:18442"
                && shellModel.appModel.speechSettings.activeTarget.model?.repo == "kitten_tts_2_mini_f32"
                && shellModel.appModel.speechSettings.activeTarget.model?.isManaged == true
                && shellModel.appModel.speechSettings.catalogModels.first(where: { $0.id == "kitten_tts_2_mini_f32" })?.isInstalled == true
        }
        #expect(managedReady)

        // Dismiss the attached sheet cleanly through its Done button
        #expect(hostedShell.pressAccessibilityElement(identifier: SpeechAccessibilityID.doneButton, in: sheetWindow))
        #expect(await shellWaitUntil { !shellModel.isSpeechSettingsPresented })

        await shellModel.appModel.readFrom(chunkIndex: 0)
        #expect(await shellWaitUntil { shellModel.appModel.playback.state == .playing })
        await shellModel.appModel.stopPlayback()

        // Verify the protocol worker received ACTUAL incoming wire `synthesize` payloads for all 3 backends
        let synthLogURL = temp.fileURL("synth_log.json")
        let synthLogData = try Data(contentsOf: synthLogURL)
        let synthLog = try JSONSerialization.jsonObject(with: synthLogData) as? [[String: Any]] ?? []

        let legacyWire = synthLog.first { ($0["backend"] as? String) == "http://127.0.0.1:18440" }
        #expect(legacyWire != nil)
        #expect((legacyWire?["model"] as? String) == "phonon-legacy-server")
        #expect((legacyWire?["voice"] as? String) == "Easton")

        let preconfiguredWire = synthLog.first { ($0["backend"] as? String) == "http://127.0.0.1:18441" }
        #expect(preconfiguredWire != nil)
        #expect((preconfiguredWire?["model"] as? String) == "preconfigured_audio_cpp_en")
        #expect((preconfiguredWire?["voice"] as? String) == "default")

        let managedWire = synthLog.first { ($0["backend"] as? String) == "http://127.0.0.1:18442" }
        #expect(managedWire != nil)
        #expect((managedWire?["model"] as? String) == "kitten_tts_2_mini_f32")
        #expect((managedWire?["voice"] as? String) == "default")

        let allConfigEntries = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: configLogURL)
        ) as? [[String: Any]] ?? []
        #expect(allConfigEntries.contains {
            ($0["backend"] as? String) == "http://127.0.0.1:18442"
                && ($0["repo"] as? String) == "kitten_tts_2_mini_f32"
                && ($0["download_started"] as? Bool) == true
        })

        _ = await session.shutdown()
    }

    // MARK: - Scenario 6: Live Speed Without Re-Synthesis, Atomic WAV Export & Quit Protection

    @Test("Scenario 6: Changing live speed (0.50x-2.00x) adjusts live playback rate with zero duplicate synthesize RPCs, Cmd+E exports valid atomic WAV, and active-export termination protection defers quit until confirmed")
    func liveSpeedNoResynthesisAtomicWAVExportAndTerminationProtection() async throws {
        let temp = try ShellTemporaryWorkspace(prefix: "ShellScenario6")
        defer { temp.cleanup() }

        let scriptURL = temp.fileURL("protocol_worker.py")
        try Self.protocolWorkerScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let workerConfig = WorkerConfiguration(
            backendDirectory: temp.rootURL,
            pythonExecutable: ShellDocumentFixtures.resolveSystemPythonExecutable(),
            libraryPath: temp.libraryURL,
            arguments: ["-u", scriptURL.path],
            gracefulShutdownTimeout: .milliseconds(400),
            terminateEscalationTimeout: .milliseconds(400)
        )
        let worker = ReaderWorker(configuration: workerConfig)
        let audioOutput = ShellHeadlessAudioOutput(supportsLiveRate: true)
        let playback = AudioPlaybackService(speech: worker, output: audioOutput)
        let services = ReaderServices(backend: worker, playback: playback)

        @MainActor
        final class TerminationPolicyBox {
            var promptCount: Int = 0
            var response: ActiveExportTerminationDecision = .cancelTermination
        }
        let policyBox = TerminationPolicyBox()

        let session = ReaderAppSession(
            services: services,
            validator: SyntacticDocumentIntakeValidator(),
            activeExportTerminationHandler: { _ in
                policyBox.promptCount += 1
                return policyBox.response
            }
        )

        let exportedWAVURL = temp.fileURL("section-atomic.wav")
        let savePanel = ShellStubSavePanelPresenter(
            result: .selected(exportedWAVURL, overwriteConfirmed: true)
        )
        let shellModel = ReaderShellModel(
            session: session,
            savePanelPresenter: savePanel,
            revealInFinder: { _ in },
            exportDefaultDirectory: temp.rootURL
        )
        defer { shellModel.cancelPendingTasks() }

        let hosted = ShellHostedWindow(
            rootView: ReaderWindowView(
                shellModel: shellModel,
                autoStartSession: false,
                applyPreferredColorScheme: false
            )
        )
        defer { hosted.close() }

        await shellModel.startSessionIfNeeded()
        let openOutcome = await shellModel.handleFileImporterResult(.success(temp.fileURL("single-chunk.epub")))
        #expect(openOutcome.isAccepted)
        #expect(shellModel.appModel.document.currentChunks.count == 1)

        // 1. Start playback of the single sentence and verify exactly 1 synthesize request occurred
        await shellModel.transportController.playPause()
        #expect(await shellWaitUntil { shellModel.appModel.playback.state == .playing && audioOutput.playCalls == 1 })

        let synthLogURL = temp.fileURL("synth_log.json")
        func readSynthesizeCount() throws -> Int {
            let data = try Data(contentsOf: synthLogURL)
            let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            return entries.count
        }
        let synthCountBeforeSpeedChanges = try readSynthesizeCount()
        #expect(synthCountBeforeSpeedChanges == 1)

        // 2. Sweep live playback speed from 0.50x -> 1.25x -> 1.75x -> 2.00x via ReaderTransportController
        for targetSpeed in [0.50, 1.25, 1.75, 2.00] {
            shellModel.transportController.previewSpeed(targetSpeed)
            await shellModel.transportController.waitForPendingSpeedUpdates()
            #expect(abs(audioOutput.lastRate - targetSpeed) < 0.01)

            shellModel.transportController.commitSpeed(targetSpeed)
            await shellModel.transportController.waitForPendingSpeedUpdates()
            #expect(abs(audioOutput.lastRate - targetSpeed) < 0.01)
            #expect(abs(shellModel.appModel.preferences.speed - targetSpeed) < 0.01)
        }

        // Assert ZERO duplicate synthesize RPCs were dispatched during all live speed changes
        #expect(try readSynthesizeCount() == synthCountBeforeSpeedChanges)
        await shellModel.appModel.stopPlayback()

        // 3. Trigger Cmd+E (`commandController.exportSectionWAV()`) with injected destination -> valid atomic WAV
        #expect(shellModel.commandController.snapshot.canExportSectionWAV)
        shellModel.commandController.exportSectionWAV()
        await shellModel.waitForPendingShellTasks()

        #expect(savePanel.requestCount == 1)
        #expect(savePanel.lastDefaultDirectory == temp.rootURL)
        #expect(FileManager.default.fileExists(atPath: exportedWAVURL.path))
        let wavBytes = try Data(contentsOf: exportedWAVURL)
        let decoded = try WAVDecoder.decode(wavBytes)
        #expect(decoded.sampleRate == 24_000)
        #expect(decoded.frameCount > 0)
        #expect(shellModel.exportController.presentedOutcome?.destinationURL == exportedWAVURL)

        // Verify the logged incoming `export` wire payload carried committed speed (2.0), active voice/target, and texts
        let exportLogURL = temp.fileURL("export_log.json")
        let exportLog = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: exportLogURL)
        ) as? [[String: Any]] ?? []
        let firstExportWire = try #require(exportLog.first)
        #expect(abs(((firstExportWire["speed"] as? Double) ?? 0) - 2.0) < 0.001)
        #expect((firstExportWire["voice"] as? String) == "Easton")
        #expect((firstExportWire["backend"] as? String) == "")
        #expect((firstExportWire["model"] as? String) == "")
        #expect((firstExportWire["text_count"] as? Int) == 1)
        #expect((firstExportWire["texts"] as? [String]) == ["Single deterministic sentence."])

        // Also verify header Export WAV button dispatches through shellModel and honors exportDefaultDirectory
        let headerExportWAVURL = temp.fileURL("section-header-export.wav")
        savePanel.nextResult = .selected(headerExportWAVURL, overwriteConfirmed: true)
        hosted.layoutAndSettle(passes: 3)
        #expect(hosted.pressAccessibilityElement(identifier: SpeechAccessibilityID.exportButton))
        await shellModel.waitForPendingShellTasks()
        #expect(savePanel.requestCount == 2)
        #expect(savePanel.lastDefaultDirectory == temp.rootURL)
        #expect(FileManager.default.fileExists(atPath: headerExportWAVURL.path))

        // 4. Active-export termination protection defers quit until confirmed or completed
        let gatedExportURL = temp.fileURL("slow-export.wav")
        let gateFileURL = temp.fileURL("export_release.flag")
        savePanel.nextResult = .selected(gatedExportURL, overwriteConfirmed: true)

        let exportTask = Task { @MainActor in
            await shellModel.triggerExportSectionWAVAsync()
        }
        let exportActive = await shellWaitUntil {
            shellModel.appModel.export.isExporting
        }
        #expect(exportActive)

        // Dismiss progress to background, then request termination with .cancelTermination
        shellModel.appModel.dismissExportProgress()
        #expect(shellModel.appModel.export.isProgressDismissed)

        let coordinator = ReaderTerminationCoordinator(session: session)
        var firstShouldTerminate: Bool?
        let firstReply = coordinator.beginTermination { shouldTerminate in
            firstShouldTerminate = shouldTerminate
        }
        #expect(firstReply == .terminateLater)
        await coordinator.waitForActiveTermination()

        // Termination was deferred/cancelled, worker stays alive, and progress sheet was re-presented!
        #expect(policyBox.promptCount == 1)
        #expect(firstShouldTerminate == false)
        #expect(!shellModel.appModel.isShutDown)
        #expect(shellModel.appModel.export.isExporting)
        #expect(shellModel.appModel.export.isProgressPresented)

        // Release the gated export so it finishes cleanly, then confirm termination proceeds cleanly
        try "go".write(to: gateFileURL, atomically: true, encoding: .utf8)
        await exportTask.value
        #expect(!shellModel.appModel.export.isExporting)
        #expect(FileManager.default.fileExists(atPath: gatedExportURL.path))

        // Also verify aborting an active export when the user explicitly chooses .terminateAndAbortExport
        try? FileManager.default.removeItem(at: gateFileURL)
        let secondGatedURL = temp.fileURL("slow-export-abort.wav")
        savePanel.nextResult = .selected(secondGatedURL, overwriteConfirmed: true)
        policyBox.response = .terminateAndAbortExport

        let secondExportTask = Task { @MainActor in
            await shellModel.triggerExportSectionWAVAsync()
        }
        #expect(await shellWaitUntil { shellModel.appModel.export.isExporting })

        var secondShouldTerminate: Bool?
        let secondReply = coordinator.beginTermination { shouldTerminate in
            secondShouldTerminate = shouldTerminate
        }
        #expect(secondReply == .terminateLater)
        await coordinator.waitForActiveTermination()
        await secondExportTask.value

        #expect(policyBox.promptCount == 2)
        #expect(secondShouldTerminate == true)
        #expect(shellModel.appModel.isShutDown)
    }

    /// Fully local, zero-network NDJSON Python protocol worker used by Scenarios 5 & 6.
    private static let protocolWorkerScript = #"""
    import base64
    import io
    import json
    import os
    import sys
    import time
    import wave
    from pathlib import Path

    library_path = Path(os.environ["PHONON_LIBRARY_PATH"])
    workspace_dir = library_path.parent
    synth_log_path = workspace_dir / "synth_log.json"
    export_log_path = workspace_dir / "export_log.json"
    config_log_path = workspace_dir / "config_log.json"

    prefs = {
        "theme": "dark",
        "font_size": 16,
        "voice": "Easton",
        "speed": 1.0,
        "volume": 1.0,
        "auto_advance_sections": True,
        "auto_ocr_scanned_pdf": False,
        "pdf_view_mode": "split",
        "speech_backend": "",
        "speech_model": {},
        "speech_model_voice": "default",
    }

    installed_models = {"pocket_tts_english_q8_0"}
    synth_log = []
    export_log = []
    config_log = []

    def save_library():
        library_path.write_text(json.dumps({"preferences": prefs}, indent=2), encoding="utf-8")

    def save_synth_log():
        synth_log_path.write_text(json.dumps(synth_log, indent=2), encoding="utf-8")

    def save_export_log():
        export_log_path.write_text(json.dumps(export_log, indent=2), encoding="utf-8")

    def save_config_log():
        config_log_path.write_text(json.dumps(config_log, indent=2), encoding="utf-8")

    def make_wav_bytes(samples=4800):
        buf = io.BytesIO()
        with wave.open(buf, "wb") as w:
            w.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
            w.writeframes(b"\x01\x00" * samples)
        return buf.getvalue()

    def emit(obj):
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

    save_library()
    save_synth_log()
    save_export_log()
    save_config_log()

    for line in sys.stdin:
        req = json.loads(line)
        req_id = req["id"]
        op = req["op"]
        args = req.get("args", {})
        try:
            if op == "init":
                emit({
                    "id": req_id,
                    "result": {
                        "preferences": prefs,
                        "recent": [],
                        "ocr_engines": [],
                        "weights_ready": True,
                        "selected_model_cached": True,
                    },
                })
            elif op == "open":
                doc_id = args["document"]
                path = args["path"]
                single_chunk = Path(path).name.startswith("single-chunk")
                chunks = [{"text": "Single deterministic sentence.", "is_ocr": False}] if single_chunk else [
                    {"text": "First routing sentence.", "is_ocr": False},
                    {"text": "Second routing sentence.", "is_ocr": False},
                ]
                entry = {
                    "file_path": path,
                    "title": Path(path).stem,
                    "author": "Protocol Harness",
                    "format": "epub",
                    "last_section_index": 0,
                    "last_chunk_index": 0,
                    "total_sections": 1,
                    "voice": prefs["voice"],
                    "speed": prefs["speed"],
                    "last_opened": "2026-01-01T00:00:00Z",
                    "bookmarks": [],
                    "speech_index_version": 2,
                }
                emit({
                    "id": req_id,
                    "result": {
                        "id": doc_id,
                        "path": path,
                        "title": Path(path).stem,
                        "author": "Protocol Harness",
                        "publisher": "Local",
                        "format": "epub",
                        "language": "en",
                        "cover": "",
                        "sections": [
                            {
                                "index": 0,
                                "title": "Chapter 1",
                                "page_number": None,
                                "paragraphs": [
                                    {
                                        "kind": "paragraph",
                                        "heading_level": 0,
                                        "chunk_indices": list(range(len(chunks))),
                                        "text": "",
                                    }
                                ],
                                "chunks": chunks,
                                "needs_ocr": False,
                                "ocr_applied": False,
                            }
                        ],
                        "toc": [{"title": "Chapter 1", "section_index": 0, "level": 0, "children": []}],
                        "entry": entry,
                        "recent": [entry],
                    },
                })
            elif op == "preferences":
                prefs.update(args)
                save_library()
                emit({"id": req_id, "result": {}})
            elif op == "position":
                emit({"id": req_id, "result": {}})
            elif op == "list_speech_models":
                backend = args.get("backend", "")
                if backend == "http://127.0.0.1:18441":
                    models = [
                        {
                            "id": "preconfigured_audio_cpp_en",
                            "name": "Preconfigured Audio.cpp English",
                            "installed": True,
                        },
                        {
                            "id": "preconfigured_audio_cpp_multilingual_long",
                            "name": "Preconfigured Audio.cpp Multilingual Long Speech Model Name",
                            "installed": True,
                        },
                    ]
                else:
                    models = [
                        {
                            "id": "pocket_tts_english_q8_0",
                            "name": "PocketTTS English Q8_0 GGUF",
                            "installed": "pocket_tts_english_q8_0" in installed_models,
                        },
                        {
                            "id": "kitten_tts_2_mini_f32",
                            "name": "KittenTTS 2 Mini F32 GGUF",
                            "installed": "kitten_tts_2_mini_f32" in installed_models,
                        },
                    ]
                emit({
                    "id": req_id,
                    "result": {
                        "models": models
                    },
                })
            elif op == "configure_speech":
                backend = args.get("backend", "")
                repo = args.get("repo", "")
                download_started = False
                if backend == "http://127.0.0.1:18440":
                    configured = {
                        "speech_backend": backend,
                        "speech_model": {
                            "repo": "phonon-legacy-server",
                            "engine": "legacy",
                            "device": "cpu",
                            "revision": "1.0",
                            "languages": ["en"],
                            "voices": ["Easton", "default"],
                            "managed": False,
                        },
                        "speech_model_voice": "Easton",
                    }
                elif backend == "http://127.0.0.1:18441":
                    selected_repo = repo or "preconfigured_audio_cpp_en"
                    configured = {
                        "speech_backend": backend,
                        "speech_model": {
                            "repo": selected_repo,
                            "engine": "audio.cpp",
                            "device": "metal",
                            "revision": "1.0",
                            "languages": ["en"],
                            "voices": ["default"],
                            "managed": False,
                        },
                        "speech_model_voice": "default",
                    }
                elif backend == "http://127.0.0.1:18442":
                    selected_repo = repo or "kitten_tts_2_mini_f32"
                    if selected_repo not in installed_models:
                        download_started = True
                        emit({"id": req_id, "model_progress": {"phase": "downloading", "percent": 50}})
                        emit({"id": req_id, "model_progress": {"phase": "loading", "percent": -1}})
                        installed_models.add(selected_repo)
                    configured = {
                        "speech_backend": backend,
                        "speech_model": {
                            "repo": selected_repo,
                            "engine": "audio.cpp",
                            "device": "metal",
                            "revision": "1.0",
                            "languages": ["en"],
                            "voices": ["default", "narrator"],
                            "managed": True,
                        },
                        "speech_model_voice": "default",
                    }
                else:
                    configured = {
                        "speech_backend": "",
                        "speech_model": {},
                        "speech_model_voice": "default",
                    }
                config_log.append({
                    "backend": backend,
                    "repo": repo,
                    "download_started": download_started,
                })
                save_config_log()
                prefs.update(configured)
                save_library()
                emit({"id": req_id, "result": {"preferences": configured, "weights_ready": True}})
            elif op == "synthesize":
                model_arg = args.get("model")
                model_repo = model_arg.get("repo", "") if isinstance(model_arg, dict) else ""
                synth_log.append({
                    "text": args.get("text", ""),
                    "voice": args.get("voice", ""),
                    "lang": args.get("lang", ""),
                    "speed": args.get("speed", 1.0),
                    "backend": args.get("backend", ""),
                    "model": model_repo,
                    "model_obj": model_arg if isinstance(model_arg, dict) else {},
                })
                save_synth_log()
                wav_b64 = base64.b64encode(make_wav_bytes()).decode("ascii")
                emit({"id": req_id, "result": {"wav": wav_b64}})
            elif op == "export":
                target = Path(args["path"])
                texts = args.get("texts", [])
                model_arg = args.get("model")
                model_repo = model_arg.get("repo", "") if isinstance(model_arg, dict) else ""
                export_log.append({
                    "path": str(target),
                    "texts": texts,
                    "text_count": len(texts),
                    "voice": args.get("voice", ""),
                    "lang": args.get("lang", ""),
                    "speed": args.get("speed", 1.0),
                    "backend": args.get("backend", ""),
                    "model": model_repo,
                    "model_obj": model_arg if isinstance(model_arg, dict) else {},
                })
                save_export_log()
                if target.name.startswith("slow-export"):
                    emit({"id": req_id, "progress": [0, len(texts)]})
                    gate = workspace_dir / "export_release.flag"
                    deadline = time.monotonic() + 10.0
                    while not gate.exists() and time.monotonic() < deadline:
                        time.sleep(0.02)
                target.parent.mkdir(parents=True, exist_ok=True)
                tmp_target = target.with_suffix(".wav.tmp")
                with wave.open(str(tmp_target), "wb") as out:
                    out.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
                    for i, _ in enumerate(texts):
                        out.writeframes(b"\x02\x00" * 480)
                        emit({"id": req_id, "progress": [i + 1, len(texts)]})
                tmp_target.replace(target)
                emit({"id": req_id, "result": {"path": str(target)}})
            else:
                emit({"id": req_id, "error": f"Unsupported test op: {op}"})
        except Exception as exc:
            emit({"id": req_id, "error": str(exc)})
    """#
}
}
