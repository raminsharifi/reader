use std::f32::consts::{PI, TAU};

use gpui::{
    AnyElement, Background, Bounds, LineCap, LineJoin, PaintQuad, Path, PathBuilder, PathStyle,
    Pixels, Point, Rgba, StrokeOptions, Window, canvas, div, fill, point, prelude::*, px, quad,
    rgb, size,
};

use crate::backend::PlaybackStatus;
use crate::image_util::{CoverArtMotif, CoverArtSpec};
use crate::theme::{
    ReaderTheme, ThemePalette, oklab_color_stop, oklab_linear_gradient, sanitize_alpha,
    sanitize_f32,
};

/// Complete custom geometric vector icon suite drawn via `gpui::PathBuilder`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum VectorIcon {
    Play,
    Pause,
    Stop,
    SkipPrev,
    SkipNext,
    ChapterPrev,
    ChapterNext,
    VolumeHigh,
    VolumeMuted,
    BookmarkFilled,
    BookmarkOutline,
    SearchLens,
    OcrPrism,
    GpuChip,
    Waveform,
    OpenBook,
    PaletteGem,
    ExportWave,
    SidebarPanel,
    QueueList,
    Close,
    ArrowLeft,
    Check,
}

impl VectorIcon {
    pub const ALL: [Self; 23] = [
        Self::Play,
        Self::Pause,
        Self::Stop,
        Self::SkipPrev,
        Self::SkipNext,
        Self::ChapterPrev,
        Self::ChapterNext,
        Self::VolumeHigh,
        Self::VolumeMuted,
        Self::BookmarkFilled,
        Self::BookmarkOutline,
        Self::SearchLens,
        Self::OcrPrism,
        Self::GpuChip,
        Self::Waveform,
        Self::OpenBook,
        Self::PaletteGem,
        Self::ExportWave,
        Self::SidebarPanel,
        Self::QueueList,
        Self::Close,
        Self::ArrowLeft,
        Self::Check,
    ];
}

/// Illustrated empty-state scenes drawn with `PathBuilder` Bezier & geometric primitives.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum EmptySceneKind {
    Bookmarks,
    Search,
    Library,
}

#[inline]
pub(crate) fn px_val(p: Pixels) -> f32 {
    p / px(1.0)
}

/// Constructs a GPUI [`Point<Pixels>`] whose `x` and `y` coordinates are strictly finite,
/// ensuring `NaN` or `±Inf` can never reach GPUI's `lyon_path` `PathBuilder`.
#[inline]
pub(crate) fn finite_pt(x: f32, y: f32) -> Point<Pixels> {
    point(px(sanitize_f32(x, 0.0)), px(sanitize_f32(y, 0.0)))
}

/// Validates raw canvas bounds before painting: returns `Some((ox, oy, w, h))` iff origin and size
/// are strictly finite and both width and height are at least `2.0` pixels.
#[inline]
pub(crate) fn valid_canvas_rect(bounds: Bounds<Pixels>) -> Option<(f32, f32, f32, f32)> {
    let ox = px_val(bounds.origin.x);
    let oy = px_val(bounds.origin.y);
    let w = px_val(bounds.size.width);
    let h = px_val(bounds.size.height);
    if !ox.is_finite() || !oy.is_finite() || !w.is_finite() || !h.is_finite() || w < 2.0 || h < 2.0
    {
        None
    } else {
        Some((ox, oy, w, h))
    }
}

/// Returns `true` iff `bounds` has finite coordinates and at least `2.0 x 2.0` pixels of paintable area.
#[inline]
pub fn is_paintable_canvas_bounds(bounds: Bounds<Pixels>) -> bool {
    valid_canvas_rect(bounds).is_some()
}

pub(crate) fn round_stroke_builder(width: f32) -> PathBuilder {
    let w = sanitize_f32(width, 1.0).clamp(0.5, 64.0);
    PathBuilder::stroke(px(w)).with_style(PathStyle::Stroke(StrokeOptions {
        line_width: w,
        line_cap: LineCap::Round,
        line_join: LineJoin::Round,
        miter_limit: 4.0,
    }))
}

pub(crate) fn build_circle_fill(cx: f32, cy: f32, radius: f32) -> Option<Path> {
    if !cx.is_finite() || !cy.is_finite() || !radius.is_finite() || radius <= 0.1 {
        return None;
    }
    let mut b = PathBuilder::fill();
    b.move_to(finite_pt(cx + radius, cy));
    b.arc_to(
        finite_pt(radius, radius),
        px(0.0),
        false,
        true,
        finite_pt(cx - radius, cy),
    );
    b.arc_to(
        finite_pt(radius, radius),
        px(0.0),
        false,
        true,
        finite_pt(cx + radius, cy),
    );
    b.close();
    b.build().ok()
}

pub(crate) fn build_circle_stroke(
    cx: f32,
    cy: f32,
    radius: f32,
    stroke_w: f32,
    dashed: Option<&[Pixels]>,
) -> Option<Path> {
    if !cx.is_finite()
        || !cy.is_finite()
        || !radius.is_finite()
        || !stroke_w.is_finite()
        || radius <= 0.1
    {
        return None;
    }
    let mut b = round_stroke_builder(stroke_w);
    if let Some(dashes) = dashed {
        b = b.dash_array(dashes);
    }
    b.move_to(finite_pt(cx + radius, cy));
    b.arc_to(
        finite_pt(radius, radius),
        px(0.0),
        false,
        true,
        finite_pt(cx - radius, cy),
    );
    b.arc_to(
        finite_pt(radius, radius),
        px(0.0),
        false,
        true,
        finite_pt(cx + radius, cy),
    );
    b.close();
    b.build().ok()
}

/// Builds a partial circular stroke arc clockwise from `start_rad` across `sweep_rad` (`0.0..=TAU`).
pub(crate) fn build_arc_stroke(
    cx: f32,
    cy: f32,
    radius: f32,
    start_rad: f32,
    sweep_rad: f32,
    stroke_w: f32,
) -> Option<Path> {
    if !cx.is_finite()
        || !cy.is_finite()
        || !radius.is_finite()
        || !start_rad.is_finite()
        || !sweep_rad.is_finite()
        || !stroke_w.is_finite()
    {
        return None;
    }
    let clamped = sanitize_f32(sweep_rad, 0.0).clamp(0.0, TAU);
    if clamped <= 0.01 || radius <= 0.2 {
        return None;
    }
    if clamped >= TAU - 0.01 {
        return build_circle_stroke(cx, cy, radius, stroke_w, None);
    }
    let safe_start = sanitize_f32(start_rad, 0.0).rem_euclid(TAU);
    let end_rad = safe_start + clamped;
    let p0 = finite_pt(cx + radius * safe_start.cos(), cy + radius * safe_start.sin());
    let p1 = finite_pt(cx + radius * end_rad.cos(), cy + radius * end_rad.sin());
    let mut b = round_stroke_builder(stroke_w);
    b.move_to(p0);
    b.arc_to(
        finite_pt(radius, radius),
        px(0.0),
        clamped > PI,
        true,
        p1,
    );
    b.build().ok()
}

pub(crate) fn build_diamond_fill(cx: f32, cy: f32, rx: f32, ry: f32) -> Option<Path> {
    if !cx.is_finite() || !cy.is_finite() || !rx.is_finite() || !ry.is_finite() || rx <= 0.1 || ry <= 0.1 {
        return None;
    }
    let mut b = PathBuilder::fill();
    b.move_to(finite_pt(cx, cy - ry));
    b.line_to(finite_pt(cx + rx, cy));
    b.line_to(finite_pt(cx, cy + ry));
    b.line_to(finite_pt(cx - rx, cy));
    b.close();
    b.build().ok()
}

pub(crate) fn build_star4_fill(cx: f32, cy: f32, outer_r: f32, inner_r: f32) -> Option<Path> {
    if !cx.is_finite()
        || !cy.is_finite()
        || !outer_r.is_finite()
        || !inner_r.is_finite()
        || outer_r <= 0.2
        || inner_r <= 0.05
    {
        return None;
    }
    let mut b = PathBuilder::fill();
    for i in 0..8 {
        let ang = -PI * 0.5 + (i as f32) * (PI * 0.25);
        let r = if i % 2 == 0 { outer_r } else { inner_r };
        let pt = finite_pt(cx + ang.cos() * r, cy + ang.sin() * r);
        if i == 0 {
            b.move_to(pt);
        } else {
            b.line_to(pt);
        }
    }
    b.close();
    b.build().ok()
}

