import Accelerate
import Foundation
import ReaderCore

/// Decoded non-interleaved Float32 PCM audio preserving the WAV payload's actual sample rate.
public struct DecodedAudio: Sendable, Equatable {
    public let sampleRate: Double
    public let channelCount: Int
    public let frameCount: Int
    public let channels: [[Float]]

    public init(sampleRate: Double, channels: [[Float]]) throws(ReaderError) {
        guard sampleRate.isFinite,
              sampleRate >= Double(WAVDecoder.minSupportedSampleRate),
              sampleRate <= Double(WAVDecoder.maxSupportedSampleRate)
        else {
            throw .playbackFailed(message: "Unsupported audio sample rate: \(sampleRate) Hz.")
        }
        guard !channels.isEmpty else {
            throw .emptyAudioPayload
        }
        guard channels.count <= Int(WAVDecoder.maxSupportedChannels) else {
            throw .playbackFailed(message: "Unsupported audio channel count: \(channels.count).")
        }
        let expectedFrameCount = channels[0].count
        for (index, channel) in channels.enumerated() where channel.count != expectedFrameCount {
            throw .playbackFailed(
                message: "Decoded audio channel \(index) has \(channel.count) frame(s), expected \(expectedFrameCount)."
            )
        }
        guard expectedFrameCount > 0 else {
            throw .emptyAudioPayload
        }
        try WAVDecoder.validateDecodedMemoryBudget(
            channelCount: channels.count,
            frameCount: expectedFrameCount
        )

        self.sampleRate = sampleRate
        self.channelCount = channels.count
        self.frameCount = expectedFrameCount
        self.channels = channels
    }

    /// Internal unchecked initializer used to construct malformed values when testing
    /// defense-in-depth validation in ``AVAudioEngineOutput/makePCMBuffer(from:)``.
    internal init(uncheckedSampleRate sampleRate: Double, channels: [[Float]]) {
        self.sampleRate = sampleRate
        self.channelCount = channels.count
        self.frameCount = channels.first?.count ?? 0
        self.channels = channels
    }

    public var duration: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(frameCount) / sampleRate
    }

    /// Approximate Float32 PCM payload footprint in bytes across all channels.
    public var estimatedByteCount: Int {
        let (samples, samplesOverflow) = channelCount.multipliedReportingOverflow(by: frameCount)
        guard !samplesOverflow else { return Int.max }
        let (bytes, bytesOverflow) = samples.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        return bytesOverflow ? Int.max : bytes
    }
}

/// Pure-Swift RIFF/WAVE decoder supporting PCM (8/16/24/32-bit), IEEE Float (32/64-bit),
/// and `WAVE_FORMAT_EXTENSIBLE`, preserving the WAV's actual sample rate and running off-main.
public enum WAVDecoder {
    private static let pcmFormatTag: UInt16 = 0x0001
    private static let ieeeFloatFormatTag: UInt16 = 0x0003
    private static let extensibleFormatTag: UInt16 = 0xFFFE

    private static let pcmSubFormatGUID: [UInt8] = [
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
    ]
    private static let ieeeFloatSubFormatGUID: [UInt8] = [
        0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
    ]

    /// Minimum supported WAV sample rate in Hz.
    public static let minSupportedSampleRate: UInt32 = 8_000
    /// Maximum supported WAV sample rate in Hz.
    public static let maxSupportedSampleRate: UInt32 = 192_000
    /// Maximum supported WAV channel count.
    public static let maxSupportedChannels: UInt16 = 32
    /// Upper bound on decoded Float32 PCM bytes for a single utterance (64 MiB).
    public static let maxDecodedByteCount: Int = 64 * 1024 * 1024

    /// Cooperative cancellation stride and SIMD chunk size (4,096 frames = 0x1000, matching the
    /// legacy `0x0FFF` stride mask so cancellation responsiveness and check frequency are preserved
    /// while keeping working chunks inside L1 cache).
    private static let decodeChunkFrameCount = 4_096

