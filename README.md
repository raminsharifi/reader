# Phonon Document Reader — Offline EPUB & PDF Desktop GUI

A **100% standalone native macOS desktop application** (no web browser required) that reads **EPUB** books and **PDF** documents aloud using **Gradium `phonon-31m-en`** running completely offline on your Mac, paired with **offline macOS Vision OCR** for scanned PDFs and embedded book figures.

## Features

- **Native C++ desktop GUI (Qt 6)** with **Obsidian Dark**, **Light**, and **Sepia** themes, adjustable typography, drag-and-drop file opening, and keyboard shortcuts.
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

- [run_gui.sh](run_gui.sh) — Launches the standalone desktop reader
- [setup.sh](setup.sh) — Installs dependencies and caches the Phonon model
- [desktop/](desktop/) — C++ reader window, text rendering and highlighting, PDF canvas, and Qt audio playback
- [backend/desktop_reader/](backend/desktop_reader/) — Headless document parsing, OCR, speech synthesis, WAV export, and library persistence. The C++ app starts this worker locally over standard input and output.
- [backend/app/](backend/app/) — Shared Phonon TTS, sentence chunking, and local OCR

## Quickstart (macOS)

### 1. Set up while online

Install CMake, the Qt 6 development libraries, and `uv`. With Homebrew, run:

```bash
brew install cmake qtbase qtmultimedia uv
./setup.sh
```

Setup builds the macOS app and caches the model for offline use. For a separately installed Qt SDK, set `CMAKE_PREFIX_PATH` to its Qt prefix. If you already have the model in a custom location, set `PHONON_MODEL_DIR` in `backend/.env` to its absolute path.

### 2. Launch the reader

```bash
./run_gui.sh
```

Or open an `.epub` or `.pdf` directly from the command line:

```bash
./run_gui.sh /path/to/book.epub
./run_gui.sh /path/to/paper.pdf
```

The native app bundle is built at `desktop/build/phonon-reader.app`. You can also launch it via the existing command from a source checkout:

```bash
cd backend
uv run document-reader /path/to/book.epub
```

## Hugging Face speech models

Open **Model…** in the desktop reader and paste a Hugging Face model ID such as `gradium/phonon-31m-en` or `facebook/mms-tts-eng`. Leave **Backend URL** blank to run locally. The first use can download the model and, for Transformers models, the optional speech runtime. The reader tests the model before switching and remembers the selection for offline use. Clear both fields to restore the default local model.

The picker supports Phonon checkpoints and standard Transformers text-to-speech checkpoints with safetensors that can synthesize using their default settings. Model repositories that require custom code or additional inputs such as a speaker recording may fail the test. If a repository is gated, accept its terms on Hugging Face and authenticate on the machine that runs the model.

## Run speech on a GPU server over Tailscale

Run the speech backend on the server and keep the desktop reader on your Mac. The desktop sends the selected text to the server for playback or WAV export. Documents, previews, OCR, and bookmarks are handled by the desktop reader.

1. On the Linux server, confirm that `nvidia-smi` sees the RTX 5070. Install a current NVIDIA driver compatible with the CUDA 13 PyTorch wheels and install `uv`. Clone this repository and check out the branch with server support. [PyTorch CUDA guidance](https://pytorch.org/blog/pytorch-2-12-release-blog/)
2. Start the backend from the repository. The launcher requires CUDA and uses `facebook/mms-tts-eng` by default. Set `READER_TTS_MODEL` to change the default before launching.

   ```bash
   ./start-speech-server.sh
   ```

3. On the server, connect to your tailnet and share the loopback port using Tailscale Serve. Copy the HTTPS URL that the command prints. Restrict access to your devices or intended users with your tailnet's access rules. [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve)

   ```bash
   tailscale serve --bg http://127.0.0.1:8765
   ```

4. On your Mac, launch `./run_gui.sh`, click **Model…**, and paste that URL into **Backend URL**. Paste a Hugging Face model ID or leave the model empty to use the server default. After the first load, the **Speech server** badge shows the model and device in its tooltip. You can also check `/api/speech/status` at the same backend URL.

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

## Running Tests

```bash
uv run --directory backend --locked --extra dev pytest -v
./run_gui.sh --build-only
cmake --build desktop/build --target reader-tests
ctest --test-dir desktop/build --output-on-failure
```

## Chrome Extension

The existing Chrome extension runs with the local backend started by `./start.sh`. Enable Developer mode at `chrome://extensions`, choose **Load unpacked**, and select [extension/](extension/). For optional Firecrawl OCR, set `FIRECRAWL_API_KEY` in `backend/.env` or in the extension settings.
