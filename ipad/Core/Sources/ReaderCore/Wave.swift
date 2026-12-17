import Foundation

public struct PCM16Wave: Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let samples: Data

    public init(sampleRate: Int, channels: Int = 1, samples: Data) throws {
        guard (8000...192000).contains(sampleRate), (1...8).contains(channels),
              !samples.isEmpty, samples.count.isMultiple(of: channels * 2),
              samples.count <= Int(UInt32.max) - 36 else {
            throw ReaderFailure.message("Invalid narration audio format.")
        }
        self.sampleRate = sampleRate
        self.channels = channels
        self.samples = samples
    }

    public init(data: Data) throws {
        guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
              data.dropFirst(8).prefix(4) == Data("WAVE".utf8) else {
            throw ReaderFailure.message("The speech engine returned invalid WAV audio.")
        }
        let length = Int(data.little32(4)) + 8
        guard length <= data.count else { throw ReaderFailure.message("Truncated WAV audio.") }
        var format: (type: Int, channels: Int, rate: Int, bits: Int)?
        var pcm: Data?
        var offset = 12
        while offset + 8 <= length {
            let tag = data.subdata(in: offset..<(offset + 4))
            let size = Int(data.little32(offset + 4))
            let start = offset + 8
            guard size <= length - start else { throw ReaderFailure.message("Truncated WAV audio chunk.") }
            if tag == Data("fmt ".utf8), size >= 16 {
                let code = Int(data.little16(start))
                let type = code == 0xfffe && size >= 40 ? Int(data.little16(start + 24)) : code
                format = (type, Int(data.little16(start + 2)), Int(data.little32(start + 4)), Int(data.little16(start + 14)))
            } else if tag == Data("data".utf8), pcm == nil {
                pcm = data.subdata(in: start..<(start + size))
            }
            offset = start + size + size % 2
        }
        guard let format, let pcm else { throw ReaderFailure.message("WAV audio is missing its format or samples.") }
        if format.type == 1, format.bits == 16 {
            try self.init(sampleRate: format.rate, channels: format.channels, samples: pcm)
            return
        }
        let stride = format.bits / 8
        guard (format.type == 1 && [8, 24, 32].contains(format.bits) || format.type == 3 && format.bits == 32),
              pcm.count.isMultiple(of: stride) else {
            throw ReaderFailure.message("The server returned an unsupported WAV encoding.")
        }
        var converted = Data(capacity: pcm.count / stride * 2)
        for offset in Swift.stride(from: 0, to: pcm.count, by: stride) {
            let value: Int16
            switch (format.type, format.bits) {
            case (1, 8): value = Int16(Int(pcm[offset]) - 128) << 8
            case (1, 24): value = Int16(bitPattern: pcm.little16(offset + 1))
            case (1, 32): value = Int16(bitPattern: UInt16(truncatingIfNeeded: pcm.little32(offset) >> 16))
            default:
                let float = Float(bitPattern: pcm.little32(offset))
                value = float.isFinite ? Int16((max(-1, min(1, float)) * 32767).rounded()) : 0
            }
            converted.appendLittle(UInt16(bitPattern: value))
        }
        try self.init(sampleRate: format.rate, channels: format.channels, samples: converted)
    }

    public var data: Data { Self.header(sampleRate: sampleRate, channels: channels, bytes: samples.count) + samples }

    fileprivate static func header(sampleRate: Int, channels: Int, bytes: Int) -> Data {
        var result = Data("RIFF".utf8)
        result.appendLittle(UInt32(36 + bytes))
        result.append(contentsOf: "WAVEfmt ".utf8)
        result.appendLittle(UInt32(16))
        result.appendLittle(UInt16(1))
        result.appendLittle(UInt16(channels))
        result.appendLittle(UInt32(sampleRate))
        result.appendLittle(UInt32(sampleRate * channels * 2))
        result.appendLittle(UInt16(channels * 2))
        result.appendLittle(UInt16(16))
        result.append(contentsOf: "data".utf8)
        result.appendLittle(UInt32(bytes))
        return result
    }
}

public final class WaveFileWriter {
    private let file: FileHandle
    private var format: (rate: Int, channels: Int)?
    private var bytes = 0

    public init(url: URL) throws {
        try Data(count: 44).write(to: url, options: .atomic)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
    }

    public func append(_ wave: PCM16Wave) throws {
        if let format {
            guard format.rate == wave.sampleRate, format.channels == wave.channels else {
                throw ReaderFailure.message("The speech format changed during export.")
            }
        } else {
            format = (wave.sampleRate, wave.channels)
        }
        guard bytes <= Int(UInt32.max) - 36 - wave.samples.count else {
            throw ReaderFailure.message("The WAV chapter exceeds the 4 GB format limit.")
        }
        try file.write(contentsOf: wave.samples)
        bytes += wave.samples.count
    }

    public func finish() throws {
        guard let format else { throw ReaderFailure.message("No audio was generated.") }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: PCM16Wave.header(sampleRate: format.rate, channels: format.channels, bytes: bytes))
        try file.close()
    }

    deinit { try? file.close() }
}

private extension Data {
    func little16(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }
    func little32(_ offset: Int) -> UInt32 {
        UInt32(little16(offset)) | UInt32(little16(offset + 2)) << 16
    }
    mutating func appendLittle<T: FixedWidthInteger>(_ number: T) {
        Swift.withUnsafeBytes(of: number.littleEndian) { append(contentsOf: $0) }
    }
}