/// Builds geometric vector paths for a [`VectorIcon`] normalized inside `(origin, side x side)`.
///
/// Each returned tuple is `(path, is_accent_layer)` so icons support both monochrome and duotone rendering.
pub fn build_vector_icon_paths(
    icon: VectorIcon,
    origin: Point<Pixels>,
    side: Pixels,
) -> Vec<(Path, bool)> {
    let ox = px_val(origin.x);
    let oy = px_val(origin.y);
    let s = px_val(side);
    if !ox.is_finite() || !oy.is_finite() || !s.is_finite() || s < 2.0 {
        return Vec::new();
    }
    let scale = s / 24.0;
    let map = |x: f32, y: f32| finite_pt(ox + x * scale, oy + y * scale);
    let sw = (1.85 * scale).max(0.6);

    let mut out: Vec<(Path, bool)> = Vec::new();
    let push_path = |out: &mut Vec<(Path, bool)>, res: Result<Path, anyhow::Error>, accent: bool| {
        if let Ok(p) = res {
            out.push((p, accent));
        }
    };

    match icon {
        VectorIcon::Play => {
            let mut b = PathBuilder::fill();
            b.move_to(map(6.5, 4.4));
            b.line_to(map(19.6, 12.0));
            b.line_to(map(6.5, 19.6));
            b.close();
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::Pause => {
            for &(x0, x1) in &[(6.0_f32, 10.2_f32), (13.8_f32, 18.0_f32)] {
                let mut b = PathBuilder::fill();
                b.add_polygon(
                    &[map(x0, 4.8), map(x1, 4.8), map(x1, 19.2), map(x0, 19.2)],
                    true,
                );
                push_path(&mut out, b.build(), false);
            }
        }
        VectorIcon::Stop => {
            let mut b = PathBuilder::fill();
            b.add_polygon(
                &[
                    map(5.8, 5.8),
                    map(18.2, 5.8),
                    map(18.2, 18.2),
                    map(5.8, 18.2),
                ],
                true,
            );
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::SkipPrev => {
            let mut b = PathBuilder::fill();
            b.move_to(map(11.6, 12.0));
            b.line_to(map(19.4, 5.8));
            b.line_to(map(19.4, 18.2));
            b.close();
            push_path(&mut out, b.build(), true);

            let mut b2 = PathBuilder::fill();
            b2.move_to(map(4.4, 12.0));
            b2.line_to(map(12.2, 5.8));
            b2.line_to(map(12.2, 18.2));
            b2.close();
            push_path(&mut out, b2.build(), false);
        }
        VectorIcon::SkipNext => {
            let mut b = PathBuilder::fill();
            b.move_to(map(12.4, 12.0));
            b.line_to(map(4.6, 5.8));
            b.line_to(map(4.6, 18.2));
            b.close();
            push_path(&mut out, b.build(), true);

            let mut b2 = PathBuilder::fill();
            b2.move_to(map(19.6, 12.0));
            b2.line_to(map(11.8, 5.8));
            b2.line_to(map(11.8, 18.2));
            b2.close();
            push_path(&mut out, b2.build(), false);
        }
        VectorIcon::ChapterPrev => {
            let mut bar = round_stroke_builder(sw * 1.15);
            bar.move_to(map(5.5, 5.4));
            bar.line_to(map(5.5, 18.6));
            push_path(&mut out, bar.build(), true);

            let mut tri = PathBuilder::fill();
            tri.move_to(map(8.4, 12.0));
            tri.line_to(map(18.6, 5.5));
            tri.line_to(map(18.6, 18.5));
            tri.close();
            push_path(&mut out, tri.build(), false);
        }
        VectorIcon::ChapterNext => {
            let mut bar = round_stroke_builder(sw * 1.15);
            bar.move_to(map(18.5, 5.4));
            bar.line_to(map(18.5, 18.6));
            push_path(&mut out, bar.build(), true);

            let mut tri = PathBuilder::fill();
            tri.move_to(map(15.6, 12.0));
            tri.line_to(map(5.4, 5.5));
            tri.line_to(map(5.4, 18.5));
            tri.close();
            push_path(&mut out, tri.build(), false);
        }
        VectorIcon::VolumeHigh => {
            let mut cone = PathBuilder::fill();
            cone.add_polygon(
                &[
                    map(3.6, 9.2),
                    map(7.6, 9.2),
                    map(12.6, 4.8),
                    map(12.6, 19.2),
                    map(7.6, 14.8),
                    map(3.6, 14.8),
                ],
                true,
            );
            push_path(&mut out, cone.build(), false);

            if let Some(a1) = build_arc_stroke(
                ox + 13.0 * scale,
                oy + 12.0 * scale,
                4.0 * scale,
                -0.75,
                1.5,
                sw,
            ) {
                out.push((a1, true));
            }
            if let Some(a2) = build_arc_stroke(
                ox + 13.0 * scale,
                oy + 12.0 * scale,
                7.2 * scale,
                -0.85,
                1.7,
                sw,
            ) {
                out.push((a2, true));
            }
        }
        VectorIcon::VolumeMuted => {
            let mut cone = PathBuilder::fill();
            cone.add_polygon(
                &[
                    map(3.6, 9.2),
                    map(7.6, 9.2),
                    map(12.6, 4.8),
                    map(12.6, 19.2),
                    map(7.6, 14.8),
                    map(3.6, 14.8),
                ],
                true,
            );
            push_path(&mut out, cone.build(), false);

            let mut x_mark = round_stroke_builder(sw);
            x_mark.move_to(map(15.6, 9.0));
            x_mark.line_to(map(20.6, 15.0));
            x_mark.move_to(map(20.6, 9.0));
            x_mark.line_to(map(15.6, 15.0));
            push_path(&mut out, x_mark.build(), true);
        }
        VectorIcon::BookmarkFilled => {
            let mut b = PathBuilder::fill();
            b.add_polygon(
                &[
                    map(6.0, 3.8),
                    map(18.0, 3.8),
                    map(18.0, 20.4),
                    map(12.0, 15.8),
                    map(6.0, 20.4),
                ],
                true,
            );
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::BookmarkOutline => {
            let mut b = round_stroke_builder(sw);
            b.move_to(map(6.2, 4.2));
            b.line_to(map(17.8, 4.2));
            b.line_to(map(17.8, 19.8));
            b.line_to(map(12.0, 15.4));
            b.line_to(map(6.2, 19.8));
            b.close();
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::SearchLens => {
            if let Some(ring) =
                build_circle_stroke(ox + 10.6 * scale, oy + 10.6 * scale, 6.2 * scale, sw, None)
            {
                out.push((ring, false));
            }
            let mut handle = round_stroke_builder(sw * 1.15);
            handle.move_to(map(15.2, 15.2));
            handle.line_to(map(20.2, 20.2));
            push_path(&mut out, handle.build(), true);
        }
        VectorIcon::OcrPrism => {
            // Corner viewfinders + central prism diamond
            let mut vf = round_stroke_builder(sw);
            vf.move_to(map(4.0, 8.2));
            vf.line_to(map(4.0, 4.0));
            vf.line_to(map(8.2, 4.0));
            vf.move_to(map(15.8, 4.0));
            vf.line_to(map(20.0, 4.0));
            vf.line_to(map(20.0, 8.2));
            vf.move_to(map(20.0, 15.8));
            vf.line_to(map(20.0, 20.0));
            vf.line_to(map(15.8, 20.0));
            vf.move_to(map(8.2, 20.0));
            vf.line_to(map(4.0, 20.0));
            vf.line_to(map(4.0, 15.8));
            push_path(&mut out, vf.build(), false);

            if let Some(prism) =
                build_diamond_fill(ox + 12.0 * scale, oy + 12.0 * scale, 4.2 * scale, 4.2 * scale)
            {
                out.push((prism, true));
            }
        }
        VectorIcon::GpuChip => {
            let mut frame = round_stroke_builder(sw);
            frame.add_polygon(
                &[
                    map(6.2, 6.2),
                    map(17.8, 6.2),
                    map(17.8, 17.8),
                    map(6.2, 17.8),
                ],
                true,
            );
            // Pins
            for &pos in &[9.2_f32, 12.0, 14.8] {
                frame.move_to(map(pos, 3.2));
                frame.line_to(map(pos, 6.2));
                frame.move_to(map(pos, 17.8));
                frame.line_to(map(pos, 20.8));
                frame.move_to(map(3.2, pos));
                frame.line_to(map(6.2, pos));
                frame.move_to(map(17.8, pos));
                frame.line_to(map(20.8, pos));
            }
            push_path(&mut out, frame.build(), false);

            let mut core = PathBuilder::fill();
            core.add_polygon(
                &[
                    map(9.5, 9.5),
                    map(14.5, 9.5),
                    map(14.5, 14.5),
                    map(9.5, 14.5),
                ],
                true,
            );
            push_path(&mut out, core.build(), true);
        }
        VectorIcon::Waveform => {
            let bars: [(f32, f32, bool); 5] = [
                (4.5, 3.5, false),
                (8.2, 6.5, true),
                (12.0, 8.6, false),
                (15.8, 5.8, true),
                (19.5, 3.2, false),
            ];
            for (bx, half_h, is_acc) in bars {
                let mut b = round_stroke_builder(sw * 1.15);
                b.move_to(map(bx, 12.0 - half_h));
                b.line_to(map(bx, 12.0 + half_h));
                push_path(&mut out, b.build(), is_acc);
            }
        }
        VectorIcon::OpenBook => {
            let mut left_p = round_stroke_builder(sw);
            left_p.move_to(map(12.0, 6.4));
            left_p.cubic_bezier_to(map(3.6, 5.4), map(9.4, 4.8), map(6.0, 4.8));
            left_p.line_to(map(3.6, 17.8));
            left_p.cubic_bezier_to(map(12.0, 19.2), map(6.0, 17.6), map(9.4, 17.8));
            left_p.line_to(map(12.0, 6.4));
            push_path(&mut out, left_p.build(), false);

            let mut right_p = round_stroke_builder(sw);
            right_p.move_to(map(12.0, 6.4));
            right_p.cubic_bezier_to(map(20.4, 5.4), map(14.6, 4.8), map(18.0, 4.8));
            right_p.line_to(map(20.4, 17.8));
            right_p.cubic_bezier_to(map(12.0, 19.2), map(18.0, 17.6), map(14.6, 17.8));
            push_path(&mut out, right_p.build(), true);
        }
        VectorIcon::PaletteGem => {
            let mut outer = round_stroke_builder(sw);
            outer.add_polygon(
                &[
                    map(7.5, 4.2),
                    map(16.5, 4.2),
                    map(20.8, 9.6),
                    map(12.0, 20.4),
                    map(3.2, 9.6),
                ],
                true,
            );
            outer.move_to(map(3.4, 9.6));
            outer.line_to(map(20.6, 9.6));
            push_path(&mut out, outer.build(), false);

            let mut crown = round_stroke_builder(sw * 0.85);
            crown.move_to(map(7.5, 4.2));
            crown.line_to(map(12.0, 9.6));
            crown.line_to(map(16.5, 4.2));
            crown.move_to(map(12.0, 9.6));
            crown.line_to(map(12.0, 20.2));
            push_path(&mut out, crown.build(), true);
        }
        VectorIcon::ExportWave => {
            let mut tray = round_stroke_builder(sw);
            tray.move_to(map(4.2, 15.2));
            tray.line_to(map(4.2, 19.5));
            tray.line_to(map(19.8, 19.5));
            tray.line_to(map(19.8, 15.2));
            push_path(&mut out, tray.build(), false);

            let mut arrow = round_stroke_builder(sw * 1.05);
            arrow.move_to(map(12.0, 3.8));
            arrow.line_to(map(12.0, 14.6));
            arrow.move_to(map(8.0, 10.6));
            arrow.line_to(map(12.0, 14.8));
            arrow.line_to(map(16.0, 10.6));
            push_path(&mut out, arrow.build(), true);
        }
        VectorIcon::SidebarPanel => {
            let mut rect = round_stroke_builder(sw);
            rect.add_polygon(
                &[
                    map(3.6, 4.8),
                    map(20.4, 4.8),
                    map(20.4, 19.2),
                    map(3.6, 19.2),
                ],
                true,
            );
            push_path(&mut out, rect.build(), false);

            let mut split = round_stroke_builder(sw);
            split.move_to(map(9.4, 5.0));
            split.line_to(map(9.4, 19.0));
            push_path(&mut out, split.build(), true);
        }
        VectorIcon::QueueList => {
            let mut lines = round_stroke_builder(sw);
            for &y in &[6.8_f32, 12.0, 17.2] {
                lines.move_to(map(9.2, y));
                lines.line_to(map(20.0, y));
            }
            push_path(&mut out, lines.build(), false);

            let mut play_dot = PathBuilder::fill();
            play_dot.move_to(map(3.8, 5.0));
            play_dot.line_to(map(7.4, 6.8));
            play_dot.line_to(map(3.8, 8.6));
            play_dot.close();
            push_path(&mut out, play_dot.build(), true);

            for &y in &[12.0_f32, 17.2] {
                if let Some(d) =
                    build_circle_fill(ox + 5.2 * scale, oy + y * scale, 1.35 * scale)
                {
                    out.push((d, true));
                }
            }
        }
        VectorIcon::Close => {
            let mut b = round_stroke_builder(sw * 1.05);
            b.move_to(map(6.2, 6.2));
            b.line_to(map(17.8, 17.8));
            b.move_to(map(17.8, 6.2));
            b.line_to(map(6.2, 17.8));
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::ArrowLeft => {
            let mut b = round_stroke_builder(sw * 1.05);
            b.move_to(map(19.2, 12.0));
            b.line_to(map(5.2, 12.0));
            b.move_to(map(10.8, 6.4));
            b.line_to(map(5.0, 12.0));
            b.line_to(map(10.8, 17.6));
            push_path(&mut out, b.build(), false);
        }
        VectorIcon::Check => {
            let mut b = round_stroke_builder(sw * 1.15);
            b.move_to(map(5.0, 12.6));
            b.line_to(map(9.8, 17.4));
            b.line_to(map(19.2, 7.0));
            push_path(&mut out, b.build(), false);
        }
    }

    out
}

/// Low-level GPUI window painter for any [`VectorIcon`].
pub fn paint_vector_icon(
    window: &mut Window,
    bounds: Bounds<Pixels>,
    icon: VectorIcon,
    primary: Rgba,
    secondary: Option<Rgba>,
) {
    let Some((raw_ox, raw_oy, w, h)) = valid_canvas_rect(bounds) else {
        return;
    };
    let side_f = w.min(h);
    let ox = raw_ox + (w - side_f) * 0.5;
    let oy = raw_oy + (h - side_f) * 0.5;
    let sec = secondary.unwrap_or(primary);

    for (path, is_accent) in build_vector_icon_paths(icon, finite_pt(ox, oy), px(side_f)) {
        window.paint_path(path, if is_accent { sec } else { primary });
    }
}

/// Creates a crisp fixed-size GPUI `canvas` element rendering a monochrome [`VectorIcon`].
pub fn vector_icon_element(icon: VectorIcon, size_px: f32, color: Rgba) -> AnyElement {
    let safe_size = sanitize_f32(size_px, 14.0).max(0.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            if valid_canvas_rect(bounds).is_none() {
                return;
            }
            paint_vector_icon(window, bounds, icon, color, None);
        },
    )
    .size(px(safe_size))
    .into_any_element()
}

/// Creates a crisp fixed-size GPUI `canvas` element rendering a duotone [`VectorIcon`].
pub fn duotone_icon_element(
    icon: VectorIcon,
    size_px: f32,
    primary: Rgba,
    secondary: Rgba,
) -> AnyElement {
    let safe_size = sanitize_f32(size_px, 14.0).max(0.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            if valid_canvas_rect(bounds).is_none() {
                return;
            }
            paint_vector_icon(window, bounds, icon, primary, Some(secondary));
        },
    )
    .size(px(safe_size))
    .into_any_element()
}

/// Full-bleed living ambient aurora & orbital astrolabe backdrop canvas.
pub fn render_ambient_aurora_canvas(
    palette: ThemePalette,
    phase_secs: f32,
    intensity: f32,
) -> AnyElement {
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    let safe_intensity = sanitize_f32(intensity, 1.0).clamp(0.0, 2.0);
    let base_alpha = sanitize_alpha(
        if palette.theme.is_daylight() {
            0.085 * safe_intensity
        } else {
            0.135 * safe_intensity
        },
        0.0,
    );

    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let t = safe_phase;

            // 1. Three translucent Bezier aurora wave curtains
            let curtains: [(f32, f32, f32, Rgba, Rgba); 3] = [
                (
                    0.22,
                    0.11,
                    0.42,
                    palette.aurora_a(),
                    palette.aurora_b(),
                ),
                (
                    0.54,
                    -0.09,
                    -0.31,
                    palette.aurora_b(),
                    palette.aurora_c(),
                ),
                (
                    0.82,
                    0.08,
                    0.26,
                    palette.aurora_c(),
                    palette.foil_gold(),
                ),
            ];

            for (idx, (y_frac, amp_frac, speed, col_a, col_b)) in curtains.into_iter().enumerate() {
                let ph = t * speed + idx as f32 * 1.4;
                let y_mid = oy + h * y_frac;
                let band_h = (h * 0.16).clamp(1.0, 148.0).min(h);
                let crest_a = (ph).sin() * (h * amp_frac);
                let crest_b = (ph * 0.8 + 1.9).cos() * (h * amp_frac);

                let mut b = PathBuilder::fill();
                b.move_to(finite_pt(ox - 12.0, y_mid));
                b.cubic_bezier_to(
                    finite_pt(ox + w + 12.0, y_mid + crest_b * 0.45),
                    finite_pt(ox + w * 0.34, y_mid + crest_a),
                    finite_pt(ox + w * 0.68, y_mid - crest_b),
                );
                b.line_to(finite_pt(ox + w + 12.0, y_mid + band_h));
                b.cubic_bezier_to(
                    finite_pt(ox - 12.0, y_mid + band_h * 0.85),
                    finite_pt(ox + w * 0.66, y_mid + band_h - crest_b * 0.7),
                    finite_pt(ox + w * 0.32, y_mid + band_h + crest_a * 0.7),
                );
                b.close();

                if let Ok(path) = b.build() {
                    let grad = oklab_linear_gradient(
                        sanitize_f32(palette.gradient_angle, 135.0) + idx as f32 * 22.0,
                        oklab_color_stop(col_a, base_alpha, 0.05),
                        oklab_color_stop(col_b, base_alpha * 0.65, 0.95),
                    );
                    window.paint_path(path, grad);
                }
            }

            // 2. Geometric orbital astrolabe rings & degree tick marks in upper-right quadrant
            let astro_cx = ox + w * 0.86;
            let astro_cy = oy + h * 0.22;
            let astro_r = (w.min(h) * 0.24).min(210.0);
            let ring_alpha = sanitize_alpha(
                if palette.theme.is_daylight() {
                    0.15 * safe_intensity
                } else {
                    0.20 * safe_intensity
                },
                0.0,
            );

            if let Some(outer_ring) = build_circle_stroke(astro_cx, astro_cy, astro_r, 1.1, None) {
                window.paint_path(outer_ring, palette.foil_gold().alpha(ring_alpha));
            }
            if let Some(dashed_ring) = build_circle_stroke(
                astro_cx,
                astro_cy,
                astro_r * 0.74,
                1.0,
                Some(&[px(6.0), px(5.0)]),
            ) {
                window.paint_path(
                    dashed_ring,
                    palette.accent().alpha(sanitize_alpha(ring_alpha * 0.95, 0.0)),
                );
            }
            if let Some(inner_ring) =
                build_circle_stroke(astro_cx, astro_cy, astro_r * 0.42, 0.9, None)
            {
                window.paint_path(inner_ring, palette.accent_secondary().alpha(ring_alpha));
            }

            if astro_r > 12.0 {
                let mut ticks = round_stroke_builder(1.0);
                let rot = t * 0.045;
                for deg_idx in 0..24 {
                    let ang = rot + (deg_idx as f32 / 24.0) * TAU;
                    let r0 = if deg_idx % 6 == 0 {
                        astro_r - 9.0
                    } else {
                        astro_r - 4.5
                    };
                    ticks.move_to(finite_pt(
                        astro_cx + ang.cos() * r0,
                        astro_cy + ang.sin() * r0,
                    ));
                    ticks.line_to(finite_pt(
                        astro_cx + ang.cos() * astro_r,
                        astro_cy + ang.sin() * astro_r,
                    ));
                }
                if let Ok(tick_path) = ticks.build() {
                    window.paint_path(
                        tick_path,
                        palette
                            .foil_gold()
                            .alpha(sanitize_alpha(ring_alpha * 1.15, 0.0)),
                    );
                }
            }

            // Orbiting star satellite on astrolabe ring
            let sat_ang = (t * 0.045) * 2.4 + 0.8;
            if let Some(star) = build_star4_fill(
                astro_cx + sat_ang.cos() * (astro_r * 0.74),
                astro_cy + sat_ang.sin() * (astro_r * 0.74),
                5.5,
                2.0,
            ) {
                window.paint_path(
                    star,
                    palette
                        .foil_gold()
                        .alpha(sanitize_alpha((ring_alpha * 2.2).min(0.65), 0.0)),
                );
            }

            // 3. Softly glowing bokeh nodes drifting across canvas
            let bokeh_seeds: [(f32, f32, f32, Rgba); 6] = [
                (0.14, 0.24, 18.0, palette.aurora_a()),
                (0.28, 0.76, 24.0, palette.aurora_b()),
                (0.62, 0.16, 15.0, palette.foil_gold()),
                (0.74, 0.78, 22.0, palette.aurora_c()),
                (0.46, 0.44, 14.0, palette.accent()),
                (0.11, 0.62, 20.0, palette.accent_secondary()),
            ];
            for (i, (bx, by, rad, col)) in bokeh_seeds.into_iter().enumerate() {
                let dx = (t * 0.28 + i as f32 * 1.7).sin() * 14.0;
                let dy = (t * 0.21 + i as f32 * 2.3).cos() * 11.0;
                let cx = ox + w * bx + dx;
                let cy = oy + h * by + dy;
                if let Some(halo) = build_circle_fill(cx, cy, rad) {
                    window.paint_path(halo, col.alpha(sanitize_alpha(base_alpha * 0.55, 0.0)));
                }
                if let Some(core) = build_circle_fill(cx, cy, rad * 0.36) {
                    window.paint_path(core, col.alpha(sanitize_alpha(base_alpha * 1.1, 0.0)));
                }
            }
        },
    )
    .size_full()
    .into_any_element()
}

/// Renders a 5-motif procedural collector's hardcover illustration using GPUI vector `PathBuilder` & `linear_gradient`.
pub fn render_book_cover_art(
    title: &str,
    author: &str,
    width_px: f32,
    height_px: f32,
    palette: &ThemePalette,
) -> AnyElement {
    let width_px = sanitize_f32(width_px, 0.0).max(0.0);
    let height_px = sanitize_f32(height_px, 0.0).max(0.0);
    let spec = CoverArtSpec::from_title_author(title, author);
    let monogram_label = format!("{}{}", spec.monogram[0], spec.monogram[1]);
    let border_col = palette.border();

    div()
        .relative()
        .w(px(width_px))
        .h(px(height_px))
        .rounded_lg()
        .overflow_hidden()
        .border_1()
        .border_color(border_col)
        .shadow_md()
        .child(
            canvas(
                move |_, _, _| {},
                move |bounds, _, window, _| {
                    if valid_canvas_rect(bounds).is_none() {
                        return;
                    }
                    paint_book_cover_spec(window, bounds, &spec);
                },
            )
            .size_full(),
        )
        .child(
            // Framed monogram medallion positioned in lower third of front cover board
            div()
                .absolute()
                .left(px(width_px * 0.11))
                .right_0()
                .bottom(px((height_px * 0.11).max(6.0)))
                .flex()
                .justify_center()
                .items_center()
                .child(
                    div()
                        .px(px((width_px * 0.08).clamp(5.0, 12.0)))
                        .py(px((height_px * 0.015).clamp(1.0, 4.0)))
                        .rounded_sm()
                        .border_1()
                        .border_color(rgb(spec.foil_hex).alpha(0.92))
                        .bg(rgb(spec.base_dark_hex).alpha(0.88))
                        .text_size(px((width_px * 0.125).clamp(8.5, 16.0)))
                        .line_height(px((width_px * 0.15).clamp(10.0, 20.0)))
                        .text_color(rgb(spec.foil_hex))
                        .child(monogram_label),
                ),
        )
        .into_any_element()
}

/// Precomputed, strictly finite draw plan for [`paint_book_cover_spec`], allowing deterministic
/// unit testing across narrow (`2.0..2.5px`) and standard cover dimensions without a live window.
pub struct BookCoverDrawPlan {
    pub spine_w: f32,
    pub board_x: f32,
    pub board_w: f32,
    pub quads: Vec<PaintQuad>,
    pub paths: Vec<(Path, Background)>,
}

/// Builds the complete quad and vector-path draw plan for a procedural hardcover jacket,
/// returning `None` when `bounds` is non-finite or smaller than `2.0 x 2.0` pixels.
pub fn build_book_cover_draw_plan(
    bounds: Bounds<Pixels>,
    spec: &CoverArtSpec,
) -> Option<BookCoverDrawPlan> {
    let (ox, oy, w, h) = valid_canvas_rect(bounds)?;

    let c_dark = rgb(spec.base_dark_hex);
    let c_mid = rgb(spec.base_mid_hex);
    let c_acc_a = rgb(spec.accent_a_hex);
    let c_acc_b = rgb(spec.accent_b_hex);
    let c_foil = rgb(spec.foil_hex);

    let mut quads = Vec::with_capacity(8);
    let mut paths: Vec<(Path, Background)> = Vec::with_capacity(10);

    // 1. Multi-stop diagonal hardcover board gradient
    let board_grad = oklab_linear_gradient(
        138.0,
        oklab_color_stop(c_dark, 1.0, 0.0),
        oklab_color_stop(c_mid, 1.0, 1.0),
    );
    quads.push(fill(bounds, board_grad));

    // Safe sequential bounding avoids f32::clamp(min > max) when 2.0 <= w < 2.5 (where w * 0.4 < 1.0)
    let spine_w = (w * 0.11).max(1.0).min(w * 0.4);
    let board_x = ox + spine_w;
    let board_w = (w - spine_w).max(0.5);
    let cx = board_x + board_w * 0.5;
    let cy = oy + h * 0.43;
    let min_dim = board_w.min(h);
    let phase_shift = ((spec.seed >> 11) & 0xFF) as f32 / 255.0 * TAU;

    // Soft ambient glow behind motif
    if let Some(glow) = build_circle_fill(cx, cy, min_dim * 0.36) {
        paths.push((glow, c_acc_a.alpha(0.16).into()));
    }

    // 2. 3D French-joint spine shading + foil bands
    quads.push(fill(
        Bounds::new(finite_pt(ox, oy), size(px(spine_w), px(h))),
        c_dark.alpha(0.55),
    ));
    let groove_w = (spine_w * 0.12).max(0.5).min(spine_w * 0.20);
    quads.push(fill(
        Bounds::new(
            finite_pt(ox + spine_w * 0.80, oy),
            size(px(groove_w), px(h)),
        ),
        gpui::black().alpha(0.45),
    ));
    let ridge_w = 1.2_f32.min(spine_w * 0.25).max(0.1);
    quads.push(fill(
        Bounds::new(
            finite_pt(ox + (spine_w - ridge_w).max(0.0), oy),
            size(px(ridge_w), px(h)),
        ),
        c_foil.alpha(0.45),
    ));
    if spine_w > 2.5 {
        for &band_y in &[oy + h * 0.10, oy + h * 0.90] {
            quads.push(fill(
                Bounds::new(
                    finite_pt(ox + 1.0, band_y),
                    size(px((spine_w - 2.0).max(0.5)), px(1.5_f32.min(h * 0.25))),
                ),
                c_foil.alpha(0.75),
            ));
        }
    }

    // 3. Double metallic foil border + corner diamond studs
    let pad = (min_dim * 0.075).clamp(1.0, 10.0);
    if board_w > pad * 2.0 + 1.0 && h > pad * 2.0 + 1.0 {
        quads.push(quad(
            Bounds::new(
                finite_pt(board_x + pad, oy + pad),
                size(px(board_w - pad * 2.0), px(h - pad * 2.0)),
            ),
            px(3.0),
            gpui::transparent_black(),
            px(1.1),
            c_foil.alpha(0.72),
            Default::default(),
        ));
    }
    let stud_r = (min_dim * 0.025).clamp(0.6, 3.0);
    let stud_off = pad + stud_r * 1.8;
    if board_w > stud_off * 2.0 && h > stud_off * 2.0 {
        for &(sx, sy) in &[
            (board_x + stud_off, oy + stud_off),
            (ox + w - stud_off, oy + stud_off),
            (board_x + stud_off, oy + h - stud_off),
            (ox + w - stud_off, oy + h - stud_off),
        ] {
            if let Some(d) = build_diamond_fill(sx, sy, stud_r, stud_r) {
                paths.push((d, c_foil.alpha(0.85).into()));
            }
        }
    }

    // 4. Motif vector illustration
    let sw = (min_dim * 0.018).clamp(0.8, 2.0);
    match spec.motif {
        CoverArtMotif::CelestialAstrolabe => {
            let r_outer = min_dim * 0.31;
            let r_mid = min_dim * 0.21;
            if let Some(p) = build_circle_stroke(cx, cy, r_outer, sw, None) {
                paths.push((p, c_foil.alpha(0.85).into()));
            }
            if let Some(p) =
                build_circle_stroke(cx, cy, r_mid, sw * 0.9, Some(&[px(3.5), px(2.5)]))
            {
                paths.push((p, c_acc_a.alpha(0.85).into()));
            }
            if let Some(star) = build_star4_fill(cx, cy, min_dim * 0.085, min_dim * 0.028) {
                paths.push((star, c_foil.into()));
            }
            let orb = phase_shift + 0.9;
            let sat_r = (min_dim * 0.032).max(1.0).min(min_dim * 0.18);
            if let Some(sat) = build_circle_fill(
                cx + orb.cos() * r_mid,
                cy + orb.sin() * r_mid,
                sat_r,
            ) {
                paths.push((sat, c_acc_b.into()));
            }
        }
        CoverArtMotif::BauhausChromaticArches => {
            let arch_r = min_dim * 0.27;
            let base_y = cy + min_dim * 0.20;
            for &(scale_f, col) in &[(1.0_f32, c_acc_a), (0.68, c_acc_b), (0.36, c_dark)] {
                let r = arch_r * scale_f;
                if r <= 0.2 {
                    continue;
                }
                let mut b = PathBuilder::fill();
                b.move_to(finite_pt(cx - r, base_y));
                b.arc_to(
                    finite_pt(r, r),
                    px(0.0),
                    false,
                    true,
                    finite_pt(cx + r, base_y),
                );
                b.close();
                if let Ok(p) = b.build() {
                    paths.push((p, col.alpha(0.90).into()));
                }
            }
            let sun_x = cx + min_dim * 0.13 * phase_shift.cos().signum();
            if let Some(sun) = build_circle_fill(sun_x, cy - min_dim * 0.18, min_dim * 0.085) {
                paths.push((sun, c_foil.into()));
            }
        }
        CoverArtMotif::BotanicalWaveContours => {
            let x0 = board_x + board_w * 0.16;
            let x1 = board_x + board_w * 0.84;
            for layer in 0..5 {
                let ly = cy - min_dim * 0.19 + layer as f32 * (min_dim * 0.09);
                let amp = min_dim * 0.055 * if layer % 2 == 0 { 1.0 } else { -1.0 };
                let mut b = round_stroke_builder(sw);
                b.move_to(finite_pt(x0, ly));
                b.cubic_bezier_to(
                    finite_pt(x1, ly),
                    finite_pt(x0 + (x1 - x0) * 0.33, ly + amp),
                    finite_pt(x0 + (x1 - x0) * 0.66, ly - amp),
                );
                if let Ok(p) = b.build() {
                    let stroke_col = if layer % 2 == 0 { c_acc_a } else { c_acc_b }.alpha(0.88);
                    paths.push((p, stroke_col.into()));
                }
            }
            let mut stem = round_stroke_builder(sw * 1.1);
            stem.move_to(finite_pt(cx, cy - min_dim * 0.25));
            stem.line_to(finite_pt(cx, cy + min_dim * 0.23));
            if let Ok(p) = stem.build() {
                paths.push((p, c_foil.into()));
            }
        }
        CoverArtMotif::PrismaticCrystalLattice => {
            let rx = min_dim * 0.26;
            let ry = min_dim * 0.32;
            if let Some(outer_fill) = build_diamond_fill(cx, cy, rx, ry) {
                paths.push((
                    outer_fill,
                    oklab_linear_gradient(
                        145.0,
                        oklab_color_stop(c_acc_a, 0.45, 0.0),
                        oklab_color_stop(c_acc_b, 0.45, 1.0),
                    ),
                ));
            }
            if rx > 0.2 && ry > 0.2 {
                let mut ribs = round_stroke_builder(sw);
                ribs.add_polygon(
                    &[
                        finite_pt(cx, cy - ry),
                        finite_pt(cx + rx, cy),
                        finite_pt(cx, cy + ry),
                        finite_pt(cx - rx, cy),
                    ],
                    true,
                );
                ribs.add_polygon(
                    &[
                        finite_pt(cx, cy - ry * 0.5),
                        finite_pt(cx + rx * 0.5, cy),
                        finite_pt(cx, cy + ry * 0.5),
                        finite_pt(cx - rx * 0.5, cy),
                    ],
                    true,
                );
                if let Ok(p) = ribs.build() {
                    paths.push((p, c_foil.alpha(0.90).into()));
                }
            }
        }
        CoverArtMotif::HorizonSoundscape => {
            if let Some(halo) = build_circle_fill(cx, cy - min_dim * 0.08, min_dim * 0.15) {
                paths.push((halo, c_acc_b.alpha(0.40).into()));
            }
            if let Some(sun) = build_circle_fill(cx, cy - min_dim * 0.08, min_dim * 0.10) {
                paths.push((sun, c_foil.alpha(0.92).into()));
            }
            let x0 = board_x + board_w * 0.15;
            let x1 = board_x + board_w * 0.85;
            let hy = cy + min_dim * 0.04;
            let bar_gap = (min_dim * 0.03).clamp(0.25, 2.5);
            let mut bars = round_stroke_builder(sw * 1.15);
            bars.move_to(finite_pt(x0, hy));
            bars.line_to(finite_pt(x1, hy));
            let amps: [f32; 7] = [0.28, 0.54, 0.82, 0.96, 0.76, 0.48, 0.24];
            for (i, a) in amps.iter().enumerate() {
                let bx = x0 + (x1 - x0) * ((i as f32 + 0.5) / amps.len() as f32);
                bars.move_to(finite_pt(bx, hy + bar_gap));
                bars.line_to(finite_pt(bx, hy + bar_gap + min_dim * 0.20 * a));
            }
            if let Ok(p) = bars.build() {
                paths.push((p, c_acc_a.alpha(0.92).into()));
            }
        }
    }

    Some(BookCoverDrawPlan {
        spine_w,
        board_x,
        board_w,
        quads,
        paths,
    })
}

fn paint_book_cover_spec(window: &mut Window, bounds: Bounds<Pixels>, spec: &CoverArtSpec) {
    let Some(plan) = build_book_cover_draw_plan(bounds, spec) else {
        return;
    };
    for q in plan.quads {
        window.paint_quad(q);
    }
    for (path, bg) in plan.paths {
        window.paint_path(path, bg);
    }
}

/// Animated 60fps Welcome Studio Hero Vector Sculpture:
/// an architectural 3D open book unfurling luminous multi-harmonic Bezier sound ribbons & orbital star rings.
pub fn render_welcome_sculpture_canvas(palette: ThemePalette, phase_secs: f32) -> AnyElement {
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let cx = ox + w * 0.5;
            let cy = oy + h * 0.52;
            let r = w.min(h) * 0.43;
            let t = safe_phase;

            // 1. Soft aurora halo discs + orbital astrolabe rings
            if let Some(glow_outer) = build_circle_fill(cx, cy - r * 0.08, r * 0.95) {
                window.paint_path(glow_outer, palette.aurora_a().alpha(0.14));
            }
            if let Some(glow_inner) = build_circle_fill(cx, cy - r * 0.12, r * 0.62) {
                window.paint_path(glow_inner, palette.aurora_b().alpha(0.14));
            }
            if let Some(ring1) = build_circle_stroke(cx, cy - r * 0.08, r * 0.88, 1.15, None) {
                window.paint_path(ring1, palette.foil_gold().alpha(0.38));
            }
            if let Some(ring2) = build_circle_stroke(
                cx,
                cy - r * 0.08,
                r * 0.68,
                1.0,
                Some(&[px(5.0), px(4.0)]),
            ) {
                window.paint_path(ring2, palette.accent().alpha(0.45));
            }

            // Orbiting star satellites
            for k in 0..3 {
                let ang = t * (0.65 + k as f32 * 0.18) + k as f32 * 2.1;
                let orbit_r = if k % 2 == 0 { r * 0.88 } else { r * 0.68 };
                let sx = cx + ang.cos() * orbit_r;
                let sy = (cy - r * 0.08) + ang.sin() * orbit_r;
                if let Some(star) = build_star4_fill(sx, sy, 5.2, 1.9) {
                    window.paint_path(
                        star,
                        if k == 0 {
                            palette.foil_gold()
                        } else {
                            palette.accent()
                        },
                    );
                }
            }

            // 2. Unfurling luminous multi-harmonic cubic-Bezier sound ribbons rising from book spine
            let spine_x = cx;
            let spine_top_y = cy + r * 0.12;
            let spine_bot_y = cy + r * 0.62;

            let ribbon_configs: [(f32, f32, Rgba, Rgba, f32); 3] = [
                (-1.0, 0.0, palette.accent(), palette.aurora_b(), 2.4),
                (1.0, 1.6, palette.accent_secondary(), palette.foil_gold(), 2.2),
                (0.35, 3.1, palette.foil_gold(), palette.aurora_c(), 1.7),
            ];
            for (dir, ph_off, col_start, col_end, stroke_w) in ribbon_configs {
                let sway1 = (t * 2.1 + ph_off).sin() * (r * 0.36);
                let sway2 = (t * 1.6 + ph_off + 1.3).cos() * (r * 0.44);
                let tip_x = cx + dir * r * 0.42 + sway2 * 0.45;
                let tip_y = cy - r * 0.78 + (t * 1.8 + ph_off).sin() * 5.0;

                let mut rib = round_stroke_builder(stroke_w);
                rib.move_to(finite_pt(spine_x, spine_top_y + 6.0));
                rib.cubic_bezier_to(
                    finite_pt(tip_x, tip_y),
                    finite_pt(cx + dir * r * 0.48 + sway1, cy - r * 0.18),
                    finite_pt(cx - dir * r * 0.24 + sway2, cy - r * 0.54),
                );
                if let Ok(path) = rib.build() {
                    window.paint_path(
                        path,
                        oklab_linear_gradient(
                            0.0,
                            oklab_color_stop(col_end, 1.0, 0.0),
                            oklab_color_stop(col_start, 1.0, 1.0),
                        ),
                    );
                }
                if let Some(spark) = build_star4_fill(tip_x, tip_y, 4.4, 1.6) {
                    window.paint_path(spark, col_end);
                }
            }

            // 3. Architectural 3D-shaded open book spread at base
            let wing_w = r * 0.82;
            let page_lift = (t * 1.4).sin() * 2.2;

            // Left & right hardcover base boards
            for &side in &[-1.0_f32, 1.0_f32] {
                let mut board = PathBuilder::fill();
                board.move_to(finite_pt(spine_x, spine_top_y + 5.0));
                board.cubic_bezier_to(
                    finite_pt(spine_x + side * (wing_w + 5.0), spine_top_y + 1.0),
                    finite_pt(spine_x + side * wing_w * 0.35, spine_top_y - 5.0),
                    finite_pt(spine_x + side * wing_w * 0.72, spine_top_y - 3.0),
                );
                board.line_to(finite_pt(
                    spine_x + side * (wing_w + 9.0),
                    spine_bot_y + 2.0,
                ));
                board.cubic_bezier_to(
                    finite_pt(spine_x, spine_bot_y + 7.0),
                    finite_pt(spine_x + side * wing_w * 0.70, spine_bot_y - 2.0),
                    finite_pt(spine_x + side * wing_w * 0.32, spine_bot_y + 2.0),
                );
                board.close();
                if let Ok(p) = board.build() {
                    window.paint_path(p, palette.card_elevated());
                }
            }

            // Left & right curving illuminated pages + gilded text lines
            for &side in &[-1.0_f32, 1.0_f32] {
                let lift = if side < 0.0 { page_lift } else { -page_lift };
                let mut page = PathBuilder::fill();
                page.move_to(finite_pt(spine_x, spine_top_y));
                page.cubic_bezier_to(
                    finite_pt(spine_x + side * wing_w, spine_top_y - 7.0 + lift),
                    finite_pt(spine_x + side * wing_w * 0.32, spine_top_y - 14.0),
                    finite_pt(spine_x + side * wing_w * 0.68, spine_top_y - 12.0 + lift),
                );
                page.line_to(finite_pt(
                    spine_x + side * (wing_w + 3.0),
                    spine_bot_y - 4.0 + lift,
                ));
                page.cubic_bezier_to(
                    finite_pt(spine_x, spine_bot_y + 2.0),
                    finite_pt(spine_x + side * wing_w * 0.68, spine_bot_y - 10.0 + lift),
                    finite_pt(spine_x + side * wing_w * 0.32, spine_bot_y - 6.0),
                );
                page.close();

                if let Ok(p) = page.build() {
                    let grad = oklab_linear_gradient(
                        if side < 0.0 { 90.0 } else { 270.0 },
                        oklab_color_stop(palette.card(), 1.0, 0.1),
                        oklab_color_stop(palette.active_sentence_bg(), 1.0, 0.98),
                    );
                    window.paint_path(p, grad);
                }

                // Crisp page border + miniature curved manuscript lines
                let mut outline = round_stroke_builder(1.3);
                outline.move_to(finite_pt(spine_x, spine_top_y));
                outline.cubic_bezier_to(
                    finite_pt(spine_x + side * wing_w, spine_top_y - 7.0 + lift),
                    finite_pt(spine_x + side * wing_w * 0.32, spine_top_y - 14.0),
                    finite_pt(spine_x + side * wing_w * 0.68, spine_top_y - 12.0 + lift),
                );
                outline.line_to(finite_pt(
                    spine_x + side * (wing_w + 3.0),
                    spine_bot_y - 4.0 + lift,
                ));
                outline.cubic_bezier_to(
                    finite_pt(spine_x, spine_bot_y + 2.0),
                    finite_pt(spine_x + side * wing_w * 0.68, spine_bot_y - 10.0 + lift),
                    finite_pt(spine_x + side * wing_w * 0.32, spine_bot_y - 6.0),
                );
                if let Ok(p) = outline.build() {
                    window.paint_path(p, palette.accent().alpha(0.75));
                }

                let mut rules = round_stroke_builder(1.15);
                for row in 0..3 {
                    let ry = spine_top_y + 8.0 + row as f32 * ((spine_bot_y - spine_top_y) * 0.25);
                    rules.move_to(finite_pt(spine_x + side * wing_w * 0.16, ry - 2.0));
                    rules.quadratic_line_hint(
                        finite_pt(spine_x + side * wing_w * 0.48, ry - 7.0 + lift * 0.5),
                        finite_pt(spine_x + side * wing_w * 0.80, ry - 4.0 + lift),
                    );
                }
                if let Ok(p) = rules.build() {
                    window.paint_path(p, palette.foil_gold().alpha(0.62));
                }
            }

            // Glowing spine axis
            let mut spine = round_stroke_builder(2.4);
            spine.move_to(finite_pt(spine_x, spine_top_y - 1.0));
            spine.line_to(finite_pt(spine_x, spine_bot_y + 4.0));
            if let Ok(p) = spine.build() {
                window.paint_path(p, palette.foil_gold());
            }
        },
    )
    .w(px(184.0))
    .h(px(132.0))
    .into_any_element()
}

