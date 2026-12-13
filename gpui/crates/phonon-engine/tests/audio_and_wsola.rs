use std::f64::consts::PI;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use phonon_engine::{
    AUDIO_CACHE_CAPACITY, AudioPlayer, DocumentSection, EngineError, SAMPLE_RATE, SpeechChunk,
    adjust_speed_wsola, decode_wav_to_pcm16, decode_wav_to_pcm16_24k, encode_pcm_to_wav,
    export_section_wav,
};

fn sine_wave_pcm16(freq_hz: f64, duration_secs: f64, sample_rate: u32) -> Vec<i16> {
    let total = (f64::from(sample_rate) * duration_secs).round() as usize;
    (0..total)
        .map(|i| {
            let t = (i as f64) / f64::from(sample_rate);
            ((2.0 * PI * freq_hz * t).sin() * 18_000.0).round() as i16
        })
        .collect()
}

#[test]
fn test_adjust_speed_wsola_ratios_and_extreme_safety() {
    let one_sec = sine_wave_pcm16(220.0, 1.0, SAMPLE_RATE);
    assert_eq!(one_sec.len(), 24_000);

    // 1.0x -> exact identity
    let s_1_0 = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 1.0);
    assert_eq!(s_1_0, one_sec);

    // 0.5x -> ~2.0 seconds (48,000 samples ± 1 window)
    let s_0_5 = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 0.5);
    assert!(
        (47_000..=48_500).contains(&s_0_5.len()),
        "Expected ~48000 samples at 0.5x, got {}",
        s_0_5.len()
    );
    // Verify non-silent output energy preserved
    let peak_0_5 = s_0_5.iter().map(|s| i32::from(*s).abs()).max().unwrap_or(0);
    assert!(peak_0_5 > 12_000, "WSOLA 0.5x lost signal amplitude: peak={peak_0_5}");

    // 1.5x -> ~16,000 samples
    let s_1_5 = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 1.5);
    assert!(
        (15_200..=16_500).contains(&s_1_5.len()),
        "Expected ~16000 samples at 1.5x, got {}",
        s_1_5.len()
    );

    // 2.0x -> ~12,000 samples
    let s_2_0 = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 2.0);
    assert!(
        (11_200..=12_500).contains(&s_2_0.len()),
        "Expected ~12000 samples at 2.0x, got {}",
        s_2_0.len()
    );

    // Short buffer (< 2 * frame_len) linear fallback
    let tiny = sine_wave_pcm16(440.0, 0.01, SAMPLE_RATE);
    let tiny_half = adjust_speed_wsola(&tiny, SAMPLE_RATE, 0.5);
    assert_eq!(tiny_half.len(), tiny.len() * 2);

    // Non-finite, non-positive, zero sample_rate, and extreme finite speeds must NEVER panic or UB
    assert_eq!(adjust_speed_wsola(&[], SAMPLE_RATE, 1.5), Vec::<i16>::new());
    assert_eq!(adjust_speed_wsola(&one_sec, 0, 1.5), one_sec);
    assert_eq!(adjust_speed_wsola(&one_sec, SAMPLE_RATE, f64::NAN), one_sec);
    assert_eq!(adjust_speed_wsola(&one_sec, SAMPLE_RATE, f64::INFINITY), one_sec);
    assert_eq!(adjust_speed_wsola(&one_sec, SAMPLE_RATE, f64::NEG_INFINITY), one_sec);
    assert_eq!(adjust_speed_wsola(&one_sec, SAMPLE_RATE, 0.0), one_sec);
    assert_eq!(adjust_speed_wsola(&one_sec, SAMPLE_RATE, -2.0), one_sec);

    let extreme_fast = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 1.0e9);
    assert!(!extreme_fast.is_empty());
    let extreme_slow = adjust_speed_wsola(&one_sec, SAMPLE_RATE, 1.0e-9);
    assert!(extreme_slow.len() <= 240_500);
}

