"""Lazy, thread-safe Gradium Phonon TTS engine wrapper (gradium/phonon-31m-en).

Supports 100% offline execution on macOS via either a local model directory
(PHONON_MODEL_DIR) or pre-cached Hugging Face Hub weights (PHONON_OFFLINE=true).
"""

from __future__ import annotations

import importlib
import importlib.util
import io
import os
import sys
import threading
import wave
from collections import OrderedDict
from contextlib import nullcontext
from pathlib import Path
from typing import Any

import numpy as np

from app.config import Settings, get_settings

SAMPLE_RATE = 24000
CHANNELS = 1
SAMPLE_WIDTH_BYTES = 2  # 16-bit PCM
MIN_SPEED = 0.5
MAX_SPEED = 2.0

RECOMMENDED_VOICES: list[dict[str, str]] = [
    {
        "id": "Easton",
        "name": "Easton",
        "lang": "en",
        "description": "Default Phonon English voice — clear, steady narration",
    },
    {
        "id": "Emma",
        "name": "Emma",
        "lang": "en",
        "description": "Warm conversational English voice",
    },
    {
        "id": "Jack",
        "name": "Jack",
        "lang": "en",
        "description": "Balanced baritone English voice",
    },
    {
        "id": "Kelly",
        "name": "Kelly",
        "lang": "en",
        "description": "Crisp, articulate English voice",
    },
    {
        "id": "Leo",
        "name": "Leo",
        "lang": "en",
        "description": "Expressive English storytelling voice",
    },
    {
        "id": "Mila",
        "name": "Mila",
        "lang": "en",
        "description": "Smooth, natural English voice",
    },
]


class TTSUnavailableError(RuntimeError):
    """Raised when the ptts package is not installed or offline weights are missing."""


def _hf_hub_cache_dir() -> Path:
    """Resolve the local Hugging Face Hub cache directory."""
    if env_cache := os.environ.get("HF_HUB_CACHE"):
        return Path(env_cache).expanduser()
    if env_home := os.environ.get("HF_HOME"):
        return Path(env_home).expanduser() / "hub"
    return Path.home() / ".cache" / "huggingface" / "hub"


def _dir_has_files(path: Path) -> bool:
    """Return True if path is an existing directory containing at least one file."""
    if not path.is_dir():
        return False
    try:
        for entry in path.iterdir():
            if entry.name.startswith("."):
                continue
            return True
    except OSError:
        return False
    return False


def has_local_weights(settings: Settings | None = None) -> bool:
    """Check whether Phonon model weights exist locally (PHONON_MODEL_DIR or HF cache)."""
    cfg = settings or get_settings()

    # 1. Explicit local directory via PHONON_MODEL_DIR.
    model_dir = cfg.resolved_model_dir
    if model_dir is not None:
        return _dir_has_files(model_dir)

    # 2. Direct filesystem path in PHONON_MODEL.
    raw_model = (cfg.phonon_model or "").strip()
    if raw_model and not raw_model.startswith("hf://"):
        candidate = Path(raw_model).expanduser()
        if _dir_has_files(candidate):
            return True

    # 3. Local Hugging Face Hub cache (models--<org>--<repo>/snapshots/<rev>).
    repo_id = cfg.hf_repo_id
    if "/" in repo_id:
        cache_folder = "models--" + repo_id.replace("/", "--")
        snapshots_dir = _hf_hub_cache_dir() / cache_folder / "snapshots"
        if snapshots_dir.is_dir():
            try:
                for snap in snapshots_dir.iterdir():
                    if snap.is_dir() and _dir_has_files(snap):
                        return True
            except OSError:
                pass

    return False


def resolve_model_source(settings: Settings | None = None) -> str:
    """Return the model path or URI to pass to ptts.TTS."""
    cfg = settings or get_settings()
    model_dir = cfg.resolved_model_dir
    if model_dir is not None and _dir_has_files(model_dir):
        return str(model_dir)
    return (cfg.phonon_model or "hf://gradium/phonon-31m-en").strip()


