import AVFAudio
import Foundation
@testable import ReaderAudio
import ReaderCore
import Testing

@Suite("WAV Decoding & Buffer Conversion")
struct WAVDecoderTests {
    @Test("Preserves actual WAV sample rates across common TTS rates")
    func preservesActualSampleRates() throws {
        let rates: [UInt32] = [16_000, 22_050, 24_000, 44_100, 48_000]
        for rate in rates {
            let frames = Int(rate / 10) // 100ms
            let wav = WAVFixtureBuilder.makeWAV(sampleRate: rate, channels: 1, frameCount: frames, encoding: .pcm16)
            let decoded = try WAVDecoder.decode(wav)
            #expect(decoded.sampleRate == Double(rate))
            #expect(decoded.channelCount == 1)
            #expect(decoded.frameCount == frames)
            #expect(abs(decoded.duration - 0.1) < 0.0001)
        }
    }

    @Test("Decodes PCM 8/16/24/32, IEEE Float 32/64, and WAVE_FORMAT_EXTENSIBLE accurately")
    func decodesAllSupportedEncodings() throws {
        let encodings: [(WAVFixtureBuilder.Encoding, Float)] = [
            (.pcm8, 0.02),
            (.pcm16, 0.001),
            (.pcm24, 0.0001),
            (.pcm32, 0.0001),
            (.float32, 0.0001),
            (.float64, 0.0001),
            (.extensiblePCM16, 0.001),
            (.extensibleFloat32, 0.0001),
        ]

        let expectedLeft: [Double] = [0.0, 0.5, -0.5, 0.25]
        let expectedRight: [Double] = [0.25, -0.25, 0.75, -0.75]

        for (encoding, tolerance) in encodings {
            let wav = WAVFixtureBuilder.makeWAV(
                sampleRate: 24_000,
                channels: 2,
                frameCount: 4,
                encoding: encoding
            ) { frame, channel in
                channel == 0 ? expectedLeft[frame] : expectedRight[frame]
            }

            let decoded = try WAVDecoder.decode(wav)
            #expect(decoded.sampleRate == 24_000)
            #expect(decoded.channelCount == 2)
            #expect(decoded.frameCount == 4)
            for frame in 0..<4 {
                #expect(abs(decoded.channels[0][frame] - Float(expectedLeft[frame])) <= tolerance)
                #expect(abs(decoded.channels[1][frame] - Float(expectedRight[frame])) <= tolerance)
            }
        }
    }

