use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use phonon_cuda_ssh::{
    ComputeTarget, ConfiguredSpeechModel, CudaBootstrapStage, CudaStatus,
    DEFAULT_AUDIO_CPP_PACKAGE, SpeechRouter,
};
use phonon_engine::{
    EngineError, EngineResult, EngineService, InitResponse, WorkerSpeechHooks,
};
use serde_json::{Value, json};

/// Strip an optional `ssh:` shorthand prefix (e.g. `ssh:user@host`) while leaving `ssh://...` intact.
pub fn strip_shorthand_ssh_prefix(raw: &str) -> &str {
    let trimmed = raw.trim();
    if trimmed.len() > 4
        && trimmed[..4].eq_ignore_ascii_case("ssh:")
        && !trimmed[..trimmed.len().min(6)].eq_ignore_ascii_case("ssh://")
    {
        trimmed[4..].trim()
    } else {
        trimmed
    }
}

fn configured_model_to_wire_json(model: &ConfiguredSpeechModel) -> Value {
    let mut map = serde_json::Map::new();
    map.insert("repo".into(), Value::String(model.repo.clone()));
    map.insert("engine".into(), Value::String(model.engine.clone()));
    map.insert("device".into(), Value::String(model.device.clone()));
    map.insert("revision".into(), Value::String(model.revision.clone()));
    map.insert(
        "voices".into(),
        Value::Array(
            model
                .voices
                .iter()
                .map(|v| Value::String(v.clone()))
                .collect(),
        ),
    );
    if model.managed {
        map.insert("managed".into(), Value::Bool(true));
    }
    Value::Object(map)
}

fn resolve_local_model_cache_path(repo: &str) -> String {
    if let Some(dir) = std::env::var_os("PHONON_MODEL_DIR")
        && !dir.is_empty()
    {
        return PathBuf::from(dir).display().to_string();
    }
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join(".cache/reader/models");
    let slug: String = repo
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.') {
                c
            } else {
                '_'
            }
        })
        .collect();
    base.join(if slug.is_empty() { "local" } else { &slug })
        .display()
        .to_string()
}

/// Production [`WorkerSpeechHooks`] bridging [`EngineService`] NDJSON/`\x00PHB` IPC operations
/// to [`SpeechRouter`] (Local Mac/Linux Hardware, Direct HTTP/HTTPS, and VS Code Server-style
/// Remote CUDA over SSH with automatic remote teardown on disconnect or EOF).
pub struct SpeechRouterWorkerHooks {
    router: Arc<SpeechRouter>,
}

impl Default for SpeechRouterWorkerHooks {
    fn default() -> Self {
        Self::new(Arc::new(SpeechRouter::new()))
    }
}

impl SpeechRouterWorkerHooks {
    pub fn new(router: Arc<SpeechRouter>) -> Self {
        Self { router }
    }

    pub fn router(&self) -> &Arc<SpeechRouter> {
        &self.router
    }

    /// Tear down any active remote CUDA SSH tunnel, delete `/tmp/phonon-cuda-server-*` on the
    /// remote machine, and stop any local `audiocpp_server` sidecar.
    pub fn shutdown_and_cleanup(&self) {
        let _ = self.router.disconnect_and_cleanup();
        self.router.local_hardware().shutdown();
    }

    fn map_cuda_stage_to_model_phase(stage: CudaBootstrapStage) -> &'static str {
        match stage {
            CudaBootstrapStage::Handshaking => "ssh_handshake",
            CudaBootstrapStage::ProbingNvidiaGpu => "verifying_cuda_gpu",
            CudaBootstrapStage::StartingRemoteServer => "starting_remote_server",
            CudaBootstrapStage::OpeningEncryptedTunnel | CudaBootstrapStage::VerifyingHealth => {
                "forwarding_tunnel"
            }
        }
    }
}

impl Drop for SpeechRouterWorkerHooks {
    fn drop(&mut self) {
        self.shutdown_and_cleanup();
    }
}

