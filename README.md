# Phonon Reader

Read EPUBs and PDFs with sentence highlighting, bookmarks, OCR and offline narration. Phonon runs on [Android](android/), [macOS](macos/) and [Linux](gpui/). The [native iPadOS app](ipad/) is available as a source build.

**[Download Phonon Reader for macOS, Android, or Linux](https://github.com/raminsharifi/reader/releases/tag/v1.0.0-preview.3)** · [Android setup](#android-app) · [Linux setup](#linux-app)

The Android APK in Preview 3 is debug-signed for ARM64 devices running Android 10 or later. Download a voice once before using offline narration.

## Features

- **All-in-One Rust Backend for Linux and macOS**:
  - Compiles EPUB 2/3 & PDF parsing, speech text cleaning & sentence chunking, CoreGraphics/Poppler visual PDF rendering, offline macOS Vision / Linux Tesseract OCR, Hann-windowed WSOLA pitch-preserving time-stretching, atomic chapter WAV export, `rodio` native audio playback, and dual JSON + bundled SQLite WAL library persistence directly into the app itself.
  - **Linux All-in-One GPUI App ([gpui/](gpui/), [build-linux.sh](build-linux.sh))**: Single self-contained Rust + **GPUI v0.3.0** Wayland/X11 binary (`phonon-reader`) and portable AppDir / `.tar.gz` / `.AppImage` bundle.
  - **macOS Merged Backend & VS Code Server-Style Remote CUDA SSH Offload**: Both [macos/build/phonon-reader.app](macos/) (bundling `Contents/MacOS/phonon-engine-worker`) and the macOS GPUI binary ask on first launch whether you have access to a **CUDA** machine. Give **either** an SSH host (`user@gpu-box`, `ssh://user@host:2222`, `~/.ssh/config` alias) **or** a direct HTTP/HTTPS URL: Phonon automatically SSHes into the CUDA machine, bootstraps an ephemeral loopback CUDA speech server, tunnels it securely over SSH, and **automatically cleans up all remote processes and temporary directories on disconnect or app quit**. If you have no CUDA machine, select **Use Mac Hardware** to run 100% locally on your Mac's own hardware.
- **Art-Directed Creative Color Palettes, Palette Studio & Living Graphics Across All Platforms**:
  - **Warm Editorial** is the default theme on Android, macOS, Linux, iPadOS, and the browser extension. The reader apps retain saved theme selections.
  - **8 Signature Desktop Palettes** (*Obsidian Emerald*, *Bioluminescent Abyss*, *Solaris Sunset*, *Cyber-Sakura Dusk*, *Kyoto Moss & Gold*, *Nordic Glacier*, *Illuminated Vellum*, and *Warm Editorial*, plus *Abyssal OLED Neon* on Android — 9 mobile palettes total) with WCAG AA/AAA verified contrast, faceted gem swatches, and an interactive **Palette Studio Gallery**.
  - **Procedural Hardcover Art & 60fps Live Vector Animations**: Deterministic **5-motif collector's generative hardcover jackets** (*Celestial Astrolabe*, *Bauhaus Chromatic Arches*, *Botanical Wave Contours*, *Prismatic Crystal Lattice*, *Horizon Soundscape*), drifting ambient aurora & constellation backdrops, animated Welcome Studio open-book acoustic sculptures, live **dual-ribbon Bezier harmonic oscilloscope** in the transport bar, illuminated chapter drop-caps & editorial crests, holographic OCR scan prisms, liquid-wave WAV export orbs, and animated Mac/Phone ⇄ CUDA GPU packet-pulse topology diagrams (with full **Reduce Motion** accessibility support).
- **Native SwiftUI macOS 14+ desktop app** with a **10-second animated book-to-waveform startup intro**, adjustable typography, `AVAudioEngine` pitch-preserving playback, Finder / CLI / drag-and-drop file opening, and keyboard shortcuts.
- **Click to read.** Click any sentence in the text view to start narration there, or right-click and choose **Read from Here**. To narrate a selection, drag over the text and choose **Read Selected Text**.
- **EPUB 2 & EPUB 3 Support**:
  - Extracts book metadata (title, author, publisher, cover art) and hierarchical **Table of Contents** in spine reading order.
  - Clean chapter formatting (headings, paragraphs, blockquotes, lists, figure captions) with **live sentence-by-sentence highlighting** and auto-scrolling as Phonon speaks.
- **PDF Reading, Visual Page Preview & Scanned-Page OCR**:
  - Extracts PDF outlines and bookmarks, joins words split across line breaks, and reflows paragraphs for narration. It skips page numbers and repeated headers or footers, including alternating running heads.
  - Switch between **Split View** (Reflowed Text + Visual PDF Page), **Text View**, and **PDF Page View** rendered at high DPI via `pypdfium2` with zoom controls.
  - Automatically flags scanned / image-only PDF pages and runs **100% offline macOS Vision OCR** (with Tesseract fallback) in one click so scanned pages can be read aloud.
- **100% Offline Mac TTS (`gradium/phonon-31m-en`)**:
  - Synthesizes 24 kHz 16-bit mono speech in a local `ptts` worker (`q8` weights, ~64.5 MB).
  - Background worker synthesis with **lookahead sentence prefetching** for seamless transitions across sentences and chapters/pages.
  - Easton narration, custom voices registered with your local model, pitch-preserving speed control (`0.50x`–`2.00x`), volume control, and WAV export by chapter or page.
- **Library, Bookmarks & Full-Text Search**:
  - Automatically remembers recent EPUB/PDF files and resumes at your last chapter/page and sentence (`~/.document_reader/library.json`).
  - Bookmark passages (`Cmd+D`) and search across the entire book or PDF to jump straight to any matching sentence.

## Project Structure

- [run_gui.sh](run_gui.sh) — Builds and launches the standalone native desktop reader (`macos/build/phonon-reader.app` with bundled `phonon-engine-worker` on macOS; all-in-one Rust + GPUI `phonon-reader` on Linux)
- [build-linux.sh](build-linux.sh) — Builds the self-contained single-binary Linux GPUI app and portable AppDir / `.tar.gz` / `.AppImage` bundle
- [setup.sh](setup.sh) — Builds the native macOS app, installs optional Python dev dependencies, and caches the Phonon model
- [iPad Pro profiling](docs/ipad-pro-profiling.md) — Simulator smoke tests, physical-device Instruments captures and sustained offline narration checks
- [build-android.sh](build-android.sh) — Builds, tests, and installs the 3D spatial Android app
- [gpui/](gpui/) — Rust Cargo workspace (`phonon-engine`, `phonon-cuda-ssh`, `phonon-gpui`) powering the all-in-one Linux/macOS GPUI v0.3.0 app and embedded macOS worker
- [macos/](macos/) — Native SwiftUI macOS 14+ reader app (`ReaderCore`, `ReaderWorker`, `ReaderAudio`, `ReaderState`, `ReaderText`, `ReaderShellUI`, and `PhononReader`), packaged into `macos/build/phonon-reader.app`
- [desktop/](desktop/) — Legacy C++ / Qt 6 desktop reader sources retained alongside `gpui/` and `macos/` (`./run_gui.sh --legacy-qt`)
- [android/](android/) — Native Kotlin and Jetpack Compose app for Android 10+ with adaptive layouts, offline audio.cpp voices and optional Tailscale homelab narration
- [backend/desktop_reader/](backend/desktop_reader/) — Python worker for headless document parsing, OCR, speech synthesis, WAV export and library persistence. On Apple Silicon, the macOS app uses this worker for the default Caramel-2 model when the local Python environment is installed. Other installations can use the bundled Rust worker.
- [backend/app/](backend/app/) — Shared Phonon TTS, sentence chunking, and local OCR

## Quickstart (macOS)

### 1. Set up while online

Install Apple's Xcode Command Line Tools for Swift 6, Rust with Cargo for the bundled worker, and `uv` for the Python backend.

```bash
xcode-select --install
brew install rust uv
./setup.sh
```

Setup builds the native macOS 14+ SwiftUI app (`macos/build/phonon-reader.app`), syncs the locked Python backend, and caches the model for offline use. If you already have the model in a custom location, set `PHONON_MODEL_DIR` in `backend/.env` to its absolute path.

### 2. Launch the reader

```bash
./run_gui.sh
```

Or open an `.epub` or `.pdf` directly from the command line or Finder:

```bash
./run_gui.sh /path/to/book.epub
./run_gui.sh /path/to/paper.pdf
open -a macos/build/phonon-reader.app /path/to/book.epub
```

The native app bundle is built at `macos/build/phonon-reader.app`. You can also launch it via the existing command from a source checkout:

```bash
cd backend
uv run document-reader /path/to/book.epub
```

## Hugging Face speech models

Open **Model…** in the desktop reader and paste a Hugging Face model ID such as `gradium/phonon-31m-en` or `facebook/mms-tts-eng`. Leave **Backend URL** blank to run locally. The first use can download the model and, for Transformers models, the optional speech runtime. The reader tests the model before switching and remembers the selection for offline use. Clear both fields to restore the default local model.

The picker supports Phonon checkpoints and standard Transformers text-to-speech checkpoints with safetensors that can synthesize using their default settings. Model repositories that require custom code or additional inputs such as a speaker recording may fail the test. If a repository is gated, accept its terms on Hugging Face and authenticate on the machine that runs the model.

## Caramel 2 on Apple Silicon

[Caramel 2](https://huggingface.co/naklecha/caramel-2) by [Cloudy](https://cloudy.so) runs locally on Apple Silicon using MLX and Metal. The first setup needs about 2.4 GB of model downloads. The reader uses a pinned snapshot and includes the [adapted inference code and license](backend/app/caramel2/). Subsequent narration works offline.

1. Run `./setup.sh` to install the local MLX runtime and model, then launch `./run_gui.sh`.
2. Choose **Use Mac Hardware**. On Apple Silicon with the local runtime installed, Caramel 2 is the default for readers without a saved speech configuration. If the model was skipped or removed, choose **Caramel 2 · English (MLX)** under **Local Mac Models** to install it.
3. Choose `caramel-2-female` (the default) or `caramel-2-male`.

Caramel-2 uses the local Python worker. To start the bundled Rust worker for native CUDA SSH, choose another voice model before relaunching with `PHONON_DEFAULT_SPEECH_MODEL= ./run_gui.sh`.

For the browser extension, run `./start.sh` and refresh the local Phonon model list after installation. To install without opening the desktop app, run `(cd backend && uv run --locked --inexact python -m app.speech_models naklecha/caramel-2)`.

For Android, run `./start-speech-server.sh --caramel` on the Mac. This verifies Caramel 2 and serves it on `127.0.0.1:8766`. Share that port privately with trusted devices using Tailscale Serve, then select **Homelab Server** in Android, enter the Mac's private HTTPS URL and refresh the list. The phone sends narration text to the Mac, which must remain reachable. The Android offline profiles and the Linux audio.cpp server use separate runtimes.

## Run the native speech server over Tailscale

The speech server runs [audio.cpp v0.9.8](https://github.com/0xShug0/audio.cpp/releases/tag/v0.9.8) and uses its native inference engine. The desktop sends the selected text to the server for playback or WAV export. Documents, previews, OCR, and bookmarks stay on the Mac.

1. On the Linux server, extract the audio.cpp CUDA binary release with native model management to `~/.cache/reader/audio.cpp/v0.9.8/runtime` or set `AUDIOCPP_HOME` to its absolute path. For the Linux x64 CUDA 12.8 archive, extract the matching CUDA runtime archive into the release directory's `cuda-runtime/` subdirectory and make `libnccl.so.2` available there or through the system library search path. The release directory should contain `audiocpp_server` and `model_specs/`. [audio.cpp build and releases](https://github.com/0xShug0/audio.cpp/tree/v0.9.8#prebuilt-binaries)
2. Start the server. The launcher defaults to CUDA and listens on loopback port 8765. It can start with an empty model cache and downloads packages on demand into `~/.cache/reader/audio.cpp/models`. Set `AUDIOCPP_MODELS_ROOT` to use a different directory.

   ```bash
   ./start-speech-server.sh
   ```

3. On the server, connect to your tailnet and share the loopback port using Tailscale Serve. Copy the HTTPS URL that the command prints. Restrict access to trusted devices with your tailnet's access rules because the server exposes its native model-management API. [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve)

   ```bash
   tailscale serve --bg http://127.0.0.1:8765
   ```

4. On your Mac, launch `./run_gui.sh`, click **Model…**, paste that URL into **Backend URL**, and click **List server models**. Clicking a package starts its download on the server, shows progress, and switches narration once the model passes a speech check. Cached packages can load immediately. Leave the field empty and press **OK** to use the first registered TTS model or Phonon on an empty server. [audio.cpp model manager](https://github.com/0xShug0/audio.cpp/blob/v0.9.8/docs/model_manager.md)

### Model catalog

The audio.cpp release includes 165 model families across text-to-speech, recognition, voice conversion, music generation, and other audio tasks. To list the families and tasks in your installed release, run the following on the server with `jq` installed. [Full supported-model table](https://github.com/0xShug0/audio.cpp/tree/v0.9.8#supported-models) · [Official GGUF packages](https://huggingface.co/audio-cpp/audio.cpp-gguf#files)

```bash
./start-speech-server.sh --list-models
```

The desktop picker combines configured offline TTS models with downloadable offline TTS packages from the v0.9.8 catalog. For a custom model or one that requires a reference voice or speaker selection, register it in a server config with the appropriate default voice preset. [audio.cpp server config](https://github.com/0xShug0/audio.cpp/blob/v0.9.8/app/server/README.md#config)

```bash
AUDIOCPP_CONFIG=/path/to/server.json ./start-speech-server.sh
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `Cmd+O` | Open EPUB or PDF file |
| `Space` | Play / Pause narration |
| `Escape` | Stop playback |
| `Cmd+[` / `Cmd+]` | Previous / Next sentence |
| `Alt+Left` / `Alt+Right` | Previous / Next chapter or page |
| `Cmd+D` | Bookmark current passage |
| `Cmd+Shift+O` | Run offline Vision OCR on current PDF page / EPUB figures |
| `Cmd+E` | Export current chapter or page audio as `.wav` |
| `Cmd++` / `Cmd+-` | Increase / Decrease reader font size |

<a id="android-app-galaxy-s26-ultra"></a>

## iPad app

The [native SwiftUI app](ipad/README.md) targets iPadOS 18 or later. It includes a split reader, PDFKit and EPUB page views, on-device OCR, Apple Pencil markup, keyboard shortcuts, offline neural speech including [Caramel-2 on Metal](ipad/README.md#choosing-a-voice) with Original, 8-bit and 4-bit options, and Homelab narration. Warm Editorial is the default. The app and its Share extension need the same App Group for physical-device builds.

On an Apple Silicon Mac with Xcode 26 or later, CMake, Ninja and Python 3, run the following for the simulator.

```sh
cd ipad
./Native/build.sh iphonesimulator
open Phonon.xcodeproj
```

For a physical iPad use `./Native/build.sh iphoneos`. See [build and signing instructions](ipad/README.md), [inference measurements](ipad/PERFORMANCE.md) and the [device profiling runbook](docs/ipad-pro-profiling.md).

## Linux app

Download the **Linux x86-64** archive from [Preview 3](https://github.com/raminsharifi/reader/releases/tag/v1.0.0-preview.3). The archive targets Ubuntu 24.04 or newer and current Arch Linux, including Omarchy. Install the runtime libraries for your system and keep a working Vulkan driver for your GPU.

```sh
# Ubuntu 24.04+
sudo apt install libasound2t64 libfontconfig1 libwayland-client0 libxkbcommon0 \
  libxkbcommon-x11-0 libxcb1 libxcb-render0 libxcb-shape0 libxcb-xfixes0 \
  libvulkan1 libx11-xcb1 libssl3t64 poppler-utils tesseract-ocr

# Omarchy / Arch Linux
sudo pacman -S --needed alsa-lib fontconfig wayland libxkbcommon libxkbcommon-x11 \
  libxcb vulkan-icd-loader libx11 openssl poppler tesseract tesseract-data-eng
```

Extract the archive and start the app from its extracted folder.

```sh
./PhononReader.AppDir/AppRun
```

Poppler improves PDF page previews, and Tesseract provides OCR. Model weights and the optional audio.cpp server are separate downloads. The archive includes the native reader and document engine.

## Android app

The [Kotlin and Jetpack Compose app](android/) targets Android 16 (API 36) and requires Android 10 (API 29) or later. The APK includes only `arm64-v8a` libraries. Local speech also requires FP16, dot product and i8mm CPU instructions. The [device tests](android/VERIFICATION.md) ran on a Galaxy S26 Ultra with Android 17. EPUB/PDF parsing, rendering, OCR, bookmarks and the library stay on the phone.

### Install the prerelease

1. Open [Phonon Reader Preview 3](https://github.com/raminsharifi/reader/releases/tag/v1.0.0-preview.3) and download the ARM64 APK under **Assets**. The release includes `SHA256SUMS.txt` for checking downloads.
2. Open the APK on your phone to install it. Android can update an existing installation in place only if the signing keys match. Uninstalling the app deletes its local library, positions and downloaded voices.
3. Open **Voice settings**, choose a local profile and tap **Download & use** while connected. You can then read and narrate offline.

### Playback controls and highlighting

Tap the down arrow beside the waveform to minimize the playback panel. Tap the up arrow to expand it. Phonon remembers your choice. In short windows or at large text sizes the compact controls appear automatically. Use **More** for additional actions.

The highlight follows the spoken sentence within each paragraph, scrolling when the next sentence would be outside the reading area.

### Reading progress

The library dial and book progress bars follow the selected or narrated sentence. Scrolling to preview another passage keeps your place. EPUBs and pasted text count sentences across the document. PDFs give each page equal weight and track sentences within the page, so OCR on another page does not shift your position.

A new book starts at 0%. Finishing narration of the final sentence brings it to 100%. For books saved by older versions, the library estimates progress from the start of the saved chapter or page until you reopen the book.

### Choose a voice

Open **Voice settings** from the library or **Voice** in the reader. The default profile is **Homelab Server**. The app verifies downloaded files against pinned SHA-256 hashes before installation. Both local models speak English.

| Profile | Voice package | On-device CPU |
| --- | --- | --- |
| Local Studio | [PocketTTS 100M Q8_0](https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/d10b30545a7488e023baf7e34833c26a431734d7/PocketTTS-GGUF/english) with Alba or Anna, about 134 or 136 MB. Both share the weights. | 4 threads |
| Local Battery Saver | [Gradium Phonon 31M Q8_0](https://huggingface.co/gradium/phonon-31m-en-audiocpp/tree/2431a0781d54814ea1ddb067849a8c6f24f4aaae) with its default voice, about 85 MB | 3 threads |
| Homelab Server | Configured Tailscale server with its own model and voice | Remote synthesis |

Local narration and WAV export work in airplane mode after installation. For offline export, choose a local folder in the Android file picker. **Server fallback is off by default**. Enabling it allows sending text to the displayed URL when local synthesis fails before output begins. Changing the server address clears consent. Once playback falls back, automatic sentence advances use the server until you stop or manually navigate. An interrupted sentence or partially generated chapter is never retried on the network.

The app stores packages under `context.filesDir/models/`. PocketTTS uses `pocket_tts/pocket-tts-english-q8_0.gguf` and `pocket_tts/embeddings/{alba,anna}.safetensors`. Gradium uses `gradium_phonon/phonon-31m-en-q8_0.gguf` and `gradium_phonon/default-voice.safetensors`. Opening a book or changing its voice prepares a single cached speaker state with `optimized_v1`. Oboe plays mono 24 kHz PCM through a bounded ring. A separate export session writes a temporary WAV before copying it to your destination, so reserve space for both copies.

### Build & Install

```bash
# Run unit tests and build the debug APK
./build-android.sh debug

# Connect your S26 Ultra via USB debugging (or Wireless Debugging) and install + launch
./build-android.sh install
```

The built APK is written to `android/app/build/outputs/apk/debug/app-debug.apk`. Use SDK 36, NDK 27.1.12297006, CMake 3.22.1 and JDK 17 or 21. Gradle fetches Oboe 1.11.2 via Prefab. The [native bridge](android/app/src/main/cpp/) links a 16 KB aligned Android build of [audio.cpp](https://github.com/0xShug0/audio.cpp/tree/1148eff2c677c14e81aa8d9e9130ea4cab85c8a1) targeting Armv8.6-A with FP16, dot product and i8mm. The upstream revision restricts ARM64 `optimized_v1` to Apple platforms. The [Android patch](android/native/android-arm64.patch) enables the same restricted set of ARM64 tensor copy and concatenation operations on Android. The JNI bridge also supports the default local CPU implementation if a stock library rejects `optimized_v1`. Both paths use CPU inference.

To reproduce the bundled library, run `android/native/build-audiocpp.sh /path/to/audio.cpp` from the repository root with CMake, Ninja and the NDK installed. The script builds the PocketTTS family, which also provides Gradium Phonon, and replaces the matching header and binary together.

### Verify adaptive layouts

Phonon uses the available window dimensions, including in split screen. The Library starts using adaptive 300 dp grid cells at 600 dp. The Reader adds a collapsible chapters and bookmarks panel at 840 dp. In short windows or at large text sizes, the transport switches to a single row with secondary actions under **More reader controls**.

Run the [pull request checks](.github/workflows/visual-regression.yml) with JDK 17 from the repository root.

```sh
cd android
./gradlew --max-workers=3 --continue :app:testDebugUnitTest :app:lintDebug \
  :app:validateDebugScreenshotTest :app:assembleDebug :app:assembleDebugAndroidTest \
  :app:assembleBenchmark :macrobenchmark:assembleBenchmark
```

The [preview matrix](android/app/src/screenshotTest/kotlin/com/phonon/reader/visual/PhononAdaptivePreviews.kt) renders the Library, Reader and narration settings at representative widths from 320 to 840 dp, including 800 × 360 landscape, 200% text, Arabic RTL and expanded German labels. The language samples are test fixtures. The host tests use Robolectric for interaction checks. CI builds the device test APK separately.

Inspect `android/app/build/reports/screenshotTest/preview/debug/index.html` and the rendered images before accepting an intentional design change. Record references on macOS ARM64 to match the CI renderer. From `android/`, run `./gradlew :app:updateDebugScreenshotTest`, review the changed PNGs under `app/src/screenshotTestDebug/reference/`, and rerun `./gradlew :app:validateDebugScreenshotTest`. Commit approved references with the corresponding UI changes.

See [Android verification](android/VERIFICATION.md) for the isolated device test commands, model provisioning, and offline rendering and touch benchmarks.

### Verify offline speech

Install the debug app and desired voices before running the Android test APK. The tests skip missing voices. They interrupt a stream, reuse the session and check PCM at three speeds. A separate test plays silence through Oboe and checks gating, pause and drain. Logcat reports time to the first generated frame. For the complete run, select a local voice, disable fallback and add `-e audible true -e sustained true` after `am instrument -w`. This plays short synthetic sentences, tests background Media3 controls and generates at least one minute of audio per model in memory. The Play timing runs from the controller request to the first PCM consumed by Oboe after warm-up. It excludes the speaker or Bluetooth output delay.

```sh
cd android
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebugAndroidTest
adb install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -e package com.phonon.reader.playback com.phonon.reader.test/androidx.test.runner.AndroidJUnitRunner
adb logcat -d -s PhononTest
c++ -std=c++17 -O2 -pthread app/src/test/cpp/PcmRingTest.cpp -o /tmp/phonon-ring-test
/tmp/phonon-ring-test
```

With airplane mode on, play a chapter, seek during buffering, adjust speed, pause and resume from the lock screen, then export a page to local storage. Check highlight alignment across sentence boundaries. Repeat with Bluetooth enabled and check that removing the headset pauses speech.

### Connect to Your Homelab over Tailscale

1. On your homelab Linux GPU machine, start the speech server and expose it privately on your tailnet:
   ```bash
   ./start-speech-server.sh
   tailscale serve --bg http://127.0.0.1:8765
   ```
2. Install and sign in to **Tailscale** on your Galaxy S26 Ultra.
3. Open **Phonon Reader**, tap **Voice settings** and select **Homelab Server**, paste your `https://<host>.<tailnet>.ts.net` URL (or `http://100.x.y.z:8765`), tap **List Models**, and pick any installed or downloadable `audio.cpp` TTS model (downloaded on demand onto the homelab GPU).
4. Open an `.epub` or `.pdf` from device storage, or share any web article directly to **Phonon Reader**. Playback continues in the background with screen off via Media3 lock screen and Galaxy Buds controls.

## Running Tests

```bash
./run_gui.sh --build-only
./build-linux.sh --check
cargo test --manifest-path gpui/Cargo.toml
swift test --package-path macos -Xswiftc -warnings-as-errors
uv run --directory backend --locked --extra dev pytest -v
./build-android.sh test
```

## Chrome Extension

[Download Phonon Reader for Chrome 1.2.0](https://github.com/raminsharifi/reader/releases/tag/chrome-v1.2.0). Unzip the download before loading it in Chrome.

1. In Chrome 116 or later, open `chrome://extensions`, enable **Developer mode**, choose **Load unpacked** and select [extension/](extension/). If you already loaded the folder, click **Reload** on Phonon Reader.
2. Pin Phonon and open its side panel on a webpage. Click the voice at the bottom to choose a source, model and voice. Choose **Use voice** to save them.
3. Click **Read tab** to narrate the main article. **Selection** reads highlighted text. **Start here** lets you click a paragraph to read from there. You can also right-click a page or selection and choose **Read with Phonon**.

| Source | Setup |
| --- | --- |
| Phonon backend | Run `./start.sh` from the repository root and keep it running. The default address is `http://127.0.0.1:8765`. For a first-time setup, run `uv sync --directory backend --locked` followed by `uv run --directory backend python scripts/prefetch_model.py` while online. The picker also discovers compatible cached Phonon and VITS models. VITS needs `uv sync --directory backend --locked --extra hf-tts`. |
| audio.cpp server | Enter a reachable, trusted base URL and click **Refresh**. Choose a registered offline TTS model. The extension uses the server's `/v1/models`, `/v1/audio/voices` and `/v1/audio/speech` endpoints. It does not open the desktop app's SSH tunnel or install models. |
| On-device voices | Choose a local system voice exposed by Chrome. No backend is required. |

The progress bar tracks sentences reached and shows 100% after the last sentence finishes. Use the chevron to minimize the player while keeping the main playback controls available. Phonon remembers the setting.

Click a sentence to jump, use the speed menu for 0.5×–2× playback, or use the left and right arrows in the panel to step between sentences. Escape stops reading. Closing the panel stops audio. **Read tab** resumes at the saved sentence in the same tab if the extracted text is unchanged. Use **More reading options** to start over, read a single block, include image descriptions or run OCR.

The extension extracts text only when requested. Server narration sends the current sentence and up to one lookahead sentence to the selected address. It never switches providers on failure. Visible-tab OCR sends a screenshot to the configured Phonon backend. Firecrawl is optional and sends the page URL to Firecrawl. Set `FIRECRAWL_API_KEY` in `backend/.env` or enter a key in the panel to enable it. Chrome blocks page access on internal pages and some protected sites.

### Extension checks

Run the browser tests with Node 22 and Playwright in an isolated Chromium profile.

```sh
cd extension-tests
npm ci
npx playwright install chromium
npm test
```

With `./start.sh` running and both `gradium/phonon-31m-en` and `facebook/mms-tts-eng` cached, use `PHONON_LIVE=1 npm test` to exercise real synthesis and model switching. Run the backend suite from the repository root with `uv run --directory backend --locked --inexact --extra dev pytest -q`.
