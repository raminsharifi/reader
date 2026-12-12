@preconcurrency import AVFAudio
import Foundation
@testable import ReaderAudio
import ReaderCore
import Testing

enum WAVFixtureBuilder {
    enum Encoding {
        case pcm8
        case pcm16
        case pcm24
        case pcm32
        case float32
        case float64
        case extensiblePCM16
        case extensibleFloat32
    }

    static func makeWAV(
        sampleRate: UInt32 = 24_000,
        channels: UInt16 = 1,
        frameCount: Int = 240,
        encoding: Encoding = .pcm16,
        sampleGenerator: ((Int, Int) -> Double)? = nil,
        extraChunksBeforeFmt: [(String, Data)] = [],
        extraChunksBetweenFmtAndData: [(String, Data)] = [],
        extraChunksAfterData: [(String, Data)] = [],
        dataBeforeFmt: Bool = false
    ) -> Data {
        let generator = sampleGenerator ?? { frame, channel in
            let phase = Double(frame) / Double(max(1, Int(sampleRate))) * 440.0 * 2.0 * .pi
            let scale = channel == 0 ? 0.5 : 0.25
            return sin(phase) * scale
        }

        let fmtPayload = makeFmtPayload(
            sampleRate: sampleRate,
            channels: channels,
            encoding: encoding
        )
        let dataPayload = makeSamplePayload(
            channels: Int(channels),
            frameCount: frameCount,
            encoding: encoding,
            generator: generator
        )

        var body = Data("WAVE".utf8)
        for (id, payload) in extraChunksBeforeFmt {
            appendChunk(&body, id: id, payload: payload)
        }
        if dataBeforeFmt {
            appendChunk(&body, id: "data", payload: dataPayload)
            for (id, payload) in extraChunksBetweenFmtAndData {
                appendChunk(&body, id: id, payload: payload)
            }
            appendChunk(&body, id: "fmt ", payload: fmtPayload)
        } else {
            appendChunk(&body, id: "fmt ", payload: fmtPayload)
            for (id, payload) in extraChunksBetweenFmtAndData {
                appendChunk(&body, id: id, payload: payload)
            }
            appendChunk(&body, id: "data", payload: dataPayload)
        }
        for (id, payload) in extraChunksAfterData {
            appendChunk(&body, id: id, payload: payload)
        }

        var wav = Data("RIFF".utf8)
        appendUInt32LE(&wav, UInt32(body.count))
        wav.append(body)
        return wav
    }

    private static func makeFmtPayload(
        sampleRate: UInt32,
        channels: UInt16,
        encoding: Encoding
    ) -> Data {
        let bitsPerSample: UInt16
        let formatTag: UInt16
        let extensibleSubFormat: [UInt8]?

        switch encoding {
        case .pcm8:
            formatTag = 1
            bitsPerSample = 8
            extensibleSubFormat = nil
        case .pcm16:
            formatTag = 1
            bitsPerSample = 16
            extensibleSubFormat = nil
        case .pcm24:
            formatTag = 1
            bitsPerSample = 24
            extensibleSubFormat = nil
        case .pcm32:
            formatTag = 1
            bitsPerSample = 32
            extensibleSubFormat = nil
        case .float32:
            formatTag = 3
            bitsPerSample = 32
            extensibleSubFormat = nil
        case .float64:
            formatTag = 3
            bitsPerSample = 64
            extensibleSubFormat = nil
        case .extensiblePCM16:
            formatTag = 0xFFFE
            bitsPerSample = 16
            extensibleSubFormat = [
                0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
                0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
            ]
        case .extensibleFloat32:
            formatTag = 0xFFFE
            bitsPerSample = 32
            extensibleSubFormat = [
                0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
                0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
            ]
        }

        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(blockAlign)

        var payload = Data()
        appendUInt16LE(&payload, formatTag)
        appendUInt16LE(&payload, channels)
        appendUInt32LE(&payload, sampleRate)
        appendUInt32LE(&payload, byteRate)
        appendUInt16LE(&payload, blockAlign)
        appendUInt16LE(&payload, bitsPerSample)

        if let guid = extensibleSubFormat {
            appendUInt16LE(&payload, 22) // cbSize
            appendUInt16LE(&payload, bitsPerSample) // validBitsPerSample
            appendUInt32LE(&payload, channels == 1 ? 0x04 : 0x03) // channelMask
            payload.append(contentsOf: guid)
        }
        return payload
    }