impl WorkerSpeechHooks for SpeechRouterWorkerHooks {
    fn customize_init(&mut self, _service: &EngineService, init: &mut InitResponse) {
        // Standalone embedded worker always has local hardware synthesis ready out of the box
        // (Apple Silicon Metal sidecar, macOS native 24 kHz hardware speech, Linux Piper/eSpeak, or pure-Rust synth).
        if !self.router.local_hardware().engine_label().is_empty() {
            init.weights_ready = true;
        }

        // Normalize OCR engine wire identifier `"vision"` -> `"macos_vision"` to match
        // macOS SwiftUI `OCREngine.macOSVision` (`WorkspaceOCRControls`).
        for engine in &mut init.ocr_engines {
            if engine == "vision" {
                *engine = "macos_vision".to_string();
            }
        }

        // Guard startup coherence: if `speech_backend` is empty, ensure `speech_model` is not a
        // remote-only (pathless or `managed: true`) descriptor so strict Swift `InitResult`
        // decoding always succeeds.
        let backend_is_empty = init
            .preferences
            .speech_backend
            .as_deref()
            .unwrap_or("")
            .trim()
            .is_empty();
        if backend_is_empty
            && let Some(Value::Object(ref obj)) = init.preferences.speech_model
            && !obj.is_empty()
        {
            let has_local_path = obj
                .get("path")
                .and_then(Value::as_str)
                .is_some_and(|p| !p.trim().is_empty());
            let is_managed = obj.get("managed").and_then(Value::as_bool) == Some(true);
            if !has_local_path || is_managed {
                init.preferences.speech_model = None;
            }
        }
    }

    fn synthesize(
        &mut self,
        _service: &EngineService,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
        args: &serde_json::Map<String, Value>,
    ) -> EngineResult<Vec<u8>> {
        let req_backend = args
            .get("backend")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim();

        // When SpeechRouter does NOT already have an active SSH or DirectHttp session, honor an
        // explicit remote backend from `args` (such as persisted `speech_backend` on session resume).
        // When an SSH CUDA tunnel IS active, always route through it even if `args.backend` is stale/empty!
        if matches!(self.router.active_target(), ComputeTarget::LocalHardware)
            && !req_backend.is_empty()
        {
            let cleaned = strip_shorthand_ssh_prefix(req_backend);
            if let Ok(parsed_target) = ComputeTarget::parse(cleaned) {
                match parsed_target {
                    ComputeTarget::DirectHttp { .. } => {
                        let _ = self.router.connect_target(parsed_target, None);
                    }
                    ComputeTarget::RemoteCudaSsh(_) => {
                        let _ = self
                            .router
                            .connect_target_or_fallback_local(parsed_target, None);
                    }
                    ComputeTarget::LocalHardware => {}
                }
            }
        }

        let local_model = args
            .get("model")
            .filter(|v| v.as_object().is_some_and(|m| !m.is_empty()));

        self.router
            .synthesize_with_local_model(text, voice, lang, speed, local_model)
            .map_err(|e| EngineError::InvalidOperation(e.to_string()))
    }

    fn list_speech_models(
        &mut self,
        _service: &EngineService,
        backend: &str,
    ) -> EngineResult<Value> {
        let trimmed = backend.trim();
        let entries = if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("cuda-ssh") {
            self.router
                .list_speech_catalog(None)
                .map_err(|e| EngineError::InvalidOperation(e.to_string()))?
        } else {
            let cleaned = strip_shorthand_ssh_prefix(trimmed);
            let parsed = ComputeTarget::parse(cleaned)
                .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;
            match parsed {
                ComputeTarget::LocalHardware => self
                    .router
                    .list_speech_catalog(None)
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?,
                ComputeTarget::DirectHttp { base_url } => self
                    .router
                    .list_speech_catalog(Some(&base_url))
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?,
                ComputeTarget::RemoteCudaSsh(ref ssh_target) => {
                    let already_connected = match self.router.active_target() {
                        ComputeTarget::RemoteCudaSsh(ref active_ssh) => active_ssh == ssh_target,
                        _ => false,
                    };
                    if !already_connected {
                        self.router
                            .connect_target(parsed, None)
                            .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;
                    }
                    self.router
                        .list_speech_catalog(None)
                        .map_err(|e| EngineError::InvalidOperation(e.to_string()))?
                }
            }
        };

        Ok(json!({ "models": entries }))
    }

