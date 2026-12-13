use std::fs;
use std::sync::Arc;
use std::time::{Duration, Instant};

use phonon_gpui::backend::{
    BlockKind, ComputeMode, CudaConnectStep, DEFAULT_SPEECH_MODEL_ID, DocumentFormat,
    PlaybackStatus, ReaderBackendHandle, StandaloneDemoBackend,
};
use phonon_gpui::cuda_modal::StepVisualState;
use phonon_gpui::image_util::{decode_render_image, synthesize_cover_png, synthesize_pdf_page_png};
use phonon_gpui::launch_intro::{LAUNCH_INTRO_DURATION_SECS, LaunchIntroPhase, LaunchOptions};
use phonon_gpui::state::ReaderController;
use phonon_gpui::theme::{
    MAX_FONT_SIZE_PT, MIN_FONT_SIZE_PT, ReaderTheme, ReaderTypography, clamp_font_size,
    contrast_ratio, step_font_size,
};

#[test]
fn theme_tokens_have_expected_palettes_and_wcag_contrast() {
    let dark = ReaderTheme::Dark.tokens();
    assert_eq!(dark.canvas_hex, 0x0D0F14);
    assert_eq!(dark.sidebar_hex, 0x131720);
    assert_eq!(dark.card_hex, 0x181D29);
    assert_eq!(dark.border_hex, 0x252C3D);
    assert_eq!(dark.text_primary_hex, 0xECEFF6);
    assert_eq!(dark.text_muted_hex, 0x949EB5);
    assert_eq!(dark.accent_hex, 0x6CA6FF);
    assert_eq!(dark.active_sentence_bg_hex, 0x1F3052);
    assert_eq!(dark.active_sentence_bar_hex, 0x6CA6FF);

    let light = ReaderTheme::Light.tokens();
    assert_eq!(light.canvas_hex, 0xF7F8FA);
    assert_eq!(light.sidebar_hex, 0xEEF1F6);
    assert_eq!(light.card_hex, 0xFFFFFF);
    assert_eq!(light.border_hex, 0xDCE1EB);
    assert_eq!(light.text_primary_hex, 0x161922);
    assert_eq!(light.text_muted_hex, 0x5D6679);
    assert_eq!(light.accent_hex, 0x2563EB);
    assert_eq!(light.active_sentence_bg_hex, 0xDBEAFE);

    let sepia = ReaderTheme::Sepia.tokens();
    assert_eq!(sepia.canvas_hex, 0xF4ECD8);
    assert_eq!(sepia.sidebar_hex, 0xEBE1C9);
    assert_eq!(sepia.card_hex, 0xFAF4E4);
    assert_eq!(sepia.border_hex, 0xD8CCB2);
    assert_eq!(sepia.text_primary_hex, 0x2B2118);
    assert_eq!(sepia.text_muted_hex, 0x6E5D4B);
    assert_eq!(sepia.accent_hex, 0x9A4E12);
    assert_eq!(sepia.active_sentence_bg_hex, 0xEAD9B5);

    for theme in ReaderTheme::ALL {
        let t = theme.tokens();
        assert!(
            contrast_ratio(t.text_primary_hex, t.canvas_hex) >= 11.0,
            "{theme:?} primary text vs canvas must achieve AAA contrast"
        );
        assert!(
            contrast_ratio(t.text_primary_hex, t.card_hex) >= 10.0,
            "{theme:?} primary text vs card must achieve AAA contrast"
        );
        assert!(
            contrast_ratio(t.text_primary_hex, t.active_sentence_bg_hex) >= 7.0,
            "{theme:?} active sentence text must remain crisp on highlight"
        );
        assert!(
            contrast_ratio(t.text_muted_hex, t.canvas_hex) >= 4.5,
            "{theme:?} muted text vs canvas must pass WCAG AA"
        );
        assert!(
            contrast_ratio(t.accent_fg_hex, t.accent_hex) >= 4.5,
            "{theme:?} accent foreground vs accent fill must pass WCAG AA"
        );
    }

    assert_eq!(ReaderTheme::Dark.cycle_next(), ReaderTheme::Light);
    assert_eq!(ReaderTheme::Light.cycle_next(), ReaderTheme::Sepia);
    assert_eq!(ReaderTheme::Sepia.cycle_next(), ReaderTheme::Dark);
}

