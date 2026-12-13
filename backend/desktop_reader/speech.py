"""Route narration to the local speech engine or the configured private server."""

from __future__ import annotations

import io
import json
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


def list_speech_catalog(backend: str) -> list[dict]:
    registered = {model_id: {"id": model_id, "name": model_id, "installed": True}
                  for model_id in list_speech_models(backend)}
    response = _request(normalize_backend(backend), "/v1/ui/models/package-sizes")
    if response.status_code in {403, 404}:
        return list(registered.values())
    names = _package_names()
    entries = _json(response).get("data")
    if not isinstance(entries, list):
        raise SpeechModelError("The speech server returned an invalid package catalog.")
    packages = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        package = entry.get("id")
        if isinstance(package, str) and package in names and entry.get("load_target"):
            registered.pop(package, None)
            packages.append({"id": package, "name": names[package], "installed": entry.get("installed") is True})
    return [*registered.values(), *sorted(packages, key=lambda item: item["name"].casefold())]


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
