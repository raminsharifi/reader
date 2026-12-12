@preconcurrency import AVFAudio
import Foundation
import ReaderCore

/// Asynchronous lifecycle events reported by an ``AudioPlaybackOutput``.
public enum AudioOutputEvent: Sendable, Equatable {
    case finished(playbackID: UInt64)
    case failed(playbackID: UInt64, error: ReaderError)
}

/// Injectable low-level audio output backend used by ``AudioPlaybackService``.
///
/// Production uses ``AVAudioEngineOutput``; deterministic tests inject a controlled fake output.
public protocol AudioPlaybackOutput: Sendable {
    /// Whether this output supports pitch-preserving live playback rate adjustments without re-synthesis.
    var supportsLiveRate: Bool { get }

    /// Registers the event callback invoked for real audible completion or playback errors.
    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void)

    /// Begins playing decoded PCM audio at its native sample rate with the specified playback ID, rate, and volume.
    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws

    /// Pauses active audio playback at the current frame.
    func pause()

    /// Resumes previously paused audio playback.
    func resume() throws

    /// Immediately stops playback and invalidates any in-flight completion callbacks.
    func stop()

    /// Updates live pitch-preserving playback rate (clamped to `0.5...2.0`).
    func setRate(_ rate: Double)

    /// Updates output volume (clamped to `0.0...1.0`).
    func setVolume(_ volume: Double)
}

/// Thin internal adapter over `AVAudioEngine`, `AVAudioPlayerNode`, and `AVAudioUnitTimePitch`
/// enabling deterministic unit tests of engine lifecycle, interruption ordering, and recovery
/// without mutating system audio devices or volume.
internal protocol AudioEngineDriver: AnyObject {
    var isEngineRunning: Bool { get }
    var isPlayerPlaying: Bool { get }

    func attachNodesIfNeeded(
        rate: Float,
        volume: Float,
        onConfigurationChange: @escaping @Sendable () -> Void
    )
    func reconnectGraph(format: AVAudioFormat)
    func setTimePitchRate(_ rate: Float)
    func setOutputVolume(_ volume: Float)
    func startEngine() throws
    func pauseEngine()
    func stopEngine()
    func stopAndResetPlayer()
    func pausePlayer()
    func playPlayer()
    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @Sendable () -> Void
    )
    func invalidate()
}

private final class SystemAVAudioEngineDriver: AudioEngineDriver, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var nodesAttached = false
    private var configurationObserver: (any NSObjectProtocol)?

    var isEngineRunning: Bool {
        engine.isRunning
    }

    var isPlayerPlaying: Bool {
        playerNode.isPlaying
    }

    func attachNodesIfNeeded(
        rate: Float,
        volume: Float,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) {
        guard !nodesAttached else { return }
        engine.attach(playerNode)
        engine.attach(timePitch)
        timePitch.pitch = 0.0
        timePitch.rate = rate
        timePitch.bypass = false
        engine.mainMixerNode.outputVolume = volume
        nodesAttached = true

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { _ in
            onConfigurationChange()
        }
    }

    func reconnectGraph(format: AVAudioFormat) {
        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(timePitch)
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
    }

    func setTimePitchRate(_ rate: Float) {
        timePitch.pitch = 0.0
        timePitch.rate = rate
        timePitch.bypass = false
    }

    func setOutputVolume(_ volume: Float) {
        engine.mainMixerNode.outputVolume = volume
    }

    func startEngine() throws {
        engine.prepare()
        try engine.start()
    }

    func pauseEngine() {
        if engine.isRunning {
            engine.pause()
        }
    }

    func stopEngine() {
        if engine.isRunning {
            engine.stop()
        }
    }

    func stopAndResetPlayer() {
        guard nodesAttached else { return }
        playerNode.stop()
        playerNode.reset()
    }

    func pausePlayer() {
        guard nodesAttached else { return }
        playerNode.pause()
    }

    func playPlayer() {
        guard nodesAttached else { return }
        playerNode.play()
    }

    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @Sendable () -> Void
    ) {
        playerNode.scheduleBuffer(
            buffer,
            at: nil,
            options: [],
            completionCallbackType: .dataPlayedBack
        ) { _ in
            completion()
        }
    }

    func invalidate() {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        if nodesAttached {
            playerNode.stop()
            playerNode.reset()
        }
        if engine.isRunning {
            engine.stop()
        }
    }
}

