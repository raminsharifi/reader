use std::fmt;

use gpui::{
    Background, ColorSpace, LinearColorStop, Rgba, linear_color_stop, linear_gradient, rgb, rgba,
};
use serde::de::{self, Visitor};
use serde::{Deserialize, Deserializer, Serialize, Serializer};

pub const MIN_FONT_SIZE_PT: u8 = 11;
pub const MAX_FONT_SIZE_PT: u8 = 32;
pub const DEFAULT_FONT_SIZE_PT: u8 = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum ReaderTheme {
    Dark,
    Abyss,
    Solaris,
    Sakura,
    Matcha,
    Nordic,
    Sepia,
    #[default]
    Light,
}

impl Serialize for ReaderTheme {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(self.as_id())
    }
}

impl<'de> Deserialize<'de> for ReaderTheme {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct ThemeVisitor;

        impl<'de> Visitor<'de> for ThemeVisitor {
            type Value = ReaderTheme;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("a Phonon ReaderTheme palette identifier string")
            }

            fn visit_str<E>(self, value: &str) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                Ok(ReaderTheme::from_id(value))
            }

            fn visit_string<E>(self, value: String) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                Ok(ReaderTheme::from_id(&value))
            }

            fn visit_none<E>(self) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                Ok(ReaderTheme::default())
            }

            fn visit_unit<E>(self) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                Ok(ReaderTheme::default())
            }
        }

        deserializer.deserialize_any(ThemeVisitor)
    }
}

impl ReaderTheme {
    pub const ALL: [Self; 8] = [
        Self::Dark,
        Self::Abyss,
        Self::Solaris,
        Self::Sakura,
        Self::Matcha,
        Self::Nordic,
        Self::Sepia,
        Self::Light,
    ];