    @Test("Sanitizes non-finite float samples to zero")
    func sanitizesNonFiniteFloatSamples() throws {
        let values: [Double] = [0.5, .nan, .infinity, -.infinity]
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 16_000, channels: 1, frameCount: 4, encoding: .float32) { frame, _ in
            values[frame]
        }
        let decoded = try WAVDecoder.decode(wav)
        #expect(decoded.channels[0][0] == 0.5)
        #expect(decoded.channels[0][1] == 0.0)
        #expect(decoded.channels[0][2] == 0.0)
        #expect(decoded.channels[0][3] == 0.0)
    }

    @Test("Skips metadata/padding chunks with odd sizes and handles data-before-fmt and non-zero Data slices")
    func handlesExtraChunksPaddingReorderingAndSlices() throws {
        let wav = WAVFixtureBuilder.makeWAV(
            sampleRate: 22_050,
            channels: 1,
            frameCount: 32,
            encoding: .pcm16,
            extraChunksBeforeFmt: [("JUNK", Data([1, 2, 3]))], // odd size => requires 1-byte RIFF alignment pad
            extraChunksBetweenFmtAndData: [("LIST", Data("INFOtest!".utf8))], // 9 bytes (odd)
            extraChunksAfterData: [("fact", Data([32, 0, 0, 0]))],
            dataBeforeFmt: true
        )

        // Wrap in a prefixed buffer so Data has a non-zero startIndex slice.
        var prefixed = Data([0xAA, 0xBB, 0xCC, 0xDD])
        prefixed.append(wav)
        let slice = prefixed[4..<prefixed.count]

        let decoded = try WAVDecoder.decode(slice)
        #expect(decoded.sampleRate == 22_050)
        #expect(decoded.channelCount == 1)
        #expect(decoded.frameCount == 32)
    }

    @Test("Decodes off the main thread even when invoked from MainActor")
    @MainActor
    func decodeOffMainRunsOffMainThread() async throws {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, channels: 1, frameCount: 480)
        #expect(Self.isCurrentlyMainThread())

        let decoded = try await WAVDecoder.decodeOffMain(wav)
        #expect(decoded.sampleRate == 24_000)
        #expect(decoded.frameCount == 480)

        // Also verify decoding inside a detached task (same path used by AudioPlaybackService) stays off main.
        let ranOnMain = try await Task.detached {
            let onMain = Self.isCurrentlyMainThread()
            _ = try WAVDecoder.decode(wav)
            return onMain
        }.value
        #expect(!ranOnMain)
    }

    private nonisolated static func isCurrentlyMainThread() -> Bool {
        Thread.isMainThread
    }

    @Test("Rejects empty, truncated, malformed, and unsupported WAV payloads with typed ReaderError")
    func rejectsInvalidPayloads() {
        #expect(throws: ReaderError.emptyAudioPayload) {
            _ = try WAVDecoder.decode(Data())
        }

        let zeroFrames = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, channels: 1, frameCount: 0)
        #expect(throws: ReaderError.emptyAudioPayload) {
            _ = try WAVDecoder.decode(zeroFrames)
        }

        let truncatedHeader = Data("RIFF\u{10}\u{00}".utf8)
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(truncatedHeader)
        }

        let notWave = Data("OggS000000000000".utf8)
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(notWave)
        }

        // Valid WAV truncated mid-data chunk
        let valid = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, channels: 1, frameCount: 100)
        let truncatedData = valid.prefix(valid.count - 5)
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(Data(truncatedData))
        }

        // Malicious chunk size overflow (0xFFFFFFFF)
        var overflow = Data("RIFF".utf8)
        WAVFixtureBuilder.appendUInt32LE(&overflow, 20)
        overflow.append(contentsOf: "WAVEfmt ".utf8)
        WAVFixtureBuilder.appendUInt32LE(&overflow, UInt32.max)
        overflow.append(contentsOf: [0, 0, 0, 0])
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(overflow)
        }

        // Unsupported audio format tag (e.g. ADPCM = 2)
        var adpcm = Data("RIFF".utf8)
        WAVFixtureBuilder.appendUInt32LE(&adpcm, 40)
        adpcm.append(contentsOf: "WAVEfmt ".utf8)
        WAVFixtureBuilder.appendUInt32LE(&adpcm, 16)
        WAVFixtureBuilder.appendUInt16LE(&adpcm, 2) // ADPCM
        WAVFixtureBuilder.appendUInt16LE(&adpcm, 1)
        WAVFixtureBuilder.appendUInt32LE(&adpcm, 24_000)
        WAVFixtureBuilder.appendUInt32LE(&adpcm, 48_000)
        WAVFixtureBuilder.appendUInt16LE(&adpcm, 2)
        WAVFixtureBuilder.appendUInt16LE(&adpcm, 16)
        adpcm.append(contentsOf: "data".utf8)
        WAVFixtureBuilder.appendUInt32LE(&adpcm, 4)
        adpcm.append(contentsOf: [0, 0, 0, 0])
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(adpcm)
        }

        // Missing data chunk
        var missingData = Data("RIFF".utf8)
        WAVFixtureBuilder.appendUInt32LE(&missingData, 28)
        missingData.append(contentsOf: "WAVEfmt ".utf8)
        WAVFixtureBuilder.appendUInt32LE(&missingData, 16)
        WAVFixtureBuilder.appendUInt16LE(&missingData, 1)
        WAVFixtureBuilder.appendUInt16LE(&missingData, 1)
        WAVFixtureBuilder.appendUInt32LE(&missingData, 24_000)
        WAVFixtureBuilder.appendUInt32LE(&missingData, 48_000)
        WAVFixtureBuilder.appendUInt16LE(&missingData, 2)
        WAVFixtureBuilder.appendUInt16LE(&missingData, 16)
        #expect(throws: ReaderError.self) {
            _ = try WAVDecoder.decode(missingData)
        }
    }

    @Test("Converts DecodedAudio into AVAudioPCMBuffer preserving exact sample rate and downmixing >2 channels")
    func convertsToAVAudioPCMBuffer() throws {
        let monoAudio = try DecodedAudio(sampleRate: 24_000, channels: [[0.25, -0.5, 0.75]])
        let monoBuffer = try AVAudioEngineOutput.makePCMBuffer(from: monoAudio)
        #expect(monoBuffer.format.sampleRate == 24_000)
        #expect(monoBuffer.format.channelCount == 1)
        #expect(monoBuffer.frameLength == 3)
        let monoPtr = try #require(monoBuffer.floatChannelData?[0])
        #expect(monoPtr[0] == 0.25)
        #expect(monoPtr[1] == -0.5)
        #expect(monoPtr[2] == 0.75)

        let quadAudio = try DecodedAudio(
            sampleRate: 48_000,
            channels: [
                [1.0, 0.0],
                [0.5, 0.5],
                [0.0, 1.0],
                [-0.5, 0.5],
            ]
        )
        let stereoBuffer = try AVAudioEngineOutput.makePCMBuffer(from: quadAudio)
        #expect(stereoBuffer.format.sampleRate == 48_000)
        #expect(stereoBuffer.format.channelCount == 2)
        #expect(stereoBuffer.frameLength == 2)
        let left = try #require(stereoBuffer.floatChannelData?[0])
        let right = try #require(stereoBuffer.floatChannelData?[1])
        #expect(abs(left[0] - 0.5) < 0.0001)
        #expect(abs(left[1] - 0.5) < 0.0001)
        #expect(abs(right[0] - 0.0) < 0.0001)
        #expect(abs(right[1] - 0.5) < 0.0001)
    }

    @Test("Rejects unequal channel lengths in DecodedAudio and makePCMBuffer before unsafe copy or downmix")
    func rejectsUnequalChannelLengthsWithTypedFailure() {
        // Public DecodedAudio initializer rejects unequal lengths (stereo, multichannel, and empty channel)
        let raggedCases: [[[Float]]] = [
            [[0.1, 0.2, 0.3], [0.4]],
            [[0.1], [0.2, 0.3]],
            [[0.1, 0.2], [0.3, 0.4], [0.5]],
            [[], [0.5]],
        ]

        for channels in raggedCases {
            do {
                _ = try DecodedAudio(sampleRate: 24_000, channels: channels)
                Issue.record("Expected DecodedAudio.init to reject unequal channels \(channels)")
            } catch let error {
                guard case .playbackFailed = error else {
                    Issue.record("Expected playbackFailed, got \(error)")
                    continue
                }
            }
        }

        // Empty channels / zero frames throw emptyAudioPayload
        #expect(throws: ReaderError.emptyAudioPayload) {
            _ = try DecodedAudio(sampleRate: 24_000, channels: [])
        }
        #expect(throws: ReaderError.emptyAudioPayload) {
            _ = try DecodedAudio(sampleRate: 24_000, channels: [[], []])
        }

        // Defense-in-depth: makePCMBuffer rejects ragged channels on BOTH <=2 copy path and >2 downmix path
        let raggedStereo = DecodedAudio(
            uncheckedSampleRate: 24_000,
            channels: [[0.1, 0.2, 0.3, 0.4], [0.5]]
        )
        do {
            _ = try AVAudioEngineOutput.makePCMBuffer(from: raggedStereo)
            Issue.record("Expected makePCMBuffer to reject ragged stereo audio before unsafe copy")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed for ragged stereo, got \(error)")
                return
            }
        }

        let raggedQuad = DecodedAudio(
            uncheckedSampleRate: 48_000,
            channels: [
                [0.1, 0.2, 0.3],
                [0.1, 0.2, 0.3],
                [0.1],
                [0.1, 0.2, 0.3],
            ]
        )
        do {
            _ = try AVAudioEngineOutput.makePCMBuffer(from: raggedQuad)
            Issue.record("Expected makePCMBuffer to reject ragged quad audio before downmix")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed for ragged quad, got \(error)")
                return
            }
        }
    }

    @Test("Enforces sample rate limits and decoded memory budget in WAVDecoder and DecodedAudio")
    func enforcesSampleRateAndDecodedMemoryLimits() {
        // Below minimum sample rate
        let tooLowRateWAV = WAVFixtureBuilder.makeWAV(sampleRate: 1_000, channels: 1, frameCount: 16)
        do {
            _ = try WAVDecoder.decode(tooLowRateWAV)
            Issue.record("Expected WAVDecoder to reject 1000 Hz sample rate")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed, got \(error)")
                return
            }
        }

        // Above maximum sample rate
        let tooHighRateWAV = WAVFixtureBuilder.makeWAV(sampleRate: 384_000, channels: 1, frameCount: 16)
        do {
            _ = try WAVDecoder.decode(tooHighRateWAV)
            Issue.record("Expected WAVDecoder to reject 384000 Hz sample rate")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed, got \(error)")
                return
            }
        }

        // DecodedAudio rejects out-of-range / non-finite sample rates
        for invalidRate in [0.0, -24_000.0, 1_000.0, 384_000.0, .nan, .infinity] {
            do {
                _ = try DecodedAudio(sampleRate: invalidRate, channels: [[0.1, 0.2]])
                Issue.record("Expected DecodedAudio to reject invalid rate \(invalidRate)")
            } catch let error {
                guard case .playbackFailed = error else {
                    Issue.record("Expected playbackFailed for rate \(invalidRate), got \(error)")
                    continue
                }
            }
        }

        // Decoded memory budget rejects excessive sample allocations before allocating (both helper and full WAV decode)
        let exceedingFrames = (WAVDecoder.maxDecodedByteCount / MemoryLayout<Float>.stride) + 1
        do {
            try WAVDecoder.validateDecodedMemoryBudget(channelCount: 1, frameCount: exceedingFrames)
            Issue.record("Expected validateDecodedMemoryBudget to reject oversized audio")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed for oversized audio, got \(error)")
                return
            }
        }

        // End-to-end WAVDecoder.decode rejection for 8-bit PCM expanding beyond 64 MiB Float32 budget
        var oversizedWAV = Data("RIFF".utf8)
        let pcm8Bytes = exceedingFrames // 1 byte/frame in PCM8 -> 4 bytes/frame in Float32 (> 64 MiB)
        WAVFixtureBuilder.appendUInt32LE(&oversizedWAV, UInt32(36 + pcm8Bytes))
        oversizedWAV.append(contentsOf: "WAVEfmt ".utf8)
        WAVFixtureBuilder.appendUInt32LE(&oversizedWAV, 16)
        WAVFixtureBuilder.appendUInt16LE(&oversizedWAV, 1) // PCM
        WAVFixtureBuilder.appendUInt16LE(&oversizedWAV, 1) // mono
        WAVFixtureBuilder.appendUInt32LE(&oversizedWAV, 24_000)
        WAVFixtureBuilder.appendUInt32LE(&oversizedWAV, 24_000)
        WAVFixtureBuilder.appendUInt16LE(&oversizedWAV, 1) // blockAlign
        WAVFixtureBuilder.appendUInt16LE(&oversizedWAV, 8) // 8-bit
        oversizedWAV.append(contentsOf: "data".utf8)
        WAVFixtureBuilder.appendUInt32LE(&oversizedWAV, UInt32(pcm8Bytes))
        oversizedWAV.append(Data(count: pcm8Bytes))
        do {
            _ = try WAVDecoder.decode(oversizedWAV)
            Issue.record("Expected WAVDecoder.decode to reject WAV exceeding decoded memory budget")
        } catch let error {
            guard case .playbackFailed = error else {
                Issue.record("Expected playbackFailed for oversized WAV, got \(error)")
                return
            }
        }
    }

    @Test("Cooperatively cancels long WAV decodes mid-loop and propagates decodeOffMain cancellation")
    func cooperativeLongDecodeCancellation() async {
        // Large enough to span multiple cancellation-check strides (4096 frames each)
        let frameCount = 20_000
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, channels: 1, frameCount: frameCount, encoding: .pcm16)

        var checkCount = 0
        do {
            _ = try WAVDecoder.decode(wav) {
                checkCount += 1
                // Cancel on the 4th periodic check (mid-decode after parsing & first stride)
                return checkCount >= 4
            }
            Issue.record("Expected cooperative cancellation during WAV decode")
        } catch let error {
            #expect(error == .cancelled)
            #expect(checkCount == 4)
        }

        // decodeOffMain respects pre-cancelled parent task immediately
        let parentTask = Task {
            try await WAVDecoder.decodeOffMain(wav)
        }
        parentTask.cancel()
        do {
            _ = try await parentTask.value
            // If decode finished before cancel took effect on a very fast machine, that's only possible
            // if the task ran before cancel(). Verify pre-cancelled task always throws CancellationError.
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("Expected CancellationError from cancelled decodeOffMain, got \(error)")
        }

        // Deterministic pre-cancelled parent task check
        let preCancelled = Task { () async throws -> DecodedAudio in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await WAVDecoder.decodeOffMain(wav)
        }
        do {
            _ = try await preCancelled.value
            Issue.record("Expected pre-cancelled decodeOffMain to throw CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
    }

    @Test("Exact PCM16 boundary accuracy, odd-byte-offset unaligned slices, custom blockAlign padding, and multi-chunk (>4096) SIMD & contiguous decoding")
    func exactPCM16AccuracyUnalignedSlicesAndMultiChunkSIMD() throws {
        // 1) Exact Int16 boundary samples (-32768, -16384, -1, 0, 1, 16384, 32767) on mono & stereo,
        //    tested on both 2-byte-aligned and 1-byte-shifted (odd-aligned) Data slices across >4096 frames.
        let boundarySamples: [Int16] = [-32_768, -16_384, -1, 0, 1, 16_384, 32_767]
        let multiChunkFrameCount = 10_005 // Spans 3 chunks: 4096 + 4096 + 1813

        func makeExactPCM16WAV(
            sampleRate: UInt32,
            channels: UInt16,
            frameCount: Int,
            extraPaddingBytesPerFrame: UInt16 = 0,
            sampleAt: (Int, Int) -> Int16
        ) -> Data {
            let blockAlign = channels * 2 + extraPaddingBytesPerFrame
            let dataByteCount = frameCount * Int(blockAlign)
            var wav = Data(capacity: 44 + dataByteCount)
            wav.append(contentsOf: "RIFF".utf8)
            WAVFixtureBuilder.appendUInt32LE(&wav, UInt32(36 + dataByteCount))
            wav.append(contentsOf: "WAVEfmt ".utf8)
            WAVFixtureBuilder.appendUInt32LE(&wav, 16)
            WAVFixtureBuilder.appendUInt16LE(&wav, 1) // PCM
            WAVFixtureBuilder.appendUInt16LE(&wav, channels)
            WAVFixtureBuilder.appendUInt32LE(&wav, sampleRate)
            WAVFixtureBuilder.appendUInt32LE(&wav, sampleRate * UInt32(blockAlign))
            WAVFixtureBuilder.appendUInt16LE(&wav, blockAlign)
            WAVFixtureBuilder.appendUInt16LE(&wav, 16)
            wav.append(contentsOf: "data".utf8)
            WAVFixtureBuilder.appendUInt32LE(&wav, UInt32(dataByteCount))

            let pcm = [UInt8](unsafeUninitializedCapacity: dataByteCount) { buffer, count in
                var idx = 0
                for frame in 0..<frameCount {
                    for ch in 0..<Int(channels) {
                        let s = sampleAt(frame, ch)
                        let u = UInt16(bitPattern: s)
                        buffer[idx] = UInt8(truncatingIfNeeded: u)
                        buffer[idx + 1] = UInt8(truncatingIfNeeded: u >> 8)
                        idx += 2
                    }
                    for padIdx in 0..<Int(extraPaddingBytesPerFrame) {
                        buffer[idx] = UInt8(truncatingIfNeeded: 0xA5 ^ padIdx)
                        idx += 1
                    }
                }
                count = dataByteCount
            }
            wav.append(contentsOf: pcm)
            return wav
        }

        // Mono >4096 frames (aligned + odd-byte-offset unaligned Data slice)
        let monoWAV = makeExactPCM16WAV(sampleRate: 24_000, channels: 1, frameCount: multiChunkFrameCount) { frame, _ in
            boundarySamples[frame % boundarySamples.count]
        }
        var oddPrefixedMono = Data([0x7F]) // 1-byte prefix forces odd memory alignment for PCM data
        oddPrefixedMono.append(monoWAV)
        let unalignedMonoSlice = oddPrefixedMono[1..<oddPrefixedMono.count]

        for payload in [monoWAV, unalignedMonoSlice] {
            let decoded = try WAVDecoder.decode(payload)
            #expect(decoded.sampleRate == 24_000)
            #expect(decoded.channelCount == 1)
            #expect(decoded.frameCount == multiChunkFrameCount)

            // Verify exact bit-level conversion at boundaries and across chunk transitions (4095, 4096, 8191, 8192, last)
            #expect(decoded.channels[0][0] == -1.0) // -32768 -> -1.0
            #expect(decoded.channels[0][3] == 0.0) // 0 -> 0.0
            #expect(decoded.channels[0][6] == Float(32_767) / 32_768.0) // 32767 -> 32767.0 / 32768.0

            for frame in [0, 1, 2, 3, 4, 5, 6, 4_095, 4_096, 4_097, 8_191, 8_192, multiChunkFrameCount - 1] {
                let expectedInt16 = boundarySamples[frame % boundarySamples.count]
                let expectedFloat = Float(expectedInt16) / 32_768.0
                #expect(decoded.channels[0][frame] == expectedFloat)
            }
        }

        // Stereo >4096 frames (aligned + odd-byte-offset unaligned Data slice)
        let stereoWAV = makeExactPCM16WAV(sampleRate: 48_000, channels: 2, frameCount: multiChunkFrameCount) { frame, ch in
            boundarySamples[(frame + ch * 3) % boundarySamples.count]
        }
        var oddPrefixedStereo = Data([0x55])
        oddPrefixedStereo.append(stereoWAV)
        let unalignedStereoSlice = oddPrefixedStereo[1..<oddPrefixedStereo.count]

        for payload in [stereoWAV, unalignedStereoSlice] {
            let decoded = try WAVDecoder.decode(payload)
            #expect(decoded.sampleRate == 48_000)
            #expect(decoded.channelCount == 2)
            #expect(decoded.frameCount == multiChunkFrameCount)

            for frame in [0, 1, 2, 3, 4, 5, 6, 4_095, 4_096, 8_191, 8_192, multiChunkFrameCount - 1] {
                let expectedL = Float(boundarySamples[frame % boundarySamples.count]) / 32_768.0
                let expectedR = Float(boundarySamples[(frame + 3) % boundarySamples.count]) / 32_768.0
                #expect(decoded.channels[0][frame] == expectedL)
                #expect(decoded.channels[1][frame] == expectedR)
            }
        }

        // Multi-channel (3ch) + custom blockAlign padding (blockAlign = 3*2 + 2 = 8 > 6)
        let paddedTriChannelWAV = makeExactPCM16WAV(
            sampleRate: 24_000,
            channels: 3,
            frameCount: 4_200,
            extraPaddingBytesPerFrame: 2
        ) { frame, ch in
            boundarySamples[(frame + ch * 2) % boundarySamples.count]
        }
        let decodedTri = try WAVDecoder.decode(paddedTriChannelWAV)
        #expect(decodedTri.channelCount == 3)
        #expect(decodedTri.frameCount == 4_200)
        for ch in 0..<3 {
            for frame in [0, 4_095, 4_096, 4_199] {
                let expected = Float(boundarySamples[(frame + ch * 2) % boundarySamples.count]) / 32_768.0
                #expect(decodedTri.channels[ch][frame] == expected)
            }
        }
    }

    @Test("Mid-decode cooperative cancellation across multi-chunk aligned, unaligned mono, and stereo PCM16 buffers")
    func midDecodeChunkCancellationAcrossAlignedUnalignedAndStereo() {
        let frameCount = 24_000 // 6 chunks of 4,096 frames -> checks 1..4 header/pre-alloc, checks 5..10 per chunk
        let monoAligned = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, channels: 1, frameCount: frameCount, encoding: .pcm16)
        var oddPrefixed = Data([0xEE])
        oddPrefixed.append(monoAligned)
        let monoUnaligned = oddPrefixed[1..<oddPrefixed.count]
        let stereoAligned = WAVFixtureBuilder.makeWAV(sampleRate: 48_000, channels: 2, frameCount: frameCount, encoding: .pcm16)

        // Cancel on check #7 (after chunk 0 [0..<4096] and chunk 1 [4096..<8192] have already decoded via SIMD/pointers,
        // right before chunk 2 [8192..<12288]) — must throw ReaderError.cancelled cleanly with zero partial buffer leaks.
        for payload in [monoAligned, monoUnaligned, stereoAligned] {
            var checks = 0
            do {
                _ = try WAVDecoder.decode(payload) {
                    checks += 1
                    return checks >= 7
                }
                Issue.record("Expected mid-decode cancellation on check 7")
            } catch let error {
                #expect(error == .cancelled)
                #expect(checks == 7)
            }
        }
    }
}
