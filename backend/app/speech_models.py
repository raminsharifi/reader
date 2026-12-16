"""Download compatible Hugging Face speech models and run them locally."""

from __future__ import annotations

import importlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import threading
from dataclasses import asdict, dataclass, replace
from functools import lru_cache
from pathlib import Path
from urllib.parse import urlsplit

import numpy as np

from app import caramel2
from app.config import BACKEND_ROOT, get_settings
from app.tts_engine import (
    PhononTTSEngine,
    _hf_hub_cache_dir,
    adjust_speed_wsola,
    encode_pcm_to_wav,
    synthesize_wav,
)

_REPO_PART = re.compile(r"[A-Za-z0-9_](?:[A-Za-z0-9_.-]{0,94}[A-Za-z0-9_])?")
_SAMPLE = "This is a short test of the selected reading voice."
_RUNTIME_FILES = ["*.json", "*.safetensors", "*.txt", "*.model", "*.tiktoken", "*.vocab", "*.npy", "*.jinja"]
_PHONON_PROMPT_FILES = ("processor_config.json", "chat_template.jinja", "default-voice.safetensors")


class SpeechModelError(RuntimeError):
    """A model could not be prepared or run."""


def normalize_repo(value: str) -> str:
    """Accept a Hub ID, a model page URL, or an hf:// URI."""
    value = value.strip()
    if "://" in value:
        url = urlsplit(value)
        if url.scheme == "hf":
            value = url.netloc + url.path
        elif url.scheme == "https" and url.netloc.lower() in {"huggingface.co", "www.huggingface.co"}:
            value = url.path.strip("/")
        else:
            raise ValueError("Enter a Hugging Face model ID such as owner/model.")
    parts = value.split("/")
    if len(parts) != 2 or any(not _REPO_PART.fullmatch(part) or "--" in part or ".." in part for part in parts):
        raise ValueError("Enter a Hugging Face model ID such as owner/model.")
    return value


def _has_safetensors(snapshot: Path) -> bool:
    return any(path.is_file() and path.name != "default-voice.safetensors" for path in snapshot.glob("*.safetensors"))


def _is_transformers_phonon(snapshot: Path) -> bool:
    config = json.loads((snapshot / "config.json").read_text(encoding="utf-8"))
    return config.get("model_type") == "gradium_phonon_tts"


@dataclass(frozen=True, slots=True)
class SpeechModel:
    repo: str
    engine: str
    path: str
    device: str
    revision: str
    languages: tuple[str, ...] = ()
    voices: tuple[str, ...] = ("default",)

    @classmethod
    def from_dict(cls, data: dict) -> SpeechModel:
        return cls(**{**data, "languages": tuple(data.get("languages", ())), "voices": tuple(data.get("voices", ("default",)))})

    def public_info(self) -> dict:
        return {
            "repo": self.repo, "engine": self.engine, "device": self.device,
            "revision": self.revision, "languages": self.languages, "voices": self.voices,
        }

    def available(self) -> bool:
        snapshot = Path(self.path)
        if self.engine == "mlx":
            return (
                self.repo == caramel2.REPO and self.revision == caramel2.REVISION
                and caramel2.supported() and caramel2.complete(snapshot)
            )
        if not (snapshot / "config.json").is_file():
            return False
        if self.engine == "transformers":
            return (
                importlib.util.find_spec("transformers") is not None
                and importlib.util.find_spec("torch") is not None
                and _has_safetensors(snapshot)
            )
        return any(path.is_file() for path in snapshot.glob("*.gguf")) or _has_safetensors(snapshot)


def _caramel_model() -> SpeechModel:
    snapshot = _hf_hub_cache_dir() / "models--naklecha--caramel-2" / "snapshots" / caramel2.REVISION
    return SpeechModel(caramel2.REPO, "mlx", str(snapshot), "metal", caramel2.REVISION, ("en",), caramel2.VOICES)


