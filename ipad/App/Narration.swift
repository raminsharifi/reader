import AVFoundation
import MediaPlayer
import Observation
import ReaderCore
import UIKit
import os

@MainActor
@Observable
final class Narration: NSObject, AVAudioPlayerDelegate {
    enum Phase: Equatable { case stopped, loading, playing, paused }
    private(set) var phase: Phase = .stopped
    private(set) var usingFallback = false
    @ObservationIgnored var onAdvance: (() -> Bool)?
    @ObservationIgnored var onStep: ((Bool) -> Void)?
    @ObservationIgnored var onError: ((Error) -> Void)?
    @ObservationIgnored private var stream: LocalPlayback?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var prefetch: Task<PCM16Wave, Error>?
    @ObservationIgnored private var prefetchKey: CacheKey?
    @ObservationIgnored private var interruption: NSObjectProtocol?
    #if DEBUG || PHONON_PROFILE
    var streamStats: (peak: Int, drains: Int, done: Bool) {
        (stream?.highWater ?? 0, stream?.drains ?? 0, stream?.currentFinished ?? true)
    }
    #endif
    private let service: SpeechRender
    private static let audioQueue = DispatchQueue(label: "com.phonon.reader.audio-session", qos: .userInitiated)

    // Serialize audio session IPC away from the UI, including rapid stop/play pairs.
    private func activate() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            Self.audioQueue.async {
                result.resume(with: Result {
                    let audio = AVAudioSession.sharedInstance()
                    try audio.setCategory(.playback, mode: .spokenAudio)
                    try audio.setActive(true)
                })
            }
        }
        try Task.checkCancellation()
    }

    private var title = ""
    private var passage = ""
    private var speed = 1.0
    private var resumeAfterInterruption = false

    private struct CacheKey: Equatable { var text: String; var preferences: Preferences }

    init(service: SpeechRender) {
        self.service = service
        super.init()
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remoteToggle?(true) }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.remoteToggle?(nil) }
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onStep?(true) }
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onStep?(false) }
            return .success
        }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                              object: nil, queue: .main) { [weak self] notice in
            let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = notice.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self.resumeAfterInterruption = self.phase == .playing
                    self.pause()
                } else if self.resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    self.resumeAfterInterruption = false
                    self.resume()
                }
            }
        }
    }

    @ObservationIgnored var remoteToggle: ((Bool?) -> Void)?

    func play(title: String, passage: String, next: String?, preferences: Preferences, continuation: Bool) {
        if continuation, let stream, stream.follow(passage, next: next, preferences: preferences) {
            self.title = title
            self.passage = passage
            updateNowPlaying()
            return
        }
        work?.cancel()
        stopStream()
        player?.stop()
        player = nil
        if !continuation { usingFallback = false }
        let cached = prefetchKey == CacheKey(text: passage, preferences: preferences) && continuation ? prefetch : nil
        if cached == nil { prefetch?.cancel() }
        prefetch = nil
        prefetchKey = nil
        self.title = title
        self.passage = passage
        speed = preferences.speed
        phase = .loading
        updateNowPlaying()
        work = Task {
            do {
                if preferences.profile.downloadable && !usingFallback {
                    do {
                        try await playLocal(passage, next: next, preferences: preferences)
                        return
                    } catch {
                        try Task.checkCancellation()
                        // Never replay partially spoken text via a server.
                        guard error is ReaderFailure, preferences.fallbackAllowed, stream?.playing != true else { throw error }
                        stopStream()
                        usingFallback = true
                    }
                }
                let wave: PCM16Wave
                if let cached {
                    do { wave = try await cached.value }
                    catch { wave = try await render(passage, preferences: preferences) }
                } else {
                    wave = try await render(passage, preferences: preferences)
                }
                try Task.checkCancellation()
                try await activate()
                let audio = try AVAudioPlayer(data: wave.data)
                audio.enableRate = true
                audio.rate = Float(speed)
                audio.delegate = self
                player = audio
                guard audio.play() else { throw ReaderFailure.message("Could not start audio playback.") }
                phase = .playing
                updateNowPlaying()
                if let next, preferences.profile != .system {
                    prefetchKey = CacheKey(text: next, preferences: preferences)
                    let fallback = usingFallback
                    prefetch = Task { try await service.render(next, preferences: preferences, forceServer: fallback) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                onError?(error)
            }
        }
    }

    private func playLocal(_ passage: String, next: String?, preferences: Preferences) async throws {
        let trace = OSSignpostID(log: speechLog)
        os_signpost(.event, log: speechLog, name: "Stream requested", signpostID: trace)
        try await activate()
        let output = LocalPlayback(passage, next: next, preferences: preferences, trace: trace)
        output.setSpeed(speed)
        stream = output
        output.onStart = { [weak self] in
            self?.phase = .playing
            self?.updateNowPlaying()
        }
        output.onBoundary = { [weak self] in
            guard let self else { return }
            if self.onAdvance?() != true { self.stop() }
        }
        try await output.run(service)
    }

    private func stopStream() {
        guard let stream else { return }
        stream.stop()
        self.stream = nil
        Task { [local = service.local] in await local.cancel(stream.id) }
    }

    private func render(_ text: String, preferences: Preferences) async throws -> PCM16Wave {
        do {
            return try await service.render(text, preferences: preferences, forceServer: usingFallback)
        } catch {
            try Task.checkCancellation()
            guard preferences.fallbackAllowed, !usingFallback else { throw error }
            let result = try await service.render(text, preferences: preferences, forceServer: true)
            try Task.checkCancellation()
            usingFallback = true
            return result
        }
    }

    func setSpeed(_ speed: Double) {
        self.speed = speed
        player?.rate = Float(speed)
        stream?.setSpeed(speed)
        updateNowPlaying()
    }

    func pause() {
        if phase == .loading { stop(); return }
        guard phase == .playing else { return }
        stream?.pause()
        player?.pause()
        phase = .paused
        updateNowPlaying()
    }

    func resume() {
        guard phase == .paused else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if let stream {
                try stream.resume()
                if phase == .stopped { return }
            } else if player?.play() != true {
                throw ReaderFailure.message("Could not resume audio playback.")
            }
            phase = .playing
            updateNowPlaying()
        } catch { stop(); onError?(error) }
    }

    func releaseVoice() {
        Task { [local = service.local] in await local.releaseCache() }
    }

    func stop() {
        let wasActive = phase != .stopped
        work?.cancel()
        work = nil
        stopStream()
        prefetch?.cancel()
        prefetch = nil
        prefetchKey = nil
        player?.stop()
        player = nil
        phase = .stopped
        usingFallback = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if wasActive {
            Self.audioQueue.async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func updateNowPlaying() {
        guard phase != .stopped else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyAlbumTitle: passage,
            MPMediaItemPropertyPlaybackDuration: player?.duration ?? 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player?.currentTime ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .playing ? speed : 0
        ]
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == identity else { return }
            if !flag {
                stop()
                onError?(ReaderFailure.message("Narration could not finish playback."))
            } else if onAdvance?() != true {
                stop()
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == identity else { return }
            stop()
            onError?(error ?? ReaderFailure.message("Could not decode speech audio."))
        }
    }
}

/// One engine per continuous reading run. Keep the displayed sentence and
/// at most one successor, sharing the same credits across the boundary.
@MainActor
private final class LocalPlayback {
    @MainActor private final class Sentence {
        let text: String
        var started = false
        var finished = false
        var scheduled = 0
        var pending = 0
        init(_ text: String) { self.text = text }
    }

    let id = UUID()
    let trace: OSSignpostID
    let preferences: Preferences
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var queue: [Sentence]
    private var waiter: CheckedContinuation<Void, Never>?
    var currentFinished: Bool { queue.first?.finished ?? true }
    private var paused = false
    private var stopped = false
    private var queued = 0
    private(set) var highWater = 0
    private(set) var drains = 0
    private(set) var playing = false
    var onStart: (() -> Void)?
    var onBoundary: (() -> Void)?

    init(_ passage: String, next: String?, preferences: Preferences, trace: OSSignpostID) {
        self.trace = trace
        self.preferences = preferences
        queue = [Sentence(passage)]
        if let next { queue.append(Sentence(next)) }
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(preferences.profile.sampleRate), channels: 1)!
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        #if PHONON_PROFILE
        if ProcessInfo.processInfo.arguments.contains("--integration-smoke") {
            engine.mainMixerNode.outputVolume = 0
        }
        #endif
    }

    func follow(_ passage: String, next: String?, preferences: Preferences) -> Bool {
        guard queue.first?.text == passage, self.preferences.profile == preferences.profile,
              self.preferences.localVoice == preferences.localVoice else { return false }
        if let next { queue.append(Sentence(next)) }
        wake()
        return true
    }

    func setSpeed(_ speed: Double) { pitch.rate = Float(speed) }
    func pause() { paused = true; node.pause() }

    func resume() throws {
        if !engine.isRunning { try engine.start() }
        paused = false
        node.play()
        advanceIfReady()
        wake()
    }

    func stop() {
        stopped = true
        wake()
        node.stop()
        engine.stop()
        os_signpost(.event, log: speechLog, name: "Stream stopped", signpostID: trace,
                    "peakBuffers=%d emptyWhileGenerating=%d", highWater, drains)
    }

    private func wake() {
        let pending = waiter
        waiter = nil
        pending?.resume()
    }

    private func advanceIfReady() {
        guard !paused, !stopped, let current = queue.first, current.finished, current.pending == 0 else { return }
        queue.removeFirst()
        os_signpost(.event, log: speechLog, name: "Sentence played", signpostID: trace)
        onBoundary?()
    }

    func run(_ service: SpeechRender) async throws {
        let voice = preferences.localVoice
        while !stopped {
            try Task.checkCancellation()
            let reduced = ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.isLowPowerModeEnabled
            let limit = preferences.profile.caramelBits == nil ? (reduced ? 5 : 10) : (reduced ? 2 : 4)
            guard !paused, queued < limit,
                  let sentence = queue.first(where: { !$0.finished }),
                  !reduced || sentence === queue.first else {
                await withCheckedContinuation { waiter = $0 }
                continue
            }
            if !sentence.started {
                try await service.local.start(id, text: sentence.text, profile: preferences.profile,
                                              voice: voice, assets: service.models)
                sentence.started = true
            }
            let buffer = try await service.local.next(id)
            try Task.checkCancellation()
            guard let buffer else {
                guard sentence.scheduled > 0 else { throw ReaderFailure.message("The voice returned no speech.") }
                sentence.finished = true
                advanceIfReady()
                continue
            }
            if sentence.scheduled == 0 {
                os_signpost(.event, log: speechLog, name: "First PCM", signpostID: trace,
                            "frames=%d", buffer.frameLength)
            }
            if !playing { try engine.start() }
            queued += 1
            highWater = max(highWater, queued)
            sentence.scheduled += 1
            sentence.pending += 1
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.stopped else { return }
                    self.queued -= 1
                    sentence.pending -= 1
                    if self.queued == 0 && !sentence.finished && !self.paused {
                        self.drains += 1
                        os_signpost(.event, log: speechLog, name: "Queue empty during synthesis", signpostID: self.trace)
                    }
                    self.advanceIfReady()
                    self.wake()
                }
            }
            if !playing {
                node.play()
                playing = true
                os_signpost(.event, log: speechLog, name: "Node started", signpostID: trace)
                onStart?()
            }
        }
    }
}

