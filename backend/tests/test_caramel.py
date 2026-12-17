"""The Caramel catalog and API contract, without requiring Apple hardware or the Hub."""

import io
import wave
from pathlib import Path

import numpy as np
import pytest
from fastapi.testclient import TestClient

from app import caramel2, main, speech_models, speech_server


@pytest.fixture
def snapshot(tmp_path, monkeypatch):
    monkeypatch.setenv("HF_HUB_CACHE", str(tmp_path))
    monkeypatch.setattr(speech_models.get_settings(), "reader_tts_device", "auto")
    monkeypatch.setattr(caramel2, "supported", lambda: True)
    monkeypatch.setattr(caramel2, "ASSETS", dict.fromkeys(caramel2.ASSETS, 1))
    path = Path(speech_models.caramel_model().path)
    path.mkdir(parents=True)
    for name in caramel2.ASSETS:
        (path / name).write_bytes(b"x")
    return path


def test_caramel_catalog_requires_complete_pinned_model_and_supported_device(snapshot, monkeypatch):
    assert speech_models.cached_reader_models()[caramel2.REPO].voices == caramel2.VOICES
    monkeypatch.setattr(caramel2, "supported", lambda: False)
    assert not speech_models.cached_reader_models()
    monkeypatch.setattr(caramel2, "supported", lambda: True)
    (snapshot / "voices.safetensors").unlink()
    assert not speech_models.cached_reader_models()
    (snapshot / "voices.safetensors").touch()
    assert not speech_models.cached_reader_models()


def test_caramel_install_pins_assets_and_probes_speech(snapshot, monkeypatch):
    (snapshot / "model.safetensors").unlink()
    calls = []

    def download(**kwargs):
        assert kwargs["repo_id"] == caramel2.REPO
        assert kwargs["revision"] == caramel2.REVISION
        assert set(kwargs["allow_patterns"]) == {*caramel2.ASSETS, "LICENSE", "NOTICE"}
        (snapshot / "model.safetensors").write_bytes(b"x")
        calls.append("download")

    monkeypatch.setattr("huggingface_hub.snapshot_download", download)
    monkeypatch.setattr(caramel2, "_render", lambda path, text, voice: calls.append(voice) or np.ones(64))
    assert speech_models._download_and_check(caramel2.REPO).engine == "mlx"
    assert speech_models.prepare_caramel().device == "metal"
    assert calls == ["download", caramel2.VOICES[0], caramel2.VOICES[0]]


def test_caramel_extension_and_private_server(snapshot, monkeypatch):
    rendered = []

    def render(path, text, voice):
        assert path == snapshot
        rendered.append(voice)
        return np.sin(np.arange(4800, dtype=np.float32) / 10)

    monkeypatch.setattr(caramel2, "_render", render)
    with TestClient(main.app) as client:
        models = client.get("/api/voices").json()["models"]
        choice = next(item for item in models if item["id"] == caramel2.REPO)
        assert choice["voices"] == list(caramel2.VOICES)
        assert choice["default_voice"] == caramel2.VOICES[0]
        response = client.post("/api/tts", json={"model": caramel2.REPO, "text": "Hello."})
        assert response.headers["X-TTS-Voice"] == rendered[-1] == caramel2.VOICES[0]

    with TestClient(speech_server.caramel_server()) as client:
        assert client.get("/health").json()["backend"] == "metal"
        assert client.get("/v1/models").json()["data"] == [
            {"id": caramel2.REPO, "task": "tts", "mode": "offline"}
        ]
        model = client.post("/api/speech/model", json={"repo": "https://huggingface.co/" + caramel2.REPO}).json()
        assert model["voices"] == list(caramel2.VOICES) and "path" not in model
        assert client.post("/api/speech/model", json={"repo": "other/model"}).status_code == 400
        args = {"text": "Chapter one.", "voice": caramel2.VOICES[1]}
        assert client.post("/api/speech/tts", json=dict(args, repo="other/model")).status_code == 400
        assert client.post("/api/speech/tts", json=dict(args, voice="invalid")).status_code == 422
        response = client.post("/api/speech/tts", json=args)
        assert rendered[-1] == caramel2.VOICES[1]
        with wave.open(io.BytesIO(response.content)) as wav:
            assert (wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) == (48000, 1, 2)


def test_mac_desktop_initializes_caramel_and_retains_voice_and_explicit_reset(snapshot, tmp_path, monkeypatch):
    from desktop_reader import worker
    from desktop_reader.library_store import LibraryStore

    library = LibraryStore(tmp_path / "desktop.json")
    monkeypatch.setenv("PHONON_DEFAULT_SPEECH_MODEL", caramel2.REPO)
    monkeypatch.setattr(worker, "detect_ocr_engines", lambda: [])
    monkeypatch.setattr(worker, "has_local_weights", lambda: False)
    reader = worker.DocumentService(library)

    initial = reader.execute("init", {})
    assert initial["preferences"]["theme"] == "light"
    assert initial["preferences"]["speech_model"]["repo"] == caramel2.REPO
    assert initial["preferences"]["speech_model_voice"] == "default"
    assert initial["selected_model_cached"]
    reader.execute("preferences", {"speech_model_voice": caramel2.VOICES[1]})
    persisted = worker.DocumentService(LibraryStore(library.storage_path)).execute("init", {})["preferences"]
    assert persisted["speech_model_voice"] == caramel2.VOICES[1]
    assert persisted["speech_model"]["repo"] == caramel2.REPO

    reader.execute("configure_speech", {"backend": "", "repo": ""})
    assert reader.execute("init", {})["preferences"]["speech_model"] == {}
