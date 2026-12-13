use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use phonon_cuda_ssh::{
    CANONICAL_SAMPLE_RATE, ComputeTarget, CudaBootstrapStage, CudaSshConfig, CudaSshManager,
    CudaStatus, LocalHardwareConfig, SpeechRouter, SshTarget, decode_wav_to_mono_f32,
};
use tempfile::TempDir;

struct FakeSshHarness {
    _temp_dir: TempDir,
    fake_ssh_bin: PathBuf,
    pid_record_file: PathBuf,
    session_record_file: PathBuf,
    master_pid_file: PathBuf,
}

impl FakeSshHarness {
    /// Build a hermetic OpenSSH simulator (`fake-ssh`) + mock `audiocpp_server` v0.9.8 runtime
    /// inside an isolated `TempDir`.
    ///
    /// If `install_mock_audiocpp` is `false`, `AUDIOCPP_HOME` points to an empty directory so
    /// Priority 2 (`$SESSION_DIR/ephemeral_cuda_server.py`) is exercised instead!
    fn new(install_mock_audiocpp: bool) -> Self {
        let temp_dir = tempfile::Builder::new()
            .prefix("phonon-fake-ssh-test-")
            .tempdir()
            .expect("create fake-ssh tempdir");

        let runtime_dir = temp_dir.path().join("audiocpp-runtime");
        let models_dir = temp_dir.path().join("audiocpp-models");
        fs::create_dir_all(&runtime_dir).expect("create runtime dir");
        fs::create_dir_all(&models_dir).expect("create models dir");

        let pid_record_file = temp_dir.path().join("remote_server.pid");
        let session_record_file = temp_dir.path().join("remote_session_dir.txt");
        let master_pid_file = temp_dir.path().join("fake_ssh_master.pid");

        if install_mock_audiocpp {
            let mock_audiocpp = runtime_dir.join("audiocpp_server");
            fs::write(&mock_audiocpp, MOCK_AUDIOCPP_SERVER_PY).expect("write mock audiocpp");
            fs::set_permissions(&mock_audiocpp, fs::Permissions::from_mode(0o755))
                .expect("chmod mock audiocpp");
        }

        let fake_ssh_bin = temp_dir.path().join("fake-ssh");
        let fake_ssh_source = FAKE_SSH_SCRIPT_TEMPLATE
            .replace("__RUNTIME_DIR__", &runtime_dir.display().to_string())
            .replace("__MODELS_DIR__", &models_dir.display().to_string())
            .replace("__PID_FILE__", &pid_record_file.display().to_string())
            .replace(
                "__SESSION_FILE__",
                &session_record_file.display().to_string(),
            )
            .replace("__MASTER_PID_FILE__", &master_pid_file.display().to_string());

        fs::write(&fake_ssh_bin, fake_ssh_source).expect("write fake-ssh");
        fs::set_permissions(&fake_ssh_bin, fs::Permissions::from_mode(0o755))
            .expect("chmod fake-ssh");

        Self {
            _temp_dir: temp_dir,
            fake_ssh_bin,
            pid_record_file,
            session_record_file,
            master_pid_file,
        }
    }

    fn ssh_config(&self) -> CudaSshConfig {
        CudaSshConfig::default()
            .with_ssh_program(&self.fake_ssh_bin)
            .with_allow_mock_cuda(true)
    }

    fn recorded_remote_server_pid(&self) -> Option<u32> {
        fs::read_to_string(&self.pid_record_file)
            .ok()
            .and_then(|s| s.trim().parse::<u32>().ok())
    }

    fn recorded_master_pid(&self) -> Option<u32> {
        fs::read_to_string(&self.master_pid_file)
            .ok()
            .and_then(|s| s.trim().parse::<u32>().ok())
    }

    fn recorded_session_dir(&self) -> Option<PathBuf> {
        fs::read_to_string(&self.session_record_file)
            .ok()
            .map(|s| PathBuf::from(s.trim()))
            .filter(|p| !p.as_os_str().is_empty())
    }
}

