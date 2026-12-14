//! `audio.cpp` v0.9.8 HTTP speech client, model catalog/installer, and unified [`SpeechRouter`]
//! bridging Remote CUDA over SSH, Direct HTTP servers, and Local Mac/Linux hardware fallback.

use std::collections::BTreeMap;
use std::sync::{Mutex, OnceLock, RwLock};
use std::thread;
use std::time::{Duration, Instant};

use reqwest::blocking::{Client, Response};
use reqwest::redirect::Policy;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use thiserror::Error;

use crate::local_hardware::{LocalHardwareConfig, LocalHardwareEngine, LocalSpeechError};
use crate::model_scoring::{
    HardwareScoringTarget, assess_catalog_model, compare_catalog_entries,
    extract_package_size_bytes,
};
use crate::ssh_session::{CudaSshConfig, CudaSshError, CudaSshManager, CudaStatus};
use crate::target::{ComputeTarget, SshTarget, TargetParseError, normalize_backend};
use crate::wav::{
    CANONICAL_SAMPLE_RATE, MAX_SPEED, MIN_SPEED, WavError, normalize_wav_bytes, silent_wav_50ms,
};

/// Default `audio.cpp` package ID matching `backend/desktop_reader/speech.py`.
pub const DEFAULT_AUDIO_CPP_PACKAGE: &str = "gradium_phonon_31m_en_q8_0";

/// Verification phrase synthesized at the end of `configure_speech`.
pub const CONFIGURE_TEST_PHRASE: &str = "Speech model ready.";

/// Progress callback `(phase, percent)` matching `ModelProgress` in `speech.py`.
pub type ModelProgressCallback<'a> = &'a dyn Fn(&str, i32);

/// Progress callback emitting [`CudaStatus`] transitions during SSH connection.
pub type CudaProgressCallback<'a> = &'a dyn Fn(CudaStatus);

const EMBEDDED_AUDIO_CPP_CATALOG_JSON: &str = include_str!("audio_cpp_catalog.json");

/// Return the embedded `audio.cpp` v0.9.8 package ID -> human-readable model title map.
pub fn audio_cpp_package_catalog() -> &'static BTreeMap<String, String> {
    static CATALOG: OnceLock<BTreeMap<String, String>> = OnceLock::new();
    CATALOG.get_or_init(|| {
        serde_json::from_str(EMBEDDED_AUDIO_CPP_CATALOG_JSON).unwrap_or_default()
    })
}

/// Model entry returned by [`SpeechRouter::list_speech_catalog`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpeechCatalogEntry {
    pub id: String,
    pub name: String,
    pub installed: bool,
    /// Pre-download hardware runnability score (`1..=100`, higher = faster & safer memory headroom).
    #[serde(default)]
    pub run_score: u8,
    /// Concise hardware fit tier (`"Instant"`, `"Fast"`, `"Smooth"`, `"Good"`, `"Heavy"`, `"Low VRAM"`, `"NPU Only"`).
    #[serde(default)]
    pub run_fit: String,
    /// Human-readable model release date (`"Nov 2025"`, `"Mar 2026"`, `"Oct 2026"`).
    #[serde(default)]
    pub release_date: String,
    /// Estimated download / weight footprint in MiB.
    #[serde(default)]
    pub size_mb: u32,
}

/// Active model metadata returned by [`SpeechRouter::configure_speech`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConfiguredSpeechModel {
    pub repo: String,
    pub engine: String,
    pub device: String,
    pub revision: String,
    pub voices: Vec<String>,
    pub managed: bool,
}

/// Result envelope matching `configure_speech` in `backend/desktop_reader/speech.py`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConfigureSpeechResult {
    pub speech_backend: String,
    pub speech_model: Option<ConfiguredSpeechModel>,
    pub speech_model_voice: String,
}

/// Errors produced by [`SpeechRouter`] operations.
#[derive(Debug, Error)]
pub enum SpeechError {
    #[error("{0}")]
    InvalidTarget(#[from] TargetParseError),

    #[error("{0}")]
    Ssh(#[from] CudaSshError),

    #[error("{0}")]
    LocalHardware(#[from] LocalSpeechError),

    #[error("{0}")]
    InvalidWav(#[from] WavError),

    #[error("Could not reach the speech backend at {backend}: {detail}")]
    Transport { backend: String, detail: String },

    #[error("{0}")]
    BackendModel(String),

    #[error("Internal synchronization error: {0}")]
    InternalLock(String),
}

struct RouterSessionState {
    target: ComputeTarget,
    ssh_manager: Option<CudaSshManager>,
    configured_model: Option<ConfiguredSpeechModel>,
    cached_remote_model_id: Option<String>,
}

#[derive(Clone)]
enum SynthesisDispatch {
    RemoteSsh {
        tunnel_url: String,
        model: Option<ConfiguredSpeechModel>,
        cached_model_id: Option<String>,
    },
    DirectUrl {
        base_url: String,
        model: Option<ConfiguredSpeechModel>,
        cached_model_id: Option<String>,
    },
    Local,
}

/// Thread-safe speech orchestrator routing narration across:
/// - VS Code Server-style Remote CUDA over SSH (`ComputeTarget::RemoteCudaSsh`),
/// - Direct HTTP/HTTPS `audio.cpp` or Phonon servers (`ComputeTarget::DirectHttp`), and
/// - Local Mac / Linux hardware (`ComputeTarget::LocalHardware`), with automatic fallback if an
///   active SSH tunnel drops mid-session.
pub struct SpeechRouter {
    state: Mutex<RouterSessionState>,
    status: RwLock<CudaStatus>,
    ssh_config: Mutex<CudaSshConfig>,
    local_hardware: LocalHardwareEngine,
    http_client: Client,
    install_poll_interval: Duration,
}

impl std::fmt::Debug for SpeechRouter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SpeechRouter")
            .field("status", &self.status())
            .field("active_target", &self.active_target())
            .finish()
    }
}

impl Default for SpeechRouter {
    fn default() -> Self {
        Self::new()
    }
}

impl SpeechRouter {
    /// Create a new [`SpeechRouter`] initialized with default SSH & local hardware settings.
    pub fn new() -> Self {
        Self::with_configs(CudaSshConfig::default(), LocalHardwareConfig::default())
    }

    /// Create a [`SpeechRouter`] with custom [`CudaSshConfig`] (e.g. `fake-ssh`) and
    /// [`LocalHardwareConfig`].
    pub fn with_configs(ssh_config: CudaSshConfig, local_config: LocalHardwareConfig) -> Self {
        let http_client = build_pooled_http_client();
        let local_hardware = LocalHardwareEngine::with_config(local_config);

        #[cfg(target_os = "macos")]
        let initial_status = CudaStatus::PromptPending;
        #[cfg(not(target_os = "macos"))]
        let initial_status = CudaStatus::UsingLocalHardware {
            engine_label: local_hardware.engine_label(),
        };

        Self {
            state: Mutex::new(RouterSessionState {
                target: ComputeTarget::LocalHardware,
                ssh_manager: None,
                configured_model: None,
                cached_remote_model_id: None,
            }),
            status: RwLock::new(initial_status),
            ssh_config: Mutex::new(ssh_config),
            local_hardware,
            http_client,
            install_poll_interval: Duration::from_millis(750),
        }
    }

    /// Override the model install-status polling interval (defaults to 750 ms).
    pub fn with_install_poll_interval(mut self, interval: Duration) -> Self {
        self.install_poll_interval = interval;
        self
    }

    /// Update the [`CudaSshConfig`] used for subsequent SSH connections.
    pub fn set_ssh_config(&self, config: CudaSshConfig) -> Result<(), SpeechError> {
        let mut guard = self
            .ssh_config
            .lock()
            .map_err(|_| SpeechError::InternalLock("ssh_config mutex poisoned".into()))?;
        *guard = config;
        Ok(())
    }

    /// Snapshot the [`CudaSshConfig`] used for standalone SSH bootstrap attempts.
    pub fn ssh_config(&self) -> Result<CudaSshConfig, SpeechError> {
        let guard = self
            .ssh_config
            .lock()
            .map_err(|_| SpeechError::InternalLock("ssh_config mutex poisoned".into()))?;
        Ok(guard.clone())
    }

    /// Snapshot the current [`CudaStatus`] without blocking in-flight synthesis or network calls.
    pub fn status(&self) -> CudaStatus {
        self.status
            .read()
            .map(|g| g.clone())
            .unwrap_or(CudaStatus::PromptPending)
    }

    /// Snapshot the currently active [`ComputeTarget`].
    pub fn active_target(&self) -> ComputeTarget {
        self.state
            .lock()
            .map(|g| g.target.clone())
            .unwrap_or(ComputeTarget::LocalHardware)
    }

    /// Reference to the underlying [`LocalHardwareEngine`].
    pub fn local_hardware(&self) -> &LocalHardwareEngine {
        &self.local_hardware
    }

    /// Explicitly select local Mac/Linux hardware (tearing down any active SSH CUDA tunnel).
    pub fn use_local_hardware(&self) -> Result<CudaStatus, SpeechError> {
        self.disconnect_and_cleanup()?;
        let next = CudaStatus::UsingLocalHardware {
            engine_label: self.local_hardware.engine_label(),
        };
        self.set_status(next.clone());
        Ok(next)
    }

    /// Connect to `target` (`LocalHardware`, `DirectHttp`, or `RemoteCudaSsh`).
    ///
    /// Any previously active SSH session is cleanly disconnected and removed first.
    pub fn connect_target(
        &self,
        target: ComputeTarget,
        progress_cb: Option<CudaProgressCallback<'_>>,
    ) -> Result<CudaStatus, SpeechError> {
        target.validate()?;
        self.disconnect_and_cleanup()?;

        match target {
            ComputeTarget::LocalHardware => {
                let st = CudaStatus::UsingLocalHardware {
                    engine_label: self.local_hardware.engine_label(),
                };
                self.set_status(st.clone());
                if let Some(cb) = progress_cb {
                    cb(st.clone());
                }
                Ok(st)
            }
            ComputeTarget::DirectHttp { base_url } => {
                let normalized = normalize_backend(&base_url)?;
                if normalized.is_empty() {
                    return self.use_local_hardware();
                }
                // Verify server is reachable via `/health`, `/api/health`, `/v1/models`, or `/api/speech/status`.
                self.verify_direct_backend_reachable(&normalized)?;
                {
                    let mut guard = self
                        .state
                        .lock()
                        .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
                    guard.target = ComputeTarget::DirectHttp {
                        base_url: normalized.clone(),
                    };
                    guard.configured_model = None;
                    guard.cached_remote_model_id = None;
                }
                let st = CudaStatus::ConnectedDirectUrl {
                    base_url: normalized,
                };
                self.set_status(st.clone());
                if let Some(cb) = progress_cb {
                    cb(st.clone());
                }
                Ok(st)
            }
            ComputeTarget::RemoteCudaSsh(ssh_target) => self.connect_ssh(ssh_target, progress_cb),
        }
    }

    /// Attempt to connect to `target`, and if remote SSH/HTTP fails, automatically fall back
    /// to local Mac/Linux hardware with [`CudaStatus::FallbackLocalAfterError`].
    pub fn connect_target_or_fallback_local(
        &self,
        target: ComputeTarget,
        progress_cb: Option<CudaProgressCallback<'_>>,
    ) -> Result<CudaStatus, SpeechError> {
        match self.connect_target(target, progress_cb) {
            Ok(status) => Ok(status),
            Err(err) => {
                let _ = self.disconnect_and_cleanup();
                let fallback_status = CudaStatus::FallbackLocalAfterError {
                    error: err.to_string(),
                    engine_label: self.local_hardware.engine_label(),
                };
                self.set_status(fallback_status.clone());
                if let Some(cb) = progress_cb {
                    cb(fallback_status.clone());
                }
                Ok(fallback_status)
            }
        }
    }

    /// Connect to a validated [`SshTarget`], bootstrapping the remote CUDA server and tunnel.
    pub fn connect_ssh(
        &self,
        ssh_target: SshTarget,
        progress_cb: Option<CudaProgressCallback<'_>>,
    ) -> Result<CudaStatus, SpeechError> {
        ssh_target.validate()?;
        self.disconnect_and_cleanup()?;

        let cfg = self
            .ssh_config
            .lock()
            .map_err(|_| SpeechError::InternalLock("ssh_config mutex poisoned".into()))?
            .clone();

        let manager = CudaSshManager::connect_with_config(ssh_target.clone(), cfg, |stage_st| {
            self.set_status(stage_st.clone());
            if let Some(cb) = progress_cb {
                cb(stage_st);
            }
        })?;

        let final_status = manager.status();
        {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            guard.target = ComputeTarget::RemoteCudaSsh(ssh_target);
            guard.ssh_manager = Some(manager);
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
        }
        self.set_status(final_status.clone());
        Ok(final_status)
    }

    /// Validate and probe a direct HTTP/HTTPS backend URL without mutating router session state.
    pub fn validate_direct_http_target(&self, raw_url: &str) -> Result<String, SpeechError> {
        let normalized = normalize_backend(raw_url)?;
        if !normalized.is_empty() {
            self.verify_direct_backend_reachable(&normalized)?;
        }
        Ok(normalized)
    }

    /// Atomically install an already-connected [`CudaSshManager`] into this router, tearing down
    /// any previously installed SSH session outside the session lock.
    pub fn install_connected_ssh_session(
        &self,
        ssh_target: SshTarget,
        manager: CudaSshManager,
    ) -> Result<CudaStatus, SpeechError> {
        let final_status = manager.status();
        let prev_mgr = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            let prev = guard.ssh_manager.replace(manager);
            guard.target = ComputeTarget::RemoteCudaSsh(ssh_target);
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
            prev
        };
        self.set_status(final_status.clone());
        if let Some(mut old_mgr) = prev_mgr {
            let _ = old_mgr.disconnect_and_cleanup();
        }
        Ok(final_status)
    }

    /// Atomically install a validated direct HTTP/HTTPS URL into this router (or switch to local
    /// hardware if `normalized_url` is empty), tearing down any active SSH session outside the lock.
    pub fn install_validated_direct_url(
        &self,
        normalized_url: String,
    ) -> Result<CudaStatus, SpeechError> {
        if normalized_url.is_empty() {
            return self.use_local_hardware();
        }
        let prev_mgr = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            let prev = guard.ssh_manager.take();
            guard.target = ComputeTarget::DirectHttp {
                base_url: normalized_url.clone(),
            };
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
            prev
        };
        let st = CudaStatus::ConnectedDirectUrl {
            base_url: normalized_url,
        };
        self.set_status(st.clone());
        if let Some(mut old_mgr) = prev_mgr {
            let _ = old_mgr.disconnect_and_cleanup();
        }
        Ok(st)
    }

    /// Syntactically validate and restore a persisted `http(s)://` direct server URL on startup
    /// without blocking window creation on network health probes.
    pub fn restore_direct_url_target(&self, raw_url: &str) -> Result<String, SpeechError> {
        let normalized = normalize_backend(raw_url)?;
        if normalized.is_empty() {
            return Err(SpeechError::InvalidTarget(TargetParseError::Empty));
        }
        let _ = self.install_validated_direct_url(normalized.clone())?;
        Ok(normalized)
    }

    /// Atomically reset active target to [`ComputeTarget::LocalHardware`] and detach any active
    /// [`CudaSshManager`] so teardown I/O can run outside outer state locks.
    pub fn detach_to_local_hardware(&self) -> Result<Option<CudaSshManager>, SpeechError> {
        let existing_mgr = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            guard.target = ComputeTarget::LocalHardware;
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
            guard.ssh_manager.take()
        };
        self.set_status(CudaStatus::UsingLocalHardware {
            engine_label: self.local_hardware.engine_label(),
        });
        Ok(existing_mgr)
    }

    /// Connect directly to an HTTP/HTTPS speech server URL.
    pub fn connect_direct_url(&self, raw_url: &str) -> Result<CudaStatus, SpeechError> {
        let normalized = normalize_backend(raw_url)?;
        if normalized.is_empty() {
            return self.use_local_hardware();
        }
        self.connect_target(
            ComputeTarget::DirectHttp {
                base_url: normalized,
            },
            None,
        )
    }

    /// Disconnect any active SSH session, clean up remote & local temporary resources, and
    /// reset active compute target to [`ComputeTarget::LocalHardware`].
    pub fn disconnect_and_cleanup(&self) -> Result<(), SpeechError> {
        let existing_mgr = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            guard.target = ComputeTarget::LocalHardware;
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
            guard.ssh_manager.take()
        };

        if let Some(mut mgr) = existing_mgr {
            self.set_status(CudaStatus::CleaningUp {
                target: mgr.target().display_address(),
            });
            mgr.disconnect_and_cleanup()?;
            self.set_status(CudaStatus::UsingLocalHardware {
                engine_label: self.local_hardware.engine_label(),
            });
        }
        Ok(())
    }

    /// List offline TTS models registered on `backend_override` or the active speech backend
    /// (`/v1/models`), matching `list_speech_models` in `backend/desktop_reader/speech.py`.
    pub fn list_speech_models(
        &self,
        backend_override: Option<&str>,
    ) -> Result<Vec<String>, SpeechError> {
        let backend = self.resolve_backend_url(backend_override)?;
        if backend.is_empty() {
            return Err(SpeechError::BackendModel(
                "Enter the speech server URL first.".to_string(),
            ));
        }

        let resp = self.http_get(&backend, "/v1/models", None, Duration::from_secs(15))?;
        if resp.status().as_u16() == 404 {
            return Err(SpeechError::BackendModel(
                "This server does not provide an audio.cpp model list.".to_string(),
            ));
        }
        let body = check_and_parse_json_object(resp)?;
        let entries = body.get("data").and_then(Value::as_array).ok_or_else(|| {
            SpeechError::BackendModel("The speech backend returned an invalid model list.".into())
        })?;

        let mut models = Vec::new();
        for entry in entries {
            let Some(obj) = entry.as_object() else {
                continue;
            };
            let is_tts = obj.get("task").and_then(Value::as_str) == Some("tts");
            let is_offline = obj.get("mode").and_then(Value::as_str) == Some("offline");
            if is_tts
                && is_offline
                && let Some(id) = obj.get("id").and_then(Value::as_str)
                && !id.is_empty()
            {
                models.push(id.to_string());
            }
        }
        Ok(models)
    }

    /// List registered and installable `audio.cpp` v0.9.8 TTS packages (`/v1/models` +
    /// `/v1/ui/models/package-sizes`), enriched with hardware runnability scores, release dates,
    /// and sorted with **downloaded (`installed == true`) models first**.
    pub fn list_speech_catalog(
        &self,
        backend_override: Option<&str>,
    ) -> Result<Vec<SpeechCatalogEntry>, SpeechError> {
        let backend = self.resolve_backend_url(backend_override)?;
        let model_ids = self.list_speech_models(Some(&backend))?;

        let active_ssh_gpu = match self.status() {
            CudaStatus::ConnectedCudaSsh { gpu_name, .. } => Some(gpu_name),
            _ => None,
        };
        let health_json = self
            .http_get(&backend, "/health", None, Duration::from_secs(6))
            .ok()
            .and_then(|r| check_and_parse_json_object(r).ok())
            .map(Value::Object);
        let scoring_target = HardwareScoringTarget::from_server_health(
            health_json.as_ref(),
            active_ssh_gpu.as_deref(),
        );
        let catalog_names = audio_cpp_package_catalog();

        let mut registered: Vec<SpeechCatalogEntry> = model_ids
            .into_iter()
            .map(|id| {
                let display_name = catalog_names
                    .get(&id)
                    .cloned()
                    .unwrap_or_else(|| id.clone());
                let assessment = assess_catalog_model(&id, &display_name, None, &scoring_target);
                SpeechCatalogEntry {
                    id,
                    name: display_name,
                    installed: true,
                    run_score: assessment.run_score,
                    run_fit: assessment.run_fit,
                    release_date: assessment.release_date,
                    size_mb: assessment.size_mb,
                }
            })
            .collect();

        let resp = self.http_get(
            &backend,
            "/v1/ui/models/package-sizes",
            None,
            Duration::from_secs(15),
        )?;
        if matches!(resp.status().as_u16(), 403 | 404) {
            registered.sort_by(|a, b| {
                compare_catalog_entries(
                    a.installed,
                    a.run_score,
                    &a.name,
                    b.installed,
                    b.run_score,
                    &b.name,
                )
            });
            return Ok(registered);
        }

        let body = check_and_parse_json_object(resp)?;
        let entries = body.get("data").and_then(Value::as_array).ok_or_else(|| {
            SpeechError::BackendModel(
                "The speech server returned an invalid package catalog.".into(),
            )
        })?;

        let mut all_entries: Vec<SpeechCatalogEntry> = Vec::new();
        for entry in entries {
            let Some(obj) = entry.as_object() else {
                continue;
            };
            let Some(pkg_id) = obj.get("id").and_then(Value::as_str) else {
                continue;
            };
            let Some(display_name) = catalog_names.get(pkg_id) else {
                continue;
            };
            if !is_json_truthy(obj.get("load_target")) {
                continue;
            };
            let was_registered = registered.iter().any(|r| r.id == pkg_id);
            registered.retain(|r| r.id != pkg_id);
            let installed =
                was_registered || obj.get("installed").and_then(Value::as_bool) == Some(true);
            let reported_bytes = extract_package_size_bytes(obj);
            let assessment =
                assess_catalog_model(pkg_id, display_name, reported_bytes, &scoring_target);
            all_entries.push(SpeechCatalogEntry {
                id: pkg_id.to_string(),
                name: display_name.clone(),
                installed,
                run_score: assessment.run_score,
                run_fit: assessment.run_fit,
                release_date: assessment.release_date,
                size_mb: assessment.size_mb,
            });
        }

        all_entries.extend(registered);
        all_entries.sort_by(|a, b| {
            compare_catalog_entries(
                a.installed,
                a.run_score,
                &a.name,
                b.installed,
                b.run_score,
                &b.name,
            )
        });
        Ok(all_entries)
    }

    /// Configure, install (if managed), load, and test a speech model on `backend_url` (or the
    /// active connected tunnel/server), matching `configure_speech` in `speech.py`.
    pub fn configure_speech(
        &self,
        backend_url: Option<&str>,
        repo_or_package: &str,
        progress_cb: Option<ModelProgressCallback<'_>>,
    ) -> Result<ConfigureSpeechResult, SpeechError> {
        let backend = self.resolve_backend_url(backend_url)?;
        let repo = repo_or_package.trim();

        if backend.is_empty() {
            // Local hardware mode without remote HTTP server.
            let model = if repo.is_empty() {
                None
            } else {
                Some(ConfiguredSpeechModel {
                    repo: repo.to_string(),
                    engine: "local-hardware".to_string(),
                    device: self.local_hardware.device_id().to_string(),
                    revision: "local".to_string(),
                    voices: vec!["default".to_string(), "Easton".to_string()],
                    managed: false,
                })
            };
            return Ok(ConfigureSpeechResult {
                speech_backend: String::new(),
                speech_model: model,
                speech_model_voice: "default".to_string(),
            });
        }

        // First probe `/api/speech/model` (Python speech_server.py), falling back on 404 to native `audio.cpp`.
        let probe_resp = self.http_post_json(
            &backend,
            "/api/speech/model",
            &json!({ "repo": repo }),
            Duration::from_secs(1800),
        )?;

        let model = if probe_resp.status().as_u16() == 404 {
            self.configure_native_audio_cpp(&backend, repo, progress_cb)?
        } else {
            let body = check_and_parse_json_object(probe_resp)?;
            parse_configured_model_dict(&body)?
        };

        // Record configured model if `backend` matches our active session backend.
        if let Ok(mut guard) = self.state.lock() {
            let active_url = match (&guard.target, &guard.ssh_manager) {
                (ComputeTarget::RemoteCudaSsh(_), Some(mgr)) => Some(mgr.local_tunnel_url()),
                (ComputeTarget::DirectHttp { base_url }, _) => Some(base_url.as_str()),
                _ => None,
            };
            if active_url == Some(backend.as_str()) {
                guard.cached_remote_model_id = Some(model.repo.clone());
                guard.configured_model = Some(model.clone());
            }
        }

        Ok(ConfigureSpeechResult {
            speech_backend: backend,
            speech_model: Some(model),
            speech_model_voice: "default".to_string(),
        })
    }

    /// Synthesize speech into a canonical 24 kHz 16-bit mono RIFF/WAVE byte buffer.
    ///
    /// - Uses the active Remote CUDA SSH tunnel or Direct HTTP URL when connected.
    /// - If an active SSH tunnel drops unexpectedly mid-session, tears down & cleans up the dead
    ///   SSH session and **automatically falls back to local Mac/Linux hardware** so reading
    ///   continues without interruption!
    pub fn synthesize(
        &self,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
    ) -> Result<Vec<u8>, SpeechError> {
        self.synthesize_with_local_model(text, voice, lang, speed, None)
    }

    /// Synthesize speech, passing an optional local Hugging Face `SpeechModel` JSON descriptor
    /// when routed to local Mac/Linux hardware (`Metal` / `MPS` / `CPU`).
    pub fn synthesize_with_local_model(
        &self,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
        local_model: Option<&Value>,
    ) -> Result<Vec<u8>, SpeechError> {
        let clamped_speed = speed.clamp(MIN_SPEED, MAX_SPEED);
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Ok(silent_wav_50ms());
        }

        let dispatch = self.prepare_synthesis_dispatch()?;

        match dispatch {
            SynthesisDispatch::RemoteSsh {
                tunnel_url,
                model,
                cached_model_id,
            } => match self.synthesize_remote_http(
                &tunnel_url,
                model.as_ref(),
                cached_model_id.as_deref(),
                trimmed,
                voice,
                lang,
                clamped_speed,
                true,
            ) {
                Ok(wav) => Ok(wav),
                Err(err) if self.should_fallback_from_ssh_error(&err) => {
                    self.fallback_to_local_after_ssh_drop(err.to_string());
                    Ok(self.local_hardware.synthesize_with_model(
                        trimmed,
                        voice,
                        lang,
                        clamped_speed,
                        None,
                    )?)
                }
                Err(err) => Err(err),
            },
            SynthesisDispatch::DirectUrl {
                base_url,
                model,
                cached_model_id,
            } => self.synthesize_remote_http(
                &base_url,
                model.as_ref(),
                cached_model_id.as_deref(),
                trimmed,
                voice,
                lang,
                clamped_speed,
                false,
            ),
            SynthesisDispatch::Local => {
                if matches!(self.status(), CudaStatus::PromptPending) {
                    self.set_status(CudaStatus::UsingLocalHardware {
                        engine_label: self.local_hardware.engine_label(),
                    });
                }
                Ok(self.local_hardware.synthesize_with_model(
                    trimmed,
                    voice,
                    lang,
                    clamped_speed,
                    local_model,
                )?)
            }
        }
    }

    // -----------------------------------------------------------------------
    // Internal helpers
    // -----------------------------------------------------------------------

    fn set_status(&self, next: CudaStatus) {
        if let Ok(mut guard) = self.status.write() {
            *guard = next;
        }
    }

    fn prepare_synthesis_dispatch(&self) -> Result<SynthesisDispatch, SpeechError> {
        let mut dead_mgr: Option<CudaSshManager> = None;
        let dispatch = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;

            match guard.target {
                ComputeTarget::RemoteCudaSsh(_) => {
                    let alive = guard
                        .ssh_manager
                        .as_mut()
                        .map(CudaSshManager::is_alive)
                        .unwrap_or(false);
                    if alive && let Some(ref mgr) = guard.ssh_manager {
                        SynthesisDispatch::RemoteSsh {
                            tunnel_url: mgr.local_tunnel_url().to_string(),
                            model: guard.configured_model.clone(),
                            cached_model_id: guard.cached_remote_model_id.clone(),
                        }
                    } else {
                        dead_mgr = guard.ssh_manager.take();
                        guard.target = ComputeTarget::LocalHardware;
                        guard.configured_model = None;
                        guard.cached_remote_model_id = None;
                        SynthesisDispatch::Local
                    }
                }
                ComputeTarget::DirectHttp { ref base_url } => SynthesisDispatch::DirectUrl {
                    base_url: base_url.clone(),
                    model: guard.configured_model.clone(),
                    cached_model_id: guard.cached_remote_model_id.clone(),
                },
                ComputeTarget::LocalHardware => SynthesisDispatch::Local,
            }
        };

        if let Some(mut mgr) = dead_mgr {
            let target_str = mgr.target().display_address();
            let _ = mgr.disconnect_and_cleanup();
            self.set_status(CudaStatus::FallbackLocalAfterError {
                error: format!("SSH tunnel to {target_str} closed unexpectedly."),
                engine_label: self.local_hardware.engine_label(),
            });
        }

        Ok(dispatch)
    }

    fn should_fallback_from_ssh_error(&self, err: &SpeechError) -> bool {
        if matches!(err, SpeechError::Transport { .. }) {
            return true;
        }
        if let Ok(mut guard) = self.state.lock()
            && let Some(ref mut mgr) = guard.ssh_manager
            && !mgr.is_alive()
        {
            return true;
        }
        false
    }

    fn fallback_to_local_after_ssh_drop(&self, error_detail: String) {
        let dead_mgr = if let Ok(mut guard) = self.state.lock() {
            guard.target = ComputeTarget::LocalHardware;
            guard.configured_model = None;
            guard.cached_remote_model_id = None;
            guard.ssh_manager.take()
        } else {
            None
        };

        if let Some(mut mgr) = dead_mgr {
            let _ = mgr.disconnect_and_cleanup();
        }
        self.set_status(CudaStatus::FallbackLocalAfterError {
            error: error_detail,
            engine_label: self.local_hardware.engine_label(),
        });
    }

    fn resolve_backend_url(&self, backend_override: Option<&str>) -> Result<String, SpeechError> {
        if let Some(raw) = backend_override {
            let normalized = normalize_backend(raw)?;
            if !normalized.is_empty() {
                return Ok(normalized);
            }
        }

        {
            let guard = self
                .state
                .lock()
                .map_err(|_| SpeechError::InternalLock("state mutex poisoned".into()))?;
            match (&guard.target, &guard.ssh_manager) {
                (ComputeTarget::RemoteCudaSsh(_), Some(mgr)) => {
                    return Ok(mgr.local_tunnel_url().to_string());
                }
                (ComputeTarget::DirectHttp { base_url }, _) => {
                    return Ok(base_url.clone());
                }
                _ => {}
            }
        }

        if let Ok(Some((local_sidecar_url, _))) = self.local_hardware.ensure_local_audiocpp_url() {
            return Ok(local_sidecar_url);
        }

        Ok(String::new())
    }

    fn verify_direct_backend_reachable(&self, backend: &str) -> Result<(), SpeechError> {
        let mut last_err: Option<SpeechError> = None;
        for route in ["/health", "/api/health", "/v1/models", "/api/speech/status"] {
            match self.http_get(backend, route, None, Duration::from_secs(8)) {
                Ok(resp) if resp.status().is_success() => return Ok(()),
                Ok(resp) if resp.status().as_u16() == 404 => continue,
                Ok(resp) => {
                    return Err(extract_backend_http_error(resp));
                }
                Err(e) => {
                    last_err = Some(e);
                    break;
                }
            }
        }
        if let Some(e) = last_err {
            return Err(e);
        }
        Err(SpeechError::BackendModel(format!(
            "No supported Phonon or audio.cpp endpoints responded at {backend}."
        )))
    }

    fn configure_native_audio_cpp(
        &self,
        backend: &str,
        requested_repo: &str,
        progress_cb: Option<ModelProgressCallback<'_>>,
    ) -> Result<ConfiguredSpeechModel, SpeechError> {
        let models = self.list_speech_models(Some(backend))?;
        let health_resp = self.http_get(backend, "/health", None, Duration::from_secs(15))?;
        let health = check_and_parse_json_object(health_resp)?;

        let device = health
            .get("backend")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| {
                SpeechError::BackendModel(
                    "The audio.cpp server did not report its compute backend.".into(),
                )
            })?
            .to_string();

        let repo = if !requested_repo.is_empty() {
            requested_repo.to_string()
        } else if let Some(first) = models.first() {
            first.clone()
        } else {
            DEFAULT_AUDIO_CPP_PACKAGE.to_string()
        };

        let ui_mgmt = health.get("ui_management").and_then(Value::as_bool) == Some(true);
        let managed = ui_mgmt && audio_cpp_package_catalog().contains_key(&repo);

        if !models.iter().any(|m| m == &repo) {
            if !managed {
                return Err(SpeechError::BackendModel(format!(
                    "{repo} is unavailable on this server. Use List server models to see its TTS models."
                )));
            }
            self.prepare_managed_package(backend, &repo, progress_cb)?;
        } else if let Some(cb) = progress_cb {
            cb("loading", -1);
        }

        // Verify synthesis with test phrase `"Speech model ready."`.
        let _ = self.synthesize_native_audio_cpp(
            backend,
            &repo,
            CONFIGURE_TEST_PHRASE,
            "default",
            1.0,
            managed,
        )?;

        // Fetch voice list (`/v1/audio/voices?model=<repo>`).
        let voices_resp = self.http_get(
            backend,
            "/v1/audio/voices",
            Some(&[("model", repo.as_str())]),
            Duration::from_secs(15),
        )?;

        let mut voices = vec!["default".to_string()];
        if voices_resp.status().as_u16() != 404 {
            let voices_body = check_and_parse_json_object(voices_resp)?;
            let raw_voices = voices_body
                .get("voices")
                .and_then(Value::as_array)
                .ok_or_else(|| {
                    SpeechError::BackendModel(
                        "The audio.cpp server returned an invalid voice list.".into(),
                    )
                })?;
            for v in raw_voices {
                if let Some(vs) = v.as_str()
                    && !vs.is_empty()
                    && !voices.iter().any(|existing| existing == vs)
                {
                    voices.push(vs.to_string());
                }
            }
        }

        let revision = health
            .get("version")
            .and_then(|v| {
                v.as_str()
                    .map(str::to_string)
                    .or_else(|| Some(v.to_string()))
            })
            .unwrap_or_default();

        Ok(ConfiguredSpeechModel {
            repo,
            engine: "audio.cpp".to_string(),
            device,
            revision,
            voices,
            managed,
        })
    }

    fn prepare_managed_package(
        &self,
        backend: &str,
        package: &str,
        progress_cb: Option<ModelProgressCallback<'_>>,
    ) -> Result<(), SpeechError> {
        if let Some(cb) = progress_cb {
            cb("downloading", -1);
        }

        let status_resp = self.http_get(
            backend,
            "/v1/ui/models/install-status",
            Some(&[("id", package)]),
            Duration::from_secs(15),
        )?;
        let mut job = check_and_parse_json_object(status_resp)?;

        if !is_active_install_state(job.get("state").and_then(Value::as_str)) {
            let install_resp = self.http_post_json(
                backend,
                "/v1/ui/models/install",
                &json!({ "id": package }),
                Duration::from_secs(30),
            )?;
            if matches!(install_resp.status().as_u16(), 400 | 409) {
                let recheck = self.http_get(
                    backend,
                    "/v1/ui/models/install-status",
                    Some(&[("id", package)]),
                    Duration::from_secs(15),
                )?;
                let recheck_job = check_and_parse_json_object(recheck)?;
                let st = recheck_job.get("state").and_then(Value::as_str);
                if !is_active_install_state(st) && st != Some("complete") {
                    return Err(extract_backend_http_error(install_resp));
                }
                job = recheck_job;
            } else {
                job = check_and_parse_json_object(install_resp)?;
            }
        }

        let deadline = Instant::now() + Duration::from_secs(7200);
        while is_active_install_state(job.get("state").and_then(Value::as_str)) {
            if Instant::now() >= deadline {
                return Err(SpeechError::BackendModel(
                    "The model download is still running. Select it again to reconnect.".into(),
                ));
            }
            if let Some(cb) = progress_cb
                && let Some(pct) = job.get("progress_percent").and_then(Value::as_i64)
                && (0..=100).contains(&pct)
            {
                cb("downloading", pct as i32);
            }
            thread::sleep(self.install_poll_interval);
            let poll_resp = self.http_get(
                backend,
                "/v1/ui/models/install-status",
                Some(&[("id", package)]),
                Duration::from_secs(15),
            )?;
            job = check_and_parse_json_object(poll_resp)?;
        }

        if job.get("state").and_then(Value::as_str) != Some("complete") {
            let msg = job
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("The model download did not complete.");
            return Err(SpeechError::BackendModel(msg.to_string()));
        }

        if let Some(cb) = progress_cb {
            cb("loading", -1);
        }
        self.register_managed_package(backend, package)
    }

    fn register_managed_package(&self, backend: &str, package: &str) -> Result<(), SpeechError> {
        let resp = self.http_post_json(
            backend,
            "/v1/models/load",
            &json!({
                "id": package,
                "package_id": package,
                "task": "tts",
                "mode": "offline",
            }),
            Duration::from_secs(180),
        )?;
        check_http_success(resp)?;
        Ok(())
    }

    fn synthesize_native_audio_cpp(
        &self,
        backend: &str,
        model: &str,
        text: &str,
        voice: &str,
        speed: f64,
        managed: bool,
    ) -> Result<Vec<u8>, SpeechError> {
        let mut payload = json!({
            "model": model,
            "input": text,
            "response_format": "wav",
            "speed": speed,
        });
        let trimmed_voice = voice.trim();
        if !trimmed_voice.is_empty() && trimmed_voice != "default" {
            payload["voice"] = json!(trimmed_voice);
        }

        let mut resp =
            self.http_post_json(backend, "/v1/audio/speech", &payload, Duration::from_secs(180))?;

        if managed
            && matches!(resp.status().as_u16(), 400 | 404)
            && let Ok(loaded) = self.list_speech_models(Some(backend))
            && !loaded.iter().any(|m| m == model)
        {
            self.register_managed_package(backend, model)?;
            resp = self.http_post_json(
                backend,
                "/v1/audio/speech",
                &payload,
                Duration::from_secs(180),
            )?;
        }

        let ok_resp = check_http_success(resp)?;
        let raw_bytes = ok_resp.bytes().map_err(|e| SpeechError::Transport {
            backend: backend.to_string(),
            detail: e.to_string(),
        })?;

        normalize_wav_bytes(&raw_bytes, None, None).map_err(|_| {
            SpeechError::BackendModel("The speech backend returned an invalid WAV file.".into())
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn synthesize_remote_http(
        &self,
        backend: &str,
        configured: Option<&ConfiguredSpeechModel>,
        cached_model_id: Option<&str>,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
        cache_discovered_model: bool,
    ) -> Result<Vec<u8>, SpeechError> {
        // If configured explicitly for a non-audio.cpp Python speech_server, call `/api/speech/tts` first.
        if let Some(cfg) = configured
            && cfg.engine != "audio.cpp"
        {
            let resp = self.http_post_json(
                backend,
                "/api/speech/tts",
                &json!({
                    "repo": cfg.repo,
                    "text": text,
                    "voice": voice,
                    "lang": lang,
                    "speed": speed,
                }),
                Duration::from_secs(180),
            )?;
            if resp.status().as_u16() != 404 {
                let ok_resp = check_http_success(resp)?;
                let raw = ok_resp.bytes().map_err(|e| SpeechError::Transport {
                    backend: backend.to_string(),
                    detail: e.to_string(),
                })?;
                return normalize_wav_bytes(&raw, None, None).map_err(|_| {
                    SpeechError::BackendModel(
                        "The speech backend returned an invalid WAV file.".into(),
                    )
                });
            }
        }

        // Resolve model ID for `/v1/audio/speech`.
        let (model_id, managed) = if let Some(cfg) = configured {
            (cfg.repo.clone(), cfg.managed)
        } else if let Some(cached) = cached_model_id {
            (cached.to_string(), audio_cpp_package_catalog().contains_key(cached))
        } else {
            let discovered = self
                .list_speech_models(Some(backend))
                .ok()
                .and_then(|list| list.into_iter().next())
                .unwrap_or_else(|| DEFAULT_AUDIO_CPP_PACKAGE.to_string());
            if cache_discovered_model && let Ok(mut guard) = self.state.lock() {
                guard.cached_remote_model_id = Some(discovered.clone());
            }
            let is_pkg = audio_cpp_package_catalog().contains_key(&discovered);
            (discovered, is_pkg)
        };

        let mut v1_payload = json!({
            "model": model_id,
            "input": text,
            "response_format": "wav",
            "speed": speed,
        });
        let trimmed_voice = voice.trim();
        if !trimmed_voice.is_empty() && trimmed_voice != "default" {
            v1_payload["voice"] = json!(trimmed_voice);
        }

        let mut resp = self.http_post_json(
            backend,
            "/v1/audio/speech",
            &v1_payload,
            Duration::from_secs(180),
        )?;

        if managed
            && matches!(resp.status().as_u16(), 400 | 404)
            && let Ok(loaded) = self.list_speech_models(Some(backend))
            && !loaded.iter().any(|m| m == &model_id)
            && self.register_managed_package(backend, &model_id).is_ok()
        {
            resp = self.http_post_json(
                backend,
                "/v1/audio/speech",
                &v1_payload,
                Duration::from_secs(180),
            )?;
        }

        // Fallback to `/api/tts` (FastAPI main.py) or `/api/speech/tts` (speech_server.py) on 404/405.
        if matches!(resp.status().as_u16(), 404 | 405) {
            let api_tts_resp = self.http_post_json(
                backend,
                "/api/tts",
                &json!({
                    "text": text,
                    "voice": if trimmed_voice.is_empty() { "Easton" } else { trimmed_voice },
                    "lang": if lang.trim().is_empty() { "en" } else { lang.trim() },
                    "speed": speed,
                }),
                Duration::from_secs(180),
            )?;

            if api_tts_resp.status().as_u16() != 404 {
                resp = api_tts_resp;
            } else {
                resp = self.http_post_json(
                    backend,
                    "/api/speech/tts",
                    &json!({
                        "repo": model_id,
                        "text": text,
                        "voice": if trimmed_voice.is_empty() { "default" } else { trimmed_voice },
                        "lang": if lang.trim().is_empty() { "en" } else { lang.trim() },
                        "speed": speed,
                    }),
                    Duration::from_secs(180),
                )?;
            }
        }

        let ok_resp = check_http_success(resp)?;
        let raw_bytes = ok_resp.bytes().map_err(|e| SpeechError::Transport {
            backend: backend.to_string(),
            detail: e.to_string(),
        })?;

        normalize_wav_bytes(&raw_bytes, Some(CANONICAL_SAMPLE_RATE), None).map_err(|_| {
            SpeechError::BackendModel("The speech backend returned an invalid WAV file.".into())
        })
    }

    fn http_get(
        &self,
        backend: &str,
        route: &str,
        query: Option<&[(&str, &str)]>,
        timeout: Duration,
    ) -> Result<Response, SpeechError> {
        let url = format!("{backend}{route}");
        let mut req = self.http_client.get(&url).timeout(timeout);
        if let Some(params) = query {
            req = req.query(params);
        }
        req.send().map_err(|e| SpeechError::Transport {
            backend: backend.to_string(),
            detail: e.to_string(),
        })
    }

    fn http_post_json(
        &self,
        backend: &str,
        route: &str,
        payload: &Value,
        timeout: Duration,
    ) -> Result<Response, SpeechError> {
        let url = format!("{backend}{route}");
        self.http_client
            .post(&url)
            .timeout(timeout)
            .json(payload)
            .send()
            .map_err(|e| SpeechError::Transport {
                backend: backend.to_string(),
                detail: e.to_string(),
            })
    }
}

impl Drop for SpeechRouter {
    fn drop(&mut self) {
        let _ = self.disconnect_and_cleanup();
        self.local_hardware.shutdown();
    }
}

fn build_pooled_http_client() -> Client {
    Client::builder()
        .redirect(Policy::none())
        .no_proxy()
        .connect_timeout(Duration::from_secs(8))
        .pool_max_idle_per_host(8)
        .build()
        .unwrap_or_else(|_| Client::new())
}

fn is_active_install_state(state: Option<&str>) -> bool {
    matches!(state, Some("queued" | "running" | "cancelling"))
}

fn is_json_truthy(val: Option<&Value>) -> bool {
    match val {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().map(|f| f != 0.0).unwrap_or(false),
        Some(Value::String(s)) => !s.is_empty(),
        Some(Value::Array(a)) => !a.is_empty(),
        Some(Value::Object(o)) => !o.is_empty(),
    }
}

fn check_http_success(resp: Response) -> Result<Response, SpeechError> {
    if resp.status().is_success() {
        return Ok(resp);
    }
    Err(extract_backend_http_error(resp))
}

fn extract_backend_http_error(resp: Response) -> SpeechError {
    let status = resp.status().as_u16();
    let detail = resp
        .json::<Value>()
        .ok()
        .and_then(|body| {
            let obj = body.as_object()?;
            if let Some(err_obj) = obj.get("error").and_then(Value::as_object)
                && let Some(msg) = err_obj.get("message").and_then(Value::as_str)
            {
                return Some(msg.to_string());
            }
            obj.get("detail")
                .and_then(Value::as_str)
                .map(str::to_string)
        })
        .unwrap_or_else(|| format!("The speech backend returned HTTP {status}."));
    SpeechError::BackendModel(detail)
}

fn check_and_parse_json_object(
    resp: Response,
) -> Result<serde_json::Map<String, Value>, SpeechError> {
    let ok_resp = check_http_success(resp)?;
    let val: Value = ok_resp.json().map_err(|_| {
        SpeechError::BackendModel(
            "The speech backend returned an invalid model description.".into(),
        )
    })?;
    match val {
        Value::Object(map) => Ok(map),
        _ => Err(SpeechError::BackendModel(
            "The speech backend returned an invalid model description.".into(),
        )),
    }
}

fn parse_configured_model_dict(
    map: &serde_json::Map<String, Value>,
) -> Result<ConfiguredSpeechModel, SpeechError> {
    let repo = map
        .get("repo")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            SpeechError::BackendModel(
                "The speech backend returned an invalid model description.".into(),
            )
        })?
        .to_string();
    let device = map
        .get("device")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            SpeechError::BackendModel(
                "The speech backend returned an invalid model description.".into(),
            )
        })?
        .to_string();

    let engine = map
        .get("engine")
        .and_then(Value::as_str)
        .unwrap_or("remote")
        .to_string();
    let revision = map
        .get("revision")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    let managed = map.get("managed").and_then(Value::as_bool) == Some(true);
    let voices = map
        .get("voices")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect::<Vec<_>>()
        })
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| vec!["default".to_string()]);

    Ok(ConfiguredSpeechModel {
        repo,
        engine,
        device,
        revision,
        voices,
        managed,
    })
}
