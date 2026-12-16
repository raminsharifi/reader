#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"

export PHONON_OFFLINE="${PHONON_OFFLINE:-true}"
export HF_HUB_OFFLINE="${HF_HUB_OFFLINE:-1}"
export TRANSFORMERS_OFFLINE="${TRANSFORMERS_OFFLINE:-1}"

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8765}"

echo "==> Starting Browser Reader backend (offline Mac mode) at http://$HOST:$PORT"
cd "$BACKEND_DIR"

if [ -d ".venv" ]; then
  exec uv run --offline --inexact uvicorn app.main:app --host "$HOST" --port "$PORT"
else
  exec uv run uvicorn app.main:app --host "$HOST" --port "$PORT"
fi
