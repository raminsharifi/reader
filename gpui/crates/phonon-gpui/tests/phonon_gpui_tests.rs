use std::collections::HashSet;
use std::fs;
use std::sync::Arc;
use std::time::{Duration, Instant};

use gpui::{Bounds, point, px, size};
use phonon_gpui::backend::{
    BlockKind, ComputeMode, CudaConnectStep, DEFAULT_SPEECH_MODEL_ID, DocumentFormat,
    PlaybackStatus, ReaderBackendHandle, StandaloneDemoBackend,
};
use phonon_gpui::cuda_modal::{StepVisualState, eval_cubic_bezier, topology_packet_positions};
use phonon_gpui::embedded_backend::EmbeddedPhononBackend;
use phonon_gpui::graphics::{
    VectorIcon, build_book_cover_draw_plan, build_vector_icon_paths, is_paintable_canvas_bounds,
    prosody_energy_at, sample_oscilloscope_ribbons,
};
use phonon_gpui::image_util::{
    CoverArtMotif, CoverArtSpec, cover_seed_hash, decode_render_image, extract_cover_monogram,
    synthesize_cover_png, synthesize_cover_png_with_spec, synthesize_pdf_page_png,
    synthesize_seeded_cover_png,
};
use phonon_gpui::launch_intro::{
    LAUNCH_INTRO_DURATION_SECS, LaunchIntroPhase, LaunchIntroState, LaunchOptions,
    SETTLED_WAVEFORM_BARS, ticker_interval_for_state,
};
use phonon_gpui::state::{ActiveModal, EscapeFocusAction, ReaderController};
use phonon_gpui::text_input::{CancelFocusOutcome, resolve_cancel_focus};
use phonon_gpui::theme::{
    MAX_FONT_SIZE_PT, MIN_FONT_SIZE_PT, ReaderTheme, ReaderTypography, clamp_font_size,
    contrast_ratio, oklab_color_stop, oklab_linear_gradient, sanitize_alpha, sanitize_f32,
    step_font_size,
};

