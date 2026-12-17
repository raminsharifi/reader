# Phonon for iPad

A native SwiftUI reader for iPadOS 18 and later. It imports PDF, EPUB and plain text from Files or through the system’s Open In handoff and copies them into its own library. Reading positions, bookmarks, highlights, notes, ink drawings, and recognized PDF text are stored locally.

## Build and run

Use Xcode 26 or later on Apple Silicon. Install CMake, Ninja and Python 3. XcodeGen is needed only when regenerating the checked-in project after changing its target settings or adding source files.

From this directory, build the native libraries for the destination you want, then open the project and run the **Phonon** scheme. Device builds also require the Xcode Metal toolchain. Run `xcodebuild -downloadComponent MetalToolchain` once if it is missing. The device script builds pinned MLX 0.32.5 and compiles the Metal kernels offline. The simulator build uses the two audio.cpp voices only.

```sh
./Native/build.sh iphonesimulator
./Native/build.sh iphoneos
open Phonon.xcodeproj
```

For physical testing, choose the same Apple Developer team for **Phonon** and **PhononShare**. Both targets use the App Group `group.com.phonon.reader.ipad`. Enable the group in Signing & Capabilities for both App IDs. If using other identifiers, keep the extension ID prefixed by the app ID, and change the group in `Phonon.entitlements`, `App/PhononApp.swift` and `Share/ShareViewController.swift` together. No certificate, team ID or profile is stored in the project.

Select text in another app and use **Share → Save to Phonon**. When Phonon next becomes active, it copies the entries into its private library and removes successfully imported files from the group inbox. Sharing text never starts narration automatically.

The simulator build uses the ARM64 iPad simulator. The native build fetches the same audio.cpp revision as Android and links it statically with the PocketTTS and Gradium model families. The project reads the existing Android server catalog and audio.cpp license notices when it builds.

### Choosing a voice

