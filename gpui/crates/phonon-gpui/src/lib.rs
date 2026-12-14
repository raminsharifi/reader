pub mod app;
pub mod backend;
pub mod cuda_modal;
pub mod embedded_backend;
pub mod graphics;
pub mod image_util;
pub mod launch_intro;
pub mod state;
pub mod text_input;
pub mod theme;
pub mod worker_runtime;

pub use app::{PhononReaderApp, run_desktop_app};
pub use backend::{ReaderBackendHandle, StandaloneDemoBackend};
pub use cuda_modal::render_cuda_topology_canvas;
pub use embedded_backend::EmbeddedPhononBackend;
pub use graphics::{
    BookCoverDrawPlan, EmptySceneKind, VectorIcon, build_book_cover_draw_plan,
    is_paintable_canvas_bounds,
};
pub use image_util::{CoverArtMotif, CoverArtSpec};
pub use launch_intro::{
    LAUNCH_INTRO_DURATION_SECS, LaunchIntroPhase, LaunchIntroState, LaunchOptions,
    SETTLED_WAVEFORM_BARS, ticker_interval_for_state,
};
pub use state::{ActiveModal, EscapeFocusAction, ReaderAppState, ReaderController};
pub use text_input::{CancelFocusOutcome, resolve_cancel_focus};
pub use theme::{
    ReaderTheme, ReaderTypography, ThemePalette, ThemeTokens, oklab_color_stop,
    oklab_linear_gradient, sanitize_alpha, sanitize_f32, sanitize_rgba,
};
