import Foundation
import ReaderCore

/// Outgoing NDJSON request frame matching `desktop_reader.worker.main()`.
struct WorkerRequestEnvelope<Args: Encodable>: Encodable {
    let id: Int
    let op: WorkerOperation
    let args: Args
}

/// Outcome of off-main decoding of a single NDJSON protocol message.
enum DecodedWorkerMessage: Sendable {
    case exportProgress(ExportProgress)
    case modelProgress(ModelConfigurationProgress)
    case result(any Sendable)
    /// An identifiable, unambiguous terminal failure (`error` string or valid terminal `result`
    /// envelope whose payload failed inner validation such as `invalidBase64Data`).
    case terminalFailure(ReaderError)
    /// A malformed, progress-only, ambiguous, or structurally invalid frame where terminal
    /// completion of the worker operation cannot be established.
    case nonTerminalMalformed(ReaderError)
}

/// Maps worker wire errors and coding errors into typed ``ReaderError`` cases.
enum WorkerErrorMapper: Sendable {
    static func mapWorkerError(
        operation: WorkerOperation,
        message: String,
        expectedDocumentID: DocumentID?
    ) -> ReaderError {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()

        if isDocumentScoped(operation), lowered.contains("document has changed") {
            return .documentChanged(expected: expectedDocumentID, message: trimmed)
        }

        switch operation {
        case .synthesize:
            return .speechSynthesisFailed(message: trimmed)
        case .configureSpeech:
            return .modelConfigurationFailed(message: trimmed)
        case .export:
            if lowered.contains("no text to export") {
                return .emptyExportText
            }
            return .exportFailed(message: trimmed)
        case .ocr:
            if lowered.contains("local ocr is unavailable")
                || lowered.contains("offline ocr is unavailable")
                || lowered.contains("ocr is unavailable")
                || lowered.contains("no offline ocr")
                || lowered.contains("no local ocr")
                || (lowered.contains("ocr engine") && (lowered.contains("not available") || lowered.contains("unavailable")))
            {
                return .ocrUnavailable
            }
            return .ocrFailed(message: trimmed)
        default:
            return .workerFailure(operation: operation, message: trimmed)
        }
    }

    static func mapDecodingError(_ error: any Error, operation: WorkerOperation) -> ReaderError {
        if let readerError = error as? ReaderError {
            return readerError
        }
        if let decodingError = error as? DecodingError {
            if let invalidBase64Field = extractInvalidBase64Field(from: decodingError) {
                return .invalidBase64Data(field: invalidBase64Field)
            }
            return .malformedPayload(detail: "\(operation.rawValue): \(describeDecodingError(decodingError))")
        }
        return .malformedPayload(detail: "\(operation.rawValue): \(error.localizedDescription)")
    }

    static func mapEncodingError(_ error: any Error, operation: WorkerOperation) -> ReaderError {
        if let readerError = error as? ReaderError {
            return readerError
        }
        return .malformedPayload(detail: "Failed to encode '\(operation.rawValue)' request: \(error.localizedDescription)")
    }

    static func encodeRequestLine<Args: Encodable>(
        id: Int,
        operation: WorkerOperation,
        args: Args
    ) throws(ReaderError) -> Data {
        let encoder = ReaderJSON.makeEncoder()
        var data: Data
        do {
            data = try encoder.encode(WorkerRequestEnvelope(id: id, op: operation, args: args))
        } catch {
            throw mapEncodingError(error, operation: operation)
        }
        // NDJSON requires one compact JSON object per line with no raw line breaks.
        if data.contains(0x0A) || data.contains(0x0D) {
            throw .malformedPayload(detail: "Encoded '\(operation.rawValue)' request contained an unescaped line break.")
        }
        data.append(0x0A)
        return data
    }

    private enum EnvelopeCodingKeys: String, CodingKey {
        case id
        case result
        case error
        case progress
        case modelProgress = "model_progress"
    }

    private struct ValidatedResponseEnvelope<Payload: Decodable & Sendable>: Decodable {
        enum Kind: Sendable {
            case exportProgress(ExportProgress)
            case modelProgress(ModelConfigurationProgress)
            case result(Payload)
            case error(String)
            case invalidBase64(String)
            case malformed(String)
        }