struct SpeechRender: Sendable {
    let server: SpeechClient
    let models: VoiceAssets
    let local = LocalInference()

    func render(_ text: String, preferences: Preferences, forceServer: Bool = false) async throws -> PCM16Wave {
        if forceServer || preferences.profile == .server {
            guard let model = preferences.serverModel else {
                throw ReaderFailure.message("Choose a model in Homelab Server settings.")
            }
            return try await PCM16Wave(data: server.synthesize(preferences.serverURL, model: model,
                                                             voice: preferences.serverVoice, text: text))
        }
        if preferences.profile.downloadable {
            let voice = preferences.localVoice
            return try await local.synthesize(text, profile: preferences.profile, voice: voice, assets: models)
        }
        return try await AppleVoice().render(text, identifier: preferences.appleVoice)
    }
}

@MainActor
private final class AppleVoice {
    private let synthesizer = AVSpeechSynthesizer()

    func render(_ text: String, identifier: String) async throws -> PCM16Wave {
        let utterance = AVSpeechUtterance(string: text)
        if !identifier.isEmpty { utterance.voice = AVSpeechSynthesisVoice(identifier: identifier) }
        let collector = ApplePCM()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if collector.start(continuation) {
                    synthesizer.write(utterance) { buffer in collector.append(buffer) }
                }
            }
        } onCancel: {
            collector.cancel()
            Task { @MainActor in self.synthesizer.stopSpeaking(at: .immediate) }
        }
    }
}

private final class ApplePCM: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PCM16Wave, Error>?
    private var data = Data()
    private var rate = 0

    private var cancelled = false

    func start(_ continuation: CheckedContinuation<PCM16Wave, Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        return true
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        let pending = continuation
        continuation = nil
        pending?.resume(throwing: CancellationError())
    }

    func append(_ buffer: AVAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let pending = continuation, let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength == 0 {
            continuation = nil
            pending.resume(with: Result { try PCM16Wave(sampleRate: rate, samples: data) })
        } else {
            rate = Int(pcm.format.sampleRate)
            let count = Int(pcm.frameLength)
            let stride = pcm.stride
            if let samples = pcm.int16ChannelData?[0] {
                for index in 0..<count { append(samples[index * stride]) }
            } else if let samples = pcm.floatChannelData?[0] {
                for index in 0..<count {
                    let value = samples[index * stride]
                    append(value.isFinite ? Int16((min(1, max(-1, value)) * 32767).rounded()) : 0)
                }
            } else {
                continuation = nil
                pending.resume(throwing: ReaderFailure.message("Apple Voice returned an unsupported sample format."))
            }
        }
    }

    private func append(_ sample: Int16) {
        var little = sample.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
