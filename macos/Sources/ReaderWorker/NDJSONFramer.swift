import Darwin
import Foundation
import ReaderCore

/// Linear-time incremental NDJSON line framer that handles arbitrarily fragmented
/// and multi-megabyte pipe reads without quadratic rescanning or prefix shifting.
struct NDJSONFramer: Sendable {
    private static let newlineByte: UInt8 = 0x0A
    private static let carriageReturnByte: UInt8 = 0x0D
    private static let compactionThresholdBytes = 65_536

    private let maxRetainedCapacity: Int
    private var buffer: [UInt8] = []
    private var readOffset = 0
    private var scanOffset = 0

    init(maxRetainedCapacity: Int = 65_536) {
        self.maxRetainedCapacity = max(4_096, maxRetainedCapacity)
    }

    var bufferedByteCount: Int {
        buffer.count - readOffset
    }

    /// Appends a chunk of raw bytes and returns every complete non-empty line framed so far.
    mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        return chunk.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return append(bytes)
        }
    }

    /// Appends raw bytes from a read buffer and returns every complete non-empty line framed so far.
    mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) -> [Data] {
        guard !bytes.isEmpty else { return [] }
        buffer.append(contentsOf: bytes)

        var lines: [Data] = []
        let totalCount = buffer.count

        while scanOffset < totalCount {
            let foundIndex: Int? = buffer.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return nil }
                let searchStart = base.advanced(by: scanOffset)
                let searchLength = totalCount - scanOffset
                guard let match = Darwin.memchr(searchStart, Int32(Self.newlineByte), searchLength) else {
                    return nil
                }
                return base.distance(to: match.assumingMemoryBound(to: UInt8.self))
            }

            guard let newlineIndex = foundIndex else {
                scanOffset = totalCount
                break
            }

            var lineEnd = newlineIndex
            if lineEnd > readOffset && buffer[lineEnd - 1] == Self.carriageReturnByte {
                lineEnd -= 1
            }
            if lineEnd > readOffset {
                lines.append(Data(buffer[readOffset..<lineEnd]))
            }

            readOffset = newlineIndex + 1
            scanOffset = newlineIndex + 1
        }

        compactIfNeeded()
        return lines
    }

    /// Flushes any trailing unterminated bytes remaining at EOF and resets internal storage.
    mutating func finish() -> Data? {
        defer {
            buffer.removeAll(keepingCapacity: false)
            readOffset = 0
            scanOffset = 0
        }
        guard readOffset < buffer.count else {
            return nil
        }
        var lineEnd = buffer.count
        if lineEnd > readOffset && buffer[lineEnd - 1] == Self.carriageReturnByte {
            lineEnd -= 1
        }
        guard lineEnd > readOffset else {
            return nil
        }
        return Data(buffer[readOffset..<lineEnd])
    }

    private mutating func compactIfNeeded() {
        if readOffset == buffer.count {
            let keepCapacity = buffer.capacity <= maxRetainedCapacity
            buffer.removeAll(keepingCapacity: keepCapacity)
            readOffset = 0
            scanOffset = 0
            return
        }

        if readOffset >= Self.compactionThresholdBytes && readOffset * 2 >= buffer.count {
            buffer.removeFirst(readOffset)
            scanOffset -= readOffset
            readOffset = 0
        }
    }
}

/// Binary payload kind carried by a `\0PHB` length-prefixed stdout frame.
enum WorkerBinaryFrameKind: UInt8, Hashable, Sendable {
    /// Raw WAV audio bytes for a `synthesize` response (`SynthesizeSpeechResult`).
    case synthesizeWAV = 1
    /// Raw PNG image bytes for a `render` response (`RenderPageResult`).
    case renderPNG = 2

    var wireLabel: String {
        switch self {
        case .synthesizeWAV:
            return "synthesize_wav(1)"
        case .renderPNG:
            return "render_png(2)"
        }
    }
}

/// Complete stdout protocol frame or framing-level protocol violation produced by ``WorkerStreamFramer``.
enum WorkerStdoutFrame: Hashable, Sendable {
    case ndjsonLine(Data)
    case binaryFrame(id: Int, kind: WorkerBinaryFrameKind, payload: Data)
    case protocolViolation(detail: String)

    /// Byte count accounted against ``StdoutBackpressureController`` watermarks.
    var accountedByteCount: Int {
        switch self {
        case let .ndjsonLine(line):
            return line.count
        case let .binaryFrame(_, _, payload):
            return WorkerStreamFramer.binaryHeaderSize + payload.count
        case .protocolViolation:
            return 0
        }
    }
}

