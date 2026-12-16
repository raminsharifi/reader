"""Comprehensive tests for the Browser Reader FastAPI backend."""

from __future__ import annotations

import base64
import io
import types
import wave
from typing import Any
from unittest.mock import AsyncMock, MagicMock, patch

import httpx
import numpy as np
import pytest
from fastapi.testclient import TestClient

from app.config import reload_settings
from app.main import app
from app.text_chunker import chunk_text_for_speech, clean_text_for_speech
from app.tts_engine import SAMPLE_RATE, TTSUnavailableError, synthesize_wav, tts_engine


# 1x1 transparent PNG bytes for OCR endpoint tests.
TINY_PNG_BYTES = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)
TINY_PNG_B64 = base64.b64encode(TINY_PNG_BYTES).decode("ascii")


@pytest.fixture(autouse=True)
def reset_state(monkeypatch: pytest.MonkeyPatch, tmp_path) -> None:
    """Ensure clean settings, isolated HF cache, and unloaded TTS singleton around each test."""
    tts_engine.reset()
    monkeypatch.delenv("FIRECRAWL_API_KEY", raising=False)
    monkeypatch.delenv("PHONON_MODEL_DIR", raising=False)
    monkeypatch.delenv("PHONON_OFFLINE", raising=False)
    monkeypatch.delenv("HF_HUB_OFFLINE", raising=False)
    monkeypatch.delenv("TRANSFORMERS_OFFLINE", raising=False)
    monkeypatch.setenv("HF_HUB_CACHE", str(tmp_path / "empty-hf-cache"))
    reload_settings()
    yield
    tts_engine.reset()
    reload_settings()


@pytest.fixture
def client() -> TestClient:
    return TestClient(app)


