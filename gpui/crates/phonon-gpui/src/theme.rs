use gpui::{Rgba, rgb, rgba};
use serde::{Deserialize, Serialize};

pub const MIN_FONT_SIZE_PT: u8 = 11;
pub const MAX_FONT_SIZE_PT: u8 = 32;
pub const DEFAULT_FONT_SIZE_PT: u8 = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum ReaderTheme {
    #[default]
    Dark,
    Light,
    Sepia,
}

impl ReaderTheme {
    pub const ALL: [Self; 3] = [Self::Dark, Self::Light, Self::Sepia];

    pub fn label(self) -> &'static str {
        match self {
            Self::Dark => "Dark",
            Self::Light => "Light",
            Self::Sepia => "Sepia",
        }
    }

    pub fn full_name(self) -> &'static str {
        match self {
            Self::Dark => "Obsidian Dark",
            Self::Light => "Editorial Light",
            Self::Sepia => "Warm Sepia",
        }
    }

    pub fn cycle_next(self) -> Self {
        match self {
            Self::Dark => Self::Light,
            Self::Light => Self::Sepia,
            Self::Sepia => Self::Dark,
        }
    }

    pub fn tokens(self) -> ThemeTokens {
        match self {
            Self::Dark => ThemeTokens {
                theme: Self::Dark,
                canvas_hex: 0x0D0F14,
                sidebar_hex: 0x131720,
                card_hex: 0x181D29,
                card_elevated_hex: 0x1E2535,
                border_hex: 0x252C3D,
                text_primary_hex: 0xECEFF6,
                text_muted_hex: 0x949EB5,
                accent_hex: 0x6CA6FF,
                accent_hover_hex: 0x8BBAFF,
                accent_fg_hex: 0x09101D,
                active_sentence_bg_hex: 0x1F3052,
                active_sentence_bar_hex: 0x6CA6FF,
                quote_bg_hex: 0x141A26,
                ocr_badge_bg_hex: 0x18342E,
                ocr_badge_fg_hex: 0x7EE7C8,
                warn_badge_bg_hex: 0x3A2811,
                warn_badge_fg_hex: 0xFBD38D,
                danger_badge_bg_hex: 0x3B1820,
                danger_badge_fg_hex: 0xFCA5A5,
                modal_backdrop_rgba: 0x05070BCC,
            },
            Self::Light => ThemeTokens {
                theme: Self::Light,
                canvas_hex: 0xF7F8FA,
                sidebar_hex: 0xEEF1F6,
                card_hex: 0xFFFFFF,
                card_elevated_hex: 0xF3F5FA,
                border_hex: 0xDCE1EB,
                text_primary_hex: 0x161922,
                text_muted_hex: 0x5D6679,
                accent_hex: 0x2563EB,
                accent_hover_hex: 0x1D4ED8,
                accent_fg_hex: 0xFFFFFF,
                active_sentence_bg_hex: 0xDBEAFE,
                active_sentence_bar_hex: 0x2563EB,
                quote_bg_hex: 0xEFF3F9,
                ocr_badge_bg_hex: 0xDCFCE7,
                ocr_badge_fg_hex: 0x166534,
                warn_badge_bg_hex: 0xFEF3C7,
                warn_badge_fg_hex: 0x92400E,
                danger_badge_bg_hex: 0xFEE2E2,
                danger_badge_fg_hex: 0x991B1B,
                modal_backdrop_rgba: 0x0F172A88,
            },
            Self::Sepia => ThemeTokens {
                theme: Self::Sepia,
                canvas_hex: 0xF4ECD8,
                sidebar_hex: 0xEBE1C9,
                card_hex: 0xFAF4E4,
                card_elevated_hex: 0xEFE5CC,
                border_hex: 0xD8CCB2,
                text_primary_hex: 0x2B2118,
                text_muted_hex: 0x6E5D4B,
                accent_hex: 0x9A4E12,
                accent_hover_hex: 0x7E3E0C,
                accent_fg_hex: 0xFAF4E4,
                active_sentence_bg_hex: 0xEAD9B5,
                active_sentence_bar_hex: 0x9A4E12,
                quote_bg_hex: 0xEFE6CF,
                ocr_badge_bg_hex: 0xDCEAD9,
                ocr_badge_fg_hex: 0x1E5631,
                warn_badge_bg_hex: 0xF6E2B3,
                warn_badge_fg_hex: 0x7C3F00,
                danger_badge_bg_hex: 0xF5D5CE,
                danger_badge_fg_hex: 0x8B261D,
                modal_backdrop_rgba: 0x1D160F8C,
            },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ThemeTokens {
    pub theme: ReaderTheme,
    pub canvas_hex: u32,
    pub sidebar_hex: u32,
    pub card_hex: u32,
    pub card_elevated_hex: u32,
    pub border_hex: u32,
    pub text_primary_hex: u32,
    pub text_muted_hex: u32,
    pub accent_hex: u32,
    pub accent_hover_hex: u32,
    pub accent_fg_hex: u32,
    pub active_sentence_bg_hex: u32,
    pub active_sentence_bar_hex: u32,
    pub quote_bg_hex: u32,
    pub ocr_badge_bg_hex: u32,
    pub ocr_badge_fg_hex: u32,
    pub warn_badge_bg_hex: u32,
    pub warn_badge_fg_hex: u32,
    pub danger_badge_bg_hex: u32,
    pub danger_badge_fg_hex: u32,
    pub modal_backdrop_rgba: u32,
}

impl ThemeTokens {
    pub fn canvas(&self) -> Rgba {
        rgb(self.canvas_hex)
    }

    pub fn sidebar(&self) -> Rgba {
        rgb(self.sidebar_hex)
    }

    pub fn card(&self) -> Rgba {
        rgb(self.card_hex)
    }

    pub fn card_elevated(&self) -> Rgba {
        rgb(self.card_elevated_hex)
    }

    pub fn border(&self) -> Rgba {
        rgb(self.border_hex)
    }

    pub fn text_primary(&self) -> Rgba {
        rgb(self.text_primary_hex)
    }

    pub fn text_muted(&self) -> Rgba {
        rgb(self.text_muted_hex)
    }

    pub fn accent(&self) -> Rgba {
        rgb(self.accent_hex)
    }

    pub fn accent_hover(&self) -> Rgba {
        rgb(self.accent_hover_hex)
    }

    pub fn accent_fg(&self) -> Rgba {
        rgb(self.accent_fg_hex)
    }

    pub fn active_sentence_bg(&self) -> Rgba {
        rgb(self.active_sentence_bg_hex)
    }

    pub fn active_sentence_bar(&self) -> Rgba {
        rgb(self.active_sentence_bar_hex)
    }

    pub fn quote_bg(&self) -> Rgba {
        rgb(self.quote_bg_hex)
    }

    pub fn ocr_badge_bg(&self) -> Rgba {
        rgb(self.ocr_badge_bg_hex)
    }

    pub fn ocr_badge_fg(&self) -> Rgba {
        rgb(self.ocr_badge_fg_hex)
    }

    pub fn warn_badge_bg(&self) -> Rgba {
        rgb(self.warn_badge_bg_hex)
    }

    pub fn warn_badge_fg(&self) -> Rgba {
        rgb(self.warn_badge_fg_hex)
    }

    pub fn danger_badge_bg(&self) -> Rgba {
        rgb(self.danger_badge_bg_hex)
    }

    pub fn danger_badge_fg(&self) -> Rgba {
        rgb(self.danger_badge_fg_hex)
    }

    pub fn modal_backdrop(&self) -> Rgba {
        rgba(self.modal_backdrop_rgba)
    }
}

pub fn clamp_font_size(size_pt: i32) -> u8 {
    size_pt.clamp(i32::from(MIN_FONT_SIZE_PT), i32::from(MAX_FONT_SIZE_PT)) as u8
}

pub fn step_font_size(current_pt: u8, delta: i32) -> u8 {
    clamp_font_size(i32::from(current_pt) + delta)
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ReaderTypography {
    pub base_pt: u8,
}

impl Default for ReaderTypography {
    fn default() -> Self {
        Self::new(i32::from(DEFAULT_FONT_SIZE_PT))
    }
}

impl ReaderTypography {
    pub fn new(size_pt: i32) -> Self {
        Self {
            base_pt: clamp_font_size(size_pt),
        }
    }

    pub fn body_px(self) -> f32 {
        f32::from(self.base_pt)
    }

    pub fn body_line_height_px(self) -> f32 {
        (self.body_px() * 1.62).round()
    }

    pub fn heading_px(self, level: u8) -> f32 {
        let scale = match level {
            1 => 1.75,
            2 => 1.48,
            3 => 1.28,
            4 => 1.15,
            5 => 1.06,
            _ => 1.0,
        };
        (self.body_px() * scale).round()
    }

    pub fn heading_line_height_px(self, level: u8) -> f32 {
        (self.heading_px(level) * 1.32).round()
    }

    pub fn quote_px(self) -> f32 {
        self.body_px()
    }

    pub fn caption_px(self) -> f32 {
        (self.body_px() * 0.88).max(11.0).round()
    }
}

pub fn relative_luminance(rgb_hex: u32) -> f64 {
    fn channel_linear(c: u8) -> f64 {
        let srgb = f64::from(c) / 255.0;
        if srgb <= 0.03928 {
            srgb / 12.92
        } else {
            ((srgb + 0.055) / 1.055).powf(2.4)
        }
    }

    let r = ((rgb_hex >> 16) & 0xFF) as u8;
    let g = ((rgb_hex >> 8) & 0xFF) as u8;
    let b = (rgb_hex & 0xFF) as u8;

    0.2126 * channel_linear(r) + 0.7152 * channel_linear(g) + 0.0722 * channel_linear(b)
}

pub fn contrast_ratio(fg_hex: u32, bg_hex: u32) -> f64 {
    let l1 = relative_luminance(fg_hex);
    let l2 = relative_luminance(bg_hex);
    let (lighter, darker) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
    (lighter + 0.05) / (darker + 0.05)
}