fn is_pid_alive(pid: u32) -> bool {
    Command::new("kill")
        .arg("-0")
        .arg(pid.to_string())
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

fn wait_until_pid_dead_and_dir_gone(pid: Option<u32>, dir: &Path, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        let dir_gone = !dir.exists();
        let pid_dead = pid.map(|p| !is_pid_alive(p)).unwrap_or(true);
        if dir_gone && pid_dead {
            return true;
        }
        thread::sleep(Duration::from_millis(50));
    }
    !dir.exists() && pid.map(|p| !is_pid_alive(p)).unwrap_or(true)
}

#[test]
fn end_to_end_fake_ssh_bootstrap_catalog_install_synthesis_and_explicit_cleanup() {
    let harness = FakeSshHarness::new(true);
    let router = SpeechRouter::with_configs(harness.ssh_config(), LocalHardwareConfig::default())
        .with_install_poll_interval(Duration::from_millis(40));

    let observed_stages: Arc<Mutex<Vec<CudaStatus>>> = Arc::new(Mutex::new(Vec::new()));
    let stages_clone = Arc::clone(&observed_stages);

    let target = ComputeTarget::parse("ubuntu@10.0.0.5:2222").expect("parse target");
    let connected = router
        .connect_target(
            target,
            Some(&move |st| {
                if let Ok(mut guard) = stages_clone.lock() {
                    guard.push(st);
                }
            }),
        )
        .expect("connect fake-ssh CUDA session");

    let (tunnel_url, remote_session_dir) = match connected {
        CudaStatus::ConnectedCudaSsh {
            ref target,
            ref gpu_name,
            ref local_tunnel_url,
            ref remote_session_dir,
            ref remote_engine,
        } => {
            assert_eq!(target, "ubuntu@10.0.0.5:2222");
            assert!(
                gpu_name.contains("RTX 4090"),
                "Expected mocked RTX 4090 GPU name, got {gpu_name}"
            );
            assert_eq!(remote_engine, "audio.cpp");
            assert!(local_tunnel_url.starts_with("http://127.0.0.1:"));
            assert!(remote_session_dir.starts_with("/tmp/phonon-cuda-server-"));
            (local_tunnel_url.clone(), PathBuf::from(remote_session_dir))
        }
        other => panic!("Expected ConnectedCudaSsh, got {other:?}"),
    };

    // Verify all bootstrap stages were emitted in order.
    {
        let history = observed_stages.lock().expect("lock stages");
        assert!(history.iter().any(|s| matches!(
            s,
            CudaStatus::ConnectingSsh {
                stage: CudaBootstrapStage::Handshaking,
                ..
            }
        )));
        assert!(history.iter().any(|s| matches!(
            s,
            CudaStatus::ConnectingSsh {
                stage: CudaBootstrapStage::ProbingNvidiaGpu,
                ..
            }
        )));
        assert!(history.iter().any(|s| matches!(
            s,
            CudaStatus::ConnectingSsh {
                stage: CudaBootstrapStage::StartingRemoteServer,
                ..
            }
        )));
        assert!(history.iter().any(|s| matches!(
            s,
            CudaStatus::ConnectingSsh {
                stage: CudaBootstrapStage::OpeningEncryptedTunnel,
                ..
            }
        )));
        assert!(history.iter().any(|s| matches!(
            s,
            CudaStatus::ConnectingSsh {
                stage: CudaBootstrapStage::VerifyingHealth,
                ..
            }
        )));
    }

    // Verify remote workspace and server PID actually exist on disk right now.
    assert!(
        remote_session_dir.is_dir(),
        "Remote session dir must exist while connected"
    );
    let remote_pid = harness
        .recorded_remote_server_pid()
        .expect("mock audiocpp_server recorded PID");
    assert!(
        is_pid_alive(remote_pid),
        "Remote audiocpp_server PID {remote_pid} must be alive while connected"
    );

    // Verify catalog lookup uses embedded `audio_cpp_catalog.json` human-readable titles.
    let catalog = router
        .list_speech_catalog(None)
        .expect("list_speech_catalog over SSH tunnel");
    assert!(
        catalog
            .iter()
            .any(|c| c.id == "gradium_phonon_31m_en_q8_0"
                && c.name == "Phonon 31m English Q8_0 GGUF"
                && c.installed),
        "Expected Phonon 31m in catalog, got {catalog:?}"
    );
    assert!(
        catalog
            .iter()
            .any(|c| c.id == "kokoro_82m_q8_0" && c.name == "Kokoro 82M Q8_0 GGUF" && !c.installed),
        "Expected installable Kokoro 82M in catalog, got {catalog:?}"
    );

    // Verify `configure_speech` installs, polls progress, loads, and tests `"Speech model ready."`.
    let install_phases: Arc<Mutex<Vec<(String, i32)>>> = Arc::new(Mutex::new(Vec::new()));
    let phases_clone = Arc::clone(&install_phases);
    let configured = router
        .configure_speech(
            None,
            "kokoro_82m_q8_0",
            Some(&move |phase, pct| {
                if let Ok(mut g) = phases_clone.lock() {
                    g.push((phase.to_string(), pct));
                }
            }),
        )
        .expect("configure_speech over SSH tunnel");
    assert_eq!(configured.speech_backend, tunnel_url);
    let model_info = configured.speech_model.expect("configured model info");
    assert_eq!(model_info.repo, "kokoro_82m_q8_0");
    assert_eq!(model_info.engine, "audio.cpp");
    assert_eq!(model_info.device, "cuda");
    assert!(model_info.managed);
    assert!(model_info.voices.contains(&"Easton".to_string()));
    {
        let phases = install_phases.lock().expect("lock install phases");
        assert!(phases.iter().any(|(p, _)| p == "downloading"));
        assert!(phases.iter().any(|(p, _)| p == "loading"));
    }

    // Synthesize speech through the active SSH tunnel!
    let wav = router
        .synthesize("Hello from CUDA.", "Easton", "en", 1.0)
        .expect("synthesize over CUDA SSH tunnel");
    let decoded = decode_wav_to_mono_f32(&wav).expect("decode CUDA WAV");
    assert_eq!(decoded.sample_rate, CANONICAL_SAMPLE_RATE);
    assert_eq!(decoded.channels, 1);
    assert!(decoded.mono_samples.len() > 2000);

    // Disconnect and assert 100% remote & local cleanup completes briskly even after active HTTP keep-alive synthesis!
    let disconnect_started = Instant::now();
    router
        .disconnect_and_cleanup()
        .expect("disconnect_and_cleanup");
    let disconnect_elapsed = disconnect_started.elapsed();
    assert!(
        disconnect_elapsed < Duration::from_millis(800),
        "Fast-path SSH disconnect_and_cleanup should finish briskly without hitting shutdown_timeout, took {disconnect_elapsed:?}"
    );

    assert!(
        wait_until_pid_dead_and_dir_gone(
            Some(remote_pid),
            &remote_session_dir,
            Duration::from_secs(3)
        ),
        "Remote session dir {:?} and PID {} must be 100% removed and terminated!",
        remote_session_dir,
        remote_pid
    );
}

