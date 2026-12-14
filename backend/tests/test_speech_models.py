"""Coverage for Hugging Face selection and the private speech API."""

from __future__ import annotations

import sys
from types import SimpleNamespace

import httpx
import huggingface_hub
import numpy as np
import pytest
from fastapi.testclient import TestClient

from app import speech_models, speech_server
from app.speech_models import SpeechModel, SpeechModelError, normalize_repo
from app.tts_engine import encode_pcm_to_wav
from desktop_reader import speech
from desktop_reader.library_store import LibraryStore
from desktop_reader.worker import DocumentService, export_wav


@pytest.mark.parametrize("value", [
    " owner/model ", "hf://owner/model",
    "https://huggingface.co/owner/model?library=transformers",
])
def test_normalizes_huggingface_model_id(value):
    assert normalize_repo(value) == "owner/model"


@pytest.mark.parametrize("value", ["owner/model/extra", "../model", "http://elsewhere/owner/model", "owner/model@rev"])
def test_rejects_non_model_identifiers(value):
    with pytest.raises(ValueError, match="model ID"):
        normalize_repo(value)


def test_invalid_candidate_keeps_saved_speech_settings(tmp_path, monkeypatch):
    library = LibraryStore(tmp_path / "library.json")
    original = {"speech_backend": "", "speech_model": {"repo": "owner/old"}, "speech_model_voice": "default"}
    library.update_preferences(**original)
    service = DocumentService(library)

    def fail(_repo):
        raise SpeechModelError("Incompatible model")

    monkeypatch.setattr(speech, "prepare_model", fail)
    with pytest.raises(SpeechModelError, match="Incompatible model"):
        service.execute("configure_speech", {"backend": "", "repo": "owner/new"})
    assert {key: library.get_preferences()[key] for key in original} == original
    assert service.execute("configure_speech", {})["preferences"]["speech_model"] == {}


def test_managed_model_reuses_cached_weights_after_server_restart(monkeypatch):
    model = "kitten_tts_2_mini_f32"
    audio = encode_pcm_to_wav(np.ones(2400, dtype=np.float32))
    requests = []

    def forward(method, url, *, json, **_kwargs):
        route = url.removeprefix("https://reader.example.ts.net")
        requests.append((method, route))
        if route == "/v1/models":
            return httpx.Response(200, json={"data": []})
        if route == "/v1/models/load":
            assert json == {"id": model, "package_id": model, "task": "tts", "mode": "offline"}
            return httpx.Response(200, json={})
        assert route == "/v1/audio/speech"
        if len(requests) == 1:
            return httpx.Response(400, json={"error": {"message": f"unknown model id: {model}"}})
        return httpx.Response(200, content=audio)

    monkeypatch.setattr(speech.httpx, "request", forward)
    target = speech.SpeechTarget.from_request({
        "backend": "https://reader.example.ts.net",
        "model": {"repo": model, "engine": "audio.cpp", "managed": True},
    })
    assert target.synthesize("Continue reading.", "default", "en", 1.0) == audio
    assert requests == [
        ("POST", "/v1/audio/speech"), ("GET", "/v1/models"),
        ("POST", "/v1/models/load"), ("POST", "/v1/audio/speech"),
    ]