trait QuadraticHintExt {
    fn quadratic_line_hint(&mut self, ctrl: Point<Pixels>, to: Point<Pixels>);
}

impl QuadraticHintExt for PathBuilder {
    fn quadratic_line_hint(&mut self, ctrl: Point<Pixels>, to: Point<Pixels>) {
        self.curve_to(to, ctrl);
    }
}

/// Computes deterministic syllabic prosody energy (`0.25..=1.0`) from the active sentence text & playback time.
pub fn prosody_energy_at(text: &str, phase_secs: f32, speed: f32) -> f32 {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return 0.45;
    }
    let bytes = trimmed.as_bytes();
    let safe_speed = sanitize_f32(speed, 1.0).clamp(0.5, 2.0);
    let safe_phase = sanitize_f32(phase_secs, 0.0).max(0.0);
    let syllable_rate = (4.4 * safe_speed).max(2.0);
    let cycle_len = bytes.len() as f32;
    let pos_f = sanitize_f32((safe_phase * syllable_rate) % cycle_len, 0.0).max(0.0);
    let idx0 = (pos_f.floor() as usize) % bytes.len();
    let idx1 = (idx0 + 1) % bytes.len();
    let frac = sanitize_f32(pos_f.fract(), 0.0).clamp(0.0, 1.0);

    let char_energy = |b: u8| -> f32 {
        match b.to_ascii_lowercase() {
            b'a' | b'e' | b'i' | b'o' | b'u' | b'y' => 0.96,
            b'm' | b'n' | b'l' | b'r' | b'w' => 0.74,
            b's' | b'f' | b'v' | b'z' | b'h' => 0.62,
            b'.' | b',' | b';' | b':' | b'!' | b'?' | b'-' => 0.28,
            b' ' => 0.36,
            _ => 0.56,
        }
    };

    let e0 = char_energy(bytes[idx0]);
    let e1 = char_energy(bytes[idx1]);
    let smooth = frac * frac * (3.0 - 2.0 * frac);
    sanitize_f32(e0 + (e1 - e0) * smooth, 0.45).clamp(0.25, 1.0)
}

