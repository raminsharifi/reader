//! Canonical 24 kHz 16-bit mono RIFF/WAVE parser, encoder, resampler, WSOLA time-stretcher,
//! and warm multi-harmonic syllable-cadenced pure-Rust fallback synthesizer.

use std::f64::consts::PI;

use thiserror::Error;

/// Canonical Phonon audio sample rate (24,000 Hz).
pub const CANONICAL_SAMPLE_RATE: u32 = 24_000;
/// Minimum playback speed multiplier.
pub const MIN_SPEED: f64 = 0.5;
/// Maximum playback speed multiplier.
pub const MAX_SPEED: f64 = 2.0;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum WavError {
    #[error("Invalid WAV file: {0}")]
    InvalidFormat(String),
}

/// Decoded mono floating-point (`[-1.0, 1.0]`) audio extracted from a RIFF/WAVE buffer.
#[derive(Debug, Clone)]
pub struct DecodedWav {
    pub sample_rate: u32,
    pub channels: u16,
    pub mono_samples: Vec<f32>,
}

/// Encode mono `f32` samples (`[-1.0, 1.0]`) into a canonical 44-byte RIFF/WAVE 16-bit LE buffer.
pub fn encode_pcm16_mono_wav(samples: &[f32], sample_rate: u32) -> Vec<u8> {
    let rate = if sample_rate == 0 {
        CANONICAL_SAMPLE_RATE
    } else {
        sample_rate
    };
    let data_bytes_len = samples.len().saturating_mul(2);
    let data_size_u32 = u32::try_from(data_bytes_len).unwrap_or(u32::MAX - 36);
    let riff_chunk_size = 36u32.saturating_add(data_size_u32);
    let channels: u16 = 1;
    let bits_per_sample: u16 = 16;
    let block_align: u16 = channels * (bits_per_sample / 8);
    let byte_rate: u32 = rate.saturating_mul(u32::from(block_align));

    let mut out = Vec::with_capacity(44 + data_bytes_len);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_chunk_size.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM format tag
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&block_align.to_le_bytes());
    out.extend_from_slice(&bits_per_sample.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_size_u32.to_le_bytes());

    for &sample in samples {
        let clamped = if sample.is_finite() {
            sample.clamp(-1.0, 1.0)
        } else {
            0.0
        };
        let quantized = (clamped * 32767.0).round() as i16;
        out.extend_from_slice(&quantized.to_le_bytes());
    }
    out
}

/// Build a valid 50 ms silent canonical 24 kHz mono PCM16 WAV buffer (for empty/whitespace input).
pub fn silent_wav_50ms() -> Vec<u8> {
    let frames = (CANONICAL_SAMPLE_RATE as usize) / 20; // 1200 frames = 50 ms
    encode_pcm16_mono_wav(&vec![0.0f32; frames], CANONICAL_SAMPLE_RATE)
}

