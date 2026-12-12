# Phonon Document Reader — Offline EPUB & PDF Desktop GUI

A **100% standalone native macOS 14+ SwiftUI desktop application** (no web browser required) that reads **EPUB** books and **PDF** documents aloud using **Gradium `phonon-31m-en`** running completely offline on your Mac, paired with **offline macOS Vision OCR** for scanned PDFs and embedded book figures.

## Features

- **Native SwiftUI macOS 14+ desktop app** with **Obsidian Dark**, **Light**, and **Sepia** themes, adjustable typography, `AVAudioEngine` pitch-preserving playback, Finder / CLI / drag-and-drop file opening, and keyboard shortcuts.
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

- [run_gui.sh](run_gui.sh) — Builds and launches the standalone native desktop reader (`macos/build/phonon-reader.app` on macOS)
- [setup.sh](setup.sh) — Builds the native macOS app, installs dependencies, and caches the Phonon model
- [build-android.sh](build-android.sh) — Builds, tests, and installs the native Android app
- [macos/](macos/) — Native SwiftUI macOS 14+ reader app (`ReaderCore`, `ReaderWorker`, `ReaderAudio`, `ReaderState`, `ReaderText`, `ReaderShellUI`, and `PhononReader`), packaged into `macos/build/phonon-reader.app`
- [desktop/](desktop/) — Legacy C++ / Qt 6 desktop reader sources retained alongside `macos/` for reference and non-macOS fallback
- [android/](android/) — Native Kotlin / Jetpack Compose Android app (API 36 / Galaxy S26 Ultra) powered by your homelab speech server over Tailscale
- [backend/desktop_reader/](backend/desktop_reader/) — Headless document parsing, OCR, speech synthesis, WAV export, and library persistence. The native macOS app starts this worker locally over standard input and output.
- [backend/app/](backend/app/) — Shared Phonon TTS, sentence chunking, and local OCR

## Quickstart (macOS)

### 1. Set up while online

Install Apple's Xcode Command Line Tools (for the Swift 6 toolchain) and `uv`, then run setup:

```bash
xcode-select --install
brew install uv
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

## Android App (Galaxy S26 Ultra + Tailscale Homelab)

The native Kotlin / Jetpack Compose Android app in [android/](android/) targets **Android 16 (API 36)** for the **Samsung Galaxy S26 Ultra** (compatible down to Android 10 / API 29) and runs all TTS inference on your homelab server over Tailscale while keeping EPUB/PDF parsing, high-DPI PDF rendering, ML Kit on-device OCR, bookmarks, and library state locally on your phone.

### Build & Install

```bash
# Run unit tests and build the debug APK
./build-android.sh debug

# Connect your S26 Ultra via USB debugging (or Wireless Debugging) and install + launch
./build-android.sh install
```

The built APK is written to `android/app/build/outputs/apk/debug/app-debug.apk`.

### Connect to Your Homelab over Tailscale

1. On your homelab Linux GPU machine, start the speech server and expose it privately on your tailnet:
   ```bash
   ./start-speech-server.sh
   tailscale serve --bg http://127.0.0.1:8765
   ```
2. Install and sign in to **Tailscale** on your Galaxy S26 Ultra.
3. Open **Phonon Reader**, tap **Connect Tailscale Homelab Server**, paste your `https://<host>.<tailnet>.ts.net` URL (or `http://100.x.y.z:8765`), tap **List Models**, and pick any installed or downloadable `audio.cpp` TTS model (downloaded on demand onto the homelab GPU).
4. Open an `.epub` or `.pdf` from device storage, or share any web article directly to **Phonon Reader**. Playback continues in the background with screen off via Media3 lock screen and Galaxy Buds controls.

## Running Tests

```bash
./run_gui.sh --build-only
swift test --package-path macos
uv run --directory backend --locked --extra dev pytest -v
./build-android.sh test
```

## Chrome Extension

The existing Chrome extension runs with the local backend started by `./start.sh`. Enable Developer mode at `chrome://extensions`, choose **Load unpacked**, and select [extension/](extension/). For optional Firecrawl OCR, set `FIRECRAWL_API_KEY` in `backend/.env` or in the extension settings.