def cached_reader_models(requested: str | None = None) -> dict[str, SpeechModel]:
    """Discover local TTS snapshots without installing runtimes or contacting the Hub."""
    result = {}
    default = get_settings().hf_repo_id
    for directory in sorted(_hf_hub_cache_dir().glob("models--*--*")):
        try:
            repo = normalize_repo(directory.name.removeprefix("models--").replace("--", "/"))
            if repo == default or (requested is not None and requested != repo):
                continue
            if repo == caramel2.REPO:
                # Revision-pinned downloads do not create a refs/main file.
                model = _caramel_model()
                if get_settings().reader_tts_device in ("auto", "metal", "mps") and model.available():
                    result[repo] = model
                continue
            revision = (directory / "refs/main").read_text().strip()
            if not re.fullmatch(r"[0-9a-f]{40}", revision):
                continue
            snapshot = directory / "snapshots" / revision
            config = json.loads((snapshot / "config.json").read_text())
            if not isinstance(config, dict):
                continue
            if config.get("model_type") == "vits" and (snapshot / "vocab.json").is_file():
                engine = "transformers"
            elif config.get("model_type") == "gradium_phonon_tts" or {"flow_lm", "mimi"} <= config.keys():
                engine = "phonon"
            else:
                continue
            langs = config.get("languages")
            languages = tuple(lang for lang in langs if isinstance(lang, str)) if isinstance(langs, list) else ()
            model = SpeechModel(repo, engine, str(snapshot), "auto", revision, languages)
            if model.available():
                result[repo] = model
        except (OSError, ValueError):
            continue  # A partial download must not break the rest of the catalog.
    return result


def synthesize_cached(text: str, voice: str, lang: str, speed: float, model: SpeechModel) -> bytes:
    # Resolve hardware on first use, keeping the catalog independent of torch initialization.
    if model.engine == "mlx":
        return synthesize_model(text, voice, lang, speed, model)
    if model.engine == "transformers":
        import torch

        mps = getattr(torch.backends, "mps", None)
        device = _device(torch.cuda.is_available(), engine="PyTorch",
                         metal_device="mps" if mps and mps.is_available() else None)
    else:
        import ptts

        devices = [str(d).lower() for d in getattr(ptts, "available_devices", lambda: ())()]
        device = _device(any(d.startswith("cuda") for d in devices), engine="Phonon",
                         metal_device="metal" if any(d.startswith("metal") for d in devices) else None)
    return synthesize_model(text, voice, lang, speed, replace(model, device=device))