#[test]
fn eight_art_directed_theme_palettes_serde_fallback_and_wcag_contrast() {
    assert_eq!(ReaderTheme::ALL.len(), 8);

    // Verify exact art-directed canvas, accent, secondary, and ink hex tokens
    let dark = ReaderTheme::Dark.palette();
    assert_eq!(ReaderTheme::Dark.as_id(), "dark");
    assert_eq!(ReaderTheme::Dark.full_name(), "Obsidian Emerald");
    assert_eq!(dark.canvas_hex, 0x0B1214);
    assert_eq!(dark.accent_hex, 0x6EE7B7);
    assert_eq!(dark.accent_secondary_hex, 0x2DD4BF);
    assert_eq!(dark.aurora_a_hex, 0x134E4A);
    assert_eq!(dark.text_primary_hex, 0xF4FAFA);

    let abyss = ReaderTheme::Abyss.palette();
    assert_eq!(ReaderTheme::Abyss.as_id(), "abyss");
    assert_eq!(ReaderTheme::Abyss.full_name(), "Bioluminescent Abyss");
    assert_eq!(abyss.canvas_hex, 0x060A17);
    assert_eq!(abyss.accent_hex, 0x00E5FF);
    assert_eq!(abyss.accent_secondary_hex, 0xA855F7);
    assert_eq!(abyss.aurora_c_hex, 0x3B82F6);
    assert_eq!(abyss.text_primary_hex, 0xEFF6FF);

    let solaris = ReaderTheme::Solaris.palette();
    assert_eq!(ReaderTheme::Solaris.as_id(), "solaris");
    assert_eq!(ReaderTheme::Solaris.full_name(), "Solaris Sunset");
    assert_eq!(solaris.canvas_hex, 0x190C14);
    assert_eq!(solaris.accent_hex, 0xFF6B4A);
    assert_eq!(solaris.accent_secondary_hex, 0xF472B6);
    assert_eq!(solaris.aurora_c_hex, 0xFBBF24);
    assert_eq!(solaris.text_primary_hex, 0xFFF6F0);

    let sakura = ReaderTheme::Sakura.palette();
    assert_eq!(ReaderTheme::Sakura.as_id(), "sakura");
    assert_eq!(ReaderTheme::Sakura.full_name(), "Cyber-Sakura Dusk");
    assert_eq!(sakura.canvas_hex, 0x110E22);
    assert_eq!(sakura.accent_hex, 0xFF4D8D);
    assert_eq!(sakura.accent_secondary_hex, 0x38BDF8);
    assert_eq!(sakura.aurora_c_hex, 0xC084FC);
    assert_eq!(sakura.text_primary_hex, 0xFDF4FF);

    let matcha = ReaderTheme::Matcha.palette();
    assert_eq!(ReaderTheme::Matcha.as_id(), "matcha");
    assert_eq!(ReaderTheme::Matcha.full_name(), "Kyoto Moss & Gold");
    assert_eq!(matcha.canvas_hex, 0x0C1712);
    assert_eq!(matcha.accent_hex, 0x52D68A);
    assert_eq!(matcha.accent_secondary_hex, 0xF4C95D);
    assert_eq!(matcha.text_primary_hex, 0xF4FAF5);

    let nordic = ReaderTheme::Nordic.palette();
    assert_eq!(ReaderTheme::Nordic.as_id(), "nordic");
    assert_eq!(ReaderTheme::Nordic.full_name(), "Nordic Glacier");
    assert_eq!(nordic.canvas_hex, 0xECF3F9);
    assert_eq!(nordic.accent_hex, 0x036298);
    assert_eq!(nordic.accent_hover_hex, 0x024E7B);
    assert_eq!(nordic.accent_fg_hex, 0xFFFFFF);
    assert_eq!(nordic.accent_secondary_hex, 0x0D9488);
    assert_eq!(nordic.text_primary_hex, 0x0F1D2D);

    let sepia = ReaderTheme::Sepia.palette();
    assert_eq!(ReaderTheme::Sepia.as_id(), "sepia");
    assert_eq!(ReaderTheme::Sepia.full_name(), "Illuminated Vellum");
    assert_eq!(sepia.canvas_hex, 0xF4EAD5);
    assert_eq!(sepia.accent_hex, 0x8C3B07);
    assert_eq!(sepia.accent_hover_hex, 0x702E05);
    assert_eq!(sepia.accent_fg_hex, 0xFFF9EE);
    assert_eq!(sepia.accent_secondary_hex, 0xD97706);
    assert_eq!(sepia.text_primary_hex, 0x241A10);

    let light = ReaderTheme::Light.palette();
    assert_eq!(ReaderTheme::Light.as_id(), "light");
    assert_eq!(ReaderTheme::Light.full_name(), "Warm Editorial");
    assert_eq!(light.canvas_hex, 0xFAF6F0);
    assert_eq!(light.card_hex, 0xE8D8C8);
    assert_eq!(light.primary(), gpui::rgb(0x805747));
    assert_eq!(light.progress_accent(), gpui::rgb(0xC17C60));
    assert_eq!(light.accent_hex, 0x785040);
    assert_eq!(light.accent_hover_hex, 0x694234);
    assert_eq!(light.accent_fg_hex, 0xFAF6F0);
    assert_eq!(light.accent_secondary_hex, 0x694234);
    assert_eq!(light.text_primary_hex, 0x282321);

    // WCAG contrast & rich graphic token verification across all 8 palettes
    for theme in ReaderTheme::ALL {
        let t = theme.tokens();
        assert!((0.0..=360.0).contains(&t.gradient_angle));
        assert_ne!(t.foil_gold_hex, 0);
        assert_ne!(t.glass_highlight_rgba, 0);

        let body_canvas = contrast_ratio(t.text_primary_hex, t.canvas_hex);
        assert!(
            body_canvas >= 11.0,
            "{theme:?} primary text vs canvas got {body_canvas:.2}, expected >= 11.0 (AAA)"
        );
        let body_card = contrast_ratio(t.text_primary_hex, t.card_hex);
        assert!(
            body_card >= 10.0,
            "{theme:?} primary text vs card got {body_card:.2}, expected >= 10.0 (AAA)"
        );
        let body_active = contrast_ratio(t.text_primary_hex, t.active_sentence_bg_hex);
        assert!(
            body_active >= 7.0,
            "{theme:?} active sentence text vs highlight got {body_active:.2}, expected >= 7.0"
        );
        let muted_canvas = contrast_ratio(t.text_muted_hex, t.canvas_hex);
        assert!(
            muted_canvas >= 4.5,
            "{theme:?} muted text vs canvas got {muted_canvas:.2}, expected >= 4.5"
        );
        let muted_card = contrast_ratio(t.text_muted_hex, t.card_hex);
        assert!(
            muted_card >= 4.5,
            "{theme:?} muted text vs card got {muted_card:.2}, expected >= 4.5"
        );
        let muted_sidebar = contrast_ratio(t.text_muted_hex, t.sidebar_hex);
        assert!(
            muted_sidebar >= 4.5,
            "{theme:?} muted text vs sidebar got {muted_sidebar:.2}, expected >= 4.5"
        );
        let accent_btn = contrast_ratio(t.accent_fg_hex, t.accent_hex);
        assert!(
            accent_btn >= 4.6,
            "{theme:?} accent_fg vs accent got {accent_btn:.2}, expected >= 4.6"
        );
        let accent_btn_hover = contrast_ratio(t.accent_fg_hex, t.accent_hover_hex);
        assert!(
            accent_btn_hover >= 4.6,
            "{theme:?} accent_fg vs accent_hover got {accent_btn_hover:.2}, expected >= 4.6"
        );

        // Foreground 12px-14px accent & foil_gold text contrast (>= 4.6:1 WCAG AA) across all surfaces
        for (surface_name, surface_hex) in [
            ("canvas", t.canvas_hex),
            ("sidebar", t.sidebar_hex),
            ("card", t.card_hex),
            ("card_elevated", t.card_elevated_hex),
            ("active_sentence_bg", t.active_sentence_bg_hex),
        ] {
            let acc_cr = contrast_ratio(t.accent_hex, surface_hex);
            assert!(
                acc_cr >= 4.6,
                "{theme:?} accent vs {surface_name} got {acc_cr:.2}, expected >= 4.6"
            );
            let foil_cr = contrast_ratio(t.foil_gold_hex, surface_hex);
            assert!(
                foil_cr >= 4.6,
                "{theme:?} foil_gold vs {surface_name} got {foil_cr:.2}, expected >= 4.6"
            );
        }
        assert!(
            contrast_ratio(t.ocr_badge_fg_hex, t.ocr_badge_bg_hex) >= 4.5,
            "{theme:?} OCR badge contrast must pass WCAG AA"
        );
        assert!(
            contrast_ratio(t.warn_badge_fg_hex, t.warn_badge_bg_hex) >= 4.5,
            "{theme:?} warn badge contrast must pass WCAG AA"
        );
        assert!(
            contrast_ratio(t.danger_badge_fg_hex, t.danger_badge_bg_hex) >= 4.5,
            "{theme:?} danger badge contrast must pass WCAG AA"
        );

        // Canonical ID & serde JSON round-tripping
        assert_eq!(ReaderTheme::from_id(theme.as_id()), theme);
        assert_eq!(
            ReaderTheme::from_id(&theme.as_id().to_ascii_uppercase()),
            theme
        );
        let json = serde_json::to_string(&theme).expect("serialize ReaderTheme");
        assert_eq!(json, format!("\"{}\"", theme.as_id()));
        let decoded: ReaderTheme = serde_json::from_str(&json).expect("deserialize ReaderTheme");
        assert_eq!(decoded, theme);
    }

    assert_eq!(ReaderTheme::default(), ReaderTheme::Light);
    let unset: ReaderTheme = serde_json::from_str("null").expect("load unset theme");
    assert_eq!(unset, ReaderTheme::Light);

    // Preserve the fallback for unknown legacy strings.
    for legacy in ["\"legacy-midnight\"", "\"unknown_v0\"", "\"\""] {
        let fallback: ReaderTheme =
            serde_json::from_str(legacy).expect("graceful fallback deserialize");
        assert_eq!(fallback, ReaderTheme::Dark, "legacy input {legacy}");
    }

    // Full 8-step cycle_next ring
    let mut cur = ReaderTheme::Dark;
    let mut visited = Vec::new();
    for _ in 0..ReaderTheme::ALL.len() {
        visited.push(cur);
        cur = cur.cycle_next();
    }
    assert_eq!(visited.as_slice(), &ReaderTheme::ALL);
    assert_eq!(cur, ReaderTheme::Dark);
}