        let id: Int
        let kind: Kind

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: EnvelopeCodingKeys.self)
            let id = try container.decode(Int.self, forKey: .id)
            self.id = id

            let hasProgress = try container.contains(.progress) && !container.decodeNil(forKey: .progress)
            let hasModelProgress = try container.contains(.modelProgress) && !container.decodeNil(forKey: .modelProgress)
            let hasError = try container.contains(.error) && !container.decodeNil(forKey: .error)
            let hasResult = try container.contains(.result) && !container.decodeNil(forKey: .result)

            let fieldCount = (hasProgress ? 1 : 0)
                + (hasModelProgress ? 1 : 0)
                + (hasError ? 1 : 0)
                + (hasResult ? 1 : 0)

            if fieldCount == 0 {
                self.kind = .malformed("omitted 'result', 'error', and progress fields.")
                return
            }
            if fieldCount > 1 {
                self.kind = .malformed("contained ambiguous progress/terminal fields.")
                return
            }

            if hasProgress {
                let progress = try container.decode(ExportProgress.self, forKey: .progress)
                self.kind = .exportProgress(progress)
                return
            }
            if hasModelProgress {
                let modelProgress = try container.decode(ModelConfigurationProgress.self, forKey: .modelProgress)
                self.kind = .modelProgress(modelProgress)
                return
            }
            if hasError {
                let errorMessage = try container.decode(String.self, forKey: .error)
                self.kind = .error(errorMessage)
                return
            }