/// Samples normalized dual-ribbon harmonic displacements (`-1.0..=1.0`) for the 60fps oscilloscope.
pub fn sample_oscilloscope_ribbons(
    status: PlaybackStatus,
    speed: f32,
    muted: bool,
    volume: f32,
    prosody_energy: f32,
    phase_secs: f32,
    sample_count: usize,
) -> (Vec<f32>, Vec<f32>) {
    let n = sample_count.max(5);
    let mut ribbon_a = Vec::with_capacity(n);
    let mut ribbon_b = Vec::with_capacity(n);

    let safe_vol = sanitize_f32(volume, 0.88).clamp(0.0, 1.0);
    let gain = if muted {
        0.08
    } else {
        (0.28 + safe_vol * 0.72).clamp(0.08, 1.0)
    };
    let spd = sanitize_f32(speed, 1.0).clamp(0.5, 2.0);
    let safe_energy = sanitize_f32(prosody_energy, 0.45).clamp(0.25, 1.0);
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);

    for i in 0..n {
        let u = i as f32 / (n - 1) as f32;
        // Raised-sine window clamped >= 0.0 tapers both ends cleanly to 0 at left/right bezel
        let sin_u = (u * PI).sin().max(0.0);
        let window_env = sin_u * sin_u.sqrt();

        let (ya, yb) = match status {
            PlaybackStatus::Speaking => {
                let omega = safe_phase * (4.8 * spd);
                let h1 = (u * TAU * 2.2 - omega).sin() * 0.56;
                let h2 = (u * TAU * 4.7 + omega * 1.32).sin() * 0.29;
                let h3 = (u * TAU * 7.5 - omega * 1.85).cos() * 0.15;

                let c1 = (u * TAU * 2.6 + omega * 0.94 + 1.1).sin() * 0.48;
                let c2 = (u * TAU * 5.3 - omega * 1.48).cos() * 0.30;

                let env = window_env * gain * safe_energy;
                (
                    sanitize_f32((h1 + h2 + h3) * env, 0.0).clamp(-1.0, 1.0),
                    sanitize_f32((c1 + c2) * env, 0.0).clamp(-1.0, 1.0),
                )
            }
            PlaybackStatus::Buffering => {
                let swirl = safe_phase * 3.4;
                let pulse = 0.42 + 0.25 * (safe_phase * 4.0 - u * PI * 2.0).sin();
                let a = (u * TAU * 1.5 - swirl).sin() * window_env * pulse;
                let b = (u * TAU * 1.5 - swirl + PI * 0.65).sin() * window_env * pulse * 0.85;
                (
                    sanitize_f32(a, 0.0).clamp(-1.0, 1.0),
                    sanitize_f32(b, 0.0).clamp(-1.0, 1.0),
                )
            }
            PlaybackStatus::Paused => {
                let breath = (safe_phase * 1.3).sin() * 0.14 * window_env;
                let counter = (safe_phase * 1.3 + 1.4).sin() * 0.09 * window_env;
                (
                    sanitize_f32(breath, 0.0).clamp(-1.0, 1.0),
                    sanitize_f32(counter, 0.0).clamp(-1.0, 1.0),
                )
            }
            PlaybackStatus::Stopped => {
                let calm = (u * PI * 2.0 + safe_phase * 0.85).sin() * 0.06 * window_env;
                let echo = (u * PI * 2.0 - safe_phase * 0.70).cos() * 0.04 * window_env;
                (
                    sanitize_f32(calm, 0.0).clamp(-1.0, 1.0),
                    sanitize_f32(echo, 0.0).clamp(-1.0, 1.0),
                )
            }
        };

        ribbon_a.push(ya);
        ribbon_b.push(yb);
    }

    (ribbon_a, ribbon_b)
}

