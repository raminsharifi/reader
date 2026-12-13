use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use phonon_cuda_ssh::{
    ComputeTarget, CudaSshConfig, CudaStatus, LocalHardwareConfig, SpeechRouter,
};
use phonon_engine::{
    AudioPlayer, BINARY_IPC_MAGIC, BINARY_KIND_RENDER, BINARY_KIND_SYNTHESIZE, EngineService,
    LibraryStore, decode_binary_ipc_frame,
};
use phonon_gpui::backend::{ComputeMode, DocumentFormat, PlaybackStatus, ReaderBackendHandle};
use phonon_gpui::embedded_backend::EmbeddedPhononBackend;
use phonon_gpui::image_util::decode_render_image;
use phonon_gpui::launch_intro::LaunchOptions;
use phonon_gpui::state::{ReaderAppState, ReaderController};
use serde_json::{Value, json};
use tempfile::TempDir;

struct FakeSshHarness {
    _temp_dir: TempDir,
    fake_ssh_bin: PathBuf,
    session_record_file: PathBuf,
    handshake_in_flight_file: PathBuf,
    master_exited_file: PathBuf,
}

impl FakeSshHarness {
    fn new() -> Self {
        Self::with_handshake_delay(0.0)
    }

    fn with_handshake_delay(delay_secs: f64) -> Self {
        let temp_dir = tempfile::Builder::new()
            .prefix("phonon-gpui-fake-ssh-")
            .tempdir()
            .expect("create fake-ssh tempdir");

        let runtime_dir = temp_dir.path().join("audiocpp-runtime");
        let models_dir = temp_dir.path().join("audiocpp-models");
        fs::create_dir_all(&runtime_dir).expect("create runtime dir");
        fs::create_dir_all(&models_dir).expect("create models dir");

        let pid_record_file = temp_dir.path().join("remote_server.pid");
        let session_record_file = temp_dir.path().join("remote_session_dir.txt");
        let master_pid_file = temp_dir.path().join("fake_ssh_master.pid");
        let handshake_in_flight_file = temp_dir.path().join("handshake_in_flight.marker");
        let master_exited_file = temp_dir.path().join("fake_ssh_master_exited.marker");

        let fake_ssh_bin = temp_dir.path().join("fake-ssh");
        let fake_ssh_source = FAKE_SSH_SCRIPT_TEMPLATE
            .replace("__RUNTIME_DIR__", &runtime_dir.display().to_string())
            .replace("__MODELS_DIR__", &models_dir.display().to_string())
            .replace("__PID_FILE__", &pid_record_file.display().to_string())
            .replace(
                "__SESSION_FILE__",
                &session_record_file.display().to_string(),
            )
            .replace("__MASTER_PID_FILE__", &master_pid_file.display().to_string())
            .replace(
                "__HANDSHAKE_IN_FLIGHT_FILE__",
                &handshake_in_flight_file.display().to_string(),
            )
            .replace(
                "__MASTER_EXITED_FILE__",
                &master_exited_file.display().to_string(),
            )
            .replace("__HANDSHAKE_DELAY_SECS__", &format!("{delay_secs:.3}"));

        fs::write(&fake_ssh_bin, fake_ssh_source).expect("write fake-ssh");
        fs::set_permissions(&fake_ssh_bin, fs::Permissions::from_mode(0o755))
            .expect("chmod fake-ssh");

        Self {
            _temp_dir: temp_dir,
            fake_ssh_bin,
            session_record_file,
            handshake_in_flight_file,
            master_exited_file,
        }
    }

    fn ssh_config(&self) -> CudaSshConfig {
        CudaSshConfig::default()
            .with_ssh_program(&self.fake_ssh_bin)
            .with_allow_mock_cuda(true)
    }

    fn recorded_session_dir(&self) -> Option<PathBuf> {
        fs::read_to_string(&self.session_record_file)
            .ok()
            .map(|s| PathBuf::from(s.trim()))
            .filter(|p| !p.as_os_str().is_empty())
    }
}

fn wait_until_dir_gone(dir: &Path, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if !dir.exists() {
            return true;
        }
        thread::sleep(Duration::from_millis(40));
    }
    !dir.exists()
}

