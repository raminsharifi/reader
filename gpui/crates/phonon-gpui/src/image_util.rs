use std::f32::consts::{PI, TAU};
use std::io::Cursor;
use std::sync::Arc;

use anyhow::{Context, Result};
use gpui::RenderImage;
use image::{Frame, ImageFormat, Rgba, RgbaImage};
use smallvec::smallvec;

/// Five signature collector's hardcover illustration motifs seeded deterministically from `title + author`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CoverArtMotif {
    CelestialAstrolabe,
    BauhausChromaticArches,
    BotanicalWaveContours,
    PrismaticCrystalLattice,
    HorizonSoundscape,
}

impl CoverArtMotif {
    pub const ALL: [Self; 5] = [
        Self::CelestialAstrolabe,
        Self::BauhausChromaticArches,
        Self::BotanicalWaveContours,
        Self::PrismaticCrystalLattice,
        Self::HorizonSoundscape,
    ];

    pub fn from_seed(seed: u64) -> Self {
        Self::ALL[(seed % 5) as usize]
    }

    pub fn index(self) -> usize {
        match self {
            Self::CelestialAstrolabe => 0,
            Self::BauhausChromaticArches => 1,
            Self::BotanicalWaveContours => 2,
            Self::PrismaticCrystalLattice => 3,
            Self::HorizonSoundscape => 4,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::CelestialAstrolabe => "Celestial Astrolabe",
            Self::BauhausChromaticArches => "Bauhaus Chromatic Arches",
            Self::BotanicalWaveContours => "Botanical Wave Contours",
            Self::PrismaticCrystalLattice => "Prismatic Crystal Lattice",
            Self::HorizonSoundscape => "Horizon Soundscape",
        }
    }
}

/// Deterministic art-direction parameters shared by both PNG rasterization and GPUI vector canvas covers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoverArtSpec {
    pub seed: u64,
    pub motif: CoverArtMotif,
    pub base_dark_hex: u32,
    pub base_mid_hex: u32,
    pub accent_a_hex: u32,
    pub accent_b_hex: u32,
    pub foil_hex: u32,
    pub monogram: [char; 2],
}

const COVER_JEWEL_PALETTES: [(u32, u32, u32, u32, u32); 8] = [
    // (base_dark, base_mid, accent_a, accent_b, foil)
    (0x0B1518, 0x133836, 0x6EE7B7, 0x2DD4BF, 0xF4C95D),
    (0x070C1E, 0x13224A, 0x00E5FF, 0xA855F7, 0x7DD3FC),
    (0x1C0D16, 0x3A1728, 0xFF6B4A, 0xF472B6, 0xFBBF24),
    (0x130E26, 0x281B4D, 0xFF4D8D, 0x38BDF8, 0xF5C26B),
    (0x0D1913, 0x1A3628, 0x52D68A, 0xF4C95D, 0xF6D365),
    (0x0E1E2F, 0x183A56, 0x38BDF8, 0x2DD4BF, 0xE2E8F0),
    (0x21160E, 0x3D2716, 0xF59E0B, 0xD97706, 0xFDE68A),
    (0x14182B, 0x232C54, 0x60A5FA, 0xC084FC, 0xFDE047),
];

/// Computes a deterministic 64-bit SplitMix/FNV-1a seed from `title` and `author`.
pub fn cover_seed_hash(title: &str, author: &str) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in title
        .trim()
        .bytes()
        .chain(b"::phonon::".iter().copied())
        .chain(author.trim().bytes())
    {
        hash ^= u64::from(byte.to_ascii_lowercase());
        hash = hash.wrapping_mul(0x100000001b3);
    }
    // SplitMix64 finalizer for uniform avalanche across low bits (`seed % 5`, `seed >> 8`, etc.)
    let mut z = hash.wrapping_add(0x9e3779b97f4a7c15);
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
    z ^ (z >> 31)
}

/// Extracts a 2-letter uppercase monogram from a document title, skipping leading articles when multi-word.
pub fn extract_cover_monogram(title: &str) -> [char; 2] {
    let words: Vec<&str> = title
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();

    let filtered: Vec<&str> = if words.len() > 1
        && matches!(
            words[0].to_ascii_lowercase().as_str(),
            "the" | "a" | "an"
        ) {
        words[1..].to_vec()
    } else {
        words
    };

    if filtered.len() >= 2 {
        let c0 = filtered[0]
            .chars()
            .next()
            .unwrap_or('P')
            .to_ascii_uppercase();
        let c1 = filtered[1]
            .chars()
            .next()
            .unwrap_or('R')
            .to_ascii_uppercase();
        [c0, c1]
    } else if let Some(only) = filtered.first() {
        let mut chars = only.chars().filter(|c| c.is_ascii_alphanumeric());
        let c0 = chars.next().unwrap_or('P').to_ascii_uppercase();
        let c1 = chars.next().unwrap_or('H').to_ascii_uppercase();
        [c0, c1]
    } else {
        ['P', 'H']
    }
}