    private static func makeSamplePayload(
        channels: Int,
        frameCount: Int,
        encoding: Encoding,
        generator: (Int, Int) -> Double
    ) -> Data {
        var data = Data()
        for frame in 0..<frameCount {
            for channel in 0..<channels {
                let raw = generator(frame, channel)
                let clamped = max(-1.0, min(1.0, raw))
                switch encoding {
                case .pcm8:
                    let value = Int((clamped * 127.0).rounded()) + 128
                    data.append(UInt8(max(0, min(255, value))))
                case .pcm16, .extensiblePCM16:
                    let scaled = (clamped * 32767.0).rounded()
                    let int16 = Int16(max(Double(Int16.min), min(Double(Int16.max), scaled)))
                    appendUInt16LE(&data, UInt16(bitPattern: int16))
                case .pcm24:
                    let scaled = Int32((clamped * 8_388_607.0).rounded())
                    let clamped24 = max(-8_388_608, min(8_388_607, scaled))
                    let unsigned = UInt32(bitPattern: clamped24)
                    data.append(UInt8(unsigned & 0xFF))
                    data.append(UInt8((unsigned >> 8) & 0xFF))
                    data.append(UInt8((unsigned >> 16) & 0xFF))
                case .pcm32:
                    let scaled = (clamped * 2_147_483_647.0).rounded()
                    let int32 = Int32(max(Double(Int32.min), min(Double(Int32.max), scaled)))
                    appendUInt32LE(&data, UInt32(bitPattern: int32))
                case .float32, .extensibleFloat32:
                    appendUInt32LE(&data, Float(raw).bitPattern)
                case .float64:
                    appendUInt64LE(&data, raw.bitPattern)
                }
            }
        }
        return data
    }

    private static func appendChunk(_ data: inout Data, id: String, payload: Data) {
        let idBytes = Array(id.utf8.prefix(4))
        precondition(idBytes.count == 4, "Chunk ID must be 4 ASCII bytes")
        data.append(contentsOf: idBytes)
        appendUInt32LE(&data, UInt32(payload.count))
        data.append(payload)
        if payload.count & 1 == 1 {
            data.append(0)
        }
    }

    static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    static func appendUInt64LE(_ data: inout Data, _ value: UInt64) {
        appendUInt32LE(&data, UInt32(value & 0xFFFF_FFFF))
        appendUInt32LE(&data, UInt32((value >> 32) & 0xFFFF_FFFF))
    }
}

