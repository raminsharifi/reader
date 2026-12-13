import Foundation
import ReaderCore

/// Normalized cache and deduplication key for synthesized narration audio.
///
/// Keyed by exact text, normalized language code, voice identifier, normalized
/// speech backend URL, complete ``SpeechModel`` descriptor, and synthesis speed.
public struct PlaybackCacheKey: Hashable, Sendable {
    public let text: String
    public let language: String
    public let voice: String
    public let backend: String
    public let model: SpeechModel?
    public let speed: Double

    public init(request: SynthesizeSpeechRequest) {
        self.text = request.text
        self.language = SpeechTarget.normalizeSpeechLanguage(request.language)
        self.voice = request.voice
        if let normalizedBackend = try? SpeechTarget.normalizeComputeBackend(request.target.backend) {
            self.backend = normalizedBackend
        } else {
            self.backend = request.target.backend.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.model = request.target.model
        if request.speed.isFinite && request.speed > 0 {
            self.speed = request.speed
        } else {
            self.speed = ReaderPreferences.defaultSpeed
        }
    }

    /// Returns a request carrying the normalized fields represented by this key.
    func normalizedRequest(from request: SynthesizeSpeechRequest) -> SynthesizeSpeechRequest {
        SynthesizeSpeechRequest(
            text: text,
            voice: voice,
            language: language,
            speed: speed,
            target: SpeechTarget(backend: backend, model: model)
        )
    }
}

/// Bounded least-recently-used cache for decoded speech audio.
///
/// Enforces both an entry count cap and a decoded PCM byte budget while preserving an
/// optional protected key (typically the currently active utterance) when evicting.
struct BoundedPlaybackCache: Sendable {
    static let defaultMaxMemoryBytes = 64 * 1024 * 1024

    private struct Entry: Sendable {
        let value: DecodedAudio
        let byteCount: Int
        var lastAccessTick: UInt64
    }

    let capacity: Int
    let maxMemoryBytes: Int
    private var entries: [PlaybackCacheKey: Entry] = [:]
    private(set) var totalMemoryBytes: Int = 0
    private var tick: UInt64 = 0

    init(capacity: Int, maxMemoryBytes: Int = BoundedPlaybackCache.defaultMaxMemoryBytes) {
        self.capacity = max(1, capacity)
        self.maxMemoryBytes = max(1, maxMemoryBytes)
    }

    var count: Int {
        entries.count
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    func contains(_ key: PlaybackCacheKey) -> Bool {
        entries[key] != nil
    }

    mutating func value(for key: PlaybackCacheKey) -> DecodedAudio? {
        guard var entry = entries[key] else {
            return nil
        }
        tick &+= 1
        entry.lastAccessTick = tick
        entries[key] = entry
        return entry.value
    }

    mutating func touch(_ key: PlaybackCacheKey) {
        guard var entry = entries[key] else {
            return
        }
        tick &+= 1
        entry.lastAccessTick = tick
        entries[key] = entry
    }

    mutating func insert(
        _ value: DecodedAudio,
        for key: PlaybackCacheKey,
        protectedKey: PlaybackCacheKey?
    ) {
        tick &+= 1
        let entryBytes = max(0, value.estimatedByteCount)

        if let existing = entries.removeValue(forKey: key) {
            totalMemoryBytes = max(0, totalMemoryBytes - existing.byteCount)
        }

        guard entryBytes <= maxMemoryBytes else {
            return
        }

        while entries.count >= capacity || totalMemoryBytes + entryBytes > maxMemoryBytes {
            if let victim = leastRecentlyUsedKey(excluding: protectedKey) {
                if let removed = entries.removeValue(forKey: victim) {
                    totalMemoryBytes = max(0, totalMemoryBytes - removed.byteCount)
                }
            } else if let protectedKey, protectedKey != key {
                // Only the active/protected utterance remains; do not evict it for a prefetch or other entry.
                return
            } else if let fallback = leastRecentlyUsedKey(excluding: nil) {
                if let removed = entries.removeValue(forKey: fallback) {
                    totalMemoryBytes = max(0, totalMemoryBytes - removed.byteCount)
                }
            } else {
                break
            }
        }

        guard entries.count < capacity, totalMemoryBytes + entryBytes <= maxMemoryBytes else {
            return
        }

        entries[key] = Entry(value: value, byteCount: entryBytes, lastAccessTick: tick)
        totalMemoryBytes += entryBytes
    }

    mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
        totalMemoryBytes = 0
    }

    private func leastRecentlyUsedKey(excluding protectedKey: PlaybackCacheKey?) -> PlaybackCacheKey? {
        var bestKey: PlaybackCacheKey?
        var bestTick = UInt64.max
        for (key, entry) in entries {
            if key == protectedKey {
                continue
            }
            if bestKey == nil || entry.lastAccessTick < bestTick {
                bestKey = key
                bestTick = entry.lastAccessTick
            }
        }
        return bestKey
    }
}