def test_remote_model_and_narration_use_server(tmp_path, monkeypatch):
    (tmp_path / "config.json").write_text("{}")
    (tmp_path / "model.q8.gguf").touch()
    prepared = SpeechModel("owner/model", "phonon", str(tmp_path), "cuda", "revision")
    model_loads = []
    prompts = []
    monkeypatch.setattr(speech_server, "_models", {})
    monkeypatch.setattr(speech_server, "get_settings", lambda: SimpleNamespace(
        reader_tts_device="cuda", reader_tts_model="owner/model", apply_offline_env=lambda: None,
    ))

    def prepare(repo):
        model_loads.append(repo)
        return prepared

    def synthesize(text, voice, lang, speed, model):
        prompts.append((text, voice, lang, speed, model))
        return encode_pcm_to_wav(np.zeros(2400, dtype=np.float32))

    monkeypatch.setattr(speech_server, "prepare_model", prepare)
    monkeypatch.setattr(speech_server, "synthesize_model", synthesize)
    speech_server._wave.cache_clear()
    with TestClient(speech_server.app) as client:
        def forward(method, url, *, json, **_kwargs):
            return client.request(method, url.removeprefix("https://reader.example.ts.net"), json=json)

        monkeypatch.setattr(speech.httpx, "request", forward)
        configured = speech.configure_speech("https://reader.example.ts.net/", "")
        assert configured["speech_model"]["device"] == "cuda"
        assert "path" not in configured["speech_model"]
        target = speech.SpeechTarget.from_request({
            "backend": configured["speech_backend"], "model": configured["speech_model"],
        })
        assert target.synthesize("Read from the server.", "default", "en", 1.25).startswith(b"RIFF")
        assert model_loads == ["owner/model"]
        assert prompts == [("Read from the server.", "default", "en", 1.25, prepared)]
        export = tmp_path / "server-export.wav"
        export_wav({"backend": configured["speech_backend"], "model": configured["speech_model"],
                    "texts": ["First export sentence.", "Second export sentence."],
                    "path": str(export), "voice": "default", "lang": "en", "speed": 1.0}, lambda *_: None)
        assert export.read_bytes().startswith(b"RIFF")
        assert [prompt[0] for prompt in prompts[1:]] == ["First export sentence.", "Second export sentence."]
        assert model_loads == ["owner/model"]
        assert client.get("/api/speech/status").json()["loaded_models"][0]["device"] == "cuda"
    speech_server._wave.cache_clear()


def test_remote_failure_does_not_fall_back_to_local(monkeypatch):
    def unreachable(*_args, **_kwargs):
        raise httpx.ConnectError("Disconnected")

    monkeypatch.setattr(speech.httpx, "post", unreachable)
    target = speech.SpeechTarget("http://localhost:8765", "owner/model")
    with pytest.raises(SpeechModelError, match="Could not reach the speech backend"):
        target.synthesize("Read this.", "default", "en", 1.0)


def test_cuda_requirement_refuses_cpu_fallback(monkeypatch):
    monkeypatch.setattr(speech_models, "get_settings", lambda: SimpleNamespace(reader_tts_device="cuda"))
    with pytest.raises(SpeechModelError, match="CUDA is required"):
        speech_models._device(False, engine="PyTorch")
    assert speech_models._device(True, engine="PyTorch") == "cuda"


def test_gradium_prompt_carries_checkpoint_voice():
    voice = object()
    result = object()

    class Processor:
        def apply_chat_template(self, conversation, **options):
            assert conversation == [
                {"role": "user", "content": [{"type": "audio"}, {"type": "text", "text": "Read aloud."}]},
            ]
            assert options == {"tokenize": True, "return_dict": True, "add_generation_prompt": True,
                               "processor_kwargs": {"audio_prompt_latents": [voice]}}
            return result

    assert speech_models._phonon_transformers_inputs(Processor(), "Read aloud.", voice) is result


def test_gradium_transformers_dispatches_to_voice_pipeline(tmp_path, monkeypatch):
    (tmp_path / "config.json").write_text('{"model_type":"gradium_phonon_tts"}')
    builds = []

    def phonon_pipeline(path, device):
        builds.append((path, device))
        return object()

    monkeypatch.setattr(speech_models, "_phonon_transformers_pipeline", phonon_pipeline)
    speech_models._transformers_pipeline.cache_clear()
    try:
        speech_models._transformers_pipeline(str(tmp_path), "cuda")
        assert builds == [(str(tmp_path), "cuda")]
    finally:
        speech_models._transformers_pipeline.cache_clear()


def test_gradium_repairs_cache_missing_chat_template(tmp_path, monkeypatch):
    (tmp_path / "config.json").write_text('{"model_type":"gradium_phonon_tts"}')
    for filename in ("model.safetensors", "default-voice.safetensors", "processor_config.json"):
        (tmp_path / filename).touch()
    template = tmp_path / "chat_template.jinja"
    monkeypatch.setattr(speech_models, "_ensure_transformers", lambda: None)
    monkeypatch.setattr(speech_models, "_device", lambda *_args, **_kwargs: "cpu")
    monkeypatch.setitem(sys.modules, "torch", SimpleNamespace(cuda=SimpleNamespace(is_available=lambda: False)))

    def download(repo, *, revision, allow_patterns):
        assert repo == "gradium/phonon-31m-en" and revision == tmp_path.name
        assert "*.jinja" in allow_patterns
        template.touch()
        return str(tmp_path)

    def synthesize(_text, voice, _lang, _speed, _model):
        assert template.exists() and voice == "default"

    monkeypatch.setattr(huggingface_hub, "snapshot_download", download)
    monkeypatch.setattr(speech_models, "synthesize_model", synthesize)
    assert speech_models._prepare_transformers("gradium/phonon-31m-en", tmp_path).device == "cpu"


