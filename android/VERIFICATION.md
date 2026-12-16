# Android verification

## Android 1.0.0 Debug 2

[Debug 2](https://github.com/raminsharifi/reader/releases/tag/android-v1.0.0-debug.2) uses version code 2. The new host checks compare the rendered highlight on repeated sentences, follow a long paragraph in both directions and exercise the minimized playback panel. The screenshot fixtures use the app’s sentence splitter and include a compact panel during playback.

The four device UI tests passed together on a fresh Android 12 (API 31) ARM64 emulator. The reader test uses silent WAVs from a loopback server. It lets the first sentence finish, checks the second highlight and exercises panel changes, activity recreation and rotation during playback. The Settings keyboard test timed out on an earlier run. These checks do not measure on-device speech synthesis.

## Android 1.0.0 Debug 1

The [published prerelease](https://github.com/raminsharifi/reader/releases/tag/android-v1.0.0-debug.1) was built from [`8d21fa3`](https://github.com/raminsharifi/reader/commit/8d21fa32a26dc0f406c06ecb02a07ec0a5939965). The final run passed lint, 50 host tests, 33 screenshot comparisons and 4 device UI tests on a Samsung SM-S948W with Android 17. The two keyboard tests failed on an earlier run and passed when the full suite was repeated. The performance measurements below predate the progress fix.

To verify the published APK, download the APK and its `.sha256` file into the same directory. Run this command from that directory on macOS.

```sh
shasum -a 256 -c Phonon-Reader-1.0.0-debug-arm64-v8a.apk.sha256
```

## Build environment

Use JDK 17 and the Android SDK, including platform 36, NDK 27.1.12297006 and CMake 3.22.1. Run commands from `android/`. The following environment setup assumes macOS.

## Host and screenshot checks

```sh
export JAVA_HOME=$(/usr/libexec/java_home -v 17)
./gradlew --no-daemon --max-workers=3 --continue \
  :app:testDebugUnitTest :app:validateDebugScreenshotTest :app:lintDebug \
  :app:assembleDebug :app:assembleDebugAndroidTest \
  :app:assembleBenchmark :macrobenchmark:assembleBenchmark
```

For an intentional visual update, run `./gradlew :app:updateDebugScreenshotTest` first. Review the reference PNGs in `app/src/screenshotTestDebug/reference/` and the generated previews and diffs under `app/build/reports/screenshotTest/`.

## Device UI tests

Run the following on an unlocked ARM64 phone running Android 10 or later.

```sh
./gradlew :app:connectedDebugAndroidTest -PisolatedDeviceTests=true \
  -Pandroid.testInstrumentationRunnerArguments.class=com.phonon.reader.ui.AdaptiveDeviceTest
```

The runner targets `com.phonon.reader.uitest` so the installed reader and its library remain intact. The Compose test dependency pins Espresso 3.7.0 for input injection on Android 17. [AndroidX Test issue 2507](https://github.com/android/android-test/issues/2507)

- The two settings tests use the device keyboard and check that the focused field and submission action remain reachable.
- The reader test checks rotation, activity recreation, sentence highlighting, paused playback and the exact saved scroll position. Media3 plays a silent WAV from a test server on the phone's loopback interface.
- The [library progress test](app/src/androidTest/java/com/phonon/reader/ui/AdaptiveDeviceTest.kt) opens a seven-chapter fixture with ten sentences. It checks the dial at 0%, 10%, 40%, 30% after rewinding and 90% at the last sentence. It waits for silent playback to finish before checking 100%, then verifies that reopening preserves completion and seeking back resets progress.

## Offline Macrobenchmark

Use an unlocked physical ARM64 device. The benchmark target is `com.phonon.reader.benchmark`, a profileable build with release settings and local signing. The benchmark instrumentation APK runs separately. Both tests use full ART compilation. The cold-start test records time to initial display of the library. The loaded-reader test runs with the Battery Saver model and its default voice. The fixture runs the production local engine continuously against synthetic text, verifies it produces speech, and discards PCM in memory before audio output.

Provision copies of the two pinned assets in `app/build/benchmark-model-assets/models/gradium_phonon/`. On a development device with a debuggable reader that already has the voice installed, these commands read only those two files. Alternatively, use verified copies of the same pinned assets. [Pinned Gradium model revision](https://huggingface.co/gradium/phonon-31m-en-audiocpp/tree/2431a0781d54814ea1ddb067849a8c6f24f4aaae)

```sh
adb="$HOME/Library/Android/sdk/platform-tools/adb"
models=app/build/benchmark-model-assets/models/gradium_phonon
mkdir -p "$models"
for name in phonon-31m-en-q8_0.gguf default-voice.safetensors; do
  "$adb" exec-out run-as com.phonon.reader cat "files/models/gradium_phonon/$name" > "$models/$name" || exit 1
done
(
  cd "$models" || exit 1
  shasum -a 256 -c <<'HASHES'
0545ad0c500015477b4fbef004810d8d1ba6aca5ccc7cbcde1dc9c7ba9556b05  phonon-31m-en-q8_0.gguf
f739e8c4c76ee7f92e7c94a82002748c8cd22e99582ac49f7b9b94cd63786e18  default-voice.safetensors
HASHES
)
```

```sh
./gradlew :macrobenchmark:connectedBenchmarkAndroidTest
```

The [PR workflow](../.github/workflows/visual-regression.yml) runs the host checks and builds the device and benchmark APKs. It needs no private library, phone or model weights. To run the two connected commands in CI, use a dedicated runner with a trusted checkout, an unlocked ARM64 phone and the pinned assets. Provision the model assets after any `clean`. Archive the XML reports under each module's `build/outputs/androidTest-results/` and the benchmark JSON, CSV, and Perfetto traces under `macrobenchmark/build/outputs/connected_android_test_additional_output/`.

The loaded-reader benchmark taps Next and Previous alternately, changes the highlighted sentence, and times touch-down to Android's frame-commit callback for that changed text. The endpoint is submission to the swap chain. It excludes display scanout and touch hardware latency. Each of 50 taps must finish under 100 ms. During two continuous text swipes per iteration, the benchmark records Jetpack's `FrameTimingMetric` and independently verifies at least 60 frames per second for each swipe. On API 31 and up, the rate uses the compositor timestamps for new presented reader frames. On API 29 and 30, the rate uses RenderThread frame completions because FrameTimeline is unavailable. The trace contains PCM sample counts at both ends of each swipe and the benchmark requires them to advance. [Android frame commit API](https://developer.android.com/reference/android/view/ViewTreeObserver#registerFrameCommitCallback(java.lang.Runnable)) · [Perfetto FrameTimeline](https://perfetto.dev/docs/data-sources/frametimeline)

## Visual review

All 33 screenshot scenarios were visually reviewed against the original layouts. The compact library stacks actions with large text, the reader provides more space for text in short windows and gets a navigation pane at expanded width, and the settings layouts reflow the long and translated labels. The matrix includes the 320 dp layouts, large fonts, German and Arabic RTL, landscape, and tablet layouts. The regenerated references matched all 33 approved PNGs byte for byte.

## Samsung SM-S948W benchmark results

The December 15, 2026 run used Android 17 (API 37), an ARM64 Samsung SM-S948W over USB, and the pinned Gradium Battery Saver assets. The benchmark completed five cold starts and five loaded-reader iterations in portrait.

At the time of the benchmark, the debug APK and test APK built successfully, lint passed, and all 46 host tests, 33 screenshot tests and three adaptive UI tests passed. Three additional device smoke tests passed on the isolated UI package with the copied Battery Saver model. They covered real synthesis and session reuse, silent Oboe gating, and offline WAV export.

| Measurement | Result |
| --- | --- |
| Cold library time to initial display | 379.26 ms median, 376.41–388.39 ms range |
| Touch-down to highlighted sentence frame submission | 28 ms median, 31 ms p95, 20–32 ms range across 50 taps |
| New reader frames presented during swipes | 117.05 FPS median, 112.68–120.00 FPS range across ten swipes |
| Jetpack CPU frame time | 3.69 ms p50, 7.18 ms p95 |
| Jetpack frame overrun | −4.28 ms p50, 6.81 ms p95 |
| Audio generated during each 1.6 s swipe | 3.60–6.40 seconds of 24 kHz PCM |

The measured device satisfied both gates. The run covers a single device and model and uses the English accessibility labels for the two transport buttons. API 29 coverage comes from the host tests, and the API 29–30 RenderThread rate was not measured on a physical device. The positive p95 overrun captures some missed frame deadlines at the phone's higher refresh rate even though every swipe cleared the 60 FPS gate.