/// Parse a RIFF/WAVE byte slice (supporting arbitrary padding chunks like macOS `FLLR`, `JUNK`,
/// `LIST`, PCM16 or IEEE Float32, mono or multi-channel) into mono `f32` samples.
pub fn decode_wav_to_mono_f32(bytes: &[u8]) -> Result<DecodedWav, WavError> {
    if bytes.len() < 44 {
        return Err(WavError::InvalidFormat("buffer shorter than 44 bytes".into()));
    }
    if &bytes[0..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err(WavError::InvalidFormat("missing RIFF/WAVE magic header".into()));
    }

    let mut offset = 12usize;
    let mut format_tag: Option<u16> = None;
    let mut channels: u16 = 0;
    let mut sample_rate: u32 = 0;
    let mut bits_per_sample: u16 = 0;
    let mut data_slice: Option<&[u8]> = None;

    while offset.saturating_add(8) <= bytes.len() {
        let chunk_id = &bytes[offset..offset + 4];
        let chunk_size = u32::from_le_bytes([
            bytes[offset + 4],
            bytes[offset + 5],
            bytes[offset + 6],
            bytes[offset + 7],
        ]) as usize;
        let payload_start = offset + 8;
        let available = bytes.len().saturating_sub(payload_start);

        if chunk_id == b"fmt " {
            if chunk_size < 16 || available < 16 {
                return Err(WavError::InvalidFormat("truncated fmt chunk".into()));
            }
            let fmt = &bytes[payload_start..payload_start + 16];
            let mut tag = u16::from_le_bytes([fmt[0], fmt[1]]);
            channels = u16::from_le_bytes([fmt[2], fmt[3]]);
            sample_rate = u32::from_le_bytes([fmt[4], fmt[5], fmt[6], fmt[7]]);
            bits_per_sample = u16::from_le_bytes([fmt[14], fmt[15]]);
            // WAVE_FORMAT_EXTENSIBLE (0xFFFE) stores real subformat in bytes 24..26.
            if tag == 0xFFFE && chunk_size >= 26 && available >= 26 {
                tag = u16::from_le_bytes([
                    bytes[payload_start + 24],
                    bytes[payload_start + 25],
                ]);
            }
            format_tag = Some(tag);
        } else if chunk_id == b"data" {
            // Some CLI synthesizers (like streaming espeak-ng) write placeholder huge data sizes;
            // clamp gracefully to actual remaining bytes.
            let actual_len = chunk_size.min(available);
            data_slice = Some(&bytes[payload_start..payload_start + actual_len]);
            break;
        }

        let padded = chunk_size.saturating_add(chunk_size & 1);
        if padded > available {
            break;
        }
        offset = payload_start + padded;
    }

    let tag = format_tag.ok_or_else(|| WavError::InvalidFormat("missing fmt chunk".into()))?;
    let raw_data =
        data_slice.ok_or_else(|| WavError::InvalidFormat("missing data chunk".into()))?;
    if channels == 0 || sample_rate == 0 {
        return Err(WavError::InvalidFormat(
            "invalid channel count or sample rate".into(),
        ));
    }

    let ch_usize = usize::from(channels);
    let mono_samples = match (tag, bits_per_sample) {
        (1, 16) => {
            let frame_bytes = 2 * ch_usize;
            if raw_data.len() < frame_bytes {
                return Err(WavError::InvalidFormat("empty PCM16 audio data".into()));
            }
            let frame_count = raw_data.len() / frame_bytes;
            let mut out = Vec::with_capacity(frame_count);
            for frame_idx in 0..frame_count {
                let base = frame_idx * frame_bytes;
                let mut sum = 0.0f32;
                for c in 0..ch_usize {
                    let pos = base + c * 2;
                    let s = i16::from_le_bytes([raw_data[pos], raw_data[pos + 1]]);
                    sum += f32::from(s) / 32768.0;
                }
                out.push(sum / (channels as f32));
            }
            out
        }
        (3, 32) => {
            let frame_bytes = 4 * ch_usize;
            if raw_data.len() < frame_bytes {
                return Err(WavError::InvalidFormat("empty Float32 audio data".into()));
            }
            let frame_count = raw_data.len() / frame_bytes;
            let mut out = Vec::with_capacity(frame_count);
            for frame_idx in 0..frame_count {
                let base = frame_idx * frame_bytes;
                let mut sum = 0.0f32;
                for c in 0..ch_usize {
                    let pos = base + c * 4;
                    let s = f32::from_le_bytes([
                        raw_data[pos],
                        raw_data[pos + 1],
                        raw_data[pos + 2],
                        raw_data[pos + 3],
                    ]);
                    if s.is_finite() {
                        sum += s.clamp(-1.0, 1.0);
                    }
                }
                out.push(sum / (channels as f32));
            }
            out
        }
        _ => {
            return Err(WavError::InvalidFormat(format!(
                "unsupported WAV encoding (tag={tag}, bits={bits_per_sample})"
            )));
        }
    };

    if mono_samples.is_empty() {
        return Err(WavError::InvalidFormat("decoded zero audio frames".into()));
    }

    Ok(DecodedWav {
        sample_rate,
        channels,
        mono_samples,
    })
}