#[test]
fn embedded_phonon_backend_parses_real_epub_pdf_plays_wsola_audio_exports_wav_and_cleans_up_ssh() {
    let temp = tempfile::tempdir().expect("tempdir");
    let lib_path = temp.path().join("library.json");
    let demo_dir = temp.path().join("demos");

    let harness = FakeSshHarness::new();
    let local_cfg = LocalHardwareConfig {
        disable_local_audiocpp: true,
        force_pure_rust_fallback: true,
        ..Default::default()
    };
    let router = Arc::new(SpeechRouter::with_configs(harness.ssh_config(), local_cfg));
    let player = Arc::new(AudioPlayer::new_headless());
    let store = LibraryStore::open(&lib_path).expect("open library.json");
    let service = Arc::new(EngineService::new(store));

    let embedded = Arc::new(EmbeddedPhononBackend::with_components(
        service,
        player,
        router,
        demo_dir,
    ));
    let backend_handle: Arc<dyn ReaderBackendHandle> = embedded.clone();

    let start = Instant::now();
    let mut ctrl = ReaderController::new(
        backend_handle.clone(),
        LaunchOptions {
            skip_intro_flag: true,
            ..Default::default()
        },
        true,
        start,
    );
    assert!(ctrl.cuda_modal.is_open);

    // 1. Open real EPUB demo archive parsed in-process by phonon-engine!
    ctrl.open_demo_document(DocumentFormat::Epub)
        .expect("open demo epub via phonon-engine");
    assert_eq!(
        ctrl.current_doc.as_ref().map(|d| d.sections.len()),
        Some(3),
        "Real EPUB archive must parse all 3 spine chapters"
    );

    // Search across chapters via EngineService::search
    ctrl.update_search_query("loopback");
    assert_eq!(ctrl.search_hits.len(), 1);
    assert_eq!(ctrl.search_hits[0].section_index, 2);

    // Bookmarks persisted into library.json
    ctrl.jump_to_passage(2, 0, false).expect("jump to ch3");
    assert!(ctrl.toggle_current_bookmark().expect("add bookmark"));
    assert_eq!(ctrl.bookmarks.len(), 1);
    let epub_path = ctrl.current_doc.as_ref().unwrap().path.clone();

    // 2. Open real PDF demo document and verify page PNG rendering
    ctrl.open_demo_document(DocumentFormat::Pdf)
        .expect("open demo pdf via phonon-engine");
    let pdf_sec = ctrl.current_section().expect("active pdf page");
    let png_bytes = pdf_sec.page_png.as_deref().expect("rendered pdf page png");
    let render_img = decode_render_image(png_bytes).expect("valid PNG image");
    assert_eq!(render_img.frame_count(), 1);

    // 3. Real speech synthesis + WSOLA speed stretch + headless AudioPlayer playback
    ctrl.set_volume(0.8).expect("set volume");
    ctrl.step_speed(0.5).expect("1.5x speed");
    ctrl.click_sentence(0).expect("narrate sentence 0");
    assert_eq!(ctrl.playback.status, PlaybackStatus::Speaking);

    // Wait for background synthesis + WSOLA + headless playback completion
    let playback_deadline = Instant::now() + Duration::from_secs(5);
    let mut finished_utterance = false;
    while Instant::now() < playback_deadline {
        if backend_handle.poll_sentence_finished() {
            finished_utterance = true;
            break;
        }
        thread::sleep(Duration::from_millis(30));
    }
    assert!(
        finished_utterance,
        "Synthesized WSOLA audio utterance must complete cleanly in AudioPlayer"
    );
    ctrl.stop_playback().expect("stop playback");

    // 4. Background atomic WAV export via EngineService::export_texts_wav
    let wav_out = temp.path().join("chapter_export.wav");
    let init_exp = ctrl
        .start_wav_export_to_path(&wav_out)
        .expect("start background wav export");
    assert!(init_exp.total_chunks >= 1);

    let export_deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < export_deadline {
        ctrl.tick_frame(Instant::now());
        if ctrl.wav_export.as_ref().is_some_and(|w| w.finished) {
            break;
        }
        thread::sleep(Duration::from_millis(25));
    }
    let final_exp = ctrl.wav_export.as_ref().expect("export state");
    assert!(final_exp.finished, "WAV export should finish: {final_exp:?}");
    assert!(final_exp.error.is_none());
    let exported_bytes = fs::read(&wav_out).expect("read exported wav");
    assert_eq!(&exported_bytes[0..4], b"RIFF");
    assert_eq!(&exported_bytes[8..12], b"WAVE");

    // 5. Non-blocking Remote CUDA SSH connection -> live step progress -> remote cleanup
    ctrl.cuda_modal.set_address_input("ubuntu@10.0.0.9:2222");
    ctrl.compute_mode = ctrl
        .cuda_modal
        .start_remote_connection(&ctrl.backend)
        .expect("begin non-blocking SSH connect");
    assert!(ctrl.compute_mode.is_connecting());

    let ssh_deadline = Instant::now() + Duration::from_secs(15);
    while Instant::now() < ssh_deadline {
        ctrl.tick_frame(Instant::now());
        if !ctrl.compute_mode.is_connecting() {
            break;
        }
        thread::sleep(Duration::from_millis(40));
    }
    assert!(
        ctrl.compute_mode.is_remote_ssh_connected(),
        "Expected ConnectedCudaSsh, got {:?}",
        ctrl.compute_mode
    );
    let session_dir = harness
        .recorded_session_dir()
        .expect("recorded remote session dir");
    assert!(session_dir.is_dir());

    // Shutdown controller -> must tear down SSH tunnel & delete remote /tmp/phonon-cuda-server-*
    ctrl.shutdown().expect("shutdown and cleanup");
    assert_eq!(backend_handle.cleanup_invocation_count(), 1);
    assert_eq!(backend_handle.remote_cleanup_count(), 1);
    assert!(
        wait_until_dir_gone(&session_dir, Duration::from_secs(5)),
        "Remote CUDA session dir {} must be removed on shutdown",
        session_dir.display()
    );

    // 6. Reload fresh EmbeddedPhononBackend from library.json and verify persisted bookmarks & library
    let reloaded = EmbeddedPhononBackend::with_library_path(&lib_path).expect("reload library");
    let entries = reloaded.list_library();
    assert_eq!(entries.len(), 2);
    let reopened_epub = reloaded.open_document(&epub_path).expect("reopen epub");
    let reloaded_bms = reloaded.list_bookmarks(&reopened_epub.id);
    assert_eq!(reloaded_bms.len(), 1);
}