impl CoverArtSpec {
    pub fn from_title_author(title: &str, author: &str) -> Self {
        let seed = cover_seed_hash(title, author);
        let motif = CoverArtMotif::from_seed(seed);
        let palette_idx = ((seed >> 5) as usize) % COVER_JEWEL_PALETTES.len();
        let (base_dark_hex, base_mid_hex, accent_a_hex, accent_b_hex, foil_hex) =
            COVER_JEWEL_PALETTES[palette_idx];
        Self {
            seed,
            motif,
            base_dark_hex,
            base_mid_hex,
            accent_a_hex,
            accent_b_hex,
            foil_hex,
            monogram: extract_cover_monogram(title),
        }
    }

    pub fn with_motif(title: &str, author: &str, motif: CoverArtMotif) -> Self {
        let mut spec = Self::from_title_author(title, author);
        spec.motif = motif;
        spec
    }

    pub fn from_rgb_pair(primary_rgb: u32, accent_rgb: u32) -> Self {
        let seed_str = format!("{primary_rgb:06x}-{accent_rgb:06x}");
        let seed = cover_seed_hash(&seed_str, "rgb-pair");
        let motif = CoverArtMotif::from_seed(seed);
        let base_mid_hex = mix_rgb_hex(primary_rgb, accent_rgb, 0.24);
        let accent_b_hex = mix_rgb_hex(accent_rgb, 0xF4C95D, 0.42);
        let foil_hex = mix_rgb_hex(accent_rgb, 0xFDE68A, 0.55);
        Self {
            seed,
            motif,
            base_dark_hex: primary_rgb,
            base_mid_hex,
            accent_a_hex: accent_rgb,
            accent_b_hex,
            foil_hex,
            monogram: ['P', 'H'],
        }
    }
}

/// Decodes PNG, JPEG, or WebP bytes into a GPU-ready `gpui::RenderImage`.
///
/// GPUI 0.3.0 stores `RenderImage` frames in BGRA channel order, so red and blue
/// channels are swapped once at decode time.
pub fn decode_render_image(bytes: &[u8]) -> Result<Arc<RenderImage>> {
    let dynamic = image::load_from_memory(bytes).context("failed to decode image bytes")?;
    let mut rgba = dynamic.into_rgba8();
    for pixel in rgba.chunks_exact_mut(4) {
        pixel.swap(0, 2);
    }
    Ok(Arc::new(RenderImage::new(smallvec![Frame::new(rgba)])))
}

/// Generates a collector's hardcover cover PNG seeded deterministically from `title + author`
/// across 5 procedural illustration motifs.
pub fn synthesize_seeded_cover_png(
    width: u32,
    height: u32,
    title: &str,
    author: &str,
) -> Vec<u8> {
    let spec = CoverArtSpec::from_title_author(title, author);
    synthesize_cover_png_with_spec(width, height, &spec)
}

