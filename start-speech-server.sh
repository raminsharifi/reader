#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ $# -eq 1 && "$1" == --caramel ]]; then
  cd "$root/backend"
  exec uv run --locked --inexact uvicorn app.speech_server:caramel_server --factory \
    --host 127.0.0.1 --port "${PORT:-8766}"
fi
cache="${XDG_CACHE_HOME:-$HOME/.cache}/reader/audio.cpp"
runtime="${AUDIOCPP_HOME:-$cache/v0.9.8/runtime}"
if [[ ! -d "$runtime/model_specs" ]]; then
  printf 'Set AUDIOCPP_HOME to the audio.cpp release directory containing model_specs/.\n' >&2
  exit 1
fi

if [[ "${1:-}" == --list-models ]]; then
  printf 'Family\tName\tTasks\tPackage IDs\n'
  jq -rs '[.[] | select(.family and .tasks)] | sort_by(.family)[] |
          [.family, .display_name, (.tasks | join(", ")), ([.packages[]?.id] | join(", "))] | @tsv' \
          "$runtime"/model_specs/*.json
  exit
fi
if [[ $# -ne 0 ]]; then
  printf 'Usage: %s [--list-models|--caramel]\n' "$0" >&2
  exit 2
fi
server="$runtime/audiocpp_server"
if [[ ! -x "$server" ]]; then
  printf 'No audiocpp_server executable in %s.\n' "$runtime" >&2
  exit 1
fi

args=(--host 127.0.0.1 --port "${PORT:-8765}" --no-ui --ui-management --max-loaded-models 1)
models_root="$(realpath -m "${AUDIOCPP_MODELS_ROOT:-$cache/models}")"
if [[ -n "${AUDIOCPP_MODELS_ROOT:-}" || -z "${AUDIOCPP_CONFIG:-}" ]]; then
  args+=(--models-root "$models_root")
fi
if [[ -n "${AUDIOCPP_CONFIG:-}" ]]; then
  config="$(realpath -e "$AUDIOCPP_CONFIG")"
  args+=(--config "$config")
else
  model="$models_root/phonon-31m-en"
  args+=(--backend "${READER_TTS_DEVICE:-cuda}")
  if [[ -s "$model/phonon-31m-en-q8_0.gguf" && -s "$model/default-voice.safetensors" ]]; then
    args+=(--model "$model" --family gradium_phonon --model-id gradium/phonon-31m-en --task tts --mode offline)
  else
    args+=(--config "$root/backend/audio-cpp-server.json")
  fi
fi

export LD_LIBRARY_PATH="$runtime/cuda-runtime:$runtime${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cd "$runtime"
exec ./audiocpp_server "${args[@]}"