#[test]
fn typography_clamps_font_sizes_between_11_and_32_and_scales_headings() {
    assert_eq!(clamp_font_size(-5), MIN_FONT_SIZE_PT);
    assert_eq!(clamp_font_size(10), 11);
    assert_eq!(clamp_font_size(11), 11);
    assert_eq!(clamp_font_size(18), 18);
    assert_eq!(clamp_font_size(32), 32);
    assert_eq!(clamp_font_size(99), MAX_FONT_SIZE_PT);

    assert_eq!(step_font_size(11, -3), 11);
    assert_eq!(step_font_size(16, 2), 18);
    assert_eq!(step_font_size(31, 5), 32);

    let typo = ReaderTypography::new(16);
    assert!(typo.heading_px(1) > typo.heading_px(2));
    assert!(typo.heading_px(2) > typo.heading_px(3));
    assert!(typo.heading_px(3) > typo.heading_px(4));
    assert!(typo.heading_px(4) > typo.heading_px(5));
    assert!(typo.heading_px(5) >= typo.heading_px(6));
    assert!(typo.body_px() > typo.caption_px());
}

#[test]
fn launch_intro_timeline_phases_bypass_and_escape_dismissal() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let mut controller =
        ReaderController::new(backend.clone(), LaunchOptions::default(), false, start);

    assert!(controller.intro.is_active());
    assert_eq!(controller.intro.progress_at(start), 0.0);
    assert_eq!(
        controller.intro.phase_at(start + Duration::from_millis(500)),
        LaunchIntroPhase::OpeningPages
    );
    assert_eq!(
        controller.intro.phase_at(start + Duration::from_secs(4)),
        LaunchIntroPhase::MorphingToWaveform
    );
    assert_eq!(
        controller.intro.phase_at(start + Duration::from_secs(7)),
        LaunchIntroPhase::WordmarkResonance
    );
    assert_eq!(
        controller
            .intro
            .phase_at(start + Duration::from_millis(9200)),
        LaunchIntroPhase::SettlingIntoWorkspace
    );

    // 9-bar waveform stays bounded throughout animation
    let bars = controller
        .intro
        .waveform_bar_heights_at(start + Duration::from_secs(5));
    assert_eq!(bars.len(), 9);
    for h in bars {
        assert!((0.12..=1.0).contains(&h));
    }

    // Progress clamps at 1.0 past 10 seconds and tick marks completion
    let after_ten = start + Duration::from_secs_f32(LAUNCH_INTRO_DURATION_SECS + 1.5);
    assert_eq!(controller.intro.progress_at(after_ten), 1.0);
    assert!(controller.tick_frame(after_ten));
    assert!(!controller.intro.is_active());
    assert_eq!(
        controller.intro.phase_at(after_ten),
        LaunchIntroPhase::Completed
    );

    // CLI document path bypasses intro immediately
    let cli_opts =
        LaunchOptions::from_args_and_env(["phonon-reader", "/tmp/nonexistent-book.epub"], None);
    assert!(cli_opts.should_bypass_intro());

    // --skip-intro flag bypasses intro immediately
    let flag_opts = LaunchOptions::from_args_and_env(["phonon-reader", "--skip-intro"], None);
    assert!(flag_opts.should_bypass_intro());

    // PHONON_SKIP_INTRO=1 env bypasses intro immediately
    let env_opts = LaunchOptions::from_args_and_env(["phonon-reader"], Some("1"));
    assert!(env_opts.should_bypass_intro());

    // Skip button & Escape key dismiss immediately during active intro
    let mut esc_controller =
        ReaderController::new(backend, LaunchOptions::default(), false, start);
    assert!(esc_controller.intro.is_active());
    esc_controller.handle_escape().expect("escape should succeed");
    assert!(!esc_controller.intro.is_active());
    assert!(esc_controller.intro.was_skipped());
}

