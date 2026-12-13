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


def test_cold_model_load_does_not_block_cached_pcm_or_loaded_check(monkeypatch):
    import threading

    cold_load_entered = threading.Event()
    release_cold_load = threading.Event()

    class FakeTTS:
        def __init__(self, model, **options):
            self.model = model
            if model == "slow-cold-model":
                cold_load_entered.set()
                release_cold_load.wait(timeout=3.0)

        def stream(self, text, voice):
            yield np.full(1200, 0.25, dtype=np.float32)

    monkeypatch.setattr("app.tts_engine._import_ptts", lambda: SimpleNamespace(TTS=FakeTTS))
    engine = PhononTTSEngine()

    # Warm up "fast-model" so its instance and PCM entry are cached.
    warm_wav = engine.synthesize_wav("cached phrase", voice="Easton", model="fast-model", speed=1.0)
    assert warm_wav.startswith(b"RIFF")

    cold_thread_result = []
    cold_thread = threading.Thread(
        target=lambda: cold_thread_result.append(
            engine.synthesize_wav("cold phrase", voice="Easton", model="slow-cold-model", speed=1.0)
        )
    )
    cold_thread.start()
    try:
        assert cold_load_entered.wait(timeout=2.0)
        # While "slow-cold-model" is blocked inside `ptts.TTS(...)`, `is_model_loaded`
        # and cached synthesis on "fast-model" must return immediately without blocking!
        assert engine.is_model_loaded is True
        fast_hit = engine.synthesize_wav("cached phrase", voice="Easton", model="fast-model", speed=1.25)
        assert fast_hit.startswith(b"RIFF")
    finally:
        release_cold_load.set()
        cold_thread.join(timeout=3.0)

    assert len(cold_thread_result) == 1 and cold_thread_result[0].startswith(b"RIFF")


def test_clean_text_for_speech_strips_non_ascii_unicode_numbered_lists_consistently():
    from app.text_chunker import clean_text_for_speech

    # Arabic-Indic numerals (`١`, `٢`)
    arabic_plain = "١. First item\n٢) Second item"
    arabic_with_md = "١. First item\n٢) **Second** item"
    assert clean_text_for_speech(arabic_plain) == "First item Second item"
    assert clean_text_for_speech(arabic_plain) == clean_text_for_speech(arabic_with_md)

    # Fullwidth numerals (`１`, `２`)
    assert clean_text_for_speech("１. Fullwidth item") == "Fullwidth item"
    assert clean_text_for_speech("１. Fullwidth item") == clean_text_for_speech("１. **Fullwidth** item")
    assert (
        clean_text_for_speech("１. Fullwidth item\n２) Second fullwidth")
        == "Fullwidth item Second fullwidth"
    )

    # Devanagari numerals (`१`, `२`)
    devanagari_plain = "१. First Devanagari\n२) Second Devanagari"
    devanagari_with_md = "१. _First_ Devanagari\n२) Second Devanagari"
    assert clean_text_for_speech(devanagari_plain) == "First Devanagari Second Devanagari"
    assert clean_text_for_speech(devanagari_plain) == clean_text_for_speech(devanagari_with_md)