def prepare_model(value: str) -> SpeechModel:
    """Load and test a candidate in a separate process with Hub access."""
    repo = normalize_repo(value)
    env = {**os.environ, "HF_HUB_OFFLINE": "0", "TRANSFORMERS_OFFLINE": "0"}
    try:
        completed = subprocess.run(
            [sys.executable, "-m", "app.speech_models", repo],
            env=env, capture_output=True, text=True, timeout=1800, check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise SpeechModelError(f"Preparing {repo} timed out. Try again to resume the download.") from exc
    try:
        reply = json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        raise SpeechModelError(f"Could not prepare {repo}. Check the speech backend logs.") from exc
    if completed.returncode:
        raise SpeechModelError(reply["error"])
    importlib.invalidate_caches()
    return SpeechModel.from_dict(reply["model"])


def _ensure_transformers() -> None:
    if importlib.util.find_spec("transformers") and importlib.util.find_spec("torch"):
        return
    uv = shutil.which("uv")
    if not uv:
        uv = next((str(path) for path in (Path.home() / ".local/bin/uv", Path("/opt/homebrew/bin/uv"))
                   if path.is_file()), None)
    if not uv:
        raise SpeechModelError("Install uv to set up the Hugging Face Transformers speech runtime.")
    result = subprocess.run(
        [uv, "sync", "--locked", "--inexact", "--no-install-project", "--extra", "hf-tts", "--directory",
         str(BACKEND_ROOT)],
        env={**os.environ, "UV_PROJECT_ENVIRONMENT": sys.prefix},
        check=False, stdout=sys.stderr, timeout=1500,
    )
    if result.returncode:
        raise SpeechModelError("Could not install the speech runtime. Run uv sync --extra hf-tts in backend/ for details.")
    importlib.invalidate_caches()


def _device(cuda_available: bool, *, engine: str, metal_device: str | None = None) -> str:
    requested = (get_settings().reader_tts_device or "auto").strip().lower()
    if requested == "cpu":
        return "cpu"
    if requested == "cuda":
        if not cuda_available:
            raise SpeechModelError(f"CUDA is required, but {engine} cannot use it. Check the NVIDIA driver and CUDA runtime.")
        return "cuda"
    if requested in {"metal", "mps"}:
        if not metal_device:
            raise SpeechModelError(f"Apple Metal acceleration is required, but {engine} cannot use Metal on this Mac.")
        return metal_device
    if cuda_available:
        return "cuda"
    if metal_device:
        return metal_device
    return "cpu"


@lru_cache(maxsize=2)
def _phonon_engine(model: SpeechModel) -> PhononTTSEngine:
    return PhononTTSEngine(device=model.device)


def _phonon_transformers_inputs(processor, text: str, voice):
    return processor.apply_chat_template(
        [{"role": "user", "content": [{"type": "audio"}, {"type": "text", "text": text}]}],
        tokenize=True,
        return_dict=True,
        add_generation_prompt=True,
        processor_kwargs={"audio_prompt_latents": [voice]},
    )


def _phonon_transformers_pipeline(path: str, device: str):
    import torch
    from safetensors.torch import load_file
    from transformers import AutoProcessor, GradiumPhononTTSForConditionalGeneration

    processor = AutoProcessor.from_pretrained(path, trust_remote_code=False)
    processor.audio_tokenizer.to(device).eval()
    model = GradiumPhononTTSForConditionalGeneration.from_pretrained(path, use_safetensors=True).to(device).eval()
    speaker = load_file(str(Path(path) / "default-voice.safetensors"))["speaker_wavs"]
    voice = speaker[0].T.contiguous().float()

    def generate(text: str) -> dict:
        inputs = _phonon_transformers_inputs(processor, text, voice).to(model.device)
        with torch.inference_mode():
            output = model.generate(**inputs)
            audio = processor.decode(output.audio_latents, output.audio_latents_mask)[0]
        return {"audio": audio.float().cpu().numpy(), "sampling_rate": processor.feature_extractor.sampling_rate}

    return generate


@lru_cache(maxsize=1)
def _transformers_pipeline(path: str, device: str):
    if _is_transformers_phonon(Path(path)):
        return _phonon_transformers_pipeline(path, device)

    from transformers import pipeline

    pipeline_device: int | str = 0 if device == "cuda" else ("mps" if device == "mps" else -1)
    return pipeline(
        "text-to-speech", model=path, device=pipeline_device,
        trust_remote_code=False, model_kwargs={"use_safetensors": True},
    )


_transformers_lock = threading.Lock()


def synthesize_model(text: str, voice: str, lang: str, speed: float, model: SpeechModel | None = None) -> bytes:
    if model is None:
        return synthesize_wav(text, voice, lang, speed)
    if not model.available():
        raise SpeechModelError(f"{model.repo} is no longer cached. Select it again to restore it.")
    if model.engine == "phonon":
        if model.languages and lang not in model.languages:
            lang = model.languages[0]
        return _phonon_engine(model).synthesize_wav(text, voice or "default", lang, speed, model=model.path)
    if model.engine == "mlx":
        try:
            audio = caramel2.synthesize(Path(model.path), text, voice)
        except (ValueError, RuntimeError, OSError, ImportError) as exc:
            raise SpeechModelError(str(exc)) from exc
        sample_rate = caramel2.SAMPLE_RATE
    elif model.engine == "transformers":
        with _transformers_lock:
            result = _transformers_pipeline(model.path, model.device)(text)
        sample_rate = int(result["sampling_rate"])
        audio = np.asarray(result["audio"], dtype=np.float32).squeeze()
        if audio.ndim == 2:
            audio = audio.mean(axis=0)
    else:
        raise SpeechModelError("Unknown speech engine.")
    if sample_rate <= 0 or audio.ndim != 1 or not audio.size or not np.isfinite(audio).all():
        raise SpeechModelError("The model did not return playable speech audio.")
    if speed != 1.0:
        audio = adjust_speed_wsola(audio, speed=speed, sample_rate=sample_rate)
    return encode_pcm_to_wav(audio, sample_rate=sample_rate)


def _prepare_phonon(repo: str, snapshot: Path, config: dict) -> SpeechModel:
    import ptts

    avail = [str(device).lower() for device in getattr(ptts, "available_devices", lambda: ())()]
    has_cuda = any(d.startswith("cuda") for d in avail)
    has_metal = any(d.startswith("metal") for d in avail)
    settings = get_settings()
    device = _device(has_cuda, engine="Phonon", metal_device="metal" if has_metal else None)
    languages = tuple(config.get("languages") or ("en",))
    lang = "en" if "en" in languages else languages[0]
    configured_quant = settings.phonon_quant
    quant = None if (device == "metal" and (not configured_quant or configured_quant.lower().startswith("q"))) else configured_quant

    def _load_on(target_dev: str, target_quant: str | None):
        try:
            return ptts.TTS(str(snapshot), lang=lang, quant=target_quant, device=target_dev)
        except Exception:
            return ptts.TTS(f"hf://{repo}", revision=snapshot.name, lang=lang, quant=target_quant, device=target_dev)

    try:
        engine = _load_on(device, quant)
    except (NotImplementedError, FileNotFoundError, OSError, RuntimeError):
        if device == "metal" and (settings.reader_tts_device or "auto") == "auto":
            device = "cpu"
            engine = _load_on("cpu", configured_quant)
        else:
            raise
    if not engine.synth(_SAMPLE, voice="default").size:
        raise SpeechModelError("The Phonon model produced no audio for its default voice.")
    return SpeechModel(repo, "phonon", str(snapshot), device, snapshot.name, tuple(engine.languages), tuple(engine.voices))


def _prepare_transformers(repo: str, snapshot: Path) -> SpeechModel:
    from huggingface_hub import HfApi, snapshot_download

    needs_weights = not _has_safetensors(snapshot)
    needs_prompt = _is_transformers_phonon(snapshot) and any(
        not (snapshot / filename).is_file() for filename in _PHONON_PROMPT_FILES
    )
    if needs_weights:
        info = HfApi().model_info(repo, revision=snapshot.name)
        if info.pipeline_tag not in {None, "text-to-speech", "text-to-audio"}:
            raise SpeechModelError(f"{repo} is listed as {info.pipeline_tag}, rather than a text-to-speech model.")
        if not any(file.rfilename.endswith(".safetensors") for file in info.siblings or ()):
            raise SpeechModelError(f"{repo} does not provide Transformers safetensors weights for local speech.")
    if needs_weights or needs_prompt:
        snapshot = Path(snapshot_download(repo, revision=snapshot.name, allow_patterns=_RUNTIME_FILES))

    _ensure_transformers()
    import torch

    mps_backend = getattr(getattr(torch, "backends", None), "mps", None)
    mps_available = bool(mps_backend is not None and callable(getattr(mps_backend, "is_available", None)) and mps_backend.is_available())
    cuda_available = bool(getattr(torch, "cuda", None) is not None and torch.cuda.is_available())
    device = _device(cuda_available, engine="PyTorch", metal_device="mps" if mps_available else None)
    if device == "cuda":
        # The same server process must be able to run the model after the download.
        torch.empty(1, device="cuda")
    model = SpeechModel(repo, "transformers", str(snapshot), device, snapshot.name)
    try:
        synthesize_model(_SAMPLE, "default", "en", 1.0, model)
    except (NotImplementedError, RuntimeError):
        if device == "mps" and (get_settings().reader_tts_device or "auto") == "auto":
            _transformers_pipeline.cache_clear()
            model = SpeechModel(repo, "transformers", str(snapshot), "cpu", snapshot.name)
            synthesize_model(_SAMPLE, "default", "en", 1.0, model)
        else:
            raise
    except OSError:
        # An earlier download may have cached weights without all processor files.
        snapshot_download(repo, revision=snapshot.name, allow_patterns=_RUNTIME_FILES)
        synthesize_model(_SAMPLE, "default", "en", 1.0, model)
    return model


def prepare_caramel() -> SpeechModel:
    if not caramel2.supported() or get_settings().reader_tts_device not in ("auto", "metal", "mps"):
        raise SpeechModelError("Caramel 2 requires Apple Silicon, MLX and the auto or Metal device setting.")
    model = _caramel_model()
    if not model.available():
        from huggingface_hub import snapshot_download

        snapshot_download(
            repo_id=model.repo, revision=model.revision, cache_dir=_hf_hub_cache_dir(),
            allow_patterns=[*caramel2.ASSETS, "LICENSE", "NOTICE"],
        )
    synthesize_model(_SAMPLE, "default", "en", 1.0, model)
    return model


def _download_and_check(repo: str) -> SpeechModel:
    if repo == caramel2.REPO:
        return prepare_caramel()

    import ptts
    from huggingface_hub import hf_hub_download
    from huggingface_hub.errors import LocalEntryNotFoundError

    try:
        config_file = Path(hf_hub_download(repo, "config.json", local_files_only=True))
    except LocalEntryNotFoundError:
        config_file = Path(hf_hub_download(repo, "config.json"))
    config = json.loads(config_file.read_text(encoding="utf-8"))
    is_phonon = config.get("model_type") == "gradium_phonon_tts" or {"flow_lm", "mimi"} <= config.keys()
    needs_cuda = get_settings().reader_tts_device == "cuda"
    ptts_has_cuda = any(str(device).startswith("cuda") for device in ptts.available_devices())
    if is_phonon and (not needs_cuda or ptts_has_cuda):
        return _prepare_phonon(repo, config_file.parent, config)
    return _prepare_transformers(repo, config_file.parent)


def main() -> int:
    # Keep library output separate from the single JSON response to the parent.
    stdout = sys.stdout
    sys.stdout = sys.stderr
    repo = sys.argv[1]
    try:
        model = _download_and_check(repo)
        print(json.dumps({"model": asdict(model)}), file=stdout)
    except Exception as exc:
        print(json.dumps({"error": f"Could not load {repo}: {exc}"}), file=stdout)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
