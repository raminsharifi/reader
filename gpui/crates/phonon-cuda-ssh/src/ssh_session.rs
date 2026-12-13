//! VS Code Server-style automatic Remote CUDA over SSH orchestrator.
//!
//! Responsibilities:
//! 1. Create a short `< 40`-byte `0700` control directory `/tmp/phonon-ssh-<8hex>` (staying well
//!    under macOS's 104-byte `SUN_LEN` Unix domain socket path limit).
//! 2. Authenticate once using OpenSSH `ControlMaster` (`-M -S <ctrl_sock>`) and stream a
//!    self-contained remote bootstrap script to `bash -s -- <session_id>` while keeping `stdin`
//!    open as a live liveness & shutdown channel.
//! 3. On the remote CUDA machine: set `umask 077`, create `/tmp/phonon-cuda-server-<session_id>`,
//!    install `trap cleanup EXIT INT TERM HUP PIPE`, verify NVIDIA GPU via `nvidia-smi`, bind
//!    `audiocpp_server` (or an ephemeral Python CUDA worker) strictly to `127.0.0.1:<remote_port>`,
//!    wait for readiness, and block on `stdin` until `"SHUTDOWN"` or EOF (Wi-Fi loss / `SIGKILL`).
//! 4. Dynamically attach `-O forward -L 127.0.0.1:<local_port>:127.0.0.1:<remote_port>` onto the
//!    authenticated master socket (with direct `-N -L` fallback), verify `/health` or `/v1/models`
//!    over HTTP, and guarantee 100% remote & local teardown on `disconnect_and_cleanup()` / `Drop`.

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::thread;
use std::time::{Duration, Instant};

use reqwest::blocking::Client;
use reqwest::redirect::Policy;
use serde::{Deserialize, Serialize};
use thiserror::Error;
use uuid::Uuid;

use crate::target::{SshTarget, TargetParseError, validate_hex_session_id};

/// Fine-grained stage during remote SSH CUDA bootstrap.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CudaBootstrapStage {
    Handshaking,
    ProbingNvidiaGpu,
    StartingRemoteServer,
    OpeningEncryptedTunnel,
    VerifyingHealth,
}

/// Alias matching UI connection stage terminology.
pub type CudaConnectionStage = CudaBootstrapStage;

/// High-level speech compute connection state surfaced to the Phonon Desktop UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum CudaStatus {
    /// On macOS before the user selects Remote CUDA vs Local Hardware.
    #[default]
    PromptPending,
    /// Using the local Mac or Linux machine's own hardware.
    UsingLocalHardware { engine_label: String },
    /// Actively bootstrapping & tunneling to a remote CUDA machine over SSH.
    ConnectingSsh {
        target: String,
        stage: CudaBootstrapStage,
    },
    /// Connected to a remote CUDA speech backend over an encrypted SSH loopback tunnel.
    ConnectedCudaSsh {
        target: String,
        gpu_name: String,
        local_tunnel_url: String,
        remote_session_dir: String,
        remote_engine: String,
    },
    /// Connected directly to a user-provided HTTP/HTTPS speech backend URL.
    ConnectedDirectUrl { base_url: String },
    /// Tearing down the SSH tunnel and cleaning up remote temporary files & processes.
    CleaningUp { target: String },
    /// Automatically fell back to local Mac/Linux hardware after a remote connection error/drop.
    FallbackLocalAfterError { error: String, engine_label: String },
}

/// Structured JSON payload emitted by the remote bootstrap script on `PHONON_CUDA_READY`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CudaReadyPayload {
    pub session_id: String,
    pub remote_port: u16,
    pub gpu_name: String,
    pub session_dir: String,
    pub engine: String,
}

/// Errors occurring during SSH CUDA connection, tunneling, or teardown.
#[derive(Debug, Error)]
pub enum CudaSshError {
    #[error("Invalid SSH target: {0}")]
    InvalidTarget(#[from] TargetParseError),

    #[error("Failed to create local 0700 SSH control directory: {0}")]
    ControlDirCreation(String),

    #[error("Failed to spawn OpenSSH binary `{program}`: {detail}")]
    SshSpawnFailed { program: String, detail: String },

    #[error("Failed to send remote CUDA bootstrap script over SSH stdin: {0}")]
    BootstrapWriteFailed(String),

    #[error("Remote CUDA bootstrap failed on `{target}`: {detail}")]
    RemoteBootstrapFailed { target: String, detail: String },

    #[error("Timed out after {seconds}s waiting for remote CUDA server on `{target}` ({detail})")]
    StartupTimeout {
        target: String,
        seconds: u64,
        detail: String,
    },

    #[error("Failed to establish encrypted loopback port forward for `{target}`: {detail}")]
    TunnelForwardFailed { target: String, detail: String },

    #[error("SSH tunnel opened, but remote speech server health check failed at `{url}`: {detail}")]
    HealthCheckFailed { url: String, detail: String },
}

/// Runtime configuration for [`CudaSshManager`], allowing injectable `ssh` binaries in tests.
#[derive(Debug, Clone)]
pub struct CudaSshConfig {
    /// Path or binary name for OpenSSH client (defaults to `"ssh"`).
    pub ssh_program: PathBuf,
    /// Maximum wall-clock wait for `PHONON_CUDA_READY` from remote host.
    pub startup_timeout: Duration,
    /// Maximum wait for HTTP `/health` or `/v1/models` over the forwarded local loopback port.
    pub health_timeout: Duration,
    /// Maximum graceful wait after sending `"SHUTDOWN\n"` before force-killing SSH.
    pub shutdown_timeout: Duration,
    /// Allow remote script to use mock CUDA mode when `nvidia-smi` is absent (for hermetic tests).
    pub allow_mock_cuda: bool,
}

impl Default for CudaSshConfig {
    fn default() -> Self {
        let ssh_program = std::env::var_os("PHONON_SSH_PROGRAM")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("ssh"));
        Self {
            ssh_program,
            startup_timeout: Duration::from_secs(45),
            health_timeout: Duration::from_secs(12),
            shutdown_timeout: Duration::from_millis(2_500),
            allow_mock_cuda: false,
        }
    }
}

impl CudaSshConfig {
    /// Override the `ssh` binary path (e.g., pointing to a hermetic `fake-ssh` script in tests).
    pub fn with_ssh_program(mut self, program: impl Into<PathBuf>) -> Self {
        self.ssh_program = program.into();
        self
    }

    /// Enable or disable mock CUDA allowance in the remote bootstrap script.
    pub fn with_allow_mock_cuda(mut self, allow: bool) -> Self {
        self.allow_mock_cuda = allow;
        self
    }
}

enum SshStdoutEvent {
    Line(String),
    Eof,
}