/// Production macOS audio output backed by `AVAudioEngine`, `AVAudioPlayerNode`, and `AVAudioUnitTimePitch`.
///
/// Audio graph: `AVAudioPlayerNode` -> `AVAudioUnitTimePitch` -> `mainMixerNode` -> `outputNode`.
/// Dynamically matches the decoded WAV's actual sample rate and channel layout, applies pitch-preserving
/// live rate changes (`0.5...2.0`) without re-synthesis, controls volume (`0.0...1.0`) via the main mixer,
/// serializes AVFoundation completion and configuration-change callbacks onto a dedicated queue off the
/// AVFoundation callback context, distinguishes hardware interruptions from natural completion, preserves
/// terminal completions across pause/resume races, and suspends the engine when idle.
public final class AVAudioEngineOutput: AudioPlaybackOutput, @unchecked Sendable {
    /// Default idle delay before suspending an inactive audio engine to release hardware I/O.
    public static let defaultIdleEngineSuspendDelay: TimeInterval = 2.0

    public let supportsLiveRate: Bool = true

    private enum PausedCompletion: Equatable {
        case none
        /// `.dataPlayedBack` was observed while the audio engine was still actively running.
        case confirmedNatural
        /// `.dataPlayedBack` arrived after the idle timer had already paused the engine.
        /// Treated as ambiguous (typically a hardware route/configuration reset flushing the
        /// player node before `.AVAudioEngineConfigurationChange` is delivered) and never
        /// promoted to a natural finish.
        case ambiguousAfterIdleSuspend
    }

    private enum LifecycleState: Equatable {
        case idle
        case playing(playbackID: UInt64)
        case paused(playbackID: UInt64, completion: PausedCompletion)
        case completed(playbackID: UInt64)
    }

    /// Serializes control-plane mutations on the audio engine driver and lifecycle state.
    /// Never acquired synchronously on AVFoundation callback threads.
    private let engineLock = NSLock()
    /// Strict leaf lock protecting `engineGeneration` and `isIdleSuspendedSnapshot` for
    /// lock-order-safe snapshotting inside AVFoundation completion and configuration callbacks.
    private let generationLock = NSLock()
    /// Strict leaf lock protecting `eventHandler` so events are always emitted outside `engineLock`.
    private let handlerLock = NSLock()
    /// Dedicated serial queue for all AVFoundation callback handling and idle suspension timers.
    private let callbackQueue = DispatchQueue(
        label: "com.phonon.reader.audio-output.callbacks",
        qos: .userInitiated
    )

    private let driver: any AudioEngineDriver
    private let idleSuspendDelay: TimeInterval
    private let beforePlaybackCompletionHandling: (@Sendable (UInt64) -> Void)?
    private let beforeConfigurationChangeHandling: (@Sendable () -> Void)?

    private var nodesAttached = false
    private var connectedSampleRate: Double?
    private var connectedChannelCount: AVAudioChannelCount?
    private var currentRate: Float = Float(ReaderPreferences.defaultSpeed)
    private var currentVolume: Float = Float(ReaderPreferences.defaultVolume)

    private var lifecycleState: LifecycleState = .idle
    private var isEngineSuspendedForIdle = false
    private var isIdleSuspendedSnapshot = false
    private var idleSuspendedInterruptionGeneration: UInt64?
    private var idleSuspendWorkItem: DispatchWorkItem?
    private var idleSuspendToken: UInt64 = 0
    private var engineGeneration: UInt64 = 0
    private var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?

