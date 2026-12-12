import Foundation
import ReaderCore
@testable import ReaderWorker
import Testing

@Suite("NDJSON Framing & Backend Locator")
struct NDJSONFramerAndLocatorTests {
    @Test("Handles 1-byte fragments, multi-byte UTF-8, CRLF, blank lines, and EOF trailing record")
    func incrementalFragmentedFraming() throws {
        var framer = NDJSONFramer()
        let payload =
            "{\"id\":1,\"result\":{\"text\":\"Hello — café 日本語 🎧\"}}\n"
            + "\n"
            + "{\"id\":2,\"result\":{\"ok\":true}}\r\n"
            + "{\"id\":3,\"result\":{\"trailing\":true}}"
        let rawBytes = Array(payload.utf8)

        var emitted: [Data] = []
        for byte in rawBytes {
            emitted.append(contentsOf: framer.append(Data([byte])))
        }
        #expect(emitted.count == 2)
        #expect(String(decoding: emitted[0], as: UTF8.self) == "{\"id\":1,\"result\":{\"text\":\"Hello — café 日本語 🎧\"}}")
        #expect(String(decoding: emitted[1], as: UTF8.self) == "{\"id\":2,\"result\":{\"ok\":true}}")
        #expect(framer.bufferedByteCount > 0)

        let rawTrailing = framer.finish()
        let trailing = try #require(rawTrailing)
        #expect(String(decoding: trailing, as: UTF8.self) == "{\"id\":3,\"result\":{\"trailing\":true}}")
        #expect(framer.bufferedByteCount == 0)
        let afterFinish = framer.finish()
        #expect(afterFinish == nil)
    }

    @Test("Frames a 6 MB fragmented record in linear time without retaining excess buffer")
    func largeFragmentedRecordLinearFraming() throws {
        var framer = NDJSONFramer(maxRetainedCapacity: 65_536)
        let body = String(repeating: "A", count: 6_000_000)
        let record = "{\"id\":99,\"result\":{\"blob\":\"\(body)\"}}\n"
        let bytes = Array(record.utf8)

        var framed: [Data] = []
        let chunkSize = 4_096
        var offset = 0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            while offset < bytes.count {
                let end = min(offset + chunkSize, bytes.count)
                let slice = Data(bytes[offset..<end])
                framed.append(contentsOf: framer.append(slice))
                offset = end
            }
        }