class PhononTTSEngine:
    """Thread-safe lazy singleton manager for Gradium Phonon TTS instances."""

    def __init__(self, device: str | None = None) -> None:
        self._device = device
        self._init_lock = threading.Lock()
        # Keep a short, byte-bounded window of unmodified speech. The UI may
        # request several speeds, or an export may overlap playback.
        self._pcm: OrderedDict[tuple[str, ...], tuple[int, np.ndarray]] = OrderedDict()
        self._pcm_bytes = 0
        self._pcm_limit = 8 * 1024 * 1024
        self._instances: dict[tuple[str, str, str], Any] = {}
        self._stream_locks: dict[tuple[str, str, str], threading.Lock] = {}

    @staticmethod
    def is_ptts_installed() -> bool:
        """Check whether `ptts` is importable without eagerly loading weights."""
        if "ptts" in sys.modules and sys.modules["ptts"] is not None:
            return True
        try:
            return importlib.util.find_spec("ptts") is not None
        except (ImportError, ValueError):
            return False

    @property
    def is_model_loaded(self) -> bool:
        """Return True once at least one Phonon model instance has been initialized."""
        with self._init_lock:
            return len(self._instances) > 0

    @staticmethod
    def is_local_weights_ready() -> bool:
        """Return True if local Phonon weights are available offline on disk."""
        return has_local_weights(get_settings())

    @staticmethod
    def get_model_source() -> str:
        """Return the resolved local directory or hf:// URI used for loading Phonon."""
        return resolve_model_source(get_settings())

    def reset(self) -> None:
        """Clear cached TTS instances (primarily for testing)."""
        with self._init_lock:
            self._pcm.clear()
            self._pcm_bytes = 0
            self._instances.clear()
            self._stream_locks.clear()

    def _get_or_load(
        self,
        *,
        model: str,
        lang: str,
        quant: str,
        offline: bool,
    ) -> tuple[Any, threading.Lock]:
        key = (model, lang, quant)
        with self._init_lock:
            instance = self._instances.get(key)
            if instance is not None:
                return instance, self._stream_locks[key]

            if offline:
                os.environ["HF_HUB_OFFLINE"] = "1"
                os.environ["TRANSFORMERS_OFFLINE"] = "1"

            ptts_mod = _import_ptts()
            try:
                device_args = {"device": self._device} if self._device else {}
                instance = ptts_mod.TTS(model, lang=lang, quant=quant, **device_args)
            except Exception as exc:  # noqa: BLE001
                if offline and not has_local_weights():
                    raise TTSUnavailableError(
                        "Offline mode is enabled (PHONON_OFFLINE=true), but local Phonon weights "
                        "were not found. Run `python scripts/prefetch_model.py` once while online "
                        "or set PHONON_MODEL_DIR to a local model directory."
                    ) from exc
                raise

            stream_lock = threading.Lock()
            self._instances[key] = instance
            self._stream_locks[key] = stream_lock
            return instance, stream_lock

    def _cached_pcm(self, key: tuple[str, ...]) -> tuple[int, np.ndarray] | None:
        with self._init_lock:
            cached = self._pcm.get(key)
            if cached is not None:
                self._pcm.move_to_end(key)
            return cached

    def _store_pcm(self, key: tuple[str, ...], rate: int, audio: np.ndarray) -> None:
        """Called under the engine lock after a cache miss."""
        while len(self._pcm) >= 32 or self._pcm_bytes + audio.nbytes > self._pcm_limit:
            _, (_, evicted) = self._pcm.popitem(last=False)
            self._pcm_bytes -= evicted.nbytes
        self._pcm[key] = (rate, audio)
        self._pcm_bytes += audio.nbytes

    def synthesize_wav(
        self,
        text: str,
        voice: str | None = None,
        lang: str | None = None,
        speed: float = 1.0,
        *,
        model: str | None = None,
        quant: str | None = None,
    ) -> bytes:
        """Synthesize text with Phonon TTS into a 24kHz mono 16-bit PCM WAV buffer."""
        settings = get_settings()
        sample_rate = settings.phonon_sample_rate or SAMPLE_RATE

        cleaned = (text or "").strip()
        if not cleaned:
            # Return a valid short silent WAV (50 ms) for empty/whitespace input.
            return encode_pcm_to_wav(
                np.zeros(int(sample_rate * 0.05), dtype=np.float32),
                sample_rate=sample_rate,
            )

        resolved_voice = (voice or settings.phonon_voice or "Easton").strip() or "Easton"
        resolved_lang = (lang or settings.phonon_lang or "en").strip() or "en"
        resolved_model = (model or resolve_model_source(settings)).strip()
        resolved_quant = (quant or settings.phonon_quant or "q8").strip()
        clamped_speed = float(np.clip(speed, MIN_SPEED, MAX_SPEED))

        tts, stream_lock = self._get_or_load(
            model=resolved_model,
            lang=resolved_lang,
            quant=resolved_quant,
            offline=settings.phonon_offline,
        )

        model_key = (resolved_model, resolved_lang, resolved_quant)
        key = (*model_key, resolved_voice, cleaned, str(sample_rate))
        # A hit can bypass an unrelated inference already running on this model.
        cached = self._cached_pcm(key)
        if cached is None:
            with stream_lock:
                # Another request may have completed while we waited.
                cached = self._cached_pcm(key)
                if cached is None:
                    cached = _read_stream(tts.stream(cleaned, voice=resolved_voice), sample_rate)
                    rate, samples = cached
                    if samples.size and samples.nbytes <= self._pcm_limit and len(cleaned) <= 4096:
                        with self._init_lock:
                            # Never repopulate a reset engine from an old stream.
                            if self._stream_locks.get(model_key) is stream_lock:
                                self._store_pcm(key, rate, samples)

        sample_rate, audio = cached
        if not audio.size:
            audio = np.zeros(int(sample_rate * 0.05), dtype=np.float32)

        if abs(clamped_speed - 1.0) > 1e-3 and audio.size > 0:
            audio = adjust_speed_wsola(audio, speed=clamped_speed, sample_rate=sample_rate)

        return encode_pcm_to_wav(audio, sample_rate=sample_rate)