#[test]
fn mac_cuda_ssh_modal_lifecycle_and_guaranteed_remote_cleanup() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());

    // On macOS, skipping/finishing intro opens the first-run CUDA prompt automatically
    let mut mac_ctrl = ReaderController::new(backend.clone(), LaunchOptions::default(), true, start);
    assert!(!mac_ctrl.cuda_modal.is_open, "intro covers screen initially");
    assert!(mac_ctrl.skip_intro());
    assert!(
        mac_ctrl.cuda_modal.is_open,
        "Mac first interactive frame must ask if user has a CUDA machine"
    );
    assert!(!mac_ctrl.cuda_modal.cuda_prompt_answered);

    // Empty SSH address fails validation cleanly
    mac_ctrl.cuda_modal.set_address_input("   ");
    assert!(
        mac_ctrl
            .cuda_modal
            .start_remote_connection(&mac_ctrl.backend)
            .is_err()
    );
    assert!(mac_ctrl.cuda_modal.last_error.is_some());

    // Connect via SSH: user@gpu-box -> steps 1..4 -> ConnectedCudaSsh
    mac_ctrl.cuda_modal.set_address_input("ramin@cuda-workstation");
    let step1 = mac_ctrl
        .cuda_modal
        .start_remote_connection(&mac_ctrl.backend)
        .expect("SSH connect start");
    mac_ctrl.compute_mode = step1;
    assert_eq!(
        mac_ctrl.compute_mode,
        ComputeMode::ConnectingRemote {
            target: "ramin@cuda-workstation".into(),
            step: CudaConnectStep::SshHandshake,
            is_direct_url: false,
        }
    );
    assert_eq!(
        phonon_gpui::cuda_modal::CudaModalController::step_status(
            &mac_ctrl.compute_mode,
            CudaConnectStep::SshHandshake
        ),
        StepVisualState::Active
    );

    // Step 2: Verifying NVIDIA CUDA GPU
    mac_ctrl.tick_frame(start + Duration::from_millis(100));
    assert!(matches!(
        mac_ctrl.compute_mode,
        ComputeMode::ConnectingRemote {
            step: CudaConnectStep::VerifyingNvidiaGpu,
            ..
        }
    ));

    // Step 3: Starting Ephemeral Remote Server
    mac_ctrl.tick_frame(start + Duration::from_millis(200));
    assert!(matches!(
        mac_ctrl.compute_mode,
        ComputeMode::ConnectingRemote {
            step: CudaConnectStep::StartingEphemeralServer,
            ..
        }
    ));

    // Step 4: Forwarding Encrypted Loopback Tunnel
    mac_ctrl.tick_frame(start + Duration::from_millis(300));
    assert!(matches!(
        mac_ctrl.compute_mode,
        ComputeMode::ConnectingRemote {
            step: CudaConnectStep::ForwardingLoopbackTunnel,
            ..
        }
    ));

    // Final transition -> ConnectedCudaSsh
    mac_ctrl.tick_frame(start + Duration::from_millis(400));
    assert!(mac_ctrl.compute_mode.is_remote_ssh_connected());
    assert!(mac_ctrl.compute_mode.header_badge().contains("CUDA SSH"));

    // Disconnect & Clean Up Remote Machine switches to local hardware and cleans up remote
    let local_mode = mac_ctrl
        .cuda_modal
        .disconnect_and_cleanup(&mac_ctrl.backend)
        .expect("disconnect and cleanup");
    mac_ctrl.compute_mode = local_mode;
    assert!(matches!(mac_ctrl.compute_mode, ComputeMode::LocalHardware { .. }));
    assert_eq!(backend.remote_cleanup_count(), 1);

    // Reconnect and verify app quit / shutdown hook cleans up active SSH session automatically
    mac_ctrl.cuda_modal.set_address_input("ssh://user@gpu-box:2222");
    mac_ctrl.compute_mode = mac_ctrl
        .cuda_modal
        .start_remote_connection(&mac_ctrl.backend)
        .unwrap();
    for i in 0..4 {
        mac_ctrl.tick_frame(start + Duration::from_secs(1 + i));
    }
    assert!(mac_ctrl.compute_mode.is_remote_ssh_connected());

    mac_ctrl.shutdown().expect("shutdown cleanup");
    assert_eq!(backend.cleanup_invocation_count(), 1);
    assert_eq!(
        backend.remote_cleanup_count(),
        2,
        "quitting while connected over SSH must clean up remote CUDA server"
    );

    // Path 2: "No CUDA — Use This Mac's Hardware" marks answered and closes modal
    let backend2: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let skip_opts = LaunchOptions {
        skip_intro_flag: true,
        ..Default::default()
    };
    let mut mac_local = ReaderController::new(backend2, skip_opts, true, start);
    assert!(mac_local.cuda_modal.is_open);
    mac_local
        .cuda_modal
        .choose_local_hardware(&mac_local.backend)
        .expect("choose local Mac hardware");
    assert!(mac_local.cuda_modal.cuda_prompt_answered);
    assert!(!mac_local.cuda_modal.is_open);
}

