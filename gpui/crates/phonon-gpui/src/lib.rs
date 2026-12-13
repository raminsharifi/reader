pub mod app;
pub mod backend;
pub mod cuda_modal;
pub mod embedded_backend;
pub mod image_util;
pub mod launch_intro;
pub mod state;
pub mod text_input;
pub mod theme;
pub mod worker_runtime;

pub use app::{PhononReaderApp, run_desktop_app};
pub use backend::{ReaderBackendHandle, StandaloneDemoBackend};
pub use embedded_backend::EmbeddedPhononBackend;
pub use launch_intro::LaunchOptions;
pub use state::{ReaderAppState, ReaderController};
pub use theme::{ReaderTheme, ReaderTypography, ThemeTokens};