        #expect(framed.count == 1)
        #expect(framed[0].count == bytes.count - 1)
        #expect(framer.bufferedByteCount == 0)
        // Linear framing of 6 MB in 4 KB chunks should complete well under 1 second even in debug builds.
        #expect(elapsed < .seconds(2))
    }

    @Test("JSONEnvelopeValidator and JSONLineIDPeek handle whitespace, escaped keys, nested IDs, string content, and duplicate top-level keys")
    func envelopeValidatorAndIDPeekEdgeCases() {
        // 1. Valid frames that MUST extract the exact top-level integer ID.
        let validCases: [(String, Int, String)] = [
            (#"{"id": 42, "result": {}}"#, 42, "standard leading id"),
            (" \t\r\n{\n\t \"id\" \t:\r\n 7 }\r\n ", 7, "all RFC 8259 whitespace tokens"),
            (#"{"result": {"a": 1}, "id": 123}"#, 123, "reordered keys"),
            (#"{"id": 0, "result": {}}"#, 0, "zero id"),
            (#"{"id": -0, "result": {}}"#, 0, "negative zero id"),
            (#"{"id": 9223372036854775807, "result": {}}"#, Int.max, "Int.max id"),
            (#"{"id": -9223372036854775808, "result": {}}"#, Int.min, "Int.min id"),
            (#"{"\u0069d": 55, "result": {"wav": "UklGRg=="}}"#, 55, "escaped first char of id"),
            (#"{"i\u0064": 56, "result": {}}"#, 56, "escaped second char of id"),
            (#"{"\u0069\u0064": 57, "result": {}}"#, 57, "fully escaped id"),
            (#"{"\u0049d": 999, "id": 58, "result": {}}"#, 58, "case-distinct escaped Id alongside id"),
            (#"{"id": 10, "result": {"id": 999, "nested": {"id": 888}, "items": [{"id": 777}, {"\u0069d": 666}]}}"#, 10, "nested object and array ids"),
            (#"{"result": {"id": 999, "wav": "UklGRg=="}, "id": 19}"#, 19, "nested id before top-level id"),
            (#"{"id": 11, "result": {"text": "}, \"id\": 22, {\"id\": 33}"}}"#, 11, "string content mimicking id keys and braces"),
            (#"{"id": 12, "error": "failed on {\"id\": 99, \"id\": 100}"}"#, 12, "error string containing fake duplicate ids"),
            (#"{"id": 13, "result": {"text": "backslash \\\", \"id\": 99"}}"#, 13, "escaped backslash and quote inside string"),
            (#"{"\uD83D\uDE00": 1, "id": 14, "result": {"emoji": "\uD83D\uDE00"}}"#, 14, "UTF-16 surrogate pair in key and value"),
        ]
        for (json, expectedID, label) in validCases {
            let data = Data(json.utf8)
            #expect(
                JSONEnvelopeValidator.validate(data) == .valid(ValidatedEnvelopeIdentity(id: expectedID)),
                "Expected valid id \(expectedID) for \(label)"
            )
            #expect(JSONLineIDPeek.extractID(from: data) == expectedID, "Expected extractID == \(expectedID) for \(label)")
        }

        // 2. Duplicate top-level IDs (including escaped keys, unknown first ID, same value, mixed types) MUST be rejected.
        let duplicateIDCases: [(String, String)] = [
            (#"{"id": 1, "id": 2, "result": {"wav": "UklGRg=="}}"#, "adjacent conflicting duplicate ids"),
            (#"{"id": 1, "result": {"wav": "UklGRg=="}, "id": 2}"#, "trailing conflicting duplicate id"),
            (#"{"id": 99999, "id": 1, "result": {"wav": "UklGRg=="}}"#, "unknown first id followed by active id"),
            (#"{"id": 1, "id": 1, "result": {"wav": "UklGRg=="}}"#, "duplicate identical ids"),
            (#"{"id": 1, "\u0069d": 2, "result": {"wav": "UklGRg=="}}"#, "literal id + escaped \\u0069d"),
            (#"{"\u0069d": 99999, "id": 1, "result": {"wav": "UklGRg=="}}"#, "escaped unknown first id + literal id"),
            (#"{"\u0069\u0064": 1, "i\u0064": 2, "result": {"wav": "UklGRg=="}}"#, "two differently escaped id keys"),
            (#"{"id": "1", "id": 1, "result": {}}"#, "non-integer first id + integer second id"),
            (#"{"id": 1, "id": null, "result": {}}"#, "integer first id + null second id"),
            (#"{"id": 1, "id": 2.5, "result": {}}"#, "integer first id + float second id"),
            (#"{"id": 1, "result": {"text": "ends with backslash \\"}, "id": 2}"#, "escaped backslash before closing quote then duplicate id"),
        ]
        for (json, label) in duplicateIDCases {
            let data = Data(json.utf8)
            #expect(
                JSONEnvelopeValidator.validate(data) == .invalid(.duplicateID),
                "Expected .invalid(.duplicateID) for \(label)"
            )
            #expect(JSONLineIDPeek.extractID(from: data) == nil, "Expected extractID == nil for \(label)")
        }

        // 3. Duplicate top-level protocol payload keys (including escaped keys) MUST be rejected.
        let duplicateKeyCases: [(String, String, String)] = [
            (#"{"id": 1, "result": {"wav": "UklGRg=="}, "result": {"wav": "UklGRg=="}}"#, "result", "duplicate result"),
            (#"{"id": 1, "result": {"wav": "UklGRg=="}, "\u0072esult": {"wrong": 1}}"#, "result", "escaped duplicate result"),
            (#"{"id": 1, "error": "a", "\u0065rror": "b"}"#, "error", "escaped duplicate error"),
            (#"{"id": 1, "progress": null, "progress": [1, 2]}"#, "progress", "duplicate progress"),
            (#"{"id": 1, "model_progress": null, "model\u005fprogress": {"phase": "loading", "percent": -1}}"#, "model_progress", "escaped duplicate model_progress"),
        ]
        for (json, key, label) in duplicateKeyCases {
            let data = Data(json.utf8)
            #expect(
                JSONEnvelopeValidator.validate(data) == .invalid(.duplicateEnvelopeKey(key)),
                "Expected .invalid(.duplicateEnvelopeKey(\(key))) for \(label)"
            )
            #expect(JSONLineIDPeek.extractID(from: data) == nil)
        }

        // 4. Missing id, non-integer id, concatenated objects, and malformed JSON MUST be rejected.
        let malformedCases: [(String, String)] = [
            (#"{"error": "missing id"}"#, "missing id"),
            (#"{}"#, "empty object"),
            (#"{"id": "1", "result": {}}"#, "string id"),
            (#"{"id": 1.5, "result": {}}"#, "float id"),
            (#"{"id": 1.0, "result": {}}"#, "fractional zero id"),
            (#"{"id": 1e2, "result": {}}"#, "exponent id"),
            (#"{"id": null, "result": {}}"#, "null id"),
            (#"{"id": 9223372036854775808, "result": {}}"#, "Int64 overflow id"),
            (#"{"id": -9223372036854775809, "result": {}}"#, "Int64 underflow id"),
            (#"{"id": 01, "result": {}}"#, "leading zero id"),
            (#"{"id": 1, "result": {}} {"id": 2, "result": {}}"#, "concatenated objects"),
            (#"{"id": 1, "result": {},}"#, "trailing comma"),
            (#"{"id": 1, "result": {"wav": "truncated"#, "truncated string"),
            ("{\"id\": 1, \"result\": {\"wav\": \"a\nb\"}}", "unescaped control character in string"),
            (#"{"\uD800": 1, "id": 1}"#, "unpaired high surrogate in key"),
            (#"{"id": 1, "result": {"s": "\uDC00"}}"#, "unpaired low surrogate in value"),
            (#"[1, 2, 3]"#, "array root"),
            (#"not json at all"#, "non-json text"),
            ("", "empty input"),
        ]
        for (json, label) in malformedCases {
            let data = Data(json.utf8)
            if case .valid = JSONEnvelopeValidator.validate(data) {
                Issue.record("Expected invalid envelope for \(label)")
            }
            #expect(JSONLineIDPeek.extractID(from: data) == nil, "Expected nil id for \(label)")
        }
    }

    @Test("JSONEnvelopeValidator validates 6 MB payloads and detects trailing duplicate id in linear time")
    func envelopeValidatorLinearLargePayload() {
        let largeBody = String(repeating: "A", count: 6_000_000)
        let validLarge = Data("{\"id\":99,\"result\":{\"wav\":\"\(largeBody)\",\"nested\":{\"id\":123}}}".utf8)
        let duplicateLarge = Data("{\"id\":99,\"result\":{\"wav\":\"\(largeBody)\"},\"id\":100}".utf8)

        let clock = ContinuousClock()
        var validResult: JSONEnvelopeValidationResult?
        var duplicateResult: JSONEnvelopeValidationResult?
        let elapsed = clock.measure {
            validResult = JSONEnvelopeValidator.validate(validLarge)
            duplicateResult = JSONEnvelopeValidator.validate(duplicateLarge)
        }

        #expect(validResult == .valid(ValidatedEnvelopeIdentity(id: 99)))
        #expect(duplicateResult == .invalid(.duplicateID))
        // Two 6 MB single-pass linear scans must complete comfortably under 2s even in debug builds.
        #expect(elapsed < .seconds(2))
    }

    @Test("BackendLocator discovers backend independently of cwd and honors PHONON_* env vars")
    func backendLocatorResolution() throws {
        let workspace = try TemporaryTestWorkspace(prefix: "BackendLocator")
        defer { workspace.cleanup() }

        let fakeBackend = workspace.rootURL.appendingPathComponent("custom-backend", isDirectory: true)
        let desktopReaderDir = fakeBackend.appendingPathComponent("desktop_reader", isDirectory: true)
        let venvBin = fakeBackend.appendingPathComponent(".venv/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopReaderDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: venvBin, withIntermediateDirectories: true)

        try "# worker".write(
            to: desktopReaderDir.appendingPathComponent("worker.py"),
            atomically: true,
            encoding: .utf8
        )
        let fakeVenvPython = venvBin.appendingPathComponent("python")
        try "#!/bin/sh\nexit 0\n".write(to: fakeVenvPython, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeVenvPython.path)

        let overridePython = workspace.fileURL("override-python")
        try "#!/bin/sh\nexit 0\n".write(to: overridePython, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: overridePython.path)

        // 1. Respects PHONON_BACKEND_DIR, PHONON_BACKEND_PYTHON, and PHONON_LIBRARY_PATH from environment.
        let env: [String: String] = [
            "PHONON_BACKEND_DIR": fakeBackend.path,
            "PHONON_BACKEND_PYTHON": overridePython.path,
            "PHONON_LIBRARY_PATH": workspace.libraryURL.path,
        ]
        let launchFromEnv = try BackendLocator.resolveLaunch(
            configuration: WorkerConfiguration(),
            processEnvironment: env,
            searchAnchors: [URL(fileURLWithPath: "/tmp")]
        )
        #expect(launchFromEnv.backendDirectory.standardizedFileURL == fakeBackend.standardizedFileURL)
        #expect(launchFromEnv.pythonExecutable.standardizedFileURL == overridePython.standardizedFileURL)
        #expect(launchFromEnv.environment["PHONON_LIBRARY_PATH"] == workspace.libraryURL.standardizedFileURL.path)
        #expect(launchFromEnv.environment["PYTHONUNBUFFERED"] == "1")
        #expect(launchFromEnv.arguments == ["-u", "-m", "desktop_reader.worker"])

        // 2. Discovers backend upward from nested anchor even with unrelated cwd and no env vars.
        let nestedDir = workspace.rootURL
            .appendingPathComponent("repo/macos/Sources/ReaderWorker", isDirectory: true)
        let repoBackend = workspace.rootURL
            .appendingPathComponent("repo/backend/desktop_reader", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoBackend, withIntermediateDirectories: true)
        try "# worker".write(
            to: repoBackend.appendingPathComponent("worker.py"),
            atomically: true,
            encoding: .utf8
        )

        let discovered = BackendLocator.discoverBackendDirectory(
            environment: [:],
            searchAnchors: [nestedDir]
        )
        #expect(discovered?.standardizedFileURL == workspace.rootURL.appendingPathComponent("repo/backend").standardizedFileURL)

        // 3. Explicit WorkerConfiguration.libraryPath overrides inherited PHONON_LIBRARY_PATH.
        let explicitLibrary = workspace.fileURL("explicit-library.json")
        let explicitLaunch = try BackendLocator.resolveLaunch(
            configuration: WorkerConfiguration(
                backendDirectory: fakeBackend,
                libraryPath: explicitLibrary
            ),
            processEnvironment: ["PHONON_LIBRARY_PATH": "/should/be/overridden"],
            searchAnchors: []
        )
        #expect(explicitLaunch.pythonExecutable.standardizedFileURL == fakeVenvPython.standardizedFileURL)
        #expect(explicitLaunch.environment["PHONON_LIBRARY_PATH"] == explicitLibrary.standardizedFileURL.path)

        // 4. Missing python executable fails with actionable ReaderError.workerTerminated.
        do {
            _ = try BackendLocator.resolveLaunch(
                configuration: WorkerConfiguration(
                    backendDirectory: fakeBackend,
                    pythonExecutable: workspace.fileURL("does-not-exist-python")
                ),
                processEnvironment: [:]
            )
            Issue.record("Expected resolveLaunch to fail for missing Python executable.")
        } catch {
            guard case let .workerTerminated(detail) = error else {
                Issue.record("Expected workerTerminated, got \(error)")
                return
            }
            #expect(detail.contains("./setup.sh"))
        }
    }

    @Test("ProcessExitWaiter handles zero, tiny, cancelled, and exit races without losing wakeups")
    func processExitWaiterAtomicityAndCancellation() async throws {
        // 1. Zero-duration timeout on running waiter returns nil immediately.
        let zeroWaiter = ProcessExitWaiter()
        let zeroResult = try await withDeadline(.seconds(2), label: "zero timeout wait") {
            await zeroWaiter.wait(timeout: .zero)
        }
        #expect(zeroResult == nil)

        // 2. Repeated 1-nanosecond timeouts never lose expiration due to registration race.
        let tinyWaiter = ProcessExitWaiter()
        try await withDeadline(.seconds(3), label: "50x 1ns waits") {
            for _ in 0..<50 {
                let status = await tinyWaiter.wait(timeout: .nanoseconds(1))
                #expect(status == nil)
            }
        }

        // 3. Pre-cancelled and concurrently cancelled waits return nil promptly.
        let cancelWaiter = ProcessExitWaiter()
        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await cancelWaiter.wait(timeout: .seconds(30))
        }
        let preCancelResult = try await withDeadline(.seconds(2), label: "pre-cancelled exit wait") {
            await preCancelled.value
        }
        #expect(preCancelResult == nil)

        try await withDeadline(.seconds(3), label: "concurrent cancel stress") {
            for _ in 0..<25 {
                let waitingTask = Task {
                    await cancelWaiter.wait(timeout: .seconds(30))
                }
                waitingTask.cancel()
                let outcome = await waitingTask.value
                #expect(outcome == nil)
            }
        }

        // 4. markExited wakes pending waiters and immediately satisfies zero-duration waits afterward.
        let exitWaiter = ProcessExitWaiter()
        let expected = ProcessExitStatus(terminationStatus: 9, reason: .uncaughtSignal)
        let waiterTask = Task {
            await exitWaiter.wait(timeout: .seconds(30))
        }
        await Task.yield()
        exitWaiter.markExited(expected)
        let observed = try await withDeadline(.seconds(2), label: "markExited wakeup") {
            await waiterTask.value
        }
        #expect(observed == expected)
        #expect(await exitWaiter.wait(timeout: .zero) == expected)
    }

    @Test("WorkerErrorMapper classifies exact firecrawl_ocr/pdf_parser unavailable wording as ocrUnavailable")
    func ocrUnavailableExactWordingClassification() {
        let exactBackendMessage =
            "Local OCR is unavailable: neither macOS Vision (swift) nor tesseract was found on PATH."
        #expect(
            WorkerErrorMapper.mapWorkerError(
                operation: .ocr,
                message: exactBackendMessage,
                expectedDocumentID: 1
            ) == .ocrUnavailable
        )
        #expect(
            WorkerErrorMapper.mapWorkerError(
                operation: .ocr,
                message: "No offline OCR engine is available.",
                expectedDocumentID: 1
            ) == .ocrUnavailable
        )
        #expect(
            WorkerErrorMapper.mapWorkerError(
                operation: .ocr,
                message: "Local OCR failed.",
                expectedDocumentID: 1
            ) == .ocrFailed(message: "Local OCR failed.")
        )
        #expect(
            WorkerErrorMapper.mapWorkerError(
                operation: .ocr,
                message: "Tesseract OCR exited with code 1: damaged image",
                expectedDocumentID: 1
            ) == .ocrFailed(message: "Tesseract OCR exited with code 1: damaged image")
        )
    }

    @Test("WorkerErrorMapper rejects mismatched progress, ambiguous, empty, and malformed frames as non-terminal")
    func decodeResponseLineRejectsMismatchedAndAmbiguousFrames() {
        let cases: [(WorkerOperation, Int, String, String)] = [
            (.chunkSelection, 1, #"{"id":1,"progress":[1,2]}"#, "export progress on chunk_selection"),
            (.synthesize, 2, #"{"id":2,"progress":[1,2]}"#, "export progress on synthesize"),
            (.synthesize, 20, #"{"id":20,"model_progress":{"phase":"loading","percent":-1}}"#, "model_progress on synthesize"),
            (.configureSpeech, 3, #"{"id":3,"progress":[1,2]}"#, "export progress on configure_speech"),
            (.export, 4, #"{"id":4,"model_progress":{"phase":"loading","percent":-1}}"#, "model_progress on export"),
            (.chunkSelection, 5, #"{"id":5,"model_progress":{"phase":"loading","percent":-1}}"#, "model_progress on chunk_selection"),
            (.export, 6, #"{"id":6,"progress":[1,1],"result":{"path":"/tmp/out.wav"}}"#, "progress + result"),
            (.export, 7, #"{"id":7,"progress":[1,1],"error":"boom"}"#, "progress + error"),
            (.configureSpeech, 8, #"{"id":8,"model_progress":{"phase":"loading","percent":-1},"error":"boom"}"#, "model_progress + error"),
            (.chunkSelection, 9, #"{"id":9,"result":{"texts":["ok"]},"error":"boom"}"#, "result + error"),
            (.export, 10, #"{"id":10,"progress":[1,2],"model_progress":{"phase":"loading","percent":-1}}"#, "progress + model_progress"),
            (.chunkSelection, 11, #"{"id":11,"error":""}"#, "empty error"),
            (.synthesize, 110, #"{"id":110,"error":"   "}"#, "whitespace-only error on synthesize"),
            (.chunkSelection, 12, #"{"id":12}"#, "missing all payload fields"),
            (.synthesize, 13, #"{"id":13,"progress":[1,2],"result":{"wav":"!!!not-base64!!!"}}"#, "ambiguous progress + invalid base64 result"),
            (.synthesize, 14, #"{"id":14,"result":{"wav":"UklGRg=="},"error":"boom"}"#, "ambiguous result + error on synthesize"),
            (.synthesize, 15, #"{"id":15,"result":{"wrong":"shape"}}"#, "wrong synthesize result schema"),
            (.synthesize, 16, #"{"id":16,"result":{"wav":123}}"#, "non-string wav field"),
            (.synthesize, 17, #"{"id":999,"result":{"wav":"UklGRg=="}}"#, "mismatched envelope id"),
            (.synthesize, 18, #"{"id":18,"result":{"wav":"truncated"#, "truncated JSON with leading id"),
            (.synthesize, 19, #"{"id":19,"id":20,"result":{"wav":"UklGRg=="}}"#, "duplicate conflicting top-level ids"),
            (.synthesize, 20, #"{"id":20,"result":{"wav":"UklGRg=="},"id":21}"#, "trailing duplicate conflicting top-level id"),
            (.synthesize, 21, #"{"id":21,"\u0069d":22,"result":{"wav":"UklGRg=="}}"#, "escaped duplicate top-level id"),
            (.synthesize, 22, #"{"id":999,"id":22,"result":{"wav":"UklGRg=="}}"#, "unknown first id + matching second id"),
            (.synthesize, 23, #"{"id":23,"id":23,"result":{"wav":"UklGRg=="}}"#, "duplicate identical top-level id"),
            (.synthesize, 24, #"{"id":24,"result":{"wav":"UklGRg=="},"\u0072esult":{"wav":"UklGRg=="}}"#, "escaped duplicate result key"),
            (.synthesize, 25, #"{"id":25,"error":"GPU OOM","\u0065rror":"other"}"#, "escaped duplicate error key"),
        ]

        for (operation, expectedID, json, label) in cases {
            let line = Data(json.utf8)
            let decoded: DecodedWorkerMessage
            switch operation {
            case .export:
                decoded = WorkerErrorMapper.decodeResponseLine(
                    line,
                    expectedID: expectedID,
                    as: ExportAudioResult.self,
                    operation: operation,
                    expectedDocumentID: nil
                )
            case .configureSpeech:
                decoded = WorkerErrorMapper.decodeResponseLine(
                    line,
                    expectedID: expectedID,
                    as: ConfigureSpeechResult.self,
                    operation: operation,
                    expectedDocumentID: nil
                )
            case .synthesize:
                decoded = WorkerErrorMapper.decodeResponseLine(
                    line,
                    expectedID: expectedID,
                    as: SynthesizeSpeechResult.self,
                    operation: operation,
                    expectedDocumentID: nil
                )
            default:
                decoded = WorkerErrorMapper.decodeResponseLine(
                    line,
                    expectedID: expectedID,
                    as: ChunkSelectionResult.self,
                    operation: operation,
                    expectedDocumentID: nil
                )
            }

            guard case let .nonTerminalMalformed(.malformedPayload(detail)) = decoded else {
                Issue.record("Expected nonTerminalMalformed(.malformedPayload) for \(label), got \(decoded)")
                continue
            }
            #expect(!detail.isEmpty)
        }

        // Valid unambiguous terminal failures on synthesize classify as terminalFailure.
        let synthErrorDecoded = WorkerErrorMapper.decodeResponseLine(
            Data(#"{"id":50,"error":"GPU OOM"}"#.utf8),
            expectedID: 50,
            as: SynthesizeSpeechResult.self,
            operation: .synthesize,
            expectedDocumentID: nil
        )
        guard case .terminalFailure(.speechSynthesisFailed(message: "GPU OOM")) = synthErrorDecoded else {
            Issue.record("Expected terminalFailure(speechSynthesisFailed), got \(synthErrorDecoded)")
            return
        }

        let synthBadBase64Decoded = WorkerErrorMapper.decodeResponseLine(
            Data(#"{"id":51,"result":{"wav":"!!!not-base64!!!"}}"#.utf8),
            expectedID: 51,
            as: SynthesizeSpeechResult.self,
            operation: .synthesize,
            expectedDocumentID: nil
        )
        guard case .terminalFailure(.invalidBase64Data(field: "wav")) = synthBadBase64Decoded else {
            Issue.record("Expected terminalFailure(invalidBase64Data), got \(synthBadBase64Decoded)")
            return
        }

        // Valid escaped top-level id, whitespace, nested id, and string content containing "id" succeed cleanly.
        let validEdgePayloads: [(Int, String, String)] = [
            (52, #"{"\u0069d": 52, "result": {"wav": "UklGRg=="}}"#, "single escaped id"),
            (53, " \t{\n \"id\" : 53 , \"result\" : { \"id\" : 999 , \"wav\" : \"UklGRg==\" } }\r\n ", "whitespace and nested id"),
            (54, #"{"result": {"wav": "UklGRg==", "note": "}, \"id\": 999"}, "id": 54}"#, "reordered key and fake id inside string"),
        ]
        for (expectedID, json, label) in validEdgePayloads {
            let decoded = WorkerErrorMapper.decodeResponseLine(
                Data(json.utf8),
                expectedID: expectedID,
                as: SynthesizeSpeechResult.self,
                operation: .synthesize,
                expectedDocumentID: nil
            )
            guard case .result = decoded else {
                Issue.record("Expected .result for valid \(label), got \(decoded)")
                return
            }
        }
    }

    @Test("validateOrphanedSynthesisTerminal accepts only unambiguous terminal result or error frames")
    func validateOrphanedSynthesisTerminalStrictness() {
        // Valid unambiguous terminal frames (including unverified base64 string without decoding WAV bytes).
        let validCases: [(Int, String)] = [
            (1, #"{"id":1,"result":{"wav":"UklGRg=="}}"#),
            (2, #"{"id":2,"result":{"wav":""}}"#),
            (3, #"{"id":3,"result":{"wav":"!!!not-base64!!!"}}"#),
            (4, #"{"id":4,"error":"GPU OOM"}"#),
            (5, #"{"\u0069d": 5, "result": {"id": 999, "wav": "UklGRg=="}}"#),
            (6, #"{"id": 6, "error": "failed parsing {\"id\": 7, \"id\": 8}"}"#),
            (7, " \t{\n \"result\" : { \"wav\" : \"UklGRg==\" } , \"id\" : 7 }\r\n "),
        ]
        for (id, json) in validCases {
            let violation = WorkerErrorMapper.validateOrphanedSynthesisTerminal(Data(json.utf8), expectedID: id)
            #expect(violation == nil, "Expected valid terminal for \(json), got \(String(describing: violation))")
        }

        // Invalid / non-terminal / ambiguous frames must all return malformedPayload.
        let invalidCases: [(Int, String, String)] = [
            (1, #"{"id":1,"progress":[1,2]}"#, "progress-only"),
            (2, #"{"id":2,"model_progress":{"phase":"loading","percent":-1}}"#, "model_progress-only"),
            (3, #"{"id":3,"progress":[1,2],"result":{"wav":"UklGRg=="}}"#, "progress + result"),
            (4, #"{"id":4,"model_progress":{"phase":"loading","percent":-1},"result":{"wav":"UklGRg=="}}"#, "model_progress + result"),
            (5, #"{"id":5,"result":{"wav":"UklGRg=="},"error":"boom"}"#, "result + error"),
            (6, #"{"id":6,"progress":[1,2],"error":"boom"}"#, "progress + error"),
            (7, #"{"id":7}"#, "empty envelope"),
            (8, #"{"id":8,"result":null}"#, "null result"),
            (9, #"{"id":9,"error":""}"#, "empty error"),
            (10, #"{"id":10,"error":"   "}"#, "whitespace error"),
            (11, #"{"id":11,"error":123}"#, "non-string error"),
            (12, #"{"id":12,"result":{}}"#, "missing wav key"),
            (13, #"{"id":13,"result":{"wav":42}}"#, "non-string wav"),
            (14, #"{"id":14,"result":"not-an-object"}"#, "non-object result"),
            (15, #"{"id":99,"result":{"wav":"UklGRg=="}}"#, "mismatched id"),
            (16, #"{"id":16,"result":{"wav":"truncated"#, "truncated json"),
            (17, #"{"id":17,"id":18,"result":{"wav":"UklGRg=="}}"#, "duplicate conflicting ids"),
            (18, #"{"id":18,"result":{"wav":"UklGRg=="},"id":19}"#, "trailing duplicate conflicting id"),
            (19, #"{"id":19,"\u0069d":20,"result":{"wav":"UklGRg=="}}"#, "escaped duplicate id"),
            (20, #"{"id":999,"id":20,"result":{"wav":"UklGRg=="}}"#, "unknown first id + expected second id"),
            (21, #"{"id":21,"id":21,"result":{"wav":"UklGRg=="}}"#, "duplicate identical id"),
            (22, #"{"id":22,"result":{"wav":"UklGRg=="},"\u0072esult":{"wav":"UklGRg=="}}"#, "escaped duplicate result"),
            (23, #"{"id":23,"error":"GPU OOM","error":"other"}"#, "duplicate error"),
        ]
        for (id, json, label) in invalidCases {
            let violation = WorkerErrorMapper.validateOrphanedSynthesisTerminal(Data(json.utf8), expectedID: id)
            guard case let .malformedPayload(detail) = violation else {
                Issue.record("Expected malformedPayload for orphaned \(label), got \(String(describing: violation))")
                continue
            }
            #expect(!detail.isEmpty)
        }
    }

    @Test("PipeDescriptorConfiguration surfaces fcntl failures on invalid file descriptors")
    func pipeDescriptorConfigurationReportsFailures() {
        for disableSIGPIPE in [true, false] {
            do {
                try PipeDescriptorConfiguration.configureNonBlocking(
                    fileDescriptor: -1,
                    disableSIGPIPE: disableSIGPIPE
                )
                Issue.record("Expected PipeDescriptorConfiguration to throw for invalid fd -1.")
            } catch {
                guard case let .workerTerminated(detail) = error else {
                    Issue.record("Expected workerTerminated, got \(error)")
                    return
                }
                #expect(detail.contains("errno \(EBADF)"))
            }
        }
    }

    @Test("StdoutBackpressureController and PipeStreamReader pause and resume without losing bytes")
    func boundedStdoutBackpressurePauseAndResume() async throws {
        // 1. Unit check on event and byte watermarks.
        let controller = StdoutBackpressureController(
            thresholds: StdoutBackpressureThresholds(
                highWaterEvents: 4,
                lowWaterEvents: 2,
                highWaterBytes: 1_000,
                lowWaterBytes: 400
            )
        )
        #expect(controller.willYield(eventCount: 2, byteCount: 200) == true)
        #expect(controller.willYield(eventCount: 2, byteCount: 200) == false) // hits highWaterEvents=4
        #expect(controller.didConsume(byteCount: 100) == false) // 3 events > lowWaterEvents=2
        #expect(controller.didConsume(byteCount: 100) == true)  // 2 events <= 2, 200 bytes <= 400
        #expect(controller.willYield(eventCount: 1, byteCount: 1_200) == false) // hits highWaterBytes
        #expect(controller.didConsume(byteCount: 900) == false) // 500 bytes > 400
        #expect(controller.didConsume(byteCount: 200) == true)  // 300 bytes <= 400

        // 2. Live PipeStreamReader pause/resume over a real OS pipe delivering 200 lines with zero loss.
        let pipe = Pipe()
        let lineCount = 200
        let bp = StdoutBackpressureController(
            thresholds: StdoutBackpressureThresholds(
                highWaterEvents: 8,
                lowWaterEvents: 2,
                highWaterBytes: 4_096,
                lowWaterBytes: 1_024
            )
        )
        let framerBox = SerialNDJSONFramerBox()
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let reader = try PipeStreamReader(
            fileHandle: pipe.fileHandleForReading,
            label: "test.backpressure.reader",
            onChunk: { bytes in
                let lines = framerBox.append(bytes)
                guard !lines.isEmpty else { return true }
                let totalBytes = lines.reduce(0) { $0 + $1.count }
                let shouldContinue = bp.willYield(eventCount: lines.count, byteCount: totalBytes)
                for line in lines {
                    continuation.yield(line)
                }
                return shouldContinue
            },
            onEOF: { _ in
                if let trailing = framerBox.finish() {
                    continuation.yield(trailing)
                }
                continuation.finish()
            }
        )
        reader.start()

        let writerTask = Task.detached(priority: .userInitiated) {
            for index in 0..<lineCount {
                let line = Data("{\"id\":\(index),\"payload\":\"\(String(repeating: "x", count: 256))\"}\n".utf8)
                try pipe.fileHandleForWriting.write(contentsOf: line)
            }
            try pipe.fileHandleForWriting.close()
        }

        let received = try await withDeadline(.seconds(3), label: "backpressure pipe drain") {
            var collected: [Data] = []
            for await line in stream {
                if bp.didConsume(byteCount: line.count) {
                    reader.resumeReading()
                }
                collected.append(line)
            }
            return collected
        }
        try await writerTask.value
        reader.cancel()

        #expect(received.count == lineCount)
        #expect(JSONLineIDPeek.extractID(from: received[0]) == 0)
        #expect(JSONLineIDPeek.extractID(from: received[lineCount - 1]) == lineCount - 1)
    }
}