#[test]
fn persisted_theme_and_font_size_preferences_survive_embedded_backend_restarts() {
    let temp = tempfile::tempdir().expect("tempdir");
    let lib_path = temp.path().join("palette_prefs_library.json");
    let opts = LaunchOptions {
        skip_intro_flag: true,
        ..Default::default()
    };

    for theme in ReaderTheme::ALL {
        let expected_font_pt = {
            let backend: Arc<dyn ReaderBackendHandle> = Arc::new(
                EmbeddedPhononBackend::with_library_path(&lib_path)
                    .expect("open embedded backend for write"),
            );
            let mut ctrl = ReaderController::new(backend, opts.clone(), false, Instant::now());
            let next_pt = step_font_size(ctrl.font_size_pt, 2);
            ctrl.set_theme(theme);
            ctrl.adjust_font_size(2);
            assert_eq!(ctrl.font_size_pt, next_pt);
            next_pt
        };

        let reloaded: Arc<dyn ReaderBackendHandle> = Arc::new(
            EmbeddedPhononBackend::with_library_path(&lib_path)
                .expect("reopen embedded backend for read"),
        );
        assert_eq!(reloaded.preferred_theme(), theme);
        assert_eq!(
            reloaded.preferred_font_size_pt(),
            expected_font_pt,
            "Embedded backend must persist preferred_font_size_pt across restarts"
        );
        let ctrl_reloaded = ReaderController::new(reloaded, opts.clone(), false, Instant::now());
        assert_eq!(
            ctrl_reloaded.theme, theme,
            "Restarting app must restore persisted palette {theme:?}"
        );
        assert_eq!(
            ctrl_reloaded.font_size_pt, expected_font_pt,
            "Restarting app must restore persisted font_size_pt ({expected_font_pt}pt) for {theme:?}"
        );
    }
}

