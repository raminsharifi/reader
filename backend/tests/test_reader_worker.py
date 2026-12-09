"""Verify the headless WAV export consumed by the native reader."""

import io
import wave

import pytest

from desktop_reader import worker


def test_export_is_atomic_and_reports_progress(tmp_path, monkeypatch):
    audio = io.BytesIO()
    with wave.open(audio, "wb") as wav:
        wav.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
        wav.writeframes(b"\x03\x00" * 240)
    target = tmp_path / "export.wav"
    args = {"path": str(target), "voice": "Easton", "lang": "en", "speed": 1.0,
            "texts": ["First sentence.", "Second sentence."]}
    progress = []
    monkeypatch.setattr(worker, "narration", lambda *args: audio.getvalue())
    assert worker.export_wav(args, lambda done, total: progress.append((done, total)))["path"] == str(target)
    assert progress == [(1, 2), (2, 2)]
    original = target.read_bytes()
    with wave.open(io.BytesIO(original), "rb") as wav:
        assert wav.getframerate() == 24_000
        assert wav.getnframes() == 480 + round(24_000 * 0.22)

    def interrupted(text, *args):
        if text.startswith("Second"):
            raise RuntimeError("Synthesis interrupted")
        return audio.getvalue()

    monkeypatch.setattr(worker, "narration", interrupted)
    with pytest.raises(RuntimeError, match="Synthesis interrupted"):
        worker.export_wav(args, lambda done, total: None)
    assert target.read_bytes() == original
    assert list(tmp_path.iterdir()) == [target]