    fn configure_speech(
        &mut self,
        service: &EngineService,
        backend: &str,
        repo: &str,
        progress: &mut dyn FnMut(&str, i32),
    ) -> EngineResult<Value> {
        let raw_backend = backend.trim();
        let trimmed_repo = repo.trim();

        // Mode 1: Empty backend -> Local Mac / Linux Hardware (disconnects & cleans up any active SSH session).
        if raw_backend.is_empty() {
            self.router
                .use_local_hardware()
                .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

            let model_val = if trimmed_repo.is_empty() {
                json!({})
            } else {
                progress("loading", -1);
                match self
                    .router
                    .local_hardware()
                    .prepare_local_model(trimmed_repo)
                {
                    Ok(Some(prepared_model)) => prepared_model,
                    Ok(None) => json!({
                        "repo": trimmed_repo,
                        "engine": "phonon",
                        "path": resolve_local_model_cache_path(trimmed_repo),
                        "device": self.router.local_hardware().device_id(),
                        "revision": "local",
                        "languages": ["en"],
                        "voices": ["default", "Easton"],
                    }),
                    Err(err) => return Err(EngineError::InvalidOperation(err.to_string())),
                }
            };

            let mut patch = serde_json::Map::new();
            patch.insert("speech_backend".into(), Value::String(String::new()));
            patch.insert("speech_model".into(), model_val.clone());
            patch.insert("speech_model_voice".into(), Value::String("default".into()));
            patch.insert("cuda_mode".into(), Value::String("local".into()));
            patch.insert("cuda_address".into(), Value::String(String::new()));
            patch.insert("cuda_gpu_name".into(), Value::String(String::new()));
            patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
            service.update_preferences(&patch)?;

            return Ok(json!({
                "preferences": {
                    "speech_backend": "",
                    "speech_model": model_val,
                    "speech_model_voice": "default",
                },
                "weights_ready": true,
            }));
        }

        let cleaned_target = strip_shorthand_ssh_prefix(raw_backend);
        let parsed_target = ComputeTarget::parse(cleaned_target)
            .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

        let progress_cell = Mutex::new(progress);

        match parsed_target {
            ComputeTarget::LocalHardware => {
                self.configure_speech(service, "", trimmed_repo, progress_cell.into_inner().unwrap())
            }
            // Mode 2: Direct HTTP/HTTPS server (disconnects any active SSH session first).
            ComputeTarget::DirectHttp { base_url } => {
                self.router
                    .connect_direct_url(&base_url)
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

                let configured = self
                    .router
                    .configure_speech(
                        Some(&base_url),
                        trimmed_repo,
                        Some(&|phase, pct| {
                            if let Ok(mut cb) = progress_cell.lock() {
                                (**cb)(phase, pct);
                            }
                        }),
                    )
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

                let model_val = configured
                    .speech_model
                    .as_ref()
                    .map(configured_model_to_wire_json)
                    .unwrap_or_else(|| {
                        json!({
                            "repo": if trimmed_repo.is_empty() { DEFAULT_AUDIO_CPP_PACKAGE } else { trimmed_repo },
                            "engine": "audio.cpp",
                            "device": "cuda",
                            "revision": "",
                            "voices": ["default"],
                            "managed": true,
                        })
                    });

                let mut patch = serde_json::Map::new();
                patch.insert(
                    "speech_backend".into(),
                    Value::String(configured.speech_backend.clone()),
                );
                patch.insert("speech_model".into(), model_val.clone());
                patch.insert(
                    "speech_model_voice".into(),
                    Value::String(configured.speech_model_voice.clone()),
                );
                patch.insert("cuda_mode".into(), Value::String("direct_url".into()));
                patch.insert(
                    "cuda_address".into(),
                    Value::String(configured.speech_backend.clone()),
                );
                patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                service.update_preferences(&patch)?;

                Ok(json!({
                    "preferences": {
                        "speech_backend": configured.speech_backend,
                        "speech_model": model_val,
                        "speech_model_voice": configured.speech_model_voice,
                    },
                    "weights_ready": true,
                }))
            }
            // Mode 3: Automatic VS Code Server-style Remote CUDA over SSH!
            ComputeTarget::RemoteCudaSsh(ssh_target) => {
                let connected_status = self
                    .router
                    .connect_ssh(
                        ssh_target,
                        Some(&|st| {
                            if let CudaStatus::ConnectingSsh { stage, .. } = st
                                && let Ok(mut cb) = progress_cell.lock()
                            {
                                (**cb)(Self::map_cuda_stage_to_model_phase(stage), -1);
                            }
                        }),
                    )
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

                let (gpu_name, tunnel_url, remote_engine) = match connected_status {
                    CudaStatus::ConnectedCudaSsh {
                        gpu_name,
                        local_tunnel_url,
                        remote_engine,
                        ..
                    } => (gpu_name, local_tunnel_url, remote_engine),
                    _ => (String::new(), String::new(), "audio.cpp".to_string()),
                };

                let configured = self
                    .router
                    .configure_speech(
                        None,
                        trimmed_repo,
                        Some(&|phase, pct| {
                            if let Ok(mut cb) = progress_cell.lock() {
                                (**cb)(phase, pct);
                            }
                        }),
                    )
                    .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

                let model_val = configured
                    .speech_model
                    .as_ref()
                    .map(configured_model_to_wire_json)
                    .unwrap_or_else(|| {
                        json!({
                            "repo": if trimmed_repo.is_empty() { DEFAULT_AUDIO_CPP_PACKAGE } else { trimmed_repo },
                            "engine": remote_engine,
                            "device": "cuda",
                            "revision": "ssh",
                            "voices": ["default"],
                            "managed": true,
                        })
                    });

                let persisted_backend = cleaned_target.to_string();
                let mut patch = serde_json::Map::new();
                patch.insert(
                    "speech_backend".into(),
                    Value::String(persisted_backend.clone()),
                );
                patch.insert("speech_model".into(), model_val.clone());
                patch.insert(
                    "speech_model_voice".into(),
                    Value::String(configured.speech_model_voice.clone()),
                );
                patch.insert("cuda_mode".into(), Value::String("cuda_ssh".into()));
                patch.insert(
                    "cuda_address".into(),
                    Value::String(raw_backend.to_string()),
                );
                patch.insert("cuda_gpu_name".into(), Value::String(gpu_name.clone()));
                patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                service.update_preferences(&patch)?;

                Ok(json!({
                    "preferences": {
                        "speech_backend": persisted_backend,
                        "speech_model": model_val,
                        "speech_model_voice": configured.speech_model_voice,
                        "cuda_mode": "cuda_ssh",
                        "cuda_address": raw_backend,
                        "cuda_gpu_name": gpu_name,
                    },
                    "cuda_mode": "cuda_ssh",
                    "cuda_address": raw_backend,
                    "cuda_gpu_name": gpu_name,
                    "tunnel_url": tunnel_url,
                    "weights_ready": true,
                }))
            }
        }
    }