/// Generates a stylized collector's hardcover PNG in memory from an explicit [`CoverArtSpec`].
pub fn synthesize_cover_png_with_spec(width: u32, height: u32, spec: &CoverArtSpec) -> Vec<u8> {
    let w = width.max(24);
    let h = height.max(32);
    let wf = w as f32;
    let hf = h as f32;

    let c_dark = hex_to_rgb_f32(spec.base_dark_hex);
    let c_mid = hex_to_rgb_f32(spec.base_mid_hex);
    let c_acc_a = hex_to_rgb_f32(spec.accent_a_hex);
    let c_acc_b = hex_to_rgb_f32(spec.accent_b_hex);
    let c_foil = hex_to_rgb_f32(spec.foil_hex);

    let spine_w = (wf * 0.105).round().max(4.0);
    let board_x0 = spine_w;
    let board_w = (wf - board_x0).max(12.0);
    let cx = board_x0 + board_w * 0.5;
    let cy = hf * 0.45;
    let min_dim = board_w.min(hf);

    let phase_shift = ((spec.seed >> 11) & 0xFF) as f32 / 255.0 * TAU;

    let mut img = RgbaImage::new(w, h);

    // 1. Multi-stop palette gradient + ambient radial halo + 3D French-joint spine shading
    for y in 0..h {
        let yf = y as f32 / hf;
        for x in 0..w {
            let xf = x as f32;
            let diag = ((xf / wf) * 0.55 + yf * 0.65).clamp(0.0, 1.0);
            let mut rgb = lerp_rgb(c_dark, c_mid, diag);

            // Soft radial ambient glow behind motif center
            let dx = (xf - cx) / (min_dim * 0.62);
            let dy = (y as f32 - cy) / (min_dim * 0.62);
            let radial = (1.0 - (dx * dx + dy * dy).sqrt()).clamp(0.0, 1.0);
            rgb = lerp_rgb(rgb, c_acc_a, radial * radial * 0.24);
            rgb = lerp_rgb(rgb, c_acc_b, ((1.0 - yf) * (xf / wf)).clamp(0.0, 1.0) * 0.16);

            // 3D French-joint spine shading on left edge
            if xf < spine_w {
                let sf = xf / spine_w;
                // Cloth curvature + deep French-joint groove near sf = 0.84 + specular ridge at sf = 0.94
                let cloth_shade = 0.68 + 0.22 * (sf * PI).sin();
                rgb = [rgb[0] * cloth_shade, rgb[1] * cloth_shade, rgb[2] * cloth_shade];

                let groove = (1.0 - ((sf - 0.84).abs() / 0.10)).clamp(0.0, 1.0);
                rgb = [
                    rgb[0] * (1.0 - groove * 0.55),
                    rgb[1] * (1.0 - groove * 0.55),
                    rgb[2] * (1.0 - groove * 0.55),
                ];

                let ridge = (1.0 - ((sf - 0.95).abs() / 0.06)).clamp(0.0, 1.0);
                rgb = lerp_rgb(rgb, c_foil, ridge * 0.42);

                // Horizontal gold spine bands near head and tail
                if (yf > 0.09 && yf < 0.105) || (yf > 0.895 && yf < 0.91) {
                    rgb = lerp_rgb(rgb, c_foil, 0.72);
                }
            }

            img.put_pixel(x, y, rgb_f32_to_rgba(rgb, 1.0));
        }
    }

    // 2. Render motif-specific procedural artwork on the front board
    match spec.motif {
        CoverArtMotif::CelestialAstrolabe => {
            let r_outer = min_dim * 0.34;
            let r_mid = min_dim * 0.24;
            let r_inner = min_dim * 0.12;
            draw_aa_ring(&mut img, cx, cy, r_outer, 1.5, c_foil, 0.82);
            draw_aa_ring(&mut img, cx, cy, r_mid, 1.2, c_acc_a, 0.78);
            draw_aa_ring(&mut img, cx, cy, r_inner, 1.2, c_acc_b, 0.85);
            draw_aa_disc(&mut img, cx, cy, min_dim * 0.045, c_foil, 0.95);

            // 24 degree ticks around outer astrolabe ring
            for tick in 0..24 {
                let ang = phase_shift + (tick as f32 / 24.0) * TAU;
                let inner_len = if tick % 6 == 0 {
                    r_outer - min_dim * 0.055
                } else {
                    r_outer - min_dim * 0.028
                };
                draw_aa_segment(
                    &mut img,
                    cx + ang.cos() * inner_len,
                    cy + ang.sin() * inner_len,
                    cx + ang.cos() * r_outer,
                    cy + ang.sin() * r_outer,
                    1.1,
                    c_foil,
                    0.78,
                );
            }
            // Crosshair meridian lines & orbiting bodies
            draw_aa_segment(
                &mut img,
                cx - r_outer * 1.12,
                cy,
                cx + r_outer * 1.12,
                cy,
                1.0,
                c_foil,
                0.45,
            );
            draw_aa_segment(
                &mut img,
                cx,
                cy - r_outer * 1.12,
                cx,
                cy + r_outer * 1.12,
                1.0,
                c_foil,
                0.45,
            );
            let orb_a = phase_shift + 0.85;
            draw_aa_disc(
                &mut img,
                cx + orb_a.cos() * r_mid,
                cy + orb_a.sin() * r_mid,
                min_dim * 0.032,
                c_acc_a,
                0.95,
            );
            let orb_b = phase_shift + 3.75;
            draw_aa_disc(
                &mut img,
                cx + orb_b.cos() * r_outer,
                cy + orb_b.sin() * r_outer,
                min_dim * 0.026,
                c_foil,
                0.95,
            );
        }

        CoverArtMotif::BauhausChromaticArches => {
            let arch_w = min_dim * 0.30;
            let arch_base_y = cy + min_dim * 0.24;
            // Stacked chromatic arches + plinth
            draw_aa_arch(&mut img, cx, arch_base_y, arch_w, c_acc_a, 0.82);
            draw_aa_arch(
                &mut img,
                cx,
                arch_base_y,
                arch_w * 0.68,
                c_acc_b,
                0.86,
            );
            draw_aa_arch(
                &mut img,
                cx,
                arch_base_y,
                arch_w * 0.36,
                c_dark,
                0.92,
            );
            // Offset Bauhaus solar disc & diagonal beam
            let sun_x = cx + min_dim * 0.14 * phase_shift.cos().signum();
            let sun_y = cy - min_dim * 0.19;
            draw_aa_disc(&mut img, sun_x, sun_y, min_dim * 0.095, c_foil, 0.92);
            draw_aa_segment(
                &mut img,
                cx - arch_w,
                arch_base_y + min_dim * 0.04,
                cx + arch_w,
                arch_base_y + min_dim * 0.04,
                2.4,
                c_foil,
                0.88,
            );
            draw_aa_segment(
                &mut img,
                cx - arch_w * 0.85,
                cy - min_dim * 0.26,
                cx + arch_w * 0.85,
                arch_base_y,
                1.4,
                c_foil,
                0.55,
            );
        }

        CoverArtMotif::BotanicalWaveContours => {
            // Layered topographic wave contours + central botanical stem & golden dew nodes
            let left_x = board_x0 + board_w * 0.14;
            let right_x = board_x0 + board_w * 0.86;
            for layer in 0..6 {
                let lf = layer as f32;
                let base_y = cy - min_dim * 0.24 + lf * (min_dim * 0.095);
                let color = if layer % 2 == 0 { c_acc_a } else { c_acc_b };
                let mut prev = (left_x, base_y);
                let steps = 24;
                for s in 1..=steps {
                    let t = s as f32 / steps as f32;
                    let px_x = left_x + (right_x - left_x) * t;
                    let wave = (t * TAU * 1.35 + phase_shift + lf * 0.7).sin() * (min_dim * 0.045)
                        + (t * PI).sin() * (min_dim * 0.025);
                    let py_y = base_y + wave;
                    draw_aa_segment(&mut img, prev.0, prev.1, px_x, py_y, 1.35, color, 0.78);
                    prev = (px_x, py_y);
                }
            }
            // Botanical spine & leaf nodes
            draw_aa_segment(
                &mut img,
                cx,
                cy - min_dim * 0.28,
                cx,
                cy + min_dim * 0.26,
                1.5,
                c_foil,
                0.88,
            );
            for k in 0..4 {
                let ky = cy - min_dim * 0.18 + k as f32 * (min_dim * 0.11);
                let dir = if k % 2 == 0 { 1.0 } else { -1.0 };
                draw_aa_segment(
                    &mut img,
                    cx,
                    ky,
                    cx + dir * min_dim * 0.14,
                    ky - min_dim * 0.05,
                    1.3,
                    c_foil,
                    0.82,
                );
                draw_aa_disc(
                    &mut img,
                    cx + dir * min_dim * 0.15,
                    ky - min_dim * 0.055,
                    min_dim * 0.024,
                    c_foil,
                    0.95,
                );
            }
        }

        CoverArtMotif::PrismaticCrystalLattice => {
            // Outer diamond prism + inner rotated lattice facets + core jewel
            let rx = min_dim * 0.28;
            let ry = min_dim * 0.36;
            let top = (cx, cy - ry);
            let right = (cx + rx, cy);
            let bottom = (cx, cy + ry);
            let left = (cx - rx, cy);

            draw_aa_segment(&mut img, top.0, top.1, right.0, right.1, 1.6, c_acc_a, 0.90);
            draw_aa_segment(&mut img, right.0, right.1, bottom.0, bottom.1, 1.6, c_acc_b, 0.90);
            draw_aa_segment(&mut img, bottom.0, bottom.1, left.0, left.1, 1.6, c_acc_a, 0.90);
            draw_aa_segment(&mut img, left.0, left.1, top.0, top.1, 1.6, c_acc_b, 0.90);

            // Internal facet ribs
            let irx = rx * 0.52;
            let iry = ry * 0.52;
            let itop = (cx, cy - iry);
            let iright = (cx + irx, cy);
            let ibottom = (cx, cy + iry);
            let ileft = (cx - irx, cy);
            for &(a, b) in &[
                (itop, iright),
                (iright, ibottom),
                (ibottom, ileft),
                (ileft, itop),
                (top, itop),
                (right, iright),
                (bottom, ibottom),
                (left, ileft),
                (top, iright),
                (top, ileft),
                (bottom, iright),
                (bottom, ileft),
            ] {
                draw_aa_segment(&mut img, a.0, a.1, b.0, b.1, 1.1, c_foil, 0.68);
            }
            draw_aa_disc(&mut img, cx, cy, min_dim * 0.048, c_foil, 0.95);
        }

        CoverArtMotif::HorizonSoundscape => {
            // Rising solar halo + horizon ridge waves + symmetric harmonic reflection bars
            let sun_y = cy - min_dim * 0.10;
            draw_aa_disc(&mut img, cx, sun_y, min_dim * 0.17, c_acc_b, 0.42);
            draw_aa_disc(&mut img, cx, sun_y, min_dim * 0.115, c_foil, 0.88);

            let left_x = board_x0 + board_w * 0.12;
            let right_x = board_x0 + board_w * 0.88;
            let horizon_y = cy + min_dim * 0.04;
            draw_aa_segment(
                &mut img,
                left_x,
                horizon_y,
                right_x,
                horizon_y,
                1.5,
                c_foil,
                0.85,
            );

            // Harmonic reflection bars below horizon
            let bars: [f32; 9] = [0.22, 0.42, 0.68, 0.52, 0.92, 0.58, 0.72, 0.38, 0.20];
            let span = right_x - left_x;
            for (i, amp) in bars.iter().enumerate() {
                let bx = left_x + span * ((i as f32 + 0.5) / bars.len() as f32);
                let bh = min_dim * 0.22 * amp;
                draw_aa_segment(
                    &mut img,
                    bx,
                    horizon_y + 3.0,
                    bx,
                    horizon_y + 3.0 + bh,
                    2.2,
                    c_acc_a,
                    0.85,
                );
            }
        }
    }

    // 3. Double metallic foil border + 4 ornamental corner flourishes
    let pad_outer = (min_dim * 0.065).round().max(4.0);
    let pad_inner = (pad_outer + 3.0).min(min_dim * 0.14);
    let fx0 = board_x0 + pad_outer;
    let fy0 = pad_outer;
    let fx1 = (wf - pad_outer).max(fx0 + 4.0);
    let fy1 = (hf - pad_outer).max(fy0 + 4.0);
    draw_aa_rect_outline(&mut img, fx0, fy0, fx1, fy1, 1.2, c_foil, 0.78);
    draw_aa_rect_outline(
        &mut img,
        board_x0 + pad_inner,
        pad_inner,
        (wf - pad_inner).max(board_x0 + pad_inner + 2.0),
        (hf - pad_inner).max(pad_inner + 2.0),
        0.8,
        c_foil,
        0.42,
    );

    // Corner diamond studs
    let stud_r = (min_dim * 0.022).max(1.6);
    let inset_s = pad_inner + stud_r * 1.4;
    for &(sx, sy) in &[
        (board_x0 + inset_s, inset_s),
        (wf - inset_s, inset_s),
        (board_x0 + inset_s, hf - inset_s),
        (wf - inset_s, hf - inset_s),
    ] {
        draw_aa_disc(&mut img, sx, sy, stud_r, c_foil, 0.88);
    }

    // 4. Framed title monogram cartouche near bottom third
    let badge_w = (board_w * 0.36).clamp(22.0, 74.0);
    let badge_h = (hf * 0.13).clamp(14.0, 34.0);
    let bx0 = cx - badge_w * 0.5;
    let by_min = pad_inner + 4.0;
    let by_max = (hf - pad_inner - badge_h - 2.0).max(by_min);
    let by0 = (hf * 0.78 - badge_h * 0.5).clamp(by_min, by_max);
    fill_blend_rect(
        &mut img,
        bx0 as u32,
        by0 as u32,
        badge_w as u32,
        badge_h as u32,
        c_dark,
        0.86,
    );
    draw_aa_rect_outline(
        &mut img,
        bx0,
        by0,
        bx0 + badge_w,
        by0 + badge_h,
        1.2,
        c_foil,
        0.92,
    );
    draw_monogram_pair(
        &mut img,
        cx,
        by0 + badge_h * 0.5,
        (badge_h * 0.52).clamp(7.0, 16.0),
        spec.monogram,
        c_foil,
    );

    encode_png(&img)
}

