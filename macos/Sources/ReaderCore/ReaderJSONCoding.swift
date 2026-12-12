import Foundation

/// Canonical JSON encoder/decoder factories and wire-format parsing utilities for ``ReaderCore``.
public enum ReaderJSON: Sendable {
    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    public static func makeEncoder(sortedKeys: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        if sortedKeys {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }
}

/// Thread-safe ISO-8601 timestamp parser supporting Python `datetime.isoformat()` strings.
public enum ISO8601TimestampParser: Sendable {
    public static func parse(_ rawValue: String) -> Date? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
            return parsed
        }
        if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(trimmed) {
            return parsed
        }

        // Python's `library_store.py` treats naive ISO timestamps as UTC.
        if !hasTimeZoneDesignator(trimmed) {
            let utcValue = trimmed + "Z"
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(utcValue) {
                return parsed
            }
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(utcValue) {
                return parsed
            }
        }

        return nil
    }

    private static func hasTimeZoneDesignator(_ value: String) -> Bool {
        if value.hasSuffix("Z") || value.hasSuffix("z") {
            return true
        }
        guard let timeSeparatorIndex = value.firstIndex(where: { $0 == "T" || $0 == "t" || $0 == " " }) else {
            return false
        }
        let timePortion = value[timeSeparatorIndex...]
        return timePortion.contains("+") || timePortion.contains("-")
    }
}

enum WireBase64Coding {
    static func decode(
        _ encoded: String,
        field: String,
        codingPath: [any CodingKey]
    ) throws -> Data {
        if encoded.isEmpty {
            return Data()
        }
        guard let decoded = Data(base64Encoded: encoded) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Invalid base64 payload in field '\(field)'."
                )
            )
        }
        return decoded
    }

    static func encode(_ data: Data?) -> String {
        guard let data, !data.isEmpty else {
            return ""
        }
        return data.base64EncodedString()
    }
}

struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

enum EmptyObjectSpeechModelCoding {
    static func decodeIfPresent<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> SpeechModel? {
        guard container.contains(key) else {
            return nil
        }
        if try container.decodeNil(forKey: key) {
            return nil
        }
        let nested = try container.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key)
        if nested.allKeys.isEmpty {
            return nil
        }
        return try container.decode(SpeechModel.self, forKey: key)
    }

    static func encode<K: CodingKey>(
        _ model: SpeechModel?,
        to container: inout KeyedEncodingContainer<K>,
        forKey key: K
    ) throws {
        if let model {
            try container.encode(model, forKey: key)
        } else {
            try container.encode([String: String](), forKey: key)
        }
    }
}

private struct LossyDecodableElement<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: any Decoder) throws {
        do {
            self.value = try Element(from: decoder)
        } catch {
            self.value = nil
        }
    }
}

enum LossyArrayCoding {
    static func decode<Element: Decodable, K: CodingKey>(
        _ type: Element.Type,
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> [Element] {
        let elements = try container.decode([LossyDecodableElement<Element>].self, forKey: key)
        return elements.compactMap(\.value)
    }

    static func decodeIfPresent<Element: Decodable, K: CodingKey>(
        _ type: Element.Type,
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> [Element]? {
        guard let elements = try container.decodeIfPresent([LossyDecodableElement<Element>].self, forKey: key) else {
            return nil
        }
        return elements.compactMap(\.value)
    }
}
