import Foundation
@testable import ReaderAudio
import ReaderCore
import Testing

@Suite("AudioPlaybackService Lifecycle, Rates, Limits, Prefetch & Races")
struct AudioPlaybackLifecycleAndRaceTests {
    @Test("Live synthesis runs at normal speed while rate 0.5..2.0 and volume 0..100% update live with zero new synthesis calls")
    func liveRateAndVolumeWithoutResynthesis() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 22_050, frameCount: 220)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let output = MockAudioOutput(supportsLiveRate: true)
        let service = AudioPlaybackService(speech: speech, output: output)

        let supportsLive = await service.supportsLiveRate
        #expect(supportsLive)

        let prefs = ReaderPreferences(speed: 1.5, volume: 0.75)
        await service.setRate(prefs.clampedSpeed)
        await service.setVolume(prefs.clampedVolume)

        let request = SynthesizeSpeechRequest(
            text: "Speed test sentence.",
            preferences: prefs,
            documentLanguage: "en-US",
            usesLivePlaybackRate: supportsLive
        )
        #expect(request.speed == 1.0)

        await service.play(request)
        await output.waitForPlayCount(1)

        // Verify exact WAV sample rate, initial rate/volume, and single normal-speed synthesis call.
        #expect(await speech.receivedRequests.count == 1)
        #expect(await speech.receivedRequests.first?.speed == 1.0)
        #expect(output.playCalls[0].audio.sampleRate == 22_050)
        #expect(output.playCalls[0].rate == 1.5)
        #expect(output.playCalls[0].volume == 0.75)

        // Sweep playback rate across bounds and out-of-range values during active playback.
        await service.setRate(0.25) // clamps to 0.5
        await service.setRate(2.0)
        await service.setRate(3.5) // clamps to 2.0
        await service.setRate(.nan) // ignored
        #expect(await service.currentRate == 2.0)
        #expect(output.rateHistory.suffix(3) == [0.5, 2.0, 2.0])

        // Sweep volume across 0%..100% and out-of-range values.
        await service.setVolume(-0.2) // clamps to 0.0
        await service.setVolume(0.4)
        await service.setVolume(1.5) // clamps to 1.0
        await service.setVolume(.nan) // ignored
        #expect(await service.currentVolume == 1.0)
        #expect(output.volumeHistory.suffix(3) == [0.0, 0.4, 1.0])

        // Still exactly one synthesis request — live rate/volume never re-synthesize!
        #expect(await speech.receivedRequests.count == 1)
        #expect(await service.state == .playing)

        // Subsequent utterance inherits updated rate and volume.
        await service.play(sampleRequest("Next sentence."))
        await output.waitForPlayCount(2)
        #expect(output.playCalls[1].rate == 2.0)
        #expect(output.playCalls[1].volume == 1.0)
    }

    @Test("Non-live-rate output ignores setRate calls while still updating volume")
    func nonLiveRateOutputSkipsSetRate() async {
        let speech = ControlledSpeechService()
        let output = MockAudioOutput(supportsLiveRate: false)
        let service = AudioPlaybackService(speech: speech, output: output)

        #expect(!(await service.supportsLiveRate))
        await service.setRate(1.75)
        await service.setVolume(0.35)

        #expect(output.rateHistory.isEmpty)
        #expect(output.volumeHistory.last == 0.35)
    }

    @Test("Full lifecycle emits buffering -> playing -> idle -> finished exactly once, and supports pause/resume")
    func fullLifecycleAndPauseResume() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService()
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // togglePlayPause while idle is a no-op.
        await service.togglePlayPause()
        #expect(await service.state == .idle)

        await service.play(sampleRequest("First sentence."))
        await speech.waitForReceivedCount(1)
        #expect(await service.state == .buffering)

        await speech.resolve(text: "First sentence.", wavData: wav)
        await output.waitForPlayCount(1)
        await recorder.waitForCount(2)
        #expect(await service.state == .playing)

        // Pause while playing
        await service.togglePlayPause()
        await recorder.waitForCount(3)
        #expect(await service.state == .paused)
        #expect(output.pauseCount == 1)

        // Resume while paused
        await service.togglePlayPause()
        await recorder.waitForCount(4)
        #expect(await service.state == .playing)
        #expect(output.resumeCount == 1)

        // Real audible completion — even if output accidentally fires twice, .finished emits once.
        let activeID = output.playCalls[0].playbackID
        output.emitFinished(playbackID: activeID)
        output.emitFinished(playbackID: activeID)

        await recorder.waitForCount(6)
        // Drain any trailing tasks to verify no duplicate .finished arrives.
        await Task.yield()
        await Task.yield()

        #expect(await service.state == .idle)
        #expect(await recorder.events == [
            .stateChanged(.buffering),
            .stateChanged(.playing),
            .stateChanged(.paused),
            .stateChanged(.playing),
            .stateChanged(.idle),
            .finished,
        ])
    }

    @Test("Pause while buffering: synthesis completing while paused waits in cache until resumed")
    func pauseWhileBufferingCompletesBeforeResume() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService()
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Slow sentence."))
        await speech.waitForReceivedCount(1)
        #expect(await service.state == .buffering)

        // Pause while buffering
        await service.togglePlayPause()
        await recorder.waitForCount(2)
        #expect(await service.state == .paused)

        // Synthesis finishes while paused -> must cache audio and NOT start playing!
        await speech.resolve(text: "Slow sentence.", wavData: wav)
        let drained = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained)
        #expect(await service.state == .paused)
        #expect(output.playCalls.isEmpty)
        #expect(await service.isCached(sampleRequest("Slow sentence.")))

        // Resume -> plays immediately from cache with zero new synthesis calls!
        await service.togglePlayPause()
        await output.waitForPlayCount(1)
        await recorder.waitForCount(3)
        #expect(await service.state == .playing)
        #expect(await speech.receivedRequests.count == 1)
        #expect(await recorder.events == [
            .stateChanged(.buffering),
            .stateChanged(.paused),
            .stateChanged(.playing),
        ])
    }

    @Test("Pause while buffering: resuming before synthesis completes returns to buffering and plays upon arrival")
    func pauseWhileBufferingResumesBeforeSynthesisCompletes() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService()
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Still buffering."))
        await speech.waitForReceivedCount(1)

        await service.togglePlayPause()
        await recorder.waitForCount(2)
        #expect(await service.state == .paused)

        // Resume before synthesis finishes -> returns to .buffering without duplicating synthesis!
        await service.togglePlayPause()
        await recorder.waitForCount(3)
        #expect(await service.state == .buffering)
        #expect(await speech.receivedRequests.count == 1)

        await speech.resolve(text: "Still buffering.", wavData: wav)
        await output.waitForPlayCount(1)
        await recorder.waitForCount(4)
        #expect(await service.state == .playing)
        #expect(await recorder.events == [
            .stateChanged(.buffering),
            .stateChanged(.paused),
            .stateChanged(.buffering),
            .stateChanged(.playing),
        ])
    }

    @Test("Stale completion and error callbacks after stop() or play() replacement never emit false finished/failed events")
    func staleCallbacksAfterStopAndReplacementAreSuppressed() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let output = MockAudioOutput()
        output.setEmitStaleFinishOnStop(true)
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // 1. Play A, then stop() (mock output synchronously emits stale .finished on stop).
        await service.play(sampleRequest("Sentence A"))
        await output.waitForPlayCount(1)
        let idA = output.playCalls[0].playbackID

        await service.stop()
        // Also emit an asynchronous stale completion & error for idA after stop().
        output.emitFinished(playbackID: idA)
        output.emitFailed(playbackID: idA, error: .playbackFailed(message: "stale"))

        // 2. Play B, then immediately replace with C (cached or fresh) — stale completion from B must NOT emit .finished!
        await service.play(sampleRequest("Sentence B"))
        await output.waitForPlayCount(2)
        let idB = output.playCalls[1].playbackID

        await service.play(sampleRequest("Sentence C"))
        await output.waitForPlayCount(3)
        let idC = output.playCalls[2].playbackID
        #expect(idC != idB)

        // Emit stale completion and stale error for B while C is playing.
        output.emitFinished(playbackID: idB)
        output.emitFailed(playbackID: idB, error: .playbackFailed(message: "stale B"))
        await Task.yield()
        await Task.yield()
        #expect(await service.state == .playing)

        // Now C really finishes -> should emit .idle then .finished ONCE.
        // Event sequence:
        // 1: buffering (A), 2: playing (A), 3: idle (stop),
        // 4: buffering (B), 5: playing (B),
        // 6: buffering (C), 7: playing (C),
        // 8: idle (C done), 9: finished (C done).
        output.emitFinished(playbackID: idC)
        await recorder.waitForCount(9)
        try? await Task.sleep(for: .milliseconds(5))

        let events = await recorder.events
        #expect(events.filter { $0 == .finished }.count == 1)
        #expect(!events.contains {
            if case .failed = $0 { return true }
            return false
        })
        #expect(events.suffix(2) == [.stateChanged(.idle), .finished])
    }

    @Test("Cached play() replacement suppresses stale completion from replaced utterance without flickering idle")
    func cachedReplacementSuppressesStaleCompletionWithoutIdleFlicker() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 120)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Cached A"))
        await output.waitForPlayCount(1)
        let idA = output.playCalls[0].playbackID

        await service.prefetch(sampleRequest("Cached B"))
        let prefetched = await waitUntil { await service.isCached(sampleRequest("Cached B")) }
        #expect(prefetched)

        // Replace A with already-cached B: stays .playing with no .idle or .buffering flicker!
        await service.play(sampleRequest("Cached B"))
        await output.waitForPlayCount(2)
        let idB = output.playCalls[1].playbackID
        #expect(idB != idA)

        // Stale completion for A must be ignored.
        output.emitFinished(playbackID: idA)
        try? await Task.sleep(for: .milliseconds(5))
        #expect(await service.state == .playing)

        // Real completion for B emits .idle then .finished once.
        output.emitFinished(playbackID: idB)
        await recorder.waitForCount(4)
        #expect(await recorder.events == [
            .stateChanged(.buffering),
            .stateChanged(.playing),
            .stateChanged(.idle),
            .finished,
        ])
    }

    @Test("Max 2 in-flight synthesis limit holds strictly even across stop(), prioritizing foreground over prefetch and keeping 1 lookahead")
    func maxTwoInFlightAcrossStopsWithForegroundPriorityAndSingleLookahead() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 120)
        // Worker ignores cancellation (simulating a backend IPC call that cannot abort mid-flight).
        let speech = ControlledSpeechService(honorCancellation: false)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)

        // Fill both synthesis slots deterministically: wait for A to arrive before launching prefetch B
        // so the test never depends on detached task scheduling order.
        await service.play(sampleRequest("A"))
        await speech.waitForReceivedCount(1)
        await service.prefetch(sampleRequest("B"))
        await speech.waitForReceivedCount(2)
        #expect(await speech.peakInFlightCount == 2)

        // Stop while A and B are still running in the worker!
        await service.stop()
        #expect(await service.state == .idle)
        #expect(await service.inFlightCount == 2)

        // Start foreground C and two prefetches D then E while both slots are still occupied.
        await service.play(sampleRequest("C"))
        await service.prefetch(sampleRequest("D"))
        await service.prefetch(sampleRequest("E")) // replaces D (single lookahead!)

        await Task.yield()
        await Task.yield()
        // Must STILL have only 2 requests sent so far — never 3!
        #expect(await speech.receivedRequests.count == 2)
        #expect(await speech.peakInFlightCount == 2)
        #expect(await service.state == .buffering)

        // Release slot 1 (A completes): foreground C MUST win the slot before prefetch E!
        await speech.resolve(text: "A", wavData: wav)
        await speech.waitForReceivedCount(3)
        #expect(await speech.receivedRequests.map(\.text) == ["A", "B", "C"])
        #expect(await speech.peakInFlightCount == 2)

        // Release slot 2 (B completes): latest lookahead E starts (D was superseded and never sent!).
        await speech.resolve(text: "B", wavData: wav)
        await speech.waitForReceivedCount(4)
        #expect(await speech.receivedRequests.map(\.text) == ["A", "B", "C", "E"])
        #expect(await speech.peakInFlightCount == 2)

        // Resolve C -> begins playing C immediately!
        await speech.resolve(text: "C", wavData: wav)
        await output.waitForPlayCount(1)
        #expect(await service.state == .playing)

        // Resolve E -> cached, ready for instant cache hit when C finishes.
        await speech.resolve(text: "E", wavData: wav)
        let drained = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained)
        #expect(await service.isCached(sampleRequest("E")))
        #expect(await speech.peakInFlightCount == 2)
    }

    @Test("Prefetch coalesces with subsequent play() and survives natural audible completion of current sentence")
    func prefetchCoalescingAcrossNaturalCompletion() async {
        let wavA = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 100)
        let wavB = WAVFixtureBuilder.makeWAV(sampleRate: 16_000, frameCount: 160)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // Start A, resolve A so it begins playing, and start lookahead prefetch B.
        await service.play(sampleRequest("Sentence 1"))
        await speech.waitForReceivedCount(1)
        await speech.resolve(text: "Sentence 1", wavData: wavA)
        await output.waitForPlayCount(1)

        await service.prefetch(sampleRequest("Sentence 2"))
        await speech.waitForReceivedCount(2)
        #expect(await speech.currentInFlightCount == 1)

        // Sentence 1 finishes audibly while Sentence 2 is STILL synthesizing!
        // Natural completion MUST NOT cancel in-flight prefetch Sentence 2.
        output.emitFinished(playbackID: output.playCalls[0].playbackID)
        await recorder.waitForCount(4) // buffering, playing, idle, finished
        #expect(await speech.cancelledRequestIDs.isEmpty)

        // State advances queue and calls play(Sentence 2) -> coalesces onto existing in-flight synthesis!
        await service.play(sampleRequest("Sentence 2"))
        await Task.yield()
        #expect(await speech.receivedRequests.count == 2)
        #expect(await service.state == .buffering)

        // Resolve Sentence 2 -> starts playing with its 16 kHz sample rate and zero duplicate requests!
        await speech.resolve(text: "Sentence 2", wavData: wavB)
        await output.waitForPlayCount(2)
        #expect(await service.state == .playing)
        #expect(output.playCalls[1].audio.sampleRate == 16_000)
        #expect(await speech.receivedRequests.count == 2)
    }

    @Test("Cancellation on stop() and immediate replay of same sentence does not hang or emit spurious errors")
    func stopCancelsInFlightAndImmediateReplaySucceeds() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 120)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Repeat me"))
        await speech.waitForReceivedCount(1)

        // Stop cancels task #1 (worker honors cancellation).
        await service.stop()
        await speech.waitForCancellation(id: 1)
        #expect(await service.state == .idle)

        // Immediately replay the exact same sentence -> must launch a fresh non-cancelled request #2!
        await service.play(sampleRequest("Repeat me"))
        await speech.waitForReceivedCount(2)
        await speech.resolve(id: 2, wavData: wav)
        await output.waitForPlayCount(1)

        #expect(await service.state == .playing)
        let events = await recorder.events
        #expect(!events.contains {
            if case .failed = $0 { return true }
            return false
        })
    }

    @Test("Handles synthesis errors, prefetch errors, invalid WAV payloads, and output errors cleanly")
    func errorHandlingSemantics() async {
        let validWav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 100)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // 1. Foreground synthesis failure emits .idle then .failed
        await service.play(sampleRequest("Fail synth"))
        await speech.waitForReceivedCount(1)
        await speech.fail(text: "Fail synth", error: ReaderError.speechSynthesisFailed(message: "backend down"))
        await recorder.waitForCount(3)
        #expect(await recorder.events == [
            .stateChanged(.buffering),
            .stateChanged(.idle),
            .failed(.speechSynthesisFailed(message: "backend down")),
        ])
        #expect(await service.state == .idle)

        // 2. Prefetch failure is silent and does not disturb active playback
        await service.play(sampleRequest("Good active"))
        await speech.waitForReceivedCount(2)
        await speech.resolve(text: "Good active", wavData: validWav)
        await output.waitForPlayCount(1)

        await service.prefetch(sampleRequest("Bad prefetch"))
        await speech.waitForReceivedCount(3)
        await speech.fail(text: "Bad prefetch", error: ReaderError.speechSynthesisFailed(message: "transient"))
        let prefetchDrained = await waitUntil { await service.inFlightCount == 0 }
        #expect(prefetchDrained)
        #expect(await service.state == .playing)
        #expect(!(await service.isCached(sampleRequest("Bad prefetch"))))

        // 3. Empty WAV payload emits .emptyAudioPayload and is NOT cached
        await service.play(sampleRequest("Empty wav"))
        await speech.waitForReceivedCount(4)
        await speech.resolve(text: "Empty wav", wavData: Data())
        await recorder.waitForCount(8)
        #expect(await recorder.events.suffix(2) == [.stateChanged(.idle), .failed(.emptyAudioPayload)])
        #expect(!(await service.isCached(sampleRequest("Empty wav"))))

        // 4. Corrupt WAV payload emits .playbackFailed and is NOT cached
        await service.play(sampleRequest("Corrupt wav"))
        await speech.waitForReceivedCount(5)
        await speech.resolve(text: "Corrupt wav", wavData: Data("NOT_A_WAV_FILE".utf8))
        await recorder.waitForCount(11)
        let lastEvent = await recorder.events.last
        if case .failed(.playbackFailed) = lastEvent {
            // expected
        } else {
            Issue.record("Expected playbackFailed for corrupt WAV, got \(String(describing: lastEvent))")
        }
        #expect(!(await service.isCached(sampleRequest("Corrupt wav"))))

        // 5. Output play() failure emits .idle then .failed
        output.setNextPlayError(.playbackFailed(message: "device unavailable"))
        await service.play(sampleRequest("Good active")) // cached!
        await recorder.waitForCount(12)
        #expect(await recorder.events.last == .failed(.playbackFailed(message: "device unavailable")))
        #expect(await service.state == .idle)

        // 6. Pause while buffering + synthesis failure emits .idle then .failed
        await service.play(sampleRequest("Fail while paused"))
        await speech.waitForReceivedCount(6)
        await service.togglePlayPause()
        #expect(await service.state == .paused)
        await speech.fail(text: "Fail while paused", error: ReaderError.speechSynthesisFailed(message: "offline"))
        await recorder.waitForCount(16)
        #expect(await recorder.events.suffix(2) == [
            .stateChanged(.idle),
            .failed(.speechSynthesisFailed(message: "offline")),
        ])

        // 7. Output resume() failure emits .idle then .failed
        await service.play(sampleRequest("Good active")) // cached
        await output.waitForPlayCount(2)
        await service.togglePlayPause() // paused
        output.setNextResumeError(.playbackFailed(message: "engine restart failed"))
        await service.togglePlayPause() // resume throws
        await recorder.waitForCount(20)
        #expect(await recorder.events.suffix(2) == [
            .stateChanged(.idle),
            .failed(.playbackFailed(message: "engine restart failed")),
        ])

        // 8. Mid-playback async output failure emits .idle then .failed
        await service.play(sampleRequest("Good active")) // cached
        await output.waitForPlayCount(3)
        let activeID = output.playCalls[2].playbackID
        output.emitFailed(playbackID: activeID, error: .playbackFailed(message: "audio route lost"))
        await recorder.waitForCount(23)
        #expect(await recorder.events.suffix(2) == [
            .stateChanged(.idle),
            .failed(.playbackFailed(message: "audio route lost")),
        ])

        // 9. External CancellationError from worker on active foreground emits .idle then .failed(.cancelled)
        await service.play(sampleRequest("External cancel"))
        await speech.waitForReceivedCount(7)
        await speech.fail(text: "External cancel", error: CancellationError())
        await recorder.waitForCount(26)
        #expect(await recorder.events.suffix(2) == [
            .stateChanged(.idle),
            .failed(.cancelled),
        ])
    }

    @Test("Multiple event subscribers receive identical ordered events and clean up on cancellation")
    func multiSubscriberEventsAndCleanup() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 64)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let output = MockAudioOutput()
        let service = AudioPlaybackService(speech: speech, output: output)

        let recorder1 = PlaybackEventRecorder(stream: await service.events())
        let recorder2 = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Broadcast test"))
        await output.waitForPlayCount(1)
        await recorder1.waitForCount(2)
        await recorder2.waitForCount(2)

        // Cancel subscriber 1; subscriber 2 continues receiving events cleanly.
        await recorder1.cancel()
        output.emitFinishedForLatest()
        await recorder2.waitForCount(4)

        #expect(await recorder1.events == [.stateChanged(.buffering), .stateChanged(.playing)])
        #expect(await recorder2.events == [
            .stateChanged(.buffering),
            .stateChanged(.playing),
            .stateChanged(.idle),
            .finished,
        ])
    }

    @Test("Production AVAudioEngineOutput initializer exposes live rate and handles idle controls cleanly")
    func productionAVAudioEngineServiceSmokeTest() async {
        let speech = ControlledSpeechService()
        let service = AudioPlaybackService(speech: speech, initialVolume: 0.8, initialRate: 1.25)

        #expect(await service.supportsLiveRate)
        #expect(await service.state == .idle)
        #expect(await service.currentVolume == 0.8)
        #expect(await service.currentRate == 1.25)

        await service.setRate(1.75)
        await service.setVolume(0.5)
        #expect(await service.currentRate == 1.75)
        #expect(await service.currentVolume == 0.5)

        await service.stop()
        await service.clearCache()
        #expect(await service.state == .idle)
    }

    // MARK: - Blocker 2 Regressions: Pause / Completion Races

    @Test("Pause between output completion and service handling preserves completion, reconciles once on resume, and discards on stop/replace")
    func pauseBetweenOutputCompletionAndServiceHandling() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }

        // Sub-case 1 (deterministic exact window): AVAudioEngineOutput completes FIRST, gate parks
        // .finished(1) before AudioPlaybackService handles it, user pauses, gate releases while paused,
        // then user resumes -> reconciles ONCE without calling playPlayer().
        do {
            let driver = FakeAudioEngineDriver()
            let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
            let eventGate = AsyncGate()
            let service = AudioPlaybackService(
                speech: speech,
                output: output,
                beforeOutputEventHandling: { event in
                    if case .finished(playbackID: 1) = event {
                        await eventGate.enterAndWait()
                    }
                }
            )
            let recorder = PlaybackEventRecorder(stream: await service.events())

            await service.play(sampleRequest("Finish then pause (A1)"))
            let started = await waitUntil { driver.scheduledCount == 1 }
            #expect(started)
            await recorder.waitForCount(2) // buffering, playing
            let playCountBeforeFinish = driver.playPlayerCount

            // Output finishes FIRST and yields .finished(1), which deterministically parks at eventGate.
            driver.triggerLatestCompletion()
            await eventGate.waitUntilEntered()

            // Pause runs BETWEEN output completing and service handling .finished(1)!
            await service.togglePlayPause()
            await recorder.waitForCount(3) // paused
            #expect(await service.state == .paused)

            // Release gate so service handles .finished(1) while paused -> MUST preserve, NOT drop or emit yet.
            await eventGate.release()
            let preserved = await waitUntil { await service.hasPendingCompletion }
            #expect(preserved)
            #expect(await service.state == .paused)
            #expect(!(await recorder.events.contains(.finished)))

            // Resume reconciles the preserved terminal completion exactly once without playing an empty buffer!
            await service.togglePlayPause()
            await recorder.waitForCount(5) // buffering, playing, paused, idle, finished
            #expect(await service.state == .idle)
            #expect(driver.playPlayerCount == playCountBeforeFinish)
            #expect(await recorder.events == [
                .stateChanged(.buffering),
                .stateChanged(.playing),
                .stateChanged(.paused),
                .stateChanged(.idle),
                .finished,
            ])
        }

        // Sub-case 2 (deterministic fast pause+resume before service consumes .finished):
        // Output completes, user pauses AND resumes before service consumes .finished -> no bufferless play, single .finished.
        do {
            let driver = FakeAudioEngineDriver()
            let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
            let eventGate = AsyncGate()
            let service = AudioPlaybackService(
                speech: speech,
                output: output,
                beforeOutputEventHandling: { event in
                    if case .finished(playbackID: 1) = event {
                        await eventGate.enterAndWait()
                    }
                }
            )
            let recorder = PlaybackEventRecorder(stream: await service.events())

            await service.play(sampleRequest("Finish then pause then fast resume (A2)"))
            let started = await waitUntil { driver.scheduledCount == 1 }
            #expect(started)
            await recorder.waitForCount(2)
            let playCountBeforeFinish = driver.playPlayerCount

            driver.triggerLatestCompletion()
            await eventGate.waitUntilEntered()

            await service.togglePlayPause() // pause while .finished(1) is still queued
            #expect(await service.state == .paused)
            await service.togglePlayPause() // resume while .finished(1) is still queued
            // Output already completed -> MUST NOT call playPlayer() on an empty buffer!
            #expect(driver.playPlayerCount == playCountBeforeFinish)

            await eventGate.release()
            let finished = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
            #expect(finished)
            #expect(await service.state == .idle)
            #expect(driver.playPlayerCount == playCountBeforeFinish)
        }

        // Sub-cases 3 & 4: Preserved completion while paused is discarded on stop() and on play() replacement.
        do {
            let output = MockAudioOutput()
            let service = AudioPlaybackService(speech: speech, output: output)
            let recorder = PlaybackEventRecorder(stream: await service.events())

            // Sub-case 3: stop() discards preserved completion
            await service.play(sampleRequest("Finish then pause then stop"))
            await output.waitForPlayCount(1)
            let id1 = output.playCalls[0].playbackID
            await service.togglePlayPause() // paused
            output.emitFinished(playbackID: id1)
            let preserved1 = await waitUntil { await service.hasPendingCompletion }
            #expect(preserved1)
            #expect(await service.state == .paused)

            await service.stop()
            #expect(!(await service.hasPendingCompletion))
            #expect(await service.state == .idle)
            try? await Task.sleep(for: .milliseconds(10))
            #expect(!(await recorder.events.contains(.finished)))

            // Sub-case 4: play() replacement discards preserved completion
            await service.play(sampleRequest("Finish then pause then replace"))
            await output.waitForPlayCount(2)
            let id2 = output.playCalls[1].playbackID
            await service.togglePlayPause() // paused
            output.emitFinished(playbackID: id2)
            let preserved2 = await waitUntil { await service.hasPendingCompletion }
            #expect(preserved2)

            await service.play(sampleRequest("Replacement utterance"))
            await output.waitForPlayCount(3)
            let id3 = output.playCalls[2].playbackID
            #expect(!(await service.hasPendingCompletion))
            #expect(await service.state == .playing)
            try? await Task.sleep(for: .milliseconds(10))
            #expect(!(await recorder.events.contains(.finished)))

            // Replacement completes naturally -> single .finished overall.
            output.emitFinished(playbackID: id3)
            let gotFinish = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
            #expect(gotFinish)
        }
    }

    @Test("AVAudioEngineOutput preserves completion callback while paused, reconciles once on resume without playing empty buffer, and discards on stop/replace")
    func outputCallbackWhilePausedPreservedReconciledAndDiscarded() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let driver = FakeAudioEngineDriver()
        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // Sub-case 1: Pause BEFORE .dataPlayedBack fires, then resume -> reconciles exactly once without calling playPlayer().
        await service.play(sampleRequest("Paused tail 1"))
        let started1 = await waitUntil { driver.scheduledCount == 1 }
        #expect(started1)
        await recorder.waitForCount(2) // buffering, playing

        await service.togglePlayPause() // pause
        await recorder.waitForCount(3) // paused
        #expect(await service.state == .paused)
        let playCallsBeforeCallback = driver.playPlayerCount

        // Hardware finishes tail frames and invokes .dataPlayedBack WHILE paused.
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        await Task.yield()

        // Must stay paused and NOT emit .finished while paused.
        #expect(await service.state == .paused)
        #expect(!(await recorder.events.contains(.finished)))

        // Resume reconciles terminal completion once without calling playerNode.play() on an empty queue.
        await service.togglePlayPause()
        let finished1 = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
        #expect(finished1)
        #expect(await service.state == .idle)
        #expect(driver.playPlayerCount == playCallsBeforeCallback)

        // Sub-case 2: Callback while paused is discarded on stop().
        await service.play(sampleRequest("Paused tail 2"))
        let started2 = await waitUntil { driver.scheduledCount == 2 }
        #expect(started2)
        await service.togglePlayPause()
        #expect(await service.state == .paused)
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()

        await service.stop()
        await output.drainCallbacksForTesting()
        await Task.yield()
        #expect(await service.state == .idle)
        #expect((await recorder.events.filter { $0 == .finished }).count == 1)

        // Sub-case 3: Callback while paused is discarded on play() replacement.
        await service.play(sampleRequest("Paused tail 3"))
        let started3 = await waitUntil { driver.scheduledCount == 3 }
        #expect(started3)
        await service.togglePlayPause()
        #expect(await service.state == .paused)
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()

        await service.play(sampleRequest("Replacement after paused tail"))
        let started4 = await waitUntil { driver.scheduledCount == 4 }
        #expect(started4)
        #expect(await service.state == .playing)
        await output.drainCallbacksForTesting()
        await Task.yield()
        #expect((await recorder.events.filter { $0 == .finished }).count == 1)

        // Replacement completes naturally -> total .finished becomes 2.
        driver.triggerLatestCompletion()
        let finished2 = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 2 }
        #expect(finished2)
        #expect(await service.state == .idle)
    }

    // MARK: - Blocker 3 Regressions: Stop During Decode & Cancelled Success Rejection

    @Test("Stop during decode rejects cancelled success before caching or playback, retains slot accounting, and does not cancel same-key replacement")
    func stopDuringDecodeRejectsCancelledSuccessAndPreservesSameKeyReplacement() async {
        let staleWav16k = WAVFixtureBuilder.makeWAV(sampleRate: 16_000, frameCount: 160)
        let freshWav48k = WAVFixtureBuilder.makeWAV(sampleRate: 48_000, frameCount: 480)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let deliveryGate = AsyncGate()

        // Park task #1 AFTER decode has already produced `.success(decoded)` and right before
        // handleSynthesisCompletion acquires the actor — reproducing the exact race window where
        // stop() + same-key play() occur after decode finishes.
        let service = AudioPlaybackService(
            speech: speech,
            output: output,
            beforeSynthesisDelivery: { taskID in
                if taskID == 1 {
                    await deliveryGate.enterAndWait()
                }
            }
        )
        let recorder = PlaybackEventRecorder(stream: await service.events())

        let request = sampleRequest("Same key sentence")

        // 1. Start task #1 and resolve synthesis with 16 kHz WAV so it decodes and parks at deliveryGate.
        await service.play(request)
        await speech.waitForReceivedCount(1)
        await speech.resolve(id: 1, wavData: staleWav16k)
        await deliveryGate.waitUntilEntered()
        #expect(await service.inFlightCount == 1)

        // 2. Call stop() while task #1 is still in-flight with its decoded .success(16kHz) result.
        await service.stop()
        #expect(await service.state == .idle)
        #expect(await service.inFlightCount == 1)

        // 3. Immediately replay the EXACT SAME KEY -> launches fresh task #2 (slot 2 of 2).
        await service.play(request)
        await speech.waitForReceivedCount(2)
        #expect(await service.state == .buffering)
        #expect(await service.inFlightCount == 2)

        // 4. Release cancelled task #1 so its `.success(16kHz)` arrives at handleSynthesisCompletion.
        await deliveryGate.release()
        let slotFreed = await waitUntil { await service.inFlightCount == 1 }
        #expect(slotFreed)

        // Task #1's cancelled success MUST NOT cache 16kHz, MUST NOT start playback, and MUST NOT cancel task #2!
        #expect(output.playCalls.isEmpty)
        #expect(!(await service.isCached(request)))
        #expect(await service.state == .buffering)
        #expect(!(await speech.cancelledRequestIDs.contains(2)))

        // 5. Resolve fresh task #2 with 48 kHz WAV -> plays 48 kHz and caches 48 kHz cleanly.
        await speech.resolve(id: 2, wavData: freshWav48k)
        await output.waitForPlayCount(1)
        let allDrained = await waitUntil { await service.inFlightCount == 0 }
        #expect(allDrained)

        #expect(await service.state == .playing)
        #expect(output.playCalls.count == 1)
        #expect(output.playCalls[0].audio.sampleRate == 48_000)
        #expect(await service.isCached(request))
        #expect(!(await recorder.events.contains {
            if case .failed = $0 { return true }
            return false
        }))
    }

    @Test("Stop while parked inside decode rejects decode result before caching or playback and frees slot")
    func stopWhileInDecodeAbortsBeforeCachingAndFreesSlot() async {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let decodeGate = AsyncGate()

        let service = AudioPlaybackService(
            speech: speech,
            output: output,
            decodeWAV: { data in
                await decodeGate.enterAndWait()
                // Even if a custom decode implementation ignores Task.isCancelled and returns audio,
                // launchSynthesis + handleSynthesisCompletion must still reject it.
                return try WAVDecoder.decode(data, cancellationCheck: { false })
            }
        )

        let request = sampleRequest("Decode cancelled mid-flight")
        await service.play(request)
        await speech.waitForReceivedCount(1)
        await speech.resolve(id: 1, wavData: wav)
        await decodeGate.waitUntilEntered()

        await service.stop()
        #expect(await service.state == .idle)
        #expect(await service.inFlightCount == 1)

        await decodeGate.release()
        let drained = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained)
        #expect(output.playCalls.isEmpty)
        #expect(!(await service.isCached(request)))
        #expect(await service.state == .idle)
    }

    // MARK: - Blocker 4 Regressions: Deadlock Freedom, Hardware Interruption Orderings, Recovery & Idle Suspension

    @Test("Synchronous AVFoundation teardown callbacks during stop() and play() never deadlock and emit no false events")
    func synchronousTeardownCallbacksNeverDeadlock() async throws {
        let driver = FakeAudioEngineDriver()
        driver.setFireCompletionSynchronouslyOnStop(true)
        driver.setFireConfigChangeSynchronouslyOnStop(true)

        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
        let collector = OutputEventCollector()
        output.setEventHandler { event in
            collector.record(event)
        }

        let audio24k = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])
        let audio48k = try DecodedAudio(sampleRate: 48_000, channels: [[0.5, -0.5, 0.25, -0.25]])

        try output.play(audio24k, playbackID: 1, rate: 1.0, volume: 1.0)
        output.stop() // synchronously invokes completion AND config change callbacks during teardown!

        try output.play(audio24k, playbackID: 2, rate: 1.0, volume: 1.0)
        try output.play(audio48k, playbackID: 3, rate: 1.25, volume: 0.8) // forces reconnectGraph + stopEngine + stopAndResetPlayer!
        output.stop()

        await output.drainCallbacksForTesting()
        #expect(collector.events.isEmpty)
    }

    @Test("Hardware interruption Ordering 1 (completion callback before config-change notification) fails once without false finish and recovers cleanly")
    func hardwareInterruptionCompletionBeforeNotificationAndRecovery() async throws {
        let driver = FakeAudioEngineDriver()
        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
        let collector = OutputEventCollector()
        output.setEventHandler { event in
            collector.record(event)
        }

        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])
        try output.play(audio, playbackID: 1, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 1)

        // Hardware change stops engine FIRST, then player stop triggers completion BEFORE notification!
        driver.simulateHardwareEngineStop()
        driver.triggerLatestCompletion()
        driver.triggerConfigurationChange()

        await output.drainCallbacksForTesting()

        let eventsAfterInterruption = collector.events
        #expect(eventsAfterInterruption.count == 1)
        if case let .failed(playbackID: id, error: .playbackFailed) = eventsAfterInterruption.first {
            #expect(id == 1)
        } else {
            Issue.record("Expected single .failed(.playbackFailed) for playbackID 1, got \(eventsAfterInterruption)")
        }

        // Recovery: playing the exact same sample rate & channel count MUST reconnect graph and succeed.
        try output.play(audio, playbackID: 2, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 2)
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        // Natural completion after recovery emits .finished(playbackID: 2).
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        #expect(collector.events.count == 2)
        #expect(collector.events.last == .finished(playbackID: 2))
    }

    @Test("Hardware interruption Ordering 2 (config-change notification before completion callback) fails once without false finish and recovers cleanly")
    func hardwareInterruptionNotificationBeforeCompletionAndRecovery() async throws {
        let driver = FakeAudioEngineDriver()
        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: -1)
        let collector = OutputEventCollector()
        output.setEventHandler { event in
            collector.record(event)
        }

        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])
        try output.play(audio, playbackID: 1, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 1)

        // Hardware change stops engine, posts notification FIRST, then completion callback fires SECOND!
        driver.simulateHardwareEngineStop()
        driver.triggerConfigurationChange()
        driver.triggerLatestCompletion()

        await output.drainCallbacksForTesting()

        let eventsAfterInterruption = collector.events
        #expect(eventsAfterInterruption.count == 1)
        if case let .failed(playbackID: id, error: .playbackFailed) = eventsAfterInterruption.first {
            #expect(id == 1)
        } else {
            Issue.record("Expected single .failed(.playbackFailed) for playbackID 1, got \(eventsAfterInterruption)")
        }

        // Recovery reconnects graph and finishes naturally.
        try output.play(audio, playbackID: 2, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 2)
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        #expect(collector.events.count == 2)
        #expect(collector.events.last == .finished(playbackID: 2))
    }

    @Test("Hardware interruption while paused fails once across both callback orderings")
    func hardwareInterruptionWhilePausedBothOrderings() async throws {
        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])

        // Ordering 1 while paused: completion before notification
        let driver1 = FakeAudioEngineDriver()
        let output1 = AVAudioEngineOutput(driver: driver1, idleSuspendDelay: -1)
        let collector1 = OutputEventCollector()
        output1.setEventHandler { event in
            collector1.record(event)
        }
        try output1.play(audio, playbackID: 10, rate: 1.0, volume: 1.0)
        output1.pause()
        driver1.simulateHardwareEngineStop()
        driver1.triggerLatestCompletion()
        driver1.triggerConfigurationChange()

        await output1.drainCallbacksForTesting()
        #expect(collector1.events.count == 1)
        if case let .failed(playbackID: id, error: .playbackFailed) = collector1.events.first {
            #expect(id == 10)
        } else {
            Issue.record("Expected single .failed for paused Ordering 1, got \(collector1.events)")
        }

        // Ordering 2 while paused: notification before completion
        let driver2 = FakeAudioEngineDriver()
        let output2 = AVAudioEngineOutput(driver: driver2, idleSuspendDelay: -1)
        let collector2 = OutputEventCollector()
        output2.setEventHandler { event in
            collector2.record(event)
        }
        try output2.play(audio, playbackID: 20, rate: 1.0, volume: 1.0)
        output2.pause()
        driver2.simulateHardwareEngineStop()
        driver2.triggerConfigurationChange()
        driver2.triggerLatestCompletion()

        await output2.drainCallbacksForTesting()
        #expect(collector2.events.count == 1)
        if case let .failed(playbackID: id, error: .playbackFailed) = collector2.events.first {
            #expect(id == 20)
        } else {
            Issue.record("Expected single .failed for paused Ordering 2, got \(collector2.events)")
        }
    }

    @Test("Idle engine suspension stops engine after natural completion, pauses engine while paused, and restarts cleanly")
    func idleEngineSuspensionAndRestart() async throws {
        let driver = FakeAudioEngineDriver()
        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: 0.03)
        let collector = OutputEventCollector()
        output.setEventHandler { event in
            collector.record(event)
        }

        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])

        // 1. After natural completion, engine suspends (stops) after idle delay and restarts on next play().
        try output.play(audio, playbackID: 1, rate: 1.0, volume: 1.0)
        #expect(driver.isEngineRunning)
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        #expect(collector.events == [.finished(playbackID: 1)])

        let stoppedWhenIdle = await waitUntil { !driver.isEngineRunning && driver.stopEngineCount == 1 }
        #expect(stoppedWhenIdle)

        // 2. While paused, engine pauses after idle delay (preserving buffer) and resume() restarts cleanly.
        try output.play(audio, playbackID: 2, rate: 1.0, volume: 1.0)
        #expect(driver.isEngineRunning)
        output.pause()

        let pausedWhenIdle = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
        #expect(pausedWhenIdle)

        try output.resume()
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        #expect(collector.events.count == 2)
        #expect(collector.events.last == .finished(playbackID: 2))
    }

    // MARK: - Second Revision Regressions: Post-Idle-Suspend Interruptions, Delayed Config Change & Small Cache Budget

    @Test("Hardware interruption after actual idle timeout fails across both callback orderings without false finish on resume, and recovers cleanly")
    func hardwareInterruptionAfterIdleTimeoutBothOrderingsResumeAndRecovery() async throws {
        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])

        // Ordering 1 after actual idle timeout: completion callback BEFORE configuration-change notification.
        do {
            let driver = FakeAudioEngineDriver()
            let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: 0.03)
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 101, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 1)
            output.pause()

            // Wait for actual idle timeout to pause the engine.
            let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
            #expect(idlePaused)

            // Interruption completion fires FIRST while engine is idle-paused; explicitly drain callback queue.
            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            // Must NOT emit a false finish.
            #expect(collector.events.isEmpty)

            // Configuration-change notification fires SECOND -> must invalidate the ambiguous completion and fail once.
            driver.triggerConfigurationChange()
            await output.drainCallbacksForTesting()

            let eventsAfterInterruption = collector.events
            #expect(eventsAfterInterruption.count == 1)
            if case let .failed(playbackID: id, error: .playbackFailed) = eventsAfterInterruption.first {
                #expect(id == 101)
            } else {
                Issue.record("Expected single .failed(.playbackFailed) for playbackID 101, got \(eventsAfterInterruption)")
            }

            // Calling resume() afterwards must NOT emit a false finish or restart the player.
            let playPlayerBeforeResume = driver.playPlayerCount
            try output.resume()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 1)
            #expect(!driver.isEngineRunning)
            #expect(!driver.isPlayerPlaying)
            #expect(driver.playPlayerCount == playPlayerBeforeResume)

            // Recovery with the same format forces graph reconnect and finishes naturally.
            try output.play(audio, playbackID: 102, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 2)
            #expect(driver.isEngineRunning)
            #expect(driver.isPlayerPlaying)
            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 2)
            #expect(collector.events.last == .finished(playbackID: 102))
        }

        // Ordering 1b after actual idle timeout: completion is processed BEFORE resume() and BEFORE
        // the configuration-change notification arrives -> must fail on resume(), never emit false finish.
        do {
            let driver = FakeAudioEngineDriver()
            let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: 0.03)
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 201, rate: 1.0, volume: 1.0)
            output.pause()
            let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
            #expect(idlePaused)

            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()

            var resumeError: (any Error)?
            do {
                try output.resume()
            } catch {
                resumeError = error
            }
            if case .playbackFailed? = resumeError as? ReaderError {
                // expected
            } else {
                Issue.record("Expected ReaderError.playbackFailed on resume after ambiguous post-idle completion, got \(String(describing: resumeError))")
            }

            // Delayed configuration-change notification arrives afterwards -> no duplicate failure or false finish.
            driver.triggerConfigurationChange()
            await output.drainCallbacksForTesting()
            #expect(collector.events.isEmpty)

            // Recovery reconnects graph and completes cleanly.
            try output.play(audio, playbackID: 202, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 2)
            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            #expect(collector.events == [.finished(playbackID: 202)])
        }

        // Ordering 2 after actual idle timeout: configuration-change notification BEFORE completion callback.
        do {
            let driver = FakeAudioEngineDriver()
            let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: 0.03)
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 301, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 1)
            output.pause()
            let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
            #expect(idlePaused)

            driver.triggerConfigurationChange()
            driver.triggerLatestCompletion()

            await output.drainCallbacksForTesting()
            let eventsAfterInterruption = collector.events
            #expect(eventsAfterInterruption.count == 1)
            if case let .failed(playbackID: id, error: .playbackFailed) = eventsAfterInterruption.first {
                #expect(id == 301)
            } else {
                Issue.record("Expected single .failed(.playbackFailed) for playbackID 301, got \(eventsAfterInterruption)")
            }

            // Resume after failure is a no-op with no false finish.
            try output.resume()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 1)

            // Recovery reconnects graph and finishes naturally.
            try output.play(audio, playbackID: 302, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 2)
            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 2)
            #expect(collector.events.last == .finished(playbackID: 302))
        }
    }

    @Test("Ordinary genuine paused completion with idle suspension enabled stops engine on idle, reconciles once on resume, and recovers cleanly")
    func ordinaryGenuinePausedCompletionWithIdleTimeoutAndServiceEndToEnd() async throws {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let driver = FakeAudioEngineDriver()
        let output = AVAudioEngineOutput(driver: driver, idleSuspendDelay: 0.03)
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // 1. Genuine tail completion arrives while paused BEFORE idle timeout (engine still running).
        await service.play(sampleRequest("Genuine paused completion"))
        let scheduled1 = await waitUntil { driver.scheduledCount == 1 }
        #expect(scheduled1)
        await recorder.waitForCount(2) // buffering, playing

        await service.togglePlayPause() // pause
        await recorder.waitForCount(3) // paused
        #expect(driver.isEngineRunning)
        let playPlayerBeforeCompletion = driver.playPlayerCount

        // Trigger genuine completion while engine is still actively running.
        driver.triggerLatestCompletion()

        // Actual idle timeout stops (not pauses) the engine for confirmed natural completion.
        let idleStopped = await waitUntil { !driver.isEngineRunning && driver.stopEngineCount == 1 }
        #expect(idleStopped)
        #expect(driver.pauseEngineCount == 0)
        #expect(await service.state == .paused)
        #expect(!(await recorder.events.contains(.finished)))

        // Resume reconciles the confirmed natural completion once without playing an empty buffer.
        await service.togglePlayPause()
        let finished1 = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
        #expect(finished1)
        #expect(await service.state == .idle)
        #expect(driver.playPlayerCount == playPlayerBeforeCompletion)

        // 2. Service-level post-idle-timeout interruption Ordering 1 fails cleanly and recovers on next play().
        await service.play(sampleRequest("Post-idle interrupted"))
        let scheduled2 = await waitUntil { driver.scheduledCount == 2 }
        #expect(scheduled2)
        await service.togglePlayPause() // pause
        let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
        #expect(idlePaused)

        driver.triggerLatestCompletion()
        driver.triggerConfigurationChange()
        let gotFailure = await waitUntil {
            (await recorder.events).contains {
                if case .failed(.playbackFailed) = $0 { return true }
                return false
            }
        }
        #expect(gotFailure)
        #expect(await service.state == .idle)
        #expect((await recorder.events.filter { $0 == .finished }).count == 1)

        // Resume while idle after failure is a no-op (no false finish).
        await service.togglePlayPause()
        #expect(await service.state == .idle)
        #expect((await recorder.events.filter { $0 == .finished }).count == 1)

        // Recovery through service plays cleanly and emits a second .finished on natural completion.
        await service.play(sampleRequest("Recovered utterance"))
        let scheduled3 = await waitUntil { driver.scheduledCount == 3 }
        #expect(scheduled3)
        #expect(await service.state == .playing)
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        driver.triggerLatestCompletion()
        let finished2 = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 2 }
        #expect(finished2)
        #expect(await service.state == .idle)
    }

    @Test("Delayed configuration-change notification after play() replacement is ignored by generation guard")
    func delayedConfigurationNotificationAfterReplacementIsIgnored() async throws {
        let driver = FakeAudioEngineDriver()
        let configGate = BlockingGate()
        let output = AVAudioEngineOutput(
            driver: driver,
            idleSuspendDelay: 0.03,
            beforeConfigurationChangeHandling: {
                configGate.enterAndWait()
            }
        )
        let collector = OutputEventCollector()
        output.setEventHandler { event in
            collector.record(event)
        }

        let audio24k = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])
        let audio48k = try DecodedAudio(sampleRate: 48_000, channels: [[0.5, -0.5, 0.25, -0.25]])

        // Start playback 1 (generation 1).
        try output.play(audio24k, playbackID: 1, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 1)

        // Hardware stops engine and posts configuration change for generation 1, which parks at configGate.
        driver.simulateHardwareEngineStop()
        driver.triggerConfigurationChange()
        let gateEntered = await configGate.waitUntilEntered()
        #expect(gateEntered)

        // Replace with playback 2 (generation 2) BEFORE generation 1's notification executes.
        try output.play(audio48k, playbackID: 2, rate: 1.0, volume: 1.0)
        #expect(driver.reconnectCount == 2)
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        // Release generation 1's delayed notification -> generation mismatch must ignore it completely!
        configGate.release()
        await output.drainCallbacksForTesting()

        #expect(collector.events.isEmpty)
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        // Playback 2 finishes naturally without interference.
        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        #expect(collector.events == [.finished(playbackID: 2)])
    }

    // MARK: - Third Revision Regressions: Parked Post-Idle Interruption Completion Across Resume

    @Test("Post-idle interruption completion parked before lock across resume fails once without false finish, ignores delayed config change, and recovers cleanly")
    func parkedIdleSuspendedCompletionAcrossResumeFailsOnceAndRecovers() async throws {
        let audio = try DecodedAudio(sampleRate: 24_000, channels: [[0.1, 0.2, 0.3, 0.4]])

        // Sub-case 1 (exact blocker ordering): interruption completion queues while idle-suspended and
        // parks before engineLock; resume() returns and restarts engine/player; completion callback is
        // released BEFORE configuration-change notification -> emits single .failed, never .finished.
        do {
            let driver = FakeAudioEngineDriver()
            let completionGate = BlockingGate()
            let output = AVAudioEngineOutput(
                driver: driver,
                idleSuspendDelay: 0.03,
                beforePlaybackCompletionHandling: { playbackID in
                    if playbackID == 101 {
                        completionGate.enterAndWait()
                    }
                }
            )
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 101, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 1)
            output.pause()

            let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
            #expect(idlePaused)

            // Queue interruption completion while idle-suspended and park it before engineLock.
            driver.triggerLatestCompletion()
            let parked = await completionGate.waitUntilEntered()
            #expect(parked)

            // Resume returns and restarts engine/player BEFORE completion callback acquires engineLock.
            try output.resume()
            #expect(driver.isEngineRunning)
            #expect(driver.isPlayerPlaying)
            #expect(collector.events.isEmpty)

            // Release completion callback BEFORE configuration-change notification arrives.
            completionGate.release()
            await output.drainCallbacksForTesting()

            #expect(collector.events.count == 1)
            if case let .failed(playbackID: id, error: .playbackFailed) = collector.events.first {
                #expect(id == 101)
            } else {
                Issue.record("Expected single .failed(.playbackFailed) for playbackID 101, got \(collector.events)")
            }
            #expect(!driver.isEngineRunning)
            #expect(!driver.isPlayerPlaying)

            // Delayed configuration-change notification arrives afterwards -> no duplicate failure or false finish.
            driver.triggerConfigurationChange()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 1)

            // Recovery with the same format forces graph reconnect and finishes naturally.
            try output.play(audio, playbackID: 102, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 2)
            #expect(driver.isEngineRunning)
            #expect(driver.isPlayerPlaying)

            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 2)
            #expect(collector.events.last == .finished(playbackID: 102))
        }

        // Sub-case 2: parked idle-suspended completion across resume() followed by pause() before lock ->
        // must still fail once and never promote to confirmed natural completion.
        do {
            let driver = FakeAudioEngineDriver()
            let completionGate = BlockingGate()
            let output = AVAudioEngineOutput(
                driver: driver,
                idleSuspendDelay: 0.03,
                beforePlaybackCompletionHandling: { playbackID in
                    if playbackID == 201 {
                        completionGate.enterAndWait()
                    }
                }
            )
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 201, rate: 1.0, volume: 1.0)
            output.pause()
            let idlePaused = await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 }
            #expect(idlePaused)

            driver.triggerLatestCompletion()
            #expect(await completionGate.waitUntilEntered())

            // Resume restarts engine/player, then pause() re-enters .paused while engine is running.
            try output.resume()
            #expect(driver.isEngineRunning)
            output.pause()
            #expect(driver.isEngineRunning)
            #expect(!driver.isPlayerPlaying)

            completionGate.release()
            await output.drainCallbacksForTesting()

            #expect(collector.events.count == 1)
            if case let .failed(playbackID: id, error: .playbackFailed) = collector.events.first {
                #expect(id == 201)
            } else {
                Issue.record("Expected single .failed(.playbackFailed) for playbackID 201, got \(collector.events)")
            }
            #expect(!driver.isEngineRunning)
            #expect(!driver.isPlayerPlaying)

            // Delayed config change and subsequent resume() emit no duplicate failure or false finish.
            driver.triggerConfigurationChange()
            await output.drainCallbacksForTesting()
            try output.resume()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 1)

            // Recovery reconnects graph and finishes naturally.
            try output.play(audio, playbackID: 202, rate: 1.0, volume: 1.0)
            #expect(driver.reconnectCount == 2)
            driver.triggerLatestCompletion()
            await output.drainCallbacksForTesting()
            #expect(collector.events.count == 2)
            #expect(collector.events.last == .finished(playbackID: 202))
        }

        // Sub-case 3: obsolete tokens are discarded cleanly when stop() or play() replacement runs
        // after resume() while the idle-suspended completion is still parked before engineLock.
        do {
            // 3a: resume() then stop() before parked completion gets lock.
            let driverA = FakeAudioEngineDriver()
            let gateA = BlockingGate()
            let outputA = AVAudioEngineOutput(
                driver: driverA,
                idleSuspendDelay: 0.03,
                beforePlaybackCompletionHandling: { playbackID in
                    if playbackID == 301 {
                        gateA.enterAndWait()
                    }
                }
            )
            let collectorA = OutputEventCollector()
            outputA.setEventHandler { event in
                collectorA.record(event)
            }

            try outputA.play(audio, playbackID: 301, rate: 1.0, volume: 1.0)
            outputA.pause()
            #expect(await waitUntil { !driverA.isEngineRunning && driverA.pauseEngineCount == 1 })

            driverA.triggerLatestCompletion()
            #expect(await gateA.waitUntilEntered())

            try outputA.resume()
            outputA.stop()

            gateA.release()
            driverA.triggerConfigurationChange()
            await outputA.drainCallbacksForTesting()
            #expect(collectorA.events.isEmpty)

            // 3b: resume() then play() replacement before parked completion & gen-1 config change get lock.
            let driverB = FakeAudioEngineDriver()
            let gateB = BlockingGate()
            let outputB = AVAudioEngineOutput(
                driver: driverB,
                idleSuspendDelay: 0.03,
                beforePlaybackCompletionHandling: { playbackID in
                    if playbackID == 311 {
                        gateB.enterAndWait()
                    }
                }
            )
            let collectorB = OutputEventCollector()
            outputB.setEventHandler { event in
                collectorB.record(event)
            }

            try outputB.play(audio, playbackID: 311, rate: 1.0, volume: 1.0)
            #expect(driverB.reconnectCount == 1)
            outputB.pause()
            #expect(await waitUntil { !driverB.isEngineRunning && driverB.pauseEngineCount == 1 })

            // Queue gen-1 completion (parks at gateB) and gen-1 config change (queues behind gateB).
            driverB.triggerLatestCompletion()
            #expect(await gateB.waitUntilEntered())
            driverB.triggerConfigurationChange()

            // Resume then replace with playback 312 (same format) before gen-1 callbacks get engineLock.
            try outputB.resume()
            try outputB.play(audio, playbackID: 312, rate: 1.0, volume: 1.0)
            #expect(driverB.reconnectCount == 2)
            #expect(driverB.isEngineRunning)
            #expect(driverB.isPlayerPlaying)

            // Release gen-1 callbacks -> obsolete token 311 and gen-1 config change are both discarded!
            gateB.release()
            await outputB.drainCallbacksForTesting()
            #expect(collectorB.events.isEmpty)
            #expect(driverB.isEngineRunning)
            #expect(driverB.isPlayerPlaying)

            // Replacement playback 312 completes naturally.
            driverB.triggerLatestCompletion()
            await outputB.drainCallbacksForTesting()
            #expect(collectorB.events == [.finished(playbackID: 312)])
        }

        // Sub-case 4: genuine completion (NOT idle-suspended) parked before lock across pause/resume
        // STILL emits .finished(playbackID:) cleanly.
        do {
            let driver = FakeAudioEngineDriver()
            let completionGate = BlockingGate()
            let output = AVAudioEngineOutput(
                driver: driver,
                idleSuspendDelay: 0.03,
                beforePlaybackCompletionHandling: { playbackID in
                    if playbackID == 401 {
                        completionGate.enterAndWait()
                    }
                }
            )
            let collector = OutputEventCollector()
            output.setEventHandler { event in
                collector.record(event)
            }

            try output.play(audio, playbackID: 401, rate: 1.0, volume: 1.0)
            #expect(driver.isEngineRunning)
            #expect(driver.isPlayerPlaying)

            // Natural completion fires while engine is actively running (not idle-suspended).
            driver.triggerLatestCompletion()
            #expect(await completionGate.waitUntilEntered())

            // Pause and immediately resume before callback acquires engineLock.
            output.pause()
            try output.resume()
            #expect(driver.isEngineRunning)
            #expect(driver.isPlayerPlaying)

            completionGate.release()
            await output.drainCallbacksForTesting()
            #expect(collector.events == [.finished(playbackID: 401)])
        }
    }

    @Test("Service end-to-end: parked post-idle interruption completion across togglePlayPause resume fails once without false finish and recovers")
    func serviceEndToEndParkedPostIdleCompletionAcrossResume() async throws {
        let wav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 240)
        let speech = ControlledSpeechService { _ in
            SynthesizeSpeechResult(wavData: wav)
        }
        let driver = FakeAudioEngineDriver()
        let completionGate = BlockingGate()
        let output = AVAudioEngineOutput(
            driver: driver,
            idleSuspendDelay: 0.03,
            beforePlaybackCompletionHandling: { playbackID in
                if playbackID == 1 {
                    completionGate.enterAndWait()
                }
            }
        )
        let service = AudioPlaybackService(speech: speech, output: output)
        let recorder = PlaybackEventRecorder(stream: await service.events())

        await service.play(sampleRequest("Parked post-idle interruption"))
        #expect(await waitUntil { driver.scheduledCount == 1 })
        await recorder.waitForCount(2) // buffering, playing
        #expect(driver.reconnectCount == 1)

        await service.togglePlayPause()
        await recorder.waitForCount(3) // paused
        #expect(await waitUntil { !driver.isEngineRunning && driver.pauseEngineCount == 1 })

        // Queue interruption completion while idle-suspended and park before engineLock.
        driver.triggerLatestCompletion()
        #expect(await completionGate.waitUntilEntered())

        // User resumes via service BEFORE completion callback acquires engineLock.
        await service.togglePlayPause()
        await recorder.waitForCount(4) // playing
        #expect(await service.state == .playing)
        #expect(driver.isEngineRunning)
        #expect(driver.isPlayerPlaying)

        // Release completion callback BEFORE configuration-change notification arrives.
        completionGate.release()
        await output.drainCallbacksForTesting()

        let failedCountReached = await waitUntil {
            let events = await recorder.events
            let hasFailure = events.contains {
                if case .failed(.playbackFailed) = $0 { return true }
                return false
            }
            let isIdle = await service.state == .idle
            return hasFailure && isIdle
        }
        #expect(failedCountReached)

        // Delayed configuration-change notification arrives afterwards -> no duplicate failure or false finish.
        driver.triggerConfigurationChange()
        await output.drainCallbacksForTesting()
        await Task.yield()

        let eventsBeforeRecovery = await recorder.events
        let failureEvents = eventsBeforeRecovery.filter {
            if case .failed(.playbackFailed) = $0 { return true }
            return false
        }
        #expect(failureEvents.count == 1)
        #expect(!eventsBeforeRecovery.contains(.finished))
        #expect(await service.state == .idle)

        // Recovery through service reconnects graph and finishes naturally.
        await service.play(sampleRequest("Recovered after parked interruption"))
        #expect(await waitUntil { driver.scheduledCount == 2 })
        #expect(driver.reconnectCount == 2)
        #expect(await service.state == .playing)

        driver.triggerLatestCompletion()
        await output.drainCallbacksForTesting()
        let gotNaturalFinish = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
        #expect(gotNaturalFinish)
        #expect(await service.state == .idle)
    }

    @Test("Utterance larger than configured cache budget while buffering paused synthesizes once, resumes cleanly, and cleans up on stop/replacement")
    func oversizedUtteranceWhileBufferingPausedIsBoundedResumesAndCleansUp() async {
        // 300 mono frames decoded as Float32 = 1,200 bytes > 512-byte cache budget.
        let oversizedWav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 300)
        // 50 mono frames decoded as Float32 = 200 bytes <= 512-byte cache budget.
        let smallWav = WAVFixtureBuilder.makeWAV(sampleRate: 24_000, frameCount: 50)

        let speech = ControlledSpeechService(honorCancellation: true)
        let output = MockAudioOutput()
        let service = AudioPlaybackService(
            speech: speech,
            output: output,
            cacheCapacity: 20,
            maxCacheMemoryBytes: 512
        )
        let recorder = PlaybackEventRecorder(stream: await service.events())

        // Seed cache with one small entry to ensure oversized utterances neither evict it nor break the byte budget.
        let smallSeed = sampleRequest("Small cached seed")
        await service.prefetch(smallSeed)
        await speech.waitForReceivedCount(1)
        await speech.resolve(text: "Small cached seed", wavData: smallWav)
        let seedCached = await waitUntil { await service.isCached(smallSeed) }
        #expect(seedCached)
        #expect(await service.cacheMemoryBytes == 200)

        // Sub-case 1: Buffer oversized utterance, pause while buffering, resolve -> bounded to 1 synthesis, resumes cleanly.
        let large1 = sampleRequest("Oversized paused 1")
        await service.play(large1)
        await speech.waitForReceivedCount(2)
        #expect(await service.state == .buffering)

        await service.togglePlayPause()
        #expect(await service.state == .paused)

        await speech.resolve(text: "Oversized paused 1", wavData: oversizedWav)
        let drained1 = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained1)

        // Allow ample scheduling turns to verify there is NO endless requeue loop!
        try? await Task.sleep(for: .milliseconds(30))
        await Task.yield()

        #expect(await speech.receivedRequests.filter { $0.text == "Oversized paused 1" }.count == 1)
        #expect(await service.inFlightCount == 0)
        #expect(await service.state == .paused)
        #expect(await service.hasPreparedActiveAudio)
        #expect(!(await service.isCached(large1)))
        #expect(await service.isCached(smallSeed))
        #expect(await service.cacheMemoryBytes == 200)
        #expect(output.playCalls.isEmpty)

        // Resume plays prepared audio immediately with ZERO additional synthesis requests and releases prepared buffer.
        await service.togglePlayPause()
        await output.waitForPlayCount(1)
        #expect(await service.state == .playing)
        #expect(!(await service.hasPreparedActiveAudio))
        #expect(await speech.receivedRequests.filter { $0.text == "Oversized paused 1" }.count == 1)
        #expect(output.playCalls[0].audio.frameCount == 300)

        output.emitFinished(playbackID: output.playCalls[0].playbackID)
        let gotFinish1 = await waitUntil { (await recorder.events.filter { $0 == .finished }).count == 1 }
        #expect(gotFinish1)
        #expect(await service.state == .idle)

        // Sub-case 2: Oversized prepared audio while paused is cleaned up on stop() and never plays on subsequent togglePlayPause().
        let large2 = sampleRequest("Oversized paused then stop")
        await service.play(large2)
        await speech.waitForReceivedCount(3)
        await service.togglePlayPause()
        #expect(await service.state == .paused)

        await speech.resolve(text: "Oversized paused then stop", wavData: oversizedWav)
        let drained2 = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained2)
        try? await Task.sleep(for: .milliseconds(20))

        #expect(await speech.receivedRequests.filter { $0.text == "Oversized paused then stop" }.count == 1)
        #expect(await service.hasPreparedActiveAudio)
        #expect(output.playCalls.count == 1)

        await service.stop()
        #expect(await service.state == .idle)
        #expect(!(await service.hasPreparedActiveAudio))
        await service.togglePlayPause() // idle no-op
        #expect(await service.state == .idle)
        #expect(output.playCalls.count == 1)

        // Sub-case 3: Oversized prepared audio while paused is cleaned up on play() replacement.
        let large3 = sampleRequest("Oversized paused then replace")
        await service.play(large3)
        await speech.waitForReceivedCount(4)
        await service.togglePlayPause()
        #expect(await service.state == .paused)

        await speech.resolve(text: "Oversized paused then replace", wavData: oversizedWav)
        let drained3 = await waitUntil { await service.inFlightCount == 0 }
        #expect(drained3)
        try? await Task.sleep(for: .milliseconds(20))

        #expect(await speech.receivedRequests.filter { $0.text == "Oversized paused then replace" }.count == 1)
        #expect(await service.hasPreparedActiveAudio)

        // Replace with cached smallSeed -> clears prepared audio immediately and plays smallSeed (50 frames).
        await service.play(smallSeed)
        await output.waitForPlayCount(2)
        #expect(!(await service.hasPreparedActiveAudio))
        #expect(await service.state == .playing)
        #expect(output.playCalls[1].audio.frameCount == 50)
        #expect(await service.cacheMemoryBytes <= 512)
    }
}
