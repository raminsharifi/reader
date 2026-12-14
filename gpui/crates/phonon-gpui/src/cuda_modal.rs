use std::sync::Arc;

use anyhow::Result;
use gpui::{AnyElement, Bounds, PathBuilder, canvas, fill, prelude::*, px, quad, size};

use crate::backend::{ComputeMode, CudaConnectStep, ReaderBackendHandle};
use crate::graphics::{
    build_circle_fill, build_circle_stroke, build_diamond_fill, build_star4_fill, finite_pt,
    round_stroke_builder, valid_canvas_rect,
};
use crate::theme::{ThemePalette, sanitize_alpha, sanitize_f32};

#[derive(Debug, Clone)]
pub struct CudaModalController {
    pub is_macos: bool,
    pub cuda_prompt_answered: bool,
    pub is_open: bool,
    pub address_input: String,
    pub last_error: Option<String>,
}

impl CudaModalController {
    pub fn new(is_macos: bool) -> Self {
        Self::with_prompt_dismissed(is_macos, false)
    }

    pub fn with_prompt_dismissed(is_macos: bool, prompt_dismissed: bool) -> Self {
        Self {
            is_macos,
            cuda_prompt_answered: prompt_dismissed,
            is_open: false,
            address_input: String::new(),
            last_error: None,
        }
    }

    pub fn for_host_platform() -> Self {
        Self::new(cfg!(target_os = "macos"))
    }

    /// Triggered once interactive workspace becomes visible (after launch intro completes or is bypassed).
    /// On macOS, automatically asks whether the user has access to a CUDA machine on first run.
    pub fn maybe_prompt_on_first_interactive_frame(&mut self) -> bool {
        if self.is_macos && !self.cuda_prompt_answered && !self.is_open {
            self.is_open = true;
            return true;
        }
        false
    }

    pub fn open_modal(&mut self) {
        self.is_open = true;
        self.last_error = None;
    }

    pub fn close_modal(&mut self) {
        self.is_open = false;
        self.cuda_prompt_answered = true;
        self.last_error = None;
    }

    pub fn dismiss_modal(&mut self, backend: &Arc<dyn ReaderBackendHandle>) -> Result<()> {
        self.close_modal();
        backend.set_cuda_prompt_dismissed(true)
    }

    pub fn set_address_input(&mut self, value: impl Into<String>) {
        self.address_input = value.into();
    }

    /// Path 2: "No CUDA — Use This Mac's Hardware" (or local hardware on Linux).
    pub fn choose_local_hardware(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.select_local_hardware()?;
        self.cuda_prompt_answered = true;
        self.is_open = false;
        self.last_error = None;
        Ok(mode)
    }

    /// Path 1: "Connect Remote CUDA Machine (VS Code Server-style SSH or URL)".
    pub fn start_remote_connection(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        match backend.begin_remote_cuda_connect(&self.address_input) {
            Ok(mode) => {
                self.cuda_prompt_answered = true;
                self.last_error = None;
                Ok(mode)
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
                Err(err)
            }
        }
    }

    /// Advances an in-flight 4-step remote SSH / CUDA verification / ephemeral server / tunnel connection.
    pub fn poll_connection_step(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.advance_remote_cuda_connect()?;
        if let ComputeMode::ConnectionFailed { error, .. } = &mode {
            self.last_error = Some(error.clone());
        }
        Ok(mode)
    }

    /// Disconnects active SSH tunnel, cleans up the ephemeral server on the remote CUDA host,
    /// and restores local hardware inference.
    pub fn disconnect_and_cleanup(
        &mut self,
        backend: &Arc<dyn ReaderBackendHandle>,
    ) -> Result<ComputeMode> {
        let mode = backend.disconnect_and_cleanup_remote_cuda()?;
        self.cuda_prompt_answered = true;
        self.last_error = None;
        Ok(mode)
    }

