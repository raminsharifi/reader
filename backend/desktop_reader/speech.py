"""Route narration to the local speech engine or the configured private server."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from urllib.parse import urlsplit, urlunsplit

import httpx

from app.speech_models import SpeechModel, SpeechModelError, prepare_model, synthesize_model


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


def _post(backend: str, route: str, payload: dict, timeout: float) -> httpx.Response:
    try:
        response = httpx.post(
            backend + "/api/speech/" + route, json=payload,
            timeout=httpx.Timeout(timeout, connect=8), follow_redirects=False, trust_env=False,
        )
    except httpx.RequestError as exc:
        raise SpeechModelError(f"Could not reach the speech backend at {backend}: {exc}") from exc
    if not response.is_success:
        try:
            detail = response.json().get("detail")
        except (ValueError, AttributeError):
            detail = None
        if response.status_code == 404:
            raise SpeechModelError("This address does not expose the reader speech API. Check the backend URL.")
        raise SpeechModelError(str(detail or f"The speech backend returned HTTP {response.status_code}."))
    return response


def configure_speech(backend: str, repo: str) -> dict:
    backend = normalize_backend(backend)
    repo = repo.strip()
    if backend:
        try:
            model = _post(backend, "model", {"repo": repo}, 1800).json()
            if not isinstance(model, dict) or not model.get("repo") or not model.get("device"):
                raise ValueError("Missing model or device")
        except ValueError as exc:
            raise SpeechModelError("The speech backend returned an invalid model description.") from exc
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

    @classmethod
    def from_request(cls, args: dict) -> SpeechTarget:
        settings = args.get("model") or {}
        backend = normalize_backend(args.get("backend", ""))
        if backend:
            return cls(backend, settings.get("repo", ""), settings.get("revision", ""))
        return cls(local_model=SpeechModel.from_dict(settings) if settings else None)

    def synthesize(self, text: str, voice: str, lang: str, speed: float) -> bytes:
        if not self.backend:
            return synthesize_model(text, voice, lang, speed, self.local_model)
        response = _post(self.backend, "tts", {
            "repo": self.repo, "text": text, "voice": voice, "lang": lang, "speed": speed,
        }, 180)
        if not response.content.startswith(b"RIFF") or response.content[8:12] != b"WAVE":
            raise SpeechModelError("The speech backend returned an invalid WAV file.")
        return response.content
