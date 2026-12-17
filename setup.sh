#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"

echo "==> Setting up Phonon Desktop EPUB & PDF Reader (offline gradium/phonon-31m-en + macOS Vision OCR)"

if [ "$(uname -s)" = "Darwin" ]; then
  if ! command -v swift >/dev/null 2>&1; then
    echo "Error: Apple Swift toolchain is required. Install Xcode Command Line Tools via: xcode-select --install" >&2
    exit 1
  fi
fi

if ! command -v uv >/dev/null 2>&1; then
  echo "Error: 'uv' is required. Install it via 'brew install uv' or: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  exit 1
fi

if [ ! -f "$BACKEND_DIR/.env" ]; then
  cp "$BACKEND_DIR/.env.example" "$BACKEND_DIR/.env"
  echo "==> Created backend/.env from .env.example"
fi

if [ "$(uname -s)" = "Darwin" ]; then
  echo "==> Building the native SwiftUI macOS reader..."
else
  echo "==> Building the native C++ reader..."
fi
"$ROOT_DIR/run_gui.sh" --build-only

echo "==> Installing the headless document and speech backend..."
(cd "$BACKEND_DIR" && uv sync --locked --inexact)
(cd "$BACKEND_DIR" && uv run python scripts/build_native_accel.py || echo "Warning: Native WSOLA C accelerator build skipped; using NumPy fallback.")

echo "==> Pre-downloading gradium/phonon-31m-en (q8, ~64.5 MB) and Easton voice for offline Mac use..."
(cd "$BACKEND_DIR" && uv run python scripts/prefetch_model.py "$@")

if [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" = "arm64" ]; then
  echo "==> Installing the default Caramel-2 voice model for offline Mac use..."
  (cd "$BACKEND_DIR" && uv run --locked --inexact python -m app.speech_models naklecha/caramel-2)
fi

echo ""
echo "==> Setup complete!"
echo "    1. Run ./run_gui.sh [optional_book.epub|doc.pdf] to launch the standalone Desktop EPUB & PDF Reader GUI."
echo "    2. (Optional) Run ./start.sh if you also want the legacy local HTTP TTS server."