            do {
                let payload = try container.decode(Payload.self, forKey: .result)
                self.kind = .result(payload)
            } catch let decodingError as DecodingError {
                if let field = WorkerErrorMapper.extractInvalidBase64Field(from: decodingError) {
                    self.kind = .invalidBase64(field)
                } else {
                    throw decodingError
                }
            }
        }
    }

    private struct OrphanedSynthesisResultPayload: Decodable, Sendable {
        let wav: String
    }

    /// Decodes a validated `\0PHB` binary payload frame directly into the typed operation result
    /// without JSON or Base64 decoding overhead, or rejects kind/operation mismatches.
    static func decodeBinaryFrame(
        id: Int,
        kind: WorkerBinaryFrameKind,
        payload: Data,
        operation: WorkerOperation
    ) -> DecodedWorkerMessage {
        switch (kind, operation) {
        case (.synthesizeWAV, .synthesize):
            return .result(SynthesizeSpeechResult(wavData: payload))
        case (.renderPNG, .render):
            return .result(RenderPageResult(imageData: payload))
        default:
            return .nonTerminalMalformed(
                .malformedPayload(
                    detail: "Worker binary reply kind '\(kind.wireLabel)' did not match operation '\(operation.rawValue)' (id \(id))."
                )
            )
        }
    }

    static func decodeResponseLine<Payload: Decodable & Sendable>(
        _ line: Data,
        expectedID: Int? = nil,
        as _: Payload.Type,
        operation: WorkerOperation,
        expectedDocumentID: DocumentID?,
        prevalidatedEnvelope: ValidatedEnvelopeIdentity? = nil
    ) -> DecodedWorkerMessage {
        let validatedIdentity: ValidatedEnvelopeIdentity
        if let prevalidatedEnvelope {
            validatedIdentity = prevalidatedEnvelope
        } else {
            switch JSONEnvelopeValidator.validate(line) {
            case let .valid(identity):
                validatedIdentity = identity
            case let .invalid(failure):
                return .nonTerminalMalformed(
                    .malformedPayload(
                        detail: "Worker reply for '\(operation.rawValue)' \(failure.protocolDetail)"
                    )
                )
            }
        }

        if let expectedID, validatedIdentity.id != expectedID {
            return .nonTerminalMalformed(
                .malformedPayload(
                    detail: "Worker reply for '\(operation.rawValue)' had mismatched id \(validatedIdentity.id) (expected \(expectedID))."
                )
            )
        }

        let decoder = ReaderJSON.makeDecoder()
        do {
            let envelope = try decoder.decode(ValidatedResponseEnvelope<Payload>.self, from: line)
            guard envelope.id == validatedIdentity.id else {
                return .nonTerminalMalformed(
                    .malformedPayload(
                        detail: "Worker reply for '\(operation.rawValue)' had conflicting decoded id \(envelope.id) (validated \(validatedIdentity.id))."
                    )
                )
            }

            switch envelope.kind {
            case let .malformed(reason):
                return .nonTerminalMalformed(
                    .malformedPayload(
                        detail: "Worker reply for '\(operation.rawValue)' (id \(envelope.id)) \(reason)"
                    )
                )
            case let .exportProgress(progress):
                guard operation == .export else {
                    return .nonTerminalMalformed(
                        .malformedPayload(
                            detail: "Unexpected export 'progress' frame for '\(operation.rawValue)' (id \(envelope.id))."
                        )
                    )
                }
                return .exportProgress(progress)
            case let .modelProgress(modelProgress):
                guard operation == .configureSpeech else {
                    return .nonTerminalMalformed(
                        .malformedPayload(
                            detail: "Unexpected 'model_progress' frame for '\(operation.rawValue)' (id \(envelope.id))."
                        )
                    )
                }
                return .modelProgress(modelProgress)
            case let .error(errorMessage):
                guard !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .nonTerminalMalformed(
                        .malformedPayload(
                            detail: "Worker reply for '\(operation.rawValue)' (id \(envelope.id)) contained an empty 'error' message."
                        )
                    )
                }
                return .terminalFailure(
                    mapWorkerError(
                        operation: operation,
                        message: errorMessage,
                        expectedDocumentID: expectedDocumentID
                    )
                )
            case let .invalidBase64(field):
                return .terminalFailure(.invalidBase64Data(field: field))
            case let .result(payload):
                return .result(payload)
            }
        } catch {
            return .nonTerminalMalformed(mapDecodingError(error, operation: operation))
        }
    }

    /// Strict terminal validation for a reply belonging to an already-cancelled synthesis request.
    ///
    /// Shares the exact same envelope identity and payload validation path as active requests via
    /// ``decodeResponseLine(_:expectedID:as:operation:expectedDocumentID:prevalidatedEnvelope:)``
    /// while validating `{"wav": "<string>"}` without base64-decoding discarded WAV bytes.
    /// Returns `nil` only when `line` is an identifiable, unambiguous terminal `synthesize` result
    /// or non-empty terminal error; returns ``ReaderError/malformedPayload(detail:)`` otherwise.
    static func validateOrphanedSynthesisTerminal(
        _ line: Data,
        expectedID: Int,
        prevalidatedEnvelope: ValidatedEnvelopeIdentity? = nil
    ) -> ReaderError? {
        switch decodeResponseLine(
            line,
            expectedID: expectedID,
            as: OrphanedSynthesisResultPayload.self,
            operation: .synthesize,
            expectedDocumentID: nil,
            prevalidatedEnvelope: prevalidatedEnvelope
        ) {
        case .result, .terminalFailure:
            return nil
        case let .nonTerminalMalformed(error):
            return error
        case .exportProgress, .modelProgress:
            return .malformedPayload(
                detail: "Unexpected progress frame for cancelled 'synthesize' (id \(expectedID))."
            )
        }
    }

    private static func isDocumentScoped(_ operation: WorkerOperation) -> Bool {
        switch operation {
        case .bookmark, .removeBookmark, .search, .render, .ocr:
            true
        default:
            false
        }
    }

    private static func extractInvalidBase64Field(from error: DecodingError) -> String? {
        guard case let .dataCorrupted(context) = error else {
            return nil
        }
        let desc = context.debugDescription
        guard desc.contains("Invalid base64 payload") else {
            return nil
        }
        if let field = context.codingPath.last?.stringValue, !field.isEmpty {
            return field
        }
        return "base64"
    }

    private static func describeDecodingError(_ error: DecodingError) -> String {
        switch error {
        case let .dataCorrupted(context):
            return formatContext(context, prefix: "data corrupted")
        case let .keyNotFound(key, context):
            return formatContext(context, prefix: "missing key '\(key.stringValue)'")
        case let .typeMismatch(type, context):
            return formatContext(context, prefix: "type mismatch for \(type)")
        case let .valueNotFound(type, context):
            return formatContext(context, prefix: "missing value for \(type)")
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func formatContext(_ context: DecodingError.Context, prefix: String) -> String {
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        let location = path.isEmpty ? "" : " at '\(path)'"
        return "\(prefix)\(location): \(context.debugDescription)"
    }
}
