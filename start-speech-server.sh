#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PHONON_OFFLINE=true
export HF_HUB_OFFLINE=1
export TRANSFORMERS_OFFLINE=1
export READER_TTS_DEVICE="${READER_TTS_DEVICE:-cuda}"
export READER_TTS_MODEL="${READER_TTS_MODEL:-facebook/mms-tts-eng}"

exec uv run --directory "$ROOT_DIR/backend" --locked --extra hf-tts uvicorn app.speech_server:app \
  --host 127.0.0.1 --port "${PORT:-8765}"
