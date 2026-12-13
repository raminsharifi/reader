use std::io::Cursor;
use std::sync::Arc;

use anyhow::{Context, Result};
use gpui::RenderImage;
use image::{Frame, ImageFormat, Rgba, RgbaImage};
use smallvec::smallvec;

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

/// Generates a stylized editorial cover PNG in memory for demo or coverless documents.
pub fn synthesize_cover_png(width: u32, height: u32, primary_rgb: u32, accent_rgb: u32) -> Vec<u8> {
    let pr = ((primary_rgb >> 16) & 0xFF) as u8;
    let pg = ((primary_rgb >> 8) & 0xFF) as u8;
    let pb = (primary_rgb & 0xFF) as u8;

    let ar = ((accent_rgb >> 16) & 0xFF) as u8;
    let ag = ((accent_rgb >> 8) & 0xFF) as u8;
    let ab = (accent_rgb & 0xFF) as u8;

    let mut img = RgbaImage::new(width, height);
    for y in 0..height {
        let yf = y as f32 / height.max(1) as f32;
        for x in 0..width {
            let xf = x as f32 / width.max(1) as f32;
            let glow = ((1.0 - xf) * 0.35 + (1.0 - yf) * 0.45).clamp(0.0, 1.0);
            let r = (f32::from(pr) * (1.0 - glow * 0.25) + f32::from(ar) * (glow * 0.25)) as u8;
            let g = (f32::from(pg) * (1.0 - glow * 0.25) + f32::from(ag) * (glow * 0.25)) as u8;
            let b = (f32::from(pb) * (1.0 - glow * 0.25) + f32::from(ab) * (glow * 0.25)) as u8;
            img.put_pixel(x, y, Rgba([r, g, b, 255]));
        }
    }

    // Book spine accent bar + acoustic waveform bars in the center
    let spine_w = (width / 14).max(6);
    for y in 0..height {
        for x in 0..spine_w {
            img.put_pixel(x, y, Rgba([ar, ag, ab, 230]));
        }
    }

    let bar_heights: [f32; 7] = [0.18, 0.32, 0.50, 0.38, 0.56, 0.30, 0.16];
    let center_y = height as f32 * 0.52;
    let bar_w = (width / 18).max(4);
    let gap = (width / 26).max(3);
    let total_w = bar_heights.len() as u32 * bar_w + (bar_heights.len() as u32 - 1) * gap;
    let start_x = spine_w + ((width.saturating_sub(spine_w)).saturating_sub(total_w)) / 2;

    for (idx, frac) in bar_heights.iter().enumerate() {
        let bx = start_x + idx as u32 * (bar_w + gap);
        let half_h = ((height as f32 * frac) * 0.5) as u32;
        let y0 = (center_y as u32).saturating_sub(half_h);
        let y1 = ((center_y as u32) + half_h).min(height);
        for y in y0..y1 {
            for x in bx..(bx + bar_w).min(width) {
                img.put_pixel(x, y, Rgba([ar, ag, ab, 255]));
            }
        }
    }

    encode_png(&img)
}

/// Generates a crisp high-DPI visual PDF page PNG preview with header rule, text lines, and figure callout.
pub fn synthesize_pdf_page_png(width: u32, height: u32, page_number: usize, scanned: bool) -> Vec<u8> {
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
    if scanned || page_number % 2 == 0 {
        let box_h = height / 4;
        draw_border(&mut img, margin_x, cursor_y, content_w, box_h, accent);
        // Waveform bars inside figure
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
        if row % 5 == 0 {
            cursor_y += 10;
        }
    }

    encode_png(&img)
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