/// Live 60fps Dual-Ribbon Harmonic Oscilloscope & Spectrum Visualizer embedded inside the Transport Deck.
pub fn render_oscilloscope_canvas(
    palette: ThemePalette,
    status: PlaybackStatus,
    speed: f32,
    volume: f32,
    muted: bool,
    active_text: &str,
    phase_secs: f32,
) -> AnyElement {
    let prosody = prosody_energy_at(active_text, phase_secs, speed);
    let (rib_a, rib_b) =
        sample_oscilloscope_ribbons(status, speed, muted, volume, prosody, phase_secs, 33);

    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let mid_y = oy + h * 0.5;
            let amp_px = h * 0.40;

            // 1. Tinted glass scope chamber + horizon graticule filament
            window.paint_quad(quad(
                bounds,
                px(8.0),
                palette.canvas().alpha(if palette.theme.is_daylight() { 0.75 } else { 0.65 }),
                px(1.0),
                palette.border(),
                Default::default(),
            ));

            let pad_x = (w * 0.04).min(8.0);
            let span_w = (w - pad_x * 2.0).max(1.0);
            let mut horizon = round_stroke_builder(0.9);
            horizon.move_to(finite_pt(ox + pad_x, mid_y));
            horizon.line_to(finite_pt(ox + pad_x + span_w, mid_y));
            if let Ok(p) = horizon.build() {
                window.paint_path(p, palette.border().alpha(0.65));
            }

            // 2. Frequency aura vertical spectrum bars behind the harmonic ribbons
            let bar_count = 16usize;
            let bar_w = (span_w / (bar_count as f32 * 1.6)).clamp(0.8, 3.0);
            for b_idx in 0..bar_count {
                let sample_i = (b_idx * (rib_a.len() - 1)) / (bar_count - 1);
                let energy = (rib_a[sample_i].abs() + rib_b[sample_i].abs()) * 0.55;
                let bh = (energy * h * 0.78).max(1.0).min(h);
                let bx = ox + pad_x + span_w * ((b_idx as f32 + 0.5) / bar_count as f32);
                window.paint_quad(quad(
                    Bounds::new(
                        finite_pt(bx - bar_w * 0.5, mid_y - bh * 0.5),
                        size(px(bar_w), px(bh)),
                    ),
                    px(bar_w * 0.5),
                    palette.aurora_b().alpha(0.24),
                    px(0.0),
                    gpui::transparent_black(),
                    Default::default(),
                ));
            }

            // 3. Translucent filled harmonic envelope between Ribbon A & Ribbon B
            let n = rib_a.len();
            let mut env_fill = PathBuilder::fill();
            for (i, &va) in rib_a.iter().enumerate() {
                let x = ox + pad_x + span_w * (i as f32 / (n - 1) as f32);
                let y = mid_y - va * amp_px;
                if i == 0 {
                    env_fill.move_to(finite_pt(x, y));
                } else {
                    env_fill.line_to(finite_pt(x, y));
                }
            }
            for (i, &vb) in rib_b.iter().enumerate().rev() {
                let x = ox + pad_x + span_w * (i as f32 / (n - 1) as f32);
                let y = mid_y - vb * amp_px;
                env_fill.line_to(finite_pt(x, y));
            }
            env_fill.close();
            if let Ok(fill_path) = env_fill.build() {
                window.paint_path(fill_path, palette.aurora_ribbon_gradient(0.32, 0.24));
            }

            // 4. Dual smooth quadratic/cubic Bezier ribbons + foil reflection filament
            let build_smooth_wave = |samples: &[f32], scale_y: f32, stroke_w: f32| -> Option<Path> {
                let mut builder = round_stroke_builder(stroke_w);
                let pts: Vec<(f32, f32)> = samples
                    .iter()
                    .enumerate()
                    .map(|(i, &v)| {
                        (
                            ox + pad_x + span_w * (i as f32 / (samples.len() - 1) as f32),
                            mid_y - v * amp_px * scale_y,
                        )
                    })
                    .collect();
                builder.move_to(finite_pt(pts[0].0, pts[0].1));
                for w_idx in 0..(pts.len() - 1) {
                    let curr = pts[w_idx];
                    let next = pts[w_idx + 1];
                    let mx = (curr.0 + next.0) * 0.5;
                    let my = (curr.1 + next.1) * 0.5;
                    builder.curve_to(finite_pt(mx, my), finite_pt(curr.0, curr.1));
                }
                if let Some(&last) = pts.last() {
                    builder.line_to(finite_pt(last.0, last.1));
                }
                builder.build().ok()
            };

            if let Some(refl) = build_smooth_wave(&rib_a, -0.45, 1.0) {
                window.paint_path(refl, palette.foil_gold().alpha(0.35));
            }
            if let Some(wave_b) = build_smooth_wave(&rib_b, 0.88, 1.6) {
                window.paint_path(wave_b, palette.accent_secondary().alpha(0.88));
            }
            if let Some(wave_a) = build_smooth_wave(&rib_a, 1.0, 2.1) {
                window.paint_path(wave_a, palette.accent_gradient());
            }
        },
    )
    .w(px(210.0))
    .h(px(34.0))
    .into_any_element()
}

