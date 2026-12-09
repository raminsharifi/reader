"""FastAPI server for Browser Reader (Phonon TTS + Firecrawl OCR)."""

from __future__ import annotations

import asyncio
from typing import Any

from fastapi import FastAPI, HTTPException, Response
from fastapi.middleware.cors import CORSMiddleware
from pydantic import AliasChoices, BaseModel, Field

from app.config import get_settings
from app.firecrawl_ocr import (
    FirecrawlAPIError,
    FirecrawlConfigError,
    analyze_page_with_firecrawl,
    detect_ocr_engines,
    ocr_base64_image,
)
from app.text_chunker import DEFAULT_MAX_CHARS, chunk_text_for_speech, clean_text_for_speech
from app.tts_engine import (
    MAX_SPEED,
    MIN_SPEED,
    TTSUnavailableError,
    get_voices_payload,
    synthesize_wav,
    tts_engine,
)

app = FastAPI(
    title="Browser Reader Backend",
    description="Local TTS (gradium/phonon-31m-en) and Firecrawl/Vision OCR API for Browser Reader.",
    version="0.1.0",
)

# Allow Chrome extension origins and localhost development clients.
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_origin_regex=r"^(chrome-extension://.*|https?://(localhost|127\.0\.0\.1)(:\d+)?)$",
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


class TTSRequest(BaseModel):
    text: str = Field(..., description="Text to synthesize into WAV audio.")
    voice: str | None = Field(
        default=None,
        description="Phonon voice name or custom voice ID (defaults to Easton).",
    )
    lang: str | None = Field(
        default=None,
        description="Language code (defaults to 'en').",
    )
    speed: float = Field(
        default=1.0,
        ge=MIN_SPEED,
        le=MAX_SPEED,
        description="Playback speed multiplier (0.5 to 2.0).",
    )


class PageImageInput(BaseModel):
    src: str | None = None
    url: str | None = None
    alt: str | None = None
    ocr_text: str | None = None
    description: str | None = None


class PrepareReadingRequest(BaseModel):
    text: str = Field(default="", description="Raw page text or markdown to prepare for reading.")
    max_chars: int = Field(
        default=DEFAULT_MAX_CHARS,
        ge=40,
        le=1000,
        description="Maximum characters per speech chunk.",
    )
    include_image_descriptions: bool = Field(
        default=False,
        description="Whether to include image alt-text/OCR descriptions in chunks.",
    )
    image_descriptions: list[str] = Field(
        default_factory=list,
        description="Optional plain-text image descriptions to append when enabled.",
    )
    images: list[PageImageInput] = Field(
        default_factory=list,
        description="Optional image metadata extracted from the page DOM.",
    )


class AnalyzePageRequest(BaseModel):
    url: str = Field(..., description="HTTP(S) URL of the page to scrape via Firecrawl.")
    firecrawl_api_key: str | None = Field(
        default=None,
        description="Optional per-request Firecrawl API key override.",
    )
    include_image_descriptions: bool = Field(
        default=False,
        description="Whether to inline descriptive image alt text into reading chunks.",
    )
    max_chunk_chars: int = Field(
        default=DEFAULT_MAX_CHARS,
        ge=40,
        le=1000,
        description="Maximum characters per speech chunk.",
    )
    run_screenshot_ocr: bool = Field(
        default=False,
        description="Run local OCR on Firecrawl screenshot when returned as base64 data URI.",
    )


class OCRImageRequest(BaseModel):
    image_base64: str = Field(
        ...,
        validation_alias=AliasChoices("image_base64", "image", "data_url"),
        description="Base64-encoded image or data:image/...;base64,... URI.",
    )
    max_chunk_chars: int = Field(
        default=DEFAULT_MAX_CHARS,
        ge=40,
        le=1000,
        description="Maximum characters per speech chunk for extracted OCR text.",
    )