class FakePhononTTS:
    """Fake ptts.TTS implementation yielding deterministic float32 PCM chunks."""

    init_calls: list[tuple[str, str, str]] = []
    stream_calls: list[tuple[str, str]] = []

    def __init__(self, model: str, *, lang: str = "en", quant: str = "q8") -> None:
        self.model = model
        self.lang = lang
        self.quant = quant
        FakePhononTTS.init_calls.append((model, lang, quant))

    def stream(self, text: str, *, voice: str = "Easton"):
        FakePhononTTS.stream_calls.append((text, voice))
        # Generate 0.5 seconds of a 440 Hz sine wave split into 3 float32 chunks.
        t = np.arange(SAMPLE_RATE // 2, dtype=np.float32) / SAMPLE_RATE
        sine = (0.35 * np.sin(2.0 * np.pi * 440.0 * t)).astype(np.float32)
        for part in np.array_split(sine, 3):
            yield part


def _make_fake_ptts_module() -> types.SimpleNamespace:
    FakePhononTTS.init_calls = []
    FakePhononTTS.stream_calls = []
    return types.SimpleNamespace(TTS=FakePhononTTS)


def _read_wav_metadata(wav_bytes: bytes) -> dict[str, int]:
    assert wav_bytes[:4] == b"RIFF"
    assert wav_bytes[8:12] == b"WAVE"
    with wave.open(io.BytesIO(wav_bytes), "rb") as wf:
        return {
            "channels": wf.getnchannels(),
            "sampwidth": wf.getsampwidth(),
            "framerate": wf.getframerate(),
            "nframes": wf.getnframes(),
        }


# ---------------------------------------------------------------------------
# Health & Voices & CORS
# ---------------------------------------------------------------------------


def test_health_endpoint(client: TestClient) -> None:
    resp = client.get(
        "/api/health",
        headers={"Origin": "chrome-extension://abcdefghijklmnopabcdefghijklmnop"},
    )
    assert resp.status_code == 200
    data = resp.json()
    assert data["status"] == "ok"
    assert data["model"] == "hf://gradium/phonon-31m-en"
    assert isinstance(data["ptts_installed"], bool)
    assert data["model_loaded"] is False
    assert data["offline_mode"] is True
    assert data["local_weights_ready"] is False
    assert data["firecrawl_configured"] is False
    assert "access-control-allow-origin" in resp.headers


def test_health_and_tts_support_offline_model_dir_and_hf_cache(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path,
) -> None:
    import os

    # 1. Local HF cache detection.
    hf_cache = tmp_path / "hf-cache"
    snapshot = hf_cache / "models--gradium--phonon-31m-en" / "snapshots" / "rev123"
    snapshot.mkdir(parents=True)
    (snapshot / "model.q8.safetensors").write_bytes(b"weights")
    monkeypatch.setenv("HF_HUB_CACHE", str(hf_cache))
    reload_settings()

    resp_cache = client.get("/api/health")
    assert resp_cache.status_code == 200
    assert resp_cache.json()["local_weights_ready"] is True
    assert resp_cache.json()["offline_mode"] is True
    assert os.environ.get("HF_HUB_OFFLINE") == "1"
    assert os.environ.get("TRANSFORMERS_OFFLINE") == "1"

    # 2. Explicit PHONON_MODEL_DIR overrides model source passed to ptts.TTS.
    local_dir = tmp_path / "local-phonon"
    local_dir.mkdir()
    (local_dir / "config.json").write_text("{}", encoding="utf-8")
    monkeypatch.setenv("PHONON_MODEL_DIR", str(local_dir))
    monkeypatch.setenv("PHONON_OFFLINE", "true")
    reload_settings()

    resp_dir = client.get("/api/health")
    assert resp_dir.status_code == 200
    assert resp_dir.json()["local_weights_ready"] is True
    assert resp_dir.json()["model_source"] == str(local_dir.resolve())

    fake_ptts = _make_fake_ptts_module()
    with patch("app.tts_engine._import_ptts", return_value=fake_ptts):
        tts_resp = client.post("/api/tts", json={"text": "Offline test on Mac."})
    assert tts_resp.status_code == 200
    assert FakePhononTTS.init_calls[0][0] == str(local_dir.resolve())


def test_offline_missing_weights_returns_actionable_503(client: TestClient) -> None:
    class OfflineErrorTTS:
        def __init__(self, *args, **kwargs):
            raise RuntimeError("LocalEntryNotFoundError: cannot reach hub while offline")

    fake_ptts = types.SimpleNamespace(TTS=OfflineErrorTTS)
    with patch("app.tts_engine._import_ptts", return_value=fake_ptts):
        resp = client.post("/api/tts", json={"text": "Need local weights."})
    assert resp.status_code == 503
    assert "prefetch_model.py" in resp.json()["detail"]


def test_prefetch_script_downloads_and_warms_up(tmp_path) -> None:
    from scripts.prefetch_model import prefetch_model

    fake_ptts = _make_fake_ptts_module()
    fake_hf = MagicMock()
    dest = tmp_path / "downloaded-phonon"
    fake_hf.snapshot_download.return_value = str(dest)

    def _fake_import(name: str):
        if name == "huggingface_hub":
            return fake_hf
        if name == "ptts":
            return fake_ptts
        raise ImportError(name)

    with patch("scripts.prefetch_model.importlib.import_module", side_effect=_fake_import):
        result = prefetch_model(
            model="hf://gradium/phonon-31m-en",
            lang="en",
            quant="q8",
            voice="Easton",
            output_dir=str(dest),
        )

    assert str(result) == str(dest)
    fake_hf.snapshot_download.assert_called_once_with(
        repo_id="gradium/phonon-31m-en",
        local_dir=str(dest.resolve()),
    )
    assert FakePhononTTS.init_calls == [(str(dest), "en", "q8")]
    assert FakePhononTTS.stream_calls == [("Browser Reader offline voice check.", "Easton")]


def test_health_reflects_firecrawl_env(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("FIRECRAWL_API_KEY", "fc-test-key")
    reload_settings()

    resp = client.get("/api/health")
    assert resp.status_code == 200
    assert resp.json()["firecrawl_configured"] is True


def test_voices_endpoint(client: TestClient) -> None:
    resp = client.get("/api/voices")
    assert resp.status_code == 200
    data = resp.json()
    assert data["default_voice"] == "Easton"
    assert data["allow_custom"] is True
    voice_ids = [v["id"] for v in data["voices"]]
    assert "Easton" in voice_ids


def test_extension_model_catalog_and_explicit_synthesis(client: TestClient, tmp_path) -> None:
    cache = tmp_path / "empty-hf-cache"
    repo = cache / "models--example--local-speech"
    revision = "a" * 40
    snapshot = repo / "snapshots" / revision
    snapshot.mkdir(parents=True)
    (repo / "refs").mkdir()
    (repo / "refs/main").write_text(revision)
    (snapshot / "config.json").write_text('{"model_type":"gradium_phonon_tts"}')
    voices = cache / "models--gradium--phonon-voices/snapshots/pinned"
    voices.mkdir(parents=True)
    (voices / "voices.jsonl").write_text(
        '{"name":"Easton","filename":"one.safetensors"}\n{"name":"Missing","filename":"missing.safetensors"}'
    )
    (voices / "one.safetensors").touch()
    initial = client.get("/api/voices").json()["models"]
    assert len(initial) == 1
    assert initial[0]["voices"] == ["Easton", "default"]
    (snapshot / "model.q8.gguf").touch()
    models = client.get("/api/voices").json()["models"]
    assert [m["id"] for m in models] == ["gradium/phonon-31m-en", "example/local-speech"]
    assert all("path" not in item for item in models)
    body = {"model": models[1]["id"], "text": "A short paragraph.", "voice": "custom"}
    with patch("app.main.synthesize_cached", return_value=b"audio") as render:
        assert client.post("/api/tts", json=body).content == b"audio"
        assert render.call_args.args[:4] == ("A short paragraph.", "custom", "en", 1.0)
        assert render.call_args.args[4].repo == body["model"]


def test_extension_unknown_model_never_falls_back_or_downloads(client: TestClient) -> None:
    with patch("app.main.synthesize_wav") as default, patch("app.speech_models.prepare_model") as prepare:
        for model in ("unknown/missing", "../private", "https://example.org/model"):
            assert client.post("/api/tts", json={"text": "Private", "model": model}).status_code == 404
        default.assert_not_called()
        prepare.assert_not_called()
    assert "access-control-allow-origin" not in client.get(
        "/api/voices", headers={"Origin": "https://example.org"}
    ).headers


# ---------------------------------------------------------------------------
# Text Chunker & Prepare Reading
# ---------------------------------------------------------------------------


def test_clean_and_chunk_markdown_strips_urls_and_syntax() -> None:
    markdown = """
    # Welcome to **Browser Reader**

    Read articles cleanly at https://example.com/very/long/url?a=1&b=2 with [Gradio Docs](https://gradium.ai).
    ![Diagram of neural speech synthesis](https://cdn.example.com/diagram.png)

    Dr. Smith noted that version 3.14 works great! Does it handle abbreviations like e.g. this? Yes, it does.
    """
    cleaned = clean_text_for_speech(markdown)
    assert "https://" not in cleaned
    assert "**" not in cleaned
    assert "#" not in cleaned
    assert "Gradio Docs" in cleaned
    assert "Diagram of neural speech synthesis" not in cleaned

    cleaned_with_alts = clean_text_for_speech(markdown, include_image_alts=True)
    assert "Image: Diagram of neural speech synthesis." in cleaned_with_alts

    chunks = chunk_text_for_speech(markdown, max_chars=120)
    assert len(chunks) >= 2
    for idx, chunk in enumerate(chunks):
        assert chunk["index"] == idx
        assert len(chunk["text"]) <= 120
    # Abbreviation should not cause a broken split after "Dr."
    combined = " ".join(c["text"] for c in chunks)
    assert "Dr. Smith" in combined
    assert "3.14" in combined


def test_chunk_oversized_sentence_respects_max_chars() -> None:
    long_sentence = (
        "This is an unusually long sentence without terminal punctuation, "
        "filled with multiple descriptive clauses, intended to verify that the "
        "chunker splits gracefully at clause or word boundaries rather than "
        "producing giant strings that overwhelm the TTS engine during streaming playback."
    )
    chunks = chunk_text_for_speech(long_sentence, max_chars=90)
    assert len(chunks) >= 3
    assert all(len(c["text"]) <= 90 for c in chunks)


def test_prepare_reading_endpoint_with_images(client: TestClient) -> None:
    resp = client.post(
        "/api/prepare-reading",
        json={
            "text": "## Overview\nFirst sentence here. Second sentence follows cleanly.",
            "max_chars": 280,
            "include_image_descriptions": True,
            "images": [
                {"src": "https://example.com/chart.png", "alt": "Quarterly revenue chart"}
            ],
        },
    )
    assert resp.status_code == 200
    data = resp.json()
    assert data["total_chunks"] == len(data["chunks"])
    assert data["total_chunks"] >= 2
    assert any("Quarterly revenue chart" in c["text"] for c in data["chunks"])


# ---------------------------------------------------------------------------
# Phonon TTS Engine & /api/tts
# ---------------------------------------------------------------------------


def test_synthesize_wav_handles_empty_text_without_loading_model() -> None:
    with patch("app.tts_engine._import_ptts") as mock_import:
        wav_bytes = synthesize_wav("   \n\t  ")
    mock_import.assert_not_called()
    assert tts_engine.is_model_loaded is False

    meta = _read_wav_metadata(wav_bytes)
    assert meta["channels"] == 1
    assert meta["sampwidth"] == 2
    assert meta["framerate"] == SAMPLE_RATE
    assert meta["nframes"] > 0


def test_tts_endpoint_streams_valid_wav_and_caches_singleton(client: TestClient) -> None:
    fake_ptts = _make_fake_ptts_module()

    with patch("app.tts_engine._import_ptts", return_value=fake_ptts):
        assert tts_engine.is_model_loaded is False

        resp1 = client.post(
            "/api/tts",
            json={"text": "Hello from Phonon.", "voice": "Easton", "speed": 1.0},
        )
        assert resp1.status_code == 200
        assert resp1.headers["content-type"] == "audio/wav"
        meta1 = _read_wav_metadata(resp1.content)
        assert meta1 == {
            "channels": 1,
            "sampwidth": 2,
            "framerate": 24000,
            "nframes": SAMPLE_RATE // 2,
        }
        assert tts_engine.is_model_loaded is True

        # Second call with a custom voice and faster speed reuses singleton.
        resp2 = client.post(
            "/api/tts",
            json={"text": "Faster playback test.", "voice": "custom-narrator-9", "speed": 1.5},
        )
        assert resp2.status_code == 200
        meta2 = _read_wav_metadata(resp2.content)
        assert meta2["framerate"] == 24000
        assert meta2["channels"] == 1
        assert meta2["sampwidth"] == 2
        assert meta2["nframes"] < meta1["nframes"]

    assert len(FakePhononTTS.init_calls) == 1
    assert FakePhononTTS.init_calls[0] == ("hf://gradium/phonon-31m-en", "en", "q8")
    assert FakePhononTTS.stream_calls == [
        ("Hello from Phonon.", "Easton"),
        ("Faster playback test.", "custom-narrator-9"),
    ]


def test_tts_endpoint_supports_context_manager_stream_protocol(client: TestClient) -> None:
    """Verify official ptts API (`with tts.stream(...) as audio:` with audio.sample_rate)."""
    entered = False
    exited = False

    class ContextManagedStream:
        sample_rate = 24000

        def __enter__(self):
            nonlocal entered
            entered = True
            return self

        def __exit__(self, exc_type, exc, tb):
            nonlocal exited
            exited = True
            return False

        def __iter__(self):
            yield np.full(1200, 0.1, dtype=np.float32)
            yield np.full(1200, -0.1, dtype=np.float32)

    class ContextTTS:
        def __init__(self, model: str, lang: str = "en", quant: str = "q8") -> None:
            self.model = model

        def stream(self, text: str, voice: str = "Easton"):
            return ContextManagedStream()

    fake_ptts = types.SimpleNamespace(TTS=ContextTTS)
    with patch("app.tts_engine._import_ptts", return_value=fake_ptts):
        resp = client.post("/api/tts", json={"text": "Context manager test.", "voice": "Easton"})

    assert resp.status_code == 200
    assert entered is True
    assert exited is True
    meta = _read_wav_metadata(resp.content)
    assert meta == {"channels": 1, "sampwidth": 2, "framerate": 24000, "nframes": 2400}


def test_tts_endpoint_rejects_empty_text_and_handles_missing_ptts(client: TestClient) -> None:
    empty_resp = client.post("/api/tts", json={"text": "   "})
    assert empty_resp.status_code == 400

    with patch(
        "app.tts_engine._import_ptts",
        side_effect=TTSUnavailableError("ptts not installed"),
    ):
        missing_resp = client.post("/api/tts", json={"text": "Hello world"})
    assert missing_resp.status_code == 503
    assert "ptts" in missing_resp.json()["detail"].lower()


# ---------------------------------------------------------------------------
# Firecrawl Analyzer & /api/analyze-page
# ---------------------------------------------------------------------------


def test_analyze_page_with_mocked_firecrawl(client: TestClient) -> None:
    sample_markdown = (
        "# Exploring Space\n\n"
        "The James Webb Space Telescope captures infrared light.\n\n"
        "![Deep field galaxy cluster captured in infrared](https://img.example.com/webb.jpg)\n\n"
        "![](https://img.example.com/unlabeled-chart.png)\n\n"
        "![image](https://img.example.com/generic-banner.webp)\n"
    )
    firecrawl_payload = {
        "success": True,
        "data": {
            "markdown": sample_markdown,
            "screenshot": "https://storage.firecrawl.dev/screenshots/page-123.png",
            "links": [
                "https://example.com/about",
                "https://img.example.com/extra-diagram.png",
            ],
            "metadata": {"title": "Exploring Space"},
        },
    }

    mock_response = httpx.Response(
        status_code=200,
        json=firecrawl_payload,
        request=httpx.Request("POST", "https://api.firecrawl.dev/v1/scrape"),
    )

    mock_client = MagicMock()
    mock_client.__aenter__ = AsyncMock(return_value=mock_client)
    mock_client.__aexit__ = AsyncMock(return_value=None)
    mock_client.post = AsyncMock(return_value=mock_response)

    with patch("app.firecrawl_ocr.httpx.AsyncClient", return_value=mock_client):
        resp = client.post(
            "/api/analyze-page",
            json={
                "url": "https://example.com/space",
                "firecrawl_api_key": "fc-override-key",
                "include_image_descriptions": True,
            },
        )

    assert resp.status_code == 200
    data = resp.json()
    assert data["title"] == "Exploring Space"
    assert data["has_images"] is True
    assert data["image_count"] == 4
    assert data["descriptive_alt_count"] == 1
    assert data["generic_alt_count"] == 1
    assert data["missing_alt_count"] == 2
    assert data["has_screenshot"] is True
    assert data["screenshot_url"] == "https://storage.firecrawl.dev/screenshots/page-123.png"
    assert "Found 4 images" in data["visual_summary"]
    assert "Deep field galaxy cluster captured in infrared" in data["reading_text"]
    assert len(data["chunks"]) >= 1

    # Verify outbound Firecrawl API call shape.
    mock_client.post.assert_awaited_once()
    call_args, call_kwargs = mock_client.post.call_args
    assert call_args[0] == "https://api.firecrawl.dev/v1/scrape"
    assert call_kwargs["headers"]["Authorization"] == "Bearer fc-override-key"
    assert call_kwargs["json"] == {
        "url": "https://example.com/space",
        "formats": ["markdown", "screenshot", "links"],
    }


def test_analyze_page_requires_api_key_and_valid_url(client: TestClient) -> None:
    bad_url_resp = client.post("/api/analyze-page", json={"url": "chrome://settings"})
    assert bad_url_resp.status_code == 400

    no_key_resp = client.post("/api/analyze-page", json={"url": "https://example.com"})
    assert no_key_resp.status_code == 400
    assert "FIRECRAWL_API_KEY" in no_key_resp.json()["detail"]


# ---------------------------------------------------------------------------
# Local OCR & /api/ocr-image
# ---------------------------------------------------------------------------


def test_ocr_image_endpoint_success_with_mocked_vision(client: TestClient) -> None:
    with (
        patch("app.firecrawl_ocr.detect_ocr_engines", return_value=["macos_vision"]),
        patch(
            "app.firecrawl_ocr._run_macos_vision_ocr",
            return_value=["Quarterly Revenue", "Up 24% year over year."],
        ),
    ):
        resp = client.post(
            "/api/ocr-image",
            json={"image_base64": f"data:image/png;base64,{TINY_PNG_B64}"},
        )

    assert resp.status_code == 200
    data = resp.json()
    assert data["success"] is True
    assert data["available"] is True
    assert data["engine"] == "macos_vision"
    assert data["lines"] == ["Quarterly Revenue", "Up 24% year over year."]
    assert "Quarterly Revenue" in data["text"]
    assert len(data["chunks"]) >= 1


def test_ocr_image_endpoint_handles_unavailable_engines(client: TestClient) -> None:
    with patch("app.firecrawl_ocr.detect_ocr_engines", return_value=[]):
        resp = client.post(
            "/api/ocr-image",
            json={"image": TINY_PNG_B64},
        )

    assert resp.status_code == 200
    data = resp.json()
    assert data["success"] is False
    assert data["available"] is False
    assert data["engine"] == "none"
    assert data["chunks"] == []
    assert "unavailable" in data["message"].lower()


def test_ocr_image_endpoint_rejects_invalid_base64(client: TestClient) -> None:
    resp = client.post("/api/ocr-image", json={"image_base64": "not-valid-base64!!!"})
    assert resp.status_code == 400
