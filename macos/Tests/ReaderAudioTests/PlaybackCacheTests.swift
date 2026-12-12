import Foundation
@testable import ReaderAudio
import ReaderCore
import Testing

@Suite("Playback Cache Key & Bounded 20-Entry LRU Eviction")
struct PlaybackCacheTests {
    @Test("Normalizes language and backend URL while differentiating every cache key dimension including complete SpeechModel")
    func cacheKeyNormalizationAndCompleteModelDifferentiation() {
        let baseModel = SpeechModel(
            repo: "owner/model",
            engine: .phonon,
            path: "/models/a",
            device: "mps",
            revision: "rev1",
            languages: ["en", "fr"],
            voices: ["default", "Easton"],
            isManaged: false
        )

        let baseReq = sampleRequest(
            "Hello world.",
            voice: "Easton",
            language: "en-US",
            speed: 1.0,
            backend: "https://reader.example.ts.net/",
            model: baseModel
        )
        let baseKey = PlaybackCacheKey(request: baseReq)

        // Language normalization equivalence ("en-US", "en_GB", "EN", "")
        for equivalentLang in ["en_GB", "EN", "en", ""] {
            let key = PlaybackCacheKey(request: sampleRequest(
                "Hello world.",
                voice: "Easton",
                language: equivalentLang,
                speed: 1.0,
                backend: "https://reader.example.ts.net/",
                model: baseModel
            ))
            #expect(key == baseKey)
            #expect(key.hashValue == baseKey.hashValue)
        }

        // Backend URL normalization equivalence (scheme casing, trailing slashes)
        let equivalentBackend = PlaybackCacheKey(request: sampleRequest(
            "Hello world.",
            voice: "Easton",
            language: "en",
            speed: 1.0,
            backend: "HTTPS://reader.example.ts.net///",
            model: baseModel
        ))
        #expect(equivalentBackend == baseKey)

        // Distinct dimensions
        #expect(PlaybackCacheKey(request: sampleRequest("Different.", voice: "Easton", language: "en", speed: 1.0, backend: "https://reader.example.ts.net", model: baseModel)) != baseKey)
        #expect(PlaybackCacheKey(request: sampleRequest("Hello world.", voice: "default", language: "en", speed: 1.0, backend: "https://reader.example.ts.net", model: baseModel)) != baseKey)
        #expect(PlaybackCacheKey(request: sampleRequest("Hello world.", voice: "Easton", language: "fr-CA", speed: 1.0, backend: "https://reader.example.ts.net", model: baseModel)) != baseKey)
        #expect(PlaybackCacheKey(request: sampleRequest("Hello world.", voice: "Easton", language: "en", speed: 1.5, backend: "https://reader.example.ts.net", model: baseModel)) != baseKey)
        #expect(PlaybackCacheKey(request: sampleRequest("Hello world.", voice: "Easton", language: "en", speed: 1.0, backend: "https://other.example.ts.net", model: baseModel)) != baseKey)
        #expect(PlaybackCacheKey(request: sampleRequest("Hello world.", voice: "Easton", language: "en", speed: 1.0, backend: "https://reader.example.ts.net", model: nil)) != baseKey)

        // Complete SpeechModel fields — changing ANY single property must produce a distinct key
        let modelVariants: [SpeechModel] = [
            SpeechModel(repo: "owner/other", engine: .phonon, path: "/models/a", device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .transformers, path: "/models/a", device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/b", device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: nil, device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/a", device: "cuda", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/a", device: "mps", revision: "rev2", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/a", device: "mps", revision: "rev1", languages: ["en"], voices: ["default", "Easton"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/a", device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default"], isManaged: false),
            SpeechModel(repo: "owner/model", engine: .phonon, path: "/models/a", device: "mps", revision: "rev1", languages: ["en", "fr"], voices: ["default", "Easton"], isManaged: true),
        ]

        for variant in modelVariants {
            let variantKey = PlaybackCacheKey(request: sampleRequest(
                "Hello world.",
                voice: "Easton",
                language: "en",
                speed: 1.0,
                backend: "https://reader.example.ts.net",
                model: variant
            ))
            #expect(variantKey != baseKey)
        }
    }