/// Generates a stylized collector's hardcover cover PNG in memory for demo or coverless documents.
pub fn synthesize_cover_png(width: u32, height: u32, primary_rgb: u32, accent_rgb: u32) -> Vec<u8> {
    let spec = CoverArtSpec::from_rgb_pair(primary_rgb, accent_rgb);
    synthesize_cover_png_with_spec(width, height, &spec)
}

/// Generates a crisp high-DPI visual PDF page PNG preview with header rule, text lines, and figure callout.
pub fn synthesize_pdf_page_png(
    width: u32,
    height: u32,
    page_number: usize,
    scanned: bool,
) -> Vec<u8> {
    let bg = if scanned {
        Rgba([244, 239, 226, 255])
    } else {
        Rgba([252, 253, 255, 255])
    };
    let ink = if scanned {
        Rgba([62, 54, 44, 225])
    } else {
        Rgba([28, 33, 45, 255])
    };
    let muted = Rgba([148, 158, 181, 255]);
    let accent = Rgba([37, 99, 235, 255]);

    let mut img = RgbaImage::from_pixel(width, height, bg);
    let margin_x = width / 9;
    let content_w = width.saturating_sub(margin_x * 2);

    // Top running header line
    let header_y = height / 12;
    for x in margin_x..(margin_x + content_w) {
        img.put_pixel(x, header_y, muted);
    }

    // Title block
    let title_y = header_y + 24;
    fill_rect(
        &mut img,
        margin_x,
        title_y,
        (content_w * 3) / 4,
        14,
        if page_number == 1 { accent } else { ink },
    );

    // Simulated figure / diagram box on scanned or technical pages
    let mut cursor_y = title_y + 34;
    if scanned || page_number.is_multiple_of(2) {
        let box_h = height / 4;
        draw_border(&mut img, margin_x, cursor_y, content_w, box_h, accent);
        let bars = [0.25_f32, 0.55, 0.80, 0.45, 0.90, 0.60, 0.35, 0.70, 0.30];
        let bw = (content_w / 22).max(4);
        let gap = (content_w / 30).max(3);
        let total = bars.len() as u32 * bw + (bars.len() as u32 - 1) * gap;
        let sx = margin_x + content_w.saturating_sub(total) / 2;
        let mid_y = cursor_y + box_h / 2;
        for (i, f) in bars.iter().enumerate() {
            let hh = ((box_h as f32 * 0.36) * f) as u32;
            fill_rect(
                &mut img,
                sx + i as u32 * (bw + gap),
                mid_y.saturating_sub(hh),
                bw,
                hh * 2,
                accent,
            );
        }
        cursor_y += box_h + 24;
    }

    // Simulated typeset paragraph lines
    let line_h = 8_u32;
    let line_gap = 12_u32;
    let bottom_limit = height.saturating_sub(height / 10);
    let mut row = 0_usize;
    while cursor_y + line_h < bottom_limit {
        let frac = match row % 5 {
            4 => 62,
            2 => 92,
            _ => 98,
        };
        let lw = (content_w * frac) / 100;
        fill_rect(&mut img, margin_x, cursor_y, lw, line_h, ink);
        cursor_y += line_h + line_gap;
        row += 1;
        if row.is_multiple_of(5) {
            cursor_y += 10;
        }
    }

    encode_png(&img)
}

