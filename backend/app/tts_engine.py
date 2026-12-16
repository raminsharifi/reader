"""Lazy, thread-safe Gradium Phonon TTS engine wrapper (gradium/phonon-31m-en).

Supports 100% offline execution on macOS via either a local model directory
(PHONON_MODEL_DIR) or pre-cached Hugging Face Hub weights (PHONON_OFFLINE=true).
"""

from __future__ import annotations

import functools
import importlib
import importlib.util
import json
import os
import struct
import sys
import threading
from collections import OrderedDict
from collections.abc import Callable
from contextlib import nullcontext
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, TypeVar

import numpy as np

from app.config import Settings, get_settings

try:
    from app import _wsola_accel as _wsola_accel_mod
except ImportError:  # pragma: no cover - optional native C99 / Accelerate extension
    _wsola_accel: Any = None
else:
    _wsola_accel = _wsola_accel_mod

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


_F = TypeVar("_F", bound=Callable[..., Any])


@dataclass(slots=True)
class _InflightEntry:
    """Synchronization slot for concurrent callers awaiting the same synthesis key."""

    event: threading.Event = field(default_factory=threading.Event)
    value: Any = None
    error: BaseException | None = None


def singleflight_lru(maxsize: int = 32) -> Callable[[_F], _F]:
    """Thread-safe bounded LRU cache with per-key singleflight request coalescing.

    Why: Standard `@functools.lru_cache` is neither singleflight-coalesced (duplicate
    concurrent misses execute duplicate expensive TTS synthesis) nor lock-protected
    against concurrent OrderedDict/linked-list mutation across worker lanes.
    Preserves `.cache_clear()` and top-level function callability for pytest monkeypatching.
    """

    def decorator(fn: _F) -> _F:
        lock = threading.Lock()
        cache: OrderedDict[tuple[Any, ...], Any] = OrderedDict()
        inflight: dict[tuple[Any, ...], _InflightEntry] = {}
        generation = 0

        @functools.wraps(fn)
        def wrapper(*args: Any, **kwargs: Any) -> Any:
            nonlocal generation
            key = args if not kwargs else (*args, tuple(sorted(kwargs.items())))
            with lock:
                if key in cache:
                    cache.move_to_end(key)
                    return cache[key]
                pending = inflight.get(key)
                if pending is None:
                    pending = _InflightEntry()
                    inflight[key] = pending
                    is_leader = True
                    start_gen = generation
                else:
                    is_leader = False
                    start_gen = generation

            if not is_leader:
                pending.event.wait()
                if pending.error is not None:
                    raise pending.error
                return pending.value

            try:
                result = fn(*args, **kwargs)
            except BaseException as exc:
                with lock:
                    pending.error = exc
                    if inflight.get(key) is pending:
                        del inflight[key]
                    pending.event.set()
                raise

            with lock:
                pending.value = result
                if inflight.get(key) is pending:
                    del inflight[key]
                if generation == start_gen and maxsize > 0:
                    if key in cache:
                        cache.move_to_end(key)
                    else:
                        while len(cache) >= maxsize:
                            cache.popitem(last=False)
                    cache[key] = result
                pending.event.set()
            return result

        def cache_clear() -> None:
            nonlocal generation
            with lock:
                generation += 1
                cache.clear()

        wrapper.cache_clear = cache_clear  # type: ignore[attr-defined]
        return wrapper  # type: ignore[return-value]

    return decorator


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


def resolve_ptts_runtime_device(
    ptts_mod: Any,
    explicit_device: str | None = None,
    settings: Settings | None = None,
) -> str | None:
    """Select the fastest hardware accelerator supported by `ptts` (`cuda` -> `metal` -> `cpu`).

    When `ptts_mod` is a test stub without `available_devices()`, returns `explicit_device`
    unchanged so existing unit-test mocks receive identical constructor arguments.
    """
    raw_explicit = (explicit_device or "").strip().lower()
    avail_fn = getattr(ptts_mod, "available_devices", None)
    avail = [str(d).strip().lower() for d in (avail_fn() if callable(avail_fn) else ())]
    if not avail:
        return explicit_device

    cfg = settings or get_settings()
    requested = raw_explicit or (getattr(cfg, "reader_tts_device", "auto") or "auto").strip().lower()
    has_cuda = any(d.startswith("cuda") for d in avail)
    has_metal = any(d.startswith("metal") for d in avail)

    if requested == "cpu":
        return "cpu"
    if requested == "cuda":
        return "cuda" if has_cuda else explicit_device or "cuda"
    if requested in {"metal", "mps"}:
        return "metal" if has_metal else (explicit_device or "metal")

    # Auto mode: prefer NVIDIA CUDA, then Apple Silicon Metal GPU, then CPU.
    if has_cuda:
        return "cuda"
    if has_metal:
        return "metal"
    return "cpu"


