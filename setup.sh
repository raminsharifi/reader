#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"

echo "==> Setting up Browser Reader (offline gradium/phonon-31m-en + Firecrawl OCR)"

if ! command -v uv >/dev/null 2>&1; then
  echo "Error: 'uv' is required. Install it via: curl -LsSf https://astral.sh/uv/install.sh | sh"
  exit 1
fi

if [ ! -f "$BACKEND_DIR/.env" ]; then
  cp "$BACKEND_DIR/.env.example" "$BACKEND_DIR/.env"
  echo "==> Created backend/.env from .env.example"
fi

echo "==> Installing Python dependencies into backend/.venv..."
(cd "$BACKEND_DIR" && uv sync)

echo "==> Pre-downloading gradium/phonon-31m-en (q8, ~64.5 MB) and Easton voice for offline Mac use..."
(cd "$BACKEND_DIR" && uv run python scripts/prefetch_model.py "$@")

echo ""
echo "==> Setup complete!"
echo "    1. (Optional) Add FIRECRAWL_API_KEY=... to backend/.env (or enter it in the Chrome extension Settings)."
echo "    2. Run ./start.sh to start the local offline backend."
echo "    3. Load '$ROOT_DIR/extension' in Chrome (chrome://extensions -> Developer mode -> Load unpacked)."