fn mix_rgb_hex(a: u32, b: u32, t: f32) -> u32 {
    let ca = hex_to_rgb_f32(a);
    let cb = hex_to_rgb_f32(b);
    let m = lerp_rgb(ca, cb, t.clamp(0.0, 1.0));
    let r = (m[0].clamp(0.0, 1.0) * 255.0).round() as u32;
    let g = (m[1].clamp(0.0, 1.0) * 255.0).round() as u32;
    let bl = (m[2].clamp(0.0, 1.0) * 255.0).round() as u32;
    (r << 16) | (g << 8) | bl
}

fn hex_to_rgb_f32(hex: u32) -> [f32; 3] {
    [
        ((hex >> 16) & 0xFF) as f32 / 255.0,
        ((hex >> 8) & 0xFF) as f32 / 255.0,
        (hex & 0xFF) as f32 / 255.0,
    ]
}

fn lerp_rgb(a: [f32; 3], b: [f32; 3], t: f32) -> [f32; 3] {
    let t = t.clamp(0.0, 1.0);
    [
        a[0] + (b[0] - a[0]) * t,
        a[1] + (b[1] - a[1]) * t,
        a[2] + (b[2] - a[2]) * t,
    ]
}

fn rgb_f32_to_rgba(rgb: [f32; 3], alpha: f32) -> Rgba<u8> {
    Rgba([
        (rgb[0].clamp(0.0, 1.0) * 255.0).round() as u8,
        (rgb[1].clamp(0.0, 1.0) * 255.0).round() as u8,
        (rgb[2].clamp(0.0, 1.0) * 255.0).round() as u8,
        (alpha.clamp(0.0, 1.0) * 255.0).round() as u8,
    ])
}