#[test]
fn five_motif_generative_book_covers_are_deterministic_distinct_and_valid_pngs() {
    assert_eq!(
        extract_cover_monogram("The Architecture of Listening"),
        ['A', 'O']
    );
    assert_eq!(
        extract_cover_monogram("Neural Acoustic Codecs"),
        ['N', 'A']
    );

    // Determinism for identical (title, author)
    let bytes_a = synthesize_seeded_cover_png(
        144,
        200,
        "The Architecture of Listening",
        "Elena Vance",
    );
    let bytes_b = synthesize_seeded_cover_png(
        144,
        200,
        "The Architecture of Listening",
        "Elena Vance",
    );
    assert_eq!(bytes_a, bytes_b, "Seeded cover PNG must be 100% deterministic");
    let decoded = decode_render_image(&bytes_a).expect("seeded cover PNG decodes cleanly");
    assert_eq!(decoded.frame_count(), 1);

    // Distinctness across all 5 motifs for the same palette & dimensions
    let mut rendered_motifs = Vec::new();
    for motif in CoverArtMotif::ALL {
        let spec = CoverArtSpec::with_motif("Phonon Edition", "Studio Press", motif);
        assert_eq!(spec.motif, motif);
        assert!(!motif.label().is_empty());
        let png = synthesize_cover_png_with_spec(128, 180, &spec);
        let img = decode_render_image(&png).expect("motif PNG decodes into RenderImage");
        assert_eq!(img.frame_count(), 1);
        rendered_motifs.push(png);
    }
    for i in 0..rendered_motifs.len() {
        for j in (i + 1)..rendered_motifs.len() {
            assert_ne!(
                rendered_motifs[i], rendered_motifs[j],
                "Motifs {:?} and {:?} must render distinct artwork",
                CoverArtMotif::ALL[i],
                CoverArtMotif::ALL[j]
            );
        }
    }

    // Verify hash distribution across diverse book titles hits all 5 motifs
    let mut hit_motifs = HashSet::new();
    for idx in 0..40 {
        let seed = cover_seed_hash(&format!("Collector Volume {idx}"), "Meridian Press");
        hit_motifs.insert(CoverArtMotif::from_seed(seed));
    }
    assert_eq!(
        hit_motifs.len(),
        5,
        "Title+author seed hashing must distribute across all 5 cover motifs"
    );
}