/// Ornamental Chapter Crest & Filigree Header drawn above each chapter/page in the reading workspace.
pub fn render_chapter_crest_canvas(
    palette: ThemePalette,
    section_index: usize,
    phase_secs: f32,
) -> AnyElement {
    let crest_variant = section_index % 3;
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let cx = ox + w * 0.5;
            let cy = oy + h * 0.5;
            let wing = (w * 0.34).min(180.0);

            // Symmetric Bezier filigree wings
            if wing > 28.0 {
                for &dir in &[-1.0_f32, 1.0_f32] {
                    let mut b = round_stroke_builder(1.2);
                    b.move_to(finite_pt(cx + dir * 24.0, cy));
                    b.cubic_bezier_to(
                        finite_pt(cx + dir * wing, cy),
                        finite_pt(cx + dir * (24.0 + wing * 0.28), cy - 7.5),
                        finite_pt(cx + dir * (24.0 + wing * 0.62), cy + 5.5),
                    );
                    if let Ok(p) = b.build() {
                        window.paint_path(p, palette.foil_gold().alpha(0.65));
                    }

                    let outer_x = (wing + 18.0).min(w * 0.48);
                    if outer_x > 32.0 {
                        let mut sub = round_stroke_builder(0.95);
                        sub.move_to(finite_pt(cx + dir * 32.0, cy));
                        sub.line_to(finite_pt(cx + dir * outer_x, cy));
                        if let Ok(p) = sub.build() {
                            window.paint_path(p, palette.border());
                        }

                        if let Some(stud) = build_diamond_fill(cx + dir * outer_x, cy, 3.0, 3.0) {
                            window.paint_path(stud, palette.accent());
                        }
                    }
                }
            }

            // Central astrolabe crest medallion
            let med_r = (h.min(w) * 0.44).min(11.0);
            let pulse = 1.0 + (safe_phase * 1.4).sin() * 0.06;
            if let Some(ring) = build_circle_stroke(cx, cy, med_r * pulse, 1.15, None) {
                window.paint_path(ring, palette.foil_gold().alpha(0.75));
            }
            let inner_scale = (med_r / 11.0).clamp(0.2, 1.0);
            match crest_variant {
                0 => {
                    if let Some(star) =
                        build_star4_fill(cx, cy, 7.2 * inner_scale, 2.5 * inner_scale)
                    {
                        window.paint_path(star, palette.accent());
                    }
                }
                1 => {
                    if let Some(d) =
                        build_diamond_fill(cx, cy, 6.2 * inner_scale, 6.2 * inner_scale)
                    {
                        window.paint_path(d, palette.accent_secondary());
                    }
                    if let Some(core) = build_circle_fill(cx, cy, 2.4 * inner_scale) {
                        window.paint_path(core, palette.foil_gold());
                    }
                }
                _ => {
                    if let Some(star) =
                        build_star4_fill(cx, cy, 7.0 * inner_scale, 2.6 * inner_scale)
                    {
                        window.paint_path(star, palette.foil_gold());
                    }
                }
            }
        },
    )
    .w_full()
    .h(px(26.0))
    .into_any_element()
}