    static func validateDecodedMemoryBudget(
        channelCount: Int,
        frameCount: Int
    ) throws(ReaderError) {
        let (totalSamples, samplesOverflow) = channelCount.multipliedReportingOverflow(by: frameCount)
        guard !samplesOverflow else {
            throw .playbackFailed(message: "Decoded audio exceeds maximum supported size.")
        }
        let (decodedBytes, bytesOverflow) = totalSamples.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        guard !bytesOverflow, decodedBytes <= maxDecodedByteCount else {
            throw .playbackFailed(
                message: "Decoded audio exceeds maximum supported memory budget (\(maxDecodedByteCount) bytes)."
            )
        }
    }

    private enum SampleEncoding {
        case pcm8
        case pcm16
        case pcm24
        case pcm32
        case float32
        case float64
    }

    private struct FormatChunk {
        let encoding: SampleEncoding
        let channelCount: Int
        let sampleRate: Double
        let blockAlign: Int
        let bytesPerSample: Int
    }

    /// Decodes a RIFF/WAVE payload off the main actor on a detached background task,
    /// propagating parent task cancellation cooperatively into the decode loop.
    public static func decodeOffMain(_ data: Data) async throws -> DecodedAudio {
        try Task.checkCancellation()
        let decodeTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            do {
                return try decode(data)
            } catch ReaderError.cancelled {
                throw CancellationError()
            }
        }
        return try await withTaskCancellationHandler {
            try await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
    }

    /// Synchronously parses and decodes a RIFF/WAVE payload into non-interleaved Float32 PCM,
    /// cooperatively checking `Task.isCancelled` during long decodes.
    public static func decode(_ data: Data) throws(ReaderError) -> DecodedAudio {
        try decode(data, cancellationCheck: { Task.isCancelled })
    }

