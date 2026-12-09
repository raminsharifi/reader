# Browser Reader (Offline Phonon TTS + Firecrawl OCR)

Read any webpage aloud in Chrome starting from **exactly where you specify** — using **Gradium `phonon-31m-en`** running **100% offline on your Mac**, paired with **Firecrawl OCR** (plus local macOS Vision OCR) to detect and understand images on the page.

## Features

- **Pick Start Point on Page**: Hover any heading, paragraph, or section and click to read **from that element onward** (or just that block), with live chunk highlighting on the page.
- **Read Selection & Context Menu**: Highlight text and click **Read Selection**, or right-click anywhere and choose **Read from here with Phonon**.
- **Offline Mac TTS (`gradium/phonon-31m-en`)**: Local 24 kHz mono speech synthesis via `ptts` (`q8` weights, ~64.5 MB) with `PHONON_OFFLINE=true`, voice selection (`Easton` + custom Phonon voice IDs), speed control (`0.75x`–`1.50x`), and seamless next-chunk audio prefetching.
- **Firecrawl OCR & Image Understanding**: Scans the active page URL via Firecrawl (`/v1/scrape` with `markdown`, `screenshot`, `links`), detects images, classifies alt-text quality, runs OCR on screenshots, and lets you toggle reading image descriptions aloud.
- **Offline Visible-Tab OCR (macOS Vision)**: Captures the visible tab and extracts text locally using Apple's native macOS Vision framework — works even on logged-in or `localhost` pages without sending data to the cloud.

## Project Structure

- [backend/](file:///Users/raminsharifi/Development/browser-reader/backend/) — Local FastAPI server (`ptts` offline TTS, Firecrawl analyzer, macOS Vision OCR, sentence chunker, tests)
- [extension/](file:///Users/raminsharifi/Development/browser-reader/extension/) — Chrome Extension (Manifest V3) with Side Panel UI, visual element picker, and audio player
- [setup.sh](file:///Users/raminsharifi/Development/browser-reader/setup.sh) — One-time online installer & model prefetcher
- [start.sh](file:///Users/raminsharifi/Development/browser-reader/start.sh) — Launches the local backend in offline mode

## Quickstart (macOS)

### 1. One-time Online Setup (downloads `gradium/phonon-31m-en` locally)

```bash
chmod +x setup.sh start.sh
./setup.sh
```

This installs the backend environment via `uv` and pre-downloads `gradium/phonon-31m-en` (`q8`) + the `Easton` voice into your local Hugging Face cache so runtime needs **zero internet** for speech synthesis.

> Want the weights in a specific folder? Run `./setup.sh --output-dir ./backend/models/phonon-31m-en` and set `PHONON_MODEL_DIR=./models/phonon-31m-en` in `backend/.env`.

### 2. Configure Firecrawl (optional, for URL scraping & image OCR)

Add your API key to `backend/.env`:

```env
FIRECRAWL_API_KEY=fc-...
```

Or paste it directly inside the extension's **Settings** panel.

### 3. Start the Local Offline Backend

```bash
./start.sh
```

The backend runs on `http://127.0.0.1:8765` with `PHONON_OFFLINE=true` and `HF_HUB_OFFLINE=1`.

### 4. Load the Chrome Extension

1. Open `chrome://extensions` in Chrome.
2. Enable **Developer mode** (top right).
3. Click **Load unpacked** and select the `extension/` folder.
4. Click the Browser Reader toolbar icon to open the Side Panel.

## Running Backend Tests

```bash
uv run --directory backend --no-project --with pytest --with fastapi --with httpx --with pydantic --with pydantic-settings --with python-dotenv --with numpy pytest -v
```
