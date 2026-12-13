import Foundation
import os
import ReaderCore
@testable import ReaderWorker
import Testing

@Suite("Binary \\0PHB Hybrid IPC Framing, Validation & Subprocess Concurrency")
struct BinaryIPCFramingAndProtocolTests {
    // MARK: - Wire Helpers

    private static func makeBinaryHeader(
        magic: (UInt8, UInt8, UInt8, UInt8) = (0x00, 0x50, 0x48, 0x42),
        kind: UInt8,
        reserved: (UInt8, UInt8, UInt8) = (0x00, 0x00, 0x00),
        requestID: Int64,
        payloadLength: UInt32
    ) -> Data {
        var bytes: [UInt8] = [
            magic.0, magic.1, magic.2, magic.3,
            kind,
            reserved.0, reserved.1, reserved.2,
        ]
        let idBits = UInt64(bitPattern: requestID)
        for shift in stride(from: 0, to: 64, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: idBits >> shift))
        }
        for shift in stride(from: 0, to: 32, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: payloadLength >> shift))
        }
        precondition(bytes.count == 20)
        return Data(bytes)
    }

    private static func makeBinaryFrame(
        kind: WorkerBinaryFrameKind,
        requestID: Int64,
        payload: Data
    ) -> Data {
        var frame = makeBinaryHeader(
            kind: kind.rawValue,
            requestID: requestID,
            payloadLength: UInt32(payload.count)
        )
        frame.append(payload)
        return frame
    }

    // MARK: - 1. BackendLocator PHONON_BINARY_IPC Capability Advertisement

    @Test("BackendLocator advertises PHONON_BINARY_IPC=1 by default and preserves explicit overrides")
    func backendLocatorBinaryIPCEnvironmentAdvertisement() throws {
        let workspace = try TemporaryTestWorkspace(prefix: "BinaryIPCLocator")
        defer { workspace.cleanup() }

        let fakeBackend = workspace.rootURL.appendingPathComponent("backend", isDirectory: true)
        let desktopReaderDir = fakeBackend.appendingPathComponent("desktop_reader", isDirectory: true)
        let venvBin = fakeBackend.appendingPathComponent(".venv/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopReaderDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: venvBin, withIntermediateDirectories: true)
        try "# worker".write(
            to: desktopReaderDir.appendingPathComponent("worker.py"),
            atomically: true,
            encoding: .utf8
        )
        let fakePython = venvBin.appendingPathComponent("python")
        try "#!/bin/sh\nexit 0\n".write(to: fakePython, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePython.path)

        #expect(BackendLocator.binaryIPCEnvironmentKey == "PHONON_BINARY_IPC")

        // 1. Default launch sets PHONON_BINARY_IPC=1 when unset.
        let defaultLaunch = try BackendLocator.resolveLaunch(
            configuration: WorkerConfiguration(backendDirectory: fakeBackend),
            processEnvironment: [:]
        )
        #expect(defaultLaunch.environment[BackendLocator.binaryIPCEnvironmentKey] == "1")

        // 2. Explicit processEnvironment value (e.g. "0") is preserved.
        let disabledFromProcessEnv = try BackendLocator.resolveLaunch(
            configuration: WorkerConfiguration(backendDirectory: fakeBackend),
            processEnvironment: [BackendLocator.binaryIPCEnvironmentKey: "0"]
        )
        #expect(disabledFromProcessEnv.environment[BackendLocator.binaryIPCEnvironmentKey] == "0")

        // 3. Explicit additionalEnvironment value overrides processEnvironment and is preserved.
        let disabledFromConfig = try BackendLocator.resolveLaunch(
            configuration: WorkerConfiguration(
                backendDirectory: fakeBackend,
                additionalEnvironment: [BackendLocator.binaryIPCEnvironmentKey: "0"]
            ),
            processEnvironment: [BackendLocator.binaryIPCEnvironmentKey: "1"]
        )
        #expect(disabledFromConfig.environment[BackendLocator.binaryIPCEnvironmentKey] == "0")
    }

    // MARK: - 2. Unit Framing: 1-Byte Boundaries, Empty Payloads, Interleaving & Multi-MB Linear Scaling

    @Test("WorkerStreamFramer frames interleaved NDJSON and \\0PHB binary payloads across 1-byte and odd chunk boundaries")
    func interleavedHybridStreamFramingAcrossByteBoundaries() throws {
        let progressLine = Data(#"{"id":7,"progress":[1,3]}"#.utf8)
        let modelProgressLine = Data(#"{"id":8,"model_progress":{"phase":"downloading","percent":50}}"#.utf8)
        let openLine = Data(#"{"id":9,"result":{"id":1,"path":"/tmp/book.epub","title":"Book"}}"#.utf8)
        let errorLine = Data(#"{"id":11,"error":"GPU OOM"}"#.utf8)
        let trailingLine = Data(#"{"id":12,"result":{"ok":true}}"#.utf8)

        // Include 0x0A ('\n'), 0x0D ('\r'), and 0x00 inside both header (id=10 -> 0x0A) and binary payloads.
        let wavPayload = Data([
            0x52, 0x49, 0x46, 0x46, 0x0A, 0x0D, 0x00, 0x00,
            0x57, 0x41, 0x56, 0x45, 0x00, 0x0A, 0x0D, 0xFF,
        ])
        let pngPayload = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        ])
        let emptyPayload = Data()

        var stream = Data()
        stream.append(progressLine)
        stream.append(contentsOf: [0x0A]) // '\n'
        stream.append(contentsOf: [0x0D, 0x0A, 0x0A]) // blank CRLF + LF lines before binary frame
        stream.append(Self.makeBinaryFrame(kind: .synthesizeWAV, requestID: 10, payload: wavPayload))
        // Immediately back-to-back binary frame with NO delimiter after WAV payload:
        stream.append(Self.makeBinaryFrame(kind: .renderPNG, requestID: 13, payload: pngPayload))
        // Empty 0-byte WAV frame immediately followed by empty 0-byte PNG frame:
        stream.append(Self.makeBinaryFrame(kind: .synthesizeWAV, requestID: 0, payload: emptyPayload))
        stream.append(Self.makeBinaryFrame(kind: .renderPNG, requestID: Int64.max, payload: emptyPayload))
        // Immediately followed by NDJSON lines (no leading delimiter after binary payload):
        stream.append(modelProgressLine)
        stream.append(contentsOf: [0x0D, 0x0A]) // CRLF
        stream.append(openLine)
        stream.append(contentsOf: [0x0A])
        stream.append(Self.makeBinaryFrame(kind: .synthesizeWAV, requestID: -1, payload: Data([0xAA, 0x0A, 0x00])))
        stream.append(errorLine)
        stream.append(contentsOf: [0x0A])
        stream.append(trailingLine) // Unterminated EOF NDJSON fragment

        let expectedFrames: [WorkerStdoutFrame] = [
            .ndjsonLine(progressLine),
            .binaryFrame(id: 10, kind: .synthesizeWAV, payload: wavPayload),
            .binaryFrame(id: 13, kind: .renderPNG, payload: pngPayload),
            .binaryFrame(id: 0, kind: .synthesizeWAV, payload: emptyPayload),
            .binaryFrame(id: Int.max, kind: .renderPNG, payload: emptyPayload),
            .ndjsonLine(modelProgressLine),
            .ndjsonLine(openLine),
            .binaryFrame(id: -1, kind: .synthesizeWAV, payload: Data([0xAA, 0x0A, 0x00])),
            .ndjsonLine(errorLine),
        ]

        // Verify across 1-byte chunks as well as header-splitting chunk sizes.
        for step in [1, 2, 3, 4, 7, 19, 20, 21, 64] {
            var framer = WorkerStreamFramer()
            var actual: [WorkerStdoutFrame] = []
            var index = 0
            while index < stream.count {
                let end = min(index + step, stream.count)
                actual.append(contentsOf: framer.append(stream.subdata(in: index..<end)))
                index = end
            }

            #expect(actual == expectedFrames, "Mismatch for chunk size \(step)")
            #expect(actual[1].accountedByteCount == 20 + wavPayload.count)
            #expect(actual[2].accountedByteCount == 20 + pngPayload.count)
            #expect(actual[3].accountedByteCount == 20)
            #expect(actual[0].accountedByteCount == progressLine.count)

            let eof = framer.finish()
            #expect(eof == .ndjsonFragment(trailingLine), "Unexpected EOF state for chunk size \(step)")
            #expect(framer.bufferedByteCount == 0)
            #expect(framer.finish() == .none)
        }
    }

    @Test("WorkerStreamFramer frames multi-megabyte binary WAV and PNG payloads in linear time and shrinks retained buffer")
    func multiMegabyteBinaryFramingAndCompaction() {
        var framer = WorkerStreamFramer(maxRetainedCapacity: 65_536)

        var largePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        largePNG.append(Data(repeating: 0xAB, count: 5 * 1024 * 1024))
        var largeWAV = Data("RIFF\0\0\0\0WAVE".utf8)
        largeWAV.append(Data(repeating: 0x0A, count: 3 * 1024 * 1024)) // Filled with 0x0A ('\n') bytes!

        var wire = Data()
        wire.append(Self.makeBinaryFrame(kind: .renderPNG, requestID: 101, payload: largePNG))
        wire.append(Data(#"{"id":102,"progress":[1,2]}"#.utf8))
        wire.append(contentsOf: [0x0A])
        wire.append(Self.makeBinaryFrame(kind: .synthesizeWAV, requestID: 103, payload: largeWAV))

        var emitted: [WorkerStdoutFrame] = []
        let chunkSize = 8_192
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            var offset = 0
            while offset < wire.count {
                let end = min(offset + chunkSize, wire.count)
                emitted.append(contentsOf: framer.append(wire.subdata(in: offset..<end)))
                offset = end
            }
        }

        #expect(emitted.count == 3)
        #expect(emitted[0] == .binaryFrame(id: 101, kind: .renderPNG, payload: largePNG))
        #expect(emitted[1] == .ndjsonLine(Data(#"{"id":102,"progress":[1,2]}"#.utf8)))
        #expect(emitted[2] == .binaryFrame(id: 103, kind: .synthesizeWAV, payload: largeWAV))
        #expect(framer.bufferedByteCount == 0)
        #expect(elapsed < .seconds(2))
    }

    // MARK: - 3. Unit Validation: Bad Magic, Unknown Kind, Reserved Bytes, Oversized Length, Truncated EOF & Backpressure

    @Test("WorkerStreamFramer immediately rejects bad magic at 4 bytes, bad kind, non-zero reserved, and >128 MiB payloadLength")
    func binaryHeaderProtocolViolationsAndEOFTruncation() {
        // 1. Bad magic (\x00BAD) fails immediately on the 4th byte without waiting for 20 bytes, and latches.
        do {
            var framer = WorkerStreamFramer()
            #expect(framer.append(Data([0x00, 0x42, 0x41])).isEmpty)
            let fourthByteFrames = framer.append(Data([0x44])) // "\0BAD"
            #expect(fourthByteFrames.count == 1)
            guard case let .protocolViolation(detail) = fourthByteFrames[0] else {
                Issue.record("Expected protocolViolation on 4th byte of \\0BAD, got \(fourthByteFrames)")
                return
            }
            #expect(detail.contains("00 42 41 44"))
            // Subsequent bytes in the poisoned session are ignored.
            #expect(framer.append(Data(#"{"id":1,"result":{}}"#.utf8 + [0x0A])).isEmpty)
            #expect(framer.finish() == .none)
        }

        // 2. Unknown kind (0, 3, 99, 255) fails immediately on the 20th header byte.
        for badKind: UInt8 in [0, 3, 99, 255] {
            var framer = WorkerStreamFramer()
            let header = Self.makeBinaryHeader(kind: badKind, requestID: 5, payloadLength: 64)
            let frames = framer.append(header)
            #expect(frames.count == 1)
            guard case let .protocolViolation(detail) = frames[0] else {
                Issue.record("Expected protocolViolation for kind=\(badKind), got \(frames)")
                return
            }
            #expect(detail.contains("\(badKind)"))
        }

        // 3. Non-zero reserved bytes fail immediately on the 20th header byte.
        for reserved in [(UInt8(1), UInt8(0), UInt8(0)), (0, 0x80, 0), (0, 0, 0xFF)] {
            var framer = WorkerStreamFramer()
            let header = Self.makeBinaryHeader(
                kind: WorkerBinaryFrameKind.synthesizeWAV.rawValue,
                reserved: reserved,
                requestID: 9,
                payloadLength: 16
            )
            let frames = framer.append(header)
            #expect(frames.count == 1)
            guard case .protocolViolation = frames[0] else {
                Issue.record("Expected protocolViolation for non-zero reserved bytes \(reserved), got \(frames)")
                return
            }
        }

        // 4. Exact 128 MiB payloadLength (134_217_728) is accepted at header time, while 128 MiB + 1 and UInt32.max fail immediately.
        do {
            var exactMaxFramer = WorkerStreamFramer()
            let exactMaxHeader = Self.makeBinaryHeader(
                kind: WorkerBinaryFrameKind.renderPNG.rawValue,
                requestID: 42,
                payloadLength: WorkerStreamFramer.maxBinaryPayloadBytes
            )
            #expect(exactMaxFramer.append(exactMaxHeader).isEmpty)
            #expect(exactMaxFramer.finish() == .truncatedBinaryFrame(bufferedByteCount: 20))
        }
        for oversized: UInt32 in [WorkerStreamFramer.maxBinaryPayloadBytes + 1, 200_000_000, UInt32.max] {
            var framer = WorkerStreamFramer()
            let header = Self.makeBinaryHeader(
                kind: WorkerBinaryFrameKind.renderPNG.rawValue,
                requestID: 42,
                payloadLength: oversized
            )
            let frames = framer.append(header)
            #expect(frames.count == 1)
            guard case let .protocolViolation(detail) = frames[0] else {
                Issue.record("Expected protocolViolation for oversized payloadLength=\(oversized), got \(frames)")
                return
            }
            #expect(detail.contains("\(oversized)"))
        }

        // 5. Truncated binary header (<20 bytes) and truncated binary payload (<20 + payloadLength) at EOF report .truncatedBinaryFrame.
        let fullHeader = Self.makeBinaryHeader(
            kind: WorkerBinaryFrameKind.synthesizeWAV.rawValue,
            requestID: 77,
            payloadLength: 1_024
        )
        let partialSamples: [Data] = [
            Data([0x00]),
            Data([0x00, 0x50, 0x48]),
            fullHeader.prefix(19),
            fullHeader,
            fullHeader + Data(repeating: 0x55, count: 512),
        ]
        for sample in partialSamples {
            var framer = WorkerStreamFramer()
            #expect(framer.append(sample).isEmpty)
            #expect(framer.finish() == .truncatedBinaryFrame(bufferedByteCount: sample.count))
            #expect(framer.bufferedByteCount == 0)
        }
    }

    @Test("StdoutBackpressureController accounts 20 + payload.count bytes for \\0PHB binary frames over PipeStreamReader")
    func binaryBackpressureAccountingPauseAndResume() async throws {
        let pipe = Pipe()
        let frameCount = 24
        let payloadSize = 64 * 1024
        let bp = StdoutBackpressureController(
            thresholds: StdoutBackpressureThresholds(
                highWaterEvents: 128,
                lowWaterEvents: 64,
                highWaterBytes: 256 * 1024,
                lowWaterBytes: 128 * 1024
            )
        )
        let framerBox = SerialWorkerStreamFramerBox()
        let (stream, continuation) = AsyncStream<WorkerStdoutFrame>.makeStream()

        let reader = try PipeStreamReader(
            fileHandle: pipe.fileHandleForReading,
            label: "test.binary.backpressure",
            onChunk: { bytes in
                let frames = framerBox.append(bytes)
                guard !frames.isEmpty else { return true }
                let totalBytes = frames.reduce(0) { $0 + $1.accountedByteCount }
                let shouldContinue = bp.willYield(eventCount: frames.count, byteCount: totalBytes)
                for frame in frames {
                    continuation.yield(frame)
                }
                return shouldContinue
            },
            onEOF: { _ in
                continuation.finish()
            }
        )
        reader.start()

        let writerTask = Task.detached(priority: .userInitiated) {
            for index in 0..<frameCount {
                let kind: WorkerBinaryFrameKind = (index % 2 == 0) ? .synthesizeWAV : .renderPNG
                let payload = Data(repeating: UInt8(truncatingIfNeeded: index), count: payloadSize)
                let frame = Self.makeBinaryFrame(kind: kind, requestID: Int64(index + 1), payload: payload)
                try pipe.fileHandleForWriting.write(contentsOf: frame)
            }
            try pipe.fileHandleForWriting.close()
        }

        let collected = try await withDeadline(.seconds(3), label: "binary backpressure pipe drain") {
            var out: [WorkerStdoutFrame] = []
            for await frame in stream {
                if bp.didConsume(byteCount: frame.accountedByteCount) {
                    reader.resumeReading()
                }
                out.append(frame)
            }
            return out
        }
        try await writerTask.value
        reader.cancel()

        #expect(collected.count == frameCount)
        for (index, frame) in collected.enumerated() {
            let expectedKind: WorkerBinaryFrameKind = (index % 2 == 0) ? .synthesizeWAV : .renderPNG
            guard case let .binaryFrame(id, kind, payload) = frame else {
                Issue.record("Expected binaryFrame at index \(index), got \(frame)")
                return
            }
            #expect(id == index + 1)
            #expect(kind == expectedKind)
            #expect(payload.count == payloadSize)
            #expect(frame.accountedByteCount == 20 + payloadSize)
        }
    }

    // MARK: - 4. Subprocess Integration: Concurrent Binary WAV/PNG + NDJSON Lanes

    @Test("Subprocess receives PHONON_BINARY_IPC=1 and streams raw \\0PHB WAV and PNG frames concurrently alongside NDJSON")
    func subprocessConcurrentBinaryWAVAndPNGLanes() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "BinarySubprocessLanes")
        defer { workspace.cleanup() }

        let script = """
        import json, os, struct, sys, threading, time
        from concurrent.futures import ThreadPoolExecutor

        assert os.environ.get("PHONON_BINARY_IPC") == "1", f"Expected PHONON_BINARY_IPC=1, got {os.environ.get('PHONON_BINARY_IPC')!r}"

        HEADER = struct.Struct("<4sB3sqI")
        output_lock = threading.Lock()

        def emit_ndjson(obj):
            raw = (json.dumps(obj) + "\\n").encode("utf-8")
            with output_lock:
                os.write(1, raw)

        def emit_binary(rid, kind, payload, chunk_size=0):
            frame = HEADER.pack(b"\\x00PHB", kind, b"\\x00\\x00\\x00", rid, len(payload)) + payload
            with output_lock:
                if chunk_size > 0:
                    for idx in range(0, len(frame), chunk_size):
                        os.write(1, frame[idx:idx + chunk_size])
                else:
                    os.write(1, frame)

        def handle(req):
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "synthesize":
                text = args["text"]
                if text == "fail-ndjson":
                    emit_ndjson({"id": rid, "error": "GPU OOM in binary mode"})
                elif text == "empty-wav":
                    emit_binary(rid, 1, b"", chunk_size=1)
                elif text == "fragmented-1b":
                    wav = b"RIFF\\x0a\\x0d\\x00\\x00WAVE" + b"frag-1b-\\n-\\r-\\x00"
                    emit_binary(rid, 1, wav, chunk_size=1)
                else:
                    wav = b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")
                    emit_binary(rid, 1, wav)
            elif op == "render":
                sec = args["section"]
                if sec == 99:
                    emit_ndjson({"id": rid, "error": "The document has changed."})
                elif sec == 0:
                    # >3 MiB raw Retina PNG streamed in 5 KB chunks without base64
                    png = b"\\x89PNG\\r\\n\\x1a\\n" + (b"\\x0a\\x00\\x0d\\xfe" * (768 * 1024))
                    emit_binary(rid, 2, png, chunk_size=5120)
                else:
                    png = b"\\x89PNG\\r\\n\\x1a\\nsec-" + str(sec).encode("ascii")
                    emit_binary(rid, 2, png)
            elif op == "export":
                total = len(args["texts"])
                for idx in range(total):
                    emit_ndjson({"id": rid, "progress": [idx + 1, total]})
                emit_ndjson({"id": rid, "result": {"path": args["path"]}})
            elif op == "configure_speech":
                emit_ndjson({"id": rid, "model_progress": {"phase": "loading", "percent": -1}})
                emit_ndjson({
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
            elif op == "open":
                # Also emit an unsolicited unknown-id binary frame right before the open NDJSON result
                emit_binary(999999, 1, b"RIFF\\x00\\x00\\x00\\x00WAVEignored")
                emit_ndjson({
                    "id": rid,
                    "result": {
                        "id": args["document"],
                        "path": args["path"],
                        "title": "Hybrid Binary Book",
                        "author": "Ada Lovelace",
                        "format": "epub",
                        "language": "en",
                        "sections": [],
                        "entry": {
                            "file_path": args["path"],
                            "title": "Hybrid Binary Book",
                            "author": "Ada Lovelace",
                            "format": "epub"
                        },
                        "recent": []
                    }
                })
            elif op == "chunk_selection":
                emit_ndjson({"id": rid, "result": {"texts": ["env:" + os.environ.get("PHONON_BINARY_IPC", "")]}})

        with (
            ThreadPoolExecutor(max_workers=2) as docs,
            ThreadPoolExecutor(max_workers=2) as speech,
            ThreadPoolExecutor(max_workers=1) as exports,
            ThreadPoolExecutor(max_workers=1) as models,
        ):
            for line in sys.stdin:
                req = json.loads(line)
                op = req["op"]
                if op == "synthesize":
                    speech.submit(handle, req)
                elif op == "export":
                    exports.submit(handle, req)
                elif op == "configure_speech":
                    models.submit(handle, req)
                else:
                    docs.submit(handle, req)
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(script: script, in: workspace)
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        try await worker.start()

        // 1. Verify PHONON_BINARY_IPC=1 reached Python subprocess.
        let envCheck = try await worker.chunkSelection(ChunkSelectionRequest(text: "check"))
        #expect(envCheck.texts == ["env:1"])

        // 2. Verify 1-byte fragmented binary WAV (with embedded \n, \r, \0) and 0-byte binary WAV.
        let fragResult = try await worker.synthesize(SynthesizeSpeechRequest(text: "fragmented-1b", voice: "Easton"))
        #expect(fragResult.isValidRIFFWave)
        #expect(fragResult.wavData.dropFirst(12) == Data("frag-1b-\n-\r-\0".utf8))

        let emptyWav = try await worker.synthesize(SynthesizeSpeechRequest(text: "empty-wav", voice: "Easton"))
        #expect(emptyWav.isEmpty)

        // 3. Verify NDJSON error replies still map identically alongside binary success replies.
        await #expect(throws: ReaderError.speechSynthesisFailed(message: "GPU OOM in binary mode")) {
            _ = try await worker.synthesize(SynthesizeSpeechRequest(text: "fail-ndjson", voice: "Easton"))
        }
        await #expect(throws: ReaderError.documentChanged(expected: 7, message: "The document has changed.")) {
            _ = try await worker.renderPage(RenderPageRequest(document: 7, section: 99, scale: 2.0))
        }

        // 4. Fire concurrent multi-lane traffic: >3 MiB binary PNG + multiple binary PNGs + 6 binary WAVs + NDJSON export progress + NDJSON model_progress.
        let exportProgressBox = OSAllocatedUnfairLock<[ExportProgress]>(initialState: [])
        let modelProgressBox = OSAllocatedUnfairLock<[ModelConfigurationProgress]>(initialState: [])
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let expectedBigPNGBytes = 8 + (3 * 1024 * 1024)

        let _: Void = try await withDeadline(.seconds(5), label: "concurrent hybrid binary + NDJSON lanes") {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let bigRender = try await worker.renderPage(RenderPageRequest(document: 1, section: 0, scale: 2.0))
                    #expect(bigRender.imageData.count == expectedBigPNGBytes)
                    #expect(Array(bigRender.imageData.prefix(8)) == pngSignature)
                }
                for section in 1...4 {
                    group.addTask {
                        let page = try await worker.renderPage(RenderPageRequest(document: 1, section: section, scale: 1.5))
                        let expectedSuffix = Data("sec-\(section)".utf8)
                        #expect(Array(page.imageData.prefix(8)) == pngSignature)
                        #expect(Data(page.imageData.dropFirst(8)) == expectedSuffix)
                    }
                }
                for idx in 0..<6 {
                    group.addTask {
                        let utterance = "concurrent-utt-\(idx)"
                        let synth = try await worker.synthesize(SynthesizeSpeechRequest(text: utterance, voice: "Easton"))
                        #expect(synth.isValidRIFFWave)
                        let body = String(decoding: synth.wavData.dropFirst(12), as: UTF8.self)
                        #expect(body == utterance)
                    }
                }
                group.addTask {
                    let opened = try await worker.openDocument(
                        OpenDocumentRequest(path: workspace.fileURL("hybrid.epub").path, document: 42)
                    )
                    #expect(opened.id == 42)
                    #expect(opened.title == "Hybrid Binary Book")
                }
                group.addTask {
                    let outPath = workspace.fileURL("hybrid-export.wav").path
                    let exported = try await worker.exportAudio(
                        ExportAudioRequest(path: outPath, texts: ["A", "B", "C"], voice: "Easton"),
                        onProgress: { progress in
                            exportProgressBox.withLock { $0.append(progress) }
                        }
                    )
                    #expect(exported.path == outPath)
                }
                group.addTask {
                    let configured = try await worker.configureSpeech(
                        .localDefault,
                        onProgress: { progress in
                            modelProgressBox.withLock { $0.append(progress) }
                        }
                    )
                    #expect(configured.weightsReady)
                }

                try await group.waitForAll()
            }
        }

        #expect(exportProgressBox.withLock { $0 } == [
            ExportProgress(completed: 1, total: 3),
            ExportProgress(completed: 2, total: 3),
            ExportProgress(completed: 3, total: 3),
        ])
        #expect(modelProgressBox.withLock { $0 } == [
            ModelConfigurationProgress(phase: .loading, percent: nil),
        ])

        await worker.stop()
    }

    // MARK: - 5. Subprocess Protocol Violations, Kind Mismatches, Orphaned Synthesis Permits & Truncated Crash EOF

    @Test("Kind-vs-operation mismatch fails render/non-synthesis per-request while active/cancelled synthesis mismatch fails session without admitting waiting third")
    func kindOperationMismatchAndOrphanedSynthesisPermitSafety() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "BinaryMismatchAndOrphan")
        defer { workspace.cleanup() }

        let genFile = workspace.fileURL("generation.txt")
        let logDir = workspace.rootURL
        let script = """
        import json, os, struct, sys, threading
        from concurrent.futures import ThreadPoolExecutor
        from pathlib import Path

        HEADER = struct.Struct("<4sB3sqI")
        gen_path = Path(\(String(reflecting: genFile.path)))
        gen = int(gen_path.read_text()) + 1 if gen_path.exists() else 1
        gen_path.write_text(str(gen))
        submitted_log = Path(\(String(reflecting: logDir.path))) / f"gen-{gen}-submitted.log"

        output_lock = threading.Lock()
        state_lock = threading.Lock()
        cond = threading.Condition(state_lock)
        held_synth = {}

        def emit_ndjson(obj):
            with output_lock:
                os.write(1, (json.dumps(obj) + "\\n").encode("utf-8"))

        def emit_binary(rid, kind, payload):
            with output_lock:
                os.write(1, HEADER.pack(b"\\x00PHB", kind, b"\\x00\\x00\\x00", rid, len(payload)) + payload)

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
            if text.startswith("auto-"):
                emit_binary(rid, 1, b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8"))
                return
            with cond:
                held_synth[text] = {"id": rid, "kind": None}
                cond.notify_all()
                while held_synth[text]["kind"] is None:
                    cond.wait(timeout=10.0)
                chosen_kind = held_synth[text]["kind"]
            if chosen_kind > 0:
                emit_binary(rid, chosen_kind, b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8"))

        def handle_docs(req):
            rid = req["id"]
            op = req["op"]
            args = req.get("args", {})
            if op == "render":
                if args["section"] == 77:
                    # Wrong binary kind=1 (synthesizeWAV) for render operation!
                    emit_binary(rid, 1, b"RIFF\\x00\\x00\\x00\\x00WAVEwrong")
                else:
                    emit_binary(rid, 2, b"\\x89PNG\\r\\n\\x1a\\nok")
            elif op == "open":
                # Also emit an unsolicited unknown-id binary frame right before the open NDJSON result
                emit_binary(999999, 1, b"RIFF\\x00\\x00\\x00\\x00WAVEignored")
                emit_ndjson({
                    "id": rid,
                    "result": {
                        "id": args["document"],
                        "path": args["path"],
                        "title": "Hybrid Binary Book",
                        "author": "Ada Lovelace",
                        "format": "epub",
                        "language": "en",
                        "sections": [],
                        "entry": {
                            "file_path": args["path"],
                            "title": "Hybrid Binary Book",
                            "author": "Ada Lovelace",
                            "format": "epub"
                        },
                        "recent": []
                    }
                })
            elif op == "chunk_selection":
                cmd = args.get("text", "")
                if cmd == "wrong-binary-on-chunk":
                    emit_binary(rid, 2, b"\\x89PNG\\r\\n\\x1a\\nwrong")
                elif cmd.startswith("release:"):
                    _, target, kind_str = cmd.split(":")
                    with cond:
                        while target not in held_synth:
                            cond.wait(timeout=5.0)
                        held_synth[target]["kind"] = int(kind_str)
                        cond.notify_all()
                    emit_ndjson({"id": rid, "result": {"texts": ["released"]}})
                else:
                    emit_ndjson({"id": rid, "result": {"texts": [f"healthy-gen-{gen}"]}})

        with ThreadPoolExecutor(max_workers=2) as speech, ThreadPoolExecutor(max_workers=1) as docs:
            for line in sys.stdin:
                req = json.loads(line)
                if req["op"] == "synthesize":
                    text = req["args"]["text"]
                    record_submitted(text)
                    ack(f"GEN{gen}:RECV:{text}")
                    speech.submit(handle_speech, req)
                else:
                    docs.submit(handle_docs, req)
        with cond:
            for item in held_synth.values():
                if item["kind"] is None:
                    item["kind"] = -1
            cond.notify_all()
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

        // 1. Per-request kind=1 on render and kind=2 on chunk_selection fail with malformedPayload without poisoning session.
        do {
            _ = try await worker.renderPage(RenderPageRequest(document: 1, section: 77, scale: 1.0))
            Issue.record("Expected malformedPayload when render receives kind=1 WAV binary frame.")
        } catch let error as ReaderError {
            guard case .malformedPayload = error else {
                Issue.record("Expected malformedPayload, got \(error)")
                return
            }
        }

        do {
            _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "wrong-binary-on-chunk"))
            Issue.record("Expected malformedPayload when chunk_selection receives binary frame.")
        } catch let error as ReaderError {
            guard case .malformedPayload = error else {
                Issue.record("Expected malformedPayload, got \(error)")
                return
            }
        }

        let stillHealthy = try await worker.chunkSelection(ChunkSelectionRequest(text: "ping"))
        #expect(stillHealthy.texts == ["healthy-gen-1"])
        let validRender = try await worker.renderPage(RenderPageRequest(document: 1, section: 1, scale: 1.0))
        #expect(Array(validRender.imageData.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // 2. Orphaned cancelled synthesis receiving valid kind=1 (synthesizeWAV) releases permit in O(1) and admits 3rd synthesis!
        let o1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "o1", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:o1", timeout: .seconds(3))
        let o2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "o2", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:o2", timeout: .seconds(3))
        let o3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "auto-o3", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "auto-o3 queued") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }

        o1.cancel()
        await #expect(throws: ReaderError.cancelled) { _ = try await o1.value }
        try await withDeadline(.seconds(2), label: "o1 orphaned transition") {
            while await worker.pendingRequestCount != 1 {
                await Task.yield()
            }
        }

        // Release cancelled o1 with valid kind=1 -> admits auto-o3 on generation 1!
        _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "release:o1:1"))
        let o3Result = try await withDeadline(.seconds(3), label: "auto-o3 admitted after orphaned binary kind=1") {
            try await o3.value
        }
        #expect(o3Result.isValidRIFFWave)
        #expect(String(decoding: o3Result.wavData.dropFirst(12), as: UTF8.self) == "auto-o3")
        #expect(await worker.isRunning)

        _ = try await worker.chunkSelection(ChunkSelectionRequest(text: "release:o2:1"))
        let o2Result = try await withDeadline(.seconds(3), label: "o2 completion") { try await o2.value }
        #expect(o2Result.isValidRIFFWave)
        #expect(await worker.outstandingSynthesisCount == 0)

        // 3. Active synthesis receiving mismatched kind=2 (renderPNG) atomically fails session WITHOUT admitting waiting 3rd!
        let a1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "a1", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:a1", timeout: .seconds(3))
        let a2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "a2", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:a2", timeout: .seconds(3))
        let a3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "never-admitted-active", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "a3 queued") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }

        _ = try? await worker.chunkSelection(ChunkSelectionRequest(text: "release:a1:2"))
        for (name, task) in [("a1", a1), ("a2", a2), ("a3", a3)] {
            try await withDeadline(.seconds(3), label: "\(name) fails on active synthesis kind=2 mismatch") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(name) to fail with malformedPayload.")
                } catch let error as ReaderError {
                    guard case .malformedPayload = error else {
                        Issue.record("Expected malformedPayload for \(name), got \(error)")
                        return
                    }
                }
            }
        }
        #expect(await worker.isRunning == false)

        // Restart into generation 2 and confirm generation 1 NEVER received `never-admitted-active`.
        try await worker.start()
        let gen1Submitted = try String(contentsOf: workspace.fileURL("gen-1-submitted.log"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(gen1Submitted == ["o1", "o2", "auto-o3", "a1", "a2"])

        // 4. Orphaned cancelled synthesis receiving mismatched kind=2 (renderPNG) in generation 2 ALSO fails session WITHOUT admitting waiting 3rd!
        let c1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "c1", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN2:RECV:c1", timeout: .seconds(3))
        let c2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "c2", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN2:RECV:c2", timeout: .seconds(3))
        let c3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "never-admitted-cancelled", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "c3 queued") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }

        c1.cancel()
        await #expect(throws: ReaderError.cancelled) { _ = try await c1.value }
        try await withDeadline(.seconds(2), label: "c1 orphaned transition") {
            while await worker.pendingRequestCount != 1 {
                await Task.yield()
            }
        }

        _ = try? await worker.chunkSelection(ChunkSelectionRequest(text: "release:c1:2"))
        for (name, task) in [("c2", c2), ("c3", c3)] {
            try await withDeadline(.seconds(3), label: "\(name) fails on orphaned synthesis kind=2 mismatch") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(name) to fail with malformedPayload.")
                } catch let error as ReaderError {
                    guard case .malformedPayload = error else {
                        Issue.record("Expected malformedPayload for \(name), got \(error)")
                        return
                    }
                }
            }
        }
        #expect(await worker.isRunning == false)

        // Restart into generation 3 and verify generation 2 NEVER received `never-admitted-cancelled`.
        try await worker.start()
        let gen2Submitted = try String(contentsOf: workspace.fileURL("gen-2-submitted.log"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(gen2Submitted == ["c1", "c2"])

        let recovered = try await worker.synthesize(SynthesizeSpeechRequest(text: "auto-recovered", voice: "Easton"))
        #expect(recovered.isValidRIFFWave)
        #expect(String(decoding: recovered.wavData.dropFirst(12), as: UTF8.self) == "auto-recovered")

        await worker.stop()
    }

    @Test("Subprocess binary header violations terminate session promptly without waiting for 20 bytes or EOF, while truncated crash binary frames report workerTerminated")
    func subprocessHeaderViolationsAndTruncatedBinaryCrashEOF() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "BinaryViolationsAndCrash")
        defer { workspace.cleanup() }

        let script = """
        import json, os, struct, sys, time

        HEADER = struct.Struct("<4sB3sqI")

        for line in sys.stdin:
            req = json.loads(line)
            rid = req["id"]
            cmd = req.get("args", {}).get("text", "")
            if cmd == "bad-magic-4b":
                # Write ONLY 4 bytes (no newline, no 20 bytes, no EOF) — Swift must fail immediately!
                os.write(1, b"\\x00BAD")
                time.sleep(5.0)
            elif cmd == "unknown-kind":
                os.write(1, HEADER.pack(b"\\x00PHB", 99, b"\\x00\\x00\\x00", rid, 32))
                time.sleep(5.0)
            elif cmd == "nonzero-reserved":
                os.write(1, HEADER.pack(b"\\x00PHB", 1, b"\\x00\\x01\\x00", rid, 32))
                time.sleep(5.0)
            elif cmd == "oversized-length":
                # 128 MiB + 1 byte header without sending payload — Swift must fail immediately!
                os.write(1, HEADER.pack(b"\\x00PHB", 2, b"\\x00\\x00\\x00", rid, 134_217_729))
                time.sleep(5.0)
            elif cmd == "crash-truncated-header":
                sys.stderr.write("fatal: crashed mid binary header\\n")
                sys.stderr.flush()
                os.write(1, b"\\x00PHB\\x01\\x00")
                os._exit(43)
            elif cmd == "crash-truncated-payload":
                sys.stderr.write("fatal: crashed mid binary payload\\n")
                sys.stderr.flush()
                os.write(1, HEADER.pack(b"\\x00PHB", 1, b"\\x00\\x00\\x00", rid, 65536) + (b"RIFF" * 64))
                os._exit(44)
            else:
                os.write(1, HEADER.pack(b"\\x00PHB", 1, b"\\x00\\x00\\x00", rid, 12 + len(cmd)) + b"RIFF\\x00\\x00\\x00\\x00WAVE" + cmd.encode("utf-8"))
        """

        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            gracefulShutdownTimeout: .milliseconds(100),
            terminateEscalationTimeout: .milliseconds(100)
        )
        let worker = ReaderWorker(configuration: config)
        defer { Task { await worker.stop() } }

        // 1. Live protocol violations must fail immediately with malformedPayload even while subprocess stays alive.
        for violationCmd in ["bad-magic-4b", "unknown-kind", "nonzero-reserved", "oversized-length"] {
            try await worker.start()
            try await withDeadline(.seconds(2), label: "prompt failure for \(violationCmd)") {
                do {
                    _ = try await worker.synthesize(SynthesizeSpeechRequest(text: violationCmd, voice: "Easton"))
                    Issue.record("Expected malformedPayload for \(violationCmd).")
                } catch let error as ReaderError {
                    guard case .malformedPayload = error else {
                        Issue.record("Expected malformedPayload for \(violationCmd), got \(error)")
                        return
                    }
                }
            }
            #expect(await worker.isRunning == false)
        }

        // 2. Truncated binary header and truncated binary payload at crash/EOF must report workerTerminated (never malformedPayload).
        for (crashCmd, expectedExit, expectedStderr) in [
            ("crash-truncated-header", "43", "crashed mid binary header"),
            ("crash-truncated-payload", "44", "crashed mid binary payload"),
        ] {
            try await worker.start()
            try await withDeadline(.seconds(3), label: "workerTerminated for \(crashCmd)") {
                do {
                    _ = try await worker.synthesize(SynthesizeSpeechRequest(text: crashCmd, voice: "Easton"))
                    Issue.record("Expected workerTerminated for \(crashCmd).")
                } catch let error as ReaderError {
                    guard case let .workerTerminated(detail) = error else {
                        Issue.record("Expected workerTerminated for \(crashCmd), got \(error)")
                        return
                    }
                    #expect(detail.contains(expectedExit) || detail.contains("exited"))
                    #expect(detail.contains(expectedStderr))
                }
            }
            #expect(await worker.isRunning == false)
        }

        // 3. Clean recovery after crash.
        try await worker.start()
        let ok = try await worker.synthesize(SynthesizeSpeechRequest(text: "recovered-binary", voice: "Easton"))
        #expect(ok.isValidRIFFWave)
        #expect(String(decoding: ok.wavData.dropFirst(12), as: UTF8.self) == "recovered-binary")

        await worker.stop()
    }

    @Test("Saturated-capacity truncated binary frame at crash EOF never admits waiting third synthesis and reports workerTerminated")
    func saturatedCapacityTruncatedBinaryFrameAtCrashEOF() async throws {
        let workspace = try TemporaryTestWorkspace(prefix: "SaturatedBinaryEOF")
        defer { workspace.cleanup() }

        let genFile = workspace.fileURL("generation.txt")
        let logDir = workspace.rootURL
        let script = """
        import json, os, struct, sys, threading
        from concurrent.futures import ThreadPoolExecutor
        from pathlib import Path

        HEADER = struct.Struct("<4sB3sqI")
        gen_path = Path(\(String(reflecting: genFile.path)))
        gen = int(gen_path.read_text()) + 1 if gen_path.exists() else 1
        gen_path.write_text(str(gen))
        submitted_log = Path(\(String(reflecting: logDir.path))) / f"gen-{gen}-submitted.log"

        output_lock = threading.Lock()
        state_lock = threading.Lock()
        synth_ids = {}
        release_event = threading.Event()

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
                payload = b"RIFF\\x00\\x00\\x00\\x00WAVE" + text.encode("utf-8")
                with output_lock:
                    os.write(1, HEADER.pack(b"\\x00PHB", 1, b"\\x00\\x00\\x00", rid, len(payload)) + payload)
                return
            release_event.wait(timeout=10.0)

        def handle_control(req):
            with state_lock:
                s1_id = synth_ids["s1"]
            with output_lock:
                # Write a truncated 20-byte header + only 16 bytes of a 4096-byte WAV payload, then crash!
                os.write(1, HEADER.pack(b"\\x00PHB", 1, b"\\x00\\x00\\x00", s1_id, 4096) + (b"RIFF" * 4))
            os._exit(55)

        with ThreadPoolExecutor(max_workers=1) as speech, ThreadPoolExecutor(max_workers=1) as docs:
            for line in sys.stdin:
                req = json.loads(line)
                if req["op"] == "synthesize":
                    text = req["args"]["text"]
                    with state_lock:
                        synth_ids[text] = req["id"]
                    record_submitted(text)
                    ack(f"GEN{gen}:RECV:{text}")
                    speech.submit(handle_speech, req)
                else:
                    docs.submit(handle_control, req)
        release_event.set()
        """

        let stderrSignal = StderrSignal()
        let config = try TestBackendFixtures.scriptWorkerConfiguration(
            script: script,
            in: workspace,
            gracefulShutdownTimeout: .milliseconds(100),
            terminateEscalationTimeout: .milliseconds(100)
        )
        let worker = ReaderWorker(configuration: config) { chunk in
            stderrSignal.append(chunk)
        }
        defer { Task { await worker.stop() } }

        try await worker.start()

        let s1 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s1", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:s1", timeout: .seconds(3))
        let s2 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s2", voice: "Easton")) }
        try await stderrSignal.waitFor("GEN1:RECV:s2", timeout: .seconds(3))
        let s3 = Task { try await worker.synthesize(SynthesizeSpeechRequest(text: "s3", voice: "Easton")) }
        try await withDeadline(.seconds(2), label: "s3 queued before truncated binary crash") {
            while await worker.queuedSynthesisWaiterCount < 1 {
                await Task.yield()
            }
        }

        _ = try? await worker.chunkSelection(ChunkSelectionRequest(text: "trigger-truncated-crash"))

        for (name, task) in [("s1", s1), ("s2", s2), ("s3", s3)] {
            try await withDeadline(.seconds(3), label: "\(name) fails with workerTerminated on truncated binary EOF") {
                do {
                    _ = try await task.value
                    Issue.record("Expected \(name) to fail with workerTerminated.")
                } catch let error as ReaderError {
                    guard case .workerTerminated = error else {
                        Issue.record("Expected workerTerminated for \(name), got \(error)")
                        return
                    }
                }
            }
        }

        #expect(await worker.isRunning == false)
        try await worker.start()

        let gen1Submitted = try String(contentsOf: workspace.fileURL("gen-1-submitted.log"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(gen1Submitted == ["s1", "s2"])

        let recovered = try await worker.synthesize(SynthesizeSpeechRequest(text: "recover-after-trunc", voice: "Easton"))
        #expect(recovered.isValidRIFFWave)
        #expect(String(decoding: recovered.wavData.dropFirst(12), as: UTF8.self) == "recover-after-trunc")

        await worker.stop()
    }
}