def _read_stream(stream: Any, sample_rate: int) -> tuple[int, np.ndarray]:
    chunks = []
    manager = stream if hasattr(stream, "__enter__") and hasattr(stream, "__exit__") else nullcontext(stream)
    with manager as source:
        rate = getattr(source, "sample_rate", None)
        if isinstance(rate, (int, float)) and rate > 0:
            sample_rate = int(rate)
        for chunk in source:
            samples = _coerce_float32_chunk(chunk)
            if samples.size:
                # A streaming decoder may reuse its output buffer.
                chunks.append(samples.copy() if isinstance(chunk, np.ndarray) else samples)
    if not chunks:
        return sample_rate, np.empty(0, dtype=np.float32)
    return sample_rate, chunks[0] if len(chunks) == 1 else np.concatenate(chunks)


def _import_ptts() -> Any:
    """Import `ptts` lazily so module import never pulls model weights."""
    try:
        return importlib.import_module("ptts")
    except ImportError as exc:
        raise TTSUnavailableError(
            "The 'ptts' package is not installed. Install backend dependencies "
            "including 'ptts' to synthesize speech with gradium/phonon-31m-en."
        ) from exc


def _coerce_float32_chunk(chunk: Any) -> np.ndarray:
    """Normalize a streamed TTS chunk into a 1D float32 numpy array in [-1, 1]."""
    if chunk is None:
        return np.empty(0, dtype=np.float32)

    if isinstance(chunk, (bytes, bytearray, memoryview)):
        raw = bytes(chunk)
        if len(raw) % 4 == 0:
            return np.frombuffer(raw, dtype=np.float32).copy()
        if len(raw) % 2 == 0:
            return np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
        return np.empty(0, dtype=np.float32)

    arr = np.asarray(chunk)
    if arr.size == 0:
        return np.empty(0, dtype=np.float32)

    if np.issubdtype(arr.dtype, np.integer):
        max_val = float(np.iinfo(arr.dtype).max)
        arr = arr.astype(np.float32) / max_val
    else:
        arr = arr.astype(np.float32, copy=False)

    return arr.reshape(-1)