    fn configure_compute(
        &mut self,
        service: &EngineService,
        mode: &str,
        address: &str,
        progress: &mut dyn FnMut(&str, i32),
    ) -> EngineResult<Value> {
        let trimmed_addr = address.trim();
        if mode.eq_ignore_ascii_case("local") || trimmed_addr.is_empty() {
            self.router
                .use_local_hardware()
                .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;
            let summary = self.router.local_hardware().engine_label();

            let mut patch = serde_json::Map::new();
            patch.insert("speech_backend".into(), Value::String(String::new()));
            patch.insert("speech_model".into(), json!({}));
            patch.insert("speech_model_voice".into(), Value::String("default".into()));
            patch.insert("cuda_mode".into(), Value::String("local".into()));
            patch.insert("cuda_address".into(), Value::String(String::new()));
            patch.insert("cuda_gpu_name".into(), Value::String(String::new()));
            patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
            service.update_preferences(&patch)?;

            return Ok(json!({
                "mode": "local",
                "address": "",
                "gpu_name": "",
                "tunnel_url": "",
                "summary": summary,
            }));
        }

        let cleaned = strip_shorthand_ssh_prefix(trimmed_addr);
        let parsed = ComputeTarget::parse(cleaned)
            .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;
        let progress_cell = Mutex::new(progress);
        let status = self
            .router
            .connect_target(
                parsed,
                Some(&|st| {
                    if let CudaStatus::ConnectingSsh { stage, .. } = st
                        && let Ok(mut cb) = progress_cell.lock()
                    {
                        (**cb)(Self::map_cuda_stage_to_model_phase(stage), -1);
                    }
                }),
            )
            .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;

        match status {
            CudaStatus::ConnectedCudaSsh {
                target,
                gpu_name,
                local_tunnel_url,
                ..
            } => {
                let mut patch = serde_json::Map::new();
                patch.insert("cuda_mode".into(), Value::String("cuda_ssh".into()));
                patch.insert(
                    "cuda_address".into(),
                    Value::String(trimmed_addr.to_string()),
                );
                patch.insert("cuda_gpu_name".into(), Value::String(gpu_name.clone()));
                patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                service.update_preferences(&patch)?;
                Ok(json!({
                    "mode": "cuda_ssh",
                    "address": target,
                    "gpu_name": gpu_name,
                    "tunnel_url": local_tunnel_url,
                    "summary": format!("CUDA SSH • {gpu_name}"),
                }))
            }
            CudaStatus::ConnectedDirectUrl { base_url } => {
                let mut patch = serde_json::Map::new();
                patch.insert("cuda_mode".into(), Value::String("direct_url".into()));
                patch.insert("cuda_address".into(), Value::String(base_url.clone()));
                patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                service.update_preferences(&patch)?;
                Ok(json!({
                    "mode": "direct_url",
                    "address": base_url,
                    "gpu_name": "",
                    "tunnel_url": "",
                    "summary": format!("Remote Server • {base_url}"),
                }))
            }
            _ => {
                let summary = self.router.local_hardware().engine_label();
                Ok(json!({
                    "mode": "local",
                    "address": "",
                    "gpu_name": "",
                    "tunnel_url": "",
                    "summary": summary,
                }))
            }
        }
    }