/// Trailing bytes remaining in ``WorkerStreamFramer`` when `stdout` reaches EOF.
enum WorkerStreamTrailingEOF: Hashable, Sendable {
    case none
    case ndjsonFragment(Data)
    case truncatedBinaryFrame(bufferedByteCount: Int)
}

/// Linear-time incremental hybrid stream framer for interleaved NDJSON lines and `\0PHB`
/// length-prefixed binary frames (`synthesize` WAV and `render` PNG payloads).
struct WorkerStreamFramer: Sendable {
    static let binaryMagic: (UInt8, UInt8, UInt8, UInt8) = (0x00, 0x50, 0x48, 0x42) // "\0PHB"
    static let binaryMagicCount = 4
    static let binaryHeaderSize = 20
    static let maxBinaryPayloadBytes: UInt32 = 134_217_728 // 128 MiB

    private static let newlineByte: UInt8 = 0x0A
    private static let carriageReturnByte: UInt8 = 0x0D
    private static let compactionThresholdBytes = 65_536

    private struct ParsedBinaryHeader: Sendable {
        let kind: WorkerBinaryFrameKind
        let requestID: Int
        let payloadLength: Int
    }

    private let maxRetainedCapacity: Int
    private var buffer: [UInt8] = []
    private var readOffset = 0
    private var scanOffset = 0
    private var parsedBinaryHeader: ParsedBinaryHeader?
    private var didEncounterProtocolViolation = false

    init(maxRetainedCapacity: Int = 65_536) {
        self.maxRetainedCapacity = max(4_096, maxRetainedCapacity)
    }

    var bufferedByteCount: Int {
        buffer.count - readOffset
    }