    @Test("Bounded 20-entry LRU cache evicts oldest non-active entry and protects the active utterance")
    func boundedLRUEvictionProtectsActiveKey() throws {
        var cache = BoundedPlaybackCache(capacity: AudioPlaybackService.defaultCacheCapacity)
        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2]])

        let keys = (0..<22).map { PlaybackCacheKey(request: sampleRequest("Sentence \($0)")) }

        for index in 0..<20 {
            cache.insert(audio, for: keys[index], protectedKey: keys[0])
        }
        #expect(cache.count == 20)

        // keys[0] is the oldest entry, but it is protected — inserting keys[20] must evict keys[1] instead.
        cache.insert(audio, for: keys[20], protectedKey: keys[0])
        #expect(cache.count == 20)
        #expect(cache.contains(keys[0]))
        #expect(!cache.contains(keys[1]))
        #expect(cache.contains(keys[20]))

        // Accessing keys[2] refreshes its recency, so inserting keys[21] with no protected key evicts keys[0].
        _ = cache.value(for: keys[2])
        cache.insert(audio, for: keys[21], protectedKey: nil)
        #expect(cache.count == 20)
        #expect(!cache.contains(keys[0]))
        #expect(cache.contains(keys[2]))
        #expect(cache.contains(keys[21]))
    }

    @Test("AudioPlaybackService enforces 20-entry cache bound and blocks pre-clear in-flight tasks from repopulating cache")
    func serviceCacheCapacityAndClearEpochGuard() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 64)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)

        // Fill all 20 cache entries.
        for index in 0..<20 {
            await service.play(sampleRequest("Utterance \(index)"))
            await output.waitForPlayCount(index + 1)
        }
        #expect(await service.cacheCount == 20)
        #expect(await speech.receivedRequests.count == 20)

        // Replaying entry 0 hits cache without a new synthesis request and refreshes its recency.
        await service.play(sampleRequest("Utterance 0"))
        await output.waitForPlayCount(21)
        #expect(await speech.receivedRequests.count == 20)

        // Playing entry 20 evicts entry 1 (now LRU), preserving active entry 0.
        await service.play(sampleRequest("Utterance 20"))
        await output.waitForPlayCount(22)
        #expect(await service.cacheCount == 20)
        #expect(await service.isCached(sampleRequest("Utterance 0")))
        #expect(!(await service.isCached(sampleRequest("Utterance 1"))))
        #expect(await service.isCached(sampleRequest("Utterance 20")))

        // Now verify clearCache() invalidates cache AND prevents a pre-clear in-flight synthesis from sneaking back in.
        let manualSpeech = ControlledSpeechService(honorCancellation: false)
        let manualOutput = MockAudioOutput()
        let manualService = AudioPlaybackService(speech: manualSpeech, output: manualOutput)

        await manualService.prefetch(sampleRequest("Pre-clear"))
        await manualSpeech.waitForReceivedCount(1)

        await manualService.stop()
        await manualService.clearCache()

        // Even though the pre-clear worker ignores cancellation and returns valid WAV,
        // it must not repopulate the cleared cache.
        await manualSpeech.resolve(text: "Pre-clear", wavData: wav)

        // Wait until the in-flight slot drains.
        let drained = await waitUntil { await manualService.inFlightCount == 0 }
        #expect(drained)
        #expect(await manualService.cacheCount == 0)
        #expect(!(await manualService.isCached(sampleRequest("Pre-clear"))))
    }

    @Test("BoundedPlaybackCache enforces decoded memory byte budget while protecting active utterance")
    func cacheMemoryByteBudgetEviction() throws {
        // Each 100-frame mono Float32 utterance is 400 bytes. Budget of 1000 bytes fits at most 2 entries.
        let audio = try DecodedAudio(sampleRate: 24_000, channels: [Array(repeating: 0.25, count: 100)])
        #expect(audio.estimatedByteCount == 400)

        var cache = BoundedPlaybackCache(capacity: 20, maxMemoryBytes: 1_000)
        let k0 = PlaybackCacheKey(request: sampleRequest("Active"))
        let k1 = PlaybackCacheKey(request: sampleRequest("Second"))
        let k2 = PlaybackCacheKey(request: sampleRequest("Third"))
        let kHuge = PlaybackCacheKey(request: sampleRequest("Huge"))

        cache.insert(audio, for: k0, protectedKey: k0)
        cache.insert(audio, for: k1, protectedKey: k0)
        #expect(cache.count == 2)
        #expect(cache.totalMemoryBytes == 800)

        // Inserting k2 exceeds 1000 bytes -> must evict k1 and protect k0.
        cache.insert(audio, for: k2, protectedKey: k0)
        #expect(cache.count == 2)
        #expect(cache.totalMemoryBytes == 800)
        #expect(cache.contains(k0))
        #expect(!cache.contains(k1))
        #expect(cache.contains(k2))

        // An entry larger than the entire cache budget is not cached and does not evict existing entries.
        let hugeAudio = try DecodedAudio(sampleRate: 24_000, channels: [Array(repeating: 0.1, count: 300)])
        #expect(hugeAudio.estimatedByteCount == 1_200)
        cache.insert(hugeAudio, for: kHuge, protectedKey: k0)
        #expect(!cache.contains(kHuge))
        #expect(cache.count == 2)
        #expect(cache.totalMemoryBytes == 800)
    }

    @Test("clearCache() epoch prevents non-cancelled in-flight synthesis from repopulating cache without stopping playback")
    func clearCacheEpochWithoutStopping() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 64)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)

        // 1. In-flight prefetch completes after clearCache() WITHOUT stop() -> NOT cancelled, yet blocked by cacheEpoch.
        let prefetchReq = sampleRequest("Prefetch before clearCache")
        await service.prefetch(prefetchReq)
        await speech.waitForReceivedCount(1)

        await service.clearCache() // No stop()!
        await speech.resolve(text: "Prefetch before clearCache", wavData: wav)

        let prefetchDrained = await waitUntil { await service.inFlightCount == 0 }
        #expect(prefetchDrained)
        #expect(await speech.cancelledRequestIDs.isEmpty)
        #expect(await service.cacheCount == 0)
        #expect(await service.cacheMemoryBytes == 0)
        #expect(!(await service.isCached(prefetchReq)))

        // 2. Active buffering foreground completes after clearCache() WITHOUT stop() -> plays cleanly, does NOT repopulate cache.
        let bufferingReq = sampleRequest("Buffering before clearCache")
        await service.play(bufferingReq)
        await speech.waitForReceivedCount(2)
        #expect(await service.state == .buffering)

        await service.clearCache() // No stop()!
        await speech.resolve(text: "Buffering before clearCache", wavData: wav)
        await output.waitForPlayCount(1)
        let bufferingDrained = await waitUntil { await service.inFlightCount == 0 }
        #expect(bufferingDrained)
        #expect(await service.state == .playing)
        #expect(await service.cacheCount == 0)
        #expect(!(await service.isCached(bufferingReq)))

        // 3. Active buffering-paused foreground completes after clearCache() WITHOUT stop() ->
        //    does NOT repopulate cache, does NOT endlessly requeue, and resumes cleanly from prepared active audio.
        let pausedReq = sampleRequest("Paused before clearCache")
        await service.play(pausedReq)
        await speech.waitForReceivedCount(3)
        await service.togglePlayPause()
        #expect(await service.state == .paused)

        await service.clearCache() // No stop()!
        await speech.resolve(text: "Paused before clearCache", wavData: wav)
        let pausedDrained = await waitUntil { await service.inFlightCount == 0 }
        #expect(pausedDrained)
        try? await Task.sleep(for: .milliseconds(25))

        #expect(await speech.receivedRequests.filter { $0.text == "Paused before clearCache" }.count == 1)
        #expect(await service.state == .paused)
        #expect(await service.hasPreparedActiveAudio)
        #expect(await service.cacheCount == 0)
        #expect(!(await service.isCached(pausedReq)))

        await service.togglePlayPause()
        await output.waitForPlayCount(2)
        #expect(await service.state == .playing)
        #expect(!(await service.hasPreparedActiveAudio))
        #expect(await service.cacheCount == 0)
        #expect(await speech.receivedRequests.filter { $0.text == "Paused before clearCache" }.count == 1)

        // 4. Synthesis launched AFTER clearCache() belongs to the new epoch and IS admitted into the cache.
        let postClearReq = sampleRequest("Prefetch after clearCache")
        await service.prefetch(postClearReq)
        await speech.waitForReceivedCount(4)
        await speech.resolve(text: "Prefetch after clearCache", wavData: wav)
        let postClearCached = await waitUntil { await service.isCached(postClearReq) }
        #expect(postClearCached)
        #expect(await service.cacheCount == 1)
    }
}