    fn compute_status(&mut self, service: &EngineService) -> EngineResult<Value> {
        match self.router.status() {
            CudaStatus::ConnectedCudaSsh {
                target,
                gpu_name,
                local_tunnel_url,
                ..
            } => Ok(json!({
                "mode": "cuda_ssh",
                "address": target,
                "gpu_name": gpu_name,
                "tunnel_url": local_tunnel_url,
                "summary": format!("CUDA SSH • {gpu_name}"),
            })),
            CudaStatus::ConnectedDirectUrl { base_url } => Ok(json!({
                "mode": "direct_url",
                "address": base_url,
                "gpu_name": "",
                "tunnel_url": "",
                "summary": format!("Remote Server • {base_url}"),
            })),
            _ => {
                let prefs = service.library().get_preferences();
                let summary = self.router.local_hardware().engine_label();
                Ok(json!({
                    "mode": prefs.cuda_mode.unwrap_or_else(|| "local".to_string()),
                    "address": prefs.cuda_address.unwrap_or_default(),
                    "gpu_name": prefs
                        .extra
                        .get("cuda_gpu_name")
                        .and_then(Value::as_str)
                        .unwrap_or(""),
                    "tunnel_url": "",
                    "summary": summary,
                }))
            }
        }
    }
}

/// Run the embedded NDJSON + `\x00PHB` binary IPC stdio worker loop and guarantee remote CUDA
/// SSH teardown before returning.
pub fn run_embedded_worker_stdio<R: BufRead, W: Write>(
    service: &EngineService,
    reader: R,
    writer: W,
    binary_ipc: bool,
    hooks: &mut SpeechRouterWorkerHooks,
) -> anyhow::Result<()> {
    let loop_result = service.run_stdio_worker_loop_with_hooks(reader, writer, binary_ipc, hooks);
    // Guarantee 100% remote CUDA teardown & temp cleanup on stdin EOF before worker exits.
    hooks.shutdown_and_cleanup();
    loop_result
}