/// Validate a WAV response and normalize it into a canonical 44-byte mono PCM16 WAV buffer.
/// If `target_rate` is `Some(rate)`, resamples cleanly to `rate` when needed.
pub fn normalize_wav_bytes(
    raw_wav: &[u8],
    target_rate: Option<u32>,
    speed_stretch: Option<f64>,
) -> Result<Vec<u8>, WavError> {
    let decoded = decode_wav_to_mono_f32(raw_wav)?;
    let mut samples = decoded.mono_samples;
    let mut rate = decoded.sample_rate;

    if let Some(speed) = speed_stretch
        && (speed - 1.0).abs() > 1e-3
    {
        samples = adjust_speed_wsola(&samples, speed, rate);
    }

    if let Some(desired_rate) = target_rate
        && desired_rate > 0
        && desired_rate != rate
    {
        samples = resample_mono(&samples, rate, desired_rate);
        rate = desired_rate;
    }

    Ok(encode_pcm16_mono_wav(&samples, rate))
}

/// Smooth Catmull-Rom / Hermite 4-point resampler for converting e.g. 22050 Hz -> 24000 Hz.
pub fn resample_mono(samples: &[f32], src_rate: u32, dst_rate: u32) -> Vec<f32> {
    if samples.is_empty() || src_rate == 0 || dst_rate == 0 || src_rate == dst_rate {
        return samples.to_vec();
    }
    let ratio = f64::from(src_rate) / f64::from(dst_rate);
    let out_len = ((samples.len() as f64) / ratio).round().max(1.0) as usize;
    let last = samples.len() - 1;
    let mut out = Vec::with_capacity(out_len);

    for i in 0..out_len {
        let src_pos = (i as f64) * ratio;
        let idx = (src_pos.floor() as usize).min(last);
        let frac = (src_pos - (idx as f64)) as f32;

        let p0 = samples[idx.saturating_sub(1)];
        let p1 = samples[idx];
        let p2 = samples[(idx + 1).min(last)];
        let p3 = samples[(idx + 2).min(last)];

        let c0 = p1;
        let c1 = 0.5 * (p2 - p0);
        let c2 = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
        let c3 = 0.5 * (p3 - p0) + 1.5 * (p1 - p2);
        let val = ((c3 * frac + c2) * frac + c1) * frac + c0;
        out.push(val.clamp(-1.0, 1.0));
    }
    out
}

/// Pitch-preserving Hann-windowed WSOLA time-stretcher matching `backend/app/tts_engine.py`.
pub fn adjust_speed_wsola(audio: &[f32], speed: f64, sample_rate: u32) -> Vec<f32> {
    let clamped_speed = speed.clamp(MIN_SPEED, MAX_SPEED);
    if audio.is_empty() || (clamped_speed - 1.0).abs() <= 1e-3 {
        return audio.to_vec();
    }

    let rate = if sample_rate == 0 {
        CANONICAL_SAMPLE_RATE
    } else {
        sample_rate
    };
    let frame_len = ((rate as usize) * 40 / 1000).max(256); // 40 ms
    let syn_hop = frame_len / 4; // 10 ms (75% overlap)
    let search_radius = (frame_len / 8).max(32); // 5 ms

    if audio.len() < frame_len * 2 {
        let dst_rate = ((rate as f64) / clamped_speed).round().max(1000.0) as u32;
        return resample_mono(audio, rate, dst_rate);
    }

    let window: Vec<f32> = (0..frame_len)
        .map(|i| (0.5 - 0.5 * (2.0 * PI * (i as f64) / (frame_len as f64)).cos()) as f32)
        .collect();

    let target_len = ((audio.len() as f64) / clamped_speed)
        .round()
        .max(frame_len as f64) as usize;
    let mut out = vec![0.0f32; target_len + frame_len];
    let mut weights = vec![0.0f32; target_len + frame_len];

    for i in 0..frame_len {
        out[i] = audio[i] * window[i];
        weights[i] = window[i];
    }

    let mut out_pos = syn_hop;
    let mut ana_pos_f = (syn_hop as f64) * clamped_speed;
    let ref_len = syn_hop;
    let max_start = audio.len() - frame_len;
    let mut ref_buf = vec![0.0f32; ref_len];

    while out_pos < target_len {
        let expected = ana_pos_f.round() as usize;
        if expected > max_start {
            break;
        }
        let low = expected.saturating_sub(search_radius);
        let high = (expected + search_radius).min(max_start);

        let mut best_pos = expected;
        if high > low {
            let mut ref_sq = 0.0f64;
            for i in 0..ref_len {
                let w = weights[out_pos + i];
                let v = if w > 1e-6 { out[out_pos + i] / w } else { 0.0 };
                ref_buf[i] = v;
                ref_sq += f64::from(v) * f64::from(v);
            }
            if ref_sq > 1e-12 {
                let ref_norm = ref_sq.sqrt();
                let mut best_score = -2.0f64;
                let mut cand = low;
                while cand <= high {
                    let slice = &audio[cand..cand + ref_len];
                    let mut dot = 0.0f64;
                    let mut cand_sq = 0.0f64;
                    for i in 0..ref_len {
                        let a = f64::from(slice[i]);
                        dot += a * f64::from(ref_buf[i]);
                        cand_sq += a * a;
                    }
                    let denom = ref_norm * cand_sq.sqrt() + 1e-8;
                    let score = dot / denom;
                    if score > best_score {
                        best_score = score;
                        best_pos = cand;
                    }
                    cand += 2;
                }
            }
        }

        for i in 0..frame_len {
            let w = window[i];
            out[out_pos + i] += audio[best_pos + i] * w;
            weights[out_pos + i] += w;
        }

        out_pos += syn_hop;
        ana_pos_f += (syn_hop as f64) * clamped_speed;
    }

    let final_len = target_len.min(out_pos + frame_len - syn_hop);
    let mut result = Vec::with_capacity(final_len);
    for i in 0..final_len {
        let w = weights[i].max(1e-6);
        result.push((out[i] / w).clamp(-1.0, 1.0));
    }
    result
}

