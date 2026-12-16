"""Route narration to the local speech engine or the configured private server."""

from __future__ import annotations

import io
import json
import re
import threading
import time
import wave
from dataclasses import asdict, dataclass
from functools import lru_cache
from importlib.resources import files
from typing import Callable
from urllib.parse import urlsplit, urlunsplit

import httpx
import numpy as np

from app.speech_models import SpeechModel, SpeechModelError, prepare_model, synthesize_model
from app.tts_engine import adjust_speed_wsola, encode_pcm_to_wav


ModelProgress = Callable[[str, int], None]
_DEFAULT_PACKAGE = "gradium_phonon_31m_en_q8_0"
_ACTIVE_INSTALL_STATES = {"queued", "running", "cancelling"}
_INSTALL_ROUTE = "/v1/ui/models/install"
_INSTALL_STATUS_ROUTE = "/v1/ui/models/install-status"

# Capture original top-level httpx entrypoints at import time so unit tests that
# monkeypatch `speech.httpx.request` / `post` / `get` intercept cleanly, while
# production narration reuses persistent TCP/TLS keep-alive sockets via `_SHARED_CLIENT`.
_ORIG_HTTPX_REQUEST = httpx.request
_ORIG_HTTPX_POST = httpx.post
_ORIG_HTTPX_GET = httpx.get
_HTTP_CLIENT_LOCK = threading.Lock()
_SHARED_CLIENT: httpx.Client | None = None


def _get_shared_client() -> httpx.Client:
    global _SHARED_CLIENT  # noqa: PLW0603
    client = _SHARED_CLIENT
    if client is not None and not client.is_closed:
        return client
    with _HTTP_CLIENT_LOCK:
        if _SHARED_CLIENT is None or _SHARED_CLIENT.is_closed:
            _SHARED_CLIENT = httpx.Client(
                follow_redirects=False,
                trust_env=False,
                limits=httpx.Limits(max_keepalive_connections=8, max_connections=16),
            )
        return _SHARED_CLIENT


def normalize_backend(value: str) -> str:
    value = value.strip()
    if not value:
        return ""
    try:
        url = urlsplit(value)
        url.port
    except ValueError as exc:
        raise ValueError("Enter an HTTP or HTTPS speech backend URL.") from exc
    if (url.scheme not in {"http", "https"} or not url.hostname or url.username is not None
            or url.query or url.fragment or any(character.isspace() for character in value)):
        raise ValueError("Enter a backend URL such as https://reader.example.ts.net.")
    return urlunsplit((url.scheme, url.netloc, url.path.rstrip("/"), "", ""))


def _request(backend: str, route: str, *, payload: dict | None = None, timeout: float = 15,
             params: dict | None = None) -> httpx.Response:
    method = "GET" if payload is None else "POST"
    url = backend + route
    req_timeout = httpx.Timeout(timeout, connect=8)
    try:
        if httpx.request is not _ORIG_HTTPX_REQUEST:
            return httpx.request(
                method, url, json=payload, params=params,
                timeout=req_timeout, follow_redirects=False, trust_env=False,
            )
        if payload is not None and httpx.post is not _ORIG_HTTPX_POST:
            return httpx.post(
                url, json=payload, params=params,
                timeout=req_timeout, follow_redirects=False, trust_env=False,
            )
        if payload is None and httpx.get is not _ORIG_HTTPX_GET:
            return httpx.get(
                url, params=params,
                timeout=req_timeout, follow_redirects=False, trust_env=False,
            )
        return _get_shared_client().request(
            method, url, json=payload, params=params, timeout=req_timeout,
        )
    except httpx.RequestError as exc:
        raise SpeechModelError(f"Could not reach the speech backend at {backend}: {exc}") from exc


def _check(response: httpx.Response) -> httpx.Response:
    if not response.is_success:
        try:
            body = response.json()
            error = body.get("error")
            detail = error.get("message") if isinstance(error, dict) else body.get("detail")
        except (ValueError, AttributeError):
            detail = None
        raise SpeechModelError(str(detail or f"The speech backend returned HTTP {response.status_code}."))
    return response