    /// Canonical persisted theme ID stored in `library.json` / `library.db` across platforms.
    pub fn as_id(self) -> &'static str {
        match self {
            Self::Dark => "dark",
            Self::Abyss => "abyss",
            Self::Solaris => "solaris",
            Self::Sakura => "sakura",
            Self::Matcha => "matcha",
            Self::Nordic => "nordic",
            Self::Sepia => "sepia",
            Self::Light => "light",
        }
    }

    /// Parses any persisted or legacy theme identifier, gracefully falling back to `Dark`.
    pub fn from_id(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "dark" | "obsidian" | "obsidian_emerald" | "obsidian-emerald" | "obsidian_dark" => {
                Self::Dark
            }
            "abyss" | "bioluminescent_abyss" | "bioluminescent-abyss" => Self::Abyss,
            "solaris" | "solaris_sunset" | "solaris-sunset" => Self::Solaris,
            "sakura" | "cyber_sakura" | "cyber-sakura" | "cyber_sakura_dusk" => Self::Sakura,
            "matcha" | "kyoto_moss" | "kyoto-moss" | "kyoto_moss_gold" => Self::Matcha,
            "nordic" | "nordic_glacier" | "nordic-glacier" => Self::Nordic,
            "sepia" | "warm_sepia" | "illuminated_vellum" | "illuminated-vellum" => Self::Sepia,
            "light" | "editorial_light" | "atelier_porcelain" | "atelier-porcelain" => Self::Light,
            _ => Self::Dark,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Dark => "Obsidian",
            Self::Abyss => "Abyss",
            Self::Solaris => "Solaris",
            Self::Sakura => "Sakura",
            Self::Matcha => "Matcha",
            Self::Nordic => "Nordic",
            Self::Sepia => "Vellum",
            Self::Light => "Editorial",
        }
    }

    pub fn full_name(self) -> &'static str {
        match self {
            Self::Dark => "Obsidian Emerald",
            Self::Abyss => "Bioluminescent Abyss",
            Self::Solaris => "Solaris Sunset",
            Self::Sakura => "Cyber-Sakura Dusk",
            Self::Matcha => "Kyoto Moss & Gold",
            Self::Nordic => "Nordic Glacier",
            Self::Sepia => "Illuminated Vellum",
            Self::Light => "Warm Editorial",
        }
    }

    pub fn subtitle(self) -> &'static str {
        match self {
            Self::Dark => "Volcanic ink, mint-jade & lagoon aurora",
            Self::Abyss => "Mariana midnight, electric cyan & orchid",
            Self::Solaris => "Velvet plum dusk, tangerine & saffron gold",
            Self::Sakura => "Tokyo twilight, sakura neon & sky-cyan",
            Self::Matcha => "Deep cedar-moss, ceremonial jade & kintsugi",
            Self::Nordic => "Arctic mist daylight, cerulean & borealis",
            Self::Sepia => "Gilded parchment, amber-sienna & gold-leaf",
            Self::Light => "Ivory paper, terracotta & mocha",
        }
    }

    pub fn is_daylight(self) -> bool {
        matches!(self, Self::Nordic | Self::Sepia | Self::Light)
    }

    pub fn cycle_next(self) -> Self {
        let idx = Self::ALL
            .iter()
            .position(|&item| item == self)
            .unwrap_or(0);
        Self::ALL[(idx + 1) % Self::ALL.len()]
    }

    pub fn palette(self) -> ThemePalette {
        match self {
            // 1. Obsidian Emerald ("dark")
            Self::Dark => ThemePalette {
                theme: Self::Dark,
                canvas_hex: 0x0B1214,
                sidebar_hex: 0x0F191C,
                card_hex: 0x132024,
                card_elevated_hex: 0x192A2F,
                border_hex: 0x243C43,
                text_primary_hex: 0xF4FAFA,
                text_muted_hex: 0x95B4B6,
                accent_hex: 0x6EE7B7,
                accent_hover_hex: 0xA7F3D0,
                accent_fg_hex: 0x051411,
                accent_secondary_hex: 0x2DD4BF,
                aurora_a_hex: 0x134E4A,
                aurora_b_hex: 0x2DD4BF,
                aurora_c_hex: 0x6EE7B7,
                foil_gold_hex: 0xF4C95D,
                glass_highlight_rgba: 0x6EE7B724,
                gradient_angle: 135.0,
                active_sentence_bg_hex: 0x13332E,
                active_sentence_bar_hex: 0x6EE7B7,
                quote_bg_hex: 0x101D20,
                ocr_badge_bg_hex: 0x12382F,
                ocr_badge_fg_hex: 0x86EFAC,
                warn_badge_bg_hex: 0x3A2710,
                warn_badge_fg_hex: 0xFDE68A,
                danger_badge_bg_hex: 0x3B1620,
                danger_badge_fg_hex: 0xFDA4AF,
                modal_backdrop_rgba: 0x04080ACC,
            },
            // 2. Bioluminescent Abyss ("abyss")
            Self::Abyss => ThemePalette {
                theme: Self::Abyss,
                canvas_hex: 0x060A17,
                sidebar_hex: 0x0A1024,
                card_hex: 0x0E1730,
                card_elevated_hex: 0x142142,
                border_hex: 0x1F3260,
                text_primary_hex: 0xEFF6FF,
                text_muted_hex: 0x94A9D4,
                accent_hex: 0x00E5FF,
                accent_hover_hex: 0x67E8F9,
                accent_fg_hex: 0x030B18,
                accent_secondary_hex: 0xA855F7,
                aurora_a_hex: 0x00E5FF,
                aurora_b_hex: 0xA855F7,
                aurora_c_hex: 0x3B82F6,
                foil_gold_hex: 0x7DD3FC,
                glass_highlight_rgba: 0x00E5FF26,
                gradient_angle: 142.0,
                active_sentence_bg_hex: 0x102A4C,
                active_sentence_bar_hex: 0x00E5FF,
                quote_bg_hex: 0x0B1329,
                ocr_badge_bg_hex: 0x0F3338,
                ocr_badge_fg_hex: 0x67E8F9,
                warn_badge_bg_hex: 0x382610,
                warn_badge_fg_hex: 0xFDE047,
                danger_badge_bg_hex: 0x3A1526,
                danger_badge_fg_hex: 0xFDA4AF,
                modal_backdrop_rgba: 0x03050ECC,
            },
            // 3. Solaris Sunset ("solaris")
            Self::Solaris => ThemePalette {
                theme: Self::Solaris,
                canvas_hex: 0x190C14,
                sidebar_hex: 0x22101B,
                card_hex: 0x2A1422,
                card_elevated_hex: 0x361A2B,
                border_hex: 0x4E263D,
                text_primary_hex: 0xFFF6F0,
                text_muted_hex: 0xD1A7B6,
                accent_hex: 0xFF6B4A,
                accent_hover_hex: 0xFF8B70,
                accent_fg_hex: 0x140508,
                accent_secondary_hex: 0xF472B6,
                aurora_a_hex: 0xFF6B4A,
                aurora_b_hex: 0xF472B6,
                aurora_c_hex: 0xFBBF24,
                foil_gold_hex: 0xFBBF24,
                glass_highlight_rgba: 0xFF6B4A26,
                gradient_angle: 128.0,
                active_sentence_bg_hex: 0x421B28,
                active_sentence_bar_hex: 0xFF6B4A,
                quote_bg_hex: 0x24111D,
                ocr_badge_bg_hex: 0x19382D,
                ocr_badge_fg_hex: 0x86EFAC,
                warn_badge_bg_hex: 0x422810,
                warn_badge_fg_hex: 0xFDE68A,
                danger_badge_bg_hex: 0x451722,
                danger_badge_fg_hex: 0xFECDD3,
                modal_backdrop_rgba: 0x0D050ACC,
            },
            // 4. Cyber-Sakura Dusk ("sakura")
            Self::Sakura => ThemePalette {
                theme: Self::Sakura,
                canvas_hex: 0x110E22,
                sidebar_hex: 0x17132E,
                card_hex: 0x1D183A,
                card_elevated_hex: 0x26204A,
                border_hex: 0x3A306E,
                text_primary_hex: 0xFDF4FF,
                text_muted_hex: 0xB7AAD9,
                accent_hex: 0xFF4D8D,
                accent_hover_hex: 0xFF7AA9,
                accent_fg_hex: 0x12030D,
                accent_secondary_hex: 0x38BDF8,
                aurora_a_hex: 0xFF4D8D,
                aurora_b_hex: 0x38BDF8,
                aurora_c_hex: 0xC084FC,
                foil_gold_hex: 0xF5C26B,
                glass_highlight_rgba: 0xFF4D8D24,
                gradient_angle: 138.0,
                active_sentence_bg_hex: 0x321A46,
                active_sentence_bar_hex: 0xFF4D8D,
                quote_bg_hex: 0x191433,
                ocr_badge_bg_hex: 0x153638,
                ocr_badge_fg_hex: 0x7DD3FC,
                warn_badge_bg_hex: 0x3B2814,
                warn_badge_fg_hex: 0xFDE68A,
                danger_badge_bg_hex: 0x42162B,
                danger_badge_fg_hex: 0xFBCFE8,
                modal_backdrop_rgba: 0x080614CC,
            },
            // 5. Kyoto Moss & Gold ("matcha")
            Self::Matcha => ThemePalette {
                theme: Self::Matcha,
                canvas_hex: 0x0C1712,
                sidebar_hex: 0x112019,
                card_hex: 0x162920,
                card_elevated_hex: 0x1D352A,
                border_hex: 0x2C4F3E,
                text_primary_hex: 0xF4FAF5,
                text_muted_hex: 0x9DBCA9,
                accent_hex: 0x52D68A,
                accent_hover_hex: 0x7CE5A8,
                accent_fg_hex: 0x06150D,
                accent_secondary_hex: 0xF4C95D,
                aurora_a_hex: 0x52D68A,
                aurora_b_hex: 0xF4C95D,
                aurora_c_hex: 0x1E6B4B,
                foil_gold_hex: 0xF4C95D,
                glass_highlight_rgba: 0xF4C95D24,
                gradient_angle: 132.0,
                active_sentence_bg_hex: 0x1C3B2B,
                active_sentence_bar_hex: 0xF4C95D,
                quote_bg_hex: 0x12231B,
                ocr_badge_bg_hex: 0x173B2B,
                ocr_badge_fg_hex: 0x86EFAC,
                warn_badge_bg_hex: 0x382B11,
                warn_badge_fg_hex: 0xFDE68A,
                danger_badge_bg_hex: 0x3D1820,
                danger_badge_fg_hex: 0xFDA4AF,
                modal_backdrop_rgba: 0x050B08CC,
            },
            // 6. Nordic Glacier ("nordic" — Creative Daylight)
            Self::Nordic => ThemePalette {
                theme: Self::Nordic,
                canvas_hex: 0xECF3F9,
                sidebar_hex: 0xE1ECF5,
                card_hex: 0xF8FBFE,
                card_elevated_hex: 0xE7F0F8,
                border_hex: 0xC4D7E7,
                text_primary_hex: 0x0F1D2D,
                text_muted_hex: 0x3F566C,
                accent_hex: 0x036298,
                accent_hover_hex: 0x024E7B,
                accent_fg_hex: 0xFFFFFF,
                accent_secondary_hex: 0x0D9488,
                aurora_a_hex: 0x036298,
                aurora_b_hex: 0x0D9488,
                aurora_c_hex: 0x38BDF8,
                foil_gold_hex: 0x8A4B08,
                glass_highlight_rgba: 0xFFFFFF99,
                gradient_angle: 135.0,
                active_sentence_bg_hex: 0xDCECFB,
                active_sentence_bar_hex: 0x036298,
                quote_bg_hex: 0xE3EEF7,
                ocr_badge_bg_hex: 0xCCFBF1,
                ocr_badge_fg_hex: 0x115E59,
                warn_badge_bg_hex: 0xFEF3C7,
                warn_badge_fg_hex: 0x92400E,
                danger_badge_bg_hex: 0xFEE2E2,
                danger_badge_fg_hex: 0x991B1B,
                modal_backdrop_rgba: 0x0C19288C,
            },
            // 7. Illuminated Vellum ("sepia" — Warm Daylight)
            Self::Sepia => ThemePalette {
                theme: Self::Sepia,
                canvas_hex: 0xF4EAD5,
                sidebar_hex: 0xEAE0C8,
                card_hex: 0xFBF5E8,
                card_elevated_hex: 0xEFE4CC,
                border_hex: 0xD5C5A5,
                text_primary_hex: 0x241A10,
                text_muted_hex: 0x614D39,
                accent_hex: 0x8C3B07,
                accent_hover_hex: 0x702E05,
                accent_fg_hex: 0xFFF9EE,
                accent_secondary_hex: 0xD97706,
                aurora_a_hex: 0xD97706,
                aurora_b_hex: 0x8C3B07,
                aurora_c_hex: 0xF59E0B,
                foil_gold_hex: 0x7A4B06,
                glass_highlight_rgba: 0xFFFBEB99,
                gradient_angle: 130.0,
                active_sentence_bg_hex: 0xEFE0BE,
                active_sentence_bar_hex: 0x8C3B07,
                quote_bg_hex: 0xEDE2C8,
                ocr_badge_bg_hex: 0xDCEAD7,
                ocr_badge_fg_hex: 0x1E5631,
                warn_badge_bg_hex: 0xF7E1AE,
                warn_badge_fg_hex: 0x78350F,
                danger_badge_bg_hex: 0xF6D3CC,
                danger_badge_fg_hex: 0x881B14,
                modal_backdrop_rgba: 0x1C140D8C,
            },
            // 8. Warm Editorial ("light")
            Self::Light => ThemePalette {
                theme: Self::Light,
                canvas_hex: 0xFAF6F0,
                sidebar_hex: 0xE8D8C8,
                card_hex: 0xE8D8C8,
                card_elevated_hex: 0xF3E9DE,
                border_hex: 0xC4AC9C,
                text_primary_hex: 0x282321,
                text_muted_hex: 0x58453D,
                accent_hex: 0x785040,
                accent_hover_hex: 0x694234,
                accent_fg_hex: 0xFAF6F0,
                accent_secondary_hex: 0x694234,
                aurora_a_hex: 0xC17C60,
                aurora_b_hex: 0xD9AA85,
                aurora_c_hex: 0x805747,
                foil_gold_hex: 0x734029,
                glass_highlight_rgba: 0xFFFCF7B0,
                gradient_angle: 136.0,
                active_sentence_bg_hex: 0xF2DFD4,
                active_sentence_bar_hex: 0xC17C60,
                quote_bg_hex: 0xF3E9DE,
                ocr_badge_bg_hex: 0xDCFCE7,
                ocr_badge_fg_hex: 0x166534,
                warn_badge_bg_hex: 0xFEF3C7,
                warn_badge_fg_hex: 0x92400E,
                danger_badge_bg_hex: 0xFEE2E2,
                danger_badge_fg_hex: 0x991B1B,
                modal_backdrop_rgba: 0x28232188,
            },
        }
    }

    pub fn tokens(self) -> ThemeTokens {
        self.palette()
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ThemePalette {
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
    pub accent_secondary_hex: u32,
    pub aurora_a_hex: u32,
    pub aurora_b_hex: u32,
    pub aurora_c_hex: u32,
    pub foil_gold_hex: u32,
    pub glass_highlight_rgba: u32,
    pub gradient_angle: f32,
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

pub type ThemeTokens = ThemePalette;

impl ThemePalette {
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

    pub fn primary(&self) -> Rgba {
        if self.theme == ReaderTheme::Light {
            rgb(0x805747)
        } else {
            self.accent()
        }
    }

    pub fn progress_accent(&self) -> Rgba {
        if self.theme == ReaderTheme::Light {
            rgb(0xC17C60)
        } else {
            self.accent()
        }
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

    pub fn accent_secondary(&self) -> Rgba {
        rgb(self.accent_secondary_hex)
    }

    pub fn aurora_a(&self) -> Rgba {
        rgb(self.aurora_a_hex)
    }

    pub fn aurora_b(&self) -> Rgba {
        rgb(self.aurora_b_hex)
    }

    pub fn aurora_c(&self) -> Rgba {
        rgb(self.aurora_c_hex)
    }

    pub fn foil_gold(&self) -> Rgba {
        rgb(self.foil_gold_hex)
    }

    pub fn glass_highlight(&self) -> Rgba {
        rgba(self.glass_highlight_rgba)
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

    pub fn accent_gradient(&self) -> Background {
        oklab_linear_gradient(
            self.gradient_angle,
            oklab_color_stop(self.accent(), 1.0, 0.0),
            oklab_color_stop(self.accent_secondary(), 1.0, 1.0),
        )
    }

    pub fn aurora_ribbon_stops(&self, alpha_a: f32, alpha_b: f32) -> [LinearColorStop; 2] {
        [
            oklab_color_stop(self.aurora_a(), alpha_a, 0.05),
            oklab_color_stop(self.aurora_b(), alpha_b, 0.95),
        ]
    }

    pub fn aurora_ribbon_gradient(&self, alpha_a: f32, alpha_b: f32) -> Background {
        let [stop_a, stop_b] = self.aurora_ribbon_stops(alpha_a, alpha_b);
        oklab_linear_gradient(self.gradient_angle, stop_a, stop_b)
    }

    pub fn foil_gradient(&self) -> Background {
        oklab_linear_gradient(
            125.0,
            oklab_color_stop(self.foil_gold(), 1.0, 0.0),
            oklab_color_stop(self.accent(), 1.0, 1.0),
        )
    }
}

/// Replaces any non-finite (`NaN`, `+Inf`, `-Inf`) float with `default` before clamping or trigonometry.
#[inline]
pub fn sanitize_f32(v: f32, default: f32) -> f32 {
    if v.is_finite() {
        v
    } else if default.is_finite() {
        default
    } else {
        0.0
    }
}

/// Sanitizes an opacity/alpha scalar into a guaranteed finite `0.0..=1.0` value.
#[inline]
pub fn sanitize_alpha(alpha: f32, default: f32) -> f32 {
    sanitize_f32(alpha, default).clamp(0.0, 1.0)
}

/// Sanitizes an [`Rgba`] color so every channel (`r`, `g`, `b`, `a`) is guaranteed finite in `0.0..=1.0`.
#[inline]
pub fn sanitize_rgba(color: Rgba) -> Rgba {
    Rgba {
        r: sanitize_f32(color.r, 0.0).clamp(0.0, 1.0),
        g: sanitize_f32(color.g, 0.0).clamp(0.0, 1.0),
        b: sanitize_f32(color.b, 0.0).clamp(0.0, 1.0),
        a: sanitize_alpha(color.a, 1.0),
    }
}

/// Builds a finite-sanitized [`LinearColorStop`] suitable for Oklab gradient interpolation.
#[inline]
pub fn oklab_color_stop(color: Rgba, alpha: f32, percentage: f32) -> LinearColorStop {
    let safe_color = sanitize_rgba(color);
    let safe_alpha = sanitize_alpha(alpha, 0.0);
    let safe_pct = sanitize_f32(percentage, 0.0).clamp(0.0, 1.0);
    linear_color_stop(safe_color.alpha(safe_alpha), safe_pct)
}

/// Builds a finite-sanitized [`ColorSpace::Oklab`] linear gradient background.
#[inline]
pub fn oklab_linear_gradient(
    angle_deg: f32,
    from: LinearColorStop,
    to: LinearColorStop,
) -> Background {
    let safe_angle = sanitize_f32(angle_deg, 135.0).rem_euclid(360.0);
    linear_gradient(safe_angle, from, to).color_space(ColorSpace::Oklab)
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