def _instantiate_ptts_for_hardware(
    ptts_mod: Any,
    *,
    model: str,
    lang: str,
    quant: str,
    explicit_device: str | None,
) -> Any:
    """Instantiate `ptts.TTS` on the optimal hardware device.

    On Apple Silicon Metal (`device="metal"`), `ptts` runs unquantized `f32` safetensors directly
    on the Metal GPU (`Metal (Apple M...)`) and raises `NotImplementedError` if a CPU/CUDA-only
    quantization like `q8`/`q8_0` is passed. We therefore pass `quant=None` on Metal and fall back
    to quantized CPU weights only if `auto` mode lacks cached safetensors while offline.
    """
    cfg = get_settings()
    target_device = resolve_ptts_runtime_device(ptts_mod, explicit_device, cfg)
    strict_metal = (
        (explicit_device or "").strip().lower() in {"metal", "mps"}
        or (getattr(cfg, "reader_tts_device", "auto") or "auto").strip().lower() in {"metal", "mps"}
    )

    if target_device == "metal":
        metal_quant = None if (not quant or quant.strip().lower().startswith("q")) else quant
        try:
            return ptts_mod.TTS(model, lang=lang, quant=metal_quant, device="metal")
        except (NotImplementedError, FileNotFoundError, OSError, RuntimeError):
            if strict_metal:
                raise
            return ptts_mod.TTS(model, lang=lang, quant=quant, device="cpu")

    device_args = {"device": target_device} if target_device else {}
    return ptts_mod.TTS(model, lang=lang, quant=quant, **device_args)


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
        self._load_locks: dict[tuple[str, str, str], threading.Lock] = {}
        self._generation = 0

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

    def active_device_description(self) -> str:
        """Return the hardware device of the loaded `ptts` instance (e.g. `Metal (Apple M3 Pro)`)."""
        with self._init_lock:
            for inst in self._instances.values():
                dev = str(getattr(inst, "device", "") or "").strip()
                if dev:
                    return dev
        try:
            ptts_mod = _import_ptts()
            resolved = resolve_ptts_runtime_device(ptts_mod, self._device)
            return resolved or "cpu"
        except Exception:  # noqa: BLE001
            return "cpu"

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
            self._generation += 1
            self._pcm.clear()
            self._pcm_bytes = 0
            self._instances.clear()
            self._stream_locks.clear()
            self._load_locks.clear()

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
            # Narrow _init_lock: acquire a per-key load lock so cold model weight I/O
            # runs outside _init_lock without blocking _cached_pcm hits or is_model_loaded.
            load_lock = self._load_locks.get(key)
            if load_lock is None:
                load_lock = threading.Lock()
                self._load_locks[key] = load_lock
            gen = self._generation

        with load_lock:
            with self._init_lock:
                instance = self._instances.get(key)
                if instance is not None:
                    return instance, self._stream_locks[key]

            if offline:
                os.environ["HF_HUB_OFFLINE"] = "1"
                os.environ["TRANSFORMERS_OFFLINE"] = "1"

            ptts_mod = _import_ptts()
            try:
                instance = _instantiate_ptts_for_hardware(
                    ptts_mod,
                    model=model,
                    lang=lang,
                    quant=quant,
                    explicit_device=self._device,
                )
            except Exception as exc:  # noqa: BLE001
                with self._init_lock:
                    if self._load_locks.get(key) is load_lock:
                        self._load_locks.pop(key, None)
                if offline and not has_local_weights():
                    raise TTSUnavailableError(
                        "Offline mode is enabled (PHONON_OFFLINE=true), but local Phonon weights "
                        "were not found. Run `python scripts/prefetch_model.py` once while online "
                        "or set PHONON_MODEL_DIR to a local model directory."
                    ) from exc
                raise

            stream_lock = threading.Lock()
            with self._init_lock:
                if self._generation == gen:
                    existing = self._instances.get(key)
                    if existing is not None:
                        return existing, self._stream_locks[key]
                    self._instances[key] = instance
                    self._stream_locks[key] = stream_lock
                if self._load_locks.get(key) is load_lock:
                    self._load_locks.pop(key, None)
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
                    try:
                        stream = tts.stream(cleaned, voice=resolved_voice)
                    except LookupError:
                        registered = tuple(getattr(tts, "voices", ()) or ())
                        fallback_voice = "Easton" if "Easton" in registered else "default"
                        stream = tts.stream(cleaned, voice=fallback_voice)
                    cached = _read_stream(stream, sample_rate)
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


@functools.lru_cache(maxsize=8)
def _wsola_hann_window(frame_len: int) -> np.ndarray:
    """Return a cached, read-only float32 Hann window of length `frame_len`."""
    window = (0.5 - 0.5 * np.cos(2.0 * np.pi * np.arange(frame_len) / frame_len)).astype(
        np.float32
    )
    window.flags.writeable = False
    return window


