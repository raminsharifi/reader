use std::f64::consts::PI;
use std::io::{BufWriter, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use tempfile::Builder as TempFileBuilder;

use crate::error::{EngineError, EngineResult};
use crate::models::DocumentSection;

/// Canonical Phonon TTS audio sample rate (24 kHz mono 16-bit PCM).
pub const SAMPLE_RATE: u32 = 24_000;

/// Minimum recommended playback speed multiplier.
pub const MIN_SPEED: f64 = 0.5;

/// Maximum recommended playback speed multiplier.
pub const MAX_SPEED: f64 = 2.0;

/// Inter-sentence silence gap inserted during section WAV export (`180 ms`).
pub const EXPORT_SILENCE_SECONDS: f64 = 0.18;

fn safe_round_to_usize(x: f64) -> Option<usize> {
    if !x.is_finite() || x < 0.0 || x > (isize::MAX as f64) {
        return None;
    }
    Some(x.round() as usize)
}

fn round_half_to_even_usize(x: f64) -> Option<usize> {
    if !x.is_finite() || x < 0.0 || x > ((isize::MAX - 2) as f64) {
        return None;
    }
    let fl = x.floor();
    let diff = x - fl;
    let base = fl as usize;
    if diff < 0.5 {
        Some(base)
    } else if diff > 0.5 {
        Some(base + 1)
    } else if base & 1 == 1 {
        Some(base + 1)
    } else {
        Some(base)
    }
}

fn f32_to_i16_clamped(v: f32) -> i16 {
    if !v.is_finite() {
        return 0;
    }
    let scaled = (f64::from(v.clamp(-1.0, 1.0)) * 32767.0).round();
    scaled.clamp(-32768.0, 32767.0) as i16
}

fn linear_resample_f32_to_len(samples: &[f32], target_len: usize) -> Vec<f32> {
    if samples.is_empty() || target_len == 0 {
        return Vec::new();
    }
    if samples.len() == 1 || target_len == 1 {
        return vec![samples[0]; target_len];
    }
    let src_last = (samples.len() - 1) as f64;
    let dst_last = (target_len - 1) as f64;
    let mut out = Vec::with_capacity(target_len);
    for i in 0..target_len {
        let pos = (i as f64) * src_last / dst_last;
        let idx0 = (pos.floor() as usize).min(samples.len() - 1);
        let idx1 = (idx0 + 1).min(samples.len() - 1);
        let frac = (pos - (idx0 as f64)) as f32;
        out.push(samples[idx0] * (1.0 - frac) + samples[idx1] * frac);
    }
    out
}

/// Linearly resample mono 16-bit PCM from `src_rate` to `dst_rate`.
pub fn resample_pcm16(samples: &[i16], src_rate: u32, dst_rate: u32) -> Vec<i16> {
    if samples.is_empty() || src_rate == 0 || dst_rate == 0 || src_rate == dst_rate {
        return samples.to_vec();
    }
    let ratio = f64::from(dst_rate) / f64::from(src_rate);
    let Some(target_len) = safe_round_to_usize((samples.len() as f64) * ratio) else {
        return samples.to_vec();
    };
    let target_len = target_len.max(1);
    if samples.len() == 1 || target_len == 1 {
        return vec![samples[0]; target_len];
    }

    let src_last = (samples.len() - 1) as f64;
    let dst_last = (target_len - 1) as f64;
    let mut out = Vec::with_capacity(target_len);
    for i in 0..target_len {
        let pos = (i as f64) * src_last / dst_last;
        let idx0 = (pos.floor() as usize).min(samples.len() - 1);
        let idx1 = (idx0 + 1).min(samples.len() - 1);
        let frac = pos - (idx0 as f64);
        let interp = f64::from(samples[idx0]) * (1.0 - frac) + f64::from(samples[idx1]) * frac;
        out.push(interp.round().clamp(-32768.0, 32767.0) as i16);
    }
    out
}

/// Pitch-preserving Hann-windowed WSOLA time-stretching (`20 ms` window, `10 ms` synthesis hop,
/// `±6 ms` search tolerance, step-2 normalized cross-correlation, non-finite & extreme speed safe).
pub fn adjust_speed_wsola(samples: &[i16], sample_rate: u32, speed: f64) -> Vec<i16> {
    if samples.is_empty() || sample_rate == 0 || !speed.is_finite() || speed <= 0.0 {
        return samples.to_vec();
    }
    if (speed - 1.0).abs() <= 1e-3 {
        return samples.to_vec();
    }

    // Clamp extreme multipliers so target buffer length never overflows or starves memory.
    let eff_speed = speed.clamp(0.1, 10.0);

    // 20 ms window (even), 10 ms synthesis hop, ±6 ms search tolerance.
    let mut frame_len = safe_round_to_usize(f64::from(sample_rate) * 0.020)
        .unwrap_or(480)
        .max(32);
    if !frame_len.is_multiple_of(2) {
        frame_len += 1;
    }
    let syn_hop = (frame_len / 2).max(1);
    let search_radius = safe_round_to_usize(f64::from(sample_rate) * 0.006)
        .unwrap_or(144)
        .max(2);

    let audio: Vec<f32> = samples
        .iter()
        .map(|&s| f32::from(s) / 32768.0)
        .collect();
    let n_samples = audio.len();

    let Some(raw_target_len) = safe_round_to_usize((n_samples as f64) / eff_speed) else {
        return samples.to_vec();
    };

    if n_samples < frame_len.saturating_mul(2) {
        let short_target = raw_target_len.max(1);
        return linear_resample_f32_to_len(&audio, short_target)
            .into_iter()
            .map(f32_to_i16_clamped)
            .collect();
    }

    let target_len = raw_target_len.max(frame_len);
    let Some(out_cap) = target_len.checked_add(frame_len) else {
        return samples.to_vec();
    };

    let window: Vec<f32> = (0..frame_len)
        .map(|j| (0.5 - 0.5 * (2.0 * PI * (j as f64) / (frame_len as f64)).cos()) as f32)
        .collect();

    let mut out = vec![0.0f32; out_cap];
    let mut weights = vec![0.0f32; out_cap];

    for j in 0..frame_len {
        out[j] = audio[j] * window[j];
        weights[j] = window[j];
    }

    let ref_len = syn_hop;
    let norms_len = n_samples - ref_len + 1;
    let mut cum_sq = vec![0.0f64; n_samples + 1];
    for i in 0..n_samples {
        let s = f64::from(audio[i]);
        cum_sq[i + 1] = cum_sq[i] + s * s;
    }
    let mut window_norms = vec![0.0f32; norms_len];
    for i in 0..norms_len {
        let diff = cum_sq[i + ref_len] - cum_sq[i];
        window_norms[i] = if diff > 0.0 { diff.sqrt() as f32 } else { 0.0 };
    }
    drop(cum_sq);

    let mut ref_buf = vec![0.0f32; ref_len];
    let mut scores = Vec::with_capacity(search_radius + 2);

    let mut out_pos = syn_hop;
    let ana_step = (syn_hop as f64) * eff_speed;
    let mut ana_pos_f = ana_step;
    let max_start = n_samples - frame_len;
    let eps = 1e-8f32;

    while out_pos < target_len {
        if !ana_pos_f.is_finite() || ana_pos_f < 0.0 || ana_pos_f > (max_start as f64) + 1.0 {
            break;
        }
        let Some(expected) = round_half_to_even_usize(ana_pos_f) else {
            break;
        };
        if expected > max_start {
            break;
        }

        let low = expected.saturating_sub(search_radius);
        let high = (expected + search_radius).min(max_start);
        let mut best_pos = expected;

        if high > low {
            let mut ref_sq = 0.0f64;
            for j in 0..ref_len {
                let w = weights[out_pos + j];
                let r = if w > 1e-6 { out[out_pos + j] / w } else { 0.0 };
                ref_buf[j] = r;
                ref_sq += f64::from(r) * f64::from(r);
            }

            if ref_sq > 1e-12 {
                let ref_norm = ref_sq.sqrt() as f32;
                let n_cands = (high - low) / 2 + 1;
                scores.clear();
                let mut winner = 0usize;
                let mut win_score = -2.0f32;

                for c in 0..n_cands {
                    let pos = low + 2 * c;
                    let cand = &audio[pos..pos + ref_len];
                    let mut dot_val = 0.0f32;
                    for j in 0..ref_len {
                        dot_val += cand[j] * ref_buf[j];
                    }
                    let score = dot_val / (ref_norm * window_norms[pos] + eps);
                    scores.push(score);
                    if c == 0 || score > win_score {
                        win_score = score;
                        winner = c;
                    }
                }

                let threshold = f64::from(win_score) - 2e-6;
                let contender_count = scores
                    .iter()
                    .filter(|&&s| f64::from(s) >= threshold)
                    .count();

                if contender_count > 1 {
                    let mut best_exact = -1.0f64;
                    let ref_norm_f = f64::from(ref_norm);
                    for (c, &s) in scores.iter().enumerate() {
                        if f64::from(s) >= threshold {
                            let pos = low + 2 * c;
                            let cand = &audio[pos..pos + ref_len];
                            let mut dot_exact = 0.0f64;
                            for j in 0..ref_len {
                                dot_exact += f64::from(ref_buf[j]) * f64::from(cand[j]);
                            }
                            let score_exact =
                                dot_exact / (ref_norm_f * f64::from(window_norms[pos]) + 1e-8);
                            if score_exact > best_exact {
                                best_exact = score_exact;
                                best_pos = pos;
                            }
                        }
                    }
                } else if f64::from(win_score) > -1.0 {
                    best_pos = low + 2 * winner;
                }
            }
        }

        let best_frame = &audio[best_pos..best_pos + frame_len];
        let out_slice = &mut out[out_pos..out_pos + frame_len];
        let w_slice = &mut weights[out_pos..out_pos + frame_len];
        for j in 0..frame_len {
            let w = window[j];
            out_slice[j] += best_frame[j] * w;
            w_slice[j] += w;
        }

        out_pos += syn_hop;
        ana_pos_f += ana_step;
    }

    let tail_len = out_pos + frame_len - syn_hop;
    let final_len = target_len.min(tail_len);
    let mut result = Vec::with_capacity(final_len);
    for i in 0..final_len {
        let w = weights[i].max(1e-6);
        result.push(f32_to_i16_clamped(out[i] / w));
    }
    result
}

fn build_wav_header(data_size: u32, sample_rate: u32) -> [u8; 44] {
    let channels: u16 = 1;
    let bits_per_sample: u16 = 16;
    let block_align: u16 = channels * (bits_per_sample / 8);
    let byte_rate: u32 = sample_rate.saturating_mul(u32::from(block_align));
    let riff_size: u32 = 36u32.saturating_add(data_size);

    let mut hdr = [0u8; 44];
    hdr[0..4].copy_from_slice(b"RIFF");
    hdr[4..8].copy_from_slice(&riff_size.to_le_bytes());
    hdr[8..12].copy_from_slice(b"WAVE");
    hdr[12..16].copy_from_slice(b"fmt ");
    hdr[16..20].copy_from_slice(&16u32.to_le_bytes());
    hdr[20..22].copy_from_slice(&1u16.to_le_bytes()); // PCM format = 1
    hdr[22..24].copy_from_slice(&channels.to_le_bytes());
    hdr[24..28].copy_from_slice(&sample_rate.to_le_bytes());
    hdr[28..32].copy_from_slice(&byte_rate.to_le_bytes());
    hdr[32..34].copy_from_slice(&block_align.to_le_bytes());
    hdr[34..36].copy_from_slice(&bits_per_sample.to_le_bytes());
    hdr[36..40].copy_from_slice(b"data");
    hdr[40..44].copy_from_slice(&data_size.to_le_bytes());
    hdr
}

/// Encode mono 16-bit PCM samples into a canonical 44-byte RIFF/WAVE buffer.
pub fn encode_pcm_to_wav(samples: &[i16], sample_rate: u32) -> Vec<u8> {
    let rate = if sample_rate == 0 {
        SAMPLE_RATE
    } else {
        sample_rate
    };
    let data_bytes_len = samples.len().saturating_mul(2);
    let data_size_u32 = data_bytes_len.min(u32::MAX as usize) as u32;

    let mut out = Vec::with_capacity(44 + data_bytes_len);
    out.extend_from_slice(&build_wav_header(data_size_u32, rate));
    for &sample in samples {
        out.extend_from_slice(&sample.to_le_bytes());
    }
    out
}

/// Decode a RIFF/WAVE byte buffer (standard 44-byte OR extended chunks like `LIST`/`JUNK`/`fmt `
/// extensions, int8/16/24/32 PCM or IEEE float32/64, mono or stereo) into mono 16-bit PCM + sample rate.
pub fn decode_wav_to_pcm16(wav_bytes: &[u8]) -> EngineResult<(Vec<i16>, u32)> {
    if wav_bytes.len() < 44 || &wav_bytes[0..4] != b"RIFF" || &wav_bytes[8..12] != b"WAVE" {
        return Err(EngineError::Audio(
            "Invalid WAV buffer: missing RIFF/WAVE header.".to_string(),
        ));
    }

    // Fast path for canonical 44-byte PCM16 mono WAVs.
    if &wav_bytes[12..16] == b"fmt " && &wav_bytes[36..40] == b"data" {
        let fmt_size = u32::from_le_bytes([wav_bytes[16], wav_bytes[17], wav_bytes[18], wav_bytes[19]]);
        let audio_fmt = u16::from_le_bytes([wav_bytes[20], wav_bytes[21]]);
        let channels = u16::from_le_bytes([wav_bytes[22], wav_bytes[23]]);
        let sample_rate =
            u32::from_le_bytes([wav_bytes[24], wav_bytes[25], wav_bytes[26], wav_bytes[27]]);
        let bits = u16::from_le_bytes([wav_bytes[34], wav_bytes[35]]);
        if fmt_size == 16 && audio_fmt == 1 && channels == 1 && bits == 16 && sample_rate > 0 {
            let declared_data =
                u32::from_le_bytes([wav_bytes[40], wav_bytes[41], wav_bytes[42], wav_bytes[43]])
                    as usize;
            let avail = wav_bytes.len() - 44;
            let byte_len = declared_data.min(avail) & !1;
            let samples: Vec<i16> = wav_bytes[44..44 + byte_len]
                .chunks_exact(2)
                .map(|c| i16::from_le_bytes([c[0], c[1]]))
                .collect();
            return Ok((samples, sample_rate));
        }
    }

    // General RIFF subchunk parser supporting `LIST`, `JUNK`, `fact`, `fmt ` extensions, float32/int16.
    let mut offset = 12usize;
    let mut fmt_tag: Option<u16> = None;
    let mut channels: u16 = 0;
    let mut sample_rate: u32 = 0;
    let mut bits_per_sample: u16 = 0;
    let mut data_slice: Option<&[u8]> = None;

    while offset + 8 <= wav_bytes.len() {
        let chunk_id = &wav_bytes[offset..offset + 4];
        let chunk_size = u32::from_le_bytes([
            wav_bytes[offset + 4],
            wav_bytes[offset + 5],
            wav_bytes[offset + 6],
            wav_bytes[offset + 7],
        ]) as usize;
        let payload_start = offset + 8;
        let payload_end = payload_start.saturating_add(chunk_size).min(wav_bytes.len());
        let payload = &wav_bytes[payload_start..payload_end];

        if chunk_id == b"fmt " {
            if payload.len() < 16 {
                return Err(EngineError::Audio(
                    "Invalid WAV `fmt ` chunk (< 16 bytes).".to_string(),
                ));
            }
            let mut tag = u16::from_le_bytes([payload[0], payload[1]]);
            channels = u16::from_le_bytes([payload[2], payload[3]]);
            sample_rate = u32::from_le_bytes([payload[4], payload[5], payload[6], payload[7]]);
            bits_per_sample = u16::from_le_bytes([payload[14], payload[15]]);

            // WAVE_FORMAT_EXTENSIBLE (0xFFFE): read actual format tag from SubFormat GUID first 2 bytes.
            if tag == 0xFFFE && payload.len() >= 26 {
                tag = u16::from_le_bytes([payload[24], payload[25]]);
            }
            fmt_tag = Some(tag);
        } else if chunk_id == b"data" {
            data_slice = Some(payload);
            if fmt_tag.is_some() {
                break;
            }
        }

        // RIFF chunks are word-aligned (padded to an even byte boundary).
        let padded = chunk_size.saturating_add(chunk_size & 1);
        let Some(next) = payload_start.checked_add(padded) else {
            break;
        };
        if next <= offset {
            break;
        }
        offset = next;
    }

    let tag = fmt_tag
        .ok_or_else(|| EngineError::Audio("Invalid WAV buffer: missing `fmt ` chunk.".to_string()))?;
    let raw_data = data_slice
        .ok_or_else(|| EngineError::Audio("Invalid WAV buffer: missing `data` chunk.".to_string()))?;
    if channels == 0 || sample_rate == 0 {
        return Err(EngineError::Audio(format!(
            "Invalid WAV audio parameters: channels={channels}, sample_rate={sample_rate}"
        )));
    }

    let ch_count = usize::from(channels);
    let samples = match (tag, bits_per_sample) {
        (1, 16) => {
            let frame_bytes = 2 * ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum: i32 = 0;
                for c in frame.chunks_exact(2) {
                    sum += i32::from(i16::from_le_bytes([c[0], c[1]]));
                }
                out.push((sum / (ch_count as i32)).clamp(-32768, 32767) as i16);
            }
            out
        }
        (1, 8) => {
            let frame_bytes = ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum: i32 = 0;
                for &u in frame {
                    sum += (i32::from(u) - 128) * 256;
                }
                out.push((sum / (ch_count as i32)).clamp(-32768, 32767) as i16);
            }
            out
        }
        (1, 24) => {
            let frame_bytes = 3 * ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum: i64 = 0;
                for c in frame.chunks_exact(3) {
                    let v = ((i32::from(c[2]) << 24)
                        | (i32::from(c[1]) << 16)
                        | (i32::from(c[0]) << 8))
                        >> 16;
                    sum += i64::from(v);
                }
                out.push((sum / (ch_count as i64)).clamp(-32768, 32767) as i16);
            }
            out
        }
        (1, 32) => {
            let frame_bytes = 4 * ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum: i64 = 0;
                for c in frame.chunks_exact(4) {
                    let v = i32::from_le_bytes([c[0], c[1], c[2], c[3]]) >> 16;
                    sum += i64::from(v);
                }
                out.push((sum / (ch_count as i64)).clamp(-32768, 32767) as i16);
            }
            out
        }
        (3, 32) => {
            let frame_bytes = 4 * ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum = 0.0f32;
                for c in frame.chunks_exact(4) {
                    let f = f32::from_le_bytes([c[0], c[1], c[2], c[3]]);
                    if f.is_finite() {
                        sum += f;
                    }
                }
                out.push(f32_to_i16_clamped(sum / (ch_count as f32)));
            }
            out
        }
        (3, 64) => {
            let frame_bytes = 8 * ch_count;
            let mut out = Vec::with_capacity(raw_data.len() / frame_bytes);
            for frame in raw_data.chunks_exact(frame_bytes) {
                let mut sum = 0.0f64;
                for c in frame.chunks_exact(8) {
                    let f = f64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
                    if f.is_finite() {
                        sum += f;
                    }
                }
                out.push(f32_to_i16_clamped((sum / (ch_count as f64)) as f32));
            }
            out
        }
        _ => {
            return Err(EngineError::Audio(format!(
                "Unsupported WAV format tag={tag}, bits_per_sample={bits_per_sample}"
            )));
        }
    };

    Ok((samples, sample_rate))
}