def adjust_speed_wsola(
    audio: np.ndarray,
    *,
    speed: float,
    sample_rate: int = SAMPLE_RATE,
) -> np.ndarray:
    """Adjust speech speed while preserving pitch via Hann-windowed WSOLA.

    Falls back to clean linear interpolation for very short audio clips.
    """
    if speed <= 0 or abs(speed - 1.0) <= 1e-3 or audio.size == 0:
        return audio

    frame_len = max(256, int(sample_rate * 0.04))  # 40 ms
    syn_hop = frame_len // 4  # 10 ms (75% overlap)
    search_radius = max(32, frame_len // 8)  # 5 ms

    if audio.size < frame_len * 2:
        target_len = max(1, int(round(audio.size / speed)))
        old_idx = np.linspace(0.0, audio.size - 1, num=audio.size, dtype=np.float64)
        new_idx = np.linspace(0.0, audio.size - 1, num=target_len, dtype=np.float64)
        return np.interp(new_idx, old_idx, audio).astype(np.float32)

    window = (0.5 - 0.5 * np.cos(2.0 * np.pi * np.arange(frame_len) / frame_len)).astype(
        np.float32
    )

    target_len = max(frame_len, int(round(audio.size / speed)))
    out = np.zeros(target_len + frame_len, dtype=np.float32)
    weights = np.zeros(target_len + frame_len, dtype=np.float32)

    out[:frame_len] += audio[:frame_len] * window
    weights[:frame_len] += window

    out_pos = syn_hop
    ana_pos_f = syn_hop * speed
    ref_len = syn_hop

    # A view shares the original samples, even for long chapters.
    windows = np.lib.stride_tricks.sliding_window_view(audio, ref_len)
    max_start = audio.size - frame_len
    while out_pos < target_len and int(round(ana_pos_f)) <= max_start:
        expected = int(round(ana_pos_f))
        low = max(0, expected - search_radius)
        high = min(max_start, expected + search_radius)

        best_pos = expected
        if high > low:
            ref_tail = out[out_pos : out_pos + ref_len]
            ref_weight = weights[out_pos : out_pos + ref_len]
            ref = np.where(ref_weight > 1e-6, ref_tail / np.maximum(ref_weight, 1e-6), 0.0)
            ref_norm = float(np.linalg.norm(ref))

            if ref_norm > 1e-6:
                candidates = windows[low : high + 1 : 2]
                norms = np.sqrt(np.einsum("ij,ij->i", candidates, candidates))
                scores = np.einsum("ij,j->i", candidates, ref) / (ref_norm * norms + 1e-8)
                winner = int(np.argmax(scores))
                # Nearly equal scores can swap order under SIMD reductions.
                # Recheck close contenders in the original scan order.
                contenders = np.flatnonzero(scores >= scores[winner] - 2e-6)
                if contenders.size > 1:
                    best_score = -1.0
                    for index in contenders:
                        seg = candidates[index]
                        score = float(np.dot(ref, seg)) / (ref_norm * float(np.linalg.norm(seg)) + 1e-8)
                        if score > best_score:
                            best_score = score
                            best_pos = low + 2 * int(index)
                elif scores[winner] > -1.0:
                    best_pos = low + 2 * winner

        frame = audio[best_pos : best_pos + frame_len]
        out[out_pos : out_pos + frame_len] += frame * window
        weights[out_pos : out_pos + frame_len] += window

        out_pos += syn_hop
        ana_pos_f += syn_hop * speed

    final_len = min(target_len, out_pos + frame_len - syn_hop)
    result = out[:final_len] / np.maximum(weights[:final_len], 1e-6)
    return np.clip(result, -1.0, 1.0).astype(np.float32)


def encode_pcm_to_wav(audio: np.ndarray, *, sample_rate: int = SAMPLE_RATE) -> bytes:
    """Encode a 1D float32 numpy array into a mono 16-bit PCM WAV byte buffer."""
    clipped = np.clip(np.asarray(audio, dtype=np.float32).reshape(-1), -1.0, 1.0)
    clipped *= 32767.0
    pcm16 = np.rint(clipped, out=clipped).astype("<i2")

    buf = io.BytesIO()
    with wave.open(buf, "wb") as wav_file:
        wav_file.setnchannels(CHANNELS)
        wav_file.setsampwidth(SAMPLE_WIDTH_BYTES)
        wav_file.setframerate(sample_rate)
        wav_file.writeframes(memoryview(pcm16).cast("B"))
    return buf.getvalue()


# Module-level singleton instance and convenience functions.
tts_engine = PhononTTSEngine()


def get_voices_payload() -> dict[str, Any]:
    """Return recommended Phonon voices and default voice configuration."""
    settings = get_settings()
    default_voice = settings.phonon_voice or "Easton"
    return {
        "default_voice": default_voice,
        "allow_custom": True,
        "model": settings.phonon_model,
        "voices": list(RECOMMENDED_VOICES),
    }


def synthesize_wav(
    text: str,
    voice: str = "Easton",
    lang: str = "en",
    speed: float = 1.0,
) -> bytes:
    """Synthesize text using the shared Phonon TTS singleton into WAV bytes."""
    return tts_engine.synthesize_wav(text=text, voice=voice, lang=lang, speed=speed)
