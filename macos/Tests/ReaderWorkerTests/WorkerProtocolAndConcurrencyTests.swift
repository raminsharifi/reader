import Darwin
import Foundation
import os
import ReaderCore
@testable import ReaderWorker
import Testing

@Suite("Worker Protocol, Concurrency, Progress, Failure & Lifecycle")
struct WorkerProtocolAndConcurrencyTests {
    @Test("Handles fragmented pipe chunks and multi-megabyte request/response payloads without deadlocking")
    func fragmentedAndLargePayloads() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "LargeFragments")
        defer { workspace.cleanup() }

        let script = """
        import base64, json, os, sys, time

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "chunk_selection":
                text = args["text"]
                # Emit a deliberately fragmented response across tiny writes including UTF-8
                reply = (json.dumps({"id": rid, "result": {"texts": [f"len:{len(text)}", "café — 日本語"]}}, ensure_ascii=False) + "\\n").encode("utf-8")
                step = 5
                for i in range(0, len(reply), step):
                    os.write(1, reply[i:i+step])
                    time.sleep(0.0005)
            elif op == "render":
                # Emit a >3 MB binary payload encoded as base64 (>4 MB NDJSON line)
                blob = bytes([0x89, 0x50, 0x4E, 0x47]) + (b"\\xAB" * (3 * 1024 * 1024))
                payload = (json.dumps({"id": rid, "result": {"image": base64.b64encode(blob).decode("ascii")}}) + "\\n").encode("utf-8")
                # Write in 7 KB chunks to exercise incremental linear NDJSON framing
                chunk = 7168
                for i in range(0, len(payload), chunk):
                    os.write(1, payload[i:i+chunk])
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        // 1. Send a >512 KB request (exceeds 64 KB macOS pipe buffer) and receive fragmented UTF-8 reply.
        let largeInput = String(repeating: "X", count: 524_288)
        let chunked = try await worker.chunkSelection(ChunkSelectionRequest(text: largeInput))
        #expect(chunked.texts == ["len:524288", "café — 日本語"])

        // 2. Receive a >4 MB fragmented NDJSON response.
        let rendered = try await worker.renderPage(RenderPageRequest(document: 1, section: 0, scale: 2.0))
        let expectedByteCount = 4 + (3 * 1024 * 1024)
        #expect(rendered.imageData.count == expectedByteCount)
        #expect(Array(rendered.imageData.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])

        await worker.stop()
    }

    @Test("Independent concurrent lanes interleave out-of-order without head-of-line blocking")
    func concurrentInterleavingAcrossLanes() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "Interleaving")
        defer { workspace.cleanup() }

        let script = """
        import base64, json, sys, threading, time
        from concurrent.futures import ThreadPoolExecutor

        lock = threading.Lock()
        def emit(obj):
            with lock:
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

        def handle(req):
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "chunk_selection":
                # Slow document-lane op
                delay = float(args["text"])
                time.sleep(delay)
                emit({"id": rid, "result": {"texts": [f"doc-{rid}"]}})
            elif op == "synthesize":
                # Fast speech-lane op must complete while document lane is sleeping
                text = args["text"]
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
                emit({"id": rid, "result": {"wav": wav}})
            elif op == "list_speech_models":
                emit({"id": rid, "result": {"models": [{"id": f"m-{rid}", "name": "Fast", "installed": True}]}})

        with ThreadPoolExecutor(max_workers=2) as docs, ThreadPoolExecutor(max_workers=4) as fast:
            for line in sys.stdin:
                req = json.loads(line)
                pool = docs if req["op"] == "chunk_selection" else fast
                pool.submit(handle, req)
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        let completionOrder = OSAllocatedUnfairLock<[String]>(initialState: [])

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Slow document-lane request (300 ms).
            group.addTask {
                let res = try await worker.chunkSelection(ChunkSelectionRequest(text: "0.30"))
                #expect(res.texts.first?.hasPrefix("doc-") == true)
                completionOrder.withLock { $0.append("slow-doc") }
            }

            // Give the slow request a moment to be dispatched first.
            try await Task.sleep(for: .milliseconds(25))

            // Fire 12 concurrent fast speech + model requests that must overtake the slow doc op.
            for index in 0..<8 {
                group.addTask {
                    let res = try await worker.synthesize(
                        SynthesizeSpeechRequest(text: "utt-\(index)", voice: "Easton")
                    )
                    #expect(res.isValidRIFFWave)
                    let suffix = String(decoding: res.wavData.dropFirst(12), as: UTF8.self)
                    #expect(suffix == "utt-\(index)")
                    completionOrder.withLock { $0.append("speech-\(index)") }
                }
            }
            for index in 0..<4 {
                group.addTask {
                    let res = try await worker.listSpeechModels(
                        ListSpeechModelsRequest(backend: "https://speech.example.test")
                    )
                    #expect(res.models.count == 1)
                    completionOrder.withLock { $0.append("models-\(index)") }
                }
            }

            try await group.waitForAll()
        }

        let order = completionOrder.withLock { $0 }
        #expect(order.count == 13)
        // Fast lane operations must finish before the 300ms slow doc op.
        let slowIndex = try #require(order.firstIndex(of: "slow-doc"))
        #expect(slowIndex >= 8)

        await worker.stop()
    }

    @Test("Delivers export progress and model_progress in strict order off the main thread")
    func progressAndModelProgressOffMain() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "Progress")
        defer { workspace.cleanup() }

        let script = """
        import json, sys, time

        def emit(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "export":
                total = len(args["texts"])
                for idx in range(total):
                    time.sleep(0.01)
                    emit({"id": rid, "progress": [idx + 1, total]})
                emit({"id": rid, "result": {"path": args["path"]}})
            elif op == "configure_speech":
                for phase, pct in [("downloading", 0), ("downloading", 55), ("downloading", 100), ("loading", -1)]:
                    time.sleep(0.01)
                    emit({"id": rid, "model_progress": {"phase": phase, "percent": pct}})
                emit({
                    "id": rid,
                    "result": {
                        "preferences": {
                            "speech_backend": "",
                            "speech_model": {},
                            "speech_model_voice": "default"
                        },
                        "weights_ready": True
                    }
                })
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        let exportEvents = OSAllocatedUnfairLock<[(ExportProgress, Bool)]>(initialState: [])
        let exportPath = workspace.fileURL("chapter.wav").path
        let exportResult = try await worker.exportAudio(
            ExportAudioRequest(path: exportPath, texts: ["One.", "Two.", "Three."], voice: "Easton"),
            onProgress: { progress in
                exportEvents.withLock { $0.append((progress, Thread.isMainThread)) }
            }
        )
        #expect(exportResult.path == exportPath)
        let recordedExport = exportEvents.withLock { $0 }
        #expect(recordedExport.map(\.0) == [
            ExportProgress(completed: 1, total: 3),
            ExportProgress(completed: 2, total: 3),
            ExportProgress(completed: 3, total: 3),
        ])
        #expect(recordedExport.allSatisfy { !$0.1 })

        let modelEvents = OSAllocatedUnfairLock<[(ModelConfigurationProgress, Bool)]>(initialState: [])
        let configResult = try await worker.configureSpeech(
            .localDefault,
            onProgress: { progress in
                modelEvents.withLock { $0.append((progress, Thread.isMainThread)) }
            }
        )
        #expect(configResult.weightsReady == true)
        let recordedModel = modelEvents.withLock { $0 }
        #expect(recordedModel.map(\.0) == [
            ModelConfigurationProgress(phase: .downloading, percent: 0),
            ModelConfigurationProgress(phase: .downloading, percent: 55),
            ModelConfigurationProgress(phase: .downloading, percent: 100),
            ModelConfigurationProgress(phase: .loading, percent: nil),
        ])
        #expect(recordedModel.last?.0.isIndeterminate == true)
        #expect(recordedModel.allSatisfy { !$0.1 })

        await worker.stop()
    }

    @Test("Drains heavy stderr without deadlocking and bounds retained stderr tail")
    func heavyStderrDrainWithoutDeadlock() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "StderrDrain")
        defer { workspace.cleanup() }

        let script = """
        import json, sys

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            # Write >300 KB to stderr (far exceeding 64 KB macOS pipe buffer)
            for i in range(400):
                sys.stderr.write(f"stderr-line-{i:04d}-" + ("z" * 760) + "\\n")
            sys.stderr.flush()
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": ["ok"]}}) + "\\n")
            sys.stdout.flush()
        """

        let stderrByteCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            maxRetainedStderrBytes: 4_096
        )
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrByteCount.withLock { $0 += chunk.utf8.count }
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()
        let result = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(result.texts == ["ok"])

        // stdout and stderr are independent pipes; wait deterministically for the final stderr line.
        try await stderrSignal.waitFor("stderr-line-0399", timeout: .seconds(3))

        let tail = await worker.recentStderr
        #expect(tail.utf8.count <= 4_096)
        #expect(tail.contains("stderr-line-0399"))
        #expect(stderrByteCount.withLock { $0 } >= 300_000)

        await worker.stop()
    }

    @Test("Task cancellation resolves exactly once without breaking concurrent requests or emitting late progress")
    func cancellationIsolationAndExactlyOnce() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "Cancellation")
        defer { workspace.cleanup() }

        let script = """
        import json, sys, threading

        lock = threading.Lock()
        release_export = threading.Event()
        late_emitted = threading.Event()

        def emit(obj):
            with lock:
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def gated_export(rid, path):
            ack("EXPORT_STARTED")
            release_export.wait(timeout=5.0)
            emit({"id": rid, "progress": [1, 2]})
            emit({"id": rid, "result": {"path": path}})
            late_emitted.set()

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "export":
                threading.Thread(target=gated_export, args=(rid, args["path"]), daemon=True).start()
            elif op == "chunk_selection":
                if args.get("text") == "release-late-export":
                    release_export.set()
                    late_emitted.wait(timeout=5.0)
                emit({"id": rid, "result": {"texts": ["still-alive"]}})
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        let lateProgressFired = OSAllocatedUnfairLock<Bool>(initialState: false)
        let cancelledTask = Task {
            try await worker.exportAudio(
                ExportAudioRequest(path: workspace.fileURL("cancel.wav").path, texts: ["A", "B"], voice: "Easton"),
                onProgress: { _ in
                    lateProgressFired.withLock { $0 = true }
                }
            )
        }

        // Wait deterministically for Python to acknowledge receipt before cancelling.
        try await stderrSignal.waitFor("EXPORT_STARTED", timeout: .seconds(3))
        cancelledTask.cancel()

        try await withDeadline(.seconds(3), label: "cancelled exportAudio resolution") {
            do {
                _ = try await cancelledTask.value
                Issue.record("Expected cancelled task to throw ReaderError.cancelled.")
            } catch let error as ReaderError {
                #expect(error == .cancelled)
            }
        }

        // Release late progress + result in Python and barrier behind stdout FIFO order.
        let healthy = try await withDeadline(.seconds(3), label: "release-late-export barrier") {
            try await worker.chunkSelection(ChunkSelectionRequest(text: "release-late-export"))
        }
        #expect(healthy.texts == ["still-alive"])
        #expect(lateProgressFired.withLock { $0 } == false)

        await worker.stop()
    }

    @Test("Maps worker errors, exact OCR unavailable wording, invalid base64, and malformed/mismatched frames without hanging or poisoning session")
    func errorMappingAndPerRequestMalformedIsolation() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "ErrorMapping")
        defer { workspace.cleanup() }

        let script = """
        import json, sys

        def emit(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "synthesize":
                if args["text"] == "bad-b64":
                    emit({"id": rid, "result": {"wav": "!!!not-base64!!!"}})
                else:
                    emit({"id": rid, "error": "GPU OOM during synthesis"})
            elif op == "configure_speech":
                emit({"id": rid, "error": "Model repo unreachable"})
            elif op == "export":
                if args["texts"] == ["ambiguous-frame"]:
                    emit({"id": rid, "progress": [1, 1], "result": {"path": args["path"]}})
                elif args["texts"] == ["wrong-progress"]:
                    emit({"id": rid, "model_progress": {"phase": "loading", "percent": -1}})
                else:
                    emit({"id": rid, "error": "Disk full"})
            elif op == "ocr":
                if args["section"] == 0:
                    emit({"id": rid, "error": "Local OCR is unavailable: neither macOS Vision (swift) nor tesseract was found on PATH."})
                elif args["section"] == 1:
                    emit({"id": rid, "error": "No offline OCR engine is available."})
                else:
                    emit({"id": rid, "error": "Vision request failed"})
            elif op == "search":
                emit({"id": rid, "result": {"hits": "wrong-type"}})
            elif op == "chunk_selection":
                if args["text"] == "mismatched-progress":
                    emit({"id": rid, "progress": [1, 2]})
                else:
                    emit({"id": rid, "result": {"texts": ["recovered"]}})
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        await #expect(throws: ReaderError.speechSynthesisFailed(message: "GPU OOM during synthesis")) {
            _ = try await worker.synthesize(SynthesizeSpeechRequest(text: "hello", voice: "Easton"))
        }
        await #expect(throws: ReaderError.invalidBase64Data(field: "wav")) {
            _ = try await worker.synthesize(SynthesizeSpeechRequest(text: "bad-b64", voice: "Easton"))
        }
        await #expect(throws: ReaderError.modelConfigurationFailed(message: "Model repo unreachable")) {
            _ = try await worker.configureSpeech(.localDefault, onProgress: { _ in })
        }
        await #expect(throws: ReaderError.exportFailed(message: "Disk full")) {
            _ = try await worker.exportAudio(
                ExportAudioRequest(path: workspace.fileURL("a.wav").path, texts: ["Hi"], voice: "Easton"),
                onProgress: { _ in }
            )
        }
        // Exact backend/app/firecrawl_ocr.py:572 wording propagated by pdf_parser.py:862.
        await #expect(throws: ReaderError.ocrUnavailable) {
            _ = try await worker.runOCR(OCRSectionRequest(document: 1, section: 0))
        }
        await #expect(throws: ReaderError.ocrUnavailable) {
            _ = try await worker.runOCR(OCRSectionRequest(document: 1, section: 1))
        }
        await #expect(throws: ReaderError.ocrFailed(message: "Vision request failed")) {
            _ = try await worker.runOCR(OCRSectionRequest(document: 1, section: 2))
        }

        // Mismatched progress and ambiguous progress+terminal frames must fail immediately without hanging.
        try await withDeadline(.seconds(2), label: "mismatched progress rejection") {
            do {
                _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "mismatched-progress"))
                Issue.record("Expected malformedPayload for mismatched progress frame.")
            } catch let error as ReaderError {
                guard case .malformedPayload = error else {
                    Issue.record("Expected malformedPayload, got \(error)")
                    return
                }
            }
        }
        try await withDeadline(.seconds(2), label: "ambiguous progress+result rejection") {
            do {
                _ = try await worker.exportAudio(
                    ExportAudioRequest(path: workspace.fileURL("ambig.wav").path, texts: ["ambiguous-frame"], voice: "Easton"),
                    onProgress: { _ in }
                )
                Issue.record("Expected malformedPayload for ambiguous progress+result frame.")
            } catch let error as ReaderError {
                guard case .malformedPayload = error else {
                    Issue.record("Expected malformedPayload, got \(error)")
                    return
                }
            }
        }
        try await withDeadline(.seconds(2), label: "mismatched model_progress on export rejection") {
            do {
                _ = try await worker.exportAudio(
                    ExportAudioRequest(path: workspace.fileURL("wrong.wav").path, texts: ["wrong-progress"], voice: "Easton"),
                    onProgress: { _ in }
                )
                Issue.record("Expected malformedPayload for model_progress on export.")
            } catch let error as ReaderError {
                guard case .malformedPayload = error else {
                    Issue.record("Expected malformedPayload, got \(error)")
                    return
                }
            }
        }

        do {
            _ = try await worker.searchDocument(SearchDocumentRequest(document: 1, query: "x"))
            Issue.record("Expected malformedPayload error.")
        } catch let error as ReaderError {
            guard case .malformedPayload = error else {
                Issue.record("Expected malformedPayload, got \(error)")
                return
            }
        }

        // Session must still be completely healthy after per-request errors!
        let recovered = try await worker.chunkSelection(ChunkSelectionRequest(text: "ok"))
        #expect(recovered.texts == ["recovered"])

        await worker.stop()
    }

    @Test("Handles mid-flight crash, EOF diagnostic capture, and clean restart isolation")
    func crashEOFRestartIsolation() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "CrashRestart")
        defer { workspace.cleanup() }

        let markerFile = workspace.fileURL("generation.count")
        let script = """
        import json, os, sys
        from pathlib import Path

        marker = Path(\(String(reflecting: markerFile.path)))
        gen = int(marker.read_text()) + 1 if marker.exists() else 1
        marker.write_text(str(gen))

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            text = req.get("args", {}).get("text", "")
            if text == "crash-mid-line":
                sys.stderr.write("fatal: simulated crash in generation " + str(gen) + "\\n")
                sys.stderr.flush()
                os.write(1, f'{{"id": {rid}, "res'.encode("utf-8"))
                os._exit(42)
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": [f"gen-{gen}-id-{rid}"]}}) + "\\n")
            sys.stdout.flush()
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()
        let first = try await worker.chunkSelection(ChunkSelectionRequest(text: "hello"))
        #expect(first.texts == ["gen-1-id-1"])

        // Trigger mid-line crash with exit code 42.
        do {
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "crash-mid-line"))
            Issue.record("Expected workerTerminated after mid-line crash.")
        } catch let error as ReaderError {
            guard case let .workerTerminated(detail) = error else {
                Issue.record("Expected workerTerminated, got \(error)")
                return
            }
            #expect(detail.contains("42") || detail.contains("exited"))
            #expect(detail.contains("simulated crash in generation 1"))
        }

        #expect(await worker.isRunning == false)

        // Calls while in failed state immediately surface workerTerminated.
        do {
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "while-failed"))
            Issue.record("Expected workerTerminated while worker is in failed state.")
        } catch let error as ReaderError {
            guard case .workerTerminated = error else {
                Issue.record("Expected workerTerminated, got \(error)")
                return
            }
        }

        // Restart cleanly into generation 2 (monotonic IDs continue, stale generation events isolated).
        try await worker.start()
        #expect(await worker.isRunning)
        let second = try await worker.chunkSelection(ChunkSelectionRequest(text: "after-restart"))
        #expect(second.texts == ["gen-2-id-3"])

        await worker.stop()
    }

    @Test("Escalates bounded graceful shutdown to SIGKILL for unresponsive SIGTERM-ignoring process")
    func boundedShutdownEscalatesToForceKill() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "ForceKill")
        defer { workspace.cleanup() }

        let pidFile = workspace.fileURL("stubborn.pid")
        let script = """
        import json, os, signal, sys, time
        from pathlib import Path

        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        Path(\(String(reflecting: pidFile.path))).write_text(str(os.getpid()))

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            if req.get("args", {}).get("text") == "hang":
                sys.stderr.write("HANG_STARTED\\n")
                sys.stderr.flush()
                # Ignore stdin EOF and SIGTERM forever until SIGKILL arrives.
                while True:
                    time.sleep(1.0)
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": ["ready"]}}) + "\\n")
            sys.stdout.flush()
        # Even after stdin EOF, keep spinning to force SIGKILL escalation.
        while True:
            time.sleep(1.0)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            gracefulShutdownTimeout: .milliseconds(150),
            terminateEscalationTimeout: .milliseconds(150)
        )
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        try await worker.start()

        let ready = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(ready.texts == ["ready"])

        let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try #require(pid_t(pidText))
        #expect(Darwin.kill(childPID, 0) == 0)

        // Launch an in-flight hanging request, then call stop() and verify bounded shutdown + SIGKILL.
        let hangingTask = Task {
            try await worker.chunkSelection(ChunkSelectionRequest(text: "hang"))
        }
        try await stderrSignal.waitFor("HANG_STARTED", timeout: .seconds(3))

        let clock = ContinuousClock()
        let stopDuration = await clock.measure {
            await worker.stop()
        }

        // Must complete promptly via bounded escalation (150ms + 150ms + margin), never hang.
        #expect(stopDuration < .seconds(2))
        #expect(await worker.isRunning == false)

        // Child PID must actually be dead.
        #expect(Darwin.kill(childPID, 0) != 0)
        #expect(errno == ESRCH)

        // In-flight request failed cleanly with workerTerminated.
        do {
            _ = try await hangingTask.value
            Issue.record("Expected in-flight request to fail on stop().")
        } catch let error as ReaderError {
            guard case .workerTerminated = error else {
                Issue.record("Expected workerTerminated, got \(error)")
                return
            }
        }

        // Worker can cleanly restart after forced shutdown.
        try await worker.start()
        let restarted = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(restarted.texts == ["ready"])
        await worker.stop()
    }

    @Test("Concurrent stop/start, pre-cancelled task, and protocol violation recovery")
    func concurrentStopStartAndProtocolViolation() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "LifecycleStress")
        defer { workspace.cleanup() }

        let script = """
        import json, sys, time

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            text = req.get("args", {}).get("text", "")
            if text == "corrupt-frame":
                sys.stdout.write("not-valid-json-frame\\n")
                sys.stdout.flush()
                continue
            if text == "slow":
                time.sleep(0.15)
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": [f"ok-{rid}"]}}) + "\\n")
            sys.stdout.flush()
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        // 1. Pre-cancelled task fails immediately with ReaderError.cancelled.
        let preCancelled = Task {
            try await Task.sleep(for: .milliseconds(20))
            return try await worker.chunkSelection(ChunkSelectionRequest(text: "never-sent"))
        }
        preCancelled.cancel()
        do {
            _ = try await preCancelled.value
            Issue.record("Expected pre-cancelled task to fail.")
        } catch is CancellationError {
            // Task.sleep threw CancellationError before reaching worker; now test cancelled directly at entry.
        }
        let directCancelled: Task<ChunkSelectionResult, any Error> = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await worker.chunkSelection(ChunkSelectionRequest(text: "never-sent"))
        }
        await #expect(throws: ReaderError.cancelled) {
            _ = try await directCancelled.value
        }

        // 2. Concurrent stop() and start() while a slow request is in flight never spins or deadlocks.
        for _ in 0..<3 {
            let inFlight = Task {
                try await worker.chunkSelection(ChunkSelectionRequest(text: "slow"))
            }
            try await Task.sleep(for: .milliseconds(15))
            async let stopOp: Void = worker.stop()
            async let startOp: Void = {
                try await Task.sleep(for: .milliseconds(5))
                try await worker.start()
            }()
            _ = await stopOp
            try await startOp
            _ = try? await inFlight.value

            let probe = try await worker.chunkSelection(ChunkSelectionRequest(text: "fast"))
            #expect(probe.texts.first?.hasPrefix("ok-") == true)
        }

        // 3. Unparseable non-JSON protocol line fails pending request with malformedPayload and allows clean restart.
        do {
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "corrupt-frame"))
            Issue.record("Expected malformedPayload on invalid NDJSON frame.")
        } catch let error as ReaderError {
            guard case .malformedPayload = error else {
                Issue.record("Expected malformedPayload, got \(error)")
                return
            }
        }

        try await worker.start()
        let afterRecovery = try await worker.chunkSelection(ChunkSelectionRequest(text: "fast"))
        #expect(afterRecovery.texts.first?.hasPrefix("ok-") == true)
        await worker.stop()
    }

    @Test("Invoking worker from MainActor still executes decoding and progress callbacks off the main thread")
    @MainActor
    func mainActorCallerReceivesOffMainProgress() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "MainActorOffload")
        defer { workspace.cleanup() }

        let script = """
        import json, sys

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            if req["op"] == "export":
                sys.stdout.write(json.dumps({"id": rid, "progress": [1, 1]}) + "\\n")
                sys.stdout.write(json.dumps({"id": rid, "result": {"path": req["args"]["path"]}}) + "\\n")
                sys.stdout.flush()
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        try await worker.start()

        MainActor.assertIsolated()
        let progressWasMain = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let path = workspace.fileURL("main-actor.wav").path
        let result = try await worker.exportAudio(
            ExportAudioRequest(path: path, texts: ["Hello from MainActor."], voice: "Easton"),
            onProgress: { _ in
                progressWasMain.withLock { $0.append(Thread.isMainThread) }
            }
        )
        MainActor.assertIsolated()
        #expect(result.path == path)
        #expect(progressWasMain.withLock { $0 } == [false])

        await worker.stop()
    }

    @Test("Zero-duration shutdown escalation windows kill a stubborn child without losing timeout registration")
    func zeroDurationEscalationKillsStubbornChild() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "ZeroEscalation")
        defer { workspace.cleanup() }

        let pidFile = workspace.fileURL("stubborn-zero.pid")
        let script = """
        import json, os, signal, sys, time
        from pathlib import Path

        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        Path(\(String(reflecting: pidFile.path))).write_text(str(os.getpid()))

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            if req.get("args", {}).get("text") == "hang":
                sys.stderr.write("ZERO_HANG_STARTED\\n")
                sys.stderr.flush()
                while True:
                    time.sleep(1.0)
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": ["ready"]}}) + "\\n")
            sys.stdout.flush()
        while True:
            time.sleep(1.0)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            gracefulShutdownTimeout: .zero,
            terminateEscalationTimeout: .zero
        )
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()
        let ready = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(ready.texts == ["ready"])

        let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try #require(pid_t(pidText))
        #expect(Darwin.kill(childPID, 0) == 0)

        let hangingTask = Task {
            try await worker.chunkSelection(ChunkSelectionRequest(text: "hang"))
        }
        try await stderrSignal.waitFor("ZERO_HANG_STARTED", timeout: .seconds(3))

        // With zero-duration escalation windows, stop() must immediately escalate to SIGKILL and never hang.
        try await withDeadline(.seconds(3), label: "zero-duration stop()") {
            await worker.stop()
        }

        #expect(await worker.isRunning == false)
        #expect(Darwin.kill(childPID, 0) != 0)
        #expect(errno == ESRCH)

        try await withDeadline(.seconds(2), label: "hanging request failure after zero-duration stop") {
            do {
                _ = try await hangingTask.value
                Issue.record("Expected hanging task to fail with workerTerminated.")
            } catch let error as ReaderError {
                guard case .workerTerminated = error else {
                    Issue.record("Expected workerTerminated, got \(error)")
                    return
                }
            }
        }

        try await worker.start()
        let restarted = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(restarted.texts == ["ready"])
        await worker.stop()
    }

    @Test("Stalled progress callback does not block other lanes, shutdown, or restart while normal requests preserve progress-before-result")
    func stalledProgressCallbackDoesNotBlockLanesShutdownOrRestart() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "StalledProgress")
        defer { workspace.cleanup() }

        let script = """
        import base64, json, sys, threading
        from concurrent.futures import ThreadPoolExecutor

        lock = threading.Lock()
        def emit(obj):
            with lock:
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def handle(req):
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "export":
                texts = args["texts"]
                if texts == ["stall-me"]:
                    emit({"id": rid, "progress": [1, 2]})
                    emit({"id": rid, "progress": [2, 2]})
                    emit({"id": rid, "result": {"path": args["path"]}})
                    ack("STALLED_EXPORT_RESULT_SENT")
                else:
                    total = len(texts)
                    for idx in range(total):
                        emit({"id": rid, "progress": [idx + 1, total]})
                    emit({"id": rid, "result": {"path": args["path"]}})
            elif op == "chunk_selection":
                emit({"id": rid, "result": {"texts": ["doc:" + args["text"]]}})
            elif op == "synthesize":
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + args["text"].encode("utf-8")).decode("ascii")
                emit({"id": rid, "result": {"wav": wav}})
            elif op == "list_speech_models":
                emit({"id": rid, "result": {"models": [{"id": "m1", "name": "Fast", "installed": True}]}})

        with ThreadPoolExecutor(max_workers=4) as pool:
            for line in sys.stdin:
                pool.submit(handle, json.loads(line))
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        // 1. Verify normal progress-before-result ordering even when progress callbacks take non-trivial time.
        let orderedEvents = OSAllocatedUnfairLock<[ExportProgress]>(initialState: [])
        let normalResult = try await withDeadline(.seconds(3), label: "normal export progress ordering") {
            try await worker.exportAudio(
                ExportAudioRequest(
                    path: workspace.fileURL("normal.wav").path,
                    texts: ["One", "Two", "Three"],
                    voice: "Easton"
                ),
                onProgress: { progress in
                    Thread.sleep(forTimeInterval: 0.015)
                    orderedEvents.withLock { $0.append(progress) }
                }
            )
        }
        #expect(normalResult.path == workspace.fileURL("normal.wav").path)
        #expect(orderedEvents.withLock { $0 } == [
            ExportProgress(completed: 1, total: 3),
            ExportProgress(completed: 2, total: 3),
            ExportProgress(completed: 3, total: 3),
        ])

        // 2. Start an export whose first progress callback stalls indefinitely on a semaphore.
        let unblockStalledCallback = DispatchSemaphore(value: 0)
        defer { unblockStalledCallback.signal() }
        let callbackEntered = AsyncLatch()
        let callbackInvocations = OSAllocatedUnfairLock<Int>(initialState: 0)

        let stalledExportTask = Task {
            try await worker.exportAudio(
                ExportAudioRequest(
                    path: workspace.fileURL("stalled.wav").path,
                    texts: ["stall-me"],
                    voice: "Easton"
                ),
                onProgress: { _ in
                    let count = callbackInvocations.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 {
                        callbackEntered.signal()
                        unblockStalledCallback.wait()
                    }
                }
            )
        }

        // Wait until the stalled callback is actively blocked AND Python has already sent its terminal result.
        try await callbackEntered.wait(timeout: .seconds(3), label: "stalled callback entry")
        try await stderrSignal.waitFor("STALLED_EXPORT_RESULT_SENT", timeout: .seconds(3))

        // 3. While that callback is stalled, all other lanes AND another export must proceed unblocked!
        try await withDeadline(.seconds(3), label: "other lanes while callback stalled") {
            let doc = try await worker.chunkSelection(ChunkSelectionRequest(text: "unblocked"))
            #expect(doc.texts == ["doc:unblocked"])

            let synth = try await worker.synthesize(SynthesizeSpeechRequest(text: "live", voice: "Easton"))
            #expect(synth.isValidRIFFWave)

            let models = try await worker.listSpeechModels(ListSpeechModelsRequest(backend: "https://speech.example.test"))
            #expect(models.models.count == 1)

            let secondExportProgress = OSAllocatedUnfairLock<[ExportProgress]>(initialState: [])
            let secondExport = try await worker.exportAudio(
                ExportAudioRequest(
                    path: workspace.fileURL("second.wav").path,
                    texts: ["Alpha", "Beta"],
                    voice: "Easton"
                ),
                onProgress: { progress in
                    secondExportProgress.withLock { $0.append(progress) }
                }
            )
            #expect(secondExport.path == workspace.fileURL("second.wav").path)
            #expect(secondExportProgress.withLock { $0 } == [
                ExportProgress(completed: 1, total: 2),
                ExportProgress(completed: 2, total: 2),
            ])
        }

        // 4. Shutdown & restart MUST remain bounded even though the old callback is STILL stalled!
        try await withDeadline(.seconds(3), label: "bounded stop() with stalled progress callback") {
            await worker.stop()
        }
        #expect(await worker.isRunning == false)

        // The stalled export caller must have been immediately failed by stop(), not left hanging.
        try await withDeadline(.seconds(2), label: "stalled export task failure on stop") {
            do {
                _ = try await stalledExportTask.value
                Issue.record("Expected stalled export to fail on stop().")
            } catch let error as ReaderError {
                guard case .workerTerminated = error else {
                    Issue.record("Expected workerTerminated, got \(error)")
                    return
                }
            }
        }

        // Restart cleanly while the orphaned callback is still blocked, and run fresh traffic.
        try await withDeadline(.seconds(3), label: "restart with old callback still stalled") {
            try await worker.start()
            let freshDoc = try await worker.chunkSelection(ChunkSelectionRequest(text: "restarted"))
            #expect(freshDoc.texts == ["doc:restarted"])
            let freshProgress = OSAllocatedUnfairLock<[ExportProgress]>(initialState: [])
            let freshExport = try await worker.exportAudio(
                ExportAudioRequest(
                    path: workspace.fileURL("restarted.wav").path,
                    texts: ["Fresh"],
                    voice: "Easton"
                ),
                onProgress: { progress in
                    freshProgress.withLock { $0.append(progress) }
                }
            )
            #expect(freshExport.path == workspace.fileURL("restarted.wav").path)
            #expect(freshProgress.withLock { $0 } == [ExportProgress(completed: 1, total: 1)])
        }

        // Unblock the old orphaned callback and verify the queued 2nd progress event was skipped after stop().
        unblockStalledCallback.signal()
        try await withDeadline(.seconds(3), label: "final stop()") {
            await worker.stop()
        }
        #expect(callbackInvocations.withLock { $0 } == 1)
    }

    @Test("Enforces hard transport-level cap of 2 submitted syntheses across repeated stop/cancel/play cycles and resets cleanly on failure/restart")
    func synthesisTransportCapEnforcedAcrossCancelStopPlayCycles() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "SynthCap")
        defer { workspace.cleanup() }

        // Delayed Python harness modeled after backend/desktop_reader/worker.py:273
        // (single-worker speech lane + independent document/model lanes) counting EVERY
        // submitted synthesis on stdin until its terminal reply is emitted.
        let script = """
        import base64, json, os, sys, threading
        from concurrent.futures import ThreadPoolExecutor

        output_lock = threading.Lock()
        stats_lock = threading.Lock()
        release_cond = threading.Condition(stats_lock)

        outstanding = 0
        max_outstanding = 0
        submitted = []
        release_budget = 0
        release_all = False

        def emit(obj):
            with output_lock:
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def execute_speech(req):
            global outstanding
            rid = req["id"]
            text = req["args"]["text"]
            with release_cond:
                while not release_all and release_budget <= 0:
                    release_cond.wait(timeout=5.0)
                if not release_all and release_budget > 0:
                    globals()["release_budget"] -= 1
            wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
            with stats_lock:
                outstanding -= 1
            emit({"id": rid, "result": {"wav": wav}})
            ack("SYNTH_DONE:" + text)

        def execute_other(req):
            global release_budget, release_all
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "chunk_selection":
                cmd = args["text"]
                if cmd == "stats":
                    with stats_lock:
                        snapshot = [
                            f"outstanding={outstanding}",
                            f"max={max_outstanding}",
                            "submitted=" + ",".join(submitted),
                        ]
                    emit({"id": rid, "result": {"texts": snapshot}})
                elif cmd == "release-one":
                    with release_cond:
                        release_budget += 1
                        release_cond.notify(1)
                    emit({"id": rid, "result": {"texts": ["released-one"]}})
                elif cmd == "release-all":
                    with release_cond:
                        release_all = True
                        release_cond.notify_all()
                    emit({"id": rid, "result": {"texts": ["released-all"]}})
                elif cmd == "crash":
                    os._exit(77)
                else:
                    emit({"id": rid, "result": {"texts": ["echo:" + cmd]}})
            elif op == "list_speech_models":
                emit({"id": rid, "result": {"models": [{"id": "m1", "name": "Fast", "installed": True}]}})

        with (
            ThreadPoolExecutor(max_workers=1) as documents,
            ThreadPoolExecutor(max_workers=1) as speech,
            ThreadPoolExecutor(max_workers=1) as model_setup,
        ):
            for line in sys.stdin:
                req = json.loads(line)
                op = req["op"]
                if op == "synthesize":
                    text = req["args"]["text"]
                    with stats_lock:
                        outstanding += 1
                        if outstanding > max_outstanding:
                            max_outstanding = outstanding
                        submitted.append(text)
                    ack("SYNTH_RECEIVED:" + text)
                    speech.submit(execute_speech, req)
                elif op == "list_speech_models":
                    model_setup.submit(execute_other, req)
                else:
                    documents.submit(execute_other, req)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        // 1. Submit 2 delayed syntheses sequentially via acknowledgement to saturate the hard transport cap of 2.
        let s1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s1", voice: "Easton")) }
        try await stderrSignal.waitFor("SYNTH_RECEIVED:s1", timeout: .seconds(3))
        let s2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s2", voice: "Easton")) }
        try await stderrSignal.waitFor("SYNTH_RECEIVED:s2", timeout: .seconds(3))

        // 2. Enqueue s3 and s4 while cap is saturated; neither may be written to Python stdin yet.
        let s3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s3", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "queued s3 waiter registration") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }
        let s4 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s4", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "queued s4 waiter registration") {
            while await worker.queuedSynthesisWaiterCount < 2 {
                await Task.yield()
            }
        }

        // Verify other lanes remain completely unblocked while synthesis cap is saturated.
        let initialStats = try await withDeadline(.seconds(2), label: "stats while cap saturated") {
            try await worker.chunkSelection(ChunkSelectionRequest(text: "stats"))
        }
        #expect(initialStats.texts.contains("outstanding=2"))
        #expect(initialStats.texts.contains("max=2"))
        let models = try await withDeadline(.seconds(2), label: "listSpeechModels while cap saturated") {
            try await worker.listSpeechModels(ListSpeechModelsRequest(backend: "https://speech.example.test"))
        }
        #expect(models.models.count == 1)

        // 3. Cancel active s1 and s2 (stop/cancel cycle): callers must cancel promptly even though
        // Python continues synthesizing s1 and s2, and transport slots MUST stay occupied.
        s1.cancel()
        s2.cancel()
        for (label, task) in [("s1", s1), ("s2", s2)] {
            try await withDeadline(.seconds(2), label: "prompt cancellation of \(label)") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(label) to throw ReaderError.cancelled.")
                } catch let error as ReaderError {
                    #expect(error == .cancelled)
                }
            }
        }

        // Cancel queued s3: must resolve immediately and NEVER be submitted to Python.
        s3.cancel()
        try await withDeadline(.seconds(2), label: "prompt cancellation of queued s3") {
            do {
                _ = try await s3.value
                Issue.record("Expected queued s3 to throw ReaderError.cancelled.")
            } catch let error as ReaderError {
                #expect(error == .cancelled)
            }
        }

        // 4. Repeated rapid cancel/play cycles while s1 and s2 are still running in Python.
        for cycle in 0..<6 {
            let text = "cancelled-cycle-\(cycle)"
            let task = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: text, voice: "Easton")) }
            try await withDeadline(.seconds(2), label: "queue registration for \(text)") {
                while await worker.queuedSynthesisWaiterCount < 2 {
                    await Task.yield()
                }
            }
            task.cancel()
            try await withDeadline(.seconds(2), label: "cancellation of \(text)") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(text) to throw ReaderError.cancelled.")
                } catch let error as ReaderError {
                    #expect(error == .cancelled)
                }
            }
        }

        // Add one final live play request behind s4.
        let finalPlay = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "final-play", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "final-play queued") {
            while await worker.queuedSynthesisWaiterCount < 2 {
                await Task.yield()
            }
        }

        // Confirm Python still never saw >2 outstanding submissions or any cancelled queued request.
        let midStats = try await worker.chunkSelection(ChunkSelectionRequest(text: "stats"))
        #expect(midStats.texts.contains("outstanding=2"))
        #expect(midStats.texts.contains("max=2"))

        // 5. Release 1 orphaned synthesis in Python -> frees exactly 1 slot -> s4 submits (never s3 or cancelled cycles!).
        _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "release-one"))
        try await stderrSignal.waitFor("SYNTH_RECEIVED:s4", timeout: .seconds(3))

        let afterOneStats = try await worker.chunkSelection(ChunkSelectionRequest(text: "stats"))
        #expect(afterOneStats.texts.contains("max=2"))

        // 6. Release remaining syntheses -> s2 finishes -> final-play submits -> s4 and final-play both complete cleanly.
        _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "release-all"))
        let s4Result = try await withDeadline(.seconds(3), label: "s4 completion") { try await s4.value }
        let finalResult = try await withDeadline(.seconds(3), label: "final-play completion") { try await finalPlay.value }
        #expect(s4Result.isValidRIFFWave)
        #expect(String(decoding: s4Result.wavData.dropFirst(12), as: UTF8.self) == "s4")
        #expect(finalResult.isValidRIFFWave)
        #expect(String(decoding: finalResult.wavData.dropFirst(12), as: UTF8.self) == "final-play")

        let endStats = try await worker.chunkSelection(ChunkSelectionRequest(text: "stats"))
        #expect(endStats.texts.contains("outstanding=0"))
        #expect(endStats.texts.contains("max=2"))
        let submittedLine = try #require(endStats.texts.first(where: { $0.hasPrefix("submitted=") }))
        let submittedItems = submittedLine.replacingOccurrences(of: "submitted=", with: "").split(separator: ",").map(String.init)
        #expect(submittedItems == ["s1", "s2", "s4", "final-play"])
        #expect(await worker.outstandingSynthesisCount == 0)

        // 7. Verify reliable reset across crash + restart (both active and queued waiters fail with workerTerminated).
        try await worker.restart()
        let crashSignal = StderrSignal()
        let crashWorker = ReaderWorker(configuration: config) { chunk in
            crashSignal.append(chunk)
        }
        defer { Task { await crashWorker.stop() } }
        try await crashWorker.start()

        let c1 = Task { try await crashWorker.synthesize(SynthesizeSpeechRequest(text: "c1", voice: "Easton")) }
        try await crashSignal.waitFor("SYNTH_RECEIVED:c1", timeout: .seconds(3))
        let c2 = Task { try await crashWorker.synthesize(SynthesizeSpeechRequest(text: "c2", voice: "Easton")) }
        try await crashSignal.waitFor("SYNTH_RECEIVED:c2", timeout: .seconds(3))
        let c3 = Task { try await crashWorker.synthesize(SynthesizeSpeechRequest(text: "c3", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "c3 queued before crash") {
            while await crashWorker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }

        // Trigger subprocess crash while 2 syntheses are in flight and 1 is queued.
        _ = try? await crashWorker.chunkSelection(ChunkSelectionRequest(text: "crash"))
        for (label, task) in [("c1", c1), ("c2", c2), ("c3", c3)] {
            try await withDeadline(.seconds(3), label: "\(label) failure after crash") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(label) to fail with workerTerminated on crash.")
                } catch let error as ReaderError {
                    guard case .workerTerminated = error else {
                        Issue.record("Expected workerTerminated for \(label), got \(error)")
                        return
                    }
                }
            }
        }

        // Restart cleanly: transport cap resets to 0/2 and accepts fresh syntheses.
        try await crashWorker.start()
        #expect(await crashWorker.outstandingSynthesisCount == 0)
        _ = try await crashWorker.chunkSelection(ChunkSelectionRequest(text: "release-all"))
        let recoveredSynth = try await withDeadline(.seconds(3), label: "post-crash synthesis") {
            try await crashWorker.synthesize(SynthesizeSpeechRequest(text: "after-crash", voice: "Easton"))
        }
        #expect(recoveredSynth.isValidRIFFWave)
        #expect(String(decoding: recoveredSynth.wavData.dropFirst(12), as: UTF8.self) == "after-crash")

        await crashWorker.stop()
        await worker.stop()
    }

    @Test("Concurrent stop and start preserves fresh session stderr without clobbering across generations")
    func stopDoesNotClobberRestartedSessionStderr() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "StderrGenGuard")
        defer { workspace.cleanup() }

        let genFile = workspace.fileURL("gen.txt")
        let script = """
        import json, sys, time
        from pathlib import Path

        p = Path(\(String(reflecting: genFile.path)))
        gen = int(p.read_text()) + 1 if p.exists() else 1
        p.write_text(str(gen))
        sys.stderr.write(f"GEN_{gen}_STDERR_MARKER\\n")
        sys.stderr.flush()

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": [f"gen-{gen}"]}}) + "\\n")
            sys.stdout.flush()
        # Delay slightly on EOF for generation 1 so concurrent start() awaits stop().
        if gen == 1:
            time.sleep(0.08)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()
        try await stderrSignal.waitFor("GEN_1_STDERR_MARKER", timeout: .seconds(3))
        let first = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(first.texts == ["gen-1"])

        // Overlap stop() and start() so start() resumes immediately after stopTask completes.
        let stopTask = Task { await worker.stop() }
        let startTask = Task {
            await Task.yield()
            try await worker.start()
        }
        await stopTask.value
        try await startTask.value

        try await stderrSignal.waitFor("GEN_2_STDERR_MARKER", timeout: .seconds(3))
        let second = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(second.texts == ["gen-2"])

        let activeStderr = await worker.recentStderr
        #expect(activeStderr.contains("GEN_2_STDERR_MARKER"))
        #expect(!activeStderr.contains("GEN_1_STDERR_MARKER"))

        await worker.stop()
    }

    @Test("Active synthesis malformed, progress-only, and ambiguous frames fail session atomically without admitting waiting third synthesis and recover cleanly")
    func activeSynthesisNonTerminalFramesFailSessionWithoutAdmittingWaitingThird() async throws {
        let scenarios: [(name: String, trigger: String)] = [
            ("progress-only", "emit:progress-only"),
            ("model-progress-only", "emit:model-progress-only"),
            ("ambiguous-progress-result", "emit:ambiguous-progress-result"),
            ("ambiguous-result-error", "emit:ambiguous-result-error"),
            ("ambiguous-progress-bad-b64", "emit:ambiguous-progress-bad-b64"),
            ("malformed-result-schema", "emit:malformed-result-schema"),
            ("empty-error", "emit:empty-error"),
            ("truncated-json", "emit:truncated-json"),
        ]

        for scenario in scenarios {
            try await runNonTerminalSynthesisViolationScenario(
                label: "active-\(scenario.name)",
                cancelFirstSynthesis: false,
                triggerCommand: scenario.trigger
            )
        }
    }

    @Test("Cancelled synthesis malformed, progress-only, and ambiguous frames fail session atomically without admitting waiting third synthesis and recover cleanly")
    func cancelledSynthesisNonTerminalFramesFailSessionWithoutAdmittingWaitingThird() async throws {
        let scenarios: [(name: String, trigger: String)] = [
            ("progress-only", "emit:progress-only"),
            ("model-progress-only", "emit:model-progress-only"),
            ("ambiguous-progress-result", "emit:ambiguous-progress-result"),
            ("ambiguous-result-error", "emit:ambiguous-result-error"),
            ("malformed-result-schema", "emit:malformed-result-schema"),
            ("empty-envelope", "emit:empty-envelope"),
            ("empty-error", "emit:empty-error"),
            ("truncated-json", "emit:truncated-json"),
        ]

        for scenario in scenarios {
            try await runNonTerminalSynthesisViolationScenario(
                label: "cancelled-\(scenario.name)",
                cancelFirstSynthesis: true,
                triggerCommand: scenario.trigger
            )
        }
    }

    private func runNonTerminalSynthesisViolationScenario(
        label: String,
        cancelFirstSynthesis: Bool,
        triggerCommand: String
    ) async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "SynthTerm-\(label)")
        defer { workspace.cleanup() }

        let genFile = workspace.fileURL("generation.txt")
        let logDir = workspace.rootURL
        let script = """
        import base64, json, sys, threading
        from concurrent.futures import ThreadPoolExecutor
        from pathlib import Path

        gen_path = Path(\(String(reflecting: genFile.path)))
        gen = int(gen_path.read_text()) + 1 if gen_path.exists() else 1
        gen_path.write_text(str(gen))
        submitted_log = Path(\(String(reflecting: logDir.path))) / f"gen-{gen}-submitted.log"

        output_lock = threading.Lock()
        state_lock = threading.Lock()
        synth_ids = {}
        release_event = threading.Event()
        valid_wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVEok").decode("ascii")

        def emit_raw(line_text):
            with output_lock:
                sys.stdout.write(line_text + "\\n")
                sys.stdout.flush()

        def emit(obj):
            emit_raw(json.dumps(obj))

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def record_submitted(text):
            with submitted_log.open("a", encoding="utf-8") as fh:
                fh.write(text + "\\n")
                fh.flush()

        def handle_speech(req):
            rid = req["id"]
            text = req["args"]["text"]
            if text.startswith("recover-"):
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
                emit({"id": rid, "result": {"wav": wav}})
                return
            # Hold s1/s2 in flight until process teardown (never emit legitimate terminal reply).
            release_event.wait(timeout=10.0)

        def handle_control(req):
            rid = req["id"]
            cmd = req.get("args", {}).get("text", "")
            with state_lock:
                target_id = synth_ids.get("s1")
                other_id = synth_ids.get("s2")
            bs = chr(92)
            if cmd == "emit:progress-only":
                emit({"id": target_id, "progress": [1, 2]})
            elif cmd == "emit:model-progress-only":
                emit({"id": target_id, "model_progress": {"phase": "loading", "percent": -1}})
            elif cmd == "emit:ambiguous-progress-result":
                emit({"id": target_id, "progress": [1, 2], "result": {"wav": valid_wav}})
            elif cmd == "emit:ambiguous-result-error":
                emit({"id": target_id, "result": {"wav": valid_wav}, "error": "both-fields"})
            elif cmd == "emit:ambiguous-progress-bad-b64":
                emit({"id": target_id, "progress": [1, 2], "result": {"wav": "!!!not-base64!!!"}})
            elif cmd == "emit:malformed-result-schema":
                emit({"id": target_id, "result": {"wrong_key": 123}})
            elif cmd == "emit:empty-envelope":
                emit({"id": target_id})
            elif cmd == "emit:empty-error":
                emit({"id": target_id, "error": ""})
            elif cmd == "emit:truncated-json":
                emit_raw(f'{{"id": {target_id}, "result": {{"wav": "truncated')
            elif cmd == "emit:duplicate-id-adjacent":
                emit_raw(f'{{"id": {target_id}, "id": {other_id}, "result": {{"wav": "{valid_wav}"}}}}')
            elif cmd == "emit:duplicate-id-trailing":
                emit_raw(f'{{"id": {target_id}, "result": {{"wav": "{valid_wav}"}}, "id": {other_id}}}')
            elif cmd == "emit:duplicate-id-escaped-key":
                emit_raw(f'{{"id": {target_id}, "{bs}u0069d": {other_id}, "result": {{"wav": "{valid_wav}"}}}}')
            elif cmd == "emit:duplicate-id-unknown-first":
                emit_raw(f'{{"id": 999999, "id": {target_id}, "result": {{"wav": "{valid_wav}"}}}}')
            elif cmd == "emit:duplicate-id-escaped-unknown-first":
                emit_raw(f'{{"{bs}u0069{bs}u0064": 999999, "result": {{"wav": "{valid_wav}"}}, "id": {target_id}}}')
            elif cmd == "emit:duplicate-id-same-value":
                emit_raw(f'{{"id": {target_id}, "id": {target_id}, "result": {{"wav": "{valid_wav}"}}}}')
            elif cmd == "emit:duplicate-id-after-escaped-backslash":
                emit_raw(f'{{"id": {target_id}, "result": {{"wav": "{valid_wav}", "note": "tail {bs}{bs}"}}, "id": {other_id}}}')
            elif cmd == "emit:duplicate-result-escaped-key":
                emit_raw(f'{{"id": {target_id}, "result": {{"wav": "{valid_wav}"}}, "{bs}u0072esult": {{"wav": "{valid_wav}"}}}}')
            emit({"id": rid, "result": {"texts": [f"emitted-gen-{gen}"]}})

        with ThreadPoolExecutor(max_workers=1) as speech, ThreadPoolExecutor(max_workers=1) as docs:
            for line in sys.stdin:
                req = json.loads(line)
                op = req["op"]
                if op == "synthesize":
                    text = req["args"]["text"]
                    with state_lock:
                        synth_ids[text] = req["id"]
                    record_submitted(text)
                    ack(f"GEN{gen}:SYNTH_RECEIVED:{text}")
                    speech.submit(handle_speech, req)
                else:
                    docs.submit(handle_control, req)
        release_event.set()
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            gracefulShutdownTimeout: .milliseconds(150),
            terminateEscalationTimeout: .milliseconds(150)
        )
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        // Saturate hard transport cap with 2 outstanding syntheses (ordered deterministically via ack).
        let s1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s1", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:SYNTH_RECEIVED:s1", timeout: .seconds(3))
        let s2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s2", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:SYNTH_RECEIVED:s2", timeout: .seconds(3))

        // Enqueue 3rd synthesis that MUST wait behind the cap and MUST NEVER be sent to gen 1.
        let s3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s3", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "\(label): s3 waiter registration") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }
        #expect(await worker.outstandingSynthesisCount == 2)

        if cancelFirstSynthesis {
            s1.cancel()
            try await withDeadline(.seconds(2), label: "\(label): s1 cancellation") {
                do {
                    _ = try await s1.value
                    Issue.record("[\(label)] Expected cancelled s1 to throw ReaderError.cancelled.")
                } catch let error as ReaderError {
                    #expect(error == .cancelled)
                }
            }
            // Wait deterministically until s1 has transitioned from pendingRequests to orphanedSynthesis.
            try await withDeadline(.seconds(2), label: "\(label): s1 orphaned transition") {
                while await worker.pendingRequestCount != 1 {
                    await Task.yield()
                }
            }
            #expect(await worker.outstandingSynthesisCount == 2)
            #expect(await worker.queuedSynthesisWaiterCount == 1)
        }

        // Trigger the bad frame on the independent document lane for s1's request ID.
        _ = try? await worker.chunkSelection(ChunkSelectionRequest(text: triggerCommand))

        // Active s1 (when not cancelled), active s2, and waiting s3 must all fail promptly with malformedPayload.
        var tasksToCheck: [(String, Task<SynthesizeSpeechResult, any Error>)] = [("s2", s2), ("s3", s3)]
        if !cancelFirstSynthesis {
            tasksToCheck.insert(("s1", s1), at: 0)
        }
        for (name, task) in tasksToCheck {
            try await withDeadline(.seconds(3), label: "\(label): \(name) atomic session failure") {
                do {
                    _ = try await task.value
                    Issue.record("[\(label)] Expected \(name) to fail with malformedPayload.")
                } catch let error as ReaderError {
                    guard case .malformedPayload = error else {
                        Issue.record("[\(label)] Expected malformedPayload for \(name), got \(error)")
                        return
                    }
                }
            }
        }

        #expect(await worker.isRunning == false)
        #expect(await worker.outstandingSynthesisCount == 0)
        #expect(await worker.queuedSynthesisWaiterCount == 0)

        // Start generation 2: start() awaits bounded cleanup of generation 1 first, guaranteeing
        // generation 1 has exited and flushed its submitted log before we inspect it.
        try await withDeadline(.seconds(3), label: "\(label): restart into generation 2") {
            try await worker.start()
        }
        #expect(await worker.isRunning)
        #expect(await worker.outstandingSynthesisCount == 0)

        // Critical invariant: generation 1 ONLY ever received s1 and s2 — NEVER s3!
        let gen1Log = try String(contentsOf: workspace.fileURL("gen-1-submitted.log"), encoding: .utf8)
        let gen1Submitted = gen1Log.split(whereSeparator: \.isNewline).map(String.init)
        #expect(gen1Submitted == ["s1", "s2"], "[\(label)] Old worker must never receive queued s3; got \(gen1Submitted)")

        // Generation 2 recovers cleanly and completes fresh syntheses.
        let recoveredText = "recover-\(label)"
        let recovered = try await withDeadline(.seconds(3), label: "\(label): generation 2 recovery synthesis") {
            try await worker.synthesize(SynthesizeSpeechRequest(text: recoveredText, voice: "Easton"))
        }
        #expect(recovered.isValidRIFFWave)
        #expect(String(decoding: recovered.wavData.dropFirst(12), as: UTF8.self) == recoveredText)
        #expect(await worker.outstandingSynthesisCount == 0)

        await worker.stop()
    }

    @Test("Valid terminal synthesis error and invalid-base64 result release permits and admit waiting third synthesis without failing session")
    func validTerminalSynthesisErrorsReleasePermitAndAdmitWaitingThird() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "ValidTermSynth")
        defer { workspace.cleanup() }

        let script = """
        import base64, json, sys, threading
        from concurrent.futures import ThreadPoolExecutor

        output_lock = threading.Lock()
        state_lock = threading.Lock()
        cond = threading.Condition(state_lock)
        held = {}

        def emit(obj):
            with output_lock:
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def handle_speech(req):
            rid = req["id"]
            text = req["args"]["text"]
            if text.startswith("waiter-"):
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
                emit({"id": rid, "result": {"wav": wav}})
                return
            with cond:
                held[text] = {"id": rid, "action": None}
                cond.notify_all()
                while held[text]["action"] is None:
                    cond.wait(timeout=5.0)
                action = held[text]["action"]
            if action == "ok":
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
                emit({"id": rid, "result": {"wav": wav}})
            elif action == "error":
                emit({"id": rid, "error": "GPU OOM during synthesis"})
            elif action == "bad-b64":
                emit({"id": rid, "result": {"wav": "!!!not-base64!!!"}})

        def handle_control(req):
            rid = req["id"]
            parts = req.get("args", {}).get("text", "").split(":", 1)
            target, action = parts[0], parts[1]
            with cond:
                while target not in held:
                    cond.wait(timeout=5.0)
                held[target]["action"] = action
                cond.notify_all()
            emit({"id": rid, "result": {"texts": ["ok"]}})

        with ThreadPoolExecutor(max_workers=2) as speech, ThreadPoolExecutor(max_workers=1) as docs:
            for line in sys.stdin:
                req = json.loads(line)
                if req["op"] == "synthesize":
                    ack("RECV:" + req["args"]["text"])
                    speech.submit(handle_speech, req)
                else:
                    docs.submit(handle_control, req)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }
        try await worker.start()

        let modes: [(prefix: String, cancelFirst: Bool, action: String)] = [
            ("active-err", false, "error"),
            ("active-b64", false, "bad-b64"),
            ("cancelled-err", true, "error"),
            ("cancelled-b64", true, "bad-b64"),
        ]

        for mode in modes {
            let firstKey = "\(mode.prefix)-1"
            let secondKey = "\(mode.prefix)-2"
            let thirdKey = "waiter-\(mode.prefix)-3"

            let t1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: firstKey, voice: "Easton")) }
            try await stderrSignal.waitFor("RECV:\(firstKey)", timeout: .seconds(3))
            let t2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: secondKey, voice: "Easton")) }
            try await stderrSignal.waitFor("RECV:\(secondKey)", timeout: .seconds(3))
            let t3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: thirdKey, voice: "Easton")) }
            try await withDeadline(.seconds(2), label: "\(mode.prefix): waiter queued") {
                while await worker.queuedSynthesisWaiterCount < 1 {
                    await Task.yield()
                }
            }

            if mode.cancelFirst {
                t1.cancel()
                try await withDeadline(.seconds(2), label: "\(mode.prefix): t1 cancel") {
                    do {
                        _ = try await t1.value
                        Issue.record("Expected cancelled t1 to throw ReaderError.cancelled.")
                    } catch let error as ReaderError {
                        #expect(error == .cancelled)
                    }
                }
                try await withDeadline(.seconds(2), label: "\(mode.prefix): t1 orphaned") {
                    while await worker.pendingRequestCount != 1 {
                        await Task.yield()
                    }
                }
            }

            // Emit valid terminal error or invalid-base64 result for t1.
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "\(firstKey):\(mode.action)"))

            if !mode.cancelFirst {
                try await withDeadline(.seconds(3), label: "\(mode.prefix): t1 terminal failure") {
                    do {
                        _ = try await t1.value
                        Issue.record("Expected \(firstKey) to throw terminal error.")
                    } catch let error as ReaderError {
                        if mode.action == "error" {
                            #expect(error == .speechSynthesisFailed(message: "GPU OOM during synthesis"))
                        } else {
                            #expect(error == .invalidBase64Data(field: "wav"))
                        }
                    }
                }
            }

            // Session MUST stay running and admit waiting t3 on the SAME worker generation!
            let thirdResult = try await withDeadline(.seconds(3), label: "\(mode.prefix): t3 admitted & completed") {
                try await t3.value
            }
            #expect(thirdResult.isValidRIFFWave)
            #expect(String(decoding: thirdResult.wavData.dropFirst(12), as: UTF8.self) == thirdKey)
            #expect(await worker.isRunning)

            // Finish t2 cleanly before next iteration.
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "\(secondKey):ok"))
            let secondResult = try await withDeadline(.seconds(3), label: "\(mode.prefix): t2 completion") {
                try await t2.value
            }
            #expect(secondResult.isValidRIFFWave)
            #expect(await worker.outstandingSynthesisCount == 0)
        }

        await worker.stop()
    }

    @Test("Stalled optional onStderr observer does not deadlock heavy stderr draining or hang worker shutdown")
    func stalledStderrObserverDoesNotDeadlockPipeDrainOrShutdown() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "StalledStderr")
        defer { workspace.cleanup() }

        let script = """
        import json, sys

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            # Write >300 KB to stderr (far exceeding 64 KB macOS pipe buffer)
            for i in range(400):
                sys.stderr.write(f"stalled-stderr-{i:04d}-" + ("q" * 760) + "\\n")
            sys.stderr.flush()
            sys.stdout.write(json.dumps({"id": rid, "result": {"texts": ["drained"]}}) + "\\n")
            sys.stdout.flush()
        """

        let observerEntered = AsyncLatch()
        let unblockObserver = DispatchSemaphore(value: 0)
        defer { unblockObserver.signal() }
        let observerCalls = OSAllocatedUnfairLock<Int>(initialState: 0)

        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            maxRetainedStderrBytes: 4_096
        )
        let worker = ReaderWorker(configuration: config) { _ in
            let callIndex = observerCalls.withLock { count -> Int in
                count += 1
                return count
            }
            if callIndex == 1 {
                observerEntered.signal()
                unblockObserver.wait()
            }
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        // RPC must complete promptly even though onStderr blocks on the very first chunk.
        let result = try await withDeadline(.seconds(3), label: "heavy stderr with stalled observer") {
            try await worker.chunkSelection(ChunkSelectionRequest(text: "go"))
        }
        #expect(result.texts == ["drained"])
        try await observerEntered.wait(timeout: .seconds(3), label: "stalled stderr observer entry")

        // Pipe drain still populates the rolling recentStderr tail even while observer is blocked.
        try await withDeadline(.seconds(3), label: "rolling recentStderr tail updated while observer blocked") {
            while !(await worker.recentStderr).contains("stalled-stderr-0399") {
                await Task.yield()
            }
        }

        // Shutdown must remain bounded while the observer is STILL blocked.
        try await withDeadline(.seconds(3), label: "bounded stop() with stalled stderr observer") {
            await worker.stop()
        }
        #expect(await worker.isRunning == false)

        unblockObserver.signal()
    }

    @Test("Active synthesis duplicate and conflicting top-level IDs fail session atomically without admitting waiting third and recover cleanly")
    func activeSynthesisDuplicateConflictingIDsFailSessionWithoutAdmittingWaitingThird() async throws {
        let scenarios: [(name: String, trigger: String)] = [
            ("duplicate-id-adjacent", "emit:duplicate-id-adjacent"),
            ("duplicate-id-trailing", "emit:duplicate-id-trailing"),
            ("duplicate-id-escaped-key", "emit:duplicate-id-escaped-key"),
            ("duplicate-id-unknown-first", "emit:duplicate-id-unknown-first"),
            ("duplicate-id-escaped-unknown-first", "emit:duplicate-id-escaped-unknown-first"),
            ("duplicate-id-same-value", "emit:duplicate-id-same-value"),
            ("duplicate-id-after-escaped-backslash", "emit:duplicate-id-after-escaped-backslash"),
            ("duplicate-result-escaped-key", "emit:duplicate-result-escaped-key"),
        ]

        for scenario in scenarios {
            try await runNonTerminalSynthesisViolationScenario(
                label: "active-\(scenario.name)",
                cancelFirstSynthesis: false,
                triggerCommand: scenario.trigger
            )
        }
    }

    @Test("Cancelled synthesis duplicate and conflicting top-level IDs fail session atomically without admitting waiting third and recover cleanly")
    func cancelledSynthesisDuplicateConflictingIDsFailSessionWithoutAdmittingWaitingThird() async throws {
        let scenarios: [(name: String, trigger: String)] = [
            ("duplicate-id-adjacent", "emit:duplicate-id-adjacent"),
            ("duplicate-id-trailing", "emit:duplicate-id-trailing"),
            ("duplicate-id-escaped-key", "emit:duplicate-id-escaped-key"),
            ("duplicate-id-unknown-first", "emit:duplicate-id-unknown-first"),
            ("duplicate-id-escaped-unknown-first", "emit:duplicate-id-escaped-unknown-first"),
            ("duplicate-id-same-value", "emit:duplicate-id-same-value"),
            ("duplicate-id-after-escaped-backslash", "emit:duplicate-id-after-escaped-backslash"),
            ("duplicate-result-escaped-key", "emit:duplicate-result-escaped-key"),
        ]

        for scenario in scenarios {
            try await runNonTerminalSynthesisViolationScenario(
                label: "cancelled-\(scenario.name)",
                cancelFirstSynthesis: true,
                triggerCommand: scenario.trigger
            )
        }
    }

    @Test("Normal valid responses with JSON whitespace, escaped id key, nested ids, and string id content complete and admit waiting syntheses")
    func validEnvelopeEdgeFormsCompleteAndAdmitWaitingSyntheses() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "ValidEnvelopeEdges")
        defer { workspace.cleanup() }

        let script = """
        import base64, json, sys, threading
        from concurrent.futures import ThreadPoolExecutor

        output_lock = threading.Lock()
        state_lock = threading.Lock()
        cond = threading.Condition(state_lock)
        held = {}
        bs = chr(92)

        def emit_raw(line_text):
            with output_lock:
                sys.stdout.write(line_text + "\\n")
                sys.stdout.flush()

        def emit(obj):
            emit_raw(json.dumps(obj))

        def ack(marker):
            sys.stderr.write(marker + "\\n")
            sys.stderr.flush()

        def handle_speech(req):
            rid = req["id"]
            text = req["args"]["text"]
            wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
            if text.startswith("waiter-"):
                emit_raw(f' \\t {{ "result" : {{ "id" : 999 , "wav" : "{wav}" }} , "{bs}u0069d" : {rid} }} \\t ')
                return
            with cond:
                held[text] = {"id": rid, "mode": None}
                cond.notify_all()
                while held[text]["mode"] is None:
                    cond.wait(timeout=5.0)
                mode = held[text]["mode"]
            if mode == "escaped-key":
                emit_raw(f'{{"{bs}u0069d": {rid}, "result": {{"wav": "{wav}", "nested": {{"id": 4242}}}}}}')
            elif mode == "whitespace-and-string-content":
                emit_raw(f' \\t {{ "id" : {rid} , "result" : {{ "wav" : "{wav}" , "note" : "}}, {bs}"id{bs}": 777, {{{bs}"id{bs}": 888}}" }} }} ')
            elif mode == "error-with-id-string":
                emit_raw(f'{{"id": {rid}, "error": "bad payload {{{bs}"id{bs}": 1, {bs}"id{bs}": 2}}"}}')
            else:
                emit({"id": rid, "result": {"wav": wav}})

        def handle_control(req):
            rid = req["id"]
            target, mode = req.get("args", {}).get("text", "").split(":", 1)
            with cond:
                while target not in held:
                    cond.wait(timeout=5.0)
                held[target]["mode"] = mode
                cond.notify_all()
            emit({"id": rid, "result": {"texts": ["ok"]}})

        with ThreadPoolExecutor(max_workers=2) as speech, ThreadPoolExecutor(max_workers=1) as docs:
            for line in sys.stdin:
                req = json.loads(line)
                if req["op"] == "synthesize":
                    ack("RECV:" + req["args"]["text"])
                    speech.submit(handle_speech, req)
                else:
                    docs.submit(handle_control, req)
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }
        try await worker.start()

        let modes: [(prefix: String, cancelFirst: Bool, mode: String)] = [
            ("active-escaped", false, "escaped-key"),
            ("active-ws-string", false, "whitespace-and-string-content"),
            ("active-err-string", false, "error-with-id-string"),
            ("cancelled-escaped", true, "escaped-key"),
            ("cancelled-ws-string", true, "whitespace-and-string-content"),
            ("cancelled-err-string", true, "error-with-id-string"),
        ]

        for entry in modes {
            let k1 = "\(entry.prefix)-1"
            let k2 = "\(entry.prefix)-2"
            let k3 = "waiter-\(entry.prefix)-3"

            let t1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: k1, voice: "Easton")) }
            try await stderrSignal.waitFor("RECV:\(k1)", timeout: .seconds(3))
            let t2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: k2, voice: "Easton")) }
            try await stderrSignal.waitFor("RECV:\(k2)", timeout: .seconds(3))
            let t3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: k3, voice: "Easton")) }
            try await withDeadline(.seconds(2), label: "\(entry.prefix): waiter queued") {
                while await worker.queuedSynthesisWaiterCount < 1 {
                    await Task.yield()
                }
            }

            if entry.cancelFirst {
                t1.cancel()
                try await withDeadline(.seconds(2), label: "\(entry.prefix): t1 cancel") {
                    do {
                        _ = try await t1.value
                        Issue.record("Expected cancelled t1 to throw ReaderError.cancelled.")
                    } catch let error as ReaderError {
                        #expect(error == .cancelled)
                    }
                }
                try await withDeadline(.seconds(2), label: "\(entry.prefix): t1 orphaned") {
                    while await worker.pendingRequestCount != 1 {
                        await Task.yield()
                    }
                }
            }

            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "\(k1):\(entry.mode)"))

            if !entry.cancelFirst {
                if entry.mode == "error-with-id-string" {
                    try await withDeadline(.seconds(3), label: "\(entry.prefix): t1 expected synthesis error") {
                        do {
                            _ = try await t1.value
                            Issue.record("Expected synthesis error for \(k1).")
                        } catch let error as ReaderError {
                            #expect(error == .speechSynthesisFailed(message: #"bad payload {"id": 1, "id": 2}"#))
                        }
                    }
                } else {
                    let r1 = try await withDeadline(.seconds(3), label: "\(entry.prefix): t1 valid result") {
                        try await t1.value
                    }
                    #expect(r1.isValidRIFFWave)
                    #expect(String(decoding: r1.wavData.dropFirst(12), as: UTF8.self) == k1)
                }
            }

            // Waiting third synthesis MUST be admitted on the same healthy worker generation.
            let r3 = try await withDeadline(.seconds(3), label: "\(entry.prefix): t3 admitted & completed") {
                try await t3.value
            }
            #expect(r3.isValidRIFFWave)
            #expect(String(decoding: r3.wavData.dropFirst(12), as: UTF8.self) == k3)
            #expect(await worker.isRunning)

            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "\(k2):ok"))
            let r2 = try await withDeadline(.seconds(3), label: "\(entry.prefix): t2 completion") {
                try await t2.value
            }
            #expect(r2.isValidRIFFWave)
            #expect(await worker.outstandingSynthesisCount == 0)
        }

        await worker.stop()
    }

    @Test("Saturated-capacity EOF with unterminated final synthesis reply preserves permit cap, never admits waiting third, and recovers cleanly")
    func saturatedCapacityEOFUnterminatedFinalSynthesisReply() async throws {
        enum TrailingEOFMode: String {
            case activeValid = "active-valid"
            case activeDuplicateID = "active-duplicate-id"
            case cancelledValid = "cancelled-valid"
        }

        for mode in [TrailingEOFMode.activeValid, .activeDuplicateID, .cancelledValid] {
            let workspace = try TemporaryTestWorkspace(prefix: "SaturatedEOF-\(mode.rawValue)")
            defer { workspace.cleanup() }

            let genFile = workspace.fileURL("generation.txt")
            let logDir = workspace.rootURL
            let script = """
            import base64, json, os, sys, threading
            from concurrent.futures import ThreadPoolExecutor
            from pathlib import Path

            gen_path = Path(\(String(reflecting: genFile.path)))
            gen = int(gen_path.read_text()) + 1 if gen_path.exists() else 1
            gen_path.write_text(str(gen))
            submitted_log = Path(\(String(reflecting: logDir.path))) / f"gen-{gen}-submitted.log"

            output_lock = threading.Lock()
            state_lock = threading.Lock()
            synth_ids = {}
            release_event = threading.Event()

            def emit_line(obj):
                with output_lock:
                    sys.stdout.write(json.dumps(obj) + "\\n")
                    sys.stdout.flush()

            def ack(marker):
                sys.stderr.write(marker + "\\n")
                sys.stderr.flush()

            def record_submitted(text):
                with submitted_log.open("a", encoding="utf-8") as fh:
                    fh.write(text + "\\n")
                    fh.flush()

            def handle_speech(req):
                rid = req["id"]
                text = req["args"]["text"]
                if text.startswith("recover-"):
                    wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")).decode("ascii")
                    emit_line({"id": rid, "result": {"wav": wav}})
                    return
                release_event.wait(timeout=10.0)

            def handle_control(req):
                cmd = req.get("args", {}).get("text", "")
                with state_lock:
                    s1_id = synth_ids["s1"]
                    s2_id = synth_ids["s2"]
                wav = base64.b64encode(b"RIFF\\x00\\x00\\x00\\x00WAVEeof-final-s1").decode("ascii")
                with output_lock:
                    if cmd == "active-duplicate-id":
                        payload = f'{{"id": {s1_id}, "id": {s2_id}, "result": {{"wav": "{wav}"}}}}'
                    else:
                        payload = json.dumps({"id": s1_id, "result": {"wav": wav}})
                    # Write unterminated final synthesis reply (NO trailing newline) and exit immediately for EOF.
                    sys.stdout.write(payload)
                    sys.stdout.flush()
                os._exit(0)

            with ThreadPoolExecutor(max_workers=1) as speech, ThreadPoolExecutor(max_workers=1) as docs:
                for line in sys.stdin:
                    req = json.loads(line)
                    if req["op"] == "synthesize":
                        text = req["args"]["text"]
                        with state_lock:
                            synth_ids[text] = req["id"]
                        record_submitted(text)
                        ack(f"GEN{gen}:SYNTH_RECEIVED:{text}")
                        speech.submit(handle_speech, req)
                    else:
                        docs.submit(handle_control, req)
            release_event.set()
            """

            let stderrSignal = StderrSignal()
            let config = try TestBackendFixtures.scriptWorkerConfiguration(
                script: script,
                in: workspace,
                gracefulShutdownTimeout: .milliseconds(150),
                terminateEscalationTimeout: .milliseconds(150)
            )
            let worker = ReaderWorker(configuration: config) { chunk in
                stderrSignal.append(chunk)
            }
            defer { Task { await worker.stop() } }

            try await worker.start()

            // Saturate capacity with 2 outstanding syntheses and enqueue waiting 3rd synthesis.
            let s1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s1", voice: "Easton")) }
            try await stderrSignal.waitFor("GEN1:SYNTH_RECEIVED:s1", timeout: .seconds(3))
            let s2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s2", voice: "Easton")) }
            try await stderrSignal.waitFor("GEN1:SYNTH_RECEIVED:s2", timeout: .seconds(3))
            let s3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s3", voice: "Easton")) }
            try await withDeadline(.seconds(2), label: "\(mode.rawValue): s3 waiter queued") {
                while await worker.queuedSynthesisWaiterCount < 1 {
                    await Task.yield()
                }
            }
            #expect(await worker.outstandingSynthesisCount == 2)

            if mode == .cancelledValid {
                s1.cancel()
                try await withDeadline(.seconds(2), label: "\(mode.rawValue): s1 cancel") {
                    do {
                        _ = try await s1.value
                        Issue.record("Expected cancelled s1 to throw ReaderError.cancelled.")
                    } catch let error as ReaderError {
                        #expect(error == .cancelled)
                    }
                }
                try await withDeadline(.seconds(2), label: "\(mode.rawValue): s1 orphaned") {
                    while await worker.pendingRequestCount != 1 {
                        await Task.yield()
                    }
                }
                #expect(await worker.outstandingSynthesisCount == 2)
                #expect(await worker.queuedSynthesisWaiterCount == 1)
            }

            // Trigger unterminated final synthesis reply for s1 followed immediately by stdout EOF.
            _ = try? await worker.chunkSelection(ChunkSelectionRequest(text: mode.rawValue))

            switch mode {
            case .activeValid:
                // Valid unterminated final reply completes s1 cleanly WITHOUT releasing its permit for s3.
                let s1Result = try await withDeadline(.seconds(3), label: "\(mode.rawValue): s1 trailing reply") {
                    try await s1.value
                }
                #expect(s1Result.isValidRIFFWave)
                #expect(String(decoding: s1Result.wavData.dropFirst(12), as: UTF8.self) == "eof-final-s1")
            case .activeDuplicateID:
                // Ambiguous duplicate-ID trailing fragment MUST NOT resolve s1; EOF fails it with workerTerminated.
                try await withDeadline(.seconds(3), label: "\(mode.rawValue): s1 fails on ambiguous trailing EOF") {
                    do {
                        _ = try await s1.value
                        Issue.record("Expected s1 to fail with workerTerminated on duplicate-ID trailing fragment.")
                    } catch let error as ReaderError {
                        guard case .workerTerminated = error else {
                            Issue.record("Expected workerTerminated for s1, got \(error)")
                            return
                        }
                    }
                }
            case .cancelledValid:
                break
            }

            // Remaining outstanding s2 and queued s3 MUST fail with workerTerminated.
            for (name, task) in [("s2", s2), ("s3", s3)] {
                try await withDeadline(.seconds(3), label: "\(mode.rawValue): \(name) fails on EOF") {
                    do {
                        _ = try await task.value
                        Issue.record("[\(mode.rawValue)] Expected \(name) to fail with workerTerminated.")
                    } catch let error as ReaderError {
                        guard case .workerTerminated = error else {
                            Issue.record("[\(mode.rawValue)] Expected workerTerminated for \(name), got \(error)")
                            return
                        }
                    }
                }
            }

            #expect(await worker.isRunning == false)
            #expect(await worker.outstandingSynthesisCount == 0)
            #expect(await worker.queuedSynthesisWaiterCount == 0)

            // Restart into generation 2 and verify generation 1 NEVER admitted s3.
            try await withDeadline(.seconds(3), label: "\(mode.rawValue): restart into gen 2") {
                try await worker.start()
            }
            #expect(await worker.isRunning)
            #expect(await worker.outstandingSynthesisCount == 0)

            let gen1Log = try String(contentsOf: workspace.fileURL("gen-1-submitted.log"), encoding: .utf8)
            let gen1Submitted = gen1Log.split(whereSeparator: \.isNewline).map(String.init)
            #expect(
                gen1Submitted == ["s1", "s2"],
                "[\(mode.rawValue)] Generation 1 must never admit waiting s3 on EOF; got \(gen1Submitted)"
            )

            // Generation 2 recovers cleanly and completes a fresh synthesis.
            let recoveredText = "recover-\(mode.rawValue)"
            let recovered = try await withDeadline(.seconds(3), label: "\(mode.rawValue): gen 2 synthesis") {
                try await worker.synthesize(SynthesizeSpeechRequest(text: recoveredText, voice: "Easton"))
            }
            #expect(recovered.isValidRIFFWave)
            #expect(String(decoding: recovered.wavData.dropFirst(12), as: UTF8.self) == recoveredText)
            #expect(await worker.outstandingSynthesisCount == 0)

            await worker.stop()
        }
    }
}