/// Active VS Code Server-style remote CUDA SSH session and encrypted loopback tunnel.
///
/// Dropping [`CudaSshManager`] automatically triggers [`CudaSshManager::disconnect_and_cleanup`]
/// if not already disconnected.
pub struct CudaSshManager {
    target: SshTarget,
    config: CudaSshConfig,
    session_id: String,
    control_dir: PathBuf,
    control_socket: PathBuf,
    local_port: u16,
    remote_port: u16,
    local_tunnel_url: String,
    gpu_name: String,
    remote_session_dir: String,
    remote_engine: String,
    status: CudaStatus,

    master_child: Option<Child>,
    tunnel_child: Option<Child>,
    remote_stdin: Option<ChildStdin>,
    stdout_rx: Option<mpsc::Receiver<SshStdoutEvent>>,
    cleaned_flag: Arc<AtomicBool>,
    stderr_lines: Arc<Mutex<Vec<String>>>,
    disconnected: bool,
}

impl std::fmt::Debug for CudaSshManager {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CudaSshManager")
            .field("target", &self.target.display_address())
            .field("session_id", &self.session_id)
            .field("local_tunnel_url", &self.local_tunnel_url)
            .field("gpu_name", &self.gpu_name)
            .field("remote_engine", &self.remote_engine)
            .field("remote_session_dir", &self.remote_session_dir)
            .field("disconnected", &self.disconnected)
            .finish()
    }
}

impl CudaSshManager {
    /// Connect to `target` using default OpenSSH settings, reporting stages to `progress_cb`.
    pub fn connect<F>(target: SshTarget, progress_cb: F) -> Result<Self, CudaSshError>
    where
        F: FnMut(CudaStatus),
    {
        Self::connect_with_config(target, CudaSshConfig::default(), progress_cb)
    }

    /// Connect to `target` with custom [`CudaSshConfig`] (such as an injectable `fake-ssh` binary).
    pub fn connect_with_config<F>(
        target: SshTarget,
        config: CudaSshConfig,
        mut progress_cb: F,
    ) -> Result<Self, CudaSshError>
    where
        F: FnMut(CudaStatus),
    {
        target.validate()?;
        let target_label = target.display_address();

        // Generate validated 16-char lowercase hex session ID.
        let uuid_hex = Uuid::new_v4().simple().to_string();
        let session_id = uuid_hex[..16].to_string();
        validate_hex_session_id(&session_id)?;

        // Create short `< 40`-byte 0700 control directory `/tmp/phonon-ssh-<8hex>/c.sock`
        // so macOS's 104-byte `SUN_LEN` Unix socket limit is never exceeded.
        let control_dir = create_short_0700_control_dir()?;
        let control_socket = control_dir.join("c.sock");

        progress_cb(CudaStatus::ConnectingSsh {
            target: target_label.clone(),
            stage: CudaBootstrapStage::Handshaking,
        });

        let master_args = build_master_ssh_args(&target, &control_socket, &session_id)?;
        let mut master_cmd = Command::new(&config.ssh_program);
        master_cmd
            .args(&master_args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());

        let mut master_child = match master_cmd.spawn() {
            Ok(child) => child,
            Err(err) => {
                remove_control_dir_safe(&control_dir);
                return Err(CudaSshError::SshSpawnFailed {
                    program: config.ssh_program.display().to_string(),
                    detail: err.to_string(),
                });
            }
        };

        let mut remote_stdin = match master_child.stdin.take() {
            Some(stdin) => stdin,
            None => {
                let _ = master_child.kill();
                let _ = master_child.wait();
                remove_control_dir_safe(&control_dir);
                return Err(CudaSshError::BootstrapWriteFailed(
                    "SSH child stdin pipe unavailable".to_string(),
                ));
            }
        };

        let stdout_pipe = master_child.stdout.take();
        let stderr_pipe = master_child.stderr.take();

        let cleaned_flag = Arc::new(AtomicBool::new(false));
        let stderr_lines = Arc::new(Mutex::new(Vec::new()));
        let (stdout_tx, stdout_rx) = mpsc::channel();

        if let Some(out) = stdout_pipe {
            let cleaned_clone = Arc::clone(&cleaned_flag);
            thread::spawn(move || {
                let reader = BufReader::new(out);
                for line_res in reader.lines() {
                    match line_res {
                        Ok(line) => {
                            if line.trim() == "PHONON_CUDA_CLEANED" {
                                cleaned_clone.store(true, Ordering::SeqCst);
                            }
                            if stdout_tx.send(SshStdoutEvent::Line(line)).is_err() {
                                break;
                            }
                        }
                        Err(_) => break,
                    }
                }
                let _ = stdout_tx.send(SshStdoutEvent::Eof);
            });
        }

        if let Some(err_out) = stderr_pipe {
            let stderr_store = Arc::clone(&stderr_lines);
            thread::spawn(move || {
                let reader = BufReader::new(err_out);
                for line in reader.lines().map_while(Result::ok) {
                    if let Ok(mut buf) = stderr_store.lock() {
                        if buf.len() >= 64 {
                            buf.remove(0);
                        }
                        buf.push(line);
                    }
                }
            });
        }

        // Stream self-contained bootstrap script over stdin, keeping stdin OPEN as control channel!
        let allow_mock = config.allow_mock_cuda
            || std::env::var("PHONON_ALLOW_MOCK_CUDA")
                .ok()
                .as_deref()
                == Some("1");
        let bootstrap_script =
            generate_remote_bootstrap_script(target.remote_runtime_hint.as_deref(), allow_mock);

        if let Err(err) = remote_stdin
            .write_all(bootstrap_script.as_bytes())
            .and_then(|_| remote_stdin.flush())
        {
            let mut partial = Self::new_partial(
                target,
                config,
                session_id,
                control_dir,
                control_socket,
                master_child,
                None,
                stdout_rx,
                cleaned_flag,
                stderr_lines,
            );
            let _ = partial.disconnect_and_cleanup();
            return Err(CudaSshError::BootstrapWriteFailed(err.to_string()));
        }

        let mut manager = Self::new_partial(
            target,
            config,
            session_id,
            control_dir,
            control_socket,
            master_child,
            Some(remote_stdin),
            stdout_rx,
            cleaned_flag,
            stderr_lines,
        );

        // Wait for PHONON_CUDA_STAGE / PHONON_CUDA_READY lines with bounded startup timeout.
        let ready = match manager.await_remote_ready(&target_label, &mut progress_cb) {
            Ok(payload) => payload,
            Err(err) => {
                let _ = manager.disconnect_and_cleanup();
                return Err(err);
            }
        };

        manager.remote_port = ready.remote_port;
        manager.gpu_name = ready.gpu_name;
        manager.remote_session_dir = ready.session_dir;
        manager.remote_engine = ready.engine;

        // Attach local loopback port forward onto authenticated master socket (with direct `-L` fallback).
        progress_cb(CudaStatus::ConnectingSsh {
            target: target_label.clone(),
            stage: CudaBootstrapStage::OpeningEncryptedTunnel,
        });

        let local_port = match manager.open_loopback_forward(&target_label) {
            Ok(port) => port,
            Err(err) => {
                let _ = manager.disconnect_and_cleanup();
                return Err(err);
            }
        };
        manager.local_port = local_port;
        manager.local_tunnel_url = format!("http://127.0.0.1:{local_port}");

        // Verify HTTP reachability of forwarded local endpoint (`/health` or `/v1/models`).
        progress_cb(CudaStatus::ConnectingSsh {
            target: target_label.clone(),
            stage: CudaBootstrapStage::VerifyingHealth,
        });

        if let Err(err) = manager.verify_tunnel_http_health() {
            let _ = manager.disconnect_and_cleanup();
            return Err(err);
        }

        let connected_status = CudaStatus::ConnectedCudaSsh {
            target: target_label,
            gpu_name: manager.gpu_name.clone(),
            local_tunnel_url: manager.local_tunnel_url.clone(),
            remote_session_dir: manager.remote_session_dir.clone(),
            remote_engine: manager.remote_engine.clone(),
        };
        manager.status = connected_status.clone();
        progress_cb(connected_status);

        Ok(manager)
    }

    #[allow(clippy::too_many_arguments)]
    fn new_partial(
        target: SshTarget,
        config: CudaSshConfig,
        session_id: String,
        control_dir: PathBuf,
        control_socket: PathBuf,
        master_child: Child,
        remote_stdin: Option<ChildStdin>,
        stdout_rx: mpsc::Receiver<SshStdoutEvent>,
        cleaned_flag: Arc<AtomicBool>,
        stderr_lines: Arc<Mutex<Vec<String>>>,
    ) -> Self {
        Self {
            target,
            config,
            session_id,
            control_dir,
            control_socket,
            local_port: 0,
            remote_port: 0,
            local_tunnel_url: String::new(),
            gpu_name: String::new(),
            remote_session_dir: String::new(),
            remote_engine: String::new(),
            status: CudaStatus::PromptPending,
            master_child: Some(master_child),
            tunnel_child: None,
            remote_stdin,
            stdout_rx: Some(stdout_rx),
            cleaned_flag,
            stderr_lines,
            disconnected: false,
        }
    }

    fn await_remote_ready<F>(
        &mut self,
        target_label: &str,
        progress_cb: &mut F,
    ) -> Result<CudaReadyPayload, CudaSshError>
    where
        F: FnMut(CudaStatus),
    {
        let deadline = Instant::now() + self.config.startup_timeout;
        let mut explicit_remote_error: Option<String> = None;

        loop {
            let now = Instant::now();
            if now >= deadline {
                return Err(CudaSshError::StartupTimeout {
                    target: target_label.to_string(),
                    seconds: self.config.startup_timeout.as_secs(),
                    detail: self.recent_stderr_summary(),
                });
            }
            let remaining = deadline.saturating_duration_since(now);
            let wait_slice = remaining.min(Duration::from_millis(250));

            let event = match self.stdout_rx.as_ref() {
                Some(rx) => rx.recv_timeout(wait_slice),
                None => Err(mpsc::RecvTimeoutError::Disconnected),
            };

            match event {
                Ok(SshStdoutEvent::Line(raw_line)) => {
                    let line = raw_line.trim();
                    if let Some(stage_name) = line.strip_prefix("PHONON_CUDA_STAGE ") {
                        let maybe_stage = match stage_name.trim() {
                            "Handshaking" => Some(CudaBootstrapStage::Handshaking),
                            "ProbingNvidiaGpu" => Some(CudaBootstrapStage::ProbingNvidiaGpu),
                            "StartingRemoteServer" => {
                                Some(CudaBootstrapStage::StartingRemoteServer)
                            }
                            _ => None,
                        };
                        if let Some(stage) = maybe_stage {
                            progress_cb(CudaStatus::ConnectingSsh {
                                target: target_label.to_string(),
                                stage,
                            });
                        }
                    } else if let Some(err_msg) = line.strip_prefix("PHONON_CUDA_ERROR ") {
                        explicit_remote_error = Some(err_msg.trim().to_string());
                    } else if let Some(json_str) = line.strip_prefix("PHONON_CUDA_READY ") {
                        let payload: CudaReadyPayload =
                            serde_json::from_str(json_str.trim()).map_err(|e| {
                                CudaSshError::RemoteBootstrapFailed {
                                    target: target_label.to_string(),
                                    detail: format!("Malformed PHONON_CUDA_READY JSON: {e}"),
                                }
                            })?;
                        if payload.session_id != self.session_id {
                            return Err(CudaSshError::RemoteBootstrapFailed {
                                target: target_label.to_string(),
                                detail: format!(
                                    "Mismatched remote session_id `{}`",
                                    payload.session_id
                                ),
                            });
                        }
                        if payload.remote_port == 0 {
                            return Err(CudaSshError::RemoteBootstrapFailed {
                                target: target_label.to_string(),
                                detail: "Remote server reported invalid port 0".to_string(),
                            });
                        }
                        return Ok(payload);
                    }
                }
                Ok(SshStdoutEvent::Eof) | Err(mpsc::RecvTimeoutError::Disconnected) => {
                    let detail = explicit_remote_error.unwrap_or_else(|| {
                        let stderr_info = self.recent_stderr_summary();
                        if stderr_info.is_empty() {
                            "SSH connection closed before remote CUDA server became ready."
                                .to_string()
                        } else {
                            stderr_info
                        }
                    });
                    return Err(CudaSshError::RemoteBootstrapFailed {
                        target: target_label.to_string(),
                        detail,
                    });
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    if let Some(ref err_msg) = explicit_remote_error {
                        return Err(CudaSshError::RemoteBootstrapFailed {
                            target: target_label.to_string(),
                            detail: err_msg.clone(),
                        });
                    }
                    if !self.is_master_running() {
                        let stderr_info = self.recent_stderr_summary();
                        return Err(CudaSshError::RemoteBootstrapFailed {
                            target: target_label.to_string(),
                            detail: if stderr_info.is_empty() {
                                "SSH master process exited unexpectedly.".to_string()
                            } else {
                                stderr_info
                            },
                        });
                    }
                }
            }
        }
    }

    fn open_loopback_forward(&mut self, target_label: &str) -> Result<u16, CudaSshError> {
        let mut last_err = String::new();

        // Primary VS Code Server path: attach `-O forward` dynamically onto the authenticated
        // `ControlMaster` socket with up to 3 local ephemeral port attempts.
        for _attempt in 0..3 {
            let local_port = allocate_ephemeral_loopback_port().map_err(|e| {
                CudaSshError::TunnelForwardFailed {
                    target: target_label.to_string(),
                    detail: format!("Could not bind local loopback ephemeral port: {e}"),
                }
            })?;

            let forward_spec = format!(
                "127.0.0.1:{local_port}:127.0.0.1:{}",
                self.remote_port
            );
            let ctrl_args =
                build_control_forward_args(&self.target, &self.control_socket, &forward_spec)?;

            match Command::new(&self.config.ssh_program)
                .args(&ctrl_args)
                .stdin(Stdio::null())
                .output()
            {
                Ok(output) if output.status.success() => {
                    return Ok(local_port);
                }
                Ok(output) => {
                    last_err = String::from_utf8_lossy(&output.stderr).trim().to_string();
                }
                Err(err) => {
                    last_err = err.to_string();
                }
            }
        }

        // Fallback path when `ControlMaster` multiplexing is disabled on the host:
        // spawn a companion `ssh -N -T -L 127.0.0.1:<local_port>:127.0.0.1:<remote_port>`.
        let local_port = allocate_ephemeral_loopback_port().map_err(|e| {
            CudaSshError::TunnelForwardFailed {
                target: target_label.to_string(),
                detail: format!("Could not bind local loopback ephemeral port: {e}"),
            }
        })?;
        let forward_spec = format!(
            "127.0.0.1:{local_port}:127.0.0.1:{}",
            self.remote_port
        );
        let fallback_args = build_direct_tunnel_args(&self.target, &forward_spec)?;
        let mut child = Command::new(&self.config.ssh_program)
            .args(&fallback_args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| CudaSshError::TunnelForwardFailed {
                target: target_label.to_string(),
                detail: format!(
                    "ControlMaster forward failed ({last_err}) and direct -L fallback failed: {e}"
                ),
            })?;

        // Give direct `-L` fallback a brief check to ensure it didn't exit immediately on bind error.
        thread::sleep(Duration::from_millis(120));
        if let Ok(Some(status)) = child.try_wait() {
            return Err(CudaSshError::TunnelForwardFailed {
                target: target_label.to_string(),
                detail: format!(
                    "ControlMaster forward failed ({last_err}) and fallback tunnel exited with {status}"
                ),
            });
        }
        self.tunnel_child = Some(child);
        Ok(local_port)
    }

    fn verify_tunnel_http_health(&mut self) -> Result<(), CudaSshError> {
        let client = Client::builder()
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(2))
            .timeout(Duration::from_secs(3))
            .build()
            .map_err(|e| CudaSshError::HealthCheckFailed {
                url: self.local_tunnel_url.clone(),
                detail: e.to_string(),
            })?;

        let health_url = format!("{}/health", self.local_tunnel_url);
        let models_url = format!("{}/v1/models", self.local_tunnel_url);
        let deadline = Instant::now() + self.config.health_timeout;
        let mut last_detail = String::from("no response yet");

        while Instant::now() < deadline {
            if !self.is_alive() {
                return Err(CudaSshError::HealthCheckFailed {
                    url: self.local_tunnel_url.clone(),
                    detail: format!(
                        "SSH session terminated during health check ({})",
                        self.recent_stderr_summary()
                    ),
                });
            }

            match client.get(&health_url).send() {
                Ok(resp) if resp.status().is_success() => return Ok(()),
                Ok(resp) if resp.status().as_u16() == 404 => {
                    if let Ok(m_resp) = client.get(&models_url).send()
                        && m_resp.status().is_success()
                    {
                        return Ok(());
                    }
                    last_detail = "HTTP 404 on both /health and /v1/models".to_string();
                }
                Ok(resp) => {
                    last_detail = format!("HTTP {}", resp.status());
                }
                Err(err) => {
                    last_detail = err.to_string();
                }
            }

            thread::sleep(Duration::from_millis(100));
        }

        Err(CudaSshError::HealthCheckFailed {
            url: self.local_tunnel_url.clone(),
            detail: last_detail,
        })
    }

    fn is_master_running(&mut self) -> bool {
        match self.master_child.as_mut() {
            Some(child) => matches!(child.try_wait(), Ok(None)),
            None => false,
        }
    }

    fn recent_stderr_summary(&self) -> String {
        match self.stderr_lines.lock() {
            Ok(lines) => {
                let start = lines.len().saturating_sub(8);
                lines[start..].join(" | ")
            }
            Err(_) => String::new(),
        }
    }

    /// Check whether the underlying SSH master (and optional companion tunnel) is still alive.
    pub fn is_alive(&mut self) -> bool {
        if self.disconnected {
            return false;
        }
        if !self.is_master_running() {
            return false;
        }
        if let Some(ref mut tunnel) = self.tunnel_child
            && !matches!(tunnel.try_wait(), Ok(None))
        {
            return false;
        }
        true
    }

    /// Validated remote [`SshTarget`].
    pub fn target(&self) -> &SshTarget {
        &self.target
    }

    /// Hex session identifier for this connection.
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// Detected NVIDIA CUDA GPU name on the remote host.
    pub fn gpu_name(&self) -> &str {
        &self.gpu_name
    }

    /// Active remote speech engine (`"audio.cpp"` or `"python-cuda"`).
    pub fn remote_engine(&self) -> &str {
        &self.remote_engine
    }

    /// Ephemeral remote workspace path (`/tmp/phonon-cuda-server-<session_id>`).
    pub fn remote_session_dir(&self) -> &str {
        &self.remote_session_dir
    }

    /// Remote loopback port bound on `127.0.0.1` of the CUDA host.
    pub fn remote_port(&self) -> u16 {
        self.remote_port
    }

    /// Local loopback port bound on `127.0.0.1` of this Mac/Linux machine.
    pub fn local_port(&self) -> u16 {
        self.local_port
    }

    /// Local HTTP URL (`http://127.0.0.1:<local_port>`) tunneled to the remote CUDA server.
    pub fn local_tunnel_url(&self) -> &str {
        &self.local_tunnel_url
    }

    /// Short-path `0700` local control directory (`/tmp/phonon-ssh-<8hex>`).
    pub fn control_dir(&self) -> &Path {
        &self.control_dir
    }

    /// OpenSSH `ControlMaster` Unix domain socket path.
    pub fn control_socket(&self) -> &Path {
        &self.control_socket
    }

    /// Latest [`CudaStatus`] snapshot for this manager.
    pub fn status(&self) -> CudaStatus {
        self.status.clone()
    }

    /// Gracefully shut down the remote CUDA server, remove `/tmp/phonon-cuda-server-<session_id>`,
    /// close the OpenSSH `ControlMaster` tunnel, reap local children, and delete `/tmp/phonon-ssh-<short>`.
    ///
    /// Safe and idempotent to call multiple times; also runs automatically on `Drop`.
    pub fn disconnect_and_cleanup(&mut self) -> Result<(), CudaSshError> {
        if self.disconnected {
            return Ok(());
        }
        self.disconnected = true;
        self.status = CudaStatus::CleaningUp {
            target: self.target.display_address(),
        };

        // 1. Terminate companion fallback `-L` tunnel process immediately if one was spawned so
        //    local port-forward sockets never hold the master connection open during teardown.
        if let Some(mut tunnel) = self.tunnel_child.take() {
            let _ = tunnel.kill();
            let _ = tunnel.wait();
        }

        // 2. Write `"SHUTDOWN\n"`, flush, and drop remote stdin so remote `read` sees SHUTDOWN + EOF.
        let mut stdin_delivered = false;
        if let Some(mut stdin) = self.remote_stdin.take() {
            if stdin
                .write_all(b"SHUTDOWN\n")
                .and_then(|_| stdin.flush())
                .is_ok()
            {
                stdin_delivered = true;
            }
            drop(stdin);
        }

        // 3. Wait up to `shutdown_timeout` (default 2.5s) for `PHONON_CUDA_CLEANED`.
        //    Once `PHONON_CUDA_CLEANED` arrives, give the master process at most 50ms to exit on
        //    its own before issuing `-O exit` (since OpenSSH `ControlMaster` may stay alive if an
        //    idle HTTP keep-alive socket is still open on the forwarded port).
        let deadline = Instant::now() + self.config.shutdown_timeout;
        let mut cleaned_seen_at: Option<Instant> = None;
        let mut stdout_eof = false;
        while Instant::now() < deadline {
            let cleaned = self.cleaned_flag.load(Ordering::SeqCst);
            let exited = match self.master_child.as_mut() {
                Some(child) => matches!(child.try_wait(), Ok(Some(_))),
                None => true,
            };
            if cleaned {
                if exited {
                    break;
                }
                let first_seen = *cleaned_seen_at.get_or_insert_with(Instant::now);
                if first_seen.elapsed() >= Duration::from_millis(50) {
                    break;
                }
            } else if exited && stdout_eof {
                break;
            }

            let wait_slice = if cleaned {
                Duration::from_millis(10)
            } else {
                Duration::from_millis(15)
            };

            if let Some(ref rx) = self.stdout_rx {
                match rx.recv_timeout(wait_slice) {
                    Ok(SshStdoutEvent::Eof) | Err(mpsc::RecvTimeoutError::Disconnected) => {
                        stdout_eof = true;
                    }
                    Ok(SshStdoutEvent::Line(_)) | Err(mpsc::RecvTimeoutError::Timeout) => {}
                }
            } else {
                stdout_eof = true;
                thread::sleep(wait_slice);
            }
        }

        let cleaned_confirmed = self.cleaned_flag.load(Ordering::SeqCst);

        // 4. Send `ssh -S <ctrl_sock> -O exit -- <host>` if master is still running or socket remains.
        if self.control_socket.exists()
            && self.is_master_running()
            && let Ok(exit_args) = build_control_exit_args(&self.target, &self.control_socket)
            && let Ok(mut exit_child) = Command::new(&self.config.ssh_program)
                .args(&exit_args)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
        {
            wait_or_kill_bounded(&mut exit_child, Duration::from_millis(500));
        }

        // 5. Ensure local SSH master child is terminated and reaped (zero zombie processes).
        if let Some(mut master) = self.master_child.take() {
            wait_or_kill_bounded(&mut master, Duration::from_millis(120));
        }

        // 6. Remove local `/tmp/phonon-ssh-<short>` control directory immediately.
        remove_control_dir_safe(&self.control_dir);

        // 7. If control pipe broke before `"SHUTDOWN"` was delivered or remote cleanup wasn't
        //    confirmed, run a best-effort one-shot safety sweep bounded comfortably within the
        //    6-second macOS graceful shutdown budget.
        if (!stdin_delivered || !cleaned_confirmed)
            && validate_hex_session_id(&self.session_id).is_ok()
            && let Ok(sweep_args) = build_safety_sweep_args(&self.target, &self.session_id)
            && let Ok(mut sweep_child) = Command::new(&self.config.ssh_program)
                .args(&sweep_args)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
        {
            wait_or_kill_bounded(&mut sweep_child, Duration::from_millis(1_800));
        }

        Ok(())
    }
}

impl Drop for CudaSshManager {
    fn drop(&mut self) {
        let _ = self.disconnect_and_cleanup();
    }
}

fn wait_or_kill_bounded(child: &mut Child, max_wait: Duration) {
    let deadline = Instant::now() + max_wait;
    while Instant::now() < deadline {
        if matches!(child.try_wait(), Ok(Some(_)) | Err(_)) {
            return;
        }
        thread::sleep(Duration::from_millis(10));
    }
    let _ = child.kill();
    let _ = child.wait();
}

fn allocate_ephemeral_loopback_port() -> std::io::Result<u16> {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    drop(listener);
    Ok(port)
}

fn create_short_0700_control_dir() -> Result<PathBuf, CudaSshError> {
    for _ in 0..16 {
        let short_hex = &Uuid::new_v4().simple().to_string()[..8];
        let dir = PathBuf::from(format!("/tmp/phonon-ssh-{short_hex}"));

        #[cfg(unix)]
        let res = {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new().mode(0o700).create(&dir)
        };
        #[cfg(not(unix))]
        let res = fs::DirBuilder::new().create(&dir);

        match res {
            Ok(()) => {
                let meta = fs::symlink_metadata(&dir)
                    .map_err(|e| CudaSshError::ControlDirCreation(e.to_string()))?;
                if !meta.file_type().is_dir() || meta.file_type().is_symlink() {
                    let _ = fs::remove_file(&dir);
                    return Err(CudaSshError::ControlDirCreation(
                        "Control path was not a regular directory".to_string(),
                    ));
                }
                return Ok(dir);
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(CudaSshError::ControlDirCreation(e.to_string())),
        }
    }
    Err(CudaSshError::ControlDirCreation(
        "Exhausted retries allocating /tmp/phonon-ssh-<8hex>".to_string(),
    ))
}

fn remove_control_dir_safe(dir: &Path) {
    if let Some(s) = dir.to_str()
        && s.starts_with("/tmp/phonon-ssh-")
        && s.len() > "/tmp/phonon-ssh-".len()
    {
        let _ = fs::remove_dir_all(dir);
    }
}

/// Build hardened `ssh` master arguments with explicit flags and `--` before `<host>`.
pub fn build_master_ssh_args(
    target: &SshTarget,
    control_socket: &Path,
    session_id: &str,
) -> Result<Vec<String>, TargetParseError> {
    target.validate()?;
    validate_hex_session_id(session_id)?;
    let sock_str = control_socket
        .to_str()
        .ok_or(TargetParseError::ControlCharacter)?;

    let mut args = vec![
        "-M".to_string(),
        "-S".to_string(),
        sock_str.to_string(),
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-o".to_string(),
        "ConnectTimeout=12".to_string(),
        "-o".to_string(),
        "ServerAliveInterval=15".to_string(),
        "-o".to_string(),
        "ServerAliveCountMax=3".to_string(),
        "-o".to_string(),
        "ExitOnForwardFailure=yes".to_string(),
        "-T".to_string(),
    ];
    target.push_connection_option_args(&mut args)?;
    args.push("--".to_string());
    args.push(target.host.clone());
    args.push("bash".to_string());
    args.push("-s".to_string());
    args.push("--".to_string());
    args.push(session_id.to_string());
    Ok(args)
}

fn build_control_forward_args(
    target: &SshTarget,
    control_socket: &Path,
    forward_spec: &str,
) -> Result<Vec<String>, TargetParseError> {
    target.validate()?;
    let sock_str = control_socket
        .to_str()
        .ok_or(TargetParseError::ControlCharacter)?;
    let mut args = vec![
        "-S".to_string(),
        sock_str.to_string(),
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-O".to_string(),
        "forward".to_string(),
        "-L".to_string(),
        forward_spec.to_string(),
    ];
    target.push_connection_option_args(&mut args)?;
    args.push("--".to_string());
    args.push(target.host.clone());
    Ok(args)
}

fn build_direct_tunnel_args(
    target: &SshTarget,
    forward_spec: &str,
) -> Result<Vec<String>, TargetParseError> {
    target.validate()?;
    let mut args = vec![
        "-N".to_string(),
        "-T".to_string(),
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-o".to_string(),
        "ConnectTimeout=12".to_string(),
        "-o".to_string(),
        "ServerAliveInterval=15".to_string(),
        "-o".to_string(),
        "ServerAliveCountMax=3".to_string(),
        "-o".to_string(),
        "ExitOnForwardFailure=yes".to_string(),
        "-L".to_string(),
        forward_spec.to_string(),
    ];
    target.push_connection_option_args(&mut args)?;
    args.push("--".to_string());
    args.push(target.host.clone());
    Ok(args)
}

fn build_control_exit_args(
    target: &SshTarget,
    control_socket: &Path,
) -> Result<Vec<String>, TargetParseError> {
    target.validate()?;
    let sock_str = control_socket
        .to_str()
        .ok_or(TargetParseError::ControlCharacter)?;
    let mut args = vec![
        "-S".to_string(),
        sock_str.to_string(),
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-O".to_string(),
        "exit".to_string(),
    ];
    target.push_connection_option_args(&mut args)?;
    args.push("--".to_string());
    args.push(target.host.clone());
    Ok(args)
}

fn build_safety_sweep_args(
    target: &SshTarget,
    session_id: &str,
) -> Result<Vec<String>, TargetParseError> {
    target.validate()?;
    validate_hex_session_id(session_id)?;
    let mut args = vec![
        "-o".to_string(),
        "BatchMode=yes".to_string(),
        "-o".to_string(),
        "ConnectTimeout=2".to_string(),
        "-T".to_string(),
    ];
    target.push_connection_option_args(&mut args)?;
    args.push("--".to_string());
    args.push(target.host.clone());
    args.push(format!("rm -rf /tmp/phonon-cuda-server-{session_id}"));
    Ok(args)
}

/// Generate the self-contained remote bash bootstrap script piped over SSH `stdin`.
///
/// Wrapped inside `{ ...; exit 0; }\n` so `bash -s` parses and executes the compound block
/// immediately while leaving `stdin` (fd 0) open for `"SHUTDOWN\n"` or sudden EOF detection.
pub fn generate_remote_bootstrap_script(
    runtime_hint: Option<&str>,
    force_allow_mock_cuda: bool,
) -> String {
    let safe_hint = runtime_hint
        .filter(|h| {
            !h.is_empty()
                && !h.contains('\'')
                && !h.contains('\n')
                && !h.contains('\r')
                && !h.contains('\0')
        })
        .unwrap_or("");

    let mock_export = if force_allow_mock_cuda {
        "export PHONON_ALLOW_MOCK_CUDA=1\n"
    } else {
        ""
    };

    let body = REMOTE_BOOTSTRAP_TEMPLATE
        .replace("__PHONON_RUNTIME_HINT__", safe_hint)
        .replace("__PHONON_MOCK_EXPORT__", mock_export);
    format!("{{\n{body}\nexit 0\n}}\n")
}

const REMOTE_BOOTSTRAP_TEMPLATE: &str = r#"set -euo pipefail
umask 077
__PHONON_MOCK_EXPORT__
SESSION_ID="${1:-}"
case "$SESSION_ID" in
  ''|*[!0-9a-fA-F]*)
    printf 'PHONON_CUDA_ERROR INVALID_SESSION_ID: Session ID must be non-empty ASCII hex.\n'
    exit 2
    ;;
esac

RUNTIME_HINT='__PHONON_RUNTIME_HINT__'
SESSION_DIR="/tmp/phonon-cuda-server-${SESSION_ID}"
SERVER_PID=""
CLEANED_UP=0

cleanup() {
  if [ "$CLEANED_UP" = "1" ]; then
    return
  fi
  CLEANED_UP=1
  if [ -n "$SERVER_PID" ]; then
    pkill -TERM -P "$SERVER_PID" 2>/dev/null || true
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    local_i=0
    while [ "$local_i" -lt 15 ]; do
      if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        break
      fi
      sleep 0.1 || true
      local_i=$((local_i + 1))
    done
    if kill -0 "$SERVER_PID" 2>/dev/null; then
      pkill -KILL -P "$SERVER_PID" 2>/dev/null || true
      kill -KILL "$SERVER_PID" 2>/dev/null || true
    fi
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  case "$SESSION_DIR" in
    /tmp/phonon-cuda-server-?*)
      rm -rf "$SESSION_DIR" 2>/dev/null || true
      ;;
  esac
  printf 'PHONON_CUDA_CLEANED\n' 2>/dev/null || true
}
trap cleanup EXIT INT TERM HUP PIPE

mkdir -p "$SESSION_DIR"

printf 'PHONON_CUDA_STAGE ProbingNvidiaGpu\n'
GPU_NAME=""
if command -v nvidia-smi >/dev/null 2>&1; then
  GPU_RAW="$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -n 1 || true)"
  GPU_NAME="$(printf '%s' "$GPU_RAW" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
fi

if [ -z "$GPU_NAME" ]; then
  if [ "${PHONON_ALLOW_MOCK_CUDA:-0}" = "1" ]; then
    GPU_NAME="${PHONON_MOCK_GPU_NAME:-NVIDIA Mock CUDA GPU (Test)}"
  else
    printf 'PHONON_CUDA_ERROR NO_NVIDIA_GPU: No NVIDIA CUDA GPU detected on remote machine (nvidia-smi failed or missing).\n'
    exit 10
  fi
fi

pick_free_port() {
  for py_cmd in python3 python; do
    if command -v "$py_cmd" >/dev/null 2>&1; then
      p="$("$py_cmd" -c 'import socket; s=socket.socket(socket.AF_INET, socket.SOCK_STREAM); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()' 2>/dev/null || true)"
      if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then
        printf '%s' "$p"
        return 0
      fi
    fi
  done
  p=$((29100 + (RANDOM % 800)))
  printf '%s' "$p"
}

REMOTE_PORT="$(pick_free_port)"
printf 'PHONON_CUDA_STAGE StartingRemoteServer\n'

AUDIOCPP_BIN=""
for cand in \
  "${RUNTIME_HINT:+$RUNTIME_HINT/audiocpp_server}" \
  "${RUNTIME_HINT}" \
  "${AUDIOCPP_HOME:-}/audiocpp_server" \
  "${XDG_CACHE_HOME:-$HOME/.cache}/reader/audio.cpp/v0.9.8/runtime/audiocpp_server" \
  "$HOME/.cache/reader/audio.cpp/v0.9.8/runtime/audiocpp_server" \
  "$HOME/audio.cpp/build/bin/audiocpp_server" \
  "$(command -v audiocpp_server 2>/dev/null || true)"
do
  if [ -n "$cand" ] && [ -f "$cand" ] && [ -x "$cand" ]; then
    AUDIOCPP_BIN="$cand"
    break
  fi
done

REMOTE_ENGINE=""
if [ -n "$AUDIOCPP_BIN" ]; then
  RUNTIME_DIR="$(cd "$(dirname "$AUDIOCPP_BIN")" && pwd)"
  CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/reader/audio.cpp"
  MODELS_ROOT="${AUDIOCPP_MODELS_ROOT:-$CACHE_ROOT/models}"
  mkdir -p "$MODELS_ROOT" 2>/dev/null || true

  SERVER_ARGS=(--host 127.0.0.1 --port "$REMOTE_PORT" --backend cuda --no-ui --ui-management --max-loaded-models 1 --models-root "$MODELS_ROOT")
  PHONON_DIR="$MODELS_ROOT/phonon-31m-en"
  if [ -s "$PHONON_DIR/phonon-31m-en-q8_0.gguf" ] && [ -s "$PHONON_DIR/default-voice.safetensors" ]; then
    SERVER_ARGS+=(--model "$PHONON_DIR" --family gradium_phonon --model-id gradium/phonon-31m-en --task tts --mode offline)
  else
    printf '{\n  "ui_management": true,\n  "models": []\n}\n' > "$SESSION_DIR/audio-cpp-server.json"
    SERVER_ARGS+=(--config "$SESSION_DIR/audio-cpp-server.json")
  fi

  export LD_LIBRARY_PATH="$RUNTIME_DIR/cuda-runtime:$RUNTIME_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  (
    cd "$RUNTIME_DIR"
    exec "$AUDIOCPP_BIN" "${SERVER_ARGS[@]}"
  ) </dev/null >"$SESSION_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  REMOTE_ENGINE="audio.cpp"
else
  PYTHON_BIN=""
  for py_cand in \
    "${RUNTIME_HINT:+$RUNTIME_HINT/bin/python}" \
    "${RUNTIME_HINT}" \
    "$HOME/browser-reader/backend/.venv/bin/python" \
    "$HOME/.cache/phonon/.venv/bin/python" \
    "$(command -v python3 2>/dev/null || true)" \
    "$(command -v python 2>/dev/null || true)"
  do
    if [ -n "$py_cand" ] && [ -f "$py_cand" ] && [ -x "$py_cand" ]; then
      if [ "${PHONON_ALLOW_MOCK_CUDA:-0}" = "1" ]; then
        PYTHON_BIN="$py_cand"
        break
      fi
      if "$py_cand" -c '
import sys
ok = False
try:
    import ptts
    ok = any(str(d).startswith("cuda") for d in ptts.available_devices())
except Exception:
    pass
if not ok:
    try:
        import torch
        ok = bool(torch.cuda.is_available())
    except Exception:
        pass
sys.exit(0 if ok else 1)
' >/dev/null 2>&1; then
        PYTHON_BIN="$py_cand"
        break
      fi
    fi
  done

  if [ -z "$PYTHON_BIN" ]; then
    printf 'PHONON_CUDA_ERROR NO_REMOTE_SPEECH_RUNTIME: Neither audiocpp_server nor a Python CUDA speech environment (ptts/torch) was found on remote machine.\n'
    exit 11
  fi

  cat <<'PYEOF' > "$SESSION_DIR/ephemeral_cuda_server.py"
import json
import math
import os
import struct
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT = int(sys.argv[1])
GPU_NAME = sys.argv[2]
ALLOW_MOCK = os.environ.get("PHONON_ALLOW_MOCK_CUDA", "0") == "1"
MODEL_ID = "gradium_phonon_31m_en_q8_0"
VOICES = ["Easton", "Emma", "Jack", "Kelly", "Leo", "Mila"]

_ENGINE_LOCK = threading.Lock()
_TTS_FUNC = None
_ENGINE_NAME = "python-cuda"


def _pack_pcm16_wav(samples_i16, sample_rate=24000):
    pcm_bytes = struct.pack(f"<{len(samples_i16)}h", *samples_i16)
    data_len = len(pcm_bytes)
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + data_len,
        b"WAVE",
        b"fmt ",
        16,
        1,
        1,
        sample_rate,
        sample_rate * 2,
        2,
        16,
        b"data",
        data_len,
    )
    return header + pcm_bytes


