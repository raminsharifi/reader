# Local inference on iPad

## What runs

Both pinned Q8_0 GGUF voices use audio.cpp's PocketTTSSession and ggml CPU backend. The bridge requests `optimized_v1` and can fall back to the default implementation. Native archives are Release ARM64 with Accelerate and ggml CPU repacking enabled. Keep cross-compilation portable across iPadOS 18 hardware. Host-native code generation could introduce instructions unavailable on an older tablet. Swift uses Accelerate to clip float PCM and convert WAV samples.

The audio.cpp target builds without the optional ggml Metal backend. Enabling it would need the iOS shader/library integration, graph and operator coverage checks for each streaming model, and physical-device comparisons including UI contention and power. The GGUF weights and safetensors speaker states provide no Core ML graph. The upstream private ANE option is restricted to ARM64 macOS. A public Core ML implementation would require conversion, stateful streaming and numerical validation before evaluating compute placement. The separate Caramel-2 path uses MLX Metal. No Neural Engine speedup is claimed.

Vision handles PDF OCR with a single upright raster capped at 2,500 pixels on its long side, independently of screen scale. Foundation Models streams Reading Assistant text on supported systems with UI updates coalesced to about 10 Hz. Frameworks choose their own compute resources. Neither substitutes for the selected speech model.

## Playback and pressure

- One actor owns the playback session. Each pull produces one native event. Float buffers go straight to AVAudioPlayerNode through AVAudioUnitTimePitch. No sentence WAV is built for playback. The private [pull-only patch](Native/pull-only.patch) removes the duplicate merged waveform from both models' shared session. **Rebuild native archives after updating.** The final audio.cpp result is intentionally empty for this path. Consumers must read events.
- A single producer can prepare at most the displayed sentence and one successor. For audio.cpp, ten scheduled buffers share the budget across that boundary. Each native event is capped at 4,800 mono samples at 24 kHz. This bounds scheduled float payload to 192,000 bytes, plus the native event, framework internals and model state. A suspended producer wakes on playback credit, resume, continuation or stop. Pausing can let an in-flight pull finish.
- Only the final played-back callback and end-of-stream together permit a sentence advance. Stop invalidates callbacks, flushes the player and cancels the actor by run ID. A native load, start or single pull already executing can finish before the next command. Mid-playback failures stop instead of sending a partially played sentence for retry.
- Normal worker caps are three for Gradium and four for PocketTTS, reserving one active processor where possible. Low Power Mode or serious thermal state reduces the cap to two at the next sentence, halves the buffer limit and suppresses new speculative sentences. Critical temperature aborts local inference at a pull boundary. Memory warnings evict idle sessions or flag an active session for eviction after the utterance. Export has a separate session, writes PCM incrementally off the main actor and releases its cache at completion.
- In Instruments, filter for subsystem `com.phonon.reader.ipad`, category `Speech`. Correlate Stream requested, First PCM, Node started, Sentence played and Stream stopped by signpost ID. Load local model has a separate interval with the worker count. Queue empty during synthesis indicates possible starvation, and cannot detect every hardware underrun. No book text or PCM is logged.

## Physical iPad Pro results, 17 December 2026

The 13-inch iPad Pro (M4) ran iPadOS 27.3 with Xcode 27.3, development-signed Release, `PHONON_PROFILE`, and the two pinned CPU models. The profiling launch mutes only its mixer. Ten separate launches ran the same five-sentence protocol per voice at 1× with fallback disabled. Each launch measured one fresh model session and five warm starts. Gradium ran first on every launch. Filesystem caching can affect fresh sessions. Timings exclude the separate Instruments capture.

| Voice | Fresh session median (range) | Warm median / p95, 50 starts | Median unpaced RTF | Largest sampled process footprint |
|---|---:|---:|---:|---:|
| Gradium Phonon, default | 265 ms (253–503) | 84 / 107 ms | 0.153 | 345 MiB |
| PocketTTS, Alba | 129.5 ms (114–251) | 106 / 106 ms | 0.220 | 546 MiB |

