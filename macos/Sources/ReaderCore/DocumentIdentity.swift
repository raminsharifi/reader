import Foundation

/// Active document revision identity passed to `open` and echoed on document-scoped operations.
public struct DocumentID: RawRepresentable, Hashable, Comparable, Codable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(integerLiteral value: Int) {
        self.rawValue = value
    }

    public var description: String {
        String(rawValue)
    }

    /// Returns the next positive document revision identifier, wrapping from `Int.max` to `1`
    /// without overflowing or colliding with the current identifier.
    public func next() -> DocumentID {
        guard rawValue >= 1, rawValue < Int.max else {
            return DocumentID(rawValue: 1)
        }
        return DocumentID(rawValue: rawValue + 1)
    }

    public static func < (lhs: DocumentID, rhs: DocumentID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(Int.self)
        guard value > 0 else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "DocumentID must be a positive integer, received \(value)."
            )
        }
        self.rawValue = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Supported standalone document formats handled by `desktop_reader.worker`.
public enum DocumentFormat: String, Hashable, Codable, Sendable, CaseIterable {
    case epub = "epub"
    case pdf = "pdf"

    public var displayName: String {
        rawValue.uppercased()
    }

    public var sectionUnitSingular: String {
        switch self {
        case .epub: "chapter"
        case .pdf: "page"
        }
    }

    public var sectionUnitPlural: String {
        switch self {
        case .epub: "chapters"
        case .pdf: "pages"
        }
    }

    /// Expected `speech_index_version` in `library_store.py` (`1` for PDF, `0` for EPUB).
    public var expectedSpeechIndexVersion: Int {
        switch self {
        case .epub: 0
        case .pdf: 1
        }
    }

    public static func inferred(fromFilePath path: String) -> DocumentFormat {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext == "pdf" ? .pdf : .epub
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let format = DocumentFormat(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported document format '\(raw)'."
            )
        }
        self = format
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Local offline OCR engine identifier returned by `detect_ocr_engines()` in `init`.
public struct OCREngine: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let macOSVision: OCREngine = "macos_vision"
    public static let tesseract: OCREngine = "tesseract"

    public var description: String {
        rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "OCR engine identifier must not be empty."
            )
        }
        self.rawValue = raw
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
