"""Regression checks for the speech post-processing path."""

import io
import wave
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace

import numpy as np
import pytest

from app.tts_engine import PhononTTSEngine, adjust_speed_wsola, encode_pcm_to_wav


@pytest.mark.parametrize("speed", [0.5, 0.75, 1.5, 2.0])
def test_speed_preserves_pitch_and_duration(speed):
    rate = 24000
    tone = np.sin(2 * np.pi * 220 * np.arange(rate) / rate).astype(np.float32)
    result = adjust_speed_wsola(tone, speed=speed, sample_rate=rate)
    assert abs(len(result) - rate / speed) <= rate * 0.04
    peak = np.argmax(np.abs(np.fft.rfft(result))) * rate / len(result)
    assert peak == pytest.approx(220, abs=2)
    assert np.isfinite(result).all()
    assert np.abs(result).max() <= 1


def test_wav_encoding_clips_without_mutating_input():
    samples = np.array([-2, -0.5, 0, 0.5, 2], dtype=np.float32)
    samples.flags.writeable = False
    with wave.open(io.BytesIO(encode_pcm_to_wav(samples)), "rb") as wav:
        assert wav.getframerate() == 24000
        assert wav.getnchannels() == 1
        assert np.frombuffer(wav.readframes(5), dtype="<i2").tolist() == [-32767, -16384, 0, 16384, 32767]


def test_shared_inference_and_cache_isolation(monkeypatch):
    calls = []

    class FakeTTS:
        def __init__(self, model, **options):
            self.model = model

        def stream(self, text, voice):
            calls.append((self.model, text, voice))
            buffer = np.full(2400, 0.5, dtype=np.float32)
            yield buffer
            buffer.fill(-0.5)
            yield buffer

    monkeypatch.setattr("app.tts_engine._import_ptts", lambda: SimpleNamespace(TTS=FakeTTS))
    engine = PhononTTSEngine()

    def speak(rate, text="test", voice="Easton", model="local"):
        return engine.synthesize_wav(text, voice=voice, model=model, speed=rate)

    with ThreadPoolExecutor(max_workers=4) as pool:
        audio = list(pool.map(speak, [1.0, 1.5, 0.75, 2.0]))
    assert len(calls) == 1
    with wave.open(io.BytesIO(audio[0])) as wav:
        samples = np.frombuffer(wav.readframes(4800), dtype="<i2")
        assert samples[0] > 0 > samples[-1]
    assert len(audio[2]) > len(audio[0]) > len(audio[1]) > len(audio[3])
    speak(1, voice="Emma")
    speak(1, model="another")
    assert len(calls) == 3
    engine.reset()
    engine._pcm_limit = 4800 * 4
    speak(1)
    speak(1, text="next")
    speak(1)
    assert len(calls) == 6
    assert engine._pcm_bytes == engine._pcm_limit