/// Pure-Rust warm, syllable-cadenced multi-harmonic voiced envelope 24 kHz PCM16 WAV synthesizer.
///
/// Used on headless Linux systems when neither `audiocpp_server`, `piper`, nor `espeak-ng` is
/// installed, guaranteeing valid, pleasant, non-harsh 24 kHz mono RIFF WAV audio everywhere.
pub fn synthesize_pure_rust_voiced_wav(text: &str, voice: &str, speed: f64) -> Vec<u8> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return silent_wav_50ms();
    }

    let clamped_speed = speed.clamp(MIN_SPEED, MAX_SPEED);
    let base_f0 = match voice.trim().to_ascii_lowercase().as_str() {
        "emma" | "kelly" | "mila" => 204.0,
        "jack" => 132.0,
        "leo" => 156.0,
        _ => 146.0, // Easton / default warm baritone
    };

    let is_question = trimmed.ends_with('?');
    let tokens = split_into_cadence_events(trimmed);
    let rate = CANONICAL_SAMPLE_RATE as f64;
    let max_samples = (CANONICAL_SAMPLE_RATE as usize) * 10; // cap fallback buffer at 10s
    let mut samples: Vec<f32> = Vec::with_capacity((CANONICAL_SAMPLE_RATE as usize) * 2);

    let total_syllables = tokens
        .iter()
        .filter_map(|ev| match ev {
            CadenceEvent::Syllable { pitch_offset } => Some(*pitch_offset),
            CadenceEvent::PauseMs(_) => None,
        })
        .count()
        .max(1);

    let mut syl_index = 0usize;
    let mut phase = 0.0f64;

    for event in tokens {
        if samples.len() >= max_samples {
            break;
        }
        match event {
            CadenceEvent::PauseMs(ms) => {
                let pause_frames =
                    (((ms as f64) / 1000.0 / clamped_speed) * rate).round() as usize;
                let capped = pause_frames.min(max_samples.saturating_sub(samples.len()));
                samples.extend(std::iter::repeat_n(0.0f32, capped));
            }
            CadenceEvent::Syllable { pitch_offset } => {
                let progress = (syl_index as f64) / (total_syllables as f64);
                syl_index += 1;

                // Natural prosodic contour: slight declarative declination, or rise on '?'.
                let contour = if is_question {
                    1.0 - 0.06 * progress + 0.16 * progress.powi(3)
                } else {
                    1.04 - 0.12 * progress
                };
                let target_f0 = base_f0 * contour * (1.0 + pitch_offset);

                let dur_sec = (0.105 / clamped_speed).clamp(0.045, 0.24);
                let frame_count = ((dur_sec * rate).round() as usize)
                    .max(240)
                    .min(max_samples.saturating_sub(samples.len()));
                let attack = (frame_count / 4).max(48);
                let release = (frame_count / 3).max(64);

                for n in 0..frame_count {
                    // Raised-cosine envelope eliminates all onset/offset clicks.
                    let env = if n < attack {
                        0.5 * (1.0 - (PI * (n as f64) / (attack as f64)).cos())
                    } else if n + release > frame_count {
                        let rem = frame_count - n;
                        0.5 * (1.0 - (PI * (rem as f64) / (release as f64)).cos())
                    } else {
                        1.0
                    };

                    // Subtle natural vibrato (5.2 Hz, +/- 0.8%) for warmth.
                    let t = (samples.len() as f64) / rate;
                    let vibrato = 1.0 + 0.008 * (2.0 * PI * 5.2 * t).sin();
                    let inst_f0 = target_f0 * vibrato;
                    phase += 2.0 * PI * inst_f0 / rate;
                    if phase > 2.0 * PI {
                        phase -= 2.0 * PI;
                    }

                    // Soft formant-tapered harmonic series (warm vowel timbre, zero harsh buzz).
                    let harmonic = 1.00 * phase.sin()
                        + 0.42 * (2.0 * phase).sin()
                        + 0.16 * (3.0 * phase).sin()
                        + 0.06 * (4.0 * phase).sin();

                    let sample = (0.20 * env * harmonic).clamp(-0.95, 0.95) as f32;
                    samples.push(sample);
                }

                // Short 14 ms inter-syllable articulation dip.
                let gap = (((0.014 / clamped_speed) * rate).round() as usize)
                    .min(max_samples.saturating_sub(samples.len()));
                samples.extend(std::iter::repeat_n(0.0f32, gap));
            }
        }
    }

    if samples.is_empty() {
        return silent_wav_50ms();
    }
    encode_pcm16_mono_wav(&samples, CANONICAL_SAMPLE_RATE)
}

