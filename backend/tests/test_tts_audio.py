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


def test_native_wsola_accel_is_active_and_validates_buffers():
    from app import _wsola_accel, tts_engine

    assert tts_engine._wsola_accel is _wsola_accel
    assert callable(_wsola_accel.wsola_stretch)

    rate = 24000
    frame_len = int(rate * 0.04)
    syn_hop = frame_len // 4
    search_radius = frame_len // 8
    window = (0.5 - 0.5 * np.cos(2.0 * np.pi * np.arange(frame_len) / frame_len)).astype(
        np.float32
    )
    tone = (0.65 * np.sin(2.0 * np.pi * 210.0 * np.arange(rate, dtype=np.float32) / rate)).astype(
        np.float32
    )
    target_len = int(round(tone.size / 1.5))

    # 6-argument call returning raw float32 bytes
    raw_bytes = _wsola_accel.wsola_stretch(tone, window, 1.5, target_len, syn_hop, search_radius)
    assert isinstance(raw_bytes, bytes)
    from_bytes = np.frombuffer(raw_bytes, dtype=np.float32)

    # 7-argument zero-copy call writing directly into preallocated float32 buffer
    out_buf = np.empty(target_len, dtype=np.float32)
    final_len = _wsola_accel.wsola_stretch(
        tone, window, 1.5, target_len, syn_hop, search_radius, out_buf
    )
    assert final_len == from_bytes.size
    assert np.array_equal(from_bytes, out_buf[:final_len])

    # Non-float32, 2D, and read-only output buffers must be rejected cleanly
    with pytest.raises(TypeError):
        _wsola_accel.wsola_stretch(
            np.zeros(rate, dtype=np.int32), window, 1.5, target_len, syn_hop, search_radius
        )
    with pytest.raises((TypeError, BufferError)):
        _wsola_accel.wsola_stretch(
            tone.reshape(2, -1), window, 1.5, target_len, syn_hop, search_radius
        )
    ro_out = np.empty(target_len, dtype=np.float32)
    ro_out.flags.writeable = False
    with pytest.raises((BufferError, ValueError)):
        _wsola_accel.wsola_stretch(
            tone, window, 1.5, target_len, syn_hop, search_radius, ro_out
        )