/// Deterministic `SpeechServicing` double supporting immediate or manually-gated resolution,
/// concurrency peak tracking, and configurable cancellation responsiveness.
actor ControlledSpeechService: SpeechServicing {
    struct PendingRequest: Sendable {
        let id: Int
        let request: SynthesizeSpeechRequest
    }

    private enum Resolution {
        case pending(CheckedContinuation<SynthesizeSpeechResult, any Error>)
        case resolved(Result<SynthesizeSpeechResult, any Error>)
    }

    private let honorCancellation: Bool
    private var immediateResponder: (@Sendable (SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult)?

    private var nextID = 0
    private var activeCount = 0
    public private(set) var peakInFlightCount = 0
    public private(set) var receivedRequests: [SynthesizeSpeechRequest] = []
    public private(set) var cancelledRequestIDs: [Int] = []

    private var pendingOrder: [Int] = []
    private var pendingMetadata: [Int: SynthesizeSpeechRequest] = [:]
    private var pendingContinuations: [Int: CheckedContinuation<SynthesizeSpeechResult, any Error>] = [:]
    private var countWaiters: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    private var cancelWaiters: [(id: UUID, targetID: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    init(
        honorCancellation: Bool = true,
        immediateResponder: (@Sendable (SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult)? = nil
    ) {
        self.honorCancellation = honorCancellation
        self.immediateResponder = immediateResponder
    }

    func setImmediateResponder(
        _ responder: (@Sendable (SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult)?
    ) {
        self.immediateResponder = responder
    }

    var currentInFlightCount: Int {
        activeCount
    }

    var pendingRequestList: [PendingRequest] {
        pendingOrder.compactMap { id in
            guard let req = pendingMetadata[id] else { return nil }
            return PendingRequest(id: id, request: req)
        }
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        nextID += 1
        let id = nextID
        receivedRequests.append(request)
        activeCount += 1
        peakInFlightCount = max(peakInFlightCount, activeCount)
        notifyCountWaiters()

        defer {
            activeCount -= 1
            pendingMetadata.removeValue(forKey: id)
            pendingOrder.removeAll { $0 == id }
        }

        if let immediateResponder {
            return try await immediateResponder(request)
        }

        pendingOrder.append(id)
        pendingMetadata[id] = request

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if honorCancellation && Task.isCancelled {
                    cancelledRequestIDs.append(id)
                    notifyCancelWaiters(id: id)
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingContinuations[id] = continuation
            }
        } onCancel: {
            Task {
                await self.handleCancellation(id: id)
            }
        }
    }

    private func handleCancellation(id: Int) {
        if !cancelledRequestIDs.contains(id) {
            cancelledRequestIDs.append(id)
        }
        notifyCancelWaiters(id: id)
        guard honorCancellation else {
            return
        }
        if let continuation = pendingContinuations.removeValue(forKey: id) {
            continuation.resume(throwing: CancellationError())
        }
    }

    func resolve(id: Int, wavData: Data = WAVFixtureBuilder.makeWAV()) {
        guard let continuation = pendingContinuations.removeValue(forKey: id) else {
            return
        }
        continuation.resume(returning: SynthesizeSpeechResult(wavData: wavData))
    }

    func resolve(text: String, wavData: Data = WAVFixtureBuilder.makeWAV()) {
        guard let id = pendingOrder.first(where: { pendingMetadata[$0]?.text == text }) else {
            return
        }
        resolve(id: id, wavData: wavData)
    }

    func fail(id: Int, error: any Error) {
        guard let continuation = pendingContinuations.removeValue(forKey: id) else {
            return
        }
        continuation.resume(throwing: error)
    }

    func fail(text: String, error: any Error) {
        guard let id = pendingOrder.first(where: { pendingMetadata[$0]?.text == text }) else {
            return
        }
        fail(id: id, error: error)
    }

    @discardableResult
    func waitForReceivedCount(
        _ target: Int,
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        if receivedRequests.count >= target {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.timeoutCountWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            if receivedRequests.count >= target {
                continuation.resume(returning: true)
            } else {
                countWaiters.append((waiterID, target, continuation))
            }
        }
        timeoutTask.cancel()
        if !reached {
            Issue.record(
                "Timed out waiting for ControlledSpeechService receivedRequests.count >= \(target) (actual: \(receivedRequests.count)).",
                sourceLocation: sourceLocation
            )
        }
        return reached
    }

    @discardableResult
    func waitForCancellation(
        id: Int,
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        if cancelledRequestIDs.contains(id) {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.timeoutCancelWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            if cancelledRequestIDs.contains(id) {
                continuation.resume(returning: true)
            } else {
                cancelWaiters.append((waiterID, id, continuation))
            }
        }
        timeoutTask.cancel()
        if !reached {
            Issue.record(
                "Timed out waiting for cancellation of speech request #\(id) (cancelled: \(cancelledRequestIDs)).",
                sourceLocation: sourceLocation
            )
        }
        return reached
    }

    private func timeoutCountWaiter(id: UUID) {
        if let index = countWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = countWaiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func timeoutCancelWaiter(id: UUID) {
        if let index = cancelWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = cancelWaiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func notifyCountWaiters() {
        var remaining: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
        for waiter in countWaiters {
            if receivedRequests.count >= waiter.target {
                waiter.continuation.resume(returning: true)
            } else {
                remaining.append(waiter)
            }
        }
        countWaiters = remaining
    }

    private func notifyCancelWaiters(id: Int) {
        var remaining: [(id: UUID, targetID: Int, continuation: CheckedContinuation<Bool, Never>)] = []
        for waiter in cancelWaiters {
            if waiter.targetID == id {
                waiter.continuation.resume(returning: true)
            } else {
                remaining.append(waiter)
            }
        }
        cancelWaiters = remaining
    }
}

/// Deterministic injectable `AudioPlaybackOutput` double for testing playback races,
/// live rate/volume updates, sample rate propagation, and stale callback suppression.
final class MockAudioOutput: AudioPlaybackOutput, @unchecked Sendable {
    struct PlayCall: Sendable {
        let audio: DecodedAudio
        let playbackID: UInt64
        let rate: Double
        let volume: Double
    }

    let supportsLiveRate: Bool

    private let lock = NSLock()
    private var eventHandler: (@Sendable (AudioOutputEvent) -> Void)?
    private var _playCalls: [PlayCall] = []
    private var _pauseCount = 0
    private var _resumeCount = 0
    private var _stopCount = 0
    private var _rateHistory: [Double] = []
    private var _volumeHistory: [Double] = []
    private var _nextPlayError: ReaderError?
    private var _nextResumeError: ReaderError?
    private var _emitStaleFinishOnStop = false
    private var _activePlaybackID: UInt64?
    private var playWaiters: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    init(supportsLiveRate: Bool = true) {
        self.supportsLiveRate = supportsLiveRate
    }

    var playCalls: [PlayCall] {
        lock.withLock { _playCalls }
    }

    var pauseCount: Int {
        lock.withLock { _pauseCount }
    }

    var resumeCount: Int {
        lock.withLock { _resumeCount }
    }

    var stopCount: Int {
        lock.withLock { _stopCount }
    }

    var rateHistory: [Double] {
        lock.withLock { _rateHistory }
    }

    var volumeHistory: [Double] {
        lock.withLock { _volumeHistory }
    }

    var activePlaybackID: UInt64? {
        lock.withLock { _activePlaybackID }
    }

    func setNextPlayError(_ error: ReaderError?) {
        lock.withLock { _nextPlayError = error }
    }

    func setNextResumeError(_ error: ReaderError?) {
        lock.withLock { _nextResumeError = error }
    }

    func setEmitStaleFinishOnStop(_ enabled: Bool) {
        lock.withLock { _emitStaleFinishOnStop = enabled }
    }

    func setEventHandler(_ handler: @escaping @Sendable (AudioOutputEvent) -> Void) {
        lock.withLock { eventHandler = handler }
    }

    func play(_ audio: DecodedAudio, playbackID: UInt64, rate: Double, volume: Double) throws {
        var waitersToResume: [CheckedContinuation<Bool, Never>] = []
        let errorToThrow: ReaderError? = lock.withLock {
            if let error = _nextPlayError {
                _nextPlayError = nil
                return error
            }
            _activePlaybackID = playbackID
            _playCalls.append(PlayCall(audio: audio, playbackID: playbackID, rate: rate, volume: volume))
            var remaining: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
            for waiter in playWaiters {
                if _playCalls.count >= waiter.target {
                    waitersToResume.append(waiter.continuation)
                } else {
                    remaining.append(waiter)
                }
            }
            playWaiters = remaining
            return nil
        }

        for continuation in waitersToResume {
            continuation.resume(returning: true)
        }
        if let errorToThrow {
            throw errorToThrow
        }
    }

    func pause() {
        lock.withLock { _pauseCount += 1 }
    }

    func resume() throws {
        let errorToThrow: ReaderError? = lock.withLock {
            _resumeCount += 1
            if let error = _nextResumeError {
                _nextResumeError = nil
                return error
            }
            return nil
        }
        if let errorToThrow {
            throw errorToThrow
        }
    }

    func stop() {
        let staleToEmit: (UInt64, (@Sendable (AudioOutputEvent) -> Void)?)? = lock.withLock {
            _stopCount += 1
            let previousID = _activePlaybackID
            _activePlaybackID = nil
            if _emitStaleFinishOnStop, let previousID {
                return (previousID, eventHandler)
            }
            return nil
        }
        if let (id, handler) = staleToEmit {
            handler?(.finished(playbackID: id))
        }
    }

    func setRate(_ rate: Double) {
        lock.withLock { _rateHistory.append(rate) }
    }

    func setVolume(_ volume: Double) {
        lock.withLock { _volumeHistory.append(volume) }
    }

    func emitFinished(playbackID: UInt64) {
        let handler = lock.withLock { eventHandler }
        handler?(.finished(playbackID: playbackID))
    }

    func emitFinishedForLatest() {
        let (id, handler) = lock.withLock { (_playCalls.last?.playbackID, eventHandler) }
        if let id {
            handler?(.finished(playbackID: id))
        }
    }

    func emitFailed(playbackID: UInt64, error: ReaderError) {
        let handler = lock.withLock { eventHandler }
        handler?(.failed(playbackID: playbackID, error: error))
    }

    @discardableResult
    func waitForPlayCount(
        _ target: Int,
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let alreadySatisfied = lock.withLock { _playCalls.count >= target }
        if alreadySatisfied { return true }

        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.timeoutPlayWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if _playCalls.count >= target {
                    return true
                }
                playWaiters.append((waiterID, target, continuation))
                return false
            }
            if resumeNow {
                continuation.resume(returning: true)
            }
        }
        timeoutTask.cancel()
        if !reached {
            let actual = lock.withLock { _playCalls.count }
            Issue.record(
                "Timed out waiting for MockAudioOutput playCalls.count >= \(target) (actual: \(actual)).",
                sourceLocation: sourceLocation
            )
        }
        return reached
    }

    private func timeoutPlayWaiter(id: UUID) {
        let waiter: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard let index = playWaiters.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return playWaiters.remove(at: index).continuation
        }
        waiter?.resume(returning: false)
    }
}

/// Async observer collecting `PlaybackEvent`s from an `AudioPlaybackServicing.events()` stream.
actor PlaybackEventRecorder {
    private var collected: [PlaybackEvent] = []
    private var waiters: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    private var pendingStream: AsyncStream<PlaybackEvent>?
    private var consumerTask: Task<Void, Never>?

    init(stream: AsyncStream<PlaybackEvent>) {
        self.pendingStream = stream
        Task { [weak self] in
            await self?.startIfNeeded()
        }
    }

    deinit {
        consumerTask?.cancel()
    }

    private func startIfNeeded() {
        guard consumerTask == nil, let stream = pendingStream else {
            return
        }
        pendingStream = nil
        consumerTask = Task { [weak self] in
            for await event in stream {
                await self?.append(event)
            }
        }
    }

    var events: [PlaybackEvent] {
        startIfNeeded()
        return collected
    }

    func cancel() {
        startIfNeeded()
        consumerTask?.cancel()
    }

    @discardableResult
    func waitForCount(
        _ target: Int,
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        startIfNeeded()
        if collected.count >= target {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.timeoutWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            if collected.count >= target {
                continuation.resume(returning: true)
            } else {
                waiters.append((waiterID, target, continuation))
            }
        }
        timeoutTask.cancel()
        if !reached {
            Issue.record(
                "Timed out waiting for PlaybackEventRecorder count >= \(target) (actual: \(collected.count), events: \(collected)).",
                sourceLocation: sourceLocation
            )
        }
        return reached
    }

    private func timeoutWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func append(_ event: PlaybackEvent) {
        collected.append(event)
        var remaining: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
        for waiter in waiters {
            if collected.count >= waiter.target {
                waiter.continuation.resume(returning: true)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}

/// Deterministic `AudioEngineDriver` double for exercising `AVAudioEngineOutput` callback
/// serialization, pause/completion races, hardware interruptions, recovery, and idle suspension
/// without touching system audio hardware or volume.
final class FakeAudioEngineDriver: AudioEngineDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var _isEngineRunning = false
    private var _isPlayerPlaying = false
    private var _nodesAttached = false
    private var _reconnectCount = 0
    private var _lastConnectedSampleRate: Double?
    private var _lastConnectedChannelCount: AVAudioChannelCount?
    private var _startEngineCount = 0
    private var _pauseEngineCount = 0
    private var _stopEngineCount = 0
    private var _playPlayerCount = 0
    private var _pausePlayerCount = 0
    private var _stopPlayerCount = 0
    private var _scheduledCount = 0
    private var _scheduledCompletions: [@Sendable () -> Void] = []
    private var _onConfigurationChange: (@Sendable () -> Void)?
    private var _fireCompletionSynchronouslyOnStop = false
    private var _fireConfigChangeSynchronouslyOnStop = false
    private var _nextStartError: (any Error)?

    var isEngineRunning: Bool {
        lock.withLock { _isEngineRunning }
    }

    var isPlayerPlaying: Bool {
        lock.withLock { _isPlayerPlaying }
    }

    var reconnectCount: Int {
        lock.withLock { _reconnectCount }
    }

    var startEngineCount: Int {
        lock.withLock { _startEngineCount }
    }

    var pauseEngineCount: Int {
        lock.withLock { _pauseEngineCount }
    }

    var stopEngineCount: Int {
        lock.withLock { _stopEngineCount }
    }

    var playPlayerCount: Int {
        lock.withLock { _playPlayerCount }
    }

    var pausePlayerCount: Int {
        lock.withLock { _pausePlayerCount }
    }

    var stopPlayerCount: Int {
        lock.withLock { _stopPlayerCount }
    }

    var scheduledCount: Int {
        lock.withLock { _scheduledCount }
    }

    func setFireCompletionSynchronouslyOnStop(_ enabled: Bool) {
        lock.withLock { _fireCompletionSynchronouslyOnStop = enabled }
    }

    func setFireConfigChangeSynchronouslyOnStop(_ enabled: Bool) {
        lock.withLock { _fireConfigChangeSynchronouslyOnStop = enabled }
    }

    func setNextStartError(_ error: (any Error)?) {
        lock.withLock { _nextStartError = error }
    }

    func attachNodesIfNeeded(
        rate: Float,
        volume: Float,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            guard !_nodesAttached else { return }
            _nodesAttached = true
            _onConfigurationChange = onConfigurationChange
        }
    }

    func reconnectGraph(format: AVAudioFormat) {
        let shouldFireConfig: (@Sendable () -> Void)? = lock.withLock {
            var configToFire: (@Sendable () -> Void)?
            if _isEngineRunning {
                _isEngineRunning = false
                _isPlayerPlaying = false
                _stopEngineCount += 1
                if _fireConfigChangeSynchronouslyOnStop {
                    configToFire = _onConfigurationChange
                }
            }
            _reconnectCount += 1
            _lastConnectedSampleRate = format.sampleRate
            _lastConnectedChannelCount = format.channelCount
            return configToFire
        }
        shouldFireConfig?()
    }

    func setTimePitchRate(_ rate: Float) {}

    func setOutputVolume(_ volume: Float) {}

    func startEngine() throws {
        let error: (any Error)? = lock.withLock {
            if let nextError = _nextStartError {
                _nextStartError = nil
                return nextError
            }
            _startEngineCount += 1
            _isEngineRunning = true
            return nil
        }
        if let error {
            throw error
        }
    }

    func pauseEngine() {
        lock.withLock {
            guard _isEngineRunning else { return }
            _isEngineRunning = false
            _isPlayerPlaying = false
            _pauseEngineCount += 1
        }
    }

    func stopEngine() {
        let configToFire: (@Sendable () -> Void)? = lock.withLock {
            guard _isEngineRunning else { return nil }
            _isEngineRunning = false
            _isPlayerPlaying = false
            _stopEngineCount += 1
            return _fireConfigChangeSynchronouslyOnStop ? _onConfigurationChange : nil
        }
        configToFire?()
    }

    func stopAndResetPlayer() {
        let completionsToFire: [@Sendable () -> Void] = lock.withLock {
            _stopPlayerCount += 1
            _isPlayerPlaying = false
            if _fireCompletionSynchronouslyOnStop {
                let pending = _scheduledCompletions
                _scheduledCompletions.removeAll()
                return pending
            }
            return []
        }
        for completion in completionsToFire {
            completion()
        }
    }

    func pausePlayer() {
        lock.withLock {
            _pausePlayerCount += 1
            _isPlayerPlaying = false
        }
    }

    func playPlayer() {
        lock.withLock {
            _playPlayerCount += 1
            _isPlayerPlaying = true
        }
    }

    func scheduleBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            _scheduledCount += 1
            _scheduledCompletions.append(completion)
        }
    }

    func invalidate() {
        lock.withLock {
            _onConfigurationChange = nil
            _scheduledCompletions.removeAll()
            _isPlayerPlaying = false
            _isEngineRunning = false
        }
    }

    /// Simulates AVAudioEngine stopping itself due to a hardware configuration change
    /// BEFORE firing completion callbacks or posting `.AVAudioEngineConfigurationChange`.
    func simulateHardwareEngineStop() {
        lock.withLock {
            _isEngineRunning = false
            _isPlayerPlaying = false
        }
    }

    /// Fires the latest scheduled buffer completion callback.
    func triggerLatestCompletion() {
        let completion: (@Sendable () -> Void)? = lock.withLock {
            guard !_scheduledCompletions.isEmpty else { return nil }
            return _scheduledCompletions.removeLast()
        }
        completion?()
    }

    /// Fires the registered `.AVAudioEngineConfigurationChange` notification callback.
    func triggerConfigurationChange() {
        let handler = lock.withLock { _onConfigurationChange }
        handler?()
    }
}

/// Thread-safe event collector for standalone `AVAudioEngineOutput` tests with synchronous
/// recording and bounded async waits.
final class OutputEventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [AudioOutputEvent] = []
    private var waiters: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    var events: [AudioOutputEvent] {
        lock.withLock { collected }
    }

    func record(_ event: AudioOutputEvent) {
        let waitersToResume: [CheckedContinuation<Bool, Never>] = lock.withLock {
            collected.append(event)
            var ready: [CheckedContinuation<Bool, Never>] = []
            var remaining: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
            for waiter in waiters {
                if collected.count >= waiter.target {
                    ready.append(waiter.continuation)
                } else {
                    remaining.append(waiter)
                }
            }
            waiters = remaining
            return ready
        }
        for continuation in waitersToResume {
            continuation.resume(returning: true)
        }
    }

    @discardableResult
    func waitForCount(
        _ target: Int,
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        if lock.withLock({ collected.count >= target }) {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.timeoutWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if collected.count >= target {
                    return true
                }
                waiters.append((waiterID, target, continuation))
                return false
            }
            if resumeNow {
                continuation.resume(returning: true)
            }
        }
        timeoutTask.cancel()
        if !reached {
            let snapshot = lock.withLock { collected }
            Issue.record(
                "Timed out waiting for OutputEventCollector count >= \(target) (actual: \(snapshot.count), events: \(snapshot)).",
                sourceLocation: sourceLocation
            )
        }
        return reached
    }

    private func timeoutWaiter(id: UUID) {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return waiters.remove(at: index).continuation
        }
        continuation?.resume(returning: false)
    }
}

