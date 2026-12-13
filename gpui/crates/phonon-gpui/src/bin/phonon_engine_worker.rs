use std::io::{self, BufReader, BufWriter};

use phonon_engine::EngineService;
use phonon_gpui::worker_runtime::{SpeechRouterWorkerHooks, run_embedded_worker_stdio};

fn is_binary_ipc_enabled() -> bool {
    std::env::var("PHONON_BINARY_IPC")
        .ok()
        .is_some_and(|v| matches!(v.trim(), "1" | "true" | "TRUE" | "yes" | "YES"))
}

fn main() {
    let service = match EngineService::with_default_library() {
        Ok(svc) => svc,
        Err(err) => {
            // Diagnostics strictly on stderr so stdout remains 100% clean for NDJSON / \x00PHB IPC.
            eprintln!("phonon-engine-worker failed to initialize library store: {err}");
            std::process::exit(1);
        }
    };

    let binary_ipc = is_binary_ipc_enabled();
    let mut hooks = SpeechRouterWorkerHooks::default();

    let stdin = io::stdin();
    let stdout = io::stdout();
    let reader = BufReader::new(stdin.lock());
    let writer = BufWriter::new(stdout.lock());

    let run_res = run_embedded_worker_stdio(&service, reader, writer, binary_ipc, &mut hooks);
    // Ensure explicit remote CUDA SSH teardown before main() exits even if already run on EOF.
    hooks.shutdown_and_cleanup();

    if let Err(err) = run_res {
        eprintln!("phonon-engine-worker stdio loop error: {err}");
        std::process::exit(1);
    }
}