fn blend_pixel(img: &mut RgbaImage, x: i32, y: i32, color: [f32; 3], alpha: f32) {
    if x < 0 || y < 0 || x >= img.width() as i32 || y >= img.height() as i32 || alpha <= 0.001 {
        return;
    }
    let a = alpha.clamp(0.0, 1.0);
    let px = img.get_pixel_mut(x as u32, y as u32);
    let bg = [
        f32::from(px[0]) / 255.0,
        f32::from(px[1]) / 255.0,
        f32::from(px[2]) / 255.0,
    ];
    let out = lerp_rgb(bg, color, a);
    *px = rgb_f32_to_rgba(out, 1.0);
}

fn draw_aa_disc(img: &mut RgbaImage, cx: f32, cy: f32, radius: f32, color: [f32; 3], alpha: f32) {
    let x0 = (cx - radius - 1.5).floor() as i32;
    let x1 = (cx + radius + 1.5).ceil() as i32;
    let y0 = (cy - radius - 1.5).floor() as i32;
    let y1 = (cy + radius + 1.5).ceil() as i32;
    for y in y0..=y1 {
        for x in x0..=x1 {
            let d = ((x as f32 + 0.5 - cx).hypot(y as f32 + 0.5 - cy)) - radius;
            let cov = (0.5 - d).clamp(0.0, 1.0);
            if cov > 0.0 {
                blend_pixel(img, x, y, color, alpha * cov);
            }
        }
    }
}

fn draw_aa_arch(img: &mut RgbaImage, cx: f32, base_y: f32, radius: f32, color: [f32; 3], alpha: f32) {
    let x0 = (cx - radius - 1.5).floor() as i32;
    let x1 = (cx + radius + 1.5).ceil() as i32;
    let y0 = (base_y - radius - 1.5).floor() as i32;
    let y1 = (base_y + 1.0).ceil() as i32;
    for y in y0..=y1 {
        let py = y as f32 + 0.5;
        if py > base_y + 0.5 {
            continue;
        }
        for x in x0..=x1 {
            let d = ((x as f32 + 0.5 - cx).hypot(py - base_y)) - radius;
            let cov = (0.5 - d).clamp(0.0, 1.0) * (base_y + 0.5 - py).clamp(0.0, 1.0);
            if cov > 0.0 {
                blend_pixel(img, x, y, color, alpha * cov);
            }
        }
    }
}