    /// Appends a chunk of raw bytes and returns every complete NDJSON or `\0PHB` binary frame parsed so far.
    mutating func append(_ chunk: Data) -> [WorkerStdoutFrame] {
        guard !chunk.isEmpty, !didEncounterProtocolViolation else { return [] }
        return chunk.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return append(bytes)
        }
    }

    /// Appends raw bytes from a read buffer and returns every complete NDJSON or `\0PHB` binary frame parsed so far.
    mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) -> [WorkerStdoutFrame] {
        guard !bytes.isEmpty, !didEncounterProtocolViolation else { return [] }
        buffer.append(contentsOf: bytes)

        var frames: [WorkerStdoutFrame] = []
        let totalCount = buffer.count

        while readOffset < totalCount {
            // Skip leading '\n' or '\r' delimiter bytes between frames before checking for '\0PHB'.
            if parsedBinaryHeader == nil && scanOffset == readOffset {
                while readOffset < totalCount
                    && (buffer[readOffset] == Self.newlineByte || buffer[readOffset] == Self.carriageReturnByte)
                {
                    readOffset += 1
                }
                scanOffset = readOffset
                if readOffset >= totalCount {
                    break
                }
            }

            if buffer[readOffset] == Self.binaryMagic.0 {
                let available = totalCount - readOffset

                if parsedBinaryHeader == nil {
                    guard available >= Self.binaryMagicCount else {
                        break
                    }
                    let b1 = buffer[readOffset + 1]
                    let b2 = buffer[readOffset + 2]
                    let b3 = buffer[readOffset + 3]
                    guard b1 == Self.binaryMagic.1,
                          b2 == Self.binaryMagic.2,
                          b3 == Self.binaryMagic.3
                    else {
                        let magicHex = String(
                            format: "%02X %02X %02X %02X",
                            buffer[readOffset],
                            b1,
                            b2,
                            b3
                        )
                        frames.append(
                            .protocolViolation(
                                detail: "Received invalid binary frame magic [\(magicHex)] (expected [00 50 48 42] '\\0PHB')."
                            )
                        )
                        latchProtocolViolation()
                        return frames
                    }

                    guard available >= Self.binaryHeaderSize else {
                        break
                    }

                    let rawKind = buffer[readOffset + 4]
                    let r0 = buffer[readOffset + 5]
                    let r1 = buffer[readOffset + 6]
                    let r2 = buffer[readOffset + 7]

                    guard r0 == 0, r1 == 0, r2 == 0 else {
                        let reservedHex = String(format: "%02X %02X %02X", r0, r1, r2)
                        frames.append(
                            .protocolViolation(
                                detail: "Received binary \\0PHB frame with non-zero reserved header bytes [\(reservedHex)]."
                            )
                        )
                        latchProtocolViolation()
                        return frames
                    }

                    guard let kind = WorkerBinaryFrameKind(rawValue: rawKind) else {
                        frames.append(
                            .protocolViolation(
                                detail: "Received binary \\0PHB frame with unknown payload kind \(rawKind)."
                            )
                        )
                        latchProtocolViolation()
                        return frames
                    }

                    let rawIDBits: UInt64 =
                        UInt64(buffer[readOffset + 8])
                        | (UInt64(buffer[readOffset + 9]) << 8)
                        | (UInt64(buffer[readOffset + 10]) << 16)
                        | (UInt64(buffer[readOffset + 11]) << 24)
                        | (UInt64(buffer[readOffset + 12]) << 32)
                        | (UInt64(buffer[readOffset + 13]) << 40)
                        | (UInt64(buffer[readOffset + 14]) << 48)
                        | (UInt64(buffer[readOffset + 15]) << 56)
                    let requestID64 = Int64(bitPattern: rawIDBits)
                    guard let requestID = Int(exactly: requestID64) else {
                        frames.append(
                            .protocolViolation(
                                detail: "Received binary \\0PHB frame with out-of-range request id \(requestID64)."
                            )
                        )
                        latchProtocolViolation()
                        return frames
                    }

                    let payloadLength32: UInt32 =
                        UInt32(buffer[readOffset + 16])
                        | (UInt32(buffer[readOffset + 17]) << 8)
                        | (UInt32(buffer[readOffset + 18]) << 16)
                        | (UInt32(buffer[readOffset + 19]) << 24)
                    guard payloadLength32 <= Self.maxBinaryPayloadBytes else {
                        frames.append(
                            .protocolViolation(
                                detail: "Received binary \\0PHB frame (id \(requestID)) with payload length \(payloadLength32) exceeding 128 MiB maximum (\(Self.maxBinaryPayloadBytes) bytes)."
                            )
                        )
                        latchProtocolViolation()
                        return frames
                    }

                    parsedBinaryHeader = ParsedBinaryHeader(
                        kind: kind,
                        requestID: requestID,
                        payloadLength: Int(payloadLength32)
                    )
                }

                guard let header = parsedBinaryHeader else {
                    break
                }
                let frameTotalLength = Self.binaryHeaderSize + header.payloadLength
                guard available >= frameTotalLength else {
                    break
                }

                let payloadStart = readOffset + Self.binaryHeaderSize
                let payloadEnd = payloadStart + header.payloadLength
                let payload = Data(buffer[payloadStart..<payloadEnd])
                frames.append(.binaryFrame(id: header.requestID, kind: header.kind, payload: payload))

                readOffset = payloadEnd
                scanOffset = payloadEnd
                parsedBinaryHeader = nil
                continue
            }

            let foundIndex: Int? = buffer.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return nil }
                let searchStart = base.advanced(by: scanOffset)
                let searchLength = totalCount - scanOffset
                guard let match = Darwin.memchr(searchStart, Int32(Self.newlineByte), searchLength) else {
                    return nil
                }
                return base.distance(to: match.assumingMemoryBound(to: UInt8.self))
            }

            guard let newlineIndex = foundIndex else {
                scanOffset = totalCount
                break
            }

            var lineEnd = newlineIndex
            if lineEnd > readOffset && buffer[lineEnd - 1] == Self.carriageReturnByte {
                lineEnd -= 1
            }
            if lineEnd > readOffset {
                frames.append(.ndjsonLine(Data(buffer[readOffset..<lineEnd])))
            }

            readOffset = newlineIndex + 1
            scanOffset = newlineIndex + 1
        }

        compactIfNeeded()
        return frames
    }

    /// Flushes any trailing bytes remaining at EOF and resets internal storage.
    ///
    /// Incomplete `\0PHB` headers (`< 20` bytes) and incomplete binary payloads
    /// (`< 20 + payloadLength` bytes) are reported as ``WorkerStreamTrailingEOF/truncatedBinaryFrame(bufferedByteCount:)``
    /// and never emitted as complete binary frames.
    mutating func finish() -> WorkerStreamTrailingEOF {
        let hadViolation = didEncounterProtocolViolation
        defer {
            buffer.removeAll(keepingCapacity: false)
            readOffset = 0
            scanOffset = 0
            parsedBinaryHeader = nil
            didEncounterProtocolViolation = false
        }
        guard !hadViolation else {
            return .none
        }
        if parsedBinaryHeader == nil && scanOffset == readOffset {
            while readOffset < buffer.count
                && (buffer[readOffset] == Self.newlineByte || buffer[readOffset] == Self.carriageReturnByte)
            {
                readOffset += 1
            }
        }
        guard readOffset < buffer.count else {
            return .none
        }
        if buffer[readOffset] == Self.binaryMagic.0 {
            return .truncatedBinaryFrame(bufferedByteCount: buffer.count - readOffset)
        }
        var lineEnd = buffer.count
        if lineEnd > readOffset && buffer[lineEnd - 1] == Self.carriageReturnByte {
            lineEnd -= 1
        }
        guard lineEnd > readOffset else {
            return .none
        }
        return .ndjsonFragment(Data(buffer[readOffset..<lineEnd]))
    }

    private mutating func latchProtocolViolation() {
        didEncounterProtocolViolation = true
        parsedBinaryHeader = nil
        buffer.removeAll(keepingCapacity: false)
        readOffset = 0
        scanOffset = 0
    }

    private mutating func compactIfNeeded() {
        if readOffset == buffer.count {
            let keepCapacity = buffer.capacity <= maxRetainedCapacity
            buffer.removeAll(keepingCapacity: keepCapacity)
            readOffset = 0
            scanOffset = 0
            return
        }

        if readOffset >= Self.compactionThresholdBytes && readOffset * 2 >= buffer.count {
            let remainingCount = buffer.count - readOffset
            if buffer.capacity > maxRetainedCapacity && remainingCount <= maxRetainedCapacity {
                var shrunk: [UInt8] = []
                shrunk.reserveCapacity(max(maxRetainedCapacity, remainingCount))
                shrunk.append(contentsOf: buffer[readOffset..<buffer.count])
                buffer = shrunk
            } else {
                buffer.removeFirst(readOffset)
            }
            scanOffset -= readOffset
            readOffset = 0
        }
    }
}