/// Ornamental filigree tailpiece divider drawn at the end of each chapter/page.
pub fn render_filigree_divider_canvas(palette: ThemePalette) -> AnyElement {
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let cy = oy + h * 0.5;
            let cx = ox + w * 0.5;
            let span = (w * 0.24).min(140.0);

            if span > 16.0 {
                let mut line = round_stroke_builder(1.0);
                line.move_to(finite_pt(cx - span, cy));
                line.line_to(finite_pt(cx - 14.0, cy));
                line.move_to(finite_pt(cx + 14.0, cy));
                line.line_to(finite_pt(cx + span, cy));
                if let Ok(p) = line.build() {
                    window.paint_path(p, palette.border());
                }
            }

            if w >= 24.0 {
                for &(dx, r) in &[(-8.0_f32, 2.4_f32), (0.0, 4.2), (8.0, 2.4)] {
                    if let Some(d) = build_diamond_fill(cx + dx, cy, r, r) {
                        window.paint_path(
                            d,
                            if dx == 0.0 {
                                palette.foil_gold()
                            } else {
                                palette.accent().alpha(0.75)
                            },
                        );
                    }
                }
            } else if let Some(d) = build_diamond_fill(cx, cy, (w.min(h) * 0.3).min(4.2), (w.min(h) * 0.3).min(4.2)) {
                window.paint_path(d, palette.foil_gold());
            }
        },
    )
    .w_full()
    .h(px(22.0))
    .into_any_element()
}

/// Circular arc radial progress gauge rendered with `PathBuilder::arc_to` + centered percentage label.
pub fn render_radial_progress(
    progress: f32,
    diameter_px: f32,
    palette: &ThemePalette,
) -> AnyElement {
    let clamped = sanitize_f32(progress, 0.0).clamp(0.0, 1.0);
    let safe_diameter = sanitize_f32(diameter_px, 34.0).max(0.0);
    let pct = (clamped * 100.0).round() as usize;
    let pal = *palette;

    div()
        .relative()
        .size(px(safe_diameter))
        .flex()
        .items_center()
        .justify_center()
        .child(
            canvas(
                move |_, _, _| {},
                move |bounds, _, window, _| {
                    let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                        return;
                    };
                    let cx = ox + w * 0.5;
                    let cy = oy + h * 0.5;
                    let sw = (w.min(h) * 0.10).clamp(0.8, 4.2);
                    let radius = w.min(h) * 0.5 - sw;
                    if radius <= 0.5 {
                        return;
                    }

                    if let Some(track) = build_circle_stroke(cx, cy, radius, sw, None) {
                        window.paint_path(track, pal.border().alpha(0.65));
                    }

                    let sweep = (clamped.max(0.04)) * TAU;
                    let start = -PI * 0.5;
                    if let Some(arc) = build_arc_stroke(cx, cy, radius, start, sweep, sw) {
                        window.paint_path(arc, pal.accent_gradient());
                    }

                    let tip_ang = start + sweep;
                    if let Some(jewel) = build_circle_fill(
                        cx + tip_ang.cos() * radius,
                        cy + tip_ang.sin() * radius,
                        sw * 0.72,
                    ) {
                        window.paint_path(jewel, pal.foil_gold());
                    }
                },
            )
            .size_full(),
        )
        .child(
            div()
                .absolute()
                .inset_0()
                .flex()
                .items_center()
                .justify_center()
                .text_size(px((safe_diameter * 0.25).clamp(8.5, 12.0)))
                .text_color(pal.text_primary())
                .child(format!("{pct}%")),
        )
        .into_any_element()
}