def _mock_synth(text, voice, speed):
    sr = 24000
    clean = (text or "").strip()
    if not clean:
        return _pack_pcm16_wav([0] * (sr // 20), sr)
    clamped_speed = max(0.5, min(2.0, float(speed or 1.0)))
    dur = max(0.18, min(2.5, (len(clean) * 0.025) / clamped_speed))
    n_frames = int(sr * dur)
    f0 = 196.0 if (voice or "").lower() in ("emma", "kelly", "mila") else 146.0
    out = []
    attack = max(48, min(600, n_frames // 5))
    release = max(64, min(800, n_frames // 4))
    for i in range(n_frames):
        if i < attack:
            env = 0.5 * (1.0 - math.cos(math.pi * i / attack))
        elif i + release > n_frames:
            env = 0.5 * (1.0 - math.cos(math.pi * (n_frames - i) / release))
        else:
            env = 1.0
        t = i / sr
        ph = 2.0 * math.pi * f0 * t
        val = 0.22 * env * (math.sin(ph) + 0.4 * math.sin(2.0 * ph) + 0.15 * math.sin(3.0 * ph))
        out.append(max(-32767, min(32767, int(round(val * 32767.0)))))
    return _pack_pcm16_wav(out, sr)


def _init_tts():
    global _TTS_FUNC, _ENGINE_NAME
    if _TTS_FUNC is not None:
        return _TTS_FUNC
    with _ENGINE_LOCK:
        if _TTS_FUNC is not None:
            return _TTS_FUNC
        try:
            import numpy as np
            import ptts

            if any(str(d).startswith("cuda") for d in ptts.available_devices()):
                src = os.environ.get("PHONON_MODEL_DIR") or "hf://gradium/phonon-31m-en"
                tts = ptts.TTS(src, lang="en", quant="q8", device="cuda")
                _ENGINE_NAME = "ptts-cuda"

                def synth_ptts(text, voice, speed):
                    v = voice if voice and voice != "default" else "Easton"
                    chunks = []
                    for ch in tts.stream(text, voice=v):
                        arr = np.asarray(ch, dtype=np.float32).reshape(-1)
                        if arr.size:
                            chunks.append(arr.copy())
                    audio = np.concatenate(chunks) if chunks else np.zeros(1200, dtype=np.float32)
                    spd = max(0.5, min(2.0, float(speed or 1.0)))
                    if abs(spd - 1.0) > 1e-3 and audio.size > 1:
                        target_len = max(1, int(round(audio.size / spd)))
                        audio = np.interp(
                            np.linspace(0, audio.size - 1, target_len),
                            np.arange(audio.size),
                            audio,
                        ).astype(np.float32)
                    pcm = np.clip(np.rint(np.clip(audio, -1.0, 1.0) * 32767.0), -32768, 32767).astype("<i2")
                    raw = pcm.tobytes()
                    hdr = struct.pack(
                        "<4sI4s4sIHHIIHH4sI",
                        b"RIFF",
                        36 + len(raw),
                        b"WAVE",
                        b"fmt ",
                        16,
                        1,
                        1,
                        24000,
                        48000,
                        2,
                        16,
                        b"data",
                        len(raw),
                    )
                    return hdr + raw

                _TTS_FUNC = synth_ptts
                return _TTS_FUNC
        except Exception:
            pass

        if ALLOW_MOCK:
            _ENGINE_NAME = "python-mock-cuda"
            _TTS_FUNC = _mock_synth
            return _TTS_FUNC

        raise RuntimeError("No usable CUDA TTS runtime could be initialized")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_wav(self, wav_bytes):
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(wav_bytes)))
        self.end_headers()
        self.wfile.write(wav_bytes)

    def do_GET(self):
        parsed = urlsplit(self.path)
        route = parsed.path
        if route in ("/health", "/api/health"):
            self._send_json(
                200,
                {
                    "status": "ok",
                    "backend": "cuda",
                    "version": "0.9.8-ephemeral",
                    "ui_management": False,
                    "gpu_name": GPU_NAME,
                    "engine": _ENGINE_NAME,
                },
            )
        elif route == "/v1/models":
            self._send_json(
                200,
                {
                    "object": "list",
                    "data": [
                        {"id": MODEL_ID, "object": "model", "task": "tts", "mode": "offline"}
                    ],
                },
            )
        elif route == "/v1/ui/models/package-sizes":
            self._send_json(
                200,
                {
                    "data": [
                        {"id": MODEL_ID, "installed": True, "load_target": True}
                    ]
                },
            )
        elif route in ("/v1/audio/voices", "/api/voices"):
            self._send_json(200, {"voices": VOICES, "default_voice": "Easton"})
        else:
            self._send_json(404, {"error": {"message": f"Unknown route {route}"}})

    def do_POST(self):
        parsed = urlsplit(self.path)
        route = parsed.path
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except Exception:
            self._send_json(400, {"error": {"message": "Invalid JSON body"}})
            return

        if route == "/api/speech/model":
            self._send_json(
                200,
                {
                    "repo": payload.get("repo") or MODEL_ID,
                    "engine": _ENGINE_NAME,
                    "device": "cuda",
                    "revision": "ephemeral",
                    "voices": ["default", *VOICES],
                    "managed": False,
                },
            )
            return

        if route in ("/v1/audio/speech", "/api/tts", "/api/speech/tts"):
            text = (payload.get("input") if route == "/v1/audio/speech" else payload.get("text")) or ""
            voice = payload.get("voice") or "Easton"
            speed = float(payload.get("speed") or 1.0)
            try:
                synth = _init_tts()
                wav = synth(str(text), str(voice), speed)
                self._send_wav(wav)
            except Exception as exc:
                self._send_json(500, {"error": {"message": str(exc)}})
            return

        self._send_json(404, {"error": {"message": f"Unknown route {route}"}})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.serve_forever()
PYEOF

  "$PYTHON_BIN" "$SESSION_DIR/ephemeral_cuda_server.py" "$REMOTE_PORT" "$GPU_NAME" </dev/null >"$SESSION_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  REMOTE_ENGINE="python-cuda"
fi

check_remote_http() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 2 "http://127.0.0.1:${REMOTE_PORT}/health" >/dev/null 2>&1 \
      || curl -fsS --max-time 2 "http://127.0.0.1:${REMOTE_PORT}/v1/models" >/dev/null 2>&1
    return $?
  fi
  for py_cmd in python3 python; do
    if command -v "$py_cmd" >/dev/null 2>&1; then
      "$py_cmd" -c "
import sys, urllib.request
for path in ('/health', '/v1/models'):
    try:
        with urllib.request.urlopen('http://127.0.0.1:${REMOTE_PORT}' + path, timeout=2) as r:
            if 200 <= r.status < 300:
                sys.exit(0)
    except Exception:
        pass
sys.exit(1)
" >/dev/null 2>&1
      return $?
    fi
  done
  return 1
}

READY_OK=0
poll_i=0
while [ "$poll_i" -lt 200 ]; do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    SERVER_TAIL="$(tail -n 12 "$SESSION_DIR/server.log" 2>/dev/null | tr '\n' ' ' || true)"
    printf 'PHONON_CUDA_ERROR SERVER_EXITED: Remote CUDA speech server exited immediately (%s)\n' "$SERVER_TAIL"
    exit 12
  fi
  if check_remote_http; then
    READY_OK=1
    break
  fi
  sleep 0.1 || true
  poll_i=$((poll_i + 1))
done

if [ "$READY_OK" != "1" ]; then
  SERVER_TAIL="$(tail -n 12 "$SESSION_DIR/server.log" 2>/dev/null | tr '\n' ' ' || true)"
  printf 'PHONON_CUDA_ERROR SERVER_TIMEOUT: Remote CUDA speech server did not respond on 127.0.0.1:%s (%s)\n' "$REMOTE_PORT" "$SERVER_TAIL"
  exit 13
fi

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n'
}

ESC_SID="$(json_escape "$SESSION_ID")"
ESC_GPU="$(json_escape "$GPU_NAME")"
ESC_DIR="$(json_escape "$SESSION_DIR")"
ESC_ENG="$(json_escape "$REMOTE_ENGINE")"

printf 'PHONON_CUDA_READY {"session_id":"%s","remote_port":%s,"gpu_name":"%s","session_dir":"%s","engine":"%s"}\n' \
  "$ESC_SID" "$REMOTE_PORT" "$ESC_GPU" "$ESC_DIR" "$ESC_ENG"

while IFS= read -r cmd; do
  if [ "$cmd" = "SHUTDOWN" ]; then
    break
  fi
done"#;
