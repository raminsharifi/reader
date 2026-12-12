import Foundation

/// Typed domain errors spanning validation, worker operations, speech, playback, export, and OCR.
public enum ReaderError: Error, Hashable, Sendable, LocalizedError {
    case invalidBackendURL(String)
    case invalidModelRepository(String)
    case invalidDocumentPath(String)
    case documentChanged(expected: DocumentID?, message: String)
    case invalidPosition(ReadingPosition)
    case emptyExportText
    case emptySelection
    case emptyAudioPayload
    case invalidBase64Data(field: String)
    case malformedPayload(detail: String)
    case workerNotReady
    case workerTerminated(detail: String)
    case workerFailure(operation: WorkerOperation?, message: String)
    case speechSynthesisFailed(message: String)
    case modelConfigurationFailed(message: String)
    case playbackFailed(message: String)
    case exportFailed(message: String)
    case ocrUnavailable
    case ocrFailed(message: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .invalidBackendURL(value):
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Enter an HTTP or HTTPS speech backend URL."
            }
            return "Enter a backend URL such as https://reader.example.ts.net (received '\(value)')."
        case let .invalidModelRepository(value):
            return "Enter a Hugging Face model ID such as owner/model (received '\(value)')."
        case let .invalidDocumentPath(path):
            return "Invalid document path: '\(path)'."
        case let .documentChanged(_, message):
            return message.isEmpty ? "The document has changed." : message
        case let .invalidPosition(position):
            return "Invalid reading position (section \(position.sectionIndex), chunk \(position.chunkIndex))."
        case .emptyExportText:
            return "There is no text to export."
        case .emptySelection:
            return "Select text in the reader first."
        case .emptyAudioPayload:
            return "Could not prepare the audio for playback."
        case let .invalidBase64Data(field):
            return "Received invalid base64 data for '\(field)'."
        case let .malformedPayload(detail):
            return "Malformed worker payload: \(detail)"
        case .workerNotReady:
            return "The reader backend is not ready yet."
        case let .workerTerminated(detail):
            return detail.isEmpty
                ? "The reader backend exited. Restart the reader to reconnect."
                : detail
        case let .workerFailure(operation, message):
            if !message.isEmpty {
                return message
            }
            if let operation {
                return "The reader backend failed while running '\(operation.rawValue)'."
            }
            return "The reader backend reported an error."
        case let .speechSynthesisFailed(message):
            return message.isEmpty ? "Speech synthesis failed." : message
        case let .modelConfigurationFailed(message):
            return message.isEmpty ? "Could not configure the speech model." : message
        case let .playbackFailed(message):
            return message.isEmpty ? "Audio playback failed." : message
        case let .exportFailed(message):
            return message.isEmpty ? "Audio export failed." : message
        case .ocrUnavailable:
            return "No offline OCR engine is available."
        case let .ocrFailed(message):
            return message.isEmpty ? "Offline OCR failed." : message
        case .cancelled:
            return "The operation was cancelled."
        }
    }
}