/// Deterministic async gate used to pause a specific task inside decode or delivery hooks.
actor AsyncGate {
    private var entered = false
    private var released = false
    private var enterWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        for waiter in enterWaiters {
            waiter.continuation.resume(returning: true)
        }
        enterWaiters.removeAll()
        if released {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    @discardableResult
    func waitUntilEntered(
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        if entered {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.timeoutEnterWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            if entered {
                continuation.resume(returning: true)
            } else {
                enterWaiters.append((waiterID, continuation))
            }
        }
        timeoutTask.cancel()
        if !reached {
            Issue.record("Timed out waiting for AsyncGate entry.", sourceLocation: sourceLocation)
        }
        return reached
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for continuation in waiters {
            continuation.resume()
        }
    }

    private func timeoutEnterWaiter(id: UUID) {
        if let index = enterWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = enterWaiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }
}

/// Synchronous blocking gate for parking a GCD callback queue deterministically
/// while an async test mutates state, without blocking the Swift cooperative thread pool.
final class BlockingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var _entered = false
    private var _released = false
    private var enterWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private let releaseSemaphore = DispatchSemaphore(value: 0)

    var hasEntered: Bool {
        lock.withLock { _entered }
    }

    func enterAndWait(timeout: DispatchTimeInterval = .seconds(2)) {
        let (waitersToResume, alreadyReleased): ([CheckedContinuation<Bool, Never>], Bool) = lock.withLock {
            _entered = true
            let waiters = enterWaiters.map(\.continuation)
            enterWaiters.removeAll()
            return (waiters, _released)
        }
        for continuation in waitersToResume {
            continuation.resume(returning: true)
        }
        if !alreadyReleased {
            _ = releaseSemaphore.wait(timeout: .now() + timeout)
        }
    }

    @discardableResult
    func waitUntilEntered(
        timeout: Duration = .seconds(2),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        if lock.withLock({ _entered }) {
            return true
        }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.timeoutEnterWaiter(id: waiterID)
        }
        let reached = await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if _entered {
                    return true
                }
                enterWaiters.append((waiterID, continuation))
                return false
            }
            if resumeNow {
                continuation.resume(returning: true)
            }
        }
        timeoutTask.cancel()
        if !reached {
            Issue.record("Timed out waiting for BlockingGate entry.", sourceLocation: sourceLocation)
        }
        return reached
    }

    func release() {
        let shouldSignal = lock.withLock { () -> Bool in
            guard !_released else { return false }
            _released = true
            return true
        }
        if shouldSignal {
            releaseSemaphore.signal()
        }
    }

    private func timeoutEnterWaiter(id: UUID) {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard let index = enterWaiters.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return enterWaiters.remove(at: index).continuation
        }
        continuation?.resume(returning: false)
    }
}

func sampleRequest(
    _ text: String,
    voice: String = "Easton",
    language: String = "en-US",
    speed: Double = 1.0,
    backend: String = "",
    model: SpeechModel? = nil
) -> SynthesizeSpeechRequest {
    SynthesizeSpeechRequest(
        text: text,
        voice: voice,
        language: language,
        speed: speed,
        target: SpeechTarget(backend: backend, model: model)
    )
}

func waitUntil(
    timeout: Duration = .seconds(2),
    pollInterval: Duration = .milliseconds(1),
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        if clock.now >= deadline {
            return false
        }
        try? await Task.sleep(for: pollInterval)
    }
    return true
}
