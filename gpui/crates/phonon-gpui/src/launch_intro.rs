use std::f32::consts::PI;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use gpui::{MouseButton, div, prelude::*, px, relative};

use crate::backend::EngineReadiness;
use crate::graphics::{
    VectorIcon, duotone_icon_element, render_ambient_aurora_canvas,
    render_welcome_sculpture_canvas, vector_icon_element,
};
use crate::theme::ThemePalette;

pub const LAUNCH_INTRO_DURATION_SECS: f32 = 10.0;
pub const SETTLED_WAVEFORM_BARS: [f32; 9] = [0.24, 0.44, 0.72, 0.54, 0.96, 0.60, 0.78, 0.42, 0.22];

/// Computes the background state-polling interval, ensuring the 16ms (~60fps) launch-intro
/// redraw loop NEVER runs when OS or app `reduce_motion` is active.
#[inline]
pub fn ticker_interval_for_state(
    intro_active: bool,
    busy_background_work: bool,
    reduce_motion: bool,
) -> Duration {
    if intro_active && !reduce_motion {
        Duration::from_millis(16)
    } else if busy_background_work {
        Duration::from_millis(64)
    } else {
        Duration::from_millis(140)
    }
}

#[derive(Debug, Clone, Default)]
pub struct LaunchOptions {
    pub initial_document: Option<PathBuf>,
    pub skip_intro_flag: bool,
    pub reduce_motion_env: bool,
}

impl LaunchOptions {
    pub fn from_args_and_env<I, S>(args: I, skip_intro_env: Option<&str>) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let mut initial_document = None;
        let mut skip_intro_flag = false;

        for arg in args.into_iter().skip(1) {
            let s = arg.as_ref();
            if s == "--skip-intro" || s == "--no-intro" {
                skip_intro_flag = true;
            } else if !s.starts_with('-') && initial_document.is_none() {
                initial_document = Some(PathBuf::from(s));
            }
        }

        let reduce_motion_env = skip_intro_env
            .map(|val| matches!(val.trim(), "1" | "true" | "TRUE" | "yes" | "YES"))
            .unwrap_or(false);

        Self {
            initial_document,
            skip_intro_flag,
            reduce_motion_env,
        }
    }

    pub fn should_bypass_intro(&self) -> bool {
        self.initial_document.is_some() || self.skip_intro_flag || self.reduce_motion_env
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LaunchIntroPhase {
    OpeningPages,
    MorphingToWaveform,
    WordmarkResonance,
    SettlingIntoWorkspace,
    Completed,
}

impl LaunchIntroPhase {
    pub fn subtitle(self) -> &'static str {
        match self {
            Self::OpeningPages => "Opening local editorial typography & vector graphics engine…",
            Self::MorphingToWaveform => "Synthesizing 24 kHz neural acoustic pipeline…",
            Self::WordmarkResonance => "Phonon 31M speech, astrolabe canvas & offline OCR ready",
            Self::SettlingIntoWorkspace | Self::Completed => "Entering reading workspace…",
        }
    }
}

#[derive(Debug, Clone)]
pub struct LaunchIntroState {
    started_at: Instant,
    active: bool,
    skipped: bool,
    reduce_motion: bool,
}