#[test]
fn vector_icons_oscilloscope_ribbons_and_cuda_topology_geometry_behave_cleanly() {
    // 1. Every VectorIcon builds valid, non-empty GPUI vector paths
    for icon in VectorIcon::ALL {
        let paths = build_vector_icon_paths(icon, point(px(4.0), px(4.0)), px(24.0));
        assert!(
            !paths.is_empty(),
            "VectorIcon::{icon:?} must produce at least one PathBuilder contour"
        );
    }

    // 2. Prosody & dual-ribbon harmonic oscilloscope helpers
    let sample_text = "Reading with both eye and ear transforms dense prose into a living space.";
    let energy = prosody_energy_at(sample_text, 1.35, 1.25);
    assert!((0.25..=1.0).contains(&energy));

    let (speak_a, speak_b) = sample_oscilloscope_ribbons(
        PlaybackStatus::Speaking,
        1.25,
        false,
        0.90,
        energy,
        0.85,
        33,
    );
    assert_eq!(speak_a.len(), 33);
    assert_eq!(speak_b.len(), 33);
    assert!(
        speak_a.iter().chain(speak_b.iter()).all(|v| v.is_finite()),
        "All oscilloscope ribbon samples must be finite"
    );
    // Endpoints taper cleanly via raised-sine window
    assert!(speak_a[0].abs() < 1e-4 && speak_a[32].abs() < 1e-4);
    assert!(speak_b[0].abs() < 1e-4 && speak_b[32].abs() < 1e-4);

    for st in [
        PlaybackStatus::Speaking,
        PlaybackStatus::Buffering,
        PlaybackStatus::Paused,
        PlaybackStatus::Stopped,
    ] {
        let (ra, rb) = sample_oscilloscope_ribbons(st, 1.0, false, 0.85, energy, 1.7, 33);
        assert!(ra.iter().chain(rb.iter()).all(|v| v.is_finite() && (-1.0..=1.0).contains(v)));
    }
    let speak_peak = speak_a
        .iter()
        .chain(speak_b.iter())
        .fold(0.0_f32, |acc, &v| acc.max(v.abs()));
    assert!(speak_peak > 0.12 && speak_peak <= 1.0);

    let (stop_a, stop_b) = sample_oscilloscope_ribbons(
        PlaybackStatus::Stopped,
        1.0,
        false,
        0.90,
        energy,
        0.85,
        33,
    );
    let stop_peak = stop_a
        .iter()
        .chain(stop_b.iter())
        .fold(0.0_f32, |acc, &v| acc.max(v.abs()));
    assert!(
        speak_peak > stop_peak * 2.0,
        "Active speaking oscilloscope amplitude ({speak_peak}) must exceed idle breathing horizon ({stop_peak})"
    );

    let (muted_a, _) = sample_oscilloscope_ribbons(
        PlaybackStatus::Speaking,
        1.25,
        true,
        0.90,
        energy,
        0.85,
        33,
    );
    let muted_peak = muted_a.iter().fold(0.0_f32, |acc, &v| acc.max(v.abs()));
    assert!(
        muted_peak < speak_peak,
        "Muted state must attenuate harmonic ribbon amplitude"
    );

    // 3. Hardware topology cubic-Bezier & streaming packet pulse positions
    assert!((eval_cubic_bezier(10.0, 30.0, 70.0, 90.0, 0.0) - 10.0).abs() < 1e-5);
    assert!((eval_cubic_bezier(10.0, 30.0, 70.0, 90.0, 1.0) - 90.0).abs() < 1e-5);
    let mid = eval_cubic_bezier(0.0, 25.0, 75.0, 100.0, 0.5);
    assert!((mid - 50.0).abs() < 1e-4);

    let step2_mode = ComputeMode::ConnectingRemote {
        target: "user@gpu".into(),
        step: CudaConnectStep::VerifyingNvidiaGpu,
        is_direct_url: false,
    };
    let connecting_pkts = topology_packet_positions(&step2_mode, 1.2);
    assert_eq!(connecting_pkts.len(), 3);
    for (u, _) in connecting_pkts {
        assert!((0.0..=0.501).contains(&u));
    }

    let ssh_mode = ComputeMode::ConnectedCudaSsh {
        target: "user@gpu".into(),
        gpu_name: "RTX 4090".into(),
        tunnel_url: "http://127.0.0.1:18765".into(),
    };
    let connected_pkts = topology_packet_positions(&ssh_mode, 2.4);
    assert_eq!(connected_pkts.len(), 6);
    assert!(connected_pkts.iter().any(|&(_, ret)| ret));
    assert!(connected_pkts.iter().any(|&(_, ret)| !ret));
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
    // 2) CUDA modal -> closed, 3) PaletteStudio / Model modal -> closed, 4) active playback -> stopped
    assert!(ctrl.intro.is_active());
    ctrl.handle_escape().unwrap();
    assert!(!ctrl.intro.is_active());
    assert!(ctrl.cuda_modal.is_open);

    ctrl.handle_escape().unwrap();
    assert!(!ctrl.cuda_modal.is_open);

    ctrl.active_modal = ActiveModal::PaletteStudio;
    ctrl.handle_escape().unwrap();
    assert_eq!(ctrl.active_modal, ActiveModal::None);

    ctrl.active_modal = ActiveModal::ModelSettings;
    ctrl.handle_escape().unwrap();
    assert_eq!(ctrl.active_modal, ActiveModal::None);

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

#[test]
fn finite_float_sanitization_guards_oklab_stops_oscilloscope_cuda_topology_and_zero_bounds() {
    let non_finite = [f32::NAN, f32::INFINITY, f32::NEG_INFINITY];

    // 1. sanitize_f32 & sanitize_alpha handle NaN / +-Inf cleanly
    assert_eq!(sanitize_f32(3.25, 0.0), 3.25);
    for &bad in &non_finite {
        assert_eq!(sanitize_f32(bad, 0.75), 0.75);
        assert_eq!(sanitize_f32(bad, f32::NAN), 0.0);
        assert_eq!(sanitize_alpha(bad, 0.4), 0.4);
    }
    assert_eq!(sanitize_alpha(4.0, 0.5), 1.0);
    assert_eq!(sanitize_alpha(-2.0, 0.5), 0.0);

    // 2. Oklab color stops, aurora ribbon stops, and Oklab linear gradients remain strictly finite
    for theme in ReaderTheme::ALL {
        let mut pal = theme.palette();
        for &bad_a in &non_finite {
            for &bad_b in &non_finite {
                let stop = oklab_color_stop(pal.aurora_a(), bad_a, bad_b);
                assert!(stop.percentage.is_finite() && (0.0..=1.0).contains(&stop.percentage));
                assert!(stop.color.h.is_finite());
                assert!(stop.color.s.is_finite());
                assert!(stop.color.l.is_finite());
                assert!(stop.color.a.is_finite() && (0.0..=1.0).contains(&stop.color.a));

                let [s0, s1] = pal.aurora_ribbon_stops(bad_a, bad_b);
                for s in [s0, s1] {
                    assert!(s.percentage.is_finite() && (0.0..=1.0).contains(&s.percentage));
                    assert!(s.color.h.is_finite());
                    assert!(s.color.s.is_finite());
                    assert!(s.color.l.is_finite());
                    assert!(s.color.a.is_finite() && (0.0..=1.0).contains(&s.color.a));
                }

                pal.gradient_angle = bad_a;
                let bg = pal.aurora_ribbon_gradient(bad_a, bad_b);
                // serde_json rejects any NaN/Inf float inside gpui::Background
                assert!(
                    serde_json::to_string(&bg).is_ok(),
                    "Oklab aurora_ribbon_gradient must contain only finite floats for {theme:?}"
                );
                let custom_bg = oklab_linear_gradient(bad_b, s0, s1);
                assert!(serde_json::to_string(&custom_bg).is_ok());
            }
        }
    }

    // 3. prosody_energy_at & sample_oscilloscope_ribbons remain strictly finite under NaN / +-Inf
    let text = "Phonon synthesizes expressive local neural speech with crisp editorial rhythm.";
    for &bad_phase in &[f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 1.5] {
        for &bad_speed in &[f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 1.0] {
            let energy = prosody_energy_at(text, bad_phase, bad_speed);
            assert!(
                energy.is_finite() && (0.25..=1.0).contains(&energy),
                "prosody_energy_at({bad_phase}, {bad_speed}) produced {energy}"
            );
        }
    }

    for status in [
        PlaybackStatus::Speaking,
        PlaybackStatus::Buffering,
        PlaybackStatus::Paused,
        PlaybackStatus::Stopped,
    ] {
        for &bad in &non_finite {
            let (rib_a, rib_b) = sample_oscilloscope_ribbons(status, bad, false, bad, bad, bad, 33);
            assert_eq!(rib_a.len(), 33);
            assert_eq!(rib_b.len(), 33);
            assert!(
                rib_a
                    .iter()
                    .chain(rib_b.iter())
                    .all(|v| v.is_finite() && (-1.0..=1.0).contains(v)),
                "sample_oscilloscope_ribbons({status:?}, {bad}) must emit strictly finite [-1, 1] samples"
            );
        }
    }

    // 4. CUDA topology Bezier interpolation & packet position helpers remain strictly finite
    let modes = [
        ComputeMode::LocalHardware {
            summary: "Apple Metal".into(),
        },
        ComputeMode::ConnectingRemote {
            target: "user@gpu".into(),
            step: CudaConnectStep::StartingEphemeralServer,
            is_direct_url: false,
        },
        ComputeMode::ConnectedCudaSsh {
            target: "user@gpu".into(),
            gpu_name: "RTX 4090".into(),
            tunnel_url: "http://127.0.0.1:18765".into(),
        },
        ComputeMode::ConnectedRemoteUrl {
            url: "https://gpu-box:8765".into(),
            gpu_name: "RTX 4090".into(),
        },
        ComputeMode::ConnectionFailed {
            target: "user@gpu".into(),
            error: "timeout".into(),
        },
    ];
    for &bad in &non_finite {
        let bz = eval_cubic_bezier(bad, bad, bad, bad, bad);
        assert!(bz.is_finite(), "eval_cubic_bezier with {bad} must be finite");
        let bz_u = eval_cubic_bezier(12.0, 40.0, 80.0, 140.0, bad);
        assert!(bz_u.is_finite(), "eval_cubic_bezier u={bad} must be finite");

        for mode in &modes {
            let pkts = topology_packet_positions(mode, bad);
            assert!(!pkts.is_empty());
            for (u, _) in pkts {
                assert!(
                    u.is_finite() && (0.0..=1.0).contains(&u),
                    "topology_packet_positions({mode:?}, {bad}) produced non-finite or out-of-range u={u}"
                );
            }
        }
    }

    // 5. Collapsed zero-pixel / < 2.0px / non-finite canvas bounds & icon builders abort cleanly
    assert!(!is_paintable_canvas_bounds(Bounds::new(
        point(px(0.0), px(0.0)),
        size(px(0.0), px(0.0)),
    )));
    assert!(!is_paintable_canvas_bounds(Bounds::new(
        point(px(0.0), px(0.0)),
        size(px(1.5), px(92.0)),
    )));
    assert!(!is_paintable_canvas_bounds(Bounds::new(
        point(px(0.0), px(0.0)),
        size(px(260.0), px(0.5)),
    )));
    for &bad in &non_finite {
        assert!(!is_paintable_canvas_bounds(Bounds::new(
            point(px(0.0), px(0.0)),
            size(px(bad), px(92.0)),
        )));
        assert!(!is_paintable_canvas_bounds(Bounds::new(
            point(px(bad), px(0.0)),
            size(px(260.0), px(92.0)),
        )));
        assert!(
            build_vector_icon_paths(VectorIcon::Waveform, point(px(bad), px(0.0)), px(24.0))
                .is_empty()
        );
        assert!(
            build_vector_icon_paths(VectorIcon::Waveform, point(px(0.0), px(0.0)), px(bad))
                .is_empty()
        );
    }
    assert!(
        build_vector_icon_paths(VectorIcon::Waveform, point(px(0.0), px(0.0)), px(0.0)).is_empty()
    );
    assert!(is_paintable_canvas_bounds(Bounds::new(
        point(px(0.0), px(0.0)),
        size(px(2.0), px(2.0)),
    )));
}

#[test]
fn launch_intro_honors_reduce_motion_without_60fps_timer_or_wall_clock_motion() {
    let start = Instant::now();

    // 1. Background ticker never runs the 16ms (~60fps) loop when reduce_motion is active
    assert_eq!(
        ticker_interval_for_state(true, false, false),
        Duration::from_millis(16)
    );
    assert_eq!(
        ticker_interval_for_state(true, false, true),
        Duration::from_millis(140),
        "reduce_motion must suppress the 16ms launch-intro redraw loop"
    );
    assert_eq!(
        ticker_interval_for_state(true, true, true),
        Duration::from_millis(64)
    );

    // 2. While engine is still warming up (`engine_ready = false`), reduce_motion freezes the intro
    //    onto a completely static settled frame (`phase = 0.0`, static settled waveform bars)
    let mut warming_intro = LaunchIntroState::new(&LaunchOptions::default(), start);
    assert!(warming_intro.is_active());
    assert!(!warming_intro.set_reduce_motion(true, false));
    assert!(warming_intro.is_active());
    assert!(warming_intro.is_reduce_motion());

    for offset_ms in [0_u64, 450, 2_800, 5_600, 9_400] {
        let t = start + Duration::from_millis(offset_ms);
        assert_eq!(
            warming_intro.visual_phase_secs_at(t, true),
            0.0,
            "reduce_motion must lock visual phase to 0.0 across wall-clock time"
        );
        assert_eq!(
            warming_intro.waveform_bar_heights_at(t),
            SETTLED_WAVEFORM_BARS,
            "reduce_motion must render static settled waveform bars without wall-clock oscillation"
        );
        assert_eq!(warming_intro.waveform_opacity_at(t), 1.0);
        assert_eq!(warming_intro.wordmark_opacity_at(t), 1.0);
        assert_eq!(warming_intro.cover_fade_opacity_at(t), 1.0);
    }

    // 3. Once engine is ready, OS/GPUI reduce_motion immediately bypasses the intro into workspace
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let mut ctrl = ReaderController::new(backend, LaunchOptions::default(), true, start);
    assert!(ctrl.intro.is_active());
    assert!(
        ctrl.apply_reduce_motion(true),
        "Active OS reduce_motion on a ready backend must bypass the 10s intro"
    );
    assert!(!ctrl.intro.is_active());
    assert!(ctrl.intro.was_skipped());
    assert!(
        ctrl.cuda_modal.is_open,
        "Bypassing intro under reduce_motion on macOS must still trigger first-run CUDA prompt"
    );
}

#[test]
fn escape_inside_text_input_returns_root_focus_without_blurring_or_losing_shortcuts() {
    // 1. TextInput cancel focus resolution returns the registered root FocusHandle (never None/blur)
    assert_eq!(
        resolve_cancel_focus(Some(&"phonon-root-focus-handle")),
        CancelFocusOutcome::ReturnTo("phonon-root-focus-handle")
    );
    assert_eq!(
        resolve_cancel_focus::<&str>(None),
        CancelFocusOutcome::RetainValidFocus
    );

    // 2. Pressing Escape while a TextInput (Search, CUDA address, or Model URL/ID) is focused
    //    exits the field back to root focus without killing active playback or closing the modal;
    //    Space and subsequent Escape work immediately on the restored root focus!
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
    ctrl.open_demo_document(DocumentFormat::Epub).unwrap();
    ctrl.toggle_play_pause().unwrap();
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);

    // Case A: Search input focused during active narration -> Escape exits input to root focus,
    // keeping narration speaking; then Space pauses/resumes and second Escape stops playback!
    assert_eq!(
        ctrl.handle_escape_key(true).unwrap(),
        EscapeFocusAction::ExitTextInputToRootFocus
    );
    assert_eq!(
        ctrl.playback.status,
        PlaybackStatus::Speaking,
        "Exiting Search TextInput on first Escape must not stop active narration"
    );
    ctrl.toggle_play_pause().unwrap();
    assert_eq!(ctrl.playback.status, PlaybackStatus::Paused);
    ctrl.toggle_play_pause().unwrap();
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);
    assert_eq!(
        ctrl.handle_escape_key(false).unwrap(),
        EscapeFocusAction::HandledOnRootFocus
    );
    assert_eq!(ctrl.playback.status, PlaybackStatus::Stopped);

    // Case B: ModelSettings modal open with Model URL/ID input focused -> first Escape exits input
    // to root focus, second Escape closes ModelSettings modal
    ctrl.active_modal = ActiveModal::ModelSettings;
    assert_eq!(
        ctrl.handle_escape_key(true).unwrap(),
        EscapeFocusAction::ExitTextInputToRootFocus
    );
    assert_eq!(ctrl.active_modal, ActiveModal::ModelSettings);
    assert_eq!(
        ctrl.handle_escape_key(false).unwrap(),
        EscapeFocusAction::HandledOnRootFocus
    );
    assert_eq!(ctrl.active_modal, ActiveModal::None);

    // Case C: CUDA modal open with SSH address input focused -> first Escape exits input to root focus,
    // second Escape dismisses CUDA modal
    ctrl.cuda_modal.open_modal();
    assert!(ctrl.cuda_modal.is_open);
    assert_eq!(
        ctrl.handle_escape_key(true).unwrap(),
        EscapeFocusAction::ExitTextInputToRootFocus
    );
    assert!(ctrl.cuda_modal.is_open);
    assert_eq!(
        ctrl.handle_escape_key(false).unwrap(),
        EscapeFocusAction::HandledOnRootFocus
    );
    assert!(!ctrl.cuda_modal.is_open);
}