enum Frame {
    Json(Value),
    Binary { kind: u8, id: i64, payload: Vec<u8> },
}

fn read_worker_frame<R: Read>(reader: &mut R) -> Option<Frame> {
    let mut first = [0u8; 1];
    reader.read_exact(&mut first).ok()?;
    if first[0] == 0x00 {
        let mut rest_hdr = [0u8; 19];
        reader.read_exact(&mut rest_hdr).ok()?;
        let mut header = [0u8; 20];
        header[0] = 0x00;
        header[1..20].copy_from_slice(&rest_hdr);
        if &header[0..4] != BINARY_IPC_MAGIC {
            return None;
        }
        let payload_len =
            u32::from_le_bytes([header[16], header[17], header[18], header[19]]) as usize;
        let mut full = Vec::with_capacity(20 + payload_len);
        full.extend_from_slice(&header);
        full.resize(20 + payload_len, 0);
        reader.read_exact(&mut full[20..]).ok()?;
        let (kind, id, payload) = decode_binary_ipc_frame(&full)?;
        Some(Frame::Binary {
            kind,
            id,
            payload: payload.to_vec(),
        })
    } else {
        let mut line = vec![first[0]];
        loop {
            let mut b = [0u8; 1];
            if reader.read_exact(&mut b).is_err() {
                break;
            }
            if b[0] == b'\n' {
                break;
            }
            line.push(b[0]);
        }
        let val: Value = serde_json::from_slice(&line).ok()?;
        Some(Frame::Json(val))
    }
}

