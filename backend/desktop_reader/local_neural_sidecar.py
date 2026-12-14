"""Persistent zero-port stdin/stdout neural TTS sidecar for Apple Silicon Metal & PyTorch MPS.

Spawned on demand by `phonon-cuda-ssh::LocalHardwareEngine` so both the native macOS SwiftUI app
(`phonon-engine-worker`) and the all-in-one GPUI app (`phonon-reader`) keep `gradium/phonon-31m-en`
(`ptts` Metal GPU) and Hugging Face Transformers TTS (`mps` / `cpu`) resident in unified memory
with zero TCP sockets and instant termination on parent stdin EOF.
"""

from __future__ import annotations

import base64
import json
import os
import sys
from dataclasses import asdict
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
BACKEND_ROOT = SCRIPT_DIR.parent
sys.path = [p for p in sys.path if Path(p or ".").resolve() != SCRIPT_DIR]
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))


def _probe_hardware_summary() -> tuple[str, str]:
    """Return `(device_id, human_label)` without eagerly loading model weights."""
    try:
        import ptts  # type: ignore[import-not-found]

        avail = [str(d).strip().lower() for d in getattr(ptts, "available_devices", lambda: ())()]
        if any(d.startswith("metal") for d in avail):
            return "metal", "Phonon Neural TTS (Apple Silicon Metal)"
        if any(d.startswith("cuda") for d in avail):
            return "cuda", "Phonon Neural TTS (Local NVIDIA CUDA)"
    except Exception:  # noqa: BLE001
        pass

    try:
        import torch  # type: ignore[import-not-found]

        mps = getattr(getattr(torch, "backends", None), "mps", None)
        if mps is not None and callable(getattr(mps, "is_available", None)) and mps.is_available():
            return "mps", "Hugging Face Neural TTS (Apple Silicon MPS)"
    except Exception:  # noqa: BLE001
        pass

    return "cpu", "Phonon Neural TTS (Local CPU)"


def _handle_request(req: dict[str, Any]) -> tuple[dict[str, Any], bytes | None]:
    from app.speech_models import SpeechModel, prepare_model, synthesize_model
    from app.tts_engine import tts_engine

    op = str(req.get("op") or "").strip()
    if op == "ping":
        dev_id, label = _probe_hardware_summary()
        return {"ok": True, "device": dev_id, "engine_label": label}, None

    if op == "prepare_model":
        repo = str(req.get("repo") or "").strip()
        prepared = prepare_model(repo)
        return {"ok": True, "model": asdict(prepared)}, None

    if op == "synthesize":
        text = str(req.get("text") or "")
        voice = str(req.get("voice") or "Easton")
        lang = str(req.get("lang") or "en")
        speed = float(req.get("speed") or 1.0)
        raw_model = req.get("model")
        speech_model = (
            SpeechModel.from_dict(raw_model)
            if isinstance(raw_model, dict) and raw_model.get("repo")
            else None
        )
        wav_bytes = synthesize_model(text, voice, lang, speed, speech_model)
        active_dev = (
            speech_model.device
            if speech_model is not None
            else tts_engine.active_device_description()
        )
        if req.get("raw_wav") is True:
            return {"ok": True, "device": active_dev, "wav_len": len(wav_bytes)}, wav_bytes
        return {
            "ok": True,
            "device": active_dev,
            "wav_b64": base64.b64encode(wav_bytes).decode("ascii"),
        }, None

    raise ValueError(f"Unsupported local neural sidecar op: {op!r}")


def main() -> int:
    # Reserve the real stdout binary stream exclusively for framed JSON + raw WAV replies so
    # third-party progress bars, Metal shader logs, or PyTorch warnings never corrupt the pipe.
    proto_buf = sys.stdout.buffer
    sys.stdout = sys.stderr
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        req_id: Any = None
        raw_wav: bytes | None = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            payload, raw_wav = _handle_request(req)
            reply = {"id": req_id, **payload}
        except Exception as exc:  # noqa: BLE001
            reply = {"id": req_id, "ok": False, "error": str(exc)}
            raw_wav = None

        proto_buf.write(json.dumps(reply, separators=(",", ":")).encode("utf-8") + b"\n")
        if raw_wav is not None:
            proto_buf.write(raw_wav)
        proto_buf.flush()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