fn draw_aa_ring(
    img: &mut RgbaImage,
    cx: f32,
    cy: f32,
    radius: f32,
    thickness: f32,
    color: [f32; 3],
    alpha: f32,
) {
    let half_t = thickness * 0.5;
    let x0 = (cx - radius - half_t - 1.5).floor() as i32;
    let x1 = (cx + radius + half_t + 1.5).ceil() as i32;
    let y0 = (cy - radius - half_t - 1.5).floor() as i32;
    let y1 = (cy + radius + half_t + 1.5).ceil() as i32;
    for y in y0..=y1 {
        for x in x0..=x1 {
            let dist = ((x as f32 + 0.5 - cx).hypot(y as f32 + 0.5 - cy) - radius).abs() - half_t;
            let cov = (0.5 - dist).clamp(0.0, 1.0);
            if cov > 0.0 {
                blend_pixel(img, x, y, color, alpha * cov);
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_aa_segment(
    img: &mut RgbaImage,
    ax: f32,
    ay: f32,
    bx: f32,
    by: f32,
    thickness: f32,
    color: [f32; 3],
    alpha: f32,
) {
    let half_t = thickness * 0.5;
    let x0 = (ax.min(bx) - half_t - 1.5).floor() as i32;
    let x1 = (ax.max(bx) + half_t + 1.5).ceil() as i32;
    let y0 = (ay.min(by) - half_t - 1.5).floor() as i32;
    let y1 = (ay.max(by) + half_t + 1.5).ceil() as i32;
    let vx = bx - ax;
    let vy = by - ay;
    let len_sq = (vx * vx + vy * vy).max(1e-5);

    for y in y0..=y1 {
        let py = y as f32 + 0.5;
        for x in x0..=x1 {
            let px = x as f32 + 0.5;
            let t = (((px - ax) * vx + (py - ay) * vy) / len_sq).clamp(0.0, 1.0);
            let proj_x = ax + vx * t;
            let proj_y = ay + vy * t;
            let dist = (px - proj_x).hypot(py - proj_y) - half_t;
            let cov = (0.5 - dist).clamp(0.0, 1.0);
            if cov > 0.0 {
                blend_pixel(img, x, y, color, alpha * cov);
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_aa_rect_outline(
    img: &mut RgbaImage,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    thickness: f32,
    color: [f32; 3],
    alpha: f32,
) {
    draw_aa_segment(img, x0, y0, x1, y0, thickness, color, alpha);
    draw_aa_segment(img, x1, y0, x1, y1, thickness, color, alpha);
    draw_aa_segment(img, x1, y1, x0, y1, thickness, color, alpha);
    draw_aa_segment(img, x0, y1, x0, y0, thickness, color, alpha);
}

fn fill_blend_rect(
    img: &mut RgbaImage,
    x0: u32,
    y0: u32,
    w: u32,
    h: u32,
    color: [f32; 3],
    alpha: f32,
) {
    let x1 = (x0 + w).min(img.width());
    let y1 = (y0 + h).min(img.height());
    for y in y0.min(img.height())..y1 {
        for x in x0.min(img.width())..x1 {
            blend_pixel(img, x as i32, y as i32, color, alpha);
        }
    }
}

/// Renders crisp vector-stroke uppercase monogram glyphs inside the cover medallion.
fn draw_monogram_pair(
    img: &mut RgbaImage,
    cx: f32,
    cy: f32,
    glyph_h: f32,
    chars: [char; 2],
    color: [f32; 3],
) {
    let glyph_w = glyph_h * 0.64;
    let gap = glyph_h * 0.34;
    draw_vector_glyph(img, cx - gap * 0.5 - glyph_w * 0.5, cy, glyph_w, glyph_h, chars[0], color);
    draw_vector_glyph(img, cx + gap * 0.5 + glyph_w * 0.5, cy, glyph_w, glyph_h, chars[1], color);
}

fn draw_vector_glyph(
    img: &mut RgbaImage,
    cx: f32,
    cy: f32,
    w: f32,
    h: f32,
    ch: char,
    color: [f32; 3],
) {
    let l = cx - w * 0.5;
    let r = cx + w * 0.5;
    let t = cy - h * 0.5;
    let b = cy + h * 0.5;
    let m = cy;
    let sw = (h * 0.13).clamp(1.0, 2.0);
    let mut seg = |x0: f32, y0: f32, x1: f32, y1: f32| {
        draw_aa_segment(img, x0, y0, x1, y1, sw, color, 0.95);
    };

    match ch.to_ascii_uppercase() {
        'A' => {
            seg(l, b, cx, t);
            seg(cx, t, r, b);
            seg(l + w * 0.2, m + h * 0.12, r - w * 0.2, m + h * 0.12);
        }
        'B' => {
            seg(l, t, l, b);
            seg(l, t, r, t + h * 0.2);
            seg(r, t + h * 0.2, l, m);
            seg(l, m, r, b - h * 0.2);
            seg(r, b - h * 0.2, l, b);
        }
        'C' => {
            seg(r, t, l, t);
            seg(l, t, l, b);
            seg(l, b, r, b);
        }
        'D' => {
            seg(l, t, l, b);
            seg(l, t, r, m);
            seg(r, m, l, b);
        }
        'E' => {
            seg(l, t, l, b);
            seg(l, t, r, t);
            seg(l, m, r - w * 0.15, m);
            seg(l, b, r, b);
        }
        'F' => {
            seg(l, t, l, b);
            seg(l, t, r, t);
            seg(l, m, r - w * 0.15, m);
        }
        'G' => {
            seg(r, t, l, t);
            seg(l, t, l, b);
            seg(l, b, r, b);
            seg(r, b, r, m);
            seg(cx, m, r, m);
        }
        'H' => {
            seg(l, t, l, b);
            seg(r, t, r, b);
            seg(l, m, r, m);
        }
        'I' => {
            seg(l, t, r, t);
            seg(cx, t, cx, b);
            seg(l, b, r, b);
        }
        'J' => {
            seg(r, t, r, b);
            seg(l, b, r, b);
            seg(l, m + h * 0.15, l, b);
        }
        'K' => {
            seg(l, t, l, b);
            seg(r, t, l, m);
            seg(l, m, r, b);
        }
        'L' => {
            seg(l, t, l, b);
            seg(l, b, r, b);
        }
        'M' => {
            seg(l, b, l, t);
            seg(l, t, cx, m + h * 0.08);
            seg(cx, m + h * 0.08, r, t);
            seg(r, t, r, b);
        }
        'N' => {
            seg(l, b, l, t);
            seg(l, t, r, b);
            seg(r, b, r, t);
        }
        'O' | '0' => {
            seg(l, t, r, t);
            seg(r, t, r, b);
            seg(r, b, l, b);
            seg(l, b, l, t);
        }
        'P' => {
            seg(l, t, l, b);
            seg(l, t, r, t);
            seg(r, t, r, m);
            seg(r, m, l, m);
        }
        'Q' => {
            seg(l, t, r, t);
            seg(r, t, r, b);
            seg(r, b, l, b);
            seg(l, b, l, t);
            seg(cx, m, r, b);
        }
        'R' => {
            seg(l, t, l, b);
            seg(l, t, r, t);
            seg(r, t, r, m);
            seg(r, m, l, m);
            seg(l + w * 0.2, m, r, b);
        }
        'S' => {
            seg(r, t, l, t);
            seg(l, t, l, m);
            seg(l, m, r, m);
            seg(r, m, r, b);
            seg(r, b, l, b);
        }
        'T' => {
            seg(l, t, r, t);
            seg(cx, t, cx, b);
        }
        'U' => {
            seg(l, t, l, b);
            seg(l, b, r, b);
            seg(r, b, r, t);
        }
        'V' => {
            seg(l, t, cx, b);
            seg(cx, b, r, t);
        }
        'W' => {
            seg(l, t, l + w * 0.22, b);
            seg(l + w * 0.22, b, cx, m);
            seg(cx, m, r - w * 0.22, b);
            seg(r - w * 0.22, b, r, t);
        }
        'X' => {
            seg(l, t, r, b);
            seg(r, t, l, b);
        }
        'Y' => {
            seg(l, t, cx, m);
            seg(r, t, cx, m);
            seg(cx, m, cx, b);
        }
        'Z' => {
            seg(l, t, r, t);
            seg(r, t, l, b);
            seg(l, b, r, b);
        }
        _ => {
            seg(cx, t, r, m);
            seg(r, m, cx, b);
            seg(cx, b, l, m);
            seg(l, m, cx, t);
        }
    }
}

fn fill_rect(img: &mut RgbaImage, x0: u32, y0: u32, w: u32, h: u32, color: Rgba<u8>) {
    let x1 = (x0 + w).min(img.width());
    let y1 = (y0 + h).min(img.height());
    for y in y0.min(img.height())..y1 {
        for x in x0.min(img.width())..x1 {
            img.put_pixel(x, y, color);
        }
    }
}

fn draw_border(img: &mut RgbaImage, x0: u32, y0: u32, w: u32, h: u32, color: Rgba<u8>) {
    fill_rect(img, x0, y0, w, 2, color);
    fill_rect(img, x0, (y0 + h).saturating_sub(2), w, 2, color);
    fill_rect(img, x0, y0, 2, h, color);
    fill_rect(img, (x0 + w).saturating_sub(2), y0, 2, h, color);
}

fn encode_png(img: &RgbaImage) -> Vec<u8> {
    let mut buf = Vec::new();
    let _ = image::DynamicImage::ImageRgba8(img.clone())
        .write_to(&mut Cursor::new(&mut buf), ImageFormat::Png);
    buf
}