Open **Voice → Profile → Caramel-2** on a supported physical iPad. **Original** is the first choice. **Download & Use** verifies a shared 2.39 GB package containing both English voices from [Cloudy](https://cloudy.so), pinned to [this model revision](https://huggingface.co/naklecha/caramel-2/tree/c9d3330b16626cbbf49339387c67386326aed792). Phonon starts on Original on supported iPads. Download the model once in Voice settings to start narration. Existing saved profiles are respected.

While Caramel-2 is active, tap **8-bit** or **4-bit** to reduce memory use, or **Original** to restore BF16. Each change stops the current voice and saves the new setting. Press Play to continue at the same sentence. The smaller settings quantize the larger weight matrices on load and share the original files. The setting never changes automatically. Keep Phonon in the foreground for Caramel-2. Backgrounding stops GPU playback at the current sentence and cancels any ongoing Caramel-2 export. See [physical iPad results](PERFORMANCE.md#caramel-2-on-the-m4-ipad-pro).

Open **Voice** to download **Local Battery Saver** or **Local Studio** for offline narration. Local Studio offers Alba and Anna. Apple Voice is available immediately and is the initial selection on devices without Caramel-2 support. **Homelab Server** accepts an explicit server address and uses the audio.cpp or Phonon FastAPI speech endpoints. Fallback is opt-in for the configured URL. The app clears consent if the server address changes.

The Reading Assistant uses Apple's on-device Foundation Models framework for passage summaries, explanations and questions. It is available when the system language model is ready on iPadOS 26 or later. [Apple Foundation Models availability](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/isavailable)

## Controls

- **⌘O** imports a document, **⌘N** opens Quick Read, and **⌘,** opens Appearance.
- **⌘F** searches the open book. **⌘←/→** moves by sentence, **⇧⌘←/→** moves by section, **⌘D** toggles a bookmark, and **Space** plays or pauses narration.
- Switch a PDF or EPUB among **Text**, **Split** and **Page**. On wide windows, navigation can stay open alongside the reader. On narrow windows it opens in a sheet.
- Use **Mark Up Page** from the reader menu to draw on a PDF with Apple Pencil or, if enabled, a finger. The drawing is stored in the library and displayed on the page.
- **Export Section Audio** writes a WAV at the selected speed and opens the system share sheet. Use **Save to Files** to keep it. **Share Annotations** shares the text of notes, highlights and bookmarks.

## Android parity

| Area | iPad implementation | Differences and open gaps |
| --- | --- | --- |
| Intake and library | Files and document handoff, pasted or typed Quick Read, cached originals, covers, sorting, search, removal, resume, library progress | The responsive library combines an animated entrance, a scrollable perspective shelf, generated jackets, a progress dial and a grid. |
| PDF | PDFKit page display and text extraction, zoom, text/page/split modes, outline, on-device Vision OCR, saved OCR text | PDFKit highlights repeated sentences by source range on text pages. Scans use a recognition overlay and reflow highlights. Locked PDFs require a decrypted copy. |
| EPUB | EPUB2 NCX and EPUB3 nav, package metadata, spine, nested fragment links, covers, XHTML/HTML extraction, WebKit original pages with CSS and local images | Reflow preserves headings, lists, quotations, code, captions and image alt text. Original typography, inline images and internal link presentation are available in Page/Split. DRM, media overlays, and fixed-layout pagination are unsupported. |
| Navigation and state | TOC, case-sensitive full-book search, page and chapter buttons, reflow swipe, sentence queue and scrubber, previous/next and persisted progress | Manual scrolling saves the offset separately from narration. A changed line layout restores the nearest saved text run. PDF navigation uses a directional page transition. |
| Annotations | Sentence bookmarks and highlights, editable notes, page-level PencilKit ink, saved data and text sharing | PDFs keep their original bytes. Ink is library-local and excluded from plain-text annotation export. |
| Appearance | Warm Editorial background, surfaces, highlights and actions, with the other named themes, text size, line spacing, serif choice, screen-awake and compact transport settings | The animated palette grid uses SwiftUI and respects Reduce Motion. Android-specific shaders are reinterpreted with native effects. |
| Local models | Caramel-2 with selectable MLX Metal precision, pinned, hash-checked Gradium Phonon and PocketTTS assets, on-device audio.cpp CPU inference, cached speaker session, bounded streaming to AVAudioEngine, Apple Voice option | Short M4 playback checks passed. Sustained background playback still needs device verification. |
| Server models | Health and catalog, FastAPI and audio.cpp configuration, voice fetching, managed install/re-registration, hardware fit scores, release estimates, scoped fallback | The setup guide shows a VPN interface hint. The server connection check is separate. Fit scores are estimates for the server, and approximate family release dates are labeled. |
| Media and export | Highlight follows playback, media session metadata, lock-screen transport registration, rate change, interruption handling, chapter/page WAV export | The simulator smoke checks playback completion. Hardware media controls, Bluetooth, background playback, and physical Apple Pencil interactions still need device checks. |
| Reading Assistant | On-device summarize, explain, and question answering with Apple Foundation Models | The audited Android reader uses model-powered OCR and speech. General passage Q&A is an iPad addition. A local question about a synthetic passage passed on the M4 iPad Pro. |

## Verification

```sh
swift test --package-path Core --scratch-path .build/core
xcodebuild -project Phonon.xcodeproj -scheme Phonon \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/xcode build-for-testing
xcodebuild -project Phonon.xcodeproj -scheme Phonon \
  -destination 'generic/platform=iOS' -derivedDataPath .build/xcode-device CODE_SIGNING_ALLOWED=NO build
```

[ReaderCore tests](Core/Tests/ReaderCoreTests) cover EPUB and archive handling, navigation and progress, persistence, fallback scope, WAV IO, and both speech APIs. [ReaderUITests](UITests/ReaderUITests.swift) covers the Quick Read, sentence navigation, bookmark and find flow. To run it with matching Xcode and CoreSimulator versions, select an iPad simulator in Xcode and use **Product → Test**.

The [simulator smoke script](Tests/simulator-smoke.sh) runs against the normal Debug app on an already booted simulator. It verifies the Gradium and PocketTTS asset hashes before copying them into a smoke-only app folder. Pass either a prepared asset directory or one populated with the files below. The app downloads model bundles on demand. The smoke script uses provisioned copies.

```text
Models/
  gradium_phonon/phonon-31m-en-q8_0.gguf
  gradium_phonon/default-voice.safetensors
  pocket_tts/pocket-tts-english-q8_0.gguf
  pocket_tts/embeddings/alba.safetensors
  pocket_tts/embeddings/anna.safetensors  (optional voice-switch coverage)
```

```sh
./Tests/simulator-smoke.sh '<simulator UDID>' '/absolute/path/to/Models'
```

[Gradium pinned assets](https://huggingface.co/gradium/phonon-31m-en-audiocpp/tree/2431a0781d54814ea1ddb067849a8c6f24f4aaae) · [PocketTTS pinned assets](https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/d10b30545a7488e023baf7e34833c26a431734d7/PocketTTS-GGUF/english)

### Recorded results

Xcode 27.3 built the ARM64 simulator app and XCUITest bundle and signed the Release device app and Share extension with their common App Group. On a physical 13-inch iPad Pro (M4) running iPadOS 27.3, ten runs passed PDF and EPUB import, OCR, persistence, both local speech profiles, Anna voice switching and WAV export. A separate run confirmed local Foundation Models generation. See [physical measurements](PERFORMANCE.md#physical-ipad-pro-results-17-december-2026). All twelve host tests passed. The 13-inch simulator also passed the Caramel-2 quality picker test. The Debug app launched on an iPad Pro 11-inch (M5) running the iPadOS 26.5 simulator. Direct CoreSimulator integration checks passed EPUB anchors, PDF text and Vision OCR, saved progress and bookmarks, streaming playback with both real audio.cpp profiles, pitch-preserving WAV export, and Homelab playback through a loopback fixture. XCUITest passed Quick Read, sentence navigation, bookmarking, and full-book find on the 11-inch and 13-inch iPad Pro simulators. The 13-inch test also verified player minimization and rotation.

### Profiling

See the [inference results](PERFORMANCE.md) and [iPad Pro profiling runbook](../docs/ipad-pro-profiling.md#run-the-optimized-device-smoke-test) for signed Release builds, [device smoke tests](Tests/device-smoke.sh) and Instruments captures.

Use the **Phonon** scheme and a pinned neural profile on a physical iPad. [ReaderModel](App/ReaderModel.swift) owns document position and the lifecycle of user actions. [Narration](App/Narration.swift) coordinates playback and prefetch. [LocalInference](App/VoiceAssets.swift) owns the cached native session and PCM collection. The [C++ bridge](Native/Bridge/PhononAudio.cpp) exposes the actual audio.cpp stream events. Measure cold launch, the latency from Play to first audible output, sentence-to-sentence continuity while scrolling, memory use during PDF/EPUB import, and battery/thermal behavior independently. The simulator integration smoke does not establish device performance.
