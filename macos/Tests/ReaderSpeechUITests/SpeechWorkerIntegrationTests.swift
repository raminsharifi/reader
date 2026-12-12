import AppKit
import Foundation
import ReaderAudio
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import ReaderWorker
import SwiftUI
import Testing

@Suite("Local End-to-End Integration (ReaderWorker + ReaderAudio + AppModel + ReaderSpeechUI)", .serialized)
@MainActor
struct SpeechWorkerIntegrationTests {
    @Test("Real ReaderWorker subprocess + AudioPlaybackService + SpeechSettingsSheet + WAVExportFlowController using temp library & temp WAV only")
    func endToEndLocalWorkerSpeechConfigAndWAVExport() async throws {
        let workspace = try TemporarySpeechTestDirectory(prefix: "SpeechIntegration")
        defer { workspace.cleanup() }

        let pythonURL = resolveLocalPythonExecutable()
        let scriptURL = workspace.fileURL("local_speech_worker_harness.py")
        try Self.localWorkerHarnessScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let workerConfig = WorkerConfiguration(
            backendDirectory: workspace.rootURL,
            pythonExecutable: pythonURL,
            libraryPath: workspace.libraryURL,
            arguments: ["-u", scriptURL.path],
            gracefulShutdownTimeout: .milliseconds(300),
            terminateEscalationTimeout: .milliseconds(300)
        )
        let worker = ReaderWorker(configuration: workerConfig)
        let output = HeadlessAudioPlaybackOutput(supportsLiveRate: true)
        let playback = AudioPlaybackService(speech: worker, output: output)
        let services = ReaderServices(backend: worker, playback: playback)

        let app = AppModel(services: services)
        await app.bootstrap()
        #expect(app.isWorkerReady)
        #expect(app.speechSettings.readinessBadge == .offlineReady)
        #expect(app.preferences.activeVoice == "Easton")

        // Open a synthetic document handled by the local harness (never touching real user library).
        let docPath = workspace.fileURL("integration.epub").path
        await app.openDocument(path: docPath)
        #expect(app.document.hasSections)
        #expect(app.canExportSection)

        // Set narration speed to 1.40× (even with live playback rate enabled, WAV export must use 1.40×).
        await app.setSpeed(1.4)
        #expect(abs(app.preferences.speed - 1.4) < 0.001)

        // Start playback briefly so we verify speech model reconfiguration clears audio cache cleanly.
        await app.playPause()
        let startedPlaying = await waitUntil { app.playback.state == .playing || app.playback.state == .buffering }
        #expect(startedPlaying)

        // Host SpeechSettingsSheet bound to real ReaderWorker-backed AppModel.
        let sheetFixture = HostedSpeechFixture(
            rootView: SpeechSettingsSheet(appModel: app),
            size: NSSize(width: 660, height: 780)
        )
        defer { sheetFixture.close() }

        // Discover catalog on a local simulated audio.cpp server identifier and select an uninstalled model.
        app.setSpeechBackendDraft("http://127.0.0.1:18443")
        sheetFixture.layoutAndSettle()

        #expect(sheetFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.listServerModelsButton))
        let catalogReady = await waitUntil { app.speechSettings.catalogModels.count == 2 }
        #expect(catalogReady)
        sheetFixture.layoutAndSettle()

        let managedRowID = SpeechAccessibilityID.catalogRow(for: "kitten_tts_2_mini_f32")
        #expect(sheetFixture.pressAccessibilityElement(identifier: managedRowID))
        let configuredRemote = await waitUntil {
            !app.speechSettings.isConfiguring
                && app.speechSettings.activeTarget.isRemote
                && app.speechSettings.activeTarget.model?.repo == "kitten_tts_2_mini_f32"
                && app.speechSettings.catalogModels.first(where: { $0.id == "kitten_tts_2_mini_f32" })?.isInstalled == true
        }
        #expect(configuredRemote)
        #expect(app.speechSettings.readinessBadge == .speechServer)
        #expect(app.speechSettings.activeVoice == "default")
        #expect(app.preferences.current.voice == "Easton") // Bundled voice preserved separately!

        // Verify temporary library.json was written inside temp workspace (never real user library).
        #expect(FileManager.default.fileExists(atPath: workspace.libraryURL.path))
        let persistedJSON = try String(contentsOf: workspace.libraryURL, encoding: .utf8)
        #expect(persistedJSON.contains("kitten_tts_2_mini_f32"))

        // Export current section to a real temporary WAV file through WAVExportFlowController.
        let wavURL = workspace.fileURL("exported-chapter.wav")
        let savePresenter = StubWAVSavePanelPresenter(
            result: .selected(wavURL, overwriteConfirmed: true)
        )
        let exportController = WAVExportFlowController(
            savePanelPresenter: savePresenter,
            revealInFinder: { _ in }
        )

        await exportController.beginExport(using: app, defaultDirectory: workspace.rootURL)
        #expect(!app.export.isExporting)
        #expect(exportController.presentedOutcome?.destinationURL == wavURL)
        #expect(exportController.presentedOutcome?.job?.speechTarget.backend == "http://127.0.0.1:18443")
        #expect(exportController.presentedOutcome?.job?.speed == 1.4)
        #expect(FileManager.default.fileExists(atPath: wavURL.path))

        // Decode the real exported WAV file using approved ReaderAudio WAVDecoder!
        let wavBytes = try Data(contentsOf: wavURL)
        let decoded = try WAVDecoder.decode(wavBytes)
        #expect(decoded.sampleRate == 24_000)
        #expect(decoded.frameCount > 0)

        // Verify the harness recorded speed 1.4 and the active remote speech target for export.
        let exportLogURL = workspace.fileURL("last_export_request.json")
        let exportLog = try String(contentsOf: exportLogURL, encoding: .utf8)
        #expect(exportLog.contains("\"speed\": 1.4"))
        #expect(exportLog.contains("\"backend\": \"http://127.0.0.1:18443\""))

        // Reset back to local default via SpeechSettingsSheet and verify Easton is restored.
        sheetFixture.layoutAndSettle()
        #expect(sheetFixture.pressAccessibilityElement(identifier: SpeechAccessibilityID.resetLocalButton))
        let resetLocal = await waitUntil {
            !app.speechSettings.isConfiguring && app.speechSettings.activeTarget.usesBundledModel
        }
        #expect(resetLocal)
        #expect(app.preferences.activeVoice == "Easton")

        await app.shutdown()
    }

