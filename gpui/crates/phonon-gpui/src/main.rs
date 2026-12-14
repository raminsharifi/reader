use std::sync::Arc;

use phonon_gpui::{
    EmbeddedPhononBackend, LaunchOptions, ReaderBackendHandle, StandaloneDemoBackend,
    run_desktop_app,
};

fn main() {
    let raw_args: Vec<String> = std::env::args().collect();
    let use_demo_backend = raw_args.iter().any(|arg| arg == "--demo-backend");
    let filtered_args: Vec<String> = raw_args
        .into_iter()
        .filter(|arg| arg != "--demo-backend")
        .collect();

    let skip_env = std::env::var("PHONON_SKIP_INTRO")
        .ok()
        .or_else(|| std::env::var("PHONON_REDUCE_MOTION").ok());
    let options = LaunchOptions::from_args_and_env(&filtered_args, skip_env.as_deref());

    let backend: Arc<dyn ReaderBackendHandle> = if use_demo_backend {
        Arc::new(StandaloneDemoBackend::new())
    } else {
        match EmbeddedPhononBackend::new_default() {
            Ok(embedded) => Arc::new(embedded),
            Err(err) => {
                eprintln!(
                    "Phonon Reader warning: falling back to in-memory demo backend ({err:#})"
                );
                Arc::new(StandaloneDemoBackend::new())
            }
        }
    };

    run_desktop_app(backend, options);
}
