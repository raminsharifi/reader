import Accelerate
import AVFoundation
import os
import UIKit
import Metal
import Foundation
import ReaderCore

struct VoiceAssets: Sendable {
    struct Asset: Sendable {
        let path: String
        let size: Int
        let sha256: String
    }

    let root: URL
    static let supportsCaramel: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        return MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true
        #endif
    }()
    private static let caramelBase = "https://huggingface.co/naklecha/caramel-2/resolve/c9d3330b16626cbbf49339387c67386326aed792/"
    private static let caramelFiles = [
        Asset(path: "config.json", size: 4171,
            sha256: "8e1d5c0363d9cc824d7ac4030c7e67234c4a518566d9ad15b9275b634d2b937e"),
        Asset(path: "model.safetensors", size: 2201743416,
            sha256: "8b450164f911c252e4bf3c6814acc4baf7c1c77d9c991fa0c129da07a87ff08a"),
        Asset(path: "tokenizer.json", size: 3676772,
            sha256: "f8984687e4a92a3503d521396d454b7d68e9fdaab2a0288eb3536c7c1aa4bc20"),
        Asset(path: "vocoder.safetensors", size: 182957428,
            sha256: "ca9f684d651c06ce388a091300afac81675102c10a11b39f4454adc721fe1e73"),
        Asset(path: "voices.safetensors", size: 1789343,
            sha256: "d7d9b56e15e1a2be6a4200cfae415a86f3c91ef6122a85a1a35ff747dd6f76f1"),
    ]
    private static let studioBase = "https://huggingface.co/audio-cpp/audio.cpp-gguf/resolve/d10b30545a7488e023baf7e34833c26a431734d7/PocketTTS-GGUF/english/"
    private static let batteryBase = "https://huggingface.co/gradium/phonon-31m-en-audiocpp/resolve/2431a0781d54814ea1ddb067849a8c6f24f4aaae/"
    private static let pocket = Asset(path: "pocket-tts-english-q8_0.gguf", size: 127867968,
        sha256: "3f71cf6a51f93c2f2e554e98970a3f49fb9a98d0c64bed5a815e65be3d2ff588")
    private static let phonon = Asset(path: "phonon-31m-en-q8_0.gguf", size: 85204768,
        sha256: "0545ad0c500015477b4fbef004810d8d1ba6aca5ccc7cbcde1dc9c7ba9556b05")
    private static let voices = [
        "alba": Asset(path: "embeddings/alba.safetensors", size: 6194424,
            sha256: "69c32db63ca56843d994f81f343f62e0bf2d73f7e4c9bc73e44bb1110b1d8845"),
        "anna": Asset(path: "embeddings/anna.safetensors", size: 7816440,
            sha256: "5ea82f78db006c9fd34e32ddd5aae82674b5b32646097977436458d00af80dfa"),
        "default": Asset(path: "default-voice.safetensors", size: 256136,
            sha256: "f739e8c4c76ee7f92e7c94a82002748c8cd22e99582ac49f7b9b94cd63786e18")
    ]

    private func files(_ profile: VoiceProfile, voice: String) -> [Asset] {
        if profile.caramelBits != nil {
            return ["caramel-2-female", "caramel-2-male"].contains(voice) ? Self.caramelFiles : []
        }
        switch (profile, voice) {
        case (.studio, "alba"), (.studio, "anna"): return [Self.pocket, Self.voices[voice]!]
        case (.battery, "default"): return [Self.phonon, Self.voices["default"]!]
        default: return []
        }
    }

    private func folder(_ profile: VoiceProfile) -> URL {
        if profile.caramelBits != nil { return root.appendingPathComponent("caramel2", isDirectory: true) }
        return root.appendingPathComponent(profile == .studio ? "pocket_tts" : "gradium_phonon", isDirectory: true)
    }

    func installed(_ profile: VoiceProfile, voice: String) -> Bool {
        let assets = files(profile, voice: voice)
        return !assets.isEmpty && assets.allSatisfy { matchesSize($0, folder(profile).appendingPathComponent($0.path)) }
    }

    func model(_ profile: VoiceProfile, voice: String) throws -> String {
        guard installed(profile, voice: voice) else {
            throw ReaderFailure.message("Download \(profile.rawValue) in Voice settings first.")
        }
        let location = folder(profile)
        return (profile == .studio ? location.appendingPathComponent(Self.pocket.path) : location).path
    }

    func install(_ profile: VoiceProfile, voice: String,
                 report: @escaping @Sendable (Double) -> Void) async throws {
        let assets = files(profile, voice: voice)
        guard !assets.isEmpty else { throw ReaderFailure.message("Choose an available local voice.") }
        let total = assets.reduce(0) { $0 + $1.size }
        var done = 0
        for asset in assets {
            try Task.checkCancellation()
            let target = folder(profile).appendingPathComponent(asset.path)
            if !matchesSize(asset, target) {
                let base = profile.caramelBits != nil ? Self.caramelBase :
                    (profile == .studio ? Self.studioBase : Self.batteryBase)
                guard let url = URL(string: base + asset.path) else { throw URLError(.badURL) }
                let completed = done
                let delegate = DownloadProgress { bytes in
                    report(Double(completed + min(Int(bytes), asset.size)) / Double(total))
                }
                let (download, response) = try await URLSession.shared.download(for: URLRequest(url: url), delegate: delegate)
                defer { try? FileManager.default.removeItem(at: download) }
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      matchesSize(asset, download) else {
                    throw ReaderFailure.message("Voice download failed or had an unexpected size.")
                }
                let hash = try LibraryDisk.fingerprint(download).map { String(format: "%02x", $0) }.joined()
                guard hash == asset.sha256 else { throw ReaderFailure.message("Voice package verification failed.") }
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: target.path) {
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: download)
                } else {
                    try FileManager.default.moveItem(at: download, to: target)
                }
            }
            done += asset.size
            report(Double(done) / Double(total))
        }
    }

    private func matchesSize(_ asset: Asset, _ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == asset.size
    }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let update: @Sendable (Int64) -> Void
    init(_ update: @escaping @Sendable (Int64) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        update(totalBytesWritten)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

let speechLog = OSLog(subsystem: "com.phonon.reader.ipad", category: "Speech")

/// A single consumer owns the session between pulls. No pointer crosses the
/// actor boundary. A late cancel from a previous play must never reset its successor.
actor LocalInference {
    private var session: OpaquePointer?
    private var caramel: OpaquePointer?
    private var key: String?
    private var active: UUID?
    private var evictAfterStream = false
    private var warning: NSObjectProtocol?
    private var format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var error = [CChar](repeating: 0, count: 2048)

    deinit {
        if let warning { NotificationCenter.default.removeObserver(warning) }
        #if !targetEnvironment(simulator)
        if let caramel { caramel_close(caramel) }
        #endif
        if let session { phonon_close(session) }
    }

    private func unload() {
        #if !targetEnvironment(simulator)
        if let caramel { caramel_close(caramel) }
        #endif
        if let session { phonon_close(session) }
        session = nil
        caramel = nil
        key = nil
        evictAfterStream = false
    }

    func releaseCache() {
        if active == nil { unload() } else { evictAfterStream = true }
    }

    func cancel(_ id: UUID) {
        guard active == id else { return }
        #if !targetEnvironment(simulator)
        if let caramel { caramel_reset(caramel) }
        #endif
        if let session { phonon_reset(session) }
        active = nil
        if evictAfterStream { unload() }
    }

    func start(_ id: UUID, text: String, profile: VoiceProfile, voice: String, assets: VoiceAssets) throws {
        try Task.checkCancellation()
        if let active { cancel(active) }
        if warning == nil {
            warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                              object: nil, queue: nil) { [weak self] _ in
                Task { await self?.releaseCache() }
            }
        }
        let process = ProcessInfo.processInfo
        let thermal = process.thermalState
        guard thermal != .critical else {
            unload()
            throw ReaderFailure.message("Local narration needs to cool down. Try again later.")
        }
        var limit = thermal == .serious || process.isLowPowerModeEnabled ? 2 : (profile == .studio ? 4 : 3)
        #if PHONON_PROFILE
        if process.arguments.contains("--two-workers") { limit = 2 }
        #endif
        let workers = min(limit, max(1, process.activeProcessorCount - 1))
        let path = try assets.model(profile, voice: voice)
        if format.sampleRate != Double(profile.sampleRate) {
            format = AVAudioFormat(standardFormatWithSampleRate: Double(profile.sampleRate), channels: 1)!
        }
        if let bits = profile.caramelBits {
            #if !targetEnvironment(simulator)
            if VoiceAssets.supportsCaramel {
                let desired = "\(path)#\(bits)"
                if key != desired {
                    unload()
                    guard let opened = caramel_open(path, Int32(bits), &error, error.count) else {
                        throw ReaderFailure.message(String(cString: error))
                    }
                    caramel = opened
                    key = desired
                }
                try Task.checkCancellation()
                guard let caramel, caramel_start(caramel, text, voice, &error, error.count) else {
                    throw ReaderFailure.message(String(cString: error))
                }
                active = id
                return
            }
            #endif
            throw ReaderFailure.message("Caramel-2 needs a physical iPad with an A14 or newer GPU.")
        }
        let key = "\(path)#\(voice)#\(workers)"
        if self.key != key {
            unload()
            let trace = OSSignpostID(log: speechLog)
            os_signpost(.begin, log: speechLog, name: "Load local model", signpostID: trace, "workers=%d", workers)
            defer { os_signpost(.end, log: speechLog, name: "Load local model", signpostID: trace) }
            guard let opened = phonon_open(path, profile == .studio, Int32(workers), &error, error.count) else {
                throw ReaderFailure.message(String(cString: error))
            }
            session = opened
            self.key = key
        }
        try Task.checkCancellation()
        guard let session else { throw ReaderFailure.message("The local voice could not be loaded.") }
        guard phonon_start(session, text, voice, &error, error.count) else {
            phonon_reset(session)
            throw ReaderFailure.message(String(cString: error))
        }
        active = id
    }

    private func pull(_ id: UUID) throws -> UnsafeBufferPointer<Float>? {
        try Task.checkCancellation()
        guard active == id else { throw CancellationError() }
        guard ProcessInfo.processInfo.thermalState != .critical else {
            evictAfterStream = true
            throw ReaderFailure.message("Local narration needs to cool down. Try again later.")
        }
        var samples: UnsafePointer<Float>?
        var count = 0
        let status: Int32
        if let session {
            status = phonon_next(session, &samples, &count, &error, error.count)
        } else {
            #if !targetEnvironment(simulator)
            guard let caramel else { throw CancellationError() }
            status = caramel_next(caramel, &samples, &count, &error, error.count)
            #else
            throw CancellationError()
            #endif
        }
        guard status >= 0 else { throw ReaderFailure.message(String(cString: error)) }
        guard status != 0 else {
            active = nil
            if evictAfterStream { unload() }
            return nil
        }
        guard let samples, count > 0, count <= 15360 else {
            throw ReaderFailure.message("Invalid local audio buffer.")
        }
        return UnsafeBufferPointer(start: samples, count: count)
    }

    func next(_ id: UUID) throws -> AVAudioPCMBuffer? {
        guard let samples = try pull(id) else { return nil }
        let frames = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let output = buffer.floatChannelData?[0] else {
            throw ReaderFailure.message("Could not allocate a speech buffer.")
        }
        buffer.frameLength = frames
        var low: Float = -1, high: Float = 1
        vDSP_vclip(samples.baseAddress!, 1, &low, &high, output, 1, vDSP_Length(frames))
        return buffer
    }

    // Export is deliberately unpaced and uses the same native event path.
    func synthesize(_ text: String, profile: VoiceProfile, voice: String, assets: VoiceAssets) throws -> PCM16Wave {
        var data = Data()
        try encode(text, profile: profile, voice: voice, assets: assets) { data.append($0) }
        return try PCM16Wave(sampleRate: profile.sampleRate, samples: data)
    }

    func append(_ text: String, profile: VoiceProfile, voice: String, assets: VoiceAssets, to writer: WaveFileWriter) throws {
        try encode(text, profile: profile, voice: voice, assets: assets) { chunk in
            try writer.append(PCM16Wave(sampleRate: profile.sampleRate, samples: chunk))
        }
    }

    private func encode(_ text: String, profile: VoiceProfile, voice: String, assets: VoiceAssets,
                        consume: (Data) throws -> Void) throws {
        let id = UUID()
        try start(id, text: text, profile: profile, voice: voice, assets: assets)
        defer { cancel(id) }
        var produced = false
        var scaled = [Float](repeating: 0, count: 15360)
        var encoded = [Int16](repeating: 0, count: 15360)
        var gain: Float = 32767, low: Float = -1, high: Float = 1
        while let samples = try pull(id) {
            let length = vDSP_Length(samples.count)
            vDSP_vclip(samples.baseAddress!, 1, &low, &high, &scaled, 1, length)
            scaled.withUnsafeMutableBufferPointer { values in
                vDSP_vsmul(values.baseAddress!, 1, &gain, values.baseAddress!, 1, length)
            }
            vDSP_vfixr16(scaled, 1, &encoded, 1, length)
            try encoded.withUnsafeBytes { try consume(Data(bytes: $0.baseAddress!, count: samples.count * 2)) }
            produced = true
        }
        guard produced else { throw ReaderFailure.message("The voice returned no speech.") }
    }
}