#[test]
fn reader_workflows_playback_mute_search_bookmarks_ocr_and_wav_export() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let opts = LaunchOptions {
        skip_intro_flag: true,
        ..Default::default()
    };
    let mut ctrl = ReaderController::new(backend, opts, false, start);

    // 1. Open Demo EPUB and click sentence to narrate
    ctrl.open_demo_document(DocumentFormat::Epub)
        .expect("open demo epub");
    assert_eq!(ctrl.current_section_index, 0);
    ctrl.click_sentence(4).expect("click sentence 4");
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);
    assert_eq!(ctrl.current_chunk_index, 4);

    // Advance across sentence 4 -> sentence 5 -> crosses boundary into Chapter 2 sentence 0!
    assert!(ctrl.advance_sentence_during_playback().unwrap());
    assert_eq!(ctrl.current_section_index, 0);
    assert_eq!(ctrl.current_chunk_index, 5);

    assert!(ctrl.advance_sentence_during_playback().unwrap());
    assert_eq!(ctrl.current_section_index, 1);
    assert_eq!(ctrl.current_chunk_index, 0);
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);

    // 2. Pre-mute volume restoration
    ctrl.set_volume(0.72).unwrap();
    assert!((ctrl.playback.volume - 0.72).abs() < 1e-5);
    assert!(!ctrl.playback.muted);

    ctrl.toggle_mute().unwrap();
    assert!(ctrl.playback.muted);
    assert_eq!(ctrl.playback.volume, 0.0);

    ctrl.toggle_mute().unwrap();
    assert!(!ctrl.playback.muted);
    assert!(
        (ctrl.playback.volume - 0.72).abs() < 1e-5,
        "unmuting must restore pre-mute volume 0.72"
    );

    // 3. Full-text search across chapters + jump to matching hit
    ctrl.update_search_query("loopback");
    assert_eq!(ctrl.search_hits.len(), 1);
    let hit = ctrl.search_hits[0].clone();
    assert_eq!(hit.section_index, 2);
    ctrl.jump_to_passage(hit.section_index, hit.chunk_index, true)
        .unwrap();
    assert_eq!(ctrl.current_section_index, 2);
    assert_eq!(ctrl.current_chunk_index, hit.chunk_index);

    // 4. Bookmark toggle & delete
    assert!(!ctrl.is_current_passage_bookmarked());
    assert!(ctrl.toggle_current_bookmark().unwrap());
    assert!(ctrl.is_current_passage_bookmarked());
    assert_eq!(ctrl.bookmarks.len(), 1);
    assert!(!ctrl.toggle_current_bookmark().unwrap());
    assert!(!ctrl.is_current_passage_bookmarked());
    assert!(ctrl.bookmarks.is_empty());

    // 5. Open Scanned PDF, verify RenderImage decoding, and run Offline OCR
    ctrl.open_demo_document(DocumentFormat::Pdf)
        .expect("open demo pdf");
    assert_eq!(ctrl.current_section_index, 1);
    let scanned_sec = ctrl.current_section().unwrap();
    assert!(scanned_sec.needs_ocr);
    assert!(!scanned_sec.ocr_applied);

    let page_img = decode_render_image(scanned_sec.page_png.as_deref().unwrap())
        .expect("PDF page PNG decodes into gpui::RenderImage");
    assert_eq!(page_img.frame_count(), 1);

    let cover_bytes = synthesize_cover_png(120, 168, 0x142138, 0x6CA6FF);
    let cover_img = decode_render_image(&cover_bytes).expect("cover PNG decodes");
    assert_eq!(cover_img.frame_count(), 1);
    let _ = synthesize_pdf_page_png(240, 320, 1, false);

    let before_chunks = scanned_sec.total_chunks();
    ctrl.run_ocr_on_current_section().expect("run offline OCR");
    let after_sec = ctrl.current_section().unwrap();
    assert!(!after_sec.needs_ocr);
    assert!(after_sec.ocr_applied);
    assert!(after_sec.total_chunks() > before_chunks);
    assert!(
        after_sec
            .blocks
            .iter()
            .any(|b| matches!(b.kind, BlockKind::Ocr))
    );

    // 6. Model catalog selection & reset to local default
    ctrl.select_catalog_model("facebook/mms-tts-eng").unwrap();
    assert_eq!(ctrl.model_settings.model_id, "facebook/mms-tts-eng");
    ctrl.reset_model_default().unwrap();
    assert_eq!(ctrl.model_settings.model_id, DEFAULT_SPEECH_MODEL_ID);

    // 7. WAV export source-overwrite protection & sentence progress completion
    let source_path = ctrl.current_doc.as_ref().unwrap().path.clone();
    assert!(
        ctrl.start_wav_export_to_path(&source_path).is_err(),
        "WAV export must refuse to overwrite source document"
    );

    let wav_target = std::env::temp_dir().join(format!(
        "phonon-gpui-test-{}.wav",
        std::process::id()
    ));
    let _ = fs::remove_file(&wav_target);

    let initial_prog = ctrl
        .start_wav_export_to_path(&wav_target)
        .expect("start wav export");
    assert_eq!(initial_prog.done_chunks, 0);
    assert!(!initial_prog.finished);

    for step in 0..=initial_prog.total_chunks {
        ctrl.tick_frame(start + Duration::from_secs(step as u64 + 1));
    }

    let final_prog = ctrl.wav_export.as_ref().expect("export state present");
    assert!(final_prog.finished);
    assert_eq!(final_prog.done_chunks, final_prog.total_chunks);
    let wav_bytes = fs::read(&wav_target).expect("exported wav written to disk");
    assert_eq!(&wav_bytes[0..4], b"RIFF");
    assert_eq!(&wav_bytes[8..12], b"WAVE");
    let _ = fs::remove_file(&wav_target);
}