/// Decode a WAV buffer into mono 16-bit PCM resampled to `SAMPLE_RATE` (`24_000` Hz) if needed.
pub fn decode_wav_to_pcm16_24k(wav_bytes: &[u8]) -> EngineResult<Vec<i16>> {
    let (samples, rate) = decode_wav_to_pcm16(wav_bytes)?;
    if rate == SAMPLE_RATE {
        Ok(samples)
    } else {
        Ok(resample_pcm16(&samples, rate, SAMPLE_RATE))
    }
}

fn validate_export_target_not_source(
    output_path: &Path,
    source_doc_path: Option<&Path>,
) -> EngineResult<()> {
    if let Some(ext) = output_path.extension().and_then(|s| s.to_str()) {
        let lower = ext.to_ascii_lowercase();
        if lower == "epub" || lower == "pdf" {
            return Err(EngineError::OverwriteProtected(output_path.to_path_buf()));
        }
    }

    if let Some(src) = source_doc_path {
        let abs_out = if output_path.is_absolute() {
            output_path.to_path_buf()
        } else {
            std::env::current_dir()
                .unwrap_or_else(|_| PathBuf::from("."))
                .join(output_path)
        };
        let abs_src = if src.is_absolute() {
            src.to_path_buf()
        } else {
            std::env::current_dir()
                .unwrap_or_else(|_| PathBuf::from("."))
                .join(src)
        };
        if abs_out == abs_src {
            return Err(EngineError::OverwriteProtected(output_path.to_path_buf()));
        }

        if let (Ok(canon_out), Ok(canon_src)) =
            (std::fs::canonicalize(output_path), std::fs::canonicalize(src))
            && canon_out == canon_src
        {
            return Err(EngineError::OverwriteProtected(output_path.to_path_buf()));
        }

        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if let (Ok(m_out), Ok(m_src)) =
                (std::fs::metadata(output_path), std::fs::metadata(src))
                && m_out.dev() == m_src.dev()
                && m_out.ino() == m_src.ino()
            {
                return Err(EngineError::OverwriteProtected(output_path.to_path_buf()));
            }
        }
    }

    Ok(())
}