    private func resolveLocalPythonExecutable() -> URL {
        let candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/bin/python3",
            "/usr/local/bin/python3",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    /// Fully local Python NDJSON worker harness executing purely in memory & temporary paths
    /// (zero network calls, zero downloads, zero access to the user's real library).
    private static let localWorkerHarnessScript = #"""
    import base64
    import io
    import json
    import os
    import sys
    import wave
    from pathlib import Path

    library_path = Path(os.environ["PHONON_LIBRARY_PATH"])
    workspace_dir = library_path.parent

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

    def save_library():
        library_path.write_text(json.dumps({"preferences": prefs}, indent=2), encoding="utf-8")

    def make_wav_bytes(samples=480):
        buf = io.BytesIO()
        with wave.open(buf, "wb") as w:
            w.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
            w.writeframes(b"\x01\x00" * samples)
        return buf.getvalue()

    def emit(obj):
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

    save_library()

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
                entry = {
                    "file_path": path,
                    "title": "Integration Book",
                    "author": "Ada Lovelace",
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
                        "title": "Integration Book",
                        "author": "Ada Lovelace",
                        "publisher": "Local Harness",
                        "format": "epub",
                        "language": "en",
                        "cover": "",
                        "sections": [
                            {
                                "index": 0,
                                "title": "Chapter 1",
                                "page_number": None,
                                "paragraphs": [{"kind": "paragraph", "heading_level": 0, "chunk_indices": [0, 1], "text": ""}],
                                "chunks": [
                                    {"text": "First integration sentence.", "is_ocr": False},
                                    {"text": "Second integration sentence.", "is_ocr": False},
                                ],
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
                emit({
                    "id": req_id,
                    "result": {
                        "models": [
                            {"id": "pocket_tts_english_q8_0", "name": "PocketTTS English Q8_0 GGUF", "installed": "pocket_tts_english_q8_0" in installed_models},
                            {"id": "kitten_tts_2_mini_f32", "name": "KittenTTS 2 Mini F32 GGUF", "installed": "kitten_tts_2_mini_f32" in installed_models},
                        ]
                    },
                })
            elif op == "configure_speech":
                backend = args.get("backend", "")
                repo = args.get("repo", "")
                if backend:
                    emit({"id": req_id, "model_progress": {"phase": "downloading", "percent": 50}})
                    emit({"id": req_id, "model_progress": {"phase": "loading", "percent": -1}})
                    selected_repo = repo or "gradium_phonon_31m_en_q8_0"
                    installed_models.add(selected_repo)
                    configured = {
                        "speech_backend": backend,
                        "speech_model": {
                            "repo": selected_repo,
                            "engine": "audio.cpp",
                            "device": "cuda",
                            "revision": "1.0",
                            "languages": [],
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
                prefs.update(configured)
                save_library()
                emit({"id": req_id, "result": {"preferences": configured, "weights_ready": True}})
            elif op == "synthesize":
                wav_b64 = base64.b64encode(make_wav_bytes()).decode("ascii")
                emit({"id": req_id, "result": {"wav": wav_b64}})
            elif op == "export":
                target = Path(args["path"])
                texts = args["texts"]
                (workspace_dir / "last_export_request.json").write_text(json.dumps(args), encoding="utf-8")
                target.parent.mkdir(parents=True, exist_ok=True)
                with wave.open(str(target), "wb") as out:
                    out.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
                    for i, _ in enumerate(texts):
                        out.writeframes(b"\x02\x00" * 240)
                        emit({"id": req_id, "progress": [i + 1, len(texts)]})
                emit({"id": req_id, "result": {"path": str(target)}})
            else:
                emit({"id": req_id, "error": f"Unsupported test op: {op}"})
        except Exception as exc:
            emit({"id": req_id, "error": str(exc)})
    """#
}