#[test]
fn phonon_engine_worker_binary_ipc_ssh_cuda_tunnel_and_eof_remote_cleanup() {
    let worker_bin = env!("CARGO_BIN_EXE_phonon-engine-worker");
    let temp = tempfile::tempdir().expect("tempdir");
    let lib_path = temp.path().join("worker_library.json");
    let harness = FakeSshHarness::new();

    // Create a minimal 1-page PDF for render binary IPC testing
    let demo_backend =
        EmbeddedPhononBackend::with_library_path(temp.path().join("seed.json")).unwrap();
    let loaded_pdf = demo_backend.load_demo_document(DocumentFormat::Pdf).unwrap();

    let mut child = Command::new(worker_bin)
        .arg("--worker")
        .env("PHONON_BINARY_IPC", "1")
        .env("PHONON_LIBRARY_PATH", &lib_path)
        .env("PHONON_SSH_PROGRAM", &harness.fake_ssh_bin)
        .env("PHONON_ALLOW_MOCK_CUDA", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn phonon-engine-worker");

    let mut stdin = child.stdin.take().expect("worker stdin");
    let mut stdout = child.stdout.take().expect("worker stdout");

    let mut send_req = |req: Value| {
        let line = format!("{req}\n");
        stdin.write_all(line.as_bytes()).expect("write request");
        stdin.flush().expect("flush stdin");
    };

    // 1. init
    send_req(json!({"id": 1, "op": "init", "args": {}}));
    match read_worker_frame(&mut stdout).expect("init reply") {
        Frame::Json(v) => {
            assert_eq!(v["id"], 1);
            assert_eq!(v["result"]["weights_ready"], true);
        }
        Frame::Binary { .. } => panic!("init must return JSON"),
    }

    // 2. open + render -> \x00PHB binary PNG frame!
    send_req(json!({
        "id": 2,
        "op": "open",
        "args": { "document": 1, "path": loaded_pdf.path.to_string_lossy() }
    }));
    match read_worker_frame(&mut stdout).expect("open reply") {
        Frame::Json(v) => assert_eq!(v["id"], 2),
        Frame::Binary { .. } => panic!("open must return JSON"),
    }

    send_req(json!({
        "id": 3,
        "op": "render",
        "args": { "document": 1, "section": 0, "scale": 1.0 }
    }));
    match read_worker_frame(&mut stdout).expect("render binary frame") {
        Frame::Binary { kind, id, payload } => {
            assert_eq!(kind, BINARY_KIND_RENDER);
            assert_eq!(id, 3);
            assert_eq!(&payload[0..8], b"\x89PNG\r\n\x1a\n");
        }
        Frame::Json(v) => panic!("expected PHB binary render frame, got {v}"),
    }

    // 3. configure_speech with SSH target -> emits model_progress phases + connects tunnel!
    send_req(json!({
        "id": 4,
        "op": "configure_speech",
        "args": { "backend": "ubuntu@10.0.0.7:2222", "repo": "" }
    }));

    let mut observed_phases = Vec::new();
    let config_result = loop {
        match read_worker_frame(&mut stdout).expect("configure_speech frame") {
            Frame::Json(v) => {
                assert_eq!(v["id"], 4);
                if let Some(mp) = v.get("model_progress") {
                    if let Some(ph) = mp.get("phase").and_then(Value::as_str) {
                        observed_phases.push(ph.to_string());
                    }
                    continue;
                }
                break v;
            }
            Frame::Binary { .. } => panic!("unexpected binary frame on configure_speech"),
        }
    };
    assert!(
        observed_phases.contains(&"ssh_handshake".to_string()),
        "Expected ssh_handshake progress phase, got {observed_phases:?}"
    );
    assert!(
        observed_phases.contains(&"forwarding_tunnel".to_string()),
        "Expected forwarding_tunnel progress phase, got {observed_phases:?}"
    );
    assert_eq!(config_result["result"]["cuda_mode"], "cuda_ssh");
    assert_eq!(
        config_result["result"]["preferences"]["speech_backend"],
        "ubuntu@10.0.0.7:2222"
    );

    let remote_session_dir = harness
        .recorded_session_dir()
        .expect("remote CUDA session dir created");
    assert!(remote_session_dir.is_dir());

    // 4. list_speech_models & compute_status over active SSH tunnel
    send_req(json!({
        "id": 5,
        "op": "list_speech_models",
        "args": { "backend": "cuda-ssh" }
    }));
    match read_worker_frame(&mut stdout).expect("list_speech_models reply") {
        Frame::Json(v) => {
            assert_eq!(v["id"], 5);
            let models = v["result"]["models"].as_array().expect("models array");
            assert!(!models.is_empty());
        }
        Frame::Binary { .. } => panic!("expected JSON"),
    }

    send_req(json!({ "id": 6, "op": "compute_status", "args": {} }));
    match read_worker_frame(&mut stdout).expect("compute_status reply") {
        Frame::Json(v) => {
            assert_eq!(v["id"], 6);
            assert_eq!(v["result"]["mode"], "cuda_ssh");
        }
        Frame::Binary { .. } => panic!("expected JSON"),
    }

    // 5. synthesize with EMPTY args.backend still routes through active SpeechRouter SSH tunnel
    //    and returns a 20-byte \x00PHB binary WAV frame!
    send_req(json!({
        "id": 7,
        "op": "synthesize",
        "args": { "text": "Hello from remote CUDA over SSH.", "voice": "Easton", "lang": "en", "speed": 1.0, "backend": "" }
    }));
    match read_worker_frame(&mut stdout).expect("synthesize binary frame") {
        Frame::Binary { kind, id, payload } => {
            assert_eq!(kind, BINARY_KIND_SYNTHESIZE);
            assert_eq!(id, 7);
            assert_eq!(&payload[0..4], b"RIFF");
            assert_eq!(&payload[8..12], b"WAVE");
        }
        Frame::Json(v) => panic!("expected PHB binary synthesize frame, got {v}"),
    }

    // 6. Close worker stdin (EOF) while SSH tunnel is still connected -> worker MUST tear down
    //    and clean up remote `/tmp/phonon-cuda-server-*` BEFORE exiting main()!
    drop(stdin);
    let status = child.wait().expect("wait for worker exit");
    assert!(status.success(), "phonon-engine-worker must exit 0 on EOF");
    assert!(
        wait_until_dir_gone(&remote_session_dir, Duration::from_secs(5)),
        "Remote CUDA session dir {} must be 100% cleaned up on worker stdin EOF!",
        remote_session_dir.display()
    );
}

#[test]
fn cancelling_in_flight_remote_cuda_ssh_connect_with_select_local_hardware_prevents_race_and_cleans_up_remote_dir() {
    let temp = tempfile::tempdir().expect("tempdir");
    let lib_path = temp.path().join("race_library.json");
    let demo_dir = temp.path().join("demos");

    // Configure fake-ssh to sleep 0.3s right before emitting PHONON_CUDA_READY.
    let harness = FakeSshHarness::with_handshake_delay(0.3);
    let local_cfg = LocalHardwareConfig {
        disable_local_audiocpp: true,
        force_pure_rust_fallback: true,
        ..Default::default()
    };
    let router = Arc::new(SpeechRouter::with_configs(harness.ssh_config(), local_cfg));
    let player = Arc::new(AudioPlayer::new_headless());
    let store = LibraryStore::open(&lib_path).expect("open library.json");
    let service = Arc::new(EngineService::new(store));

    let embedded = Arc::new(EmbeddedPhononBackend::with_components(
        service,
        player,
        router,
        demo_dir,
    ));
    let backend_handle: Arc<dyn ReaderBackendHandle> = embedded.clone();

    // Start background SSH bootstrap (`attempt_generation == 1`).
    let connecting = backend_handle
        .begin_remote_cuda_connect("ubuntu@10.0.0.99:2222")
        .expect("start delayed remote CUDA SSH connection");
    assert!(connecting.is_connecting());

    // Wait until fake-ssh has created `/tmp/phonon-cuda-server-*` and is paused in the 0.3s pre-READY window.
    let marker_deadline = Instant::now() + Duration::from_secs(10);
    while Instant::now() < marker_deadline {
        if harness.handshake_in_flight_file.exists() {
            break;
        }
        thread::sleep(Duration::from_millis(15));
    }
    assert!(
        harness.handshake_in_flight_file.exists(),
        "fake-ssh should enter pre-READY delayed handshake state"
    );
    assert!(
        backend_handle.compute_mode().is_connecting(),
        "SSH handshake must still be in flight when select_local_hardware() is invoked"
    );
    let in_flight_session_dir = harness
        .recorded_session_dir()
        .expect("recorded in-flight remote session dir");
    assert!(
        in_flight_session_dir.is_dir(),
        "Remote session dir must exist during in-flight handshake"
    );

    // Immediately switch to local hardware WHILE the SSH handshake is still in flight!
    let local_mode = backend_handle
        .select_local_hardware()
        .expect("select_local_hardware while SSH handshake is in flight");
    assert!(matches!(local_mode, ComputeMode::LocalHardware { .. }));

    // Wait for the background SSH connect thread to finish its 0.3s delay + tunnel check + stale session teardown.
    let exit_deadline = Instant::now() + Duration::from_secs(10);
    while Instant::now() < exit_deadline {
        if harness.master_exited_file.exists() && !in_flight_session_dir.exists() {
            break;
        }
        thread::sleep(Duration::from_millis(25));
    }
    // Give any post-exit thread bookkeeping an extra beat to ensure zero late overwrites.
    thread::sleep(Duration::from_millis(80));

    // 1. backend.compute_mode() remains ComputeMode::LocalHardware
    assert!(
        matches!(backend_handle.compute_mode(), ComputeMode::LocalHardware { .. }),
        "Expected ComputeMode::LocalHardware, got {:?}",
        backend_handle.compute_mode()
    );

    // 2. Persisted preferences still say cuda_mode == "local" (both in-memory and reloaded from disk)
    let live_prefs = embedded.service().library().get_preferences();
    assert_eq!(live_prefs.cuda_mode.as_deref(), Some("local"));
    assert_eq!(live_prefs.cuda_address.as_deref(), Some(""));
    assert_eq!(live_prefs.cuda_prompt_dismissed, Some(true));

    let reloaded_store = LibraryStore::open(&lib_path).expect("reload library.json from disk");
    let disk_prefs = reloaded_store.get_preferences();
    assert_eq!(disk_prefs.cuda_mode.as_deref(), Some("local"));
    assert_eq!(disk_prefs.cuda_address.as_deref(), Some(""));

    // 3. SpeechRouter synthesizes locally (never over the cancelled SSH session)
    assert_eq!(embedded.router().active_target(), ComputeTarget::LocalHardware);
    assert!(matches!(
        embedded.router().status(),
        CudaStatus::UsingLocalHardware { .. }
    ));
    let wav = embedded
        .router()
        .synthesize("Synthesized locally after cancelling in-flight SSH.", "Easton", "en", 1.0)
        .expect("synthesize locally");
    assert_eq!(&wav[0..4], b"RIFF");
    assert_eq!(&wav[8..12], b"WAVE");

    // 4. Cancelled SSH session's remote `/tmp/phonon-cuda-server-*` directory was 100% cleaned up and deleted
    assert!(
        wait_until_dir_gone(&in_flight_session_dir, Duration::from_secs(3)),
        "Cancelled SSH session dir {} must be 100% cleaned up and deleted",
        in_flight_session_dir.display()
    );
}

#[test]
fn persisted_cuda_prompt_state_prevents_auto_reopen_on_second_macos_launch_and_restores_direct_url() {
    let temp = tempfile::tempdir().expect("tempdir");
    let lib_path = temp.path().join("first_launch_prompt_library.json");
    let skip_intro = LaunchOptions {
        skip_intro_flag: true,
        ..Default::default()
    };

    // Launch 1 on macOS: brand-new library -> first-run CUDA prompt opens automatically.
    {
        let backend1: Arc<dyn ReaderBackendHandle> = Arc::new(
            EmbeddedPhononBackend::with_library_path(&lib_path).expect("open first launch backend"),
        );
        assert!(!backend1.is_cuda_prompt_dismissed());

        let mut app_state1 =
            ReaderAppState::new(backend1.clone(), skip_intro.clone(), true, Instant::now());
        assert!(
            app_state1.cuda_modal.is_open,
            "First macOS launch must auto-open CUDA compute prompt"
        );

        // Select local Mac hardware -> closes prompt and persists cuda_prompt_dismissed = true.
        let mode = app_state1
            .cuda_modal
            .choose_local_hardware(&app_state1.backend)
            .expect("choose local Mac hardware");
        app_state1.compute_mode = mode;
        assert!(!app_state1.cuda_modal.is_open);
        assert!(backend1.is_cuda_prompt_dismissed());
    }

    // Launch 2 on macOS against the SAME library file: prompt must NOT auto-reopen!
    {
        let backend2: Arc<dyn ReaderBackendHandle> = Arc::new(
            EmbeddedPhononBackend::with_library_path(&lib_path)
                .expect("open second launch backend"),
        );
        assert!(backend2.is_cuda_prompt_dismissed());

        let mut app_state2 =
            ReaderAppState::new(backend2, skip_intro.clone(), true, Instant::now());
        assert!(
            !app_state2.cuda_modal.is_open,
            "Second macOS launch after answering prompt must NOT auto-reopen CUDA modal"
        );

        // Clicking the header `Compute:` badge still opens the modal on demand!
        app_state2.cuda_modal.open_modal();
        assert!(app_state2.cuda_modal.is_open);
    }

    // Also verify `EmbeddedPhononBackend::with_engine` restores saved DirectHttp compute mode
    // and keeps `is_cuda_prompt_dismissed() == true` across launches.
    let direct_lib_path = temp.path().join("direct_url_library.json");
    {
        let store = LibraryStore::open(&direct_lib_path).expect("open direct_url_library.json");
        let service = Arc::new(EngineService::new(store));
        let mut patch = serde_json::Map::new();
        patch.insert(
            "speech_backend".into(),
            Value::String("https://cuda-direct.example.net:8765".into()),
        );
        patch.insert("cuda_mode".into(), Value::String("direct_url".into()));
        patch.insert(
            "cuda_address".into(),
            Value::String("https://cuda-direct.example.net:8765".into()),
        );
        patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
        service
            .update_preferences(&patch)
            .expect("persist direct_url preferences");
    }
    {
        let store = LibraryStore::open(&direct_lib_path).expect("reopen direct_url_library.json");
        let service = Arc::new(EngineService::new(store));
        let embedded = Arc::new(EmbeddedPhononBackend::with_engine(service));
        let backend_handle: Arc<dyn ReaderBackendHandle> = embedded.clone();
        assert!(backend_handle.is_cuda_prompt_dismissed());
        assert_eq!(
            backend_handle.compute_mode(),
            ComputeMode::ConnectedRemoteUrl {
                url: "https://cuda-direct.example.net:8765".to_string(),
                gpu_name: "Remote CUDA Speech Server".to_string(),
            }
        );
        assert_eq!(
            embedded.router().active_target(),
            ComputeTarget::DirectHttp {
                base_url: "https://cuda-direct.example.net:8765".to_string(),
            }
        );

        let app_state = ReaderAppState::new(backend_handle, skip_intro, true, Instant::now());
        assert!(!app_state.cuda_modal.is_open);
    }
}

const FAKE_SSH_SCRIPT_TEMPLATE: &str = r#"#!/usr/bin/env python3
import json
import os
import socket
import subprocess
import sys
import threading
import time

RUNTIME_DIR = "__RUNTIME_DIR__"
MODELS_DIR = "__MODELS_DIR__"
PID_FILE = "__PID_FILE__"
SESSION_FILE = "__SESSION_FILE__"
MASTER_PID_FILE = "__MASTER_PID_FILE__"
HANDSHAKE_IN_FLIGHT_FILE = "__HANDSHAKE_IN_FLIGHT_FILE__"
MASTER_EXITED_FILE = "__MASTER_EXITED_FILE__"
HANDSHAKE_DELAY_SECS = float("__HANDSHAKE_DELAY_SECS__")


def pump(src, dst):
    try:
        while True:
            data = src.recv(16384)
            if not data:
                break
            dst.sendall(data)
    except Exception:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except Exception:
            pass
        try:
            dst.close()
        except Exception:
            pass


def start_tcp_forwarder(local_port, remote_port, stop_event, listeners):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", local_port))
    srv.listen(32)
    srv.settimeout(0.2)
    listeners.append(srv)

    def accept_loop():
        while not stop_event.is_set():
            try:
                client, _ = srv.accept()
            except socket.timeout:
                continue
            except Exception:
                break
            try:
                upstream = socket.create_connection(("127.0.0.1", remote_port), timeout=3)
            except Exception:
                client.close()
                continue
            threading.Thread(target=pump, args=(client, upstream), daemon=True).start()
            threading.Thread(target=pump, args=(upstream, client), daemon=True).start()

    threading.Thread(target=accept_loop, daemon=True).start()


def parse_cli(argv):
    ctrl_sock = None
    ctrl_op = None
    forward_spec = None
    is_master = False

    dd_idx = argv.index("--")
    opts = argv[:dd_idx]
    rest = argv[dd_idx + 1 :]

    i = 0
    while i < len(opts):
        tok = opts[i]
        if tok == "-M":
            is_master = True
            i += 1
        elif tok == "-S":
            ctrl_sock = opts[i + 1]
            i += 2
        elif tok == "-O":
            ctrl_op = opts[i + 1]
            i += 2
        elif tok == "-L":
            forward_spec = opts[i + 1]
            i += 2
        elif tok in ("-o", "-p", "-i", "-l"):
            i += 2
        else:
            i += 1

    remote_cmd = rest[1:]
    return is_master, ctrl_sock, ctrl_op, forward_spec, remote_cmd


def send_ctrl_msg(ctrl_sock, payload):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(3.0)
    s.connect(ctrl_sock)
    s.sendall(json.dumps(payload).encode("utf-8") + b"\n")
    reply = s.recv(1024).decode("utf-8", errors="replace").strip()
    s.close()
    if reply != "OK":
        sys.exit(1)
    sys.exit(0)


def main():
    is_master, ctrl_sock, ctrl_op, forward_spec, remote_cmd = parse_cli(sys.argv[1:])

    if ctrl_op == "forward":
        parts = (forward_spec or "").split(":")
        send_ctrl_msg(ctrl_sock, {"op": "forward", "local_port": int(parts[1]), "remote_port": int(parts[3])})

    if ctrl_op == "exit":
        if ctrl_sock and os.path.exists(ctrl_sock):
            try:
                send_ctrl_msg(ctrl_sock, {"op": "exit"})
            except Exception:
                sys.exit(0)
        sys.exit(0)

    env = dict(os.environ)
    env["PHONON_ALLOW_MOCK_CUDA"] = "1"
    env["PHONON_MOCK_GPU_NAME"] = "NVIDIA GeForce RTX 4090, 24564 MiB"
    env["AUDIOCPP_HOME"] = RUNTIME_DIR
    env["AUDIOCPP_MODELS_ROOT"] = MODELS_DIR
    env["PHONON_TEST_PID_FILE"] = PID_FILE

    if not is_master:
        if len(remote_cmd) == 1:
            rc = subprocess.call(["bash", "-c", remote_cmd[0]], env=env)
        elif remote_cmd:
            rc = subprocess.call(remote_cmd, env=env)
        else:
            rc = 0
        sys.exit(rc)

    with open(MASTER_PID_FILE, "w", encoding="utf-8") as fh:
        fh.write(str(os.getpid()))

    if len(remote_cmd) >= 4 and remote_cmd[-2] == "--":
        with open(SESSION_FILE, "w", encoding="utf-8") as fh:
            fh.write(f"/tmp/phonon-cuda-server-{remote_cmd[-1]}")

    stop_event = threading.Event()
    listeners = []
    unix_srv = None

    if ctrl_sock:
        if os.path.exists(ctrl_sock):
            os.unlink(ctrl_sock)
        unix_srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        unix_srv.bind(ctrl_sock)
        unix_srv.listen(8)
        unix_srv.settimeout(0.2)

    proc = subprocess.Popen(
        remote_cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=sys.stderr,
        env=env,
    )

    def forward_stdin():
        try:
            while True:
                chunk = os.read(0, 4096)
                if not chunk:
                    break
                proc.stdin.write(chunk)
                proc.stdin.flush()
        except Exception:
            pass
        finally:
            try:
                proc.stdin.close()
            except Exception:
                pass

    def forward_stdout():
        pending_buf = b""
        delayed_once = False
        try:
            while True:
                chunk = proc.stdout.read1(4096) if hasattr(proc.stdout, "read1") else proc.stdout.read(1)
                if not chunk:
                    if pending_buf:
                        sys.stdout.buffer.write(pending_buf)
                        sys.stdout.buffer.flush()
                    break
                if HANDSHAKE_DELAY_SECS > 0 and not delayed_once:
                    pending_buf += chunk
                    if b"PHONON_CUDA_READY " in pending_buf and b"\n" in pending_buf.split(b"PHONON_CUDA_READY ", 1)[1]:
                        delayed_once = True
                        with open(HANDSHAKE_IN_FLIGHT_FILE, "w", encoding="utf-8") as mf:
                            mf.write("1")
                        time.sleep(HANDSHAKE_DELAY_SECS)
                        sys.stdout.buffer.write(pending_buf)
                        sys.stdout.buffer.flush()
                        pending_buf = b""
                else:
                    sys.stdout.buffer.write(chunk)
                    sys.stdout.buffer.flush()
        except Exception:
            pass

    threading.Thread(target=forward_stdin, daemon=True).start()
    out_thread = threading.Thread(target=forward_stdout, daemon=True)
    out_thread.start()

    def ctrl_loop():
        while not stop_event.is_set() and unix_srv is not None:
            try:
                conn, _ = unix_srv.accept()
            except socket.timeout:
                continue
            except Exception:
                break
            try:
                msg = json.loads(conn.recv(4096).decode("utf-8").strip())
                if msg.get("op") == "forward":
                    start_tcp_forwarder(int(msg["local_port"]), int(msg["remote_port"]), stop_event, listeners)
                    conn.sendall(b"OK\n")
                elif msg.get("op") == "exit":
                    conn.sendall(b"OK\n")
                    stop_event.set()
                    try:
                        proc.terminate()
                    except Exception:
                        pass
                    break
            except Exception:
                pass
            finally:
                conn.close()

    if unix_srv is not None:
        threading.Thread(target=ctrl_loop, daemon=True).start()

    try:
        rc = proc.wait()
        out_thread.join(timeout=1.0)
    finally:
        stop_event.set()
        for srv in listeners:
            try:
                srv.close()
            except Exception:
                pass
        if unix_srv is not None:
            try:
                unix_srv.close()
            except Exception:
                pass
        if ctrl_sock and os.path.exists(ctrl_sock):
            try:
                os.unlink(ctrl_sock)
            except Exception:
                pass
        with open(MASTER_EXITED_FILE, "w", encoding="utf-8") as ef:
            ef.write(str(rc))

    sys.exit(rc)


if __name__ == "__main__":
    main()
"#;
