# Phonon Reader on iPad Pro

Use Simulator for document, playback-state and layout checks. Use a physical iPad for latency, peak memory, power, thermal stability and accelerator claims. [Apple’s performance guidance](https://developer.apple.com/documentation/xcode/improving-your-app-s-performance) explains the difference in measurement fidelity. [Metal in Simulator](https://developer.apple.com/documentation/metal/developing-metal-apps-that-run-in-simulator) uses the Mac’s hardware.

## Simulator smoke pass

1. Run the iPad app from Xcode on an 11-inch iPad Pro simulator. Repeat on a 13-inch simulator with a narrow multitasking window. Record runtime, destination and build. Keep these results in a separate report headed **Simulator**.
2. Import a multi-chapter EPUB, a text PDF and a scanned PDF. Verify page order and OCR, search for repeated text, then jump to the second occurrence. Save a bookmark, resize and relaunch. Confirm the same document and location reopen. Check the sidebar, shortcuts and large text in both orientations.
3. With a supported local voice provisioned, turn off server fallback and start a sample. Compare the active sentence to the audio across two transitions, then tap ahead during generation, pause and resume. Check that the old sentence never reappears. Verify the exported WAV has a valid header, nonzero duration and audible content. If only a test double or system voice is available, mark the model path untested.
4. Exercise failure paths with a missing model and an unavailable server. Check that an offline failure is actionable and causes no unapproved upload. Record all skips, including unsupported simulator operations.

## Physical device setup

Use a development-signed Release build with symbols. In Xcode, select the physical iPad as the destination, check **Edit Scheme → Profile → Release**, then **Product → Profile**. For attachment by PID, launch the same optimized build on the iPad without a debugger. Confirm Developer Mode and pairing beforehand using [Apple’s device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

- Compare baseline and candidate on the same device. Record source revision and any uncommitted changes, OS, Xcode, chip, RAM, battery level, Low Power Mode, screen brightness, ambient conditions and audio route. Keep these fixed. Start each trial at nominal thermal state and let the tablet cool between trials.
- Prepare the same voices and input files in both builds. Record SHA-256 values, speed 1×, model version, quantization, backend and worker count. Exercise each available local profile independently, including PocketTTS Alba and Anna and Gradium Phonon when installed. Report missing profiles. Exclude remote, automatic fallback and substitute system voices from model timings.
- Disable fallback and disable network access on the test iPad after provisioning. Use a USB connection for Instruments. For power measurements repeat unplugged, using on-device recording where available. Do not record personal books, credentials or voice samples in shared reports.
- Reuse the same text and sentence boundaries. For a repeatable short trial, paste the following into Quick Read. For sustained trials repeat this paragraph 300 times with blank lines and use the same file for both builds.

> The ferry arrived at noon. Two gulls wheeled above the pier while the passengers stepped ashore. Across the harbour, a red boat drifted past the lighthouse and disappeared into a bank of fog. The bell rang twice. Then the water was still.

## Run the optimized device smoke test

Use a dedicated test device or finish reading first. The script stops the installed Phonon process. Its synthetic documents, voices, WAVs and report live under `Library/Application Support/Smoke`, separately from the normal library. The profiling launch mutes its own mixer. It does not change system volume. The audio paths test real local models and do not use Homelab. Use the [pinned directory structure](../ipad/README.md#verification) for the model files. Include Anna to test switching speakers.

From the repository root, set `UDID`, `TEAM` and `MODELS` to the physical device identifier, team ID and absolute model directory. Follow the [signing setup](../ipad/README.md#build-and-run) first. If automatic provisioning creates profiles with an empty App Group list, open both targets in Signing & Capabilities with the iPad selected and verify the group appears on each target before retrying. Device registration, if needed, consumes a team slot.

```bash
cd ipad
set -e -o pipefail
./Native/build.sh iphoneos
build_device() {
    xcodebuild -project Phonon.xcodeproj -scheme Phonon -configuration Release \
        -destination "platform=iOS,id=$UDID" -derivedDataPath .build/device \
        -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic "$@" build
    app=.build/device/Build/Products/Release-iphoneos/Phonon.app
    codesign --verify --deep --strict "$app"
    xcrun devicectl device install app --device "$UDID" "$app"
}
build_device 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PHONON_PROFILE'
./Tests/device-smoke.sh "$UDID" "$MODELS" --check-assistant
for i in {1..10}; do
    ./Tests/device-smoke.sh "$UDID" "$MODELS" | tee ".build/device-$i.log"
done
python3 Tests/summarize-timings.py --device .build/device-[1-9].log .build/device-10.log
./Tests/device-smoke.sh "$UDID" "$MODELS" --two-workers
build_device
xcrun devicectl device process launch --device "$UDID" --terminate-existing com.phonon.reader.ipad
```

The last build restores a standard Release binary without test launch options. Test assets remain in the Smoke directory. Avoid `devicectl device copy to --remove-existing-content true` for cleanup. During testing the command affected files outside its requested subdirectory. For a disposable test install, delete the test app only after collecting the results and checking that it contains no user data. The optional assistant check asks a question about a synthetic passage and explicitly reports a skip if the system model is unavailable. The two-worker switch limits CPU concurrency without changing the system power setting. Keep those logs separate. The short check samples process footprint and thermal state about every 100 ms. It measures Play to scheduling the first buffer. Use the full protocol below for actual render latency, long-session stability and energy.

## Capture traces from the repository root

The [trace helper](profile-ipad.sh) requires Bash, Python 3, Git and Xcode. Find the physical iPad UDID in Xcode or the hardware section of the device inventory, then find Phonon’s running PID. Use the hardware UDID even if the device inventory shows a different pairing identifier.

```bash
xcrun xctrace list devices
xcrun xctrace list templates
export IPAD_UDID='replace-with-physical-hardware-udid'
xcrun devicectl device info processes --device "$IPAD_UDID" --search Phonon
export PHONON_PID='replace-with-reader-pid'
./docs/profile-ipad.sh "$IPAD_UDID" "$PHONON_PID" 'Time Profiler' 90s
./docs/profile-ipad.sh "$IPAD_UDID" "$PHONON_PID" 'Allocations' 90s
./docs/profile-ipad.sh "$IPAD_UDID" "$PHONON_PID" 'Animation Hitches' 60s
```

Run one recording at a time. Wait for recording to begin before pressing Play. Repeat the same interaction sequence each time. Refresh the PID after each relaunch. The helper checks for a physical iPad, attaches to the selected PID and saves a trace, XML table of contents and run metadata under `~/Phonon-Traces`. Open the trace in Instruments. Keep traces private. The helper records the Git HEAD of the checkout, so separately record the installed binary’s revision if different.

| Question | Capture and inspect |
| --- | --- |
| Does synthesis block interaction? | In Time Profiler, select the main thread during voice loading, tokenization, synthesis and cancellation. Scroll, change chapters and resize while recording Animation Hitches. Look for work correlated with long frames. |
| How much memory stays resident? | Record the process footprint at idle, after loading, at peak and 60 seconds after unloading. Use the Xcode memory gauge or VM Tracker for footprint. Inspect Allocations generations after ten alternating voice switches to locate retained buffers. Total allocated bytes measure a different quantity. |
| Where does inference run? | For a Core ML path, use the Core ML template and inspect per-operation compute placement when exposed. For Metal, correlate Metal System Trace command buffers with synthesis intervals and compare against a UI-only run. For CPU kernels, inspect sampled stacks and thread utilization. Report unconfirmed placement as unknown. |
| Is playback uninterrupted? | Use Audio System Trace when supported. Check buffer starvation, audio gaps, cancelled jobs reaching the output, highlight drift, screen lock and Bluetooth route changes. Repeat with the same speaker route for latency comparisons. |
| Does performance hold up? | Run 30 minutes per profile. Record per-minute timing, memory, underruns and [thermal state](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.property). Compare minutes 1–5 with 26–30. Check that mitigation backs off at serious pressure and recovers after cooling. Stop at critical pressure. For iPadOS 26 or later, see [Power Profiler](https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler) for an unplugged run. |

For additional traces pass a supported template name to the same helper, for example `'Core ML'`, `'Audio System Trace'` or `'Metal System Trace'`. Template availability depends on the OS and hardware. Use Instruments directly for custom signposts, launch captures or templates requiring system-wide scope. A trace attached to an already running process misses app startup.

## Timing protocol and decision

- Collect ten process-cold trials by terminating and reopening between trials. Record model load and prewarm separately because a newly opened book can initiate work before Play. A process restart may leave the filesystem cache warm.
- Collect at least 50 warm sentence starts per profile. Measure Play to first non-silent PCM and Play to the first rendered audio buffer separately using a monotonic clock. Tie events to a request ID. Buffer submission alone cannot establish audible speaker latency. Report unavailable measurements explicitly.
- Compute synthesis real-time factor as active inference wall time divided by generated audio duration, excluding deliberate playback pacing. For a throughput run use unpaced local export if it runs the same model. Report cold samples individually, warm median and nearest-rank p95, plus outliers and failed trials.
- Repeat the most demanding case with a scanned PDF open, OCR and speech overlapping, and a narrow window. Compare scrolling to a silent reading control. Alternate baseline and candidate run order. Repeat anomalous measurements without heavy tracing.
- Require correct offline model selection, no stale audio, no lost position, no unexpected uploads, no crashes or playback underruns, and no continuing memory growth across repeated switches. Flag sustained real-time factor at or above 1, thermal escalation, or worse tail latency and scroll hitches for investigation. Only claim an improvement if comparable device runs support it.

Copy one row per model, voice and build. Enter `unmeasured` where instrumentation is absent.

| Device / OS / build | Model / backend / voice | Cold load ms | Warm first PCM p50 / p95 ms | First render p95 ms | RTF start / end | Peak / settled MiB | Hitches / underruns | Highest thermal state | Trace / verdict |
|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | |
