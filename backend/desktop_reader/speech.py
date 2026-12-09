"""Route narration to the local speech engine or the configured private server."""

from __future__ import annotations

import io
import wave
from dataclasses import asdict, dataclass
from urllib.parse import urlsplit, urlunsplit

import httpx
import numpy as np

from app.speech_models import SpeechModel, SpeechModelError, prepare_model, synthesize_model
from app.tts_engine import adjust_speed_wsola, encode_pcm_to_wav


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
    try:
        return httpx.request(
            "GET" if payload is None else "POST", backend + route, json=payload, params=params,
            timeout=httpx.Timeout(timeout, connect=8), follow_redirects=False, trust_env=False,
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


def _native_audio(backend: str, model: str, text: str, voice: str, speed: float) -> bytes:
    payload = {"model": model, "input": text, "response_format": "wav"}
    if voice and voice != "default":
        payload["voice"] = voice
    content = _check(_request(backend, "/v1/audio/speech", payload=payload, timeout=180)).content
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


def _configure_native(backend: str, repo: str) -> dict:
    models = list_speech_models(backend)
    if not models:
        raise SpeechModelError("The audio.cpp server has no offline TTS models configured.")
    if repo and repo not in models:
        raise SpeechModelError(f"{repo} is unavailable on this server. Use List server models to see its TTS models.")
    repo = repo or models[0]
    health = _json(_request(backend, "/health"))
    if not isinstance(health.get("backend"), str) or not health["backend"]:
        raise SpeechModelError("The audio.cpp server did not report its compute backend.")
    _native_audio(backend, repo, "Ready to read.", "default", 1.0)
    voices = _json(_request(backend, "/v1/audio/voices", params={"model": repo})).get("voices", [])
    if not isinstance(voices, list):
        raise SpeechModelError("The audio.cpp server returned an invalid voice list.")
    return {
        "repo": repo, "engine": "audio.cpp", "device": health["backend"],
        "revision": str(health.get("version", "")),
        "voices": ["default", *(voice for voice in voices if isinstance(voice, str))],
    }


def configure_speech(backend: str, repo: str) -> dict:
    backend = normalize_backend(backend)
    repo = repo.strip()
    if backend:
        response = _request(backend, "/api/speech/model", payload={"repo": repo}, timeout=1800)
        model = _configure_native(backend, repo) if response.status_code == 404 else _json(response)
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

    @classmethod
    def from_request(cls, args: dict) -> SpeechTarget:
        settings = args.get("model") or {}
        backend = normalize_backend(args.get("backend", ""))
        if backend:
            return cls(backend, settings.get("repo", ""), settings.get("revision", ""),
                       engine=settings.get("engine", ""))
        return cls(local_model=SpeechModel.from_dict(settings) if settings else None)

    def synthesize(self, text: str, voice: str, lang: str, speed: float) -> bytes:
        if not self.backend:
            return synthesize_model(text, voice, lang, speed, self.local_model)
        if self.engine == "audio.cpp":
            return _native_audio(self.backend, self.repo, text, voice, speed)
        response = _request(self.backend, "/api/speech/tts", payload={
            "repo": self.repo, "text": text, "voice": voice, "lang": lang, "speed": speed,
        }, timeout=180)
        if response.status_code == 404:
            raise SpeechModelError("The speech API has changed. Reapply your model and backend in Model…")
        _check(response)
        if not response.content.startswith(b"RIFF") or response.content[8:12] != b"WAVE":
            raise SpeechModelError("The speech backend returned an invalid WAV file.")
        return response.content