#[test]
fn test_wav_encode_decode_standard_extended_float32_and_resampling() {
    let orig = sine_wave_pcm16(330.0, 0.1, SAMPLE_RATE);
    let wav = encode_pcm_to_wav(&orig, SAMPLE_RATE);
    assert_eq!(&wav[0..4], b"RIFF");
    assert_eq!(&wav[8..12], b"WAVE");
    assert_eq!(wav.len(), 44 + orig.len() * 2);

    let (decoded, rate) = decode_wav_to_pcm16(&wav).expect("decode canonical wav");
    assert_eq!(rate, SAMPLE_RATE);
    assert_eq!(decoded, orig);

    // Construct an extended RIFF WAV with `JUNK` (odd length -> padded), 18-byte `fmt ` (IEEE float32 stereo at 48 kHz), `LIST`, and `data`!
    let frames_48k = 960usize; // 20 ms at 48 kHz -> should resample to 480 samples at 24 kHz!
    let mut float_data = Vec::with_capacity(frames_48k * 8);
    for i in 0..frames_48k {
        let s = ((2.0 * PI * 400.0 * (i as f64) / 48_000.0).sin() * 0.5) as f32;
        // Stereo L + R
        float_data.extend_from_slice(&s.to_le_bytes());
        float_data.extend_from_slice(&s.to_le_bytes());
    }

    let mut ext_wav = Vec::new();
    ext_wav.extend_from_slice(b"RIFF");
    ext_wav.extend_from_slice(&0u32.to_le_bytes()); // patched below
    ext_wav.extend_from_slice(b"WAVE");

    // Odd-sized `JUNK` chunk (5 bytes + 1 pad byte)
    ext_wav.extend_from_slice(b"JUNK");
    ext_wav.extend_from_slice(&5u32.to_le_bytes());
    ext_wav.extend_from_slice(&[1, 2, 3, 4, 5, 0]);

    // Extended 18-byte `fmt ` chunk (format=3 IEEE float, channels=2, rate=48000, bits=32, cbSize=0)
    ext_wav.extend_from_slice(b"fmt ");
    ext_wav.extend_from_slice(&18u32.to_le_bytes());
    ext_wav.extend_from_slice(&3u16.to_le_bytes()); // IEEE float
    ext_wav.extend_from_slice(&2u16.to_le_bytes()); // stereo
    ext_wav.extend_from_slice(&48_000u32.to_le_bytes());
    ext_wav.extend_from_slice(&(48_000u32 * 8).to_le_bytes());
    ext_wav.extend_from_slice(&8u16.to_le_bytes());
    ext_wav.extend_from_slice(&32u16.to_le_bytes());
    ext_wav.extend_from_slice(&0u16.to_le_bytes()); // cbSize

    // `LIST` metadata chunk before `data`
    ext_wav.extend_from_slice(b"LIST");
    ext_wav.extend_from_slice(&12u32.to_le_bytes());
    ext_wav.extend_from_slice(b"INFOISFTtest");

    // `data` chunk
    ext_wav.extend_from_slice(b"data");
    ext_wav.extend_from_slice(&(float_data.len() as u32).to_le_bytes());
    ext_wav.extend_from_slice(&float_data);

    let riff_size = (ext_wav.len() - 8) as u32;
    ext_wav[4..8].copy_from_slice(&riff_size.to_le_bytes());

    let (pcm_48k, parsed_rate) = decode_wav_to_pcm16(&ext_wav).expect("decode extended float32 wav");
    assert_eq!(parsed_rate, 48_000);
    assert_eq!(pcm_48k.len(), frames_48k);

    let pcm_24k = decode_wav_to_pcm16_24k(&ext_wav).expect("decode and resample to 24k");
    assert_eq!(pcm_24k.len(), 480);
}

#[test]
fn test_export_section_wav_atomic_silence_progress_and_overwrite_protection() {
    let dir = tempfile::tempdir().expect("tempdir");
    let source_epub = dir.path().join("book.epub");
    std::fs::write(&source_epub, b"dummy epub source").expect("write dummy epub");

    let mut section = DocumentSection::new(0, "Chapter 1");
    section.chunks = vec![
        SpeechChunk {
            chunk_index: 0,
            text: "First sentence.".into(),
            paragraph_index: 0,
            is_heading: false,
            is_ocr: false,
        },
        SpeechChunk {
            chunk_index: 1,
            text: "Second sentence.".into(),
            paragraph_index: 0,
            is_heading: false,
            is_ocr: false,
        },
    ];

    let chunk_pcm = sine_wave_pcm16(440.0, 0.05, SAMPLE_RATE); // 1200 samples
    let chunk_wav = encode_pcm_to_wav(&chunk_pcm, SAMPLE_RATE);

    // 1. Refuse overwriting `.epub`, `.pdf`, source document, or symlink to source document!
    let bad_pdf = dir.path().join("accident.pdf");
    assert!(matches!(
        export_section_wav(&section, &bad_pdf, Some(&source_epub), |_| Ok(chunk_wav.clone()), |_, _| {}),
        Err(EngineError::OverwriteProtected(_))
    ));
    assert!(matches!(
        export_section_wav(&section, &source_epub, Some(&source_epub), |_| Ok(chunk_wav.clone()), |_, _| {}),
        Err(EngineError::OverwriteProtected(_))
    ));
    #[cfg(unix)]
    {
        let symlink_target = dir.path().join("alias_to_source.wav");
        std::os::unix::fs::symlink(&source_epub, &symlink_target).expect("create symlink");
        assert!(matches!(
            export_section_wav(&section, &symlink_target, Some(&source_epub), |_| Ok(chunk_wav.clone()), |_, _| {}),
            Err(EngineError::OverwriteProtected(_))
        ));
        std::fs::remove_file(&symlink_target).expect("remove symlink");
    }

    // 2. Mid-export error must clean up temporary file and leave target untouched!
    let failed_target = dir.path().join("failed.wav");
    let mut calls = 0usize;
    let err_res = export_section_wav(
        &section,
        &failed_target,
        Some(&source_epub),
        |_| {
            calls += 1;
            if calls == 2 {
                Err(EngineError::Audio("simulated synthesis failure".into()))
            } else {
                Ok(chunk_wav.clone())
            }
        },
        |_, _| {},
    );
    assert!(err_res.is_err());
    assert!(!failed_target.exists());
    let leftover_temps: Vec<_> = std::fs::read_dir(dir.path())
        .expect("read dir")
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().contains(".phonon-export-"))
        .collect();
    assert!(leftover_temps.is_empty(), "Temp file leaked on error: {leftover_temps:?}");

    // 3. Successful export verifies 180 ms (4,320 samples) silence gap and progress callbacks!
    let out_wav = dir.path().join("chapter1.wav");
    let mut progress_steps = Vec::new();
    export_section_wav(
        &section,
        &out_wav,
        Some(&source_epub),
        |_| Ok(chunk_wav.clone()),
        |done, total| progress_steps.push((done, total)),
    )
    .expect("export section wav");

    assert_eq!(progress_steps, vec![(1, 2), (2, 2)]);
    let exported_bytes = std::fs::read(&out_wav).expect("read exported wav");
    let (exported_pcm, rate) = decode_wav_to_pcm16(&exported_bytes).expect("decode exported");
    assert_eq!(rate, SAMPLE_RATE);
    let expected_silence = (f64::from(SAMPLE_RATE) * 0.18).round() as usize; // 4320
    assert_eq!(exported_pcm.len(), 1200 + expected_silence + 1200);
    assert!(exported_pcm[1200..1200 + expected_silence].iter().all(|&s| s == 0));
}