#[test]
fn linux_does_not_auto_open_cuda_prompt_and_supports_direct_https_cuda_url() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let opts = LaunchOptions {
        skip_intro_flag: true,
        ..Default::default()
    };
    let mut linux_ctrl = ReaderController::new(backend, opts, false, start);
    assert!(
        !linux_ctrl.cuda_modal.is_open,
        "Linux launch should not auto-open Mac CUDA prompt unasked"
    );

    // Clicking header chip opens Compute modal manually on Linux too
    linux_ctrl.cuda_modal.open_modal();
    assert!(linux_ctrl.cuda_modal.is_open);

    linux_ctrl
        .cuda_modal
        .set_address_input("https://gpu-homelab.tailnet.ts.net:8765");
    linux_ctrl.compute_mode = linux_ctrl
        .cuda_modal
        .start_remote_connection(&linux_ctrl.backend)
        .unwrap();
    for step in 0..4 {
        linux_ctrl.tick_frame(start + Duration::from_millis(100 * (step + 1)));
    }
    assert!(matches!(
        linux_ctrl.compute_mode,
        ComputeMode::ConnectedRemoteUrl { .. }
    ));
    assert_eq!(
        linux_ctrl.model_settings.backend_url,
        "https://gpu-homelab.tailnet.ts.net:8765"
    );
}