    pub fn step_status(current: &ComputeMode, step: CudaConnectStep) -> StepVisualState {
        match current {
            ComputeMode::ConnectingRemote {
                step: active_step, ..
            } => {
                if step.number() < active_step.number() {
                    StepVisualState::Completed
                } else if step == *active_step {
                    StepVisualState::Active
                } else {
                    StepVisualState::Pending
                }
            }
            ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectedRemoteUrl { .. } => {
                StepVisualState::Completed
            }
            _ => StepVisualState::Pending,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StepVisualState {
    Pending,
    Active,
    Completed,
}

#[inline]
pub fn eval_cubic_bezier(p0: f32, c1: f32, c2: f32, p3: f32, u: f32) -> f32 {
    let p0 = sanitize_f32(p0, 0.0);
    let c1 = sanitize_f32(c1, p0);
    let c2 = sanitize_f32(c2, p0);
    let p3 = sanitize_f32(p3, p0);
    let t = sanitize_f32(u, 0.0).clamp(0.0, 1.0);
    let omt = 1.0 - t;
    let val = omt * omt * omt * p0
        + 3.0 * omt * omt * t * c1
        + 3.0 * omt * t * t * c2
        + t * t * t * p3;
    sanitize_f32(val, p0)
}

/// Returns normalized packet positions `(u in 0.0..=1.0, is_return_stream)` along the hardware tunnel.
pub fn topology_packet_positions(mode: &ComputeMode, phase_secs: f32) -> Vec<(f32, bool)> {
    let t = sanitize_f32(phase_secs, 0.0).clamp(0.0, 86_400.0);
    let unit = |v: f32| sanitize_f32(v, 0.0).clamp(0.0, 1.0);
    match mode {
        ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectedRemoteUrl { .. } => {
            let mut packets = Vec::with_capacity(6);
            for i in 0..3 {
                let u_fwd = unit((t * 0.62 + i as f32 / 3.0).fract());
                packets.push((u_fwd, false));
                let u_ret = unit(1.0 - (t * 0.54 + i as f32 / 3.0 + 0.17).fract());
                packets.push((u_ret, true));
            }
            packets
        }
        ComputeMode::ConnectingRemote { step, .. } => {
            let cap = unit(f32::from(step.number()) / 4.0);
            (0..3)
                .map(|i| (unit(((t * 0.75 + i as f32 * 0.33).fract()) * cap), false))
                .collect()
        }
        ComputeMode::LocalHardware { .. } => {
            vec![
                (unit((t * 0.35).fract()), false),
                (unit(1.0 - (t * 0.35 + 0.5).fract()), true),
            ]
        }
        ComputeMode::ConnectionFailed { .. } => vec![(0.5, false)],
    }
}

/// Animated Hardware Topology Graphic:
/// Vector workstation node ⇄ encrypted Bezier tunnel arc with streaming glowing packet pulses ⇄
/// multi-core NVIDIA CUDA GPU prism (or glowing local Metal/Vulkan core when on Local Hardware).
pub fn render_cuda_topology_canvas(
    mode: &ComputeMode,
    palette: ThemePalette,
    phase_secs: f32,
) -> AnyElement {
    let mode_snapshot = mode.clone();
    let safe_phase = sanitize_f32(phase_secs, 0.0).clamp(-86_400.0, 86_400.0);
    let packets = topology_packet_positions(&mode_snapshot, safe_phase);

    canvas(
        move |_, _, _| {},
        move |bounds, _, window, _| {
            let Some((ox, oy, w, h)) = valid_canvas_rect(bounds) else {
                return;
            };
            let mid_y = oy + h * 0.54;

            // Backdrop chamber
            window.paint_quad(quad(
                bounds,
                px(10.0),
                palette.sidebar(),
                px(1.0),
                palette.border(),
                Default::default(),
            ));

            if w < 32.0 || h < 16.0 {
                return;
            }

            let is_remote = matches!(
                mode_snapshot,
                ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectedRemoteUrl { .. }
            );
            let is_connecting = mode_snapshot.is_connecting();
            let is_failed = matches!(mode_snapshot, ComputeMode::ConnectionFailed { .. });

            let scale_x = (w / 260.0).min(1.0);
            let scale_y = (h / 84.0).min(1.0);
            let node_scale = scale_x.min(scale_y);

            let left_cx = ox + 66.0 * scale_x;
            let right_cx = ox + w - 74.0 * scale_x;
            let arc_x0 = left_cx + 34.0 * node_scale;
            let arc_x1 = right_cx - 40.0 * node_scale;

            // 1. Left Workstation Node (laptop/studio display + keyboard plinth)
            if let Some(ws_halo) = build_circle_fill(left_cx, mid_y, 34.0 * node_scale) {
                window.paint_path(ws_halo, palette.accent().alpha(0.14));
            }
            let sw_w = 48.0 * node_scale;
            let sw_h = 30.0 * node_scale;
            let screen_bounds = Bounds::new(
                finite_pt(left_cx - sw_w * 0.5, mid_y - 20.0 * node_scale),
                size(px(sw_w.max(2.0)), px(sw_h.max(2.0))),
            );
            window.paint_quad(quad(
                screen_bounds,
                px(5.0 * node_scale),
                palette.card(),
                px((1.6 * node_scale).max(0.8)),
                palette.accent(),
                Default::default(),
            ));
            // Mini waveform bars inside workstation screen
            for b in 0..5 {
                let bh = (6.0 + ((safe_phase * 3.2 + b as f32 * 0.9).sin().abs()) * 11.0)
                    * node_scale;
                let bx = left_cx + (-13.0 + b as f32 * 6.2) * node_scale;
                window.paint_quad(fill(
                    Bounds::new(
                        finite_pt(bx, mid_y - 5.0 * node_scale - bh * 0.5),
                        size(px((2.4 * node_scale).max(0.8)), px(bh.max(1.0))),
                    ),
                    palette.accent().alpha(0.85),
                ));
            }
            // Workstation base deck
            let mut deck = PathBuilder::fill();
            deck.add_polygon(
                &[
                    finite_pt(left_cx - 30.0 * node_scale, mid_y + 13.0 * node_scale),
                    finite_pt(left_cx + 30.0 * node_scale, mid_y + 13.0 * node_scale),
                    finite_pt(left_cx + 25.0 * node_scale, mid_y + 18.0 * node_scale),
                    finite_pt(left_cx - 25.0 * node_scale, mid_y + 18.0 * node_scale),
                ],
                true,
            );
            if let Ok(p) = deck.build() {
                window.paint_path(p, palette.foil_gold().alpha(0.82));
            }

            // 2. Encrypted Bezier Tunnel Arcs + Streaming Glowing Packet Pulses
            if arc_x1 > arc_x0 + 4.0 {
                let c1_x = arc_x0 + (arc_x1 - arc_x0) * 0.32;
                let c2_x = arc_x0 + (arc_x1 - arc_x0) * 0.68;
                let top_ctrl_y = mid_y - 34.0 * scale_y;
                let bot_ctrl_y = mid_y + 26.0 * scale_y;

                let rail_color = if is_failed {
                    palette.danger_badge_fg()
                } else if is_remote {
                    palette.ocr_badge_fg()
                } else if is_connecting {
                    palette.accent()
                } else {
                    palette.accent_secondary()
                };

                let mut upper_arc = round_stroke_builder(if is_remote { 2.0 } else { 1.5 });
                if !is_remote {
                    upper_arc = upper_arc.dash_array(&[px(5.0), px(4.0)]);
                }
                upper_arc.move_to(finite_pt(arc_x0, mid_y - 4.0 * scale_y));
                upper_arc.cubic_bezier_to(
                    finite_pt(arc_x1, mid_y - 4.0 * scale_y),
                    finite_pt(c1_x, top_ctrl_y),
                    finite_pt(c2_x, top_ctrl_y),
                );
                if let Ok(p) = upper_arc.build() {
                    window.paint_path(p, rail_color.alpha(0.78));
                }

                let mut lower_arc = round_stroke_builder(1.3);
                lower_arc = lower_arc.dash_array(&[px(4.0), px(4.0)]);
                lower_arc.move_to(finite_pt(arc_x0, mid_y + 5.0 * scale_y));
                lower_arc.cubic_bezier_to(
                    finite_pt(arc_x1, mid_y + 5.0 * scale_y),
                    finite_pt(c1_x, bot_ctrl_y),
                    finite_pt(c2_x, bot_ctrl_y),
                );
                if let Ok(p) = lower_arc.build() {
                    window.paint_path(p, palette.accent_secondary().alpha(0.50));
                }

                // Central encrypted shield diamond at tunnel apex
                let apex_x = eval_cubic_bezier(arc_x0, c1_x, c2_x, arc_x1, 0.5);
                let apex_y = eval_cubic_bezier(
                    mid_y - 4.0 * scale_y,
                    top_ctrl_y,
                    top_ctrl_y,
                    mid_y - 4.0 * scale_y,
                    0.5,
                );
                if let Some(shield) =
                    build_diamond_fill(apex_x, apex_y, 7.5 * node_scale, 7.5 * node_scale)
                {
                    window.paint_path(shield, palette.card_elevated());
                }
                if let Some(shield_core) =
                    build_diamond_fill(apex_x, apex_y, 4.5 * node_scale, 4.5 * node_scale)
                {
                    window.paint_path(
                        shield_core,
                        if is_failed {
                            palette.danger_badge_fg()
                        } else {
                            palette.foil_gold()
                        },
                    );
                }

                // Streaming packet pulses along upper & lower Bezier arcs
                for &(u, is_return) in &packets {
                    let (sy0, ctrl_y, col) = if is_return {
                        (mid_y + 5.0 * scale_y, bot_ctrl_y, palette.foil_gold())
                    } else if is_failed {
                        (mid_y - 4.0 * scale_y, top_ctrl_y, palette.danger_badge_fg())
                    } else {
                        (mid_y - 4.0 * scale_y, top_ctrl_y, palette.accent())
                    };
                    let px_x = eval_cubic_bezier(arc_x0, c1_x, c2_x, arc_x1, u);
                    let py_y = eval_cubic_bezier(sy0, ctrl_y, ctrl_y, sy0, u);
                    if let Some(halo) = build_circle_fill(px_x, py_y, 6.8 * node_scale) {
                        window.paint_path(halo, col.alpha(0.28));
                    }
                    if let Some(dot) = build_circle_fill(px_x, py_y, 3.1 * node_scale) {
                        window.paint_path(dot, col);
                    }
                }
            }

            // 3. Right Compute Node: Multi-Core NVIDIA CUDA GPU Prism vs Local Metal/Vulkan Silicon Core
            let gpu_glow_col = if is_remote {
                palette.ocr_badge_fg()
            } else if is_connecting {
                palette.accent()
            } else {
                palette.accent_secondary()
            };
            if let Some(gpu_halo) = build_circle_fill(right_cx, mid_y, 38.0 * node_scale) {
                window.paint_path(gpu_halo, gpu_glow_col.alpha(0.16));
            }

            if matches!(mode_snapshot, ComputeMode::LocalHardware { .. }) {
                // Glowing Local Metal / Vulkan Unified Silicon Core
                if let Some(ring) =
                    build_circle_stroke(right_cx, mid_y, 26.0 * node_scale, 1.5, None)
                {
                    window.paint_path(ring, palette.accent_secondary().alpha(0.80));
                }
                let die_side = (34.0 * node_scale).max(2.0);
                let die_bounds = Bounds::new(
                    finite_pt(right_cx - die_side * 0.5, mid_y - die_side * 0.5),
                    size(px(die_side), px(die_side)),
                );
                window.paint_quad(quad(
                    die_bounds,
                    px(6.0 * node_scale),
                    palette.card(),
                    px((1.5 * node_scale).max(0.8)),
                    palette.foil_gold(),
                    Default::default(),
                ));
                if let Some(star) = build_star4_fill(
                    right_cx,
                    mid_y,
                    (10.5 + (safe_phase * 2.0).sin() * 1.5) * node_scale,
                    3.8 * node_scale,
                ) {
                    window.paint_path(star, palette.accent());
                }
            } else {
                // Multi-Core NVIDIA CUDA GPU Prism (chassis + heatsink fins + 3x3 shimmering tensor cores)
                let gw = (60.0 * node_scale).max(2.0);
                let gh = (44.0 * node_scale).max(2.0);
                let gpu_bounds = Bounds::new(
                    finite_pt(right_cx - gw * 0.5, mid_y - gh * 0.5),
                    size(px(gw), px(gh)),
                );
                window.paint_quad(quad(
                    gpu_bounds,
                    px(6.0 * node_scale),
                    palette.card(),
                    px((1.6 * node_scale).max(0.8)),
                    gpu_glow_col,
                    Default::default(),
                ));

                // Top & bottom PCIe / heatsink fin ticks
                let mut fins = round_stroke_builder(1.2);
                for f in 0..6 {
                    let fx = right_cx + (-20.0 + f as f32 * 8.0) * node_scale;
                    fins.move_to(finite_pt(fx, mid_y - 26.0 * node_scale));
                    fins.line_to(finite_pt(fx, mid_y - 22.0 * node_scale));
                    fins.move_to(finite_pt(fx, mid_y + 22.0 * node_scale));
                    fins.line_to(finite_pt(fx, mid_y + 26.0 * node_scale));
                }
                if let Ok(p) = fins.build() {
                    window.paint_path(p, gpu_glow_col.alpha(0.72));
                }

                // 3x3 Multi-core CUDA tensor grid
                for row in 0..3 {
                    for col_i in 0..3 {
                        let idx = (row * 3 + col_i) as f32;
                        let shimmer = sanitize_alpha(
                            0.45 + 0.55 * ((safe_phase * 3.6 + idx * 0.7).sin() * 0.5 + 0.5),
                            0.45,
                        );
                        let cx_cell = right_cx + (-17.0 + col_i as f32 * 13.0) * node_scale;
                        let cy_cell = mid_y + (-13.0 + row as f32 * 10.0) * node_scale;
                        window.paint_quad(quad(
                            Bounds::new(
                                finite_pt(cx_cell, cy_cell),
                                size(
                                    px((8.5 * node_scale).max(1.0)),
                                    px((6.5 * node_scale).max(1.0)),
                                ),
                            ),
                            px(1.5 * node_scale),
                            gpu_glow_col.alpha(if is_remote || is_connecting {
                                shimmer
                            } else {
                                0.35
                            }),
                            px(0.0),
                            gpui::transparent_black(),
                            Default::default(),
                        ));
                    }
                }
            }
        },
    )
    .w_full()
    .h(px(92.0))
    .into_any_element()
}
