import Foundation
import ReaderCore

/// Actor-isolated production implementation of ``AudioPlaybackServicing``.
///
/// Coordinates on-demand speech synthesis via ``SpeechServicing``, off-main WAV decoding
/// preserving each payload's native sample rate, a bounded 20-entry LRU cache, a hard cap
/// of 2 concurrent in-flight synthesis requests (enforced even across `stop()` calls),
/// foreground-over-prefetch prioritization with request coalescing, and pitch-preserving
/// live playback rate (`0.5...2.0`) plus volume (`0.0...1.0`) control.
public actor AudioPlaybackService: AudioPlaybackServicing {
    /// Default maximum number of decoded utterances kept in the bounded LRU cache.
    public static let defaultCacheCapacity = 20

    /// Default decoded PCM memory budget for the bounded LRU cache (64 MiB).
    public static let defaultCacheMemoryBytes = BoundedPlaybackCache.defaultMaxMemoryBytes

    /// Hard upper bound on concurrent in-flight synthesis calls, enforced even across `stop()`.
    public static let maxConcurrentSynthesisRequests = 2

    private struct PendingSynthesis: Sendable {
        let key: PlaybackCacheKey
        let request: SynthesizeSpeechRequest
    }

    private struct PreparedActiveAudio: Sendable {
        let key: PlaybackCacheKey
        let audio: DecodedAudio
    }

    private struct InFlightSynthesis {
        let id: UInt64
        let key: PlaybackCacheKey
        let cacheEpoch: UInt64
        var isCancelled: Bool
        let task: Task<Void, Never>
    }

    private enum SynthesisTaskOutcome: Sendable {
        case success(DecodedAudio)
        case failure(ReaderError)
        case cancelled
    }

    private let speech: any SpeechServicing
    private let output: any AudioPlaybackOutput
    private let decodeWAV: @Sendable (Data) async throws -> DecodedAudio
    private let beforeSynthesisDelivery: (@Sendable (UInt64) async -> Void)?
    private let beforeOutputEventHandling: (@Sendable (AudioOutputEvent) async -> Void)?

    public private(set) var state: PlaybackState = .idle
    public private(set) var currentVolume: Double
    public private(set) var currentRate: Double

    private var cache: BoundedPlaybackCache
    private var cacheEpoch: UInt64 = 0

    private var activeKey: PlaybackCacheKey?
    private var activeRequest: SynthesizeSpeechRequest?
    private var activePlaybackID: UInt64?
    private var pendingCompletionPlaybackID: UInt64?
    private var preparedActiveAudio: PreparedActiveAudio?
    private var nextPlaybackID: UInt64 = 0
    private var isOutputLoaded = false

    private var nextTaskID: UInt64 = 0
    private var inFlightTasks: [UInt64: InFlightSynthesis] = [:]
    private var pendingForeground: PendingSynthesis?
    private var pendingPrefetch: PendingSynthesis?
    private var desiredPrefetchKey: PlaybackCacheKey?

    private var eventContinuations: [UUID: AsyncStream<PlaybackEvent>.Continuation] = [:]
    private let outputEventContinuation: AsyncStream<AudioOutputEvent>.Continuation
    private var pendingOutputEventStream: AsyncStream<AudioOutputEvent>?
    private var outputEventConsumerTask: Task<Void, Never>?

    /// Creates a production playback service backed by ``AVAudioEngineOutput``.
    public init(
        speech: any SpeechServicing,
        initialVolume: Double = ReaderPreferences.defaultVolume,
        initialRate: Double = ReaderPreferences.defaultSpeed,
        cacheCapacity: Int = AudioPlaybackService.defaultCacheCapacity,
        maxCacheMemoryBytes: Int = AudioPlaybackService.defaultCacheMemoryBytes
    ) {
        self.init(
            speech: speech,
            output: AVAudioEngineOutput(),
            initialVolume: initialVolume,
            initialRate: initialRate,
            cacheCapacity: cacheCapacity,
            maxCacheMemoryBytes: maxCacheMemoryBytes,
            decodeWAV: { data in try WAVDecoder.decode(data) },
            beforeSynthesisDelivery: nil
        )
    }

    /// Creates a playback service with an injectable ``AudioPlaybackOutput`` for deterministic testing.
    public init(
        speech: any SpeechServicing,
        output: any AudioPlaybackOutput,
        initialVolume: Double = ReaderPreferences.defaultVolume,
        initialRate: Double = ReaderPreferences.defaultSpeed,
        cacheCapacity: Int = AudioPlaybackService.defaultCacheCapacity,
        maxCacheMemoryBytes: Int = AudioPlaybackService.defaultCacheMemoryBytes
    ) {
        self.init(
            speech: speech,
            output: output,
            initialVolume: initialVolume,
            initialRate: initialRate,
            cacheCapacity: cacheCapacity,
            maxCacheMemoryBytes: maxCacheMemoryBytes,
            decodeWAV: { data in try WAVDecoder.decode(data) },
            beforeSynthesisDelivery: nil
        )
    }

    internal init(
        speech: any SpeechServicing,
        output: any AudioPlaybackOutput,
        initialVolume: Double = ReaderPreferences.defaultVolume,
        initialRate: Double = ReaderPreferences.defaultSpeed,
        cacheCapacity: Int = AudioPlaybackService.defaultCacheCapacity,
        maxCacheMemoryBytes: Int = AudioPlaybackService.defaultCacheMemoryBytes,
        decodeWAV: @escaping @Sendable (Data) async throws -> DecodedAudio = { data in try WAVDecoder.decode(data) },
        beforeSynthesisDelivery: (@Sendable (UInt64) async -> Void)? = nil,
        beforeOutputEventHandling: (@Sendable (AudioOutputEvent) async -> Void)? = nil
    ) {
        let clampedVolume = Self.sanitizeInitialVolume(initialVolume)
        let clampedRate = Self.sanitizeInitialRate(initialRate)

        self.speech = speech
        self.output = output
        self.decodeWAV = decodeWAV
        self.beforeSynthesisDelivery = beforeSynthesisDelivery
        self.beforeOutputEventHandling = beforeOutputEventHandling
        self.currentVolume = clampedVolume
        self.currentRate = clampedRate
        self.cache = BoundedPlaybackCache(
            capacity: cacheCapacity,
            maxMemoryBytes: maxCacheMemoryBytes
        )

        let (outputStream, continuation) = AsyncStream.makeStream(
            of: AudioOutputEvent.self,
            bufferingPolicy: .unbounded
        )
        self.outputEventContinuation = continuation
        self.pendingOutputEventStream = outputStream

        output.setVolume(clampedVolume)
        if output.supportsLiveRate {
            output.setRate(clampedRate)
        }
        output.setEventHandler { event in
            continuation.yield(event)
        }

        Task { [weak self] in
            await self?.ensureOutputEventConsumerStarted()
        }
    }

    deinit {
        output.setEventHandler { _ in }
        output.stop()
        outputEventContinuation.finish()
        outputEventConsumerTask?.cancel()
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
        for continuation in eventContinuations.values {
            continuation.finish()
        }
    }

    // MARK: - AudioPlaybackServicing

    public var supportsLiveRate: Bool {
        output.supportsLiveRate
    }

    public func events() async -> AsyncStream<PlaybackEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeEventContinuation(id: id)
                }
            }
        }
    }

    public func play(_ request: SynthesizeSpeechRequest) async {
        ensureOutputEventConsumerStarted()
        let key = PlaybackCacheKey(request: request)
        let normalized = key.normalizedRequest(from: request)

        // Immediately invalidate any active playback token and any deferred completion so stale
        // callbacks from the replaced utterance can never emit `.finished` or `.failed`.
        activePlaybackID = nil
        pendingCompletionPlaybackID = nil
        preparedActiveAudio = nil
        isOutputLoaded = false
        activeKey = key
        activeRequest = normalized
        desiredPrefetchKey = nil
        pendingPrefetch = nil
        pendingForeground = nil

        cancelUnneededInFlightTasks()

        if let decoded = cache.value(for: key) {
            startLoadedAudio(decoded)
            return
        }

        output.stop()
        transitionState(to: .buffering)
        enqueueForegroundSynthesis(key: key, request: normalized)
    }

    public func prefetch(_ request: SynthesizeSpeechRequest) async {
        let key = PlaybackCacheKey(request: request)
        let normalized = key.normalizedRequest(from: request)

        desiredPrefetchKey = key
        cancelUnneededInFlightTasks()

        if key == activeKey {
            pendingPrefetch = nil
            return
        }

        if cache.contains(key) {
            cache.touch(key)
            pendingPrefetch = nil
            return
        }

        if hasLiveInFlightTask(for: key) {
            pendingPrefetch = nil
            return
        }

        pendingPrefetch = PendingSynthesis(key: key, request: normalized)
        drainPendingSynthesis()
    }

    public func togglePlayPause() async {
        switch state {
        case .idle:
            return

        case .playing:
            output.pause()
            transitionState(to: .paused)

        case .buffering:
            transitionState(to: .paused)

        case .paused:
            if let pendingID = pendingCompletionPlaybackID, pendingID == activePlaybackID {
                // Reconcile terminal completion that arrived while paused exactly once on resume.
                clearActiveState()
                transitionState(to: .idle)
                emit(.finished)
                return
            }

            if isOutputLoaded, activePlaybackID != nil {
                do {
                    try output.resume()
                    transitionState(to: .playing)
                } catch {
                    output.stop()
                    clearActiveState()
                    transitionState(to: .idle)
                    emit(.failed(Self.mapPlaybackError(error)))
                }
                return
            }

            guard let key = activeKey, let request = activeRequest else {
                transitionState(to: .idle)
                return
            }

            if let prepared = preparedActiveAudio, prepared.key == key {
                preparedActiveAudio = nil
                startLoadedAudio(prepared.audio)
            } else if let decoded = cache.value(for: key) {
                preparedActiveAudio = nil
                startLoadedAudio(decoded)
            } else {
                transitionState(to: .buffering)
                enqueueForegroundSynthesis(key: key, request: request)
            }
        }
    }

    public func stop() async {
        clearActiveState()
        desiredPrefetchKey = nil
        pendingPrefetch = nil
        cancelAllInFlightTasks()
        output.stop()
        transitionState(to: .idle)
    }

    public func setVolume(_ volume: Double) async {
        guard !volume.isNaN else { return }
        let clamped = min(
            max(volume, ReaderPreferences.volumeRange.lowerBound),
            ReaderPreferences.volumeRange.upperBound
        )
        currentVolume = clamped
        output.setVolume(clamped)
    }

    public func setRate(_ rate: Double) async {
        guard !rate.isNaN else { return }
        let clamped = min(
            max(rate, ReaderPreferences.speedRange.lowerBound),
            ReaderPreferences.speedRange.upperBound
        )
        currentRate = clamped
        if output.supportsLiveRate {
            output.setRate(clamped)
        }
    }

    public func clearCache() async {
        cacheEpoch &+= 1
        cache.removeAll()
    }

    // MARK: - Internal Diagnostics (for Testing)

    var cacheCount: Int {
        cache.count
    }

    var cacheMemoryBytes: Int {
        cache.totalMemoryBytes
    }

    var inFlightCount: Int {
        inFlightTasks.count
    }

    var hasPendingCompletion: Bool {
        pendingCompletionPlaybackID != nil
    }

    var hasPreparedActiveAudio: Bool {
        preparedActiveAudio != nil
    }

    func isCached(_ request: SynthesizeSpeechRequest) -> Bool {
        cache.contains(PlaybackCacheKey(request: request))
    }

    // MARK: - Scheduling & Playback Helpers

    private func ensureOutputEventConsumerStarted() {
        guard outputEventConsumerTask == nil, let stream = pendingOutputEventStream else {
            return
        }
        pendingOutputEventStream = nil
        let capturedBeforeOutputEvent = beforeOutputEventHandling
        outputEventConsumerTask = Task { [weak self] in
            for await event in stream {
                if let capturedBeforeOutputEvent {
                    await capturedBeforeOutputEvent(event)
                }
                guard let self else { break }
                await self.handleOutputEvent(event)
            }
        }
    }

    private func enqueueForegroundSynthesis(key: PlaybackCacheKey, request: SynthesizeSpeechRequest) {
        if preparedActiveAudio?.key == key || hasLiveInFlightTask(for: key) {
            pendingForeground = nil
            return
        }
        pendingForeground = PendingSynthesis(key: key, request: request)
        if pendingPrefetch?.key == key {
            pendingPrefetch = nil
        }
        drainPendingSynthesis()
    }

    private func drainPendingSynthesis() {
        while inFlightTasks.count < Self.maxConcurrentSynthesisRequests {
            if let foreground = pendingForeground {
                pendingForeground = nil
                if foreground.key != activeKey || (state != .buffering && state != .paused) || isOutputLoaded {
                    continue
                }
                if let prepared = preparedActiveAudio, prepared.key == foreground.key {
                    if state == .buffering {
                        preparedActiveAudio = nil
                        startLoadedAudio(prepared.audio)
                    }
                    continue
                }
                if let cached = cache.value(for: foreground.key) {
                    if state == .buffering {
                        preparedActiveAudio = nil
                        startLoadedAudio(cached)
                    } else if state == .paused {
                        preparedActiveAudio = PreparedActiveAudio(key: foreground.key, audio: cached)
                    }
                    continue
                }
                if hasLiveInFlightTask(for: foreground.key) {
                    continue
                }
                launchSynthesis(key: foreground.key, request: foreground.request, isForeground: true)
                continue
            }

            if let prefetch = pendingPrefetch {
                pendingPrefetch = nil
                if prefetch.key != desiredPrefetchKey || prefetch.key == activeKey {
                    continue
                }
                if cache.contains(prefetch.key) {
                    cache.touch(prefetch.key)
                    continue
                }
                if hasLiveInFlightTask(for: prefetch.key) {
                    continue
                }
                launchSynthesis(key: prefetch.key, request: prefetch.request, isForeground: false)
                continue
            }

            break
        }
    }

    private func launchSynthesis(
        key: PlaybackCacheKey,
        request: SynthesizeSpeechRequest,
        isForeground: Bool
    ) {
        nextTaskID &+= 1
        let taskID = nextTaskID
        let capturedSpeech = speech
        let capturedDecodeWAV = decodeWAV
        let capturedBeforeDelivery = beforeSynthesisDelivery
        let capturedEpoch = cacheEpoch
        let priority: TaskPriority = isForeground ? .userInitiated : .utility

        let task = Task.detached(priority: priority) { [weak self] in
            let outcome: SynthesisTaskOutcome
            do {
                try Task.checkCancellation()
                let synthesized = try await capturedSpeech.synthesize(request)
                try Task.checkCancellation()
                let decoded = try await capturedDecodeWAV(synthesized.wavData)
                try Task.checkCancellation()
                outcome = .success(decoded)
            } catch ReaderError.cancelled {
                outcome = .cancelled
            } catch let error as ReaderError {
                outcome = .failure(error)
            } catch is CancellationError {
                outcome = .cancelled
            } catch {
                outcome = .failure(.speechSynthesisFailed(message: error.localizedDescription))
            }
            if let capturedBeforeDelivery {
                await capturedBeforeDelivery(taskID)
            }
            await self?.handleSynthesisCompletion(taskID: taskID, outcome: outcome)
        }

        inFlightTasks[taskID] = InFlightSynthesis(
            id: taskID,
            key: key,
            cacheEpoch: capturedEpoch,
            isCancelled: false,
            task: task
        )
    }

    private func handleSynthesisCompletion(taskID: UInt64, outcome: SynthesisTaskOutcome) {
        guard let entry = inFlightTasks.removeValue(forKey: taskID) else {
            return
        }

        switch outcome {
        case let .success(decoded):
            // Reject cancelled successes before caching or playback while retaining slot accounting.
            if !entry.isCancelled {
                if entry.cacheEpoch == cacheEpoch {
                    cache.insert(decoded, for: entry.key, protectedKey: activeKey)
                }
                if entry.key == activeKey, !isOutputLoaded {
                    if state == .buffering {
                        cancelDuplicateInFlightTasks(for: entry.key)
                        preparedActiveAudio = nil
                        startLoadedAudio(decoded)
                    } else if state == .paused {
                        // Retain prepared audio for the active paused utterance independently of
                        // LRU cache admission (e.g. utterances larger than the cache byte budget
                        // or completed after a cache epoch clear) so we never requeue endlessly.
                        cancelDuplicateInFlightTasks(for: entry.key)
                        preparedActiveAudio = PreparedActiveAudio(key: entry.key, audio: decoded)
                    }
                }
            }

        case let .failure(error):
            if !entry.isCancelled,
               entry.key == activeKey,
               !isOutputLoaded,
               preparedActiveAudio?.key != entry.key,
               (state == .buffering || state == .paused),
               !hasLiveInFlightTask(for: entry.key)
            {
                clearActiveState()
                output.stop()
                transitionState(to: .idle)
                emit(.failed(error))
            }

        case .cancelled:
            if !entry.isCancelled,
               entry.key == activeKey,
               !isOutputLoaded,
               preparedActiveAudio?.key != entry.key,
               (state == .buffering || state == .paused),
               !hasLiveInFlightTask(for: entry.key)
            {
                clearActiveState()
                output.stop()
                transitionState(to: .idle)
                emit(.failed(.cancelled))
            }
        }

        if let key = activeKey,
           let request = activeRequest,
           !isOutputLoaded,
           (state == .buffering || state == .paused),
           preparedActiveAudio?.key != key,
           !cache.contains(key),
           !hasLiveInFlightTask(for: key),
           pendingForeground?.key != key
        {
            pendingForeground = PendingSynthesis(key: key, request: request)
        }

        drainPendingSynthesis()
    }

    private func startLoadedAudio(_ audio: DecodedAudio) {
        nextPlaybackID &+= 1
        let playbackID = nextPlaybackID
        preparedActiveAudio = nil

        do {
            try output.play(
                audio,
                playbackID: playbackID,
                rate: currentRate,
                volume: currentVolume
            )
            activePlaybackID = playbackID
            isOutputLoaded = true
            transitionState(to: .playing)
        } catch {
            output.stop()
            clearActiveState()
            transitionState(to: .idle)
            emit(.failed(Self.mapPlaybackError(error)))
        }
    }

    private func handleOutputEvent(_ event: AudioOutputEvent) {
        switch event {
        case let .finished(playbackID):
            guard playbackID == activePlaybackID else {
                return
            }
            switch state {
            case .playing:
                clearActiveState()
                transitionState(to: .idle)
                emit(.finished)

            case .paused:
                // Preserve terminal completion while paused; reconcile once on resume,
                // or discard if replaced or stopped.
                pendingCompletionPlaybackID = playbackID

            case .idle, .buffering:
                return
            }

        case let .failed(playbackID, error):
            guard playbackID == activePlaybackID, state != .idle else {
                return
            }
            clearActiveState()
            output.stop()
            transitionState(to: .idle)
            emit(.failed(error))
        }
    }

    private func clearActiveState() {
        activePlaybackID = nil
        pendingCompletionPlaybackID = nil
        preparedActiveAudio = nil
        isOutputLoaded = false
        activeKey = nil
        activeRequest = nil
        pendingForeground = nil
    }

    private func hasLiveInFlightTask(for key: PlaybackCacheKey) -> Bool {
        inFlightTasks.values.contains { !$0.isCancelled && $0.key == key }
    }

    private func cancelUnneededInFlightTasks() {
        let taskIDs = Array(inFlightTasks.keys)
        for id in taskIDs {
            guard let entry = inFlightTasks[id], !entry.isCancelled else { continue }
            if entry.key != activeKey && entry.key != desiredPrefetchKey {
                cancelInFlightTask(id: id)
            }
        }
    }

    private func cancelDuplicateInFlightTasks(for key: PlaybackCacheKey) {
        let taskIDs = Array(inFlightTasks.keys)
        for id in taskIDs {
            guard let entry = inFlightTasks[id], !entry.isCancelled, entry.key == key else { continue }
            cancelInFlightTask(id: id)
        }
    }

    private func cancelAllInFlightTasks() {
        let taskIDs = Array(inFlightTasks.keys)
        for id in taskIDs {
            cancelInFlightTask(id: id)
        }
    }

    private func cancelInFlightTask(id: UInt64) {
        guard var entry = inFlightTasks[id], !entry.isCancelled else { return }
        entry.isCancelled = true
        inFlightTasks[id] = entry
        entry.task.cancel()
    }

    private func transitionState(to newState: PlaybackState) {
        guard newState != state else { return }
        state = newState
        emit(.stateChanged(newState))
    }

    private func emit(_ event: PlaybackEvent) {
        for continuation in eventContinuations.values {
            continuation.yield(event)
        }
    }

    private func removeEventContinuation(id: UUID) {
        eventContinuations.removeValue(forKey: id)
    }

    private static func sanitizeInitialVolume(_ value: Double) -> Double {
        guard !value.isNaN else { return ReaderPreferences.defaultVolume }
        return min(max(value, ReaderPreferences.volumeRange.lowerBound), ReaderPreferences.volumeRange.upperBound)
    }

    private static func sanitizeInitialRate(_ value: Double) -> Double {
        guard !value.isNaN else { return ReaderPreferences.defaultSpeed }
        return min(max(value, ReaderPreferences.speedRange.lowerBound), ReaderPreferences.speedRange.upperBound)
    }

    private static func mapPlaybackError(_ error: any Error) -> ReaderError {
        if let readerError = error as? ReaderError {
            return readerError
        }
        return .playbackFailed(message: error.localizedDescription)
    }
}