impl LaunchIntroState {
    pub fn new(options: &LaunchOptions, now: Instant) -> Self {
        let bypass = options.should_bypass_intro();
        Self {
            started_at: now,
            active: !bypass,
            skipped: bypass,
            reduce_motion: options.reduce_motion_env,
        }
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    pub fn was_skipped(&self) -> bool {
        self.skipped
    }

    pub fn is_reduce_motion(&self) -> bool {
        self.reduce_motion
    }

    /// Synchronizes OS/GPUI `reduce_motion` state onto the launch intro:
    /// - When `reduce_motion` is active and `engine_ready` is `true`, bypasses the intro immediately.
    /// - When `reduce_motion` is active while `engine_ready` is still `false`, freezes the intro onto
    ///   its settled static frame (`phase = 0.0`, static waveform bars, zero 16ms redraw timer).
    pub fn set_reduce_motion(&mut self, reduce_motion: bool, engine_ready: bool) -> bool {
        self.reduce_motion = reduce_motion;
        if reduce_motion && self.active && engine_ready {
            self.active = false;
            self.skipped = true;
            return true;
        }
        false
    }

    pub fn elapsed_secs_at(&self, now: Instant) -> f32 {
        now.saturating_duration_since(self.started_at).as_secs_f32()
    }

    /// Visual animation phase (`0.0` fixed when `reduce_motion` is active so vector canvases stay static).
    pub fn visual_phase_secs_at(&self, now: Instant, reduce_motion: bool) -> f32 {
        if self.reduce_motion || reduce_motion {
            0.0
        } else {
            self.elapsed_secs_at(now)
        }
    }

    pub fn progress_at(&self, now: Instant) -> f32 {
        if !self.active || self.reduce_motion {
            return 1.0;
        }
        (self.elapsed_secs_at(now) / LAUNCH_INTRO_DURATION_SECS).clamp(0.0, 1.0)
    }

    pub fn phase_at(&self, now: Instant) -> LaunchIntroPhase {
        if !self.active {
            return LaunchIntroPhase::Completed;
        }
        if self.reduce_motion {
            return LaunchIntroPhase::WordmarkResonance;
        }
        let p = self.progress_at(now);
        if p < 0.28 {
            LaunchIntroPhase::OpeningPages
        } else if p < 0.62 {
            LaunchIntroPhase::MorphingToWaveform
        } else if p < 0.88 {
            LaunchIntroPhase::WordmarkResonance
        } else if p < 1.0 {
            LaunchIntroPhase::SettlingIntoWorkspace
        } else {
            LaunchIntroPhase::Completed
        }
    }

    /// Advances timeline state; returns `true` on the exact frame the intro finishes.
    pub fn tick(&mut self, now: Instant) -> bool {
        if !self.active {
            return false;
        }
        if self.elapsed_secs_at(now) >= LAUNCH_INTRO_DURATION_SECS {
            self.active = false;
            return true;
        }
        false
    }

    /// Immediately dismisses the launch intro (`Skip Intro` button or `Escape`).
    pub fn skip(&mut self) -> bool {
        if !self.active {
            return false;
        }
        self.active = false;
        self.skipped = true;
        true
    }

    pub fn book_spread_opacity_at(&self, now: Instant) -> f32 {
        if self.reduce_motion {
            return 0.0;
        }
        let p = self.progress_at(now);
        if p < 0.12 {
            (p / 0.12).clamp(0.0, 1.0)
        } else if p < 0.30 {
            1.0
        } else if p < 0.58 {
            1.0 - ((p - 0.30) / 0.28).clamp(0.0, 1.0)
        } else {
            0.0
        }
    }

    pub fn waveform_opacity_at(&self, now: Instant) -> f32 {
        if self.reduce_motion {
            return 1.0;
        }
        let p = self.progress_at(now);
        if p < 0.22 {
            0.15
        } else if p < 0.48 {
            0.15 + 0.85 * ((p - 0.22) / 0.26).clamp(0.0, 1.0)
        } else {
            1.0
        }
    }

    pub fn wordmark_opacity_at(&self, now: Instant) -> f32 {
        if self.reduce_motion {
            return 1.0;
        }
        let p = self.progress_at(now);
        if p < 0.35 {
            (p / 0.35) * 0.45
        } else if p < 0.65 {
            0.45 + 0.55 * ((p - 0.35) / 0.30).clamp(0.0, 1.0)
        } else {
            1.0
        }
    }

    /// Computes normalized heights (`0.12..=1.0`) for Phonon's 9-bar acoustic emblem,
    /// returning static [`SETTLED_WAVEFORM_BARS`] when `reduce_motion` is active.
    pub fn waveform_bar_heights_for_motion(&self, now: Instant, reduce_motion: bool) -> [f32; 9] {
        if self.reduce_motion || reduce_motion {
            return SETTLED_WAVEFORM_BARS;
        }
        let t = self.elapsed_secs_at(now);
        let p = self.progress_at(now);
        let morph = ((p - 0.18) / 0.38).clamp(0.0, 1.0);

        let mut bars = [0.16_f32; 9];
        for (i, slot) in bars.iter_mut().enumerate() {
            let phase = i as f32 * 0.68;
            let wave = (t * 3.6 + phase).sin() * 0.18 + (t * 6.1 - phase * 0.7).cos() * 0.08;
            let target = (SETTLED_WAVEFORM_BARS[i] + wave).clamp(0.16, 1.0);
            let page_flat = 0.22 + ((i as f32 - 4.0).abs() * 0.03);
            *slot = (page_flat * (1.0 - morph) + target * morph).clamp(0.12, 1.0);
        }
        bars
    }

    /// Computes normalized heights (`0.12..=1.0`) for Phonon's 9-bar acoustic emblem.
    pub fn waveform_bar_heights_at(&self, now: Instant) -> [f32; 9] {
        self.waveform_bar_heights_for_motion(now, self.reduce_motion)
    }

    pub fn cover_fade_opacity_at(&self, now: Instant) -> f32 {
        if self.reduce_motion {
            return 1.0;
        }
        let p = self.progress_at(now);
        if p > 0.90 {
            let tail = ((p - 0.90) / 0.10).clamp(0.0, 1.0);
            0.5 + 0.5 * (tail * PI).cos()
        } else {
            1.0
        }
    }
}

pub fn render_launch_intro<F>(
    intro: &LaunchIntroState,
    now: Instant,
    palette: &ThemePalette,
    readiness: &EngineReadiness,
    reduce_motion: bool,
    on_skip: F,
) -> impl IntoElement
where
    F: Fn(&gpui::MouseDownEvent, &mut gpui::Window, &mut gpui::App) + 'static,
{
    let rm = reduce_motion || intro.is_reduce_motion();
    let elapsed = intro.elapsed_secs_at(now);
    let anim_phase = intro.visual_phase_secs_at(now, rm);
    let progress = if rm { 1.0 } else { intro.progress_at(now) };
    let phase = if rm {
        LaunchIntroPhase::WordmarkResonance
    } else {
        intro.phase_at(now)
    };
    let wave_alpha = if rm {
        1.0
    } else {
        intro.waveform_opacity_at(now).clamp(0.18, 1.0)
    };
    let wordmark_alpha = if rm {
        1.0
    } else {
        intro.wordmark_opacity_at(now).clamp(0.25, 1.0)
    };
    let bars = intro.waveform_bar_heights_for_motion(now, rm);
    let remaining_secs = (LAUNCH_INTRO_DURATION_SECS - elapsed).max(0.0);
    let header_badge = if rm {
        format!("PHONON READER • {}", palette.theme.full_name())
    } else {
        format!(
            "PHONON READER • {} • {:.1}s",
            palette.theme.full_name(),
            remaining_secs
        )
    };

    div()
        .id("phonon-launch-intro")
        .relative()
        .size_full()
        .overflow_hidden()
        .bg(palette.canvas())
        .text_color(palette.text_primary())
        .child(
            div()
                .absolute()
                .inset_0()
                .child(render_ambient_aurora_canvas(*palette, anim_phase, 1.15)),
        )
        .child(
            div()
                .relative()
                .size_full()
                .flex()
                .flex_col()
                .justify_between()
                .p_8()
                .child(
                    // Top bar with palette badge + Skip Intro (Esc) pill
                    div()
                        .flex()
                        .flex_row()
                        .w_full()
                        .justify_between()
                        .items_center()
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap_2()
                                .text_xs()
                                .text_color(palette.text_muted())
                                .child(duotone_icon_element(
                                    VectorIcon::PaletteGem,
                                    15.0,
                                    palette.accent(),
                                    palette.foil_gold(),
                                ))
                                .child(header_badge),
                        )
                        .child(
                            div()
                                .id("skip-intro-btn")
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap_1p5()
                                .px_3p5()
                                .py_1p5()
                                .rounded_full()
                                .border_1()
                                .border_color(palette.border())
                                .bg(palette.card().alpha(0.90))
                                .text_xs()
                                .text_color(palette.text_primary())
                                .cursor_pointer()
                                .hover(|s| {
                                    s.bg(palette.card_elevated()).border_color(palette.accent())
                                })
                                .on_mouse_down(MouseButton::Left, on_skip)
                                .child("Skip Intro (Esc)")
                                .child(vector_icon_element(
                                    VectorIcon::SkipNext,
                                    12.0,
                                    palette.accent(),
                                )),
                        ),
                )
                .child(
                    // Center stage: 60fps open-book vector sculpture + 9-bar harmonic emblem + wordmark
                    div()
                        .flex()
                        .flex_col()
                        .items_center()
                        .justify_center()
                        .gap_5()
                        .child(render_welcome_sculpture_canvas(*palette, anim_phase))
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .items_center()
                                .justify_center()
                                .gap_2p5()
                                .h(px(96.0))
                                .px_8()
                                .py_3()
                                .rounded_2xl()
                                .border_1()
                                .border_color(palette.border())
                                .bg(palette.card().alpha(0.86))
                                .children(bars.into_iter().enumerate().map(|(idx, height_frac)| {
                                    let h_px = (14.0 + height_frac * 62.0).round();
                                    let bar_col = if idx == 4 {
                                        palette.foil_gold()
                                    } else if idx % 2 == 0 {
                                        palette.accent()
                                    } else {
                                        palette.accent_secondary()
                                    };
                                    div()
                                        .w(px(8.5))
                                        .h(px(h_px))
                                        .rounded_full()
                                        .bg(bar_col.alpha(wave_alpha))
                                })),
                        )
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .items_center()
                                .gap_1p5()
                                .child(
                                    div()
                                        .text_size(px(38.0))
                                        .line_height(px(44.0))
                                        .text_color(palette.text_primary().alpha(wordmark_alpha))
                                        .child("P H O N O N"),
                                )
                                .child(
                                    div()
                                        .text_sm()
                                        .text_color(palette.accent())
                                        .child("EPUB & PDF Editorial Narration Studio"),
                                )
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(palette.text_muted())
                                        .child(phase.subtitle()),
                                ),
                        ),
                )
                .child(
                    // Footer readiness status + 10.0-second timeline progress bar
                    div()
                        .flex()
                        .flex_col()
                        .w_full()
                        .gap_3()
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .justify_between()
                                .items_center()
                                .px_4()
                                .py_2p5()
                                .rounded_lg()
                                .border_1()
                                .border_color(palette.border())
                                .bg(palette.card().alpha(0.88))
                                .child(
                                    div()
                                        .flex()
                                        .items_center()
                                        .gap_2()
                                        .child(
                                            div().size(px(8.0)).rounded_full().bg(
                                                if readiness.ready {
                                                    palette.ocr_badge_fg()
                                                } else {
                                                    palette.foil_gold()
                                                },
                                            ),
                                        )
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(palette.text_primary())
                                                .child(readiness.stage_label.clone()),
                                        )
                                        .child(
                                            div()
                                                .text_xs()
                                                .text_color(palette.text_muted())
                                                .child(format!("• {}", readiness.detail)),
                                        ),
                                )
                                .child(
                                    div()
                                        .flex()
                                        .items_center()
                                        .gap_1p5()
                                        .text_xs()
                                        .text_color(palette.accent())
                                        .child(vector_icon_element(
                                            VectorIcon::GpuChip,
                                            13.0,
                                            palette.accent(),
                                        ))
                                        .child(format!(
                                            "{} • {}",
                                            readiness.active_model, readiness.compute_summary
                                        )),
                                ),
                        )
                        .child(
                            div()
                                .w_full()
                                .h(px(4.5))
                                .rounded_full()
                                .bg(palette.sidebar())
                                .child(
                                    div()
                                        .h_full()
                                        .w(relative(progress))
                                        .rounded_full()
                                        .bg(palette.progress_accent()),
                                ),
                        ),
                ),
        )
}
