"""Speech-only API for the native reader over a private network."""

from __future__ import annotations

import asyncio

from fastapi import FastAPI, HTTPException, Response
from pydantic import BaseModel, Field

from app.config import get_settings
from app.speech_models import (
    SpeechModel, SpeechModelError, normalize_repo, prepare_caramel, prepare_model, synthesize_model,
)
from app.tts_engine import MAX_SPEED, MIN_SPEED, singleflight_lru

app = FastAPI(title="Phonon Reader Speech Server")
_prepare_lock = asyncio.Lock()
_models: dict[str, SpeechModel] = {}


class ModelRequest(BaseModel):
    repo: str = Field(default="", max_length=256)


class SpeechRequest(ModelRequest):
    text: str = Field(max_length=4000)
    voice: str = Field(default="default", max_length=128)
    lang: str = Field(default="en", max_length=24)
    speed: float = Field(default=1.0, ge=MIN_SPEED, le=MAX_SPEED)


async def selected_model(repo: str) -> SpeechModel:
    try:
        repo = normalize_repo(repo or get_settings().reader_tts_model)
        cached = _models.get(repo)
        if cached is not None and cached.available():
            return cached
        async with _prepare_lock:
            cached = _models.get(repo)
            if cached is None or not cached.available():
                prepared = await asyncio.to_thread(prepare_model, repo)
                if cached is None and len(_models) >= 8:
                    del _models[next(iter(_models))]
                _models[repo] = prepared
            return _models[repo]
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except SpeechModelError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


# Thread-safe singleflight LRU so concurrent `/api/speech/tts` threads requesting
# identical `(text, voice, lang, speed, model)` coalesce onto one synthesis pass.
@singleflight_lru(maxsize=64)
def _wave(text: str, voice: str, lang: str, speed: float, model: SpeechModel) -> bytes:
    return synthesize_model(text, voice, lang, speed, model)


@app.get("/api/speech/status")
async def status() -> dict:
    settings = get_settings()
    return {
        "default_model": settings.reader_tts_model, "requested_device": settings.reader_tts_device,
        "loaded_models": [model.public_info() for model in _models.values()],
    }


@app.post("/api/speech/model")
async def load_model(request: ModelRequest) -> dict:
    return (await selected_model(request.repo)).public_info()


@app.post("/api/speech/tts", responses={200: {"content": {"audio/wav": {}}}})
async def speech(request: SpeechRequest) -> Response:
    return await _render(request)


async def _render(request: SpeechRequest, model: SpeechModel | None = None) -> Response:
    if not (text := request.text.strip()):
        raise HTTPException(status_code=400, detail="Text must not be empty.")
    if model is None:
        model = await selected_model(request.repo)
    try:
        get_settings().apply_offline_env()
        audio = await asyncio.to_thread(_wave, text, request.voice, request.lang, request.speed, model)
    except Exception as exc:
        raise HTTPException(status_code=422, detail=f"Speech synthesis failed: {exc}") from exc
    return Response(
        audio, media_type="audio/wav",
        headers={"Cache-Control": "no-store", "X-TTS-Model": model.repo, "X-TTS-Device": model.device},
    )


def caramel_server() -> FastAPI:
    """Serve a single verified model to existing Phonon clients, without remote installation."""
    model = prepare_caramel()
    server = FastAPI(title="Phonon Reader · Caramel 2")

    @server.get("/health")
    async def health() -> dict:
        return {"backend": model.device, "version": "caramel-2", "ui_management": False}

    @server.get("/v1/models")
    async def catalog() -> dict:
        return {"data": [{"id": model.repo, "task": "tts", "mode": "offline"}]}

    @server.post("/api/speech/model")
    async def select(request: ModelRequest) -> dict:
        try:
            if request.repo and normalize_repo(request.repo) != model.repo:
                raise ValueError(f"This server provides only {model.repo}.")
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return model.public_info()

    @server.post("/api/speech/tts")
    async def synthesize(request: SpeechRequest) -> Response:
        await select(request)
        return await _render(request, model)

    return server