#[test]
fn drop_and_sudden_eof_crash_both_guarantee_zero_remote_orphans() {
    // Part A: Test implicit `Drop` cleanup on `CudaSshManager` (including macOS <40-byte socket check).
    let harness_drop = FakeSshHarness::new(true);
    let (session_dir_a, control_dir_a, remote_pid_a) = {
        let target = SshTarget::parse("ssh://ubuntu@10.0.0.5:2222").expect("parse target");
        let mgr = CudaSshManager::connect_with_config(target, harness_drop.ssh_config(), |_| {})
            .expect("connect CudaSshManager");

        let sock_len = mgr.control_socket().to_string_lossy().len();
        assert!(
            sock_len < 40,
            "Control socket path `{}` ({sock_len} bytes) must be < 40 bytes for macOS SUN_LEN",
            mgr.control_socket().display()
        );

        let s_dir = PathBuf::from(mgr.remote_session_dir());
        let c_dir = mgr.control_dir().to_path_buf();
        let pid = harness_drop
            .recorded_remote_server_pid()
            .expect("recorded remote server PID");
        assert!(s_dir.is_dir());
        assert!(c_dir.is_dir());
        assert!(is_pid_alive(pid));
        (s_dir, c_dir, pid)
        // `mgr` drops here without explicit `disconnect_and_cleanup()`!
    };

    assert!(
        !control_dir_a.exists(),
        "Local /tmp/phonon-ssh-<short> control dir must be removed on Drop"
    );
    assert!(
        wait_until_pid_dead_and_dir_gone(
            Some(remote_pid_a),
            &session_dir_a,
            Duration::from_secs(3)
        ),
        "Drop must terminate remote server PID {} and remove {:?}",
        remote_pid_a,
        session_dir_a
    );

    // Part B: Test sudden EOF / SIGKILL crash on SSH transport + mid-session automatic LocalHardware fallback!
    let harness_crash = FakeSshHarness::new(false); // Also exercises Priority 2 (`ephemeral_cuda_server.py`)!
    let router =
        SpeechRouter::with_configs(harness_crash.ssh_config(), LocalHardwareConfig::default());

    let connected = router
        .connect_target(
            ComputeTarget::parse("user@gpu-box").expect("parse gpu-box"),
            None,
        )
        .expect("connect via Priority 2 python-cuda worker");

    let session_dir_b = match connected {
        CudaStatus::ConnectedCudaSsh {
            remote_session_dir,
            remote_engine,
            ..
        } => {
            assert_eq!(
                remote_engine, "python-cuda",
                "Should automatically use Priority 2 ephemeral_cuda_server.py when audiocpp_server is absent"
            );
            PathBuf::from(remote_session_dir)
        }
        other => panic!("Expected ConnectedCudaSsh, got {other:?}"),
    };
    assert!(session_dir_b.join("ephemeral_cuda_server.py").is_file());

    // First synthesis succeeds over the Priority 2 ephemeral Python CUDA worker.
    let wav1 = router
        .synthesize("Hello from ephemeral Python CUDA.", "Easton", "en", 1.0)
        .expect("synthesize over Priority 2 worker");
    assert!(decode_wav_to_mono_f32(&wav1).is_ok());

    // Now simulate sudden Wi-Fi drop / SIGKILL of the local SSH master process (`kill -9`)!
    let master_pid = harness_crash
        .recorded_master_pid()
        .expect("fake-ssh master PID");
    let _ = Command::new("kill")
        .arg("-9")
        .arg(master_pid.to_string())
        .status();

    // Remote `bash -s` immediately sees EOF on stdin, runs `trap cleanup EXIT`, kills Python server,
    // and deletes `/tmp/phonon-cuda-server-<session_id>` with zero intervention from the Mac!
    assert!(
        wait_until_pid_dead_and_dir_gone(None, &session_dir_b, Duration::from_secs(4)),
        "Sudden SSH EOF must trigger remote trap cleanup and delete {:?}",
        session_dir_b
    );

    // Next `router.synthesize(...)` call detects the dead SSH tunnel, cleans up local state,
    // and AUTOMATICALLY falls back to local Mac/Linux hardware without dropping a word!
    let wav_fallback = router
        .synthesize("Seamless fallback to local hardware.", "Easton", "en", 1.0)
        .expect("automatic mid-session local hardware fallback");
    let decoded_fb = decode_wav_to_mono_f32(&wav_fallback).expect("decode fallback WAV");
    assert_eq!(decoded_fb.sample_rate, CANONICAL_SAMPLE_RATE);
    assert!(matches!(
        router.status(),
        CudaStatus::FallbackLocalAfterError { .. }
    ));
    assert_eq!(router.active_target(), ComputeTarget::LocalHardware);

    let _ = harness_crash.recorded_session_dir();
}

