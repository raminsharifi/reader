"""Pinned Caramel 2 weights and serialized Apple Silicon inference."""

import importlib.util
import platform
import sys
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path

import numpy as np

from app.text_chunker import chunk_text_strings

REPO = "naklecha/caramel-2"
REVISION = "c9d3330b16626cbbf49339387c67386326aed792"
VOICES = ("caramel-2-female", "caramel-2-male")
SAMPLE_RATE = 48_000
# Exact file lengths for this revision. A partial snapshot is not a usable model.
ASSETS = {
    "config.json": 4171,
    "tokenizer.json": 3676772,
    "model.safetensors": 2201743416,
    "vocoder.safetensors": 182957428,
    "voices.safetensors": 1789343,
}


def supported() -> bool:
    return (
        sys.platform == "darwin" and platform.machine() == "arm64"
        and all(importlib.util.find_spec(name) for name in ("mlx", "tokenizers"))
    )


def complete(snapshot: Path) -> bool:
    try:
        return all((snapshot / name).stat().st_size == size for name, size in ASSETS.items())
    except OSError:
        return False


# Keep MLX initialization, compilation and execution on one thread. Requests can
# arrive from several server workers and the model uses a shared random stream.
_worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix="caramel")


@lru_cache(maxsize=1)
def _load(snapshot: Path):
    import mlx.core as mx
    from .inference import CaramelEngine

    if not mx.metal.is_available():
        raise RuntimeError("Caramel 2 requires an Apple Silicon Mac with Metal available.")
    return CaramelEngine(snapshot)


def _render(snapshot: Path, text: str, voice: str) -> np.ndarray:
    parts = [text] if len(text) <= 280 else chunk_text_strings(text, max_chars=280)
    engine = _load(snapshot)
    frames = [frame for part in parts for frame in engine.stream(part, voice)]
    if not frames or not any(np.any(frame) for frame in frames):
        raise ValueError("Caramel 2 produced no audible speech.")
    return np.concatenate(frames)


def synthesize(snapshot: Path, text: str, voice: str) -> np.ndarray:
    voice = voice.strip()
    if voice in ("", "default"):
        voice = VOICES[0]
    if voice not in VOICES:
        raise ValueError(f"Select a Caramel 2 voice ({', '.join(VOICES)}).")
    return _worker.submit(_render, snapshot, text.strip(), voice).result()