/// Custom vector empty-state illustrations for Bookmarks, Search Studio, and Library.
pub fn render_empty_illustration_canvas(
    kind: EmptySceneKind,
    palette: ThemePalette,
    phase_secs: f32,
) -> AnyElement {
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let cx = ox + w * 0.5;
            let cy = oy + h * 0.5;
            let r = w.min(h) * 0.38;
            let float_y = (safe_phase * 1.5).sin() * (r * 0.10).min(3.0);

            if let Some(halo) = build_circle_fill(cx, cy, r * 0.95) {
                window.paint_path(halo, palette.aurora_a().alpha(0.12));
            }
            if let Some(orbit) =
                build_circle_stroke(cx, cy, r * 0.88, 1.0, Some(&[px(4.0), px(4.0)]))
            {
                window.paint_path(orbit, palette.border());
            }

            match kind {
                EmptySceneKind::Bookmarks => {
                    // Floating swallowtail silk ribbon + constellation stars
                    let rx = cx;
                    let ry = cy + float_y;
                    let rw = r * 0.36;
                    let rh = r * 0.62;
                    let mut ribbon = PathBuilder::fill();
                    ribbon.move_to(finite_pt(rx - rw, ry - rh));
                    ribbon.cubic_bezier_to(
                        finite_pt(rx + rw, ry - rh + 2.0),
                        finite_pt(rx - rw * 0.3, ry - rh - 4.0),
                        finite_pt(rx + rw * 0.4, ry - rh + 4.0),
                    );
                    ribbon.line_to(finite_pt(rx + rw, ry + rh));
                    ribbon.line_to(finite_pt(rx, ry + rh * 0.52));
                    ribbon.line_to(finite_pt(rx - rw, ry + rh));
                    ribbon.close();
                    if let Ok(p) = ribbon.build() {
                        window.paint_path(p, palette.accent_gradient());
                    }

                    // Constellation links & stars
                    let stars = [
                        (cx - r * 0.65, cy - r * 0.35, 4.5),
                        (cx + r * 0.62, cy - r * 0.44, 5.2),
                        (cx + r * 0.56, cy + r * 0.36, 4.0),
                        (cx - r * 0.58, cy + r * 0.32, 3.8),
                    ];
                    let mut links = round_stroke_builder(0.85);
                    links.move_to(finite_pt(stars[0].0, stars[0].1));
                    links.line_to(finite_pt(cx, ry - rh));
                    links.line_to(finite_pt(stars[1].0, stars[1].1));
                    if let Ok(p) = links.build() {
                        window.paint_path(p, palette.foil_gold().alpha(0.45));
                    }
                    for (sx, sy, sr) in stars {
                        if let Some(st) = build_star4_fill(sx, sy, sr, sr * 0.36) {
                            window.paint_path(st, palette.foil_gold());
                        }
                    }
                }

                EmptySceneKind::Search => {
                    // Prismatic magnifying lens refracting 3 spectrum beams across manuscript lines
                    let lx = cx - r * 0.16;
                    let ly = cy - r * 0.06 + float_y * 0.6;
                    let lens_r = r * 0.44;

                    let beams: [(f32, Rgba); 3] = [
                        (-0.34, palette.aurora_a()),
                        (0.0, palette.aurora_b()),
                        (0.34, palette.foil_gold()),
                    ];
                    for (ang_off, col) in beams {
                        let mut beam = round_stroke_builder(2.0);
                        beam.move_to(finite_pt(lx + lens_r * 0.7, ly));
                        beam.line_to(finite_pt(cx + r * 0.85, ly + ang_off * r * 0.95));
                        if let Ok(p) = beam.build() {
                            window.paint_path(p, col.alpha(0.78));
                        }
                    }

                    if let Some(glass) = build_circle_fill(lx, ly, lens_r) {
                        window.paint_path(glass, palette.card_elevated().alpha(0.85));
                    }
                    if let Some(rim) = build_circle_stroke(lx, ly, lens_r, 2.2, None) {
                        window.paint_path(rim, palette.accent());
                    }
                    let mut handle = round_stroke_builder(3.0);
                    handle.move_to(finite_pt(lx - lens_r * 0.72, ly + lens_r * 0.72));
                    handle.line_to(finite_pt(lx - lens_r * 1.32, ly + lens_r * 1.32));
                    if let Ok(p) = handle.build() {
                        window.paint_path(p, palette.foil_gold());
                    }
                }

                EmptySceneKind::Library => {
                    // Floating hardcover folios above an architectural shelf plinth
                    let shelf_y = cy + r * 0.48;
                    let mut plinth = round_stroke_builder(2.0);
                    plinth.move_to(finite_pt(cx - r * 0.78, shelf_y));
                    plinth.line_to(finite_pt(cx + r * 0.78, shelf_y));
                    if let Ok(p) = plinth.build() {
                        window.paint_path(p, palette.foil_gold().alpha(0.80));
                    }

                    let books: [(f32, f32, f32, Rgba); 3] = [
                        (-r * 0.36, r * 0.24, r * 0.72, palette.aurora_a()),
                        (-r * 0.06, r * 0.26, r * 0.84, palette.accent()),
                        (r * 0.26, r * 0.24, r * 0.66, palette.accent_secondary()),
                    ];
                    for (bx_off, bw, bh, col) in books {
                        window.paint_quad(quad(
                            Bounds::new(
                                finite_pt(cx + bx_off, shelf_y - bh - 4.0 + float_y * 0.5),
                                size(px(bw.max(0.5)), px(bh.max(0.5))),
                            ),
                            px(3.0),
                            col.alpha(0.82),
                            px(1.0),
                            palette.foil_gold().alpha(0.75),
                            Default::default(),
                        ));
                    }
                }
            }
        },
    )
    .w_full()
    .h(px(96.0))
    .into_any_element()
}

/// Renders a faceted multi-tone diagonal-gradient Palette Gem swatch for the header strip & gallery.
pub fn render_palette_gem_swatch(theme: ReaderTheme, active: bool, size_px: f32) -> AnyElement {
    let pal = theme.palette();
    let safe_size = sanitize_f32(size_px, 16.0).max(0.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let cx = ox + w * 0.5;
            let cy = oy + h * 0.5;
            let r = w.min(h) * 0.44;

            if active
                && let Some(ring) = build_circle_stroke(cx, cy, r + 1.8, 1.6, None)
            {
                window.paint_path(ring, pal.accent());
            }

            // Outer canvas bezel circle
            if let Some(bezel) = build_circle_fill(cx, cy, r) {
                window.paint_path(bezel, pal.canvas());
            }

            // Faceted octagonal gem filled with diagonal accent -> accent_secondary gradient
            let gr = r * 0.78;
            if gr > 0.2 {
                let mut gem = PathBuilder::fill();
                for i in 0..8 {
                    let ang = (i as f32 / 8.0) * TAU + PI * 0.125;
                    let pt = finite_pt(cx + ang.cos() * gr, cy + ang.sin() * gr);
                    if i == 0 {
                        gem.move_to(pt);
                    } else {
                        gem.line_to(pt);
                    }
                }
                gem.close();
                if let Ok(path) = gem.build() {
                    window.paint_path(path, pal.accent_gradient());
                }
            }

            // Crown foil highlight facet
            if let Some(crown) = build_diamond_fill(cx, cy - gr * 0.25, gr * 0.34, gr * 0.24) {
                window.paint_path(crown, pal.foil_gold().alpha(0.85));
            }
            if let Some(rim) = build_circle_stroke(cx, cy, r, 1.0, None) {
                window.paint_path(
                    rim,
                    if active {
                        pal.foil_gold()
                    } else {
                        pal.border()
                    },
                );
            }
        },
    )
    .size(px(safe_size))
    .into_any_element()
}

/// Miniature illustrated preview canvas inside each of the 8 Palette Studio Gallery cards.
pub fn render_palette_preview_canvas(theme: ReaderTheme, phase_secs: f32) -> AnyElement {
    let pal = theme.palette();
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };

            // 1. Canvas ground
            window.paint_quad(quad(
                bounds,
                px(7.0),
                pal.canvas(),
                px(1.0),
                pal.border(),
                Default::default(),
            ));

            // 2. Mini aurora wave ribbon across top half
            let wave_y = oy + h * 0.38;
            let sway = (safe_phase * 1.4 + theme.as_id().len() as f32).sin() * (h * 0.10).min(6.0);
            if w > 4.0 && h > 4.0 {
                let mut aurora = PathBuilder::fill();
                aurora.move_to(finite_pt(ox + 2.0, wave_y));
                aurora.cubic_bezier_to(
                    finite_pt(ox + w - 2.0, wave_y - 4.0_f32.min(h * 0.1)),
                    finite_pt(ox + w * 0.35, wave_y - 14.0_f32.min(h * 0.24) + sway),
                    finite_pt(ox + w * 0.68, wave_y + 10.0_f32.min(h * 0.18) - sway),
                );
                aurora.line_to(finite_pt(ox + w - 2.0, oy + 2.0));
                aurora.line_to(finite_pt(ox + 2.0, oy + 2.0));
                aurora.close();
                if let Ok(p) = aurora.build() {
                    window.paint_path(p, pal.aurora_ribbon_gradient(0.38, 0.26));
                }
            }

            // 3. Mini astrolabe ring & star on right
            let acx = ox + w * 0.80;
            let acy = oy + h * 0.34;
            let ring_r = (w.min(h) * 0.20).min(12.0);
            if let Some(ring) = build_circle_stroke(acx, acy, ring_r, 1.0, None) {
                window.paint_path(ring, pal.foil_gold().alpha(0.75));
            }
            if let Some(star) =
                build_star4_fill(acx, acy, (ring_r * 0.42).min(5.0), (ring_r * 0.15).min(1.8))
            {
                window.paint_path(star, pal.foil_gold());
            }

            // 4. Mini editorial card with active sentence highlight bar
            if w >= 20.0 && h >= 16.0 {
                let pad_left = (w * 0.05).min(8.0);
                let card_bounds = Bounds::new(
                    finite_pt(ox + pad_left, oy + h * 0.44),
                    size(px((w * 0.60).max(2.0)), px((h * 0.44).max(2.0))),
                );
                window.paint_quad(quad(
                    card_bounds,
                    px(4.0),
                    pal.card(),
                    px(1.0),
                    pal.border(),
                    Default::default(),
                ));
                // Active sentence highlight pill inside mini card
                let hl_y = oy + h * 0.50;
                let hl_h = (h * 0.13).clamp(1.5, 8.0);
                let inner_x = ox + pad_left + (w * 0.025).min(4.0);
                window.paint_quad(fill(
                    Bounds::new(
                        finite_pt(inner_x, hl_y),
                        size(px((w * 0.50).max(2.0)), px(hl_h)),
                    ),
                    pal.active_sentence_bg(),
                ));
                window.paint_quad(fill(
                    Bounds::new(finite_pt(inner_x, hl_y), size(px(2.5_f32.min(w * 0.1)), px(hl_h))),
                    pal.active_sentence_bar(),
                ));
                // Muted body text line
                window.paint_quad(fill(
                    Bounds::new(
                        finite_pt(inner_x, hl_y + hl_h + (h * 0.055).min(3.5)),
                        size(px((w * 0.38).max(2.0)), px((h * 0.05).clamp(1.0, 3.0))),
                    ),
                    pal.text_muted().alpha(0.65),
                ));
            }
        },
    )
    .w_full()
    .h(px(62.0))
    .into_any_element()
}