#[test]
fn clean_error_and_fallback_when_remote_host_has_no_nvidia_gpu() {
    let harness = FakeSshHarness::new(true);
    // Tell fake-ssh NOT to force PHONON_ALLOW_MOCK_CUDA=1 and simulate missing nvidia-smi.
    let no_gpu_ssh = harness._temp_dir.path().join("fake-ssh-no-gpu");
    let script = fs::read_to_string(&harness.fake_ssh_bin)
        .expect("read fake-ssh")
        .replace(
            "env[\"PHONON_ALLOW_MOCK_CUDA\"] = \"1\"",
            "env.pop(\"PHONON_ALLOW_MOCK_CUDA\", None)\n    env[\"PATH\"] = \"/usr/bin:/bin\"",
        );
    fs::write(&no_gpu_ssh, script).expect("write fake-ssh-no-gpu");
    fs::set_permissions(&no_gpu_ssh, fs::Permissions::from_mode(0o755)).expect("chmod");

    let cfg = CudaSshConfig::default()
        .with_ssh_program(&no_gpu_ssh)
        .with_allow_mock_cuda(false);

    let target = SshTarget::parse("ubuntu@non-cuda-box").expect("parse target");
    let err = CudaSshManager::connect_with_config(target.clone(), cfg.clone(), |_| {})
        .expect_err("must fail cleanly when no NVIDIA GPU is available");
    let msg = err.to_string();
    assert!(
        msg.contains("NO_NVIDIA_GPU"),
        "Expected NO_NVIDIA_GPU diagnostic, got: {msg}"
    );

    if let Some(s_dir) = harness.recorded_session_dir() {
        assert!(
            !s_dir.exists(),
            "Failed GPU check must still clean up remote session dir {s_dir:?}"
        );
    }

    // And `connect_target_or_fallback_local` gracefully falls back to local Mac/Linux hardware!
    let router = SpeechRouter::with_configs(cfg, LocalHardwareConfig::default());
    let status = router
        .connect_target_or_fallback_local(ComputeTarget::RemoteCudaSsh(target), None)
        .expect("fallback local");
    assert!(matches!(status, CudaStatus::FallbackLocalAfterError { .. }));
}