#[test]
fn narrow_two_pixel_book_cover_draw_plan_never_inverts_clamp_bounds_across_all_motifs() {
    let base_spec = CoverArtSpec::from_title_author("Phonon Architecture", "Ada Lovelace");

    // 1. Sub-2px and non-finite bounds reject cleanly before building cover quads or paths
    for invalid_bounds in [
        Bounds::new(point(px(0.0), px(0.0)), size(px(0.0), px(0.0))),
        Bounds::new(point(px(0.0), px(0.0)), size(px(1.99), px(92.0))),
        Bounds::new(point(px(0.0), px(0.0)), size(px(88.0), px(1.99))),
        Bounds::new(point(px(f32::NAN), px(0.0)), size(px(88.0), px(124.0))),
        Bounds::new(point(px(0.0), px(0.0)), size(px(f32::INFINITY), px(124.0))),
    ] {
        assert!(build_book_cover_draw_plan(invalid_bounds, &base_spec).is_none());
    }

    // 2. Narrow 2.0..2.5px widths (where w * 0.4 < 1.0) and standard sizes build without panicking
    //    across all five generative CoverArtMotif illustrations
    for motif in CoverArtMotif::ALL {
        let mut spec = base_spec.clone();
        spec.motif = motif;

        for (w, h) in [
            (2.0_f32, 2.0_f32),
            (2.1, 2.0),
            (2.25, 92.0),
            (2.49, 124.0),
            (2.5, 2.5),
            (8.0, 12.0),
            (88.0, 124.0),
        ] {
            let bounds = Bounds::new(point(px(4.0), px(6.0)), size(px(w), px(h)));
            let plan = build_book_cover_draw_plan(bounds, &spec)
                .unwrap_or_else(|| panic!("expected valid cover plan for {w}x{h} ({motif:?})"));
            assert!(
                plan.spine_w.is_finite() && plan.spine_w > 0.0 && plan.spine_w <= w * 0.4 + 1e-5,
                "invalid spine_w={} for {w}x{h} ({motif:?})",
                plan.spine_w
            );
            assert!(
                plan.board_w.is_finite() && plan.board_w > 0.0,
                "invalid board_w={} for {w}x{h} ({motif:?})",
                plan.board_w
            );
            assert!(
                (plan.spine_w + plan.board_w - w).abs() < 1e-4,
                "spine_w ({}) + board_w ({}) must partition width {w}",
                plan.spine_w,
                plan.board_w
            );
            assert!(
                plan.quads.len() >= 4,
                "expected board + 3 spine quads for {w}x{h} ({motif:?})"
            );
            assert!(
                !plan.paths.is_empty(),
                "expected motif vector paths for {w}x{h} ({motif:?})"
            );
        }

        // Raster cover PNG fallback also handles tiny dimensions without clamp inversion
        let tiny_png = synthesize_cover_png_with_spec(1, 1, &spec);
        assert!(!tiny_png.is_empty());
    }
}