#[test]
fn test_audio_player_lru_volume_mute_and_playback_state_machine() {
    let player = AudioPlayer::new_headless();
    assert!(player.is_headless());
    assert!(!player.is_playing());
    assert!(!player.is_finished());

    // Volume & mute preserving pre-mute volume
    player.set_volume(0.65);
    assert!((player.volume() - 0.65).abs() < 1e-5);
    assert!((player.effective_volume() - 0.65).abs() < 1e-5);
    player.set_muted(true);
    assert!(player.is_muted());
    assert!((player.volume() - 0.65).abs() < 1e-5, "Pre-mute volume must be preserved");
    assert_eq!(player.effective_volume(), 0.0);
    player.set_muted(false);
    assert!((player.effective_volume() - 0.65).abs() < 1e-5);

    // Bounded 20-entry LRU eviction & MRU promotion
    for i in 0..25 {
        player.put_cached(&format!("utt-{i}"), "Easton", 1.0, vec![i as i16; 16], SAMPLE_RATE);
    }
    assert_eq!(player.cache_len(), AUDIO_CACHE_CAPACITY);
    assert!(player.get_cached("utt-0", "Easton", 1.0).is_none(), "Oldest entry 0 should be evicted");
    assert!(player.get_cached("utt-5", "Easton", 1.0).is_some(), "Entry 5 promoted to MRU");
    player.put_cached("utt-25", "Easton", 1.0, vec![25; 16], SAMPLE_RATE);
    assert!(player.get_cached("utt-6", "Easton", 1.0).is_none(), "Entry 6 should be evicted next");
    assert!(player.get_cached("utt-5", "Easton", 1.0).is_some(), "Promoted entry 5 must remain");

    // Playback state machine: play -> pause -> resume -> finish + callback -> stop
    let finished_count = Arc::new(AtomicUsize::new(0));
    let fc_clone = finished_count.clone();
    player.set_on_finished(move || {
        fc_clone.fetch_add(1, Ordering::SeqCst);
    });

    let short_wav = encode_pcm_to_wav(&sine_wave_pcm16(440.0, 0.06, SAMPLE_RATE), SAMPLE_RATE);
    player.play_wav_bytes(short_wav).expect("play wav");
    assert!(player.is_playing());
    assert!(!player.is_finished());

    player.pause();
    assert!(player.is_paused());
    assert!(!player.is_playing());
    assert!(!player.is_finished());

    player.resume();
    assert!(!player.is_paused());
    std::thread::sleep(Duration::from_millis(80));
    assert!(player.is_finished());
    assert!(!player.is_playing());
    assert_eq!(finished_count.load(Ordering::SeqCst), 1);

    player.stop();
    assert!(!player.is_playing());
    assert!(!player.is_paused());
    assert!(!player.is_finished());
}

#[test]
fn test_core_types_are_send_and_sync_and_default_audio_player_works() {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<AudioPlayer>();
    assert_send_sync::<phonon_engine::LibraryStore>();
    assert_send_sync::<phonon_engine::EngineService>();
    assert_send_sync::<phonon_engine::ParsedDocument>();
    assert_send_sync::<DocumentSection>();

    // Exercise `AudioPlayer::new()` (real device or graceful headless fallback) while muted!
    let native_player = AudioPlayer::new();
    native_player.set_muted(true);
    let silent_wav = encode_pcm_to_wav(&[0i16; 480], SAMPLE_RATE);
    native_player
        .play_wav_bytes(silent_wav)
        .expect("play silent wav on default player");
    native_player.stop();
    assert!(!native_player.is_playing());
}