#[test]
fn direct_http_target_and_api_tts_fallback_synthesize_clean_wav() {
    use std::net::TcpListener;
    use std::process::Stdio;

    let tmp = tempfile::Builder::new()
        .prefix("phonon-direct-http-test-")
        .tempdir()
        .expect("tempdir");

    let listener = TcpListener::bind("127.0.0.1:0").expect("bind ephemeral port");
    let port = listener.local_addr().expect("local_addr").port();
    drop(listener);

    // Spawn a minimal FastAPI-compatible `/api/health` + `/api/tts` mock server (returns 404 on `/v1/audio/speech`).
    let srv_script = tmp.path().join("direct_api_tts.py");
    let py_code = format!(
        r#"import json, math, struct
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

def wav():
    sr = 24000
    samples = [int(7000 * math.sin(2.0 * math.pi * 160.0 * i / sr)) for i in range(3600)]
    pcm = struct.pack(f"<{{len(samples)}}h", *samples)
    hdr = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(pcm), b"WAVE", b"fmt ", 16, 1, 1, sr, sr * 2, 2, 16, b"data", len(pcm))
    return hdr + pcm

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/api/health":
            b = json.dumps({{"status": "ok"}}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
        else:
            self.send_response(404); self.end_headers()
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        if n: self.rfile.read(n)
        if self.path == "/api/tts":
            w = wav()
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(w)))
            self.end_headers()
            self.wfile.write(w)
        else:
            self.send_response(404); self.end_headers()