def test_speech_server_wave_singleflight_and_ocr_engine_cache_invalidation(monkeypatch):
    import threading
    from concurrent.futures import ThreadPoolExecutor

    from app import firecrawl_ocr

    # 1. `speech_server._wave` coalesces concurrent identical requests onto one synthesis pass.
    speech_server._wave.cache_clear()
    prepared = SpeechModel("owner/model", "phonon", "/tmp/fake", "cpu", "rev")
    entered = threading.Event()
    release = threading.Event()
    calls = 0
    lock = threading.Lock()

    def slow_synth(text, voice, lang, speed, model):
        nonlocal calls
        with lock:
            calls += 1
        entered.set()
        release.wait(timeout=3.0)
        return encode_pcm_to_wav(np.zeros(400, dtype=np.float32))

    monkeypatch.setattr(speech_server, "synthesize_model", slow_synth)
    with ThreadPoolExecutor(max_workers=4) as pool:
        futs = [pool.submit(speech_server._wave, "Hello", "default", "en", 1.0, prepared) for _ in range(4)]
        assert entered.wait(timeout=2.0)
        release.set()
        wavs = [f.result(timeout=3.0) for f in futs]
    assert calls == 1
    assert all(w == wavs[0] for w in wavs)
    speech_server._wave.cache_clear()

    # 2. `detect_ocr_engines()` caches across identical `(platform, PATH, shutil.which)`
    # and invalidates immediately when `shutil.which` is monkeypatched.
    which_calls = 0

    def fake_which_tesseract_only(cmd: str):
        nonlocal which_calls
        which_calls += 1
        return "/usr/local/bin/tesseract" if cmd == "tesseract" else None

    monkeypatch.setattr(firecrawl_ocr.shutil, "which", fake_which_tesseract_only)
    assert firecrawl_ocr.detect_ocr_engines() == ["tesseract"]
    first_count = which_calls
    assert first_count >= 1
    assert firecrawl_ocr.detect_ocr_engines() == ["tesseract"]
    assert which_calls == first_count  # Served from cache without re-scanning PATH!

    monkeypatch.setattr(firecrawl_ocr.shutil, "which", lambda _cmd: None)
    assert firecrawl_ocr.detect_ocr_engines() == []