enum CadenceEvent {
    Syllable { pitch_offset: f64 },
    PauseMs(u32),
}

fn split_into_cadence_events(text: &str) -> Vec<CadenceEvent> {
    let mut events = Vec::new();
    for raw_word in text.split_whitespace() {
        let syllables = estimate_syllables(raw_word);
        let word_hash = raw_word
            .bytes()
            .fold(0u32, |acc, b| acc.wrapping_mul(31).wrapping_add(u32::from(b)));
        for s in 0..syllables {
            // Stress first syllable slightly higher than trailing syllables.
            let stress = if s == 0 { 0.035 } else { -0.015 };
            let micro = (((word_hash.wrapping_add(s as u32) % 9) as f64) - 4.0) * 0.006;
            events.push(CadenceEvent::Syllable {
                pitch_offset: stress + micro,
            });
        }

        if raw_word.ends_with(['.', '!', '?']) {
            events.push(CadenceEvent::PauseMs(160));
        } else if raw_word.ends_with([',', ';', ':', '—']) {
            events.push(CadenceEvent::PauseMs(85));
        } else {
            events.push(CadenceEvent::PauseMs(32));
        }

        if events.len() >= 160 {
            break;
        }
    }
    if events.is_empty() {
        events.push(CadenceEvent::Syllable { pitch_offset: 0.0 });
    }
    events
}

fn estimate_syllables(word: &str) -> usize {
    let mut count = 0usize;
    let mut prev_vowel = false;
    let cleaned: String = word
        .chars()
        .filter(|c| c.is_ascii_alphabetic())
        .map(|c| c.to_ascii_lowercase())
        .collect();
    if cleaned.is_empty() {
        return 1;
    }
    for ch in cleaned.chars() {
        let is_v = matches!(ch, 'a' | 'e' | 'i' | 'o' | 'u' | 'y');
        if is_v && !prev_vowel {
            count += 1;
        }
        prev_vowel = is_v;
    }
    if cleaned.ends_with('e') && count > 1 {
        count -= 1;
    }
    count.clamp(1, 5)
}