/// Validated top-level identity extracted from a single RFC 8259 JSON response object.
struct ValidatedEnvelopeIdentity: Hashable, Sendable {
    let id: Int
}

/// Reason a raw NDJSON worker frame failed top-level envelope identity validation.
enum EnvelopeValidationFailure: Hashable, Sendable {
    case duplicateID
    case duplicateEnvelopeKey(String)
    case missingID
    case invalidIDType
    case notAnObject
    case invalidJSON(String)

    var protocolDetail: String {
        switch self {
        case .duplicateID:
            return "contained duplicate top-level 'id' keys."
        case let .duplicateEnvelopeKey(key):
            return "contained duplicate top-level '\(key)' keys."
        case .missingID:
            return "omitted integer 'id'."
        case .invalidIDType:
            return "contained a non-integer 'id' value."
        case .notAnObject:
            return "was not a top-level JSON object."
        case let .invalidJSON(reason):
            return "contained invalid JSON (\(reason))."
        }
    }

    func frameDetail(for line: Data) -> String {
        let preview = String(decoding: line.prefix(200), as: UTF8.self)
        return "Received invalid NDJSON frame that \(protocolDetail) Preview: \(preview)"
    }
}

enum JSONEnvelopeValidationResult: Hashable, Sendable {
    case valid(ValidatedEnvelopeIdentity)
    case invalid(EnvelopeValidationFailure)
}

/// Single-pass, linear-time RFC 8259 top-level JSON object validator for worker response envelopes.
///
/// Validates full top-level JSON object structure without regexes or recursive call stacks,
/// unescapes JSON string keys (`\uXXXX` including surrogate pairs) to catch escaped equivalent
/// duplicate keys, ignores nested `"id"` keys and string literal content, and rejects duplicate
/// top-level `"id"` or protocol envelope payload keys before routing or decoding trusts a frame.
enum JSONEnvelopeValidator: Sendable {
    private static let maxNestingDepth = 512

