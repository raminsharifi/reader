use std::f32::consts::PI;
use std::path::PathBuf;
use std::time::Instant;

use gpui::{MouseButton, div, prelude::*, px, relative, rgb, rgba};

use crate::backend::EngineReadiness;

pub const LAUNCH_INTRO_DURATION_SECS: f32 = 10.0;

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
            Self::OpeningPages => "Opening local editorial typography engine…",
            Self::MorphingToWaveform => "Synthesizing 24 kHz neural acoustic pipeline…",
            Self::WordmarkResonance => "Phonon 31M speech & offline OCR ready",
            Self::SettlingIntoWorkspace | Self::Completed => "Entering reading workspace…",
        }
    }
}

#[derive(Debug, Clone)]
pub struct LaunchIntroState {
    started_at: Instant,
    active: bool,
    skipped: bool,
}

impl LaunchIntroState {
    pub fn new(options: &LaunchOptions, now: Instant) -> Self {
        let bypass = options.should_bypass_intro();
        Self {
            started_at: now,
            active: !bypass,
            skipped: bypass,
        }
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    pub fn was_skipped(&self) -> bool {
        self.skipped
    }

    pub fn elapsed_secs_at(&self, now: Instant) -> f32 {
        now.saturating_duration_since(self.started_at).as_secs_f32()
    }

    pub fn progress_at(&self, now: Instant) -> f32 {
        if !self.active {
            return 1.0;
        }
        (self.elapsed_secs_at(now) / LAUNCH_INTRO_DURATION_SECS).clamp(0.0, 1.0)
    }

    pub fn phase_at(&self, now: Instant) -> LaunchIntroPhase {
        if !self.active {
            return LaunchIntroPhase::Completed;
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
        let p = self.progress_at(now);
        if p < 0.35 {
            (p / 0.35) * 0.45
        } else if p < 0.65 {
            0.45 + 0.55 * ((p - 0.35) / 0.30).clamp(0.0, 1.0)
        } else {
            1.0
        }
    }

    /// Computes normalized heights (`0.12..=1.0`) for Phonon's 9-bar acoustic emblem.
    pub fn waveform_bar_heights_at(&self, now: Instant) -> [f32; 9] {
        let t = self.elapsed_secs_at(now);
        let p = self.progress_at(now);
        let morph = ((p - 0.18) / 0.38).clamp(0.0, 1.0);
        let base_profile: [f32; 9] = [0.24, 0.44, 0.72, 0.54, 0.96, 0.60, 0.78, 0.42, 0.22];

        let mut bars = [0.16_f32; 9];
        for (i, slot) in bars.iter_mut().enumerate() {
            let phase = i as f32 * 0.68;
            let wave = (t * 3.6 + phase).sin() * 0.18 + (t * 6.1 - phase * 0.7).cos() * 0.08;
            let target = (base_profile[i] + wave).clamp(0.16, 1.0);
            let page_flat = 0.22 + ((i as f32 - 4.0).abs() * 0.03);
            *slot = (page_flat * (1.0 - morph) + target * morph).clamp(0.12, 1.0);
        }
        bars
    }

    pub fn cover_fade_opacity_at(&self, now: Instant) -> f32 {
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
    readiness: &EngineReadiness,
    on_skip: F,
) -> impl IntoElement
where
    F: Fn(&gpui::MouseDownEvent, &mut gpui::Window, &mut gpui::App) + 'static,
{
    let progress = intro.progress_at(now);
    let phase = intro.phase_at(now);
    let book_alpha = intro.book_spread_opacity_at(now);
    let wave_alpha = intro.waveform_opacity_at(now);
    let wordmark_alpha = intro.wordmark_opacity_at(now);
    let bars = intro.waveform_bar_heights_at(now);
    let remaining_secs = (LAUNCH_INTRO_DURATION_SECS - intro.elapsed_secs_at(now)).max(0.0);

    let book_line_alpha = ((book_alpha * 255.0) as u32).min(255);
    let wave_bar_alpha = ((wave_alpha * 255.0) as u32).clamp(40, 255);
    let word_alpha = ((wordmark_alpha * 255.0) as u32).clamp(60, 255);

    div()
        .id("phonon-launch-intro")
        .size_full()
        .flex()
        .flex_col()
        .justify_between()
        .p_8()
        .bg(rgb(0x0A0C11))
        .text_color(rgb(0xECEFF6))
        .child(
            // Top bar with version tag + Skip Intro (Esc) pill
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
                        .text_color(rgb(0x949EB5))
                        .child("PHONON READER • GPUI DESKTOP STUDIO")
                        .child(format!("• {:.1}s", remaining_secs)),
                )
                .child(
                    div()
                        .id("skip-intro-btn")
                        .px_3()
                        .py_1p5()
                        .rounded_full()
                        .border_1()
                        .border_color(rgb(0x2D374D))
                        .bg(rgb(0x141925))
                        .text_xs()
                        .text_color(rgb(0xECEFF6))
                        .cursor_pointer()
                        .hover(|s| s.bg(rgb(0x1F293D)).border_color(rgb(0x6CA6FF)))
                        .on_mouse_down(MouseButton::Left, on_skip)
                        .child("Skip Intro (Esc)"),
                ),
        )
        .child(
            // Center stage: Open book pages morphing into 9-bar acoustic waveform + PHONON wordmark
            div()
                .flex()
                .flex_col()
                .items_center()
                .justify_center()
                .gap_6()
                .child(
                    // Stylized Open Book Spread (fades out as waveform rises)
                    div()
                        .flex()
                        .flex_row()
                        .gap_2()
                        .items_center()
                        .justify_center()
                        .when(book_alpha > 0.04, |el| {
                            el.child(render_stylized_book_page(book_line_alpha, true))
                                .child(
                                    div()
                                        .w(px(3.0))
                                        .h(px(76.0))
                                        .rounded_full()
                                        .bg(rgba((0x6CA6FF << 8) | book_line_alpha)),
                                )
                                .child(render_stylized_book_page(book_line_alpha, false))
                        }),
                )
                .child(
                    // 9-Bar Acoustic Waveform Emblem
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .justify_center()
                        .gap_2p5()
                        .h(px(116.0))
                        .px_8()
                        .py_4()
                        .rounded_2xl()
                        .border_1()
                        .border_color(rgb(0x1F2A3F))
                        .bg(rgb(0x10141E))
                        .children(bars.into_iter().enumerate().map(|(idx, height_frac)| {
                            let h_px = (18.0 + height_frac * 76.0).round();
                            let bar_hex = if idx == 4 {
                                0x8EC0FF_u32
                            } else if idx % 2 == 0 {
                                0x6CA6FF_u32
                            } else {
                                0x4B83E8_u32
                            };
                            div()
                                .w(px(9.0))
                                .h(px(h_px))
                                .rounded_full()
                                .bg(rgba((bar_hex << 8) | wave_bar_alpha))
                        })),
                )
                .child(
                    // Glowing PHONON Wordmark & Subtitle
                    div()
                        .flex()
                        .flex_col()
                        .items_center()
                        .gap_2()
                        .child(
                            div()
                                .text_size(px(38.0))
                                .line_height(px(44.0))
                                .text_color(rgba((0xECEFF6 << 8) | word_alpha))
                                .child("P H O N O N"),
                        )
                        .child(
                            div()
                                .text_sm()
                                .text_color(rgb(0x6CA6FF))
                                .child("EPUB & PDF Editorial Narration Studio"),
                        )
                        .child(
                            div()
                                .text_xs()
                                .text_color(rgb(0x949EB5))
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
                        .border_color(rgb(0x1E2638))
                        .bg(rgb(0x121621))
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap_2()
                                .child(
                                    div()
                                        .size(px(8.0))
                                        .rounded_full()
                                        .bg(if readiness.ready {
                                            rgb(0x34D399)
                                        } else {
                                            rgb(0xFBBF24)
                                        }),
                                )
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(rgb(0xECEFF6))
                                        .child(readiness.stage_label.clone()),
                                )
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(rgb(0x949EB5))
                                        .child(format!("• {}", readiness.detail)),
                                ),
                        )
                        .child(
                            div()
                                .text_xs()
                                .text_color(rgb(0x6CA6FF))
                                .child(format!(
                                    "{} • {}",
                                    readiness.active_model, readiness.compute_summary
                                )),
                        ),
                )
                .child(
                    div()
                        .w_full()
                        .h(px(4.0))
                        .rounded_full()
                        .bg(rgb(0x1A2030))
                        .child(
                            div()
                                .h_full()
                                .w(relative(progress))
                                .rounded_full()
                                .bg(rgb(0x6CA6FF)),
                        ),
                ),
        )
}

fn render_stylized_book_page(alpha: u32, left_page: bool) -> impl IntoElement {
    let border_rgba = rgba((0x385282_u32 << 8) | alpha);
    let fill_rgba = rgba((0x141B29_u32 << 8) | alpha);
    let line_rgba = rgba((0x6CA6FF_u32 << 8) | (alpha / 2).max(24));

    let widths = if left_page {
        [62.0_f32, 74.0, 68.0, 52.0]
    } else {
        [70.0_f32, 58.0, 74.0, 46.0]
    };

    div()
        .w(px(96.0))
        .h(px(72.0))
        .p_2p5()
        .flex()
        .flex_col()
        .justify_between()
        .rounded_md()
        .border_1()
        .border_color(border_rgba)
        .bg(fill_rgba)
        .children(widths.into_iter().map(|w| {
            div()
                .w(px(w))
                .h(px(4.0))
                .rounded_full()
                .bg(line_rgba)
        }))
}