/// Synthesize every speech chunk in `section` into a single `24_000` Hz mono PCM16 `.wav` file,
/// inserting `180 ms` silence gaps between sentences, writing atomically via a sibling temp file,
/// and refusing to overwrite `.epub`/`.pdf` source documents.
pub fn export_section_wav<S, P>(
    section: &DocumentSection,
    output_path: &Path,
    source_doc_path: Option<&Path>,
    synthesize_chunk: S,
    progress: P,
) -> EngineResult<PathBuf>
where
    S: FnMut(&str) -> EngineResult<Vec<u8>>,
    P: FnMut(usize, usize),
{
    let texts: Vec<String> = section
        .chunks
        .iter()
        .map(|c| c.text.trim().to_string())
        .filter(|t| !t.is_empty())
        .collect();
    export_texts_wav(
        &texts,
        output_path,
        source_doc_path,
        synthesize_chunk,
        progress,
    )
}

/// Synthesize a slice of sentence strings into a single `24_000` Hz mono PCM16 `.wav` file with
/// `180 ms` inter-sentence silence padding, atomic sibling-temp-file persistence, and overwrite protection.
pub fn export_texts_wav<S, P>(
    texts: &[String],
    output_path: &Path,
    source_doc_path: Option<&Path>,
    mut synthesize_chunk: S,
    mut progress: P,
) -> EngineResult<PathBuf>
where
    S: FnMut(&str) -> EngineResult<Vec<u8>>,
    P: FnMut(usize, usize),
{
    validate_export_target_not_source(output_path, source_doc_path)?;

    let non_empty: Vec<&str> = texts
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect();
    if non_empty.is_empty() {
        return Err(EngineError::InvalidOperation(
            "There is no text to export.".to_string(),
        ));
    }

    let parent_dir = output_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent_dir)?;

    let silence_samples = ((f64::from(SAMPLE_RATE) * EXPORT_SILENCE_SECONDS).round() as usize)
        .max(1);
    let silence_bytes = vec![0u8; silence_samples * 2];

    // `NamedTempFile` automatically unlinks the temporary file on Drop if an error occurs!
    let mut temp_file = TempFileBuilder::new()
        .prefix(".phonon-export-")
        .suffix(".wav.tmp")
        .tempfile_in(parent_dir)?;

    let total = non_empty.len();
    let mut total_pcm_bytes: u64 = 0;

    {
        let mut writer = BufWriter::new(temp_file.as_file_mut());
        // Placeholder 44-byte header; patched after all chunks finish.
        writer.write_all(&build_wav_header(0, SAMPLE_RATE))?;

        for (index, text) in non_empty.iter().enumerate() {
            let wav_bytes = synthesize_chunk(text)?;
            let pcm = decode_wav_to_pcm16_24k(&wav_bytes)?;

            if index > 0 {
                writer.write_all(&silence_bytes)?;
                total_pcm_bytes = total_pcm_bytes.saturating_add(silence_bytes.len() as u64);
            }

            for sample in pcm {
                writer.write_all(&sample.to_le_bytes())?;
            }
            total_pcm_bytes = total_pcm_bytes.saturating_add(
                // Count exact bytes written for this chunk:
                0,
            );
            progress(index + 1, total);
        }
        writer.flush()?;
    }

    let file_len = temp_file.as_file().metadata()?.len();
    let actual_data_bytes = file_len.saturating_sub(44);
    let _ = total_pcm_bytes;
    let data_u32 = actual_data_bytes.min(u64::from(u32::MAX)) as u32;

    temp_file.as_file_mut().seek(SeekFrom::Start(0))?;
    temp_file
        .as_file_mut()
        .write_all(&build_wav_header(data_u32, SAMPLE_RATE))?;
    temp_file.as_file_mut().flush()?;
    temp_file.as_file().sync_all()?;

    // Re-validate source overwrite right before atomic rename.
    validate_export_target_not_source(output_path, source_doc_path)?;

    temp_file
        .persist(output_path)
        .map_err(|e| EngineError::Io(e.error))?;

    Ok(output_path.to_path_buf())
}