    static func validate(_ line: Data) -> JSONEnvelopeValidationResult {
        guard !line.isEmpty else {
            return .invalid(.invalidJSON("empty frame"))
        }
        return line.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return .invalid(.invalidJSON("empty buffer"))
            }
            var scanner = Scanner(base: base, count: rawBuffer.count)
            return scanner.validateTopLevelEnvelope()
        }
    }

    private struct Scanner {
        private enum TopLevelKey {
            case id
            case result
            case error
            case progress
            case modelProgress
            case other
        }

        private enum IDValueParseResult {
            case integer(Int)
            case nonIntegerValidJSON
            case invalidJSON
        }

        private enum ContainerKind {
            case object
            case array
        }

        let base: UnsafePointer<UInt8>
        let count: Int
        var index = 0

        mutating func validateTopLevelEnvelope() -> JSONEnvelopeValidationResult {
            skipWhitespace()
            guard index < count else {
                return .invalid(.invalidJSON("whitespace-only frame"))
            }
            guard base[index] == 0x7B else { // '{'
                return .invalid(.notAnObject)
            }
            index += 1

            skipWhitespace()
            guard index < count else {
                return .invalid(.invalidJSON("unterminated top-level object"))
            }

            var idKeyCount = 0
            var firstValidID: Int?
            var resultKeyCount = 0
            var errorKeyCount = 0
            var progressKeyCount = 0
            var modelProgressKeyCount = 0

            if base[index] == 0x7D { // '{}'
                index += 1
            } else {
                while true {
                    guard let key = parseTopLevelKey() else {
                        return .invalid(.invalidJSON("malformed top-level object key"))
                    }

                    skipWhitespace()
                    guard index < count, base[index] == 0x3A else { // ':'
                        return .invalid(.invalidJSON("expected ':' after top-level key"))
                    }
                    index += 1
                    skipWhitespace()

                    switch key {
                    case .id:
                        idKeyCount += 1
                        if idKeyCount > 1 {
                            return .invalid(.duplicateID)
                        }
                        switch parseTopLevelIDValue() {
                        case let .integer(value):
                            firstValidID = value
                        case .nonIntegerValidJSON:
                            break
                        case .invalidJSON:
                            return .invalid(.invalidJSON("malformed 'id' value"))
                        }
                    case .result:
                        resultKeyCount += 1
                        if resultKeyCount > 1 {
                            return .invalid(.duplicateEnvelopeKey("result"))
                        }
                        guard skipValue() else {
                            return .invalid(.invalidJSON("malformed 'result' value"))
                        }
                    case .error:
                        errorKeyCount += 1
                        if errorKeyCount > 1 {
                            return .invalid(.duplicateEnvelopeKey("error"))
                        }
                        guard skipValue() else {
                            return .invalid(.invalidJSON("malformed 'error' value"))
                        }
                    case .progress:
                        progressKeyCount += 1
                        if progressKeyCount > 1 {
                            return .invalid(.duplicateEnvelopeKey("progress"))
                        }
                        guard skipValue() else {
                            return .invalid(.invalidJSON("malformed 'progress' value"))
                        }
                    case .modelProgress:
                        modelProgressKeyCount += 1
                        if modelProgressKeyCount > 1 {
                            return .invalid(.duplicateEnvelopeKey("model_progress"))
                        }
                        guard skipValue() else {
                            return .invalid(.invalidJSON("malformed 'model_progress' value"))
                        }
                    case .other:
                        guard skipValue() else {
                            return .invalid(.invalidJSON("malformed top-level property value"))
                        }
                    }

                    skipWhitespace()
                    guard index < count else {
                        return .invalid(.invalidJSON("unterminated top-level object"))
                    }
                    let delimiter = base[index]
                    if delimiter == 0x2C { // ','
                        index += 1
                        skipWhitespace()
                        guard index < count else {
                            return .invalid(.invalidJSON("unterminated top-level object after ','"))
                        }
                        continue
                    }
                    if delimiter == 0x7D { // '}'
                        index += 1
                        break
                    }
                    return .invalid(.invalidJSON("expected ',' or '}' in top-level object"))
                }
            }

            skipWhitespace()
            guard index == count else {
                return .invalid(.invalidJSON("unexpected trailing data after top-level object"))
            }

            guard idKeyCount > 0 else {
                return .invalid(.missingID)
            }
            guard let id = firstValidID else {
                return .invalid(.invalidIDType)
            }
            return .valid(ValidatedEnvelopeIdentity(id: id))
        }

        private mutating func skipWhitespace() {
            while index < count {
                switch base[index] {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                default:
                    return
                }
            }
        }

        private mutating func parseTopLevelKey() -> TopLevelKey? {
            guard index < count, base[index] == 0x22 else { return nil } // '"'
            index += 1
            let contentStart = index
            var sawNonASCII = false

            while index < count {
                let byte = base[index]
                if byte == 0x22 { // '"'
                    let length = index - contentStart
                    index += 1
                    if sawNonASCII {
                        let slice = UnsafeBufferPointer(start: base.advanced(by: contentStart), count: length)
                        guard String(bytes: slice, encoding: .utf8) != nil else { return nil }
                        return .other
                    }
                    return classifyASCIIKey(start: contentStart, length: length)
                }
                if byte == 0x5C { // '\'
                    return parseEscapedTopLevelKey(prefixStart: contentStart)
                }
                if byte < 0x20 {
                    return nil
                }
                if byte >= 0x80 {
                    sawNonASCII = true
                }
                index += 1
            }
            return nil
        }

        private func classifyASCIIKey(start: Int, length: Int) -> TopLevelKey {
            switch length {
            case 2:
                if base[start] == 0x69, base[start + 1] == 0x64 { // "id"
                    return .id
                }
            case 5:
                if base[start] == 0x65,
                   base[start + 1] == 0x72,
                   base[start + 2] == 0x72,
                   base[start + 3] == 0x6F,
                   base[start + 4] == 0x72
                { // "error"
                    return .error
                }
            case 6:
                if base[start] == 0x72,
                   base[start + 1] == 0x65,
                   base[start + 2] == 0x73,
                   base[start + 3] == 0x75,
                   base[start + 4] == 0x6C,
                   base[start + 5] == 0x74
                { // "result"
                    return .result
                }
            case 8:
                if base[start] == 0x70,
                   base[start + 1] == 0x72,
                   base[start + 2] == 0x6F,
                   base[start + 3] == 0x67,
                   base[start + 4] == 0x72,
                   base[start + 5] == 0x65,
                   base[start + 6] == 0x73,
                   base[start + 7] == 0x73
                { // "progress"
                    return .progress
                }
            case 14:
                if base[start] == 0x6D,
                   base[start + 1] == 0x6F,
                   base[start + 2] == 0x64,
                   base[start + 3] == 0x65,
                   base[start + 4] == 0x6C,
                   base[start + 5] == 0x5F,
                   base[start + 6] == 0x70,
                   base[start + 7] == 0x72,
                   base[start + 8] == 0x6F,
                   base[start + 9] == 0x67,
                   base[start + 10] == 0x72,
                   base[start + 11] == 0x65,
                   base[start + 12] == 0x73,
                   base[start + 13] == 0x73
                { // "model_progress"
                    return .modelProgress
                }
            default:
                break
            }
            return .other
        }

        private mutating func parseEscapedTopLevelKey(prefixStart: Int) -> TopLevelKey? {
            var decodedBytes: [UInt8] = []
            let prefixLength = index - prefixStart
            if prefixLength > 0 {
                decodedBytes.append(
                    contentsOf: UnsafeBufferPointer(
                        start: base.advanced(by: prefixStart),
                        count: prefixLength
                    )
                )
            }

            while index < count {
                let byte = base[index]
                if byte == 0x22 { // '"'
                    index += 1
                    guard let keyString = String(bytes: decodedBytes, encoding: .utf8) else {
                        return nil
                    }
                    switch keyString {
                    case "id":
                        return .id
                    case "result":
                        return .result
                    case "error":
                        return .error
                    case "progress":
                        return .progress
                    case "model_progress":
                        return .modelProgress
                    default:
                        return .other
                    }
                }
                if byte < 0x20 {
                    return nil
                }
                if byte == 0x5C { // '\'
                    index += 1
                    guard appendDecodedEscape(to: &decodedBytes) else {
                        return nil
                    }
                    continue
                }
                decodedBytes.append(byte)
                index += 1
            }
            return nil
        }

        private mutating func appendDecodedEscape(to output: inout [UInt8]) -> Bool {
            guard index < count else { return false }
            let escaped = base[index]
            index += 1
            switch escaped {
            case 0x22: output.append(0x22) // \"
            case 0x5C: output.append(0x5C) // \\
            case 0x2F: output.append(0x2F) // \/
            case 0x62: output.append(0x08) // \b
            case 0x66: output.append(0x0C) // \f
            case 0x6E: output.append(0x0A) // \n
            case 0x72: output.append(0x0D) // \r
            case 0x74: output.append(0x09) // \t
            case 0x75: // \uXXXX
                guard let scalar = parseUnicodeEscapeScalar() else { return false }
                output.append(contentsOf: scalar.utf8)
            default:
                return false
            }
            return true
        }

        private mutating func parseUnicodeEscapeScalar() -> Unicode.Scalar? {
            guard let unit = parseHex4() else { return nil }
            if (0xD800...0xDBFF).contains(unit) {
                guard index + 6 <= count,
                      base[index] == 0x5C,
                      base[index + 1] == 0x75
                else {
                    return nil
                }
                index += 2
                guard let low = parseHex4(), (0xDC00...0xDFFF).contains(low) else {
                    return nil
                }
                let combined = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                return Unicode.Scalar(combined)
            }
            if (0xDC00...0xDFFF).contains(unit) {
                return nil
            }
            return Unicode.Scalar(unit)
        }

        private mutating func parseHex4() -> UInt32? {
            guard index + 4 <= count else { return nil }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let byte = base[index]
                index += 1
                let nibble: UInt32
                switch byte {
                case 0x30...0x39:
                    nibble = UInt32(byte - 0x30)
                case 0x41...0x46:
                    nibble = UInt32(byte - 0x41 + 10)
                case 0x61...0x66:
                    nibble = UInt32(byte - 0x61 + 10)
                default:
                    return nil
                }
                value = (value << 4) | nibble
            }
            return value
        }

        private mutating func parseTopLevelIDValue() -> IDValueParseResult {
            guard index < count else { return .invalidJSON }
            let firstByte = base[index]
            guard firstByte == 0x2D || (firstByte >= 0x30 && firstByte <= 0x39) else {
                return skipValue() ? .nonIntegerValidJSON : .invalidJSON
            }

            var isNegative = false
            if firstByte == 0x2D { // '-'
                isNegative = true
                index += 1
                guard index < count else { return .invalidJSON }
            }

            let firstDigit = base[index]
            guard firstDigit >= 0x30 && firstDigit <= 0x39 else { return .invalidJSON }

            var value = 0
            var overflowed = false

            if firstDigit == 0x30 { // '0'
                index += 1
                if index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    return .invalidJSON // Leading zero forbidden by RFC 8259
                }
            } else {
                while index < count {
                    let byte = base[index]
                    guard byte >= 0x30 && byte <= 0x39 else { break }
                    index += 1
                    if !overflowed {
                        let digit = Int(byte - 0x30)
                        let (multiplied, multOverflow) = value.multipliedReportingOverflow(by: 10)
                        if multOverflow {
                            overflowed = true
                        } else if isNegative {
                            let (subtracted, subOverflow) = multiplied.subtractingReportingOverflow(digit)
                            if subOverflow {
                                overflowed = true
                            } else {
                                value = subtracted
                            }
                        } else {
                            let (added, addOverflow) = multiplied.addingReportingOverflow(digit)
                            if addOverflow {
                                overflowed = true
                            } else {
                                value = added
                            }
                        }
                    }
                }
            }

            var hasFractionOrExponent = false
            if index < count, base[index] == 0x2E { // '.'
                hasFractionOrExponent = true
                index += 1
                guard index < count, base[index] >= 0x30, base[index] <= 0x39 else {
                    return .invalidJSON
                }
                while index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    index += 1
                }
            }

            if index < count, base[index] == 0x65 || base[index] == 0x45 { // 'e' or 'E'
                hasFractionOrExponent = true
                index += 1
                if index < count, base[index] == 0x2B || base[index] == 0x2D { // '+' or '-'
                    index += 1
                }
                guard index < count, base[index] >= 0x30, base[index] <= 0x39 else {
                    return .invalidJSON
                }
                while index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    index += 1
                }
            }

            if hasFractionOrExponent || overflowed {
                return .nonIntegerValidJSON
            }
            return .integer(value)
        }

        private mutating func skipValue() -> Bool {
            var stack: [ContainerKind] = []
            var expectingValue = true

            while true {
                skipWhitespace()
                if expectingValue {
                    guard index < count else { return false }
                    switch base[index] {
                    case 0x7B: // '{'
                        guard stack.count < JSONEnvelopeValidator.maxNestingDepth else { return false }
                        index += 1
                        skipWhitespace()
                        guard index < count else { return false }
                        if base[index] == 0x7D { // '{}'
                            index += 1
                            expectingValue = false
                        } else {
                            guard skipString() else { return false }
                            skipWhitespace()
                            guard index < count, base[index] == 0x3A else { return false } // ':'
                            index += 1
                            stack.append(.object)
                            expectingValue = true
                        }
                    case 0x5B: // '['
                        guard stack.count < JSONEnvelopeValidator.maxNestingDepth else { return false }
                        index += 1
                        skipWhitespace()
                        guard index < count else { return false }
                        if base[index] == 0x5D { // '[]'
                            index += 1
                            expectingValue = false
                        } else {
                            stack.append(.array)
                            expectingValue = true
                        }
                    case 0x22: // '"'
                        guard skipString() else { return false }
                        expectingValue = false
                    case 0x2D, 0x30...0x39:
                        guard skipNumber() else { return false }
                        expectingValue = false
                    case 0x74: // 't' -> true
                        guard skipLiteral4(0x74, 0x72, 0x75, 0x65) else { return false }
                        expectingValue = false
                    case 0x66: // 'f' -> false
                        guard skipLiteral5(0x66, 0x61, 0x6C, 0x73, 0x65) else { return false }
                        expectingValue = false
                    case 0x6E: // 'n' -> null
                        guard skipLiteral4(0x6E, 0x75, 0x6C, 0x6C) else { return false }
                        expectingValue = false
                    default:
                        return false
                    }
                } else {
                    guard let container = stack.last else {
                        return true
                    }
                    guard index < count else { return false }
                    switch container {
                    case .object:
                        let delimiter = base[index]
                        if delimiter == 0x7D { // '}'
                            index += 1
                            stack.removeLast()
                        } else if delimiter == 0x2C { // ','
                            index += 1
                            skipWhitespace()
                            guard skipString() else { return false }
                            skipWhitespace()
                            guard index < count, base[index] == 0x3A else { return false } // ':'
                            index += 1
                            expectingValue = true
                        } else {
                            return false
                        }
                    case .array:
                        let delimiter = base[index]
                        if delimiter == 0x5D { // ']'
                            index += 1
                            stack.removeLast()
                        } else if delimiter == 0x2C { // ','
                            index += 1
                            expectingValue = true
                        } else {
                            return false
                        }
                    }
                }
            }
        }

        private mutating func skipString() -> Bool {
            guard index < count, base[index] == 0x22 else { return false } // '"'
            index += 1
            while index < count {
                let byte = base[index]
                if byte == 0x22 { // '"'
                    index += 1
                    return true
                }
                if byte == 0x5C { // '\'
                    index += 1
                    guard skipEscapeSequence() else { return false }
                    continue
                }
                if byte < 0x20 {
                    return false
                }
                index += 1
            }
            return false
        }

        private mutating func skipEscapeSequence() -> Bool {
            guard index < count else { return false }
            let escaped = base[index]
            index += 1
            switch escaped {
            case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                return true
            case 0x75: // 'u'
                return parseUnicodeEscapeScalar() != nil
            default:
                return false
            }
        }

        private mutating func skipNumber() -> Bool {
            guard index < count else { return false }
            if base[index] == 0x2D { // '-'
                index += 1
                guard index < count else { return false }
            }
            let firstDigit = base[index]
            guard firstDigit >= 0x30 && firstDigit <= 0x39 else { return false }
            if firstDigit == 0x30 {
                index += 1
                if index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    return false
                }
            } else {
                index += 1
                while index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    index += 1
                }
            }
            if index < count, base[index] == 0x2E { // '.'
                index += 1
                guard index < count, base[index] >= 0x30, base[index] <= 0x39 else { return false }
                while index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    index += 1
                }
            }
            if index < count, base[index] == 0x65 || base[index] == 0x45 { // 'e' / 'E'
                index += 1
                if index < count, base[index] == 0x2B || base[index] == 0x2D {
                    index += 1
                }
                guard index < count, base[index] >= 0x30, base[index] <= 0x39 else { return false }
                while index < count, base[index] >= 0x30, base[index] <= 0x39 {
                    index += 1
                }
            }
            return true
        }

        private mutating func skipLiteral4(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Bool {
            guard index + 4 <= count,
                  base[index] == b0,
                  base[index + 1] == b1,
                  base[index + 2] == b2,
                  base[index + 3] == b3
            else {
                return false
            }
            index += 4
            return true
        }

        private mutating func skipLiteral5(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) -> Bool {
            guard index + 5 <= count,
                  base[index] == b0,
                  base[index + 1] == b1,
                  base[index + 2] == b2,
                  base[index + 3] == b3,
                  base[index + 4] == b4
            else {
                return false
            }
            index += 5
            return true
        }
    }
}

/// Extracts the validated, unambiguous top-level integer `"id"` from a JSON response line
/// using the shared ``JSONEnvelopeValidator``.
enum JSONLineIDPeek: Sendable {
    static func extractID(from line: Data) -> Int? {
        guard case let .valid(envelope) = JSONEnvelopeValidator.validate(line) else {
            return nil
        }
        return envelope.id
    }
}