def _adjust_speed_wsola_numpy(
    audio: np.ndarray,
    *,
    speed: float,
    sample_rate: int = SAMPLE_RATE,
) -> np.ndarray:
    """Pure-NumPy Hann-windowed WSOLA reference and fallback implementation."""
    if speed <= 0 or abs(speed - 1.0) <= 1e-3 or audio.size == 0:
        return audio

    frame_len = max(256, int(sample_rate * 0.04))  # 40 ms
    syn_hop = frame_len // 4  # 10 ms (75% overlap)
    search_radius = max(32, frame_len // 8)  # 5 ms

    audio_f32 = np.ascontiguousarray(audio, dtype=np.float32).reshape(-1)
    if audio_f32.size < frame_len * 2:
        target_len = max(1, int(round(audio_f32.size / speed)))
        old_idx = np.linspace(0.0, audio_f32.size - 1, num=audio_f32.size, dtype=np.float64)
        new_idx = np.linspace(0.0, audio_f32.size - 1, num=target_len, dtype=np.float64)
        return np.interp(new_idx, old_idx, audio_f32).astype(np.float32)

    window = _wsola_hann_window(frame_len)

    target_len = max(frame_len, int(round(audio_f32.size / speed)))
    out = np.zeros(target_len + frame_len, dtype=np.float32)
    weights = np.zeros(target_len + frame_len, dtype=np.float32)

    out[:frame_len] = audio_f32[:frame_len] * window
    weights[:frame_len] = window

    out_pos = syn_hop
    ana_pos_f = syn_hop * speed
    ref_len = syn_hop

    # Why: O(N) float64 prefix-sum of squared samples lets us precompute every sliding
    # window's L2 norm in one vectorized subtraction pass instead of O(K * ref_len)
    # `np.einsum("ij,ij->i", candidates, candidates)` reductions on every 10 ms hop.
    cum_sq = np.empty(audio_f32.size + 1, dtype=np.float64)
    cum_sq[0] = 0.0
    np.cumsum(np.square(audio_f32, dtype=np.float64), out=cum_sq[1:])
    window_norms = np.sqrt(np.maximum(cum_sq[ref_len:] - cum_sq[:-ref_len], 0.0)).astype(
        np.float32
    )

    # Why: Hann overlap-add tail weights in [out_pos : out_pos + ref_len] depend only on
    # hop index and reach exact periodic steady state by hop 4 (since 5 * syn_hop > frame_len),
    # eliminating per-hop float64 `np.where` / `np.maximum` divisions.
    inv_weights: list[np.ndarray] = []
    acc_w = np.zeros(ref_len, dtype=np.float32)
    for hop_k in range(1, 5):
        start_k = hop_k * syn_hop
        end_k = min(frame_len, start_k + ref_len)
        if end_k > start_k:
            acc_w = acc_w.copy()
            acc_w[: end_k - start_k] += window[start_k:end_k]
        inv_weights.append(
            np.where(acc_w > 1e-6, 1.0 / np.maximum(acc_w, 1e-6), 0.0).astype(np.float32)
        )
    inv_w_steady = inv_weights[3]

    # A strided view shares the original samples without copying. Note that strided
    # `einsum("ij,j->i", ...)` runs directly in C SIMD without materializing a contiguous
    # `(K, ref_len)` buffer (which BLAS `sgemv` / `@` requires because row stride 2 < ref_len).
    windows = np.lib.stride_tricks.sliding_window_view(audio_f32, ref_len)
    ref_buf = np.empty(ref_len, dtype=np.float32)
    tmp_frame = np.empty(frame_len, dtype=np.float32)
    eps = np.float32(1e-8)

    max_start = audio_f32.size - frame_len
    hop_idx = 0
    while (
        out_pos < target_len
        and 0.0 <= ana_pos_f <= max_start + 1.0
        and int(round(ana_pos_f)) <= max_start
    ):
        expected = int(round(ana_pos_f))
        low = max(0, expected - search_radius)
        high = min(max_start, expected + search_radius)

        best_pos = expected
        if high > low:
            inv_w = inv_w_steady if hop_idx >= 3 else inv_weights[hop_idx]
            np.multiply(out[out_pos : out_pos + ref_len], inv_w, out=ref_buf)
            ref_sq = float(np.dot(ref_buf, ref_buf))

            if ref_sq > 1e-12:
                ref_norm = np.float32(ref_sq**0.5)
                candidates = windows[low : high + 1 : 2]
                norms = window_norms[low : high + 1 : 2]
                dots = np.einsum("ij,j->i", candidates, ref_buf)
                scores = dots / (ref_norm * norms + eps)
                winner = int(scores.argmax())
                win_score = float(scores[winner])
                # Nearly equal scores can swap order under SIMD reductions.
                # Recheck close contenders in the original scan order.
                if np.count_nonzero(scores >= win_score - 2e-6) > 1:
                    contenders = np.flatnonzero(scores >= win_score - 2e-6)
                    best_score = -1.0
                    ref_norm_f = float(ref_norm)
                    for index in contenders:
                        idx_i = int(index)
                        score = float(np.dot(ref_buf, candidates[idx_i])) / (
                            ref_norm_f * float(norms[idx_i]) + 1e-8
                        )
                        if score > best_score:
                            best_score = score
                            best_pos = low + 2 * idx_i
                elif win_score > -1.0:
                    best_pos = low + 2 * winner

        np.multiply(audio_f32[best_pos : best_pos + frame_len], window, out=tmp_frame)
        out[out_pos : out_pos + frame_len] += tmp_frame
        weights[out_pos : out_pos + frame_len] += window

        out_pos += syn_hop
        ana_pos_f += syn_hop * speed
        hop_idx += 1

    final_len = min(target_len, out_pos + frame_len - syn_hop)
    result = out[:final_len] / np.maximum(weights[:final_len], 1e-6)
    return np.clip(result, -1.0, 1.0).astype(np.float32)


def adjust_speed_wsola(
    audio: np.ndarray,
    *,
    speed: float,
    sample_rate: int = SAMPLE_RATE,
) -> np.ndarray:
    """Adjust speech speed while preserving pitch via Hann-windowed WSOLA.

    Uses the GIL-released C99 / Apple Accelerate kernel when available for
    `audio_f32.size >= frame_len * 2`, falling back gracefully to pure NumPy.
    """
    if speed <= 0 or abs(speed - 1.0) <= 1e-3 or audio.size == 0:
        return audio

    frame_len = max(256, int(sample_rate * 0.04))  # 40 ms
    audio_f32 = np.ascontiguousarray(audio, dtype=np.float32).reshape(-1)
    accel = _wsola_accel
    if accel is not None and audio_f32.size >= frame_len * 2:
        syn_hop = frame_len // 4  # 10 ms (75% overlap)
        search_radius = max(32, frame_len // 8)  # 5 ms
        window = _wsola_hann_window(frame_len)
        speed_f = float(speed)
        target_len = max(frame_len, int(round(audio_f32.size / speed_f)))
        out_result = np.empty(target_len, dtype=np.float32)
        final_len = accel.wsola_stretch(
            audio_f32,
            window,
            speed_f,
            target_len,
            syn_hop,
            search_radius,
            out_result,
        )
        return out_result[:final_len]

    return _adjust_speed_wsola_numpy(audio_f32, speed=speed, sample_rate=sample_rate)


def encode_pcm_to_wav(audio: np.ndarray, *, sample_rate: int = SAMPLE_RATE) -> bytes:
    """Encode a 1D float32 numpy array into a mono 16-bit PCM WAV byte buffer."""
    # `np.clip` allocates a fresh float32 array without mutating read-only caller buffers.
    clipped = np.clip(np.asarray(audio, dtype=np.float32).reshape(-1), -1.0, 1.0)
    if clipped is audio or not clipped.flags.writeable:
        clipped = clipped.copy()
    clipped *= 32767.0
    pcm16 = np.rint(clipped, out=clipped).astype("<i2")
    pcm_bytes = pcm16.tobytes()
    data_size = len(pcm_bytes)

    # Why: Pack canonical 44-byte RIFF/WAVE PCM16 header directly via `struct.pack`
    # to avoid `io.BytesIO` + `wave.Wave_write` stream and object overhead per chunk.
    byte_rate = sample_rate * CHANNELS * SAMPLE_WIDTH_BYTES
    block_align = CHANNELS * SAMPLE_WIDTH_BYTES
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + data_size,
        b"WAVE",
        b"fmt ",
        16,
        1,
        CHANNELS,
        sample_rate,
        byte_rate,
        block_align,
        SAMPLE_WIDTH_BYTES * 8,
        b"data",
        data_size,
    )
    return header + pcm_bytes


# Module-level singleton instance and convenience functions.
tts_engine = PhononTTSEngine()


def cached_voice_names() -> list[str]:
    """List locally installed Phonon voice files, even with a pinned Hub revision."""
    names = {"default"}
    snapshots = _hf_hub_cache_dir() / "models--gradium--phonon-voices" / "snapshots"
    for catalog in snapshots.glob("*/voices.jsonl"):
        try:
            for line in catalog.read_text(encoding="utf-8").splitlines():
                try:
                    voice = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(voice, dict):
                    continue
                name, filename = voice.get("name"), voice.get("filename")
                if isinstance(name, str) and isinstance(filename, str) and (catalog.parent / filename).is_file():
                    names.add(name)
        except OSError:
            continue
    return sorted(names)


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