ThreadingHTTPServer(("127.0.0.1", {port}), H).serve_forever()
"#
    );
    fs::write(&srv_script, py_code).expect("write direct server");

    let mut child = Command::new("python3")
        .arg(&srv_script)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn direct server");

    // Wait briefly for server bind.
    let base_url = format!("http://127.0.0.1:{port}");
    let router = SpeechRouter::new();
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut connected = false;
    while Instant::now() < deadline {
        if let Ok(st) = router.connect_direct_url(&format!("{base_url}/")) {
            assert_eq!(st, CudaStatus::ConnectedDirectUrl { base_url: base_url.clone() });
            connected = true;
            break;
        }
        thread::sleep(Duration::from_millis(50));
    }
    assert!(connected, "Failed to connect to direct HTTP mock server");

    let wav_res = router.synthesize("Direct HTTP fallback to /api/tts.", "Easton", "en", 1.0);
    let _ = child.kill();
    let _ = child.wait();

    let wav = wav_res.expect("synthesize over DirectHttp /api/tts");
    let decoded = decode_wav_to_mono_f32(&wav).expect("decode DirectHttp WAV");
    assert_eq!(decoded.sample_rate, CANONICAL_SAMPLE_RATE);
    assert_eq!(decoded.channels, 1);
    assert_eq!(decoded.mono_samples.len(), 3600);
}

// ---------------------------------------------------------------------------
// Embedded Python scripts for `fake-ssh` and mock `audiocpp_server`
// ---------------------------------------------------------------------------

const MOCK_AUDIOCPP_SERVER_PY: &str = r#"#!/usr/bin/env python3
import json
import math
import os
import signal
import struct
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

def parse_arg(flag, default):
    if flag in sys.argv:
        idx = sys.argv.index(flag)
        if idx + 1 < len(sys.argv):
            return sys.argv[idx + 1]
    return default

HOST = parse_arg("--host", "127.0.0.1")
PORT = int(parse_arg("--port", "8765"))
BACKEND = parse_arg("--backend", "cuda")

PID_RECORD = os.environ.get("PHONON_TEST_PID_FILE", "")
if PID_RECORD:
    with open(PID_RECORD, "w", encoding="utf-8") as fh:
        fh.write(str(os.getpid()))

LOADED_MODELS = {"gradium_phonon_31m_en_q8_0"}
INSTALL_POLLS = {}


def make_wav(text):
    sr = 24000
    n = max(2400, min(sr, len(text) * 320))
    samples = []
    for i in range(n):
        env = min(1.0, i / 300.0, (n - i) / 300.0)
        val = 0.25 * env * math.sin(2.0 * math.pi * 165.0 * (i / sr))
        samples.append(int(round(val * 32767.0)))
    pcm = struct.pack(f"<{len(samples)}h", *samples)
    hdr = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + len(pcm),
        b"WAVE",
        b"fmt ",
        16,
        1,
        1,
        sr,
        sr * 2,
        2,
        16,
        b"data",
        len(pcm),
    )
    return hdr + pcm


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _json(self, code, data):
        raw = json.dumps(data).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        sp = urlsplit(self.path)
        qs = parse_qs(sp.query)
        if sp.path == "/health":
            self._json(200, {"status": "ok", "backend": BACKEND, "version": "0.9.8", "ui_management": True})
        elif sp.path == "/v1/models":
            self._json(
                200,
                {
                    "object": "list",
                    "data": [
                        {"id": mid, "object": "model", "task": "tts", "mode": "offline"}
                        for mid in sorted(LOADED_MODELS)
                    ],
                },
            )
        elif sp.path == "/v1/ui/models/package-sizes":
            self._json(
                200,
                {
                    "data": [
                        {
                            "id": "gradium_phonon_31m_en_q8_0",
                            "installed": True,
                            "load_target": "gradium/phonon-31m-en",
                        },
                        {
                            "id": "kokoro_82m_q8_0",
                            "installed": "kokoro_82m_q8_0" in LOADED_MODELS,
                            "load_target": True,
                        },
                    ]
                },
            )
        elif sp.path == "/v1/ui/models/install-status":
            pkg = (qs.get("id") or [""])[0]
            count = INSTALL_POLLS.get(pkg, 0)
            if count == 0:
                self._json(200, {"id": pkg, "state": "idle", "progress_percent": 0})
            elif count == 1:
                INSTALL_POLLS[pkg] = 2
                self._json(200, {"id": pkg, "state": "running", "progress_percent": 55})
            else:
                self._json(200, {"id": pkg, "state": "complete", "progress_percent": 100})
        elif sp.path == "/v1/audio/voices":
            self._json(200, {"voices": ["Easton", "Emma", "Jack", "Kelly"]})
        else:
            self._json(404, {"error": {"message": "Not found"}})

    def do_POST(self):
        sp = urlsplit(self.path)
        n = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(n).decode("utf-8")) if n > 0 else {}
        if sp.path == "/v1/ui/models/install":
            pkg = body.get("id", "")
            INSTALL_POLLS[pkg] = 1
            self._json(200, {"id": pkg, "state": "running", "progress_percent": 15})
        elif sp.path == "/v1/models/load":
            pkg = body.get("id") or body.get("package_id")
            if pkg:
                LOADED_MODELS.add(pkg)
            self._json(200, {"status": "loaded", "id": pkg})
        elif sp.path == "/v1/audio/speech":
            model = body.get("model", "")
            if model not in LOADED_MODELS:
                self._json(404, {"error": {"message": f"Model {model} not loaded"}})
                return
            wav = make_wav(body.get("input", "hello"))
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(wav)))
            self.end_headers()
            self.wfile.write(wav)
        else:
            self._json(404, {"error": {"message": "Not found"}})