@app.get("/api/health")
async def health() -> dict[str, Any]:
    """Return backend health, offline Phonon TTS status, and Firecrawl/OCR availability."""
    settings = get_settings()
    settings.apply_offline_env()
    return {
        "status": "ok",
        "model": settings.phonon_model,
        "model_source": tts_engine.get_model_source(),
        "ptts_installed": tts_engine.is_ptts_installed(),
        "model_loaded": tts_engine.is_model_loaded,
        "offline_mode": settings.phonon_offline,
        "local_weights_ready": tts_engine.is_local_weights_ready(),
        "firecrawl_configured": settings.firecrawl_configured,
        "ocr_engines": detect_ocr_engines(),
    }


@app.get("/api/voices")
async def voices() -> dict[str, Any]:
    """Return recommended Phonon voices and default voice."""
    return get_voices_payload()


@app.post(
    "/api/tts",
    response_class=Response,
    responses={200: {"content": {"audio/wav": {}}}},
)
async def text_to_speech(request: TTSRequest) -> Response:
    """Synthesize speech with Phonon TTS and return a 24kHz mono 16-bit WAV file."""
    cleaned = request.text.strip()
    if not cleaned:
        raise HTTPException(status_code=400, detail="Text must not be empty.")

    settings = get_settings()
    voice = (request.voice or settings.phonon_voice or "Easton").strip() or "Easton"
    lang = (request.lang or settings.phonon_lang or "en").strip() or "en"

    try:
        wav_bytes = await asyncio.to_thread(
            synthesize_wav,
            cleaned,
            voice,
            lang,
            request.speed,
        )
    except TTSUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(status_code=500, detail=f"TTS synthesis failed: {exc}") from exc

    return Response(
        content=wav_bytes,
        media_type="audio/wav",
        headers={
            "Cache-Control": "no-store",
            "X-TTS-Voice": voice,
        },
    )


@app.post("/api/prepare-reading")
async def prepare_reading(request: PrepareReadingRequest) -> dict[str, Any]:
    """Clean and split page text/markdown into sentence-bounded speech chunks."""
    extra_descriptions: list[str] = []
    if request.include_image_descriptions:
        for desc in request.image_descriptions:
            if desc and desc.strip():
                extra_descriptions.append(desc.strip())
        for idx, img in enumerate(request.images):
            if img.description and img.description.strip():
                extra_descriptions.append(img.description.strip())
            elif img.ocr_text and img.ocr_text.strip():
                extra_descriptions.append(f"Text in image {idx + 1}: {img.ocr_text.strip()}")
            elif img.alt and img.alt.strip():
                extra_descriptions.append(f"Image {idx + 1}: {img.alt.strip()}")

    cleaned_text = clean_text_for_speech(
        request.text,
        include_image_alts=request.include_image_descriptions,
    )
    chunks = chunk_text_for_speech(
        request.text,
        max_chars=request.max_chars,
        include_image_alts=request.include_image_descriptions,
        extra_image_descriptions=extra_descriptions or None,
    )
    return {
        "chunks": chunks,
        "total_chunks": len(chunks),
        "cleaned_text": cleaned_text,
    }


@app.post("/api/analyze-page")
async def analyze_page(request: AnalyzePageRequest) -> dict[str, Any]:
    """Scrape a URL with Firecrawl and return reading text, chunks, and image insights."""
    url = request.url.strip()
    if not url or not (url.startswith("http://") or url.startswith("https://")):
        raise HTTPException(
            status_code=400,
            detail="URL must start with http:// or https://.",
        )

    try:
        return await analyze_page_with_firecrawl(
            url,
            firecrawl_api_key=request.firecrawl_api_key,
            include_image_descriptions=request.include_image_descriptions,
            max_chunk_chars=request.max_chunk_chars,
            run_screenshot_ocr=request.run_screenshot_ocr,
        )
    except FirecrawlConfigError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except FirecrawlAPIError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.post("/api/ocr-image")
async def ocr_image(request: OCRImageRequest) -> dict[str, Any]:
    """Run local macOS Vision / Tesseract OCR on a base64 image or data URI."""
    try:
        return await asyncio.to_thread(
            ocr_base64_image,
            request.image_base64,
            max_chunk_chars=request.max_chunk_chars,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


if __name__ == "__main__":
    import uvicorn

    cfg = get_settings()
    uvicorn.run("app.main:app", host=cfg.host, port=cfg.port, reload=False)