#[test]
fn speed_voice_pdf_zoom_and_escape_priority_stack_behave_deterministically() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let mut ctrl = ReaderController::new(backend, LaunchOptions::default(), true, start);

    // Speed clamps cleanly to 0.50x..=2.00x
    ctrl.step_speed(-2.0).unwrap();
    assert!((ctrl.playback.speed - 0.50).abs() < 1e-5);
    ctrl.step_speed(5.0).unwrap();
    assert!((ctrl.playback.speed - 2.00).abs() < 1e-5);

    // Voice selector cycles registered voices
    let first_voice = ctrl.playback.active_voice_id.clone();
    ctrl.cycle_voice().unwrap();
    assert_ne!(ctrl.playback.active_voice_id, first_voice);

    // PDF zoom clamps and Fit resets to 100%
    ctrl.adjust_pdf_zoom(5.0);
    assert!((ctrl.pdf_zoom - 2.50).abs() < 1e-5);
    ctrl.adjust_pdf_zoom(-5.0);
    assert!((ctrl.pdf_zoom - 0.50).abs() < 1e-5);
    ctrl.reset_pdf_zoom_fit();
    assert!((ctrl.pdf_zoom - 1.00).abs() < 1e-5);

    // Escape stack: 1) active intro -> skipped (which opens Mac CUDA prompt),
    // 2) CUDA modal -> closed, 3) Model modal -> closed, 4) active playback -> stopped
    assert!(ctrl.intro.is_active());
    ctrl.handle_escape().unwrap();
    assert!(!ctrl.intro.is_active());
    assert!(ctrl.cuda_modal.is_open);

    ctrl.handle_escape().unwrap();
    assert!(!ctrl.cuda_modal.is_open);

    ctrl.active_modal = phonon_gpui::state::ActiveModal::ModelSettings;
    ctrl.handle_escape().unwrap();
    assert_eq!(ctrl.active_modal, phonon_gpui::state::ActiveModal::None);

    ctrl.open_demo_document(DocumentFormat::Epub).unwrap();
    ctrl.toggle_play_pause().unwrap();
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);
    ctrl.handle_escape().unwrap();
    assert_eq!(ctrl.playback.status, PlaybackStatus::Stopped);
}

#[test]
fn opening_local_files_splits_sentences_and_caps_recent_library_at_30() {
    let start = Instant::now();
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let mut ctrl = ReaderController::new(
        backend,
        LaunchOptions {
            skip_intro_flag: true,
            ..Default::default()
        },
        false,
        start,
    );

    let tmp_dir = std::env::temp_dir().join(format!("phonon-lib-cap-{}", std::process::id()));
    fs::create_dir_all(&tmp_dir).unwrap();

    for idx in 0..34 {
        let p = tmp_dir.join(format!("book_{idx}.epub"));
        fs::write(
            &p,
            format!("First sentence of book {idx}. Second sentence of book {idx}!"),
        )
        .unwrap();
        ctrl.open_document_path(&p).unwrap();
    }

    assert_eq!(
        ctrl.library.len(),
        30,
        "Recent library must cap at 30 books"
    );
    let newest_id = ctrl.library[0].id.clone();
    ctrl.remove_library_book(&newest_id).unwrap();
    assert_eq!(ctrl.library.len(), 29);

    let _ = fs::remove_dir_all(&tmp_dir);
}