def _json(response: httpx.Response) -> dict:
    try:
        body = _check(response).json()
        if isinstance(body, dict):
            return body
    except ValueError:
        pass
    raise SpeechModelError("The speech backend returned an invalid model description.")


def list_speech_models(backend: str) -> list[str]:
    backend = normalize_backend(backend)
    if not backend:
        raise ValueError("Enter the speech server URL first.")
    response = _request(backend, "/v1/models")
    if response.status_code == 404:
        raise SpeechModelError("This server does not provide an audio.cpp model list.")
    entries = _json(response).get("data")
    if not isinstance(entries, list):
        raise SpeechModelError("The speech backend returned an invalid model list.")
    return [
        entry["id"] for entry in entries
        if isinstance(entry, dict) and entry.get("task") == "tts" and entry.get("mode") == "offline"
        and isinstance(entry.get("id"), str) and entry["id"]
    ]


@lru_cache(maxsize=1)
def _package_names() -> dict[str, str]:
    return json.loads(files("desktop_reader").joinpath("audio_cpp_catalog.json").read_text(encoding="utf-8"))


_MONTH_ABBR = ("", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
_EMBEDDED_YM_RE = re.compile(r"\b(202\d)-?(0[1-9]|1[0-2])")


def resolve_model_release_date(model_id: str, display_name: str = "") -> str:
    """Resolve human-readable release date (e.g. 'Nov 2025', 'Mar 2026') for a TTS model."""
    lower_id = model_id.strip().lower()
    if lower_id == "naklecha/caramel-2":
        return "Dec 2026"
    lower_name = display_name.strip().lower()
    match = _EMBEDDED_YM_RE.search(lower_id) or _EMBEDDED_YM_RE.search(lower_name)
    if match:
        return f"{_MONTH_ABBR[int(match.group(2))]} {int(match.group(1))}"

    rules: tuple[tuple[tuple[str, ...], tuple[int, int]], ...] = (
        (("vietneu_tts_v3", "vieneu_v3"), (2026, 7)),
        (("lfm3_audio",), (2026, 5)),
        (("fish_drama3", "irodori_tts_v4", "kitten_tts2", "kitten_tts_2", "minimax_h3"), (2026, 4)),
        (("voxtral_", "voxcpm2", "ming3_", "ming_3_0", "dots_tts"), (2026, 3)),
        (("audio8_tts", "confucius4_tts", "firered", "index_tts2_5", "kugelaudio", "miotts", "omnivoice",
          "pocket_tts_small", "supertonic_3", "voxmel_tts", "zonos3"), (2026, 2)),
        (("auk_", "fish_audio_s2", "inflect_micro", "kale_tts", "libra_tts", "moss_tts", "plapre_3",
          "qwen3_tts", "soprano_1_1", "sopro_v2"), (2026, 1)),
        (("cosyvoice3", "gigaedge_tts", "irodori_tts_500m", "irodori_tts_600m", "m5_tts", "pocket_tts"), (2025, 12)),
        (("gradium_phonon", "gradium/phonon", "dramabox", "echo_tts", "habibi_", "lfm2_audio",
          "neutts_2e", "voicetut_tts"), (2025, 11)),
        (("maya1", "reverb_tts", "sanotts_", "vevo2"), (2025, 10)),
        (("chatterbox_turbo", "index_tts2", "tiny_voca", "vibevoice", "voxcpm1"), (2025, 9)),
        (("kitten_tts_mini", "zipvoice", "zonos2"), (2025, 8)),
        (("breeze_tts_2", "higgs_audio"), (2025, 7)),
        (("magpie_tts",), (2025, 6)),
        (("chatterbox", "glm_tts"), (2025, 5)),
        (("outetts",), (2025, 4)),
        (("orpheus",), (2025, 3)),
        (("kokoro",), (2025, 1)),
        (("xtts",), (2023, 11)),
        (("piper_",), (2023, 9)),
        (("vocos_mel_24khz",), (2023, 6)),
        (("mms-tts",), (2023, 5)),
    )
    for prefixes, (year, month) in rules:
        if any(lower_id.startswith(p) or p in lower_id for p in prefixes):
            return f"{_MONTH_ABBR[month]} {year}"
    return "Dec 2025"


def estimate_model_size_mb(model_id: str, display_name: str = "", reported_bytes: int | None = None) -> int:
    if isinstance(reported_bytes, int) and reported_bytes >= 512 * 1024:
        return max(1, (reported_bytes + 524_288) // 1_048_576)

    lower_id = model_id.strip().lower()
    combined = f"{lower_id} {display_name.strip().lower()}"
    if lower_id == "naklecha/caramel-2":
        return 2280
    if "294k" in combined:
        params_m = 0.3
    elif lower_id.startswith("sanotts_") or any(t in combined for t in ("1.40m", "1.46m", "1.50m", "1.56m", "1.57m", "1.83m", "2.27m")):
        params_m = 2.0
    elif "_2m_" in combined or " 2m " in combined:
        params_m = 2.5
    elif "_7m_" in combined or " 7m " in combined:
        params_m = 7.5
    elif "18m" in combined:
        params_m = 18.0
    elif "31m" in combined or lower_id == "gradium/phonon-31m-en":
        params_m = 31.0
    elif "40m" in combined:
        params_m = 40.0
    elif "50m" in combined:
        params_m = 50.0
    elif "80m" in combined or "82m" in combined or "kokoro" in lower_id:
        params_m = 82.0
    elif "100m" in combined:
        params_m = 100.0
    elif "150m" in combined:
        params_m = 150.0
    elif "357m" in combined or "magpie" in lower_id:
        params_m = 357.0
    elif "7b" in combined:
        params_m = 7000.0
    elif "4b" in combined:
        params_m = 4000.0
    elif "2b" in combined:
        params_m = 2000.0
    elif "1.7b" in combined or "1_7b" in combined:
        params_m = 1700.0
    elif "1.5b" in combined or "1_5b" in combined:
        params_m = 1500.0
    elif " 1b " in combined or "_1b_" in combined:
        params_m = 1000.0
    elif any(t in combined for t in ("600m", "0.6b", "0_6b", "06b")):
        params_m = 600.0
    elif any(t in combined for t in ("500m", "0.5b", "0_5b")):
        params_m = 500.0
    elif lower_id.startswith("kitten_tts"):
        params_m = 42.0
    elif lower_id.startswith("pocket_tts"):
        params_m = 75.0
    elif lower_id.startswith("piper_") or "mms-tts" in lower_id:
        params_m = 36.0
    elif lower_id == "vocos_mel_24khz" or any(t in lower_id for t in ("tiny_voca", "inflect_micro", "kale_tts")):
        params_m = 28.0
    elif lower_id.startswith("fish_drama3_small"):
        params_m = 900.0
    elif lower_id.startswith(("fish_drama3", "minimax_h3")):
        params_m = 2800.0
    elif lower_id.startswith(("fish_audio_s2", "voxcpm2", "moss_tts", "firered", "zonos2")):
        params_m = 1100.0
    elif lower_id.startswith("xtts_v2"):
        params_m = 470.0
    else:
        params_m = 550.0

    if any(t in combined for t in ("iq3", "q2_", "q3_")):
        bpp = 0.48
    elif "q4" in combined or "ptq" in combined:
        bpp = 0.65
    elif "q8" in combined:
        bpp = 1.12
    elif "f16" in combined or "bf16" in combined:
        bpp = 2.05
    elif "f32" in combined or "fp32" in combined:
        bpp = 3.95
    else:
        bpp = 2.15

    overhead = 28.0 if params_m < 120.0 else 95.0
    return int(min(28000, max(12, round(params_m * bpp + overhead))))


def score_catalog_model(
    model_id: str,
    display_name: str,
    *,
    device_kind: str = "cuda",
    usable_memory_mb: int = 12288,
    reported_bytes: int | None = None,
) -> dict[str, int | str]:
    lower_id = model_id.strip().lower()
    lower_name = display_name.strip().lower()
    release_date = resolve_model_release_date(model_id, display_name)
    size_mb = estimate_model_size_mb(model_id, display_name, reported_bytes)

    if "rk3588" in lower_id or "rk3588" in lower_name or "rknn" in lower_name:
        if "rk3588" not in device_kind and "rknn" not in device_kind:
            return {"run_score": 15, "run_fit": "NPU Only", "release_date": release_date, "size_mb": size_mb}

    if lower_id in {"vocos_mel_24khz", "auk_vae_f32"}:
        return {"run_score": 58, "run_fit": "Vocoder", "release_date": release_date, "size_mb": size_mb}

    runtime_mb = size_mb * 1.28 + 180.0
    mem_ratio = runtime_mb / max(1024.0, float(usable_memory_mb))
    if mem_ratio > 1.05:
        low_score = int(min(34, max(12, round(34.0 - (mem_ratio - 1.05) * 22.0))))
        return {"run_score": low_score, "run_fit": "Low VRAM", "release_date": release_date, "size_mb": size_mb}

    is_gpu = device_kind in {"cuda", "metal", "mps", "rocm", "vulkan"}
    if is_gpu:
        base = (98.0 if size_mb <= 95 else 95.0 if size_mb <= 220 else 91.0 if size_mb <= 550
                else 88.0 if size_mb <= 950 else 83.0 if size_mb <= 1650 else 79.0 if size_mb <= 2600
                else 73.0 if size_mb <= 4600 else 63.0 if size_mb <= 7200 else 54.0)
    else:
        base = (92.0 if size_mb <= 95 else 87.0 if size_mb <= 220 else 78.0 if size_mb <= 550
                else 71.0 if size_mb <= 950 else 61.0 if size_mb <= 1650 else 52.0 if size_mb <= 2600 else 39.0)

    is_quant = any(q in lower_id for q in ("q8", "q4", "q3", "q2", "iq3", "ptq"))
    if "phonon_31m" in lower_id or lower_id == "gradium/phonon-31m-en" or any(k in lower_id for k in ("turbo", "flash", "nano")):
        base += 1.5
    if is_quant:
        base += 1.5 if is_gpu else 2.5
    if mem_ratio > 0.78:
        base -= (mem_ratio - 0.78) * 65.0 + 8.0
    elif mem_ratio > 0.55:
        base -= (mem_ratio - 0.55) * 32.0

    final_score = int(min(99, max(18, round(base))))
    run_fit = ("Instant" if final_score >= 93 else "Fast" if final_score >= 84
               else "Smooth" if final_score >= 75 else "Good" if final_score >= 62
               else "Heavy" if final_score >= 42 else "Low VRAM")
    return {"run_score": final_score, "run_fit": run_fit, "release_date": release_date, "size_mb": size_mb}


def list_speech_catalog(backend: str) -> list[dict]:
    norm_backend = normalize_backend(backend)
    raw_registered_ids = list_speech_models(norm_backend)
    names = _package_names()
    device_kind = "cuda"
    usable_memory_mb = 12288
    try:
        health_resp = _request(norm_backend, "/health", timeout=5)
        if health_resp.is_success:
            health_obj = health_resp.json()
            if isinstance(health_obj, dict):
                raw_dev = str(health_obj.get("backend") or "cuda").strip().lower()
                device_kind = raw_dev or "cuda"
                usable_memory_mb = 16384 if device_kind in {"metal", "mps"} else (12288 if device_kind == "cuda" else 8192)
                for k in ("vram_mb", "total_vram_mb", "memory_mb"):
                    val = health_obj.get(k)
                    if isinstance(val, int) and val >= 512:
                        usable_memory_mb = val
                        break
    except Exception:  # noqa: BLE001
        pass

    registered: dict[str, dict] = {}
    for model_id in raw_registered_ids:
        display_name = names.get(model_id, model_id)
        registered[model_id] = {
            "id": model_id,
            "name": display_name,
            "installed": True,
            **score_catalog_model(model_id, display_name, device_kind=device_kind, usable_memory_mb=usable_memory_mb),
        }

    response = _request(norm_backend, "/v1/ui/models/package-sizes")
    if response.status_code in {403, 404}:
        return sorted(
            registered.values(),
            key=lambda item: (not item["installed"], -int(item["run_score"]), str(item["name"]).casefold()),
        )
    entries = _json(response).get("data")
    if not isinstance(entries, list):
        raise SpeechModelError("The speech server returned an invalid package catalog.")
    all_items: list[dict] = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        package = entry.get("id")
        if isinstance(package, str) and package in names and entry.get("load_target"):
            was_registered = registered.pop(package, None) is not None
            installed = was_registered or (entry.get("installed") is True)
            rep_bytes = next(
                (entry[k] for k in ("total_bytes", "size_bytes", "download_bytes") if isinstance(entry.get(k), int) and entry[k] > 0),
                None,
            )
            all_items.append({
                "id": package,
                "name": names[package],
                "installed": installed,
                **score_catalog_model(
                    package,
                    names[package],
                    device_kind=device_kind,
                    usable_memory_mb=usable_memory_mb,
                    reported_bytes=rep_bytes,
                ),
            })
    all_items.extend(registered.values())
    return sorted(
        all_items,
        key=lambda item: (not item["installed"], -int(item["run_score"]), str(item["name"]).casefold()),
    )


def _register_package(backend: str, package: str) -> None:
    _check(_request(backend, "/v1/models/load", payload={
        "id": package, "package_id": package, "task": "tts", "mode": "offline",
    }, timeout=180))


def _prepare_package(backend: str, package: str, progress: ModelProgress | None) -> None:
    params = {"id": package}
    if progress:
        progress("downloading", -1)
    job = _json(_request(backend, _INSTALL_STATUS_ROUTE, params=params))
    if job.get("state") not in _ACTIVE_INSTALL_STATES:
        response = _request(backend, _INSTALL_ROUTE, payload=params)
        if response.status_code in {400, 409}:
            # Another reader may have started the same package since the initial check.
            job = _json(_request(backend, _INSTALL_STATUS_ROUTE, params=params))
            if job.get("state") not in _ACTIVE_INSTALL_STATES | {"complete"}:
                _check(response)
        else:
            job = _json(response)

    deadline = time.monotonic() + 7200
    while job.get("state") in _ACTIVE_INSTALL_STATES:
        if time.monotonic() >= deadline:
            raise SpeechModelError("The model download is still running. Select it again to reconnect.")
        percent = job.get("progress_percent")
        if progress and isinstance(percent, int) and 0 <= percent <= 100:
            progress("downloading", percent)
        time.sleep(0.75)
        job = _json(_request(backend, _INSTALL_STATUS_ROUTE, params=params))
    if job.get("state") != "complete":
        raise SpeechModelError(str(job.get("message") or "The model download did not complete."))
    if progress:
        progress("loading", -1)
    _register_package(backend, package)


def _native_audio(backend: str, model: str, text: str, voice: str, speed: float, *, managed: bool = False) -> bytes:
    payload = {"model": model, "input": text, "response_format": "wav"}
    if voice and voice != "default":
        payload["voice"] = voice
    response = _request(backend, "/v1/audio/speech", payload=payload, timeout=180)
    if managed and response.status_code in {400, 404} and model not in list_speech_models(backend):
        # Dynamic registrations disappear on restart. The package files are still on the server.
        _register_package(backend, model)
        response = _request(backend, "/v1/audio/speech", payload=payload, timeout=180)
    content = _check(response).content
    try:
        with wave.open(io.BytesIO(content), "rb") as source:
            channels = source.getnchannels()
            rate = source.getframerate()
            frames = source.readframes(source.getnframes())
            if not frames or source.getsampwidth() != 2 or len(frames) % (2 * channels):
                raise wave.Error("Expected non-empty PCM16 audio")
    except (wave.Error, EOFError) as exc:
        raise SpeechModelError("The speech backend returned an invalid WAV file.") from exc
    if channels == 1 and speed == 1.0:
        return content
    samples = np.frombuffer(frames, dtype="<i2").reshape(-1, channels).mean(axis=1, dtype=np.float32) / 32768.0
    return encode_pcm_to_wav(adjust_speed_wsola(samples, speed=speed, sample_rate=rate), sample_rate=rate)


def _configure_native(backend: str, repo: str, progress: ModelProgress | None) -> dict:
    models = list_speech_models(backend)
    health = _json(_request(backend, "/health"))
    if not isinstance(health.get("backend"), str) or not health["backend"]:
        raise SpeechModelError("The audio.cpp server did not report its compute backend.")
    repo = repo or (models[0] if models else _DEFAULT_PACKAGE)
    managed = health.get("ui_management") is True and repo in _package_names()
    if repo not in models:
        if not managed:
            raise SpeechModelError(f"{repo} is unavailable on this server. Use List server models to see its TTS models.")
        _prepare_package(backend, repo, progress)
    elif progress:
        progress("loading", -1)
    _native_audio(backend, repo, "Ready to read.", "default", 1.0)
    voices = _json(_request(backend, "/v1/audio/voices", params={"model": repo})).get("voices", [])
    if not isinstance(voices, list):
        raise SpeechModelError("The audio.cpp server returned an invalid voice list.")
    return {
        "repo": repo, "engine": "audio.cpp", "device": health["backend"],
        "revision": str(health.get("version", "")),
        "voices": ["default", *(voice for voice in voices if isinstance(voice, str))],
        "managed": managed,
    }


def configure_speech(backend: str, repo: str, progress: ModelProgress | None = None) -> dict:
    backend = normalize_backend(backend)
    repo = repo.strip()
    if backend:
        response = _request(backend, "/api/speech/model", payload={"repo": repo}, timeout=1800)
        model = _configure_native(backend, repo, progress) if response.status_code == 404 else _json(response)
        if not model.get("repo") or not model.get("device"):
            raise SpeechModelError("The speech backend returned an invalid model description.")
    elif repo:
        model = asdict(prepare_model(repo))
    else:
        model = {}
    return {"speech_backend": backend, "speech_model": model, "speech_model_voice": "default"}


@dataclass(frozen=True, slots=True)
class SpeechTarget:
    backend: str = ""
    repo: str = ""
    revision: str = ""
    local_model: SpeechModel | None = None
    engine: str = ""
    managed: bool = False

    @classmethod
    def from_request(cls, args: dict) -> SpeechTarget:
        settings = args.get("model") or {}
        backend = normalize_backend(args.get("backend", ""))
        if backend:
            return cls(backend, settings.get("repo", ""), settings.get("revision", ""),
                       engine=settings.get("engine", ""), managed=settings.get("managed") is True)
        return cls(local_model=SpeechModel.from_dict(settings) if settings else None)

    def synthesize(self, text: str, voice: str, lang: str, speed: float) -> bytes:
        if not self.backend:
            return synthesize_model(text, voice, lang, speed, self.local_model)
        if self.engine == "audio.cpp":
            return _native_audio(self.backend, self.repo, text, voice, speed, managed=self.managed)
        response = _request(self.backend, "/api/speech/tts", payload={
            "repo": self.repo, "text": text, "voice": voice, "lang": lang, "speed": speed,
        }, timeout=180)
        if response.status_code == 404:
            raise SpeechModelError("The speech API has changed. Reapply your model and backend in Model…")
        _check(response)
        if not response.content.startswith(b"RIFF") or response.content[8:12] != b"WAVE":
            raise SpeechModelError("The speech backend returned an invalid WAV file.")
        return response.content