def main():
    httpd = ThreadingHTTPServer((HOST, PORT), Handler)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    httpd.serve_forever()


if __name__ == "__main__":
    main()
"#;

const FAKE_SSH_SCRIPT_TEMPLATE: &str = r#"#!/usr/bin/env python3
import json
import os
import select
import signal
import socket
import subprocess
import sys
import threading

RUNTIME_DIR = "__RUNTIME_DIR__"
MODELS_DIR = "__MODELS_DIR__"
PID_FILE = "__PID_FILE__"
SESSION_FILE = "__SESSION_FILE__"
MASTER_PID_FILE = "__MASTER_PID_FILE__"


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

    if "--" not in argv:
        sys.stderr.write("SECURITY VIOLATION: missing '--' before host\n")
        sys.exit(99)

    dd_idx = argv.index("--")
    opts = argv[:dd_idx]
    rest = argv[dd_idx + 1 :]
    if not rest or rest[0].startswith("-"):
        sys.stderr.write("SECURITY VIOLATION: missing or hyphenated host\n")
        sys.exit(98)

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
        sys.stderr.write(f"Control socket error: {reply}\n")
        sys.exit(1)
    sys.exit(0)


def main():
    is_master, ctrl_sock, ctrl_op, forward_spec, remote_cmd = parse_cli(sys.argv[1:])

    if ctrl_op == "forward":
        # forward_spec: 127.0.0.1:<local_port>:127.0.0.1:<remote_port>
        parts = (forward_spec or "").split(":")
        local_port = int(parts[1])
        remote_port = int(parts[3])
        send_ctrl_msg(ctrl_sock, {"op": "forward", "local_port": local_port, "remote_port": remote_port})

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

    # One-shot command (e.g. broken-pipe safety sweep `rm -rf /tmp/phonon-cuda-server-<hex>`)
    if not is_master:
        if len(remote_cmd) == 1:
            rc = subprocess.call(["bash", "-c", remote_cmd[0]], env=env)
        elif remote_cmd:
            rc = subprocess.call(remote_cmd, env=env)
        else:
            rc = 0
        sys.exit(rc)

    # Master mode: record PID, bind Unix control socket, and spawn `bash -s -- <session_id>`.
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
        try:
            while True:
                chunk = proc.stdout.read1(4096) if hasattr(proc.stdout, "read1") else proc.stdout.read(1)
                if not chunk:
                    break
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
                raw = conn.recv(4096).decode("utf-8").strip()
                msg = json.loads(raw)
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
            except Exception as exc:
                try:
                    conn.sendall(f"ERR {exc}\n".encode("utf-8"))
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

    sys.exit(rc)


if __name__ == "__main__":
    main()
"#;