def test_apple_silicon_metal_and_mps_selection_and_local_neural_sidecar(tmp_path, monkeypatch):
    from desktop_reader import local_neural_sidecar

    # 1. `_device` selects Apple Silicon `metal` / `mps` in auto mode when CUDA is absent.
    monkeypatch.setattr(speech_models, "get_settings", lambda: SimpleNamespace(reader_tts_device="auto", phonon_quant="q8"))
    assert speech_models._device(False, engine="Phonon", metal_device="metal") == "metal"
    assert speech_models._device(False, engine="PyTorch", metal_device="mps") == "mps"
    assert speech_models._device(False, engine="PyTorch", metal_device=None) == "cpu"

    monkeypatch.setattr(speech_models, "get_settings", lambda: SimpleNamespace(reader_tts_device="metal", phonon_quant="q8"))
    with pytest.raises(SpeechModelError, match="Apple Metal acceleration is required"):
        speech_models._device(False, engine="Phonon", metal_device=None)
    assert speech_models._device(False, engine="Phonon", metal_device="metal") == "metal"

    # 2. `_prepare_phonon` passes `quant=None, device='metal'` when `ptts` reports `metal`.
    monkeypatch.setattr(speech_models, "get_settings", lambda: SimpleNamespace(reader_tts_device="auto", phonon_quant="q8"))
    seen_ptts = []

    class FakeMetalPtts:
        languages = ("en",)
        voices = ("default", "Easton")

        def __init__(self, path, *, lang, quant, device, revision=None):
            seen_ptts.append((path, lang, quant, device))
            if device == "metal" and quant is not None:
                raise NotImplementedError("Metal requires unquantized safetensors")

        def synth(self, _sample, *, voice):
            assert voice == "default"
            return np.ones(480, dtype=np.float32)

    monkeypatch.setitem(
        sys.modules,
        "ptts",
        SimpleNamespace(available_devices=lambda: ["metal", "cpu"], TTS=FakeMetalPtts),
    )
    prepared = speech_models._prepare_phonon("gradium/phonon-31m-en", tmp_path, {"languages": ["en"]})
    assert prepared.device == "metal"
    assert seen_ptts == [(str(tmp_path), "en", None, "metal")]

    # 3. `local_neural_sidecar._handle_request` frames raw binary WAV and model metadata cleanly.
    fake_wav = encode_pcm_to_wav(np.ones(600, dtype=np.float32))
    monkeypatch.setattr(speech_models, "synthesize_model", lambda *_a, **_kw: fake_wav)
    header, raw_bytes = local_neural_sidecar._handle_request({
        "op": "synthesize",
        "text": "Metal sidecar test.",
        "voice": "Easton",
        "lang": "en",
        "speed": 1.0,
        "raw_wav": True,
    })
    assert header["ok"] is True
    assert header["wav_len"] == len(fake_wav)
    assert raw_bytes == fake_wav


def test_list_speech_catalog_puts_downloaded_models_first_with_run_scores_and_release_dates(monkeypatch):
    def fake_request(method, url, **_kwargs):
        route = url.removeprefix("https://gpu.example.ts.net")
        if route == "/v1/models":
            return httpx.Response(200, json={"data": []})
        if route == "/health":
            return httpx.Response(200, json={"backend": "cuda", "vram_mb": 12227, "ui_management": True})
        if route == "/v1/ui/models/package-sizes":
            return httpx.Response(200, json={
                "data": [
                    {"id": "chatterbox_q8_0", "installed": False, "load_target": {"family": "chatterbox"}},
                    {"id": "kokoro_82m_generator_rk3588", "installed": False, "load_target": {"family": "kokoro"}},
                    {"id": "voxtral_4b_tts_2603_bf16", "installed": False, "load_target": {"family": "voxtral"}},
                    {"id": "pocket_tts_english_q8_0", "installed": True, "load_target": {"family": "pocket_tts"}},
                    {"id": "kitten_tts2_20261021_q8_0", "installed": False, "load_target": {"family": "kitten_tts"}},
                ]
            })
        raise AssertionError(f"Unexpected {method} {route}")

    monkeypatch.setattr(speech.httpx, "request", fake_request)
    catalog = speech.list_speech_catalog("https://gpu.example.ts.net")
    assert len(catalog) == 5

    # 1. Downloaded (`installed == True`) model comes FIRST even though 'PocketTTS' is alphabetically after 'Chatterbox'!
    assert catalog[0]["id"] == "pocket_tts_english_q8_0"
    assert catalog[0]["installed"] is True
    assert catalog[0]["run_score"] >= 93
    assert catalog[0]["release_date"] == "Dec 2025"

    by_id = {m["id"]: m for m in catalog}
    # 2. Release dates reflect embedded checkpoint dates and family release months
    assert by_id["kitten_tts2_20261021_q8_0"]["release_date"] == "Oct 2026"
    assert by_id["voxtral_4b_tts_2603_bf16"]["release_date"] == "Mar 2026"
    assert by_id["chatterbox_q8_0"]["release_date"] == "May 2025"

    # 3. Pre-download hardware compatibility score warns against heavy 4B BF16 on 12 GB VRAM & RK3588 NPU shards
    assert by_id["kitten_tts2_20261021_q8_0"]["run_score"] > by_id["chatterbox_q8_0"]["run_score"]
    assert by_id["chatterbox_q8_0"]["run_score"] > by_id["voxtral_4b_tts_2603_bf16"]["run_score"]
    assert by_id["kokoro_82m_generator_rk3588"]["run_score"] == 15
    assert by_id["kokoro_82m_generator_rk3588"]["run_fit"] == "NPU Only"
