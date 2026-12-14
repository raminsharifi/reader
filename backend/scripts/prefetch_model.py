#!/usr/bin/env python3
"""Pre-download gradium/phonon-31m-en weights and voices for 100% offline macOS runtime.

Run this script once while online:
    uv run python scripts/prefetch_model.py
Or download into a dedicated local directory:
    uv run python scripts/prefetch_model.py --output-dir ./models/phonon-31m-en
"""

from __future__ import annotations

import argparse
import importlib
import os
import sys
from pathlib import Path

# Allow running directly as `python scripts/prefetch_model.py` from backend/.
BACKEND_ROOT = Path(__file__).resolve().parent.parent
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

from app.config import get_settings  # noqa: E402


def _extract_repo_id(model: str) -> str:
    cleaned = model.strip()
    if cleaned.startswith("hf://"):
        return cleaned[len("hf://") :].strip("/")
    return cleaned


def prefetch_model(
    *,
    model: str,
    lang: str,
    quant: str,
    voice: str,
    output_dir: str | None = None,
    skip_warmup: bool = False,
) -> Path | str:
    """Download Phonon model weights and warm up the requested voice for offline use."""
    # Prefetch explicitly runs online even if PHONON_OFFLINE=true in .env.
    os.environ["HF_HUB_OFFLINE"] = "0"
    os.environ["TRANSFORMERS_OFFLINE"] = "0"

    repo_id = _extract_repo_id(model)
    resolved_target: Path | str = model

    # Step 1: Download snapshot via huggingface_hub when available.
    try:
        hf_hub = importlib.import_module("huggingface_hub")
    except ImportError:
        hf_hub = None

    if hf_hub is not None:
        if output_dir:
            dest = Path(output_dir).expanduser().resolve()
            dest.mkdir(parents=True, exist_ok=True)
            print(f"[prefetch] Downloading '{repo_id}' into local directory: {dest}")
            local_path = hf_hub.snapshot_download(repo_id=repo_id, local_dir=str(dest))
            resolved_target = Path(local_path)
        else:
            print(f"[prefetch] Caching '{repo_id}' into local Hugging Face Hub cache...")
            local_path = hf_hub.snapshot_download(repo_id=repo_id)
            print(f"[prefetch] Cached snapshot at: {local_path}")
    elif output_dir:
        raise RuntimeError(
            "huggingface_hub is required when using --output-dir. "
            "Install it via `uv pip install huggingface-hub`."
        )

    # Step 2: Initialize ptts and warm up the default voice so all q8/voice assets are cached.
    try:
        ptts = importlib.import_module("ptts")
    except ImportError:
        print(
            "[prefetch] Warning: 'ptts' is not installed in this Python environment. "
            "Model repository files were downloaded, but voice warm-up was skipped."
        )
        return resolved_target

    load_arg = str(resolved_target)
    avail_devices = [str(d).lower() for d in getattr(ptts, "available_devices", lambda: ())()]
    if any(d.startswith("metal") for d in avail_devices):
        print(f"[prefetch] Initializing ptts.TTS({load_arg!r}, lang={lang!r}, device='metal') on Apple Silicon Metal...")
        tts = ptts.TTS(load_arg, lang=lang, quant=None, device="metal")
    else:
        print(f"[prefetch] Initializing ptts.TTS({load_arg!r}, lang={lang!r}, quant={quant!r})...")
        tts = ptts.TTS(load_arg, lang=lang, quant=quant)

    if not skip_warmup:
        print(f"[prefetch] Warming up voice '{voice}' to verify offline synthesis...")
        total_samples = 0
        stream_obj = tts.stream("Browser Reader offline voice check.", voice=voice)
        if hasattr(stream_obj, "__enter__") and hasattr(stream_obj, "__exit__"):
            with stream_obj as audio_stream:
                for chunk in audio_stream:
                    total_samples += len(chunk)
        else:
            for chunk in stream_obj:
                total_samples += len(chunk)
        print(f"[prefetch] Warm-up succeeded ({total_samples} audio samples generated).")

    return resolved_target


def main(argv: list[str] | None = None) -> int:
    settings = get_settings()
    parser = argparse.ArgumentParser(
        description="Pre-download gradium/phonon-31m-en q8 weights and voice for offline use."
    )
    parser.add_argument(
        "--model",
        default=settings.phonon_model,
        help=f"Model URI or repo ID (default: {settings.phonon_model})",
    )
    parser.add_argument(
        "--lang",
        default=settings.phonon_lang,
        help=f"Language code (default: {settings.phonon_lang})",
    )
    parser.add_argument(
        "--quant",
        default=settings.phonon_quant,
        help=f"Quantization level (default: {settings.phonon_quant})",
    )
    parser.add_argument(
        "--voice",
        default=settings.phonon_voice,
        help=f"Voice to warm up and cache (default: {settings.phonon_voice})",
    )
    parser.add_argument(
        "--output-dir",
        default=settings.phonon_model_dir or None,
        help="Optional local directory to store weights (set PHONON_MODEL_DIR to this path).",
    )
    parser.add_argument(
        "--skip-warmup",
        action="store_true",
        help="Skip test synthesis warm-up after downloading files.",
    )

    args = parser.parse_args(argv)
    target = prefetch_model(
        model=args.model,
        lang=args.lang,
        quant=args.quant,
        voice=args.voice,
        output_dir=args.output_dir,
        skip_warmup=args.skip_warmup,
    )

    print("\n[prefetch] Done! You can now run the backend 100% offline:")
    if args.output_dir:
        print(f"  PHONON_MODEL_DIR={target}")
    print("  PHONON_OFFLINE=true")
    print("  uv run uvicorn app.main:app --host 127.0.0.1 --port 8765")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