#[test]
fn model_catalog_scores_all_243_packages_sorts_downloaded_first_and_resolves_release_dates() {
    use phonon_cuda_ssh::{
        HardwareScoringTarget, assess_catalog_model, audio_cpp_package_catalog,
    };

    // 1. Parse exact VRAM from nvidia-smi summary ("NVIDIA GeForce RTX 5070, 12227 MiB")
    let rtx5070 =
        HardwareScoringTarget::from_cuda_gpu_summary("NVIDIA GeForce RTX 5070, 12227 MiB");
    assert_eq!(rtx5070.device_kind, "cuda");
    assert_eq!(rtx5070.usable_memory_mb, 12_227);

    // 2. Every single one of the 243 audio.cpp packages receives a deterministic score, fit, size, and release date
    let catalog = audio_cpp_package_catalog();
    assert!(catalog.len() >= 240);
    for (pkg_id, title) in catalog {
        let a = assess_catalog_model(pkg_id, title, None, &rtx5070);
        assert!(
            (12..=99).contains(&a.run_score),
            "out-of-range score {} for {pkg_id}",
            a.run_score
        );
        assert!(!a.run_fit.is_empty(), "empty fit label for {pkg_id}");
        assert!(!a.release_date.is_empty(), "empty release date for {pkg_id}");
        assert!(a.size_mb >= 12, "unexpectedly small size_mb={} for {pkg_id}", a.size_mb);
    }

    let phonon_q8 = assess_catalog_model(
        "gradium_phonon_31m_en_q8_0",
        "Phonon 31m English Q8_0 GGUF",
        None,
        &rtx5070,
    );
    let voxtral_bf16 = assess_catalog_model(
        "voxtral_4b_tts_2603_bf16",
        "Voxtral 4B TTS 2603 BF16 GGUF",
        None,
        &rtx5070,
    );
    let rk_npu = assess_catalog_model(
        "kokoro_82m_generator_rk3588",
        "Kokoro 82M NPU Generator RKNN (RK3588)",
        None,
        &rtx5070,
    );
    assert!(phonon_q8.run_score >= 95);
    assert_eq!(phonon_q8.release_date, "Nov 2025");
    assert_eq!(voxtral_bf16.release_date, "Mar 2026");
    assert!(phonon_q8.run_score > voxtral_bf16.run_score);
    assert_eq!(rk_npu.run_score, 15);
    assert_eq!(rk_npu.run_fit, "NPU Only");

    // 3. GPUI controller keeps downloaded (`installed == true`) models first, and promotes newly downloaded models
    let backend: Arc<dyn ReaderBackendHandle> = Arc::new(StandaloneDemoBackend::new());
    let mut ctrl = ReaderController::new(
        backend,
        LaunchOptions {
            skip_intro_flag: true,
            ..Default::default()
        },
        false,
        Instant::now(),
    );
    let seen_uninstalled = ctrl
        .model_catalog
        .iter()
        .map(|m| m.installed)
        .collect::<Vec<_>>();
    let first_false = seen_uninstalled
        .iter()
        .position(|&inst| !inst)
        .unwrap_or(seen_uninstalled.len());
    assert!(
        seen_uninstalled[first_false..].iter().all(|&inst| !inst),
        "All downloaded models must precede uninstalled models: {:?}",
        ctrl.model_catalog
    );

    // Selecting an uninstalled model marks it downloaded + active and promotes it to index 0!
    ctrl.select_catalog_model("facebook/mms-tts-eng").unwrap();
    assert_eq!(ctrl.model_catalog[0].id, "facebook/mms-tts-eng");
    assert!(ctrl.model_catalog[0].installed);
    assert!(ctrl.model_catalog[0].active);
    assert_eq!(ctrl.model_catalog[0].release_date, "May 2023");
}