    /// Internal overload accepting an explicit cancellation check for deterministic testing.
    static func decode(
        _ data: Data,
        cancellationCheck: () -> Bool
    ) throws(ReaderError) -> DecodedAudio {
        if cancellationCheck() {
            throw .cancelled
        }
        guard !data.isEmpty else {
            throw .emptyAudioPayload
        }
        guard data.count >= 12 else {
            throw .playbackFailed(message: "WAV audio payload is truncated.")
        }

        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(ReaderError) in
            guard raw.count >= 12 else {
                throw .playbackFailed(message: "WAV audio payload is truncated.")
            }
            guard matchesFourCC(raw, at: 0, 0x52, 0x49, 0x46, 0x46), // "RIFF"
                  matchesFourCC(raw, at: 8, 0x57, 0x41, 0x56, 0x45) // "WAVE"
            else {
                throw .playbackFailed(message: "Audio payload is not a valid RIFF/WAVE file.")
            }

            let declaredRiffSize = readUInt32LE(raw, at: 4)
            let riffEnd: Int
            if let sum = UInt64(8).addingReportingOverflow(UInt64(declaredRiffSize)).overflow
                ? nil
                : Int(exactly: 8 + UInt64(declaredRiffSize))
            {
                riffEnd = min(raw.count, max(12, sum))
            } else {
                riffEnd = raw.count
            }

            var formatChunk: FormatChunk?
            var dataRange: Range<Int>?

            var offset = 12
            while offset < riffEnd {
                if cancellationCheck() {
                    throw .cancelled
                }
                let remainingHeader = riffEnd - offset
                if remainingHeader < 8 {
                    // Tolerate a trailing single zero pad byte after the last chunk; fail on incomplete chunk headers.
                    if formatChunk != nil && dataRange != nil && remainingHeader == 1 && raw[offset] == 0 {
                        break
                    }
                    throw .playbackFailed(message: "WAV chunk header is truncated.")
                }

                let chunkSizeU32 = readUInt32LE(raw, at: offset + 4)
                let payloadStart = offset + 8
                let remaining = riffEnd - payloadStart
                guard UInt64(chunkSizeU32) <= UInt64(remaining) else {
                    throw .playbackFailed(message: "WAV chunk exceeds payload bounds.")
                }
                let chunkSize = Int(chunkSizeU32)
                let payloadEnd = payloadStart + chunkSize

                if matchesFourCC(raw, at: offset, 0x66, 0x6D, 0x74, 0x20) { // "fmt "
                    formatChunk = try parseFormatChunk(raw, start: payloadStart, size: chunkSize)
                } else if matchesFourCC(raw, at: offset, 0x64, 0x61, 0x74, 0x61) { // "data"
                    if dataRange == nil {
                        dataRange = payloadStart..<payloadEnd
                    }
                }

                // RIFF chunks are word-aligned (2-byte boundary).
                let pad = chunkSize & 1
                let (paddedEnd, overflow) = payloadEnd.addingReportingOverflow(pad)
                if !overflow && paddedEnd <= riffEnd {
                    offset = paddedEnd
                } else {
                    offset = payloadEnd
                }
            }

            guard let format = formatChunk else {
                throw .playbackFailed(message: "WAV audio payload is missing a format ('fmt ') chunk.")
            }
            guard let pcmRange = dataRange else {
                throw .playbackFailed(message: "WAV audio payload is missing a data chunk.")
            }

            let dataByteCount = pcmRange.count
            guard dataByteCount > 0 else {
                throw .emptyAudioPayload
            }
            guard dataByteCount % format.blockAlign == 0 else {
                throw .playbackFailed(message: "WAV data chunk length is not aligned to audio frame boundaries.")
            }

            let frameCount = dataByteCount / format.blockAlign
            guard frameCount > 0 else {
                throw .emptyAudioPayload
            }

            try validateDecodedMemoryBudget(
                channelCount: format.channelCount,
                frameCount: frameCount
            )
            if cancellationCheck() {
                throw .cancelled
            }

            guard let rawBase = raw.baseAddress else {
                throw .emptyAudioPayload
            }

            let baseOffset = pcmRange.lowerBound
            let blockAlign = format.blockAlign
            let bytesPerSample = format.bytesPerSample
            let channelCount = format.channelCount
            let pcmBase = rawBase.advanced(by: baseOffset)

            // Allocate each channel's [Float] buffer once via `unsafeUninitializedCapacity` so we
            // never pre-zero megabytes of sample memory only to overwrite them immediately, and
            // write through raw per-channel pointers to eliminate 2D `channels[channel][frame]`
            // bounds and Copy-on-Write uniqueness checks in the hot loop.
            let channels = try allocateDecodedChannels(
                channelCount: channelCount,
                frameCount: frameCount
            ) { channelPtrs -> ReaderError? in
                switch format.encoding {
                case .pcm8:
                    let invScale: Float = 1.0 / 128.0
                    var chunkStart = 0
                    while chunkStart < frameCount {
                        if cancellationCheck() {
                            return .cancelled
                        }
                        let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                        for frame in chunkStart..<chunkEnd {
                            let frameOffset = frame * blockAlign
                            for channel in 0..<channelCount {
                                let sample = pcmBase.load(fromByteOffset: frameOffset + channel, as: UInt8.self)
                                channelPtrs[channel][frame] = (Float(sample) - 128.0) * invScale
                            }
                        }
                        chunkStart = chunkEnd
                    }

                case .pcm16:
                    if channelCount == 1 && blockAlign == 2 {
                        // Hot path (99.9% of TTS output from Phonon, ptts, and audio.cpp):
                        // Convert mono 16-bit PCM to Float32 in 4,096-frame L1-resident chunks
                        // using Accelerate's hardware NEON SIMD `vDSP_vflt16` + `vDSP_vsdiv`
                        // while checking cooperative cancellation between chunks.
                        if let error = decodeMonoPCM16SIMD(
                            pcmBase: pcmBase,
                            dstBase: channelPtrs[0],
                            frameCount: frameCount,
                            cancellationCheck: cancellationCheck
                        ) {
                            return error
                        }
                    } else if channelCount == 2 && blockAlign == 4 {
                        // Dedicated 2-channel contiguous pointer fast path for standard stereo
                        // PCM16, loading each 32-bit frame once and writing directly to distinct
                        // channel buffers without an inner dynamic channel loop.
                        let dst0 = channelPtrs[0]
                        let dst1 = channelPtrs[1]
                        let invScale: Float = 1.0 / 32_768.0
                        var chunkStart = 0
                        while chunkStart < frameCount {
                            if cancellationCheck() {
                                return .cancelled
                            }
                            let chunkFrames = min(decodeChunkFrameCount, frameCount - chunkStart)
                            let chunkRaw = pcmBase.advanced(by: chunkStart * 4)
                            let out0 = dst0.advanced(by: chunkStart)
                            let out1 = dst1.advanced(by: chunkStart)
                            for i in 0..<chunkFrames {
                                let packed = UInt32(
                                    littleEndian: chunkRaw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                                )
                                let s0 = Int16(bitPattern: UInt16(truncatingIfNeeded: packed))
                                let s1 = Int16(bitPattern: UInt16(truncatingIfNeeded: packed >> 16))
                                out0[i] = Float(s0) * invScale
                                out1[i] = Float(s1) * invScale
                            }
                            chunkStart += chunkFrames
                        }
                    } else {
                        // General multi-channel PCM16 (including custom blockAlign padding bytes).
                        let invScale: Float = 1.0 / 32_768.0
                        var chunkStart = 0
                        while chunkStart < frameCount {
                            if cancellationCheck() {
                                return .cancelled
                            }
                            let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                            for frame in chunkStart..<chunkEnd {
                                let frameOffset = frame * blockAlign
                                for channel in 0..<channelCount {
                                    let pos = frameOffset + channel * bytesPerSample
                                    let sample = Int16(
                                        bitPattern: UInt16(
                                            littleEndian: pcmBase.loadUnaligned(fromByteOffset: pos, as: UInt16.self)
                                        )
                                    )
                                    channelPtrs[channel][frame] = Float(sample) * invScale
                                }
                            }
                            chunkStart = chunkEnd
                        }
                    }

                case .pcm24:
                    var chunkStart = 0
                    while chunkStart < frameCount {
                        if cancellationCheck() {
                            return .cancelled
                        }
                        let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                        for frame in chunkStart..<chunkEnd {
                            let frameOffset = frame * blockAlign
                            for channel in 0..<channelCount {
                                let pos = frameOffset + channel * bytesPerSample
                                let b0 = Int32(pcmBase.load(fromByteOffset: pos, as: UInt8.self))
                                let b1 = Int32(pcmBase.load(fromByteOffset: pos + 1, as: UInt8.self)) << 8
                                let b2 = Int32(pcmBase.load(fromByteOffset: pos + 2, as: UInt8.self)) << 16
                                let signed = ((b0 | b1 | b2) << 8) >> 8
                                channelPtrs[channel][frame] = Float(signed) / 8_388_608.0
                            }
                        }
                        chunkStart = chunkEnd
                    }

                case .pcm32:
                    var chunkStart = 0
                    while chunkStart < frameCount {
                        if cancellationCheck() {
                            return .cancelled
                        }
                        let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                        for frame in chunkStart..<chunkEnd {
                            let frameOffset = frame * blockAlign
                            for channel in 0..<channelCount {
                                let pos = frameOffset + channel * bytesPerSample
                                let sample = Int32(
                                    bitPattern: UInt32(
                                        littleEndian: pcmBase.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                                    )
                                )
                                channelPtrs[channel][frame] = Float(Double(sample) / 2_147_483_648.0)
                            }
                        }
                        chunkStart = chunkEnd
                    }

                case .float32:
                    var chunkStart = 0
                    while chunkStart < frameCount {
                        if cancellationCheck() {
                            return .cancelled
                        }
                        let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                        for frame in chunkStart..<chunkEnd {
                            let frameOffset = frame * blockAlign
                            for channel in 0..<channelCount {
                                let pos = frameOffset + channel * bytesPerSample
                                let bits = UInt32(
                                    littleEndian: pcmBase.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                                )
                                let value = Float(bitPattern: bits)
                                channelPtrs[channel][frame] = value.isFinite ? value : 0.0
                            }
                        }
                        chunkStart = chunkEnd
                    }

                case .float64:
                    var chunkStart = 0
                    while chunkStart < frameCount {
                        if cancellationCheck() {
                            return .cancelled
                        }
                        let chunkEnd = min(frameCount, chunkStart + decodeChunkFrameCount)
                        for frame in chunkStart..<chunkEnd {
                            let frameOffset = frame * blockAlign
                            for channel in 0..<channelCount {
                                let pos = frameOffset + channel * bytesPerSample
                                let bits = UInt64(
                                    littleEndian: pcmBase.loadUnaligned(fromByteOffset: pos, as: UInt64.self)
                                )
                                let value = Float(Double(bitPattern: bits))
                                channelPtrs[channel][frame] = value.isFinite ? value : 0.0
                            }
                        }
                        chunkStart = chunkEnd
                    }
                }
                return nil
            }

            if cancellationCheck() {
                throw .cancelled
            }

            return try DecodedAudio(sampleRate: format.sampleRate, channels: channels)
        }
    }

    /// Allocates `channelCount` non-interleaved `[Float]` buffers via `unsafeUninitializedCapacity`
    /// (zero pre-zeroing, zero double-writes) and provides simultaneous `UnsafeMutablePointer<Float>`
    /// base pointers to `populate`. If `populate` aborts early (e.g. cooperative cancellation),
    /// `initializedCount` is set to `0` so partial buffers tear down cleanly before throwing.
    private static func allocateDecodedChannels(
        channelCount: Int,
        frameCount: Int,
        populate: (UnsafeBufferPointer<UnsafeMutablePointer<Float>>) -> ReaderError?
    ) throws(ReaderError) -> [[Float]] {
        if channelCount == 1 {
            var failure: ReaderError?
            let mono = Array<Float>(unsafeUninitializedCapacity: frameCount) { buffer, initializedCount in
                guard let base = buffer.baseAddress else {
                    initializedCount = 0
                    failure = .emptyAudioPayload
                    return
                }
                failure = withUnsafePointer(to: base) { ptrToBase in
                    populate(UnsafeBufferPointer(start: ptrToBase, count: 1))
                }
                initializedCount = (failure == nil) ? frameCount : 0
            }
            if let failure {
                throw failure
            }
            return [mono]
        }

        let (channels, failure): ([[Float]], ReaderError?) = withUnsafeTemporaryAllocation(
            of: UnsafeMutablePointer<Float>.self,
            capacity: channelCount
        ) { pointerScratch in
            guard let scratchBase = pointerScratch.baseAddress else {
                return ([], .emptyAudioPayload)
            }
            var resultChannels = Array<[Float]>(repeating: [], count: channelCount)
            var populateError: ReaderError?

            func openChannel(_ index: Int) {
                if index == channelCount {
                    populateError = populate(UnsafeBufferPointer(start: scratchBase, count: channelCount))
                    return
                }
                let channelArray = Array<Float>(unsafeUninitializedCapacity: frameCount) { buffer, initializedCount in
                    guard let base = buffer.baseAddress else {
                        initializedCount = 0
                        populateError = .emptyAudioPayload
                        return
                    }
                    scratchBase[index] = base
                    openChannel(index + 1)
                    initializedCount = (populateError == nil) ? frameCount : 0
                }
                if populateError == nil {
                    resultChannels[index] = channelArray
                }
            }

            openChannel(0)
            return (resultChannels, populateError)
        }

        if let failure {
            throw failure
        }
        return channels
    }

    /// Decodes standard mono 16-bit little-endian PCM (`channelCount == 1, blockAlign == 2`) in
    /// 4,096-frame chunks using `Accelerate` (`vDSP_vflt16` + `vDSP_vsdiv` by `32768.0`).
    ///
    /// Alignment handling: `UnsafePointer<Int16>` requires 2-byte alignment, which can be violated
    /// when a caller passes an odd-byte `Data` slice or when an odd-sized non-padded chunk precedes
    /// `data`. When `pcmBase` is 2-byte aligned on a little-endian host, `vDSP` reads directly from
    /// the raw buffer; when odd-aligned, each 4,096-frame chunk is copied into a 2-byte-aligned
    /// temporary `Int16` scratch buffer (with a safe unaligned little-endian load fallback) so we
    /// never form a misaligned `UnsafePointer<Int16>` while still running hardware SIMD conversion.
    private static func decodeMonoPCM16SIMD(
        pcmBase: UnsafeRawPointer,
        dstBase: UnsafeMutablePointer<Float>,
        frameCount: Int,
        cancellationCheck: () -> Bool
    ) -> ReaderError? {
        var divisor: Float = 32_768.0
        let isTwoByteAligned = (Int(bitPattern: pcmBase) & (MemoryLayout<Int16>.alignment - 1)) == 0

        if isTwoByteAligned {
            var chunkStart = 0
            while chunkStart < frameCount {
                if cancellationCheck() {
                    return .cancelled
                }
                let chunkFrames = min(decodeChunkFrameCount, frameCount - chunkStart)
                let chunkRaw = pcmBase.advanced(by: chunkStart * MemoryLayout<Int16>.stride)
                let dstChunk = dstBase.advanced(by: chunkStart)
                #if _endian(little)
                let alignedInt16 = chunkRaw.bindMemory(to: Int16.self, capacity: chunkFrames)
                vDSP_vflt16(alignedInt16, 1, dstChunk, 1, vDSP_Length(chunkFrames))
                vDSP_vsdiv(dstChunk, 1, &divisor, dstChunk, 1, vDSP_Length(chunkFrames))
                #else
                for i in 0..<chunkFrames {
                    let sample = Int16(
                        bitPattern: UInt16(
                            littleEndian: chunkRaw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)
                        )
                    )
                    dstChunk[i] = Float(sample) / divisor
                }
                #endif
                chunkStart += chunkFrames
            }
            return nil
        }

        let cancelled = withUnsafeTemporaryAllocation(
            of: Int16.self,
            capacity: min(decodeChunkFrameCount, frameCount)
        ) { scratch in
            guard let scratchBase = scratch.baseAddress else {
                var chunkStart = 0
                while chunkStart < frameCount {
                    if cancellationCheck() {
                        return true
                    }
                    let chunkFrames = min(decodeChunkFrameCount, frameCount - chunkStart)
                    let chunkRaw = pcmBase.advanced(by: chunkStart * MemoryLayout<Int16>.stride)
                    let dstChunk = dstBase.advanced(by: chunkStart)
                    for i in 0..<chunkFrames {
                        let sample = Int16(
                            bitPattern: UInt16(
                                littleEndian: chunkRaw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)
                            )
                        )
                        dstChunk[i] = Float(sample) / divisor
                    }
                    chunkStart += chunkFrames
                }
                return false
            }

            var chunkStart = 0
            while chunkStart < frameCount {
                if cancellationCheck() {
                    return true
                }
                let chunkFrames = min(decodeChunkFrameCount, frameCount - chunkStart)
                let chunkRaw = pcmBase.advanced(by: chunkStart * MemoryLayout<Int16>.stride)
                let dstChunk = dstBase.advanced(by: chunkStart)
                #if _endian(little)
                UnsafeMutableRawPointer(scratchBase).copyMemory(
                    from: chunkRaw,
                    byteCount: chunkFrames * MemoryLayout<Int16>.stride
                )
                #else
                for i in 0..<chunkFrames {
                    scratchBase[i] = Int16(
                        bitPattern: UInt16(
                            littleEndian: chunkRaw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)
                        )
                    )
                }
                #endif
                vDSP_vflt16(scratchBase, 1, dstChunk, 1, vDSP_Length(chunkFrames))
                vDSP_vsdiv(dstChunk, 1, &divisor, dstChunk, 1, vDSP_Length(chunkFrames))
                chunkStart += chunkFrames
            }
            return false
        }

        return cancelled ? .cancelled : nil
    }

    private static func parseFormatChunk(
        _ raw: UnsafeRawBufferPointer,
        start: Int,
        size: Int
    ) throws(ReaderError) -> FormatChunk {
        guard size >= 16 else {
            throw .playbackFailed(message: "WAV format chunk is too small (\(size) bytes).")
        }

        let formatTag = readUInt16LE(raw, at: start)
        let channelCount = readUInt16LE(raw, at: start + 2)
        let sampleRate = readUInt32LE(raw, at: start + 4)
        let blockAlign = readUInt16LE(raw, at: start + 12)
        let bitsPerSample = readUInt16LE(raw, at: start + 14)

        guard channelCount >= 1, channelCount <= maxSupportedChannels else {
            throw .playbackFailed(message: "Unsupported WAV channel count: \(channelCount).")
        }
        guard sampleRate >= minSupportedSampleRate, sampleRate <= maxSupportedSampleRate else {
            throw .playbackFailed(message: "Unsupported WAV sample rate: \(sampleRate) Hz.")
        }

        let resolvedTag: UInt16
        if formatTag == extensibleFormatTag {
            guard size >= 40 else {
                throw .playbackFailed(message: "WAV extensible format chunk is truncated.")
            }
            let subFormatStart = start + 24
            if matchesBytes(raw, at: subFormatStart, pcmSubFormatGUID) {
                resolvedTag = pcmFormatTag
            } else if matchesBytes(raw, at: subFormatStart, ieeeFloatSubFormatGUID) {
                resolvedTag = ieeeFloatFormatTag
            } else {
                throw .playbackFailed(message: "Unsupported WAV extensible audio subformat.")
            }
        } else {
            resolvedTag = formatTag
        }

        let encoding: SampleEncoding
        let bytesPerSample: Int
        switch (resolvedTag, bitsPerSample) {
        case (pcmFormatTag, 8):
            encoding = .pcm8
            bytesPerSample = 1
        case (pcmFormatTag, 16):
            encoding = .pcm16
            bytesPerSample = 2
        case (pcmFormatTag, 24):
            encoding = .pcm24
            bytesPerSample = 3
        case (pcmFormatTag, 32):
            encoding = .pcm32
            bytesPerSample = 4
        case (ieeeFloatFormatTag, 32):
            encoding = .float32
            bytesPerSample = 4
        case (ieeeFloatFormatTag, 64):
            encoding = .float64
            bytesPerSample = 8
        default:
            throw .playbackFailed(
                message: "Unsupported WAV encoding (format tag \(resolvedTag), \(bitsPerSample)-bit)."
            )
        }

        let minBlockAlign = Int(channelCount) * bytesPerSample
        guard Int(blockAlign) >= minBlockAlign, blockAlign > 0 else {
            throw .playbackFailed(message: "Invalid WAV block alignment (\(blockAlign)).")
        }

        return FormatChunk(
            encoding: encoding,
            channelCount: Int(channelCount),
            sampleRate: Double(sampleRate),
            blockAlign: Int(blockAlign),
            bytesPerSample: bytesPerSample
        )
    }

    @inline(__always)
    private static func matchesFourCC(
        _ raw: UnsafeRawBufferPointer,
        at offset: Int,
        _ b0: UInt8,
        _ b1: UInt8,
        _ b2: UInt8,
        _ b3: UInt8
    ) -> Bool {
        raw[offset] == b0
            && raw[offset + 1] == b1
            && raw[offset + 2] == b2
            && raw[offset + 3] == b3
    }

    @inline(__always)
    private static func matchesBytes(
        _ raw: UnsafeRawBufferPointer,
        at offset: Int,
        _ expected: [UInt8]
    ) -> Bool {
        for index in 0..<expected.count {
            if raw[offset + index] != expected[index] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func readUInt16LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readUInt32LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(raw[offset])
            | (UInt32(raw[offset + 1]) << 8)
            | (UInt32(raw[offset + 2]) << 16)
            | (UInt32(raw[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readUInt64LE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        let low = UInt64(readUInt32LE(raw, at: offset))
        let high = UInt64(readUInt32LE(raw, at: offset + 4))
        return low | (high << 32)
    }
}