    public convenience init() {
        self.init(
            driver: SystemAVAudioEngineDriver(),
            idleSuspendDelay: Self.defaultIdleEngineSuspendDelay,
            beforePlaybackCompletionHandling: nil,
            beforeConfigurationChangeHandling: nil
        )
    }

    internal init(
        driver: any AudioEngineDriver,
        idleSuspendDelay: TimeInterval = AVAudioEngineOutput.defaultIdleEngineSuspendDelay,
        beforePlaybackCompletionHandling: (@Sendable (UInt64) -> Void)? = nil,
        beforeConfigurationChangeHandling: (@Sendable () -> Void)? = nil
    ) {
        self.driver = driver
        self.idleSuspendDelay = idleSuspendDelay
        self.beforePlaybackCompletionHandling = beforePlaybackCompletionHandling
        self.beforeConfigurationChangeHandling = beforeConfigurationChangeHandling
    }

    deinit {
        idleSuspendWorkItem?.cancel()
        idleSuspendWorkItem = nil
        driver.invalidate()
    }

    public func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        handlerLock.withLock {
            eventHandler = handler
        }
    }

    public func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        let buffer = try Self.makePCMBuffer(from: audio)

        try engineLock.withLock {
            cancelIdleSuspendLocked()

            let clampedRate = Float(Self.clampRate(rate))
            let clampedVolume = Float(Self.clampVolume(volume))
            currentRate = clampedRate
            currentVolume = clampedVolume

            // If replacing an ambiguously interrupted idle-suspended playback before its
            // completion or configuration-change callback ran, force a clean graph reconnect.
            let hadIdleSuspendedInterruption = generationLock.withLock {
                idleSuspendedInterruptionGeneration == engineGeneration
            }
            if hadIdleSuspendedInterruption {
                connectedSampleRate = nil
                connectedChannelCount = nil
            } else if case .paused(_, completion: .ambiguousAfterIdleSuspend) = lifecycleState {
                connectedSampleRate = nil
                connectedChannelCount = nil
            }

            // Invalidate any previous playback token and any deferred completion before
            // tearing down the player node so callbacks fired by stop() are ignored.
            lifecycleState = .idle
            setIdleSuspendedLocked(false)

            ensureNodesAttachedLocked()

            driver.stopAndResetPlayer()

            let targetSampleRate = buffer.format.sampleRate
            let targetChannels = buffer.format.channelCount
            if connectedSampleRate != targetSampleRate || connectedChannelCount != targetChannels {
                driver.reconnectGraph(format: buffer.format)
                connectedSampleRate = targetSampleRate
                connectedChannelCount = targetChannels
            }

            driver.setTimePitchRate(clampedRate)
            driver.setOutputVolume(clampedVolume)

            if !driver.isEngineRunning {
                do {
                    try driver.startEngine()
                } catch {
                    connectedSampleRate = nil
                    connectedChannelCount = nil
                    throw ReaderError.playbackFailed(
                        message: "Could not start the audio engine: \(error.localizedDescription)"
                    )
                }
            }

            generationLock.withLock {
                engineGeneration &+= 1
                idleSuspendedInterruptionGeneration = nil
            }

            lifecycleState = .playing(playbackID: playbackID)
            driver.scheduleBuffer(buffer) { [weak self] in
                self?.enqueuePlaybackCompleted(playbackID: playbackID)
            }
            driver.playPlayer()
        }
    }

    public func pause() {
        engineLock.withLock {
            guard case let .playing(playbackID) = lifecycleState, nodesAttached else {
                return
            }
            lifecycleState = .paused(playbackID: playbackID, completion: .none)
            driver.pausePlayer()
            scheduleIdleSuspendLocked()
        }
    }

    public func resume() throws {
        var eventToEmit: AudioOutputEvent?

        try engineLock.withLock {
            cancelIdleSuspendLocked()

            switch lifecycleState {
            case .idle, .playing, .completed:
                return

            case let .paused(playbackID, completion: .confirmedNatural):
                // Playback finished naturally while paused; reconcile terminal completion once
                // without attempting to restart an empty player node.
                lifecycleState = .completed(playbackID: playbackID)
                setIdleSuspendedLocked(false)
                eventToEmit = .finished(playbackID: playbackID)
                scheduleIdleSuspendLocked()

            case .paused(_, completion: .ambiguousAfterIdleSuspend):
                // A buffer completion arrived after idle suspension without a confirmed natural
                // finish (e.g. hardware interruption before its configuration-change notification).
                // Never fabricate a natural finish or restart an empty player node.
                connectedSampleRate = nil
                connectedChannelCount = nil
                lifecycleState = .idle
                setIdleSuspendedLocked(false)
                if nodesAttached {
                    driver.stopAndResetPlayer()
                }
                throw ReaderError.playbackFailed(
                    message: "Audio output configuration changed during playback."
                )

            case let .paused(playbackID, completion: .none):
                guard nodesAttached else {
                    return
                }

                if !driver.isEngineRunning {
                    if !isEngineSuspendedForIdle {
                        // Engine stopped unexpectedly while paused (e.g. hardware route change
                        // before its notification arrived on the callback queue).
                        connectedSampleRate = nil
                        connectedChannelCount = nil
                        lifecycleState = .idle
                        setIdleSuspendedLocked(false)
                        driver.stopAndResetPlayer()
                        throw ReaderError.playbackFailed(
                            message: "Audio output configuration changed during playback."
                        )
                    }
                    do {
                        try driver.startEngine()
                    } catch {
                        connectedSampleRate = nil
                        connectedChannelCount = nil
                        lifecycleState = .idle
                        setIdleSuspendedLocked(false)
                        driver.stopAndResetPlayer()
                        throw ReaderError.playbackFailed(
                            message: "Could not resume the audio engine: \(error.localizedDescription)"
                        )
                    }
                }

                setIdleSuspendedLocked(false)
                driver.setTimePitchRate(currentRate)
                driver.setOutputVolume(currentVolume)
                lifecycleState = .playing(playbackID: playbackID)
                driver.playPlayer()
            }
        }

        if let eventToEmit {
            emitEvent(eventToEmit)
        }
    }

    public func stop() {
        engineLock.withLock {
            cancelIdleSuspendLocked()
            lifecycleState = .idle
            setIdleSuspendedLocked(false)
            if nodesAttached {
                driver.stopAndResetPlayer()
            }
            if driver.isEngineRunning {
                driver.stopEngine()
            }
        }
    }

    public func setRate(_ rate: Double) {
        engineLock.withLock {
            let clamped = Float(Self.clampRate(rate))
            currentRate = clamped
            if nodesAttached {
                driver.setTimePitchRate(clamped)
            }
        }
    }

    public func setVolume(_ volume: Double) {
        engineLock.withLock {
            let clamped = Float(Self.clampVolume(volume))
            currentVolume = clamped
            if nodesAttached {
                driver.setOutputVolume(clamped)
            }
        }
    }

    /// Converts ``DecodedAudio`` into an `AVAudioPCMBuffer` preserving its exact sample rate.
    ///
    /// Validates every channel's length, sample rate, and decoded memory bounds before any
    /// downmix indexing or unsafe buffer copy. Downmixes streams with more than 2 channels to
    /// stereo so `AVAudioUnitTimePitch` can process them safely.
    static func makePCMBuffer(from audio: DecodedAudio) throws(ReaderError) -> AVAudioPCMBuffer {
        guard audio.channels.count == audio.channelCount else {
            throw .playbackFailed(
                message: "Decoded audio channel count (\(audio.channels.count)) does not match metadata (\(audio.channelCount))."
            )
        }
        guard !audio.channels.isEmpty else {
            throw .emptyAudioPayload
        }
        guard audio.channels.count <= Int(WAVDecoder.maxSupportedChannels) else {
            throw .playbackFailed(message: "Unsupported audio channel count: \(audio.channels.count).")
        }
        for (index, channel) in audio.channels.enumerated() where channel.count != audio.frameCount {
            throw .playbackFailed(
                message: "Decoded audio channel \(index) has \(channel.count) frame(s), expected \(audio.frameCount)."
            )
        }
        guard audio.frameCount > 0 else {
            throw .emptyAudioPayload
        }
        guard audio.sampleRate.isFinite,
              audio.sampleRate >= Double(WAVDecoder.minSupportedSampleRate),
              audio.sampleRate <= Double(WAVDecoder.maxSupportedSampleRate)
        else {
            throw .playbackFailed(message: "Unsupported audio sample rate: \(audio.sampleRate) Hz.")
        }
        try WAVDecoder.validateDecodedMemoryBudget(
            channelCount: audio.channelCount,
            frameCount: audio.frameCount
        )
        guard audio.frameCount <= Int(AVAudioFrameCount.max) else {
            throw .playbackFailed(message: "Audio buffer frame count exceeds AVAudioPCMBuffer capacity.")
        }

        let targetChannels: [[Float]]
        if audio.channelCount <= 2 {
            targetChannels = audio.channels
        } else {
            var left = Array(repeating: Float(0), count: audio.frameCount)
            var right = Array(repeating: Float(0), count: audio.frameCount)
            var leftCount = 0
            var rightCount = 0
            for (index, channel) in audio.channels.enumerated() {
                if index.isMultiple(of: 2) {
                    leftCount += 1
                    for frame in 0..<audio.frameCount {
                        left[frame] += channel[frame]
                    }
                } else {
                    rightCount += 1
                    for frame in 0..<audio.frameCount {
                        right[frame] += channel[frame]
                    }
                }
            }
            if leftCount > 1 {
                let scale = 1.0 / Float(leftCount)
                for frame in 0..<audio.frameCount {
                    left[frame] *= scale
                }
            }
            if rightCount > 1 {
                let scale = 1.0 / Float(rightCount)
                for frame in 0..<audio.frameCount {
                    right[frame] *= scale
                }
            }
            targetChannels = [left, right]
        }

        let channelCount = AVAudioChannelCount(targetChannels.count)
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: audio.sampleRate,
            channels: channelCount
        ) else {
            throw .playbackFailed(
                message: "Could not create AVAudioFormat for \(audio.sampleRate) Hz, \(channelCount) channel(s)."
            )
        }

        let frameCapacity = AVAudioFrameCount(audio.frameCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity),
              let channelData = buffer.floatChannelData
        else {
            throw .playbackFailed(message: "Could not allocate AVAudioPCMBuffer.")
        }

        buffer.frameLength = frameCapacity
        guard targetChannels.count == Int(format.channelCount) else {
            throw .playbackFailed(message: "Audio output channel count mismatch.")
        }
        for (channelIndex, samples) in targetChannels.enumerated() {
            guard samples.count == audio.frameCount else {
                throw .playbackFailed(
                    message: "Audio channel \(channelIndex) has \(samples.count) frame(s), expected \(audio.frameCount)."
                )
            }
            samples.withUnsafeBufferPointer { source in
                guard let baseAddress = source.baseAddress else { return }
                channelData[channelIndex].update(from: baseAddress, count: audio.frameCount)
            }
        }
        return buffer
    }

    // MARK: - Serialized Callback Handling

    private func ensureNodesAttachedLocked() {
        guard !nodesAttached else { return }
        driver.attachNodesIfNeeded(rate: currentRate, volume: currentVolume) { [weak self] in
            self?.enqueueConfigurationChange()
        }
        nodesAttached = true
    }

    private func enqueuePlaybackCompleted(playbackID: UInt64) {
        let observedIdleSuspended = generationLock.withLock {
            if isIdleSuspendedSnapshot {
                idleSuspendedInterruptionGeneration = engineGeneration
                return true
            }
            return false
        }
        let hook = beforePlaybackCompletionHandling
        callbackQueue.async { [weak self] in
            hook?(playbackID)
            self?.handlePlaybackCompleted(
                playbackID: playbackID,
                observedIdleSuspended: observedIdleSuspended
            )
        }
    }

    private func enqueueConfigurationChange() {
        let observedGeneration = generationLock.withLock { engineGeneration }
        let hook = beforeConfigurationChangeHandling
        callbackQueue.async { [weak self] in
            hook?()
            self?.handleConfigurationChange(observedGeneration: observedGeneration)
        }
    }

    internal func drainCallbacksForTesting() async {
        await withCheckedContinuation { continuation in
            callbackQueue.async {
                continuation.resume()
            }
        }
    }

    private func handlePlaybackCompleted(playbackID: UInt64, observedIdleSuspended: Bool) {
        var eventToEmit: AudioOutputEvent?

        engineLock.withLock {
            switch lifecycleState {
            case .idle, .completed:
                return

            case let .playing(activeID) where activeID == playbackID:
                if observedIdleSuspended || !driver.isEngineRunning || !driver.isPlayerPlaying {
                    // Hardware/route change either flushed this buffer while the engine was
                    // idle-suspended (even if resume() restarted engine/player before this
                    // callback acquired engineLock) or stopped the engine/player before its
                    // configuration-change notification arrived. Fail once and never emit a
                    // false natural finish.
                    failActivePlaybackForConfigurationChangeLocked(
                        playbackID: playbackID,
                        eventToEmit: &eventToEmit
                    )
                } else {
                    lifecycleState = .completed(playbackID: playbackID)
                    eventToEmit = .finished(playbackID: playbackID)
                    scheduleIdleSuspendLocked()
                }

            case let .paused(activeID, completion: .none) where activeID == playbackID:
                if observedIdleSuspended {
                    if !driver.isEngineRunning && isEngineSuspendedForIdle {
                        // Callback fired after the idle timer had already paused the engine
                        // and the engine is still idle-suspended. Mark as ambiguous so
                        // configuration-change invalidates it as a failure and resume() never
                        // fabricates a false finish.
                        lifecycleState = .paused(playbackID: activeID, completion: .ambiguousAfterIdleSuspend)
                    } else {
                        // Callback fired while idle-suspended and state moved on (e.g. resume()
                        // restarted the engine followed by pause(), or the engine stopped
                        // unexpectedly). Fail once and never promote to a confirmed finish.
                        failActivePlaybackForConfigurationChangeLocked(
                            playbackID: playbackID,
                            eventToEmit: &eventToEmit
                        )
                    }
                } else if driver.isEngineRunning {
                    // Engine is actively running; confirmed natural tail completion while paused.
                    lifecycleState = .paused(playbackID: activeID, completion: .confirmedNatural)
                } else if isEngineSuspendedForIdle {
                    // Callback fired on the audio thread before idle suspension paused a
                    // running engine; preserve as a confirmed natural completion.
                    lifecycleState = .paused(playbackID: activeID, completion: .confirmedNatural)
                    setIdleSuspendedLocked(false)
                } else {
                    // Engine stopped unexpectedly while not idle-suspended (hardware interruption
                    // arriving before its configuration-change notification).
                    failActivePlaybackForConfigurationChangeLocked(
                        playbackID: playbackID,
                        eventToEmit: &eventToEmit
                    )
                }

            default:
                return
            }
        }

        if let eventToEmit {
            emitEvent(eventToEmit)
        }
    }

    private func failActivePlaybackForConfigurationChangeLocked(
        playbackID: UInt64,
        eventToEmit: inout AudioOutputEvent?
    ) {
        cancelIdleSuspendLocked()
        connectedSampleRate = nil
        connectedChannelCount = nil
        lifecycleState = .idle
        setIdleSuspendedLocked(false)
        if nodesAttached {
            driver.stopAndResetPlayer()
        }
        if driver.isEngineRunning {
            driver.stopEngine()
        }
        eventToEmit = .failed(
            playbackID: playbackID,
            error: .playbackFailed(message: "Audio output configuration changed during playback.")
        )
    }

    private func handleConfigurationChange(observedGeneration: UInt64) {
        var eventToEmit: AudioOutputEvent?

        engineLock.withLock {
            let currentGeneration = generationLock.withLock { engineGeneration }
            guard observedGeneration == currentGeneration else {
                // Notification belongs to an engine generation that has already been recovered.
                return
            }

            cancelIdleSuspendLocked()
            connectedSampleRate = nil
            connectedChannelCount = nil
            setIdleSuspendedLocked(false)

            switch lifecycleState {
            case let .playing(id),
                 let .paused(id, completion: .none),
                 let .paused(id, completion: .ambiguousAfterIdleSuspend):
                lifecycleState = .idle
                if nodesAttached {
                    driver.stopAndResetPlayer()
                }
                if driver.isEngineRunning {
                    driver.stopEngine()
                }
                eventToEmit = .failed(
                    playbackID: id,
                    error: .playbackFailed(message: "Audio output configuration changed during playback.")
                )

            case .paused(_, completion: .confirmedNatural), .idle, .completed:
                if nodesAttached {
                    driver.stopAndResetPlayer()
                }
            }
        }

        if let eventToEmit {
            emitEvent(eventToEmit)
        }
    }

    // MARK: - Idle Engine Suspension

    private func setIdleSuspendedLocked(_ suspended: Bool) {
        isEngineSuspendedForIdle = suspended
        generationLock.withLock {
            isIdleSuspendedSnapshot = suspended
        }
    }

    private func scheduleIdleSuspendLocked() {
        cancelIdleSuspendLocked()
        guard idleSuspendDelay >= 0 else { return }

        let expectedGeneration = generationLock.withLock { engineGeneration }
        idleSuspendToken &+= 1
        let expectedToken = idleSuspendToken
        let workItem = DispatchWorkItem { [weak self] in
            self?.handleIdleSuspend(
                expectedGeneration: expectedGeneration,
                expectedToken: expectedToken
            )
        }
        idleSuspendWorkItem = workItem
        callbackQueue.asyncAfter(deadline: .now() + idleSuspendDelay, execute: workItem)
    }

    private func cancelIdleSuspendLocked() {
        idleSuspendToken &+= 1
        idleSuspendWorkItem?.cancel()
        idleSuspendWorkItem = nil
    }

    private func handleIdleSuspend(expectedGeneration: UInt64, expectedToken: UInt64) {
        engineLock.withLock {
            let currentGeneration = generationLock.withLock { engineGeneration }
            guard expectedGeneration == currentGeneration, expectedToken == idleSuspendToken else {
                return
            }
            idleSuspendWorkItem = nil

            switch lifecycleState {
            case .idle, .completed, .paused(_, completion: .confirmedNatural):
                if driver.isEngineRunning {
                    driver.stopEngine()
                }
                setIdleSuspendedLocked(false)

            case .paused(_, completion: .none):
                if driver.isEngineRunning {
                    setIdleSuspendedLocked(true)
                    driver.pauseEngine()
                }

            case .paused(_, completion: .ambiguousAfterIdleSuspend), .playing:
                return
            }
        }
    }

    // MARK: - Helpers

    private func emitEvent(_ event: AudioOutputEvent) {
        let handler = handlerLock.withLock { eventHandler }
        handler?(event)
    }

    private static func clampRate(_ rate: Double) -> Double {
        guard !rate.isNaN else {
            return ReaderPreferences.defaultSpeed
        }
        return min(max(rate, ReaderPreferences.speedRange.lowerBound), ReaderPreferences.speedRange.upperBound)
    }

    private static func clampVolume(_ volume: Double) -> Double {
        guard !volume.isNaN else {
            return ReaderPreferences.defaultVolume
        }
        return min(max(volume, ReaderPreferences.volumeRange.lowerBound), ReaderPreferences.volumeRange.upperBound)
    }
}