Play to the first observed `.playing` state measures scheduling the first buffer. It excludes device output and speaker latency. RTF divides generation wall time by generated audio duration, so 0.153 represents 153 ms of computation per second of audio. The footprint includes the entire app, processing, WAV export and, for Studio, a switch to Anna. Sampling about every 100 ms can miss short spikes. All thermal readings were nominal. These short runs do not establish sustained temperature, battery consumption or screen-off continuity.

All 20 streaming checks passed cancellation, replacement, pause/resume and three consecutive sentence completions at 1.5×, with no empty-queue callbacks observed during generation. Stop returned in 2–23 ms. Each launch also passed PDF text extraction, Vision OCR of a synthetic scan, EPUB fragment navigation, position and bookmark persistence, non-silent PCM, Anna voice switching and WAV export at two speeds. The [device protocol](../docs/ipad-pro-profiling.md#run-the-optimized-device-smoke-test) includes reproduction commands and longer tests.

A separate 16-second Time Profiler recording sampled the Phonon process during the synthetic workload. Of 37,312 time-profile samples, 6,804 had `ggml_barrier` at the top, 5,635 had `ggml_vec_dot_q8_0_q8_0`, and 3,829 had `ggml_vec_dot_f16`. These CPU stack counts include concurrent threads and do not represent percentages of elapsed playback time.

Three subsequent launches with `--two-workers` kept the same warm medians (15 starts per voice). Median unpaced RTF rose from 0.153 to 0.187 for Gradium and from 0.220 to 0.227 for PocketTTS. Median stop-through-replacement time rose from 108 to 120 ms for Gradium and 131 to 167 ms for PocketTTS. Both remained fast enough to stream at 1.5× with no observed empty-queue events. These sequential runs support retaining the normal caps and keeping the two-worker path available under pressure. The comparison did not measure energy savings.

A separate on-device Reading Assistant check asked for the color of a ferry in a synthetic passage using the same Foundation Models session and streaming UI update code as the app. The first non-empty update contained the correct answer after 2.49 seconds. This is one functional trial, not a latency distribution. No model response or personal document text is logged.

## Caramel-2 on the M4 iPad Pro

The [native implementation](Native/Caramel/Caramel.cpp) runs the acoustic transformer and causal vocoder on one dedicated MLX thread. Playback and export can share an immutable model at the same precision. Streaming uses up to four scheduled buffers, each at most 15,360 mono float samples at 48 kHz. Low Power Mode or serious thermal pressure reduces this to two. The app checks available memory before creating a new model. If the selected quality cannot fit, choose a lighter profile manually.

On 17 December 2026, a development-signed Release profiling build on a 13-inch M4 iPad Pro synthesized “A yellow ferry crossed the bay.” with both voices. The table covers the first run of two per setting. The first voice included model initialization and the second reused its weights. The memory column is a process-wide sample taken every 25 ms during those two renders. It includes loading, previous allocations and framework overhead. Short peaks can be missed.

| Setting | First complete WAV (female) | Second complete WAV (male) | Sampled process peak |
| --- | ---: | ---: | ---: |
| Original BF16 | 4.65 s | 1.34 s | 2,807 MiB |
| 8-bit | 2.69 s | 0.87 s | 2,514 MiB |
| 4-bit | 2.55 s | 0.88 s | 1,532 MiB |

The clips were 2.24–2.40 seconds long. These times measure full synthesis, excluding disk writes. Playback streams before synthesis completes. All three profiles passed stop, restart, pause, resume, three sentence boundaries at 1.5× and incremental WAV export. No queue emptied during generation in these checks. The second run reproduced all six voices and quality combinations. It had one slow Stop at 726 ms for 4-bit, with 952 ms from Stop to replacement playback. The other five Stop checks across the two runs took 3–23 ms. The measurement includes synchronous AVAudioEngine teardown. The cause of the outlier remains unconfirmed. The profiling mixer was muted. Long-session thermal behavior, battery life and perceptual quality need separate evaluation.

For reproduction, first install a signed Release build with `PHONON_PROFILE` and use Voice settings to download Caramel-2. From the iPad project directory, run `./Tests/caramel-smoke.sh "$DEVICE_UDID"` with the iPad unlocked. The test reads the installed model files, uses an isolated library and saves synthetic test clips and its report in the app container under `Library/Application Support/Smoke`. Reinstall the ordinary Release build afterward.

## Simulator results, 17 December 2026

iPad Pro 11-inch (M5) simulator, iPadOS 26.5, CoreSimulator 1215.3, Apple M3 Pro host, Xcode 27.3 (27C47), Debug Swift + Release native library, 1× playback. Three successive pairs of baseline then streaming app launches. The baseline was a local pre-change build with the same timing helper added. Both versions used audio.cpp `1148eff2c677c14e81aa8d9e9130ea4cab85c8a1` with the four files verified by [the smoke script](Tests/simulator-smoke.sh). No network fallback or substitute voice entered timing. Anna was not provisioned.

| Profile | Playback | Fresh session ms, all runs | Warm median / p95 ms | Unpaced real-time factors, all runs |
|---|---|---|---|---|
| Gradium default | Whole WAV | 1854, 1380, 1952 | 501 / 1504 | 0.2255, 0.1827, 0.1875 |
| Gradium default | Streaming | 457, 505, 676 | 42 / 85 | 0.1707, 0.1930, 0.4402 |
| PocketTTS Alba | Whole WAV | 898, 944, 1001 | 469 / 1578 | 0.1428, 0.1486, 0.3251 |
| PocketTTS Alba | Streaming | 248, 236, 515 | 53 / 127 | 0.1807, 0.1524, 0.4513 |

The measured interval begins immediately before `Narration.play` and ends at the first observation of `.playing`, polling with a requested 2 ms sleep on the main actor. Scheduling can round these readings substantially. The old player started after collecting and decoding a WAV. The new player starts after scheduling the first PCM buffer. These are **startup proxies**, with no measurement of first non-silent render, speaker output or highlight drift. The fresh session starts with the lighthouse sentence. OS file caches may be warm. Each run then starts and stops the five sentences from the [profiling protocol](../docs/ipad-pro-profiling.md) in order, giving 15 warm starts per row. At that sample size nearest-rank p95 is the maximum.

The last column divides wall time to synthesize all five sentences without pacing by the actual generated duration. No fixed generation seed was imposed. Host load varied, including concurrent builds and another simulator. The last pair had conspicuously high factors. All samples are included. Startup improved in this simulator comparison, while unpaced throughput showed no consistent improvement. The sample is smaller than the device protocol. Earlier trials before a host simulator framework change and interrupted attempts from overlapping test installations are excluded from this paired comparison.

All six streaming checks (three per voice) reached playback before the long sentence finished generating, cancelled it, superseded a second request and completed three new sentences after pause/resume at 1.5×. Stop returned in 2–11 ms. Stop through replacement playback, including the intervening request and deliberate 5 ms delay, took 65–106 ms. Peak scheduled depth was ten buffers with zero observed empty-queue callbacks during generation in these short checks. This checks state transitions and callback timing only. The simulator comparison alone cannot establish physical performance. See the separate device measurements above.

## Reproduce

Run from the iPad directory, substituting the booted simulator UDID and pinned Models directory. Keep other tests off this destination. The smoke script replaces and launches the Debug app on that simulator.

```sh
./Native/build.sh iphonesimulator
xcodebuild -project Phonon.xcodeproj -scheme Phonon \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/perf build-for-testing
app="$PWD/.build/perf/Build/Products/Debug-iphonesimulator/Phonon.app"
set -o pipefail
for i in 1 2 3; do
  ./Tests/simulator-smoke.sh "$UDID" "$MODELS" "$app" | tee ".build/candidate-$i.log"
done
python3 Tests/summarize-timings.py .build/candidate-{1,2,3}.log
```

For paired testing, preserve a separate baseline app and run it immediately before the candidate in each iteration, using a separate log prefix. The original project was uncommitted. To instrument a saved pre-change checkout, copy just `benchmark(_:assets:)` and its call before the first synthesis inside the profile loop from [DebugSmoke](App/DebugSmoke.swift). Keep that checkout's bridge and native archive together. The extra streaming assertions require the candidate. A Release compile check for a generic iOS destination uses `./Native/build.sh iphoneos` followed by `xcodebuild -project Phonon.xcodeproj -scheme Phonon -configuration Release -destination 'generic/platform=iOS' -derivedDataPath .build/perf-device CODE_SIGNING_ALLOWED=NO build`.