@pytest.mark.parametrize("speed", [0.5, 0.75, 1.25, 1.35, 1.5, 1.75, 2.0])
def test_native_wsola_numerical_parity_with_numpy_and_fallback(speed, monkeypatch):
    from app import tts_engine as tts_mod
    from app.tts_engine import _adjust_speed_wsola_numpy, adjust_speed_wsola

    assert tts_mod._wsola_accel is not None

    rate = 24000
    t = np.arange(int(rate * 1.2), dtype=np.float32) / rate

    # 1. Modulated multi-harmonic speech-like signal
    speech_like = (
        (
            0.55 * np.sin(2.0 * np.pi * 145.0 * t)
            + 0.25 * np.sin(2.0 * np.pi * 290.0 * t + 0.35)
            + 0.12 * np.cos(2.0 * np.pi * 580.0 * t)
        )
        * (0.65 + 0.35 * np.sin(2.0 * np.pi * 4.0 * t))
    ).astype(np.float32)

    # 2. Exact 200 Hz + 400 Hz periodic waveform (period = 120 samples == search_radius),
    # exercising multiple close contenders within the 2e-6 tie-breaker window.
    close_contender_periodic = (
        0.6 * np.sin(2.0 * np.pi * 200.0 * t) + 0.3 * np.cos(2.0 * np.pi * 400.0 * t)
    ).astype(np.float32)

    # 3. Pure silence and voiced audio flanked by silent/zero regions.
    pure_silence = np.zeros(rate, dtype=np.float32)
    gapped_silence = np.concatenate([
        np.zeros(rate // 3, dtype=np.float32),
        0.7 * np.sin(2.0 * np.pi * 220.0 * np.arange(rate // 3, dtype=np.float32) / rate),
        np.zeros(rate // 3, dtype=np.float32),
    ]).astype(np.float32)

    for waveform in (speech_like, close_contender_periodic, pure_silence, gapped_silence):
        native_out = adjust_speed_wsola(waveform, speed=speed, sample_rate=rate)
        numpy_out = _adjust_speed_wsola_numpy(waveform, speed=speed, sample_rate=rate)
        assert native_out.dtype == np.float32
        assert numpy_out.dtype == np.float32
        assert native_out.shape == numpy_out.shape
        assert np.allclose(native_out, numpy_out, atol=1e-5)

    # Verify `adjust_speed_wsola` falls back seamlessly to `_adjust_speed_wsola_numpy`
    # when `_wsola_accel` is unavailable.
    monkeypatch.setattr(tts_mod, "_wsola_accel", None)
    fallback_out = adjust_speed_wsola(speech_like, speed=speed, sample_rate=rate)
    expected_np = _adjust_speed_wsola_numpy(speech_like, speed=speed, sample_rate=rate)
    assert np.array_equal(fallback_out, expected_np)


@pytest.mark.parametrize("speed", [1e20, 1e308])
def test_native_wsola_extreme_finite_speeds_terminate_cleanly_on_hop_zero(speed):
    from app import _wsola_accel
    from app.tts_engine import _adjust_speed_wsola_numpy, _wsola_hann_window, adjust_speed_wsola

    rate = 24000
    frame_len = int(rate * 0.04)
    syn_hop = frame_len // 4
    search_radius = frame_len // 8
    window = _wsola_hann_window(frame_len)
    tone = (0.7 * np.sin(2.0 * np.pi * 220.0 * np.arange(rate, dtype=np.float32) / rate)).astype(
        np.float32
    )
    target_len = max(frame_len, int(round(tone.size / speed)))
    assert target_len == frame_len

    # Direct C extension calls (6-arg bytes return & 7-arg preallocated buffer)
    raw_bytes = _wsola_accel.wsola_stretch(
        tone, window, speed, target_len, syn_hop, search_radius
    )
    from_bytes = np.frombuffer(raw_bytes, dtype=np.float32)
    assert from_bytes.size == frame_len

    out_buf = np.full(frame_len * 2, np.nan, dtype=np.float32)
    final_len = _wsola_accel.wsola_stretch(
        tone, window, speed, frame_len * 2, syn_hop, search_radius, out_buf
    )
    assert final_len == frame_len
    assert np.array_equal(from_bytes, out_buf[:final_len])

    # High-level wrapper and pure-NumPy reference must both terminate on hop 0 and match
    native_out = adjust_speed_wsola(tone, speed=speed, sample_rate=rate)
    numpy_out = _adjust_speed_wsola_numpy(tone, speed=speed, sample_rate=rate)
    assert native_out.shape == (frame_len,)
    assert numpy_out.shape == (frame_len,)
    assert np.isfinite(native_out).all()
    assert np.allclose(from_bytes, numpy_out, atol=1e-6)
    assert np.allclose(native_out, numpy_out, atol=1e-6)


def test_native_wsola_rejects_non_float32_buffers_without_leaking_exports(monkeypatch):
    import sys
    import sysconfig

    from app import _wsola_accel
    from app.tts_engine import _wsola_hann_window
    from scripts.build_native_accel import _resolve_compiler

    rate = 24000
    frame_len = int(rate * 0.04)
    syn_hop = frame_len // 4
    search_radius = frame_len // 8
    target_len = frame_len * 2
    window = _wsola_hann_window(frame_len)
    valid_audio = np.zeros(frame_len * 4, dtype=np.float32)

    int32_buf = np.zeros(1024, dtype=np.int32)
    ref_before = sys.getrefcount(int32_buf)
    for _ in range(8):
        with pytest.raises(TypeError):
            _wsola_accel.wsola_stretch(
                int32_buf, window, 1.25, target_len, syn_hop, search_radius
            )
    assert sys.getrefcount(int32_buf) == ref_before

    # Untyped raw byte containers (`bytearray`, `bytes`, `memoryview`) must raise TypeError
    # and release every acquired Py_buffer export (resizing a bytearray raises BufferError if leaked).
    ba_audio = bytearray(1024)
    ba_window = bytearray(frame_len * 4)
    ba_out = bytearray(target_len * 4)

    with pytest.raises(TypeError):
        _wsola_accel.wsola_stretch(ba_audio, window, 1.25, target_len, syn_hop, search_radius)
    ba_audio.clear()

    with pytest.raises(TypeError):
        _wsola_accel.wsola_stretch(valid_audio, ba_window, 1.25, target_len, syn_hop, search_radius)
    ba_window.clear()

    with pytest.raises(TypeError):
        _wsola_accel.wsola_stretch(
            valid_audio, window, 1.25, target_len, syn_hop, search_radius, ba_out
        )
    ba_out.clear()

    with pytest.raises(TypeError):
        _wsola_accel.wsola_stretch(
            memoryview(b"\x00" * 4096), window, 1.25, target_len, syn_hop, search_radius
        )

    # Multi-token sysconfig CC launchers (e.g. `env cc`) preserve all argv tokens.
    monkeypatch.delenv("CC", raising=False)
    monkeypatch.setattr(
        sysconfig,
        "get_config_var",
        lambda name: "env cc" if name == "CC" else None,
    )
    assert _resolve_compiler() == ["env", "cc"]


def test_phonon_tts_engine_auto_selects_apple_silicon_metal_and_falls_back_cleanly(monkeypatch):
    from app import tts_engine as tts_mod

    init_calls = []

    class MetalAwareFakeTTS:
        def __init__(self, model, *, lang, quant=None, device=None):
            init_calls.append((model, lang, quant, device))
            if device == "metal" and quant is not None and str(quant).startswith("q"):
                raise NotImplementedError("quantization (q8_0) is CPU/CUDA only, not Metal")
            if model == "q8-only-offline-model" and device == "metal":
                raise FileNotFoundError("model.safetensors missing offline")
            self.device = "Metal (Apple M3 Pro)" if device == "metal" else "cpu"

        def stream(self, text, voice):
            yield np.full(1600, 0.2, dtype=np.float32)

    fake_ptts = SimpleNamespace(
        TTS=MetalAwareFakeTTS,
        available_devices=lambda: ["metal", "cpu"],
    )
    monkeypatch.setattr(tts_mod, "_import_ptts", lambda: fake_ptts)
    monkeypatch.setattr(
        tts_mod,
        "get_settings",
        lambda: SimpleNamespace(
            phonon_sample_rate=24000,
            phonon_voice="Easton",
            phonon_lang="en",
            phonon_model="hf://gradium/phonon-31m-en",
            phonon_quant="q8",
            phonon_offline=True,
            reader_tts_device="auto",
        ),
    )

    engine = PhononTTSEngine()
    wav = engine.synthesize_wav("Hello Metal GPU", voice="Easton", model="metal-ready-model")
    assert wav.startswith(b"RIFF")
    assert init_calls == [("metal-ready-model", "en", None, "metal")]
    assert engine.active_device_description() == "Metal (Apple M3 Pro)"

    # When offline cache only has q8 GGUF without safetensors, auto mode falls back to q8 CPU cleanly.
    init_calls.clear()
    wav_fallback = engine.synthesize_wav("Offline q8 fallback", voice="Easton", model="q8-only-offline-model")
    assert wav_fallback.startswith(b"RIFF")
    assert init_calls == [
        ("q8-only-offline-model", "en", None, "metal"),
        ("q8-only-offline-model", "en", "q8", "cpu"),
    ]
