//! Local Mac & Linux hardware speech synthesis engine ("if no CUDA, use Mac/Linux's own hardware").
//!
//! Tiered fallback order:
//! 1. **Managed local `audiocpp_server` sidecar** (if binary + model weights exist locally):
//!    - macOS: `--backend metal` (Apple Silicon / Metal GPU)
//!    - Linux: `--backend cuda` if `/dev/nvidia0` exists, otherwise `--backend cpu`
//!    - Automatically terminated & reaped on `Drop`.
//! 2. **Native OS hardware speech**:
//!    - macOS (`#[cfg(target_os = "macos")]`): `/usr/bin/say -f <temp_txt> -o <temp_wav> --data-format=LEI16@24000`
//!      (passes arbitrary book text via temp file so punctuation never touches CLI parsing, and
//!      normalizes into canonical 44-byte 24 kHz PCM16 mono RIFF/WAVE).
//!    - Linux (`#[cfg(target_os = "linux")]`): `piper` (stdin) or `espeak-ng --stdin -w <temp_wav> -s <wpm>`
//!      resampled to canonical 24 kHz PCM16 mono WAV.
//! 3. **Pure-Rust multi-harmonic syllable-cadenced voiced envelope synthesizer**:
//!    - Warm, click-free 24 kHz PCM16 mono RIFF/WAVE fallback for headless containers & tests.

use std::env;
use std::fs;
#[cfg(target_os = "linux")]
use std::io::Write;
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
#[cfg(target_os = "macos")]
use std::sync::OnceLock;
use std::thread;
use std::time::{Duration, Instant};

use reqwest::blocking::Client;
use reqwest::redirect::Policy;
use serde_json::json;
use tempfile::TempDir;
use thiserror::Error;

use crate::wav::{
    CANONICAL_SAMPLE_RATE, MAX_SPEED, MIN_SPEED, WavError, normalize_wav_bytes, silent_wav_50ms,
    synthesize_pure_rust_voiced_wav,
};

#[derive(Debug, Error)]
pub enum LocalSpeechError {
    #[error("Local audio.cpp sidecar failed: {0}")]
    SidecarFailed(String),

    #[error("Native speech synthesis command failed: {0}")]
    NativeCommandFailed(String),

    #[error("Invalid WAV output from local synthesizer: {0}")]
    InvalidWav(#[from] WavError),

    #[error("I/O error during local speech synthesis: {0}")]
    Io(#[from] std::io::Error),
}

/// Optional overrides for local hardware binary/model discovery (useful for hermetic tests).
#[derive(Debug, Clone, Default)]
pub struct LocalHardwareConfig {
    /// Optional explicit path to a local `audiocpp_server` executable.
    pub audiocpp_binary: Option<PathBuf>,
    /// Optional explicit path to local `audio.cpp` models root directory.
    pub models_root: Option<PathBuf>,
    /// Disable local `audiocpp_server` discovery (forces native OS / pure-Rust tiers).
    pub disable_local_audiocpp: bool,
    /// Force pure-Rust multi-harmonic voiced envelope fallback (useful for cross-platform tests).
    pub force_pure_rust_fallback: bool,
}

/// Managed local `audiocpp_server` child process bound strictly to `127.0.0.1:<port>`.
pub struct ManagedLocalAudioCpp {
    base_url: String,
    backend_device: String,
    model_id: String,
    child: Option<Child>,
    _temp_dir: TempDir,
}

impl std::fmt::Debug for ManagedLocalAudioCpp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ManagedLocalAudioCpp")
            .field("base_url", &self.base_url)
            .field("backend_device", &self.backend_device)
            .field("model_id", &self.model_id)
            .finish()
    }
}

impl ManagedLocalAudioCpp {
    fn spawn(
        binary: &Path,
        models_root: &Path,
        phonon_model_dir: Option<&Path>,
    ) -> Result<Self, LocalSpeechError> {
        let runtime_dir = binary
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));

        let temp_dir = tempfile::Builder::new()
            .prefix("phonon-local-audiocpp-")
            .tempdir()?;

        let listener = TcpListener::bind("127.0.0.1:0")?;
        let port = listener.local_addr()?.port();
        drop(listener);

        let backend_device = preferred_local_compute_backend().to_string();

        let mut args = vec![
            "--host".to_string(),
            "127.0.0.1".to_string(),
            "--port".to_string(),
            port.to_string(),
            "--backend".to_string(),
            backend_device.clone(),
            "--no-ui".to_string(),
            "--ui-management".to_string(),
            "--max-loaded-models".to_string(),
            "1".to_string(),
            "--models-root".to_string(),
            models_root.display().to_string(),
        ];

        let model_id = if let Some(p_dir) = phonon_model_dir {
            args.extend([
                "--model".to_string(),
                p_dir.display().to_string(),
                "--family".to_string(),
                "gradium_phonon".to_string(),
                "--model-id".to_string(),
                "gradium/phonon-31m-en".to_string(),
                "--task".to_string(),
                "tts".to_string(),
                "--mode".to_string(),
                "offline".to_string(),
            ]);
            "gradium/phonon-31m-en".to_string()
        } else {
            let cfg_path = temp_dir.path().join("audio-cpp-server.json");
            fs::write(&cfg_path, "{\n  \"ui_management\": true,\n  \"models\": []\n}\n")?;
            args.push("--config".to_string());
            args.push(cfg_path.display().to_string());
            "gradium_phonon_31m_en_q8_0".to_string()
        };

        let mut cmd = Command::new(binary);
        cmd.current_dir(&runtime_dir)
            .args(&args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());

        let cuda_rt = runtime_dir.join("cuda-runtime");
        let existing_ld = env::var("LD_LIBRARY_PATH").unwrap_or_default();
        let ld_path = if existing_ld.is_empty() {
            format!("{}:{}", cuda_rt.display(), runtime_dir.display())
        } else {
            format!(
                "{}:{}:{}",
                cuda_rt.display(),
                runtime_dir.display(),
                existing_ld
            )
        };
        cmd.env("LD_LIBRARY_PATH", &ld_path);
        #[cfg(target_os = "macos")]
        {
            let existing_dyld = env::var("DYLD_LIBRARY_PATH").unwrap_or_default();
            let dyld_path = if existing_dyld.is_empty() {
                runtime_dir.display().to_string()
            } else {
                format!("{}:{}", runtime_dir.display(), existing_dyld)
            };
            cmd.env("DYLD_LIBRARY_PATH", dyld_path);
        }

        let mut child = cmd.spawn().map_err(|e| {
            LocalSpeechError::SidecarFailed(format!(
                "Failed to spawn {}: {e}",
                binary.display()
            ))
        })?;

        let base_url = format!("http://127.0.0.1:{port}");
        let client = Client::builder()
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(2))
            .timeout(Duration::from_secs(3))
            .build()
            .map_err(|e| LocalSpeechError::SidecarFailed(e.to_string()))?;

        let health_url = format!("{base_url}/health");
        let models_url = format!("{base_url}/v1/models");
        let deadline = Instant::now() + Duration::from_secs(15);
        let mut ready = false;

        while Instant::now() < deadline {
            if let Ok(Some(status)) = child.try_wait() {
                return Err(LocalSpeechError::SidecarFailed(format!(
                    "Local audiocpp_server exited prematurely with {status}"
                )));
            }
            if let Ok(r) = client.get(&health_url).send()
                && r.status().is_success()
            {
                ready = true;
                break;
            }
            if let Ok(r) = client.get(&models_url).send()
                && r.status().is_success()
            {
                ready = true;
                break;
            }
            thread::sleep(Duration::from_millis(80));
        }

        if !ready {
            let _ = child.kill();
            let _ = child.wait();
            return Err(LocalSpeechError::SidecarFailed(
                "Timed out waiting for local audiocpp_server /health".to_string(),
            ));
        }

        Ok(Self {
            base_url,
            backend_device,
            model_id,
            child: Some(child),
            _temp_dir: temp_dir,
        })
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    pub fn backend_device(&self) -> &str {
        &self.backend_device
    }

    pub fn is_running(&mut self) -> bool {
        match self.child.as_mut() {
            Some(c) => matches!(c.try_wait(), Ok(None)),
            None => false,
        }
    }

    pub fn stop(&mut self) {
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
}

impl Drop for ManagedLocalAudioCpp {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Thread-safe local Mac/Linux hardware speech engine with managed `audio.cpp` sidecar support.
pub struct LocalHardwareEngine {
    config: LocalHardwareConfig,
    sidecar: Mutex<Option<ManagedLocalAudioCpp>>,
    http_client: Client,
}

impl std::fmt::Debug for LocalHardwareEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalHardwareEngine")
            .field("engine_label", &self.engine_label())
            .finish()
    }
}

impl Default for LocalHardwareEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl LocalHardwareEngine {
    /// Create a new local hardware speech engine with automatic runtime & OS capability detection.
    pub fn new() -> Self {
        Self::with_config(LocalHardwareConfig::default())
    }

    /// Create a local hardware speech engine with explicit discovery overrides.
    pub fn with_config(config: LocalHardwareConfig) -> Self {
        let http_client = Client::builder()
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(120))
            .build()
            .unwrap_or_else(|_| Client::new());

        Self {
            config,
            sidecar: Mutex::new(None),
            http_client,
        }
    }

    /// Human-readable label describing the active local hardware backend for UI status indicators.
    pub fn engine_label(&self) -> String {
        if self.config.force_pure_rust_fallback {
            return "Phonon Built-in Harmonic Synth (24 kHz)".to_string();
        }
        if !self.config.disable_local_audiocpp
            && discover_local_audiocpp_with_weights(&self.config).is_some()
        {
            let dev = preferred_local_compute_backend();
            return match dev {
                "metal" => "Local audio.cpp (Apple Silicon Metal)".to_string(),
                "cuda" => "Local audio.cpp (Local NVIDIA CUDA)".to_string(),
                _ => "Local audio.cpp (Local CPU)".to_string(),
            };
        }

        #[cfg(target_os = "macos")]
        {
            if Path::new("/usr/bin/say").exists() {
                return "macOS Native Hardware Speech".to_string();
            }
        }

        #[cfg(target_os = "linux")]
        {
            if discover_linux_piper().is_some() {
                return "Linux Local Piper Neural TTS".to_string();
            }
            if discover_linux_espeak().is_some() {
                return "Linux Local eSpeak-NG".to_string();
            }
        }

        "Phonon Built-in Harmonic Synth (24 kHz)".to_string()
    }

    /// Machine-readable compute device identifier (`"metal"`, `"cuda"`, `"cpu"`, `"macos-say"`).
    pub fn device_id(&self) -> &'static str {
        if self.config.force_pure_rust_fallback {
            return "cpu";
        }
        if !self.config.disable_local_audiocpp
            && discover_local_audiocpp_with_weights(&self.config).is_some()
        {
            return preferred_local_compute_backend();
        }
        #[cfg(target_os = "macos")]
        {
            if Path::new("/usr/bin/say").exists() {
                return "macos-say";
            }
        }
        "cpu"
    }

    /// Ensure the managed local `audiocpp_server` sidecar is running if local binary + weights
    /// are installed, returning its `http://127.0.0.1:<port>` base URL.
    pub fn ensure_local_audiocpp_url(&self) -> Result<Option<(String, String)>, LocalSpeechError> {
        if self.config.force_pure_rust_fallback || self.config.disable_local_audiocpp {
            return Ok(None);
        }
        let Some(found) = discover_local_audiocpp_with_weights(&self.config) else {
            return Ok(None);
        };

        let mut guard = self
            .sidecar
            .lock()
            .map_err(|_| LocalSpeechError::SidecarFailed("sidecar mutex poisoned".into()))?;

        if let Some(ref mut existing) = *guard {
            if existing.is_running() {
                return Ok(Some((
                    existing.base_url.clone(),
                    existing.model_id.clone(),
                )));
            }
            existing.stop();
            *guard = None;
        }

        let spawned = ManagedLocalAudioCpp::spawn(
            &found.binary,
            &found.models_root,
            found.phonon_dir.as_deref(),
        )?;
        let info = (spawned.base_url.clone(), spawned.model_id.clone());
        *guard = Some(spawned);
        Ok(Some(info))
    }

    /// Stop any managed local `audiocpp_server` child process immediately.
    pub fn shutdown(&self) {
        if let Ok(mut guard) = self.sidecar.lock()
            && let Some(mut child_mgr) = guard.take()
        {
            child_mgr.stop();
        }
    }

    /// Synthesize speech on local Mac or Linux hardware into a canonical 24 kHz 16-bit mono WAV.
    pub fn synthesize(
        &self,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
    ) -> Result<Vec<u8>, LocalSpeechError> {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Ok(silent_wav_50ms());
        }
        let clamped_speed = speed.clamp(MIN_SPEED, MAX_SPEED);

        if self.config.force_pure_rust_fallback {
            return Ok(synthesize_pure_rust_voiced_wav(
                trimmed,
                voice,
                clamped_speed,
            ));
        }

        // Tier 1: Managed local `audiocpp_server` sidecar (--backend metal on macOS, cuda/cpu on Linux).
        if let Ok(Some((base_url, model_id))) = self.ensure_local_audiocpp_url()
            && let Ok(wav) =
                self.synthesize_via_sidecar(&base_url, &model_id, trimmed, voice, clamped_speed)
        {
            return Ok(wav);
        }

        // Tier 2 (macOS): Native macOS hardware speech synthesizer (`/usr/bin/say`).
        #[cfg(target_os = "macos")]
        {
            if Path::new("/usr/bin/say").exists()
                && let Ok(wav) = synthesize_macos_say(trimmed, voice, lang, clamped_speed)
            {
                return Ok(wav);
            }
        }

        // Tier 2 (Linux): `piper` neural TTS or `espeak-ng`, feeding text safely over stdin.
        #[cfg(target_os = "linux")]
        {
            let _ = lang;
            if let Some((piper_bin, piper_model)) = discover_linux_piper()
                && let Ok(wav) =
                    synthesize_linux_piper(&piper_bin, &piper_model, trimmed, clamped_speed)
            {
                return Ok(wav);
            }
            if let Some(espeak_bin) = discover_linux_espeak()
                && let Ok(wav) = synthesize_linux_espeak(&espeak_bin, trimmed, lang, clamped_speed)
            {
                return Ok(wav);
            }
        }

        #[cfg(not(any(target_os = "macos", target_os = "linux")))]
        let _ = lang;

        // Tier 3: Clean, warm pure-Rust multi-harmonic syllable-cadenced 24 kHz PCM16 WAV fallback.
        Ok(synthesize_pure_rust_voiced_wav(
            trimmed,
            voice,
            clamped_speed,
        ))
    }

    fn synthesize_via_sidecar(
        &self,
        base_url: &str,
        default_model_id: &str,
        text: &str,
        voice: &str,
        speed: f64,
    ) -> Result<Vec<u8>, LocalSpeechError> {
        let model_id = self
            .first_sidecar_tts_model(base_url)
            .unwrap_or_else(|| default_model_id.to_string());

        let mut payload = json!({
            "model": model_id,
            "input": text,
            "response_format": "wav",
            "speed": speed,
        });
        if !voice.trim().is_empty() && voice.trim() != "default" {
            payload["voice"] = json!(voice.trim());
        }

        let resp = self
            .http_client
            .post(format!("{base_url}/v1/audio/speech"))
            .json(&payload)
            .send()
            .map_err(|e| LocalSpeechError::SidecarFailed(e.to_string()))?;

        if !resp.status().is_success() {
            return Err(LocalSpeechError::SidecarFailed(format!(
                "Local audiocpp_server returned HTTP {}",
                resp.status()
            )));
        }

        let raw_bytes = resp
            .bytes()
            .map_err(|e| LocalSpeechError::SidecarFailed(e.to_string()))?;
        Ok(normalize_wav_bytes(
            &raw_bytes,
            Some(CANONICAL_SAMPLE_RATE),
            None,
        )?)
    }

    fn first_sidecar_tts_model(&self, base_url: &str) -> Option<String> {
        let resp = self
            .http_client
            .get(format!("{base_url}/v1/models"))
            .send()
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let body: serde_json::Value = resp.json().ok()?;
        body.get("data")?.as_array()?.iter().find_map(|entry| {
            if entry.get("task")?.as_str()? == "tts" {
                entry.get("id")?.as_str().map(str::to_string)
            } else {
                None
            }
        })
    }
}

impl Drop for LocalHardwareEngine {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn preferred_local_compute_backend() -> &'static str {
    #[cfg(target_os = "macos")]
    {
        "metal"
    }
    #[cfg(target_os = "linux")]
    {
        if Path::new("/dev/nvidia0").exists() {
            "cuda"
        } else {
            "cpu"
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        "cpu"
    }
}

struct DiscoveredLocalAudioCpp {
    binary: PathBuf,
    models_root: PathBuf,
    phonon_dir: Option<PathBuf>,
}

fn discover_local_audiocpp_with_weights(
    config: &LocalHardwareConfig,
) -> Option<DiscoveredLocalAudioCpp> {
    let binary = discover_local_audiocpp_binary(config)?;
    let runtime_dir = binary.parent()?;

    let cache_base = env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")))
        .unwrap_or_else(|| PathBuf::from("/tmp"));

    let mut root_candidates = Vec::new();
    if let Some(ref custom_root) = config.models_root {
        root_candidates.push(custom_root.clone());
    }
    if let Some(env_root) = env::var_os("AUDIOCPP_MODELS_ROOT") {
        root_candidates.push(PathBuf::from(env_root));
    }
    root_candidates.push(cache_base.join("reader/audio.cpp/models"));
    root_candidates.push(runtime_dir.join("models"));
    if let Some(parent) = runtime_dir.parent() {
        root_candidates.push(parent.join("models"));
    }

    for root in root_candidates {
        if !root.is_dir() {
            continue;
        }
        let phonon_dir = root.join("phonon-31m-en");
        let gguf = phonon_dir.join("phonon-31m-en-q8_0.gguf");
        let voice_st = phonon_dir.join("default-voice.safetensors");
        if is_non_empty_file(&gguf) && is_non_empty_file(&voice_st) {
            return Some(DiscoveredLocalAudioCpp {
                binary,
                models_root: root,
                phonon_dir: Some(phonon_dir),
            });
        }
        if dir_contains_model_weights(&root) {
            return Some(DiscoveredLocalAudioCpp {
                binary,
                models_root: root,
                phonon_dir: None,
            });
        }
    }

    None
}

fn discover_local_audiocpp_binary(config: &LocalHardwareConfig) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(ref explicit) = config.audiocpp_binary {
        candidates.push(explicit.clone());
    }
    if let Some(home_env) = env::var_os("AUDIOCPP_HOME") {
        let p = PathBuf::from(home_env);
        candidates.push(p.join("audiocpp_server"));
        candidates.push(p);
    }
    if let Some(xdg) = env::var_os("XDG_CACHE_HOME") {
        candidates.push(PathBuf::from(xdg).join("reader/audio.cpp/v0.9.8/runtime/audiocpp_server"));
    }
    if let Some(home) = env::var_os("HOME") {
        candidates
            .push(PathBuf::from(home).join(".cache/reader/audio.cpp/v0.9.8/runtime/audiocpp_server"));
    }
    if let Ok(exe) = env::current_exe()
        && let Some(exe_dir) = exe.parent()
    {
        candidates.push(exe_dir.join("audiocpp_server"));
        if let Some(contents_dir) = exe_dir.parent() {
            candidates.push(contents_dir.join("Resources/audiocpp_server"));
            candidates.push(contents_dir.join("Resources/runtime/audiocpp_server"));
        }
    }

    candidates.into_iter().find(|p| is_executable_file(p))
}

fn is_non_empty_file(path: &Path) -> bool {
    fs::metadata(path)
        .map(|m| m.is_file() && m.len() > 0)
        .unwrap_or(false)
}

fn is_executable_file(path: &Path) -> bool {
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn dir_contains_model_weights(root: &Path) -> bool {
    let Ok(entries) = fs::read_dir(root) else {
        return false;
    };
    for entry in entries.flatten() {
        let p = entry.path();
        if p.is_file() {
            if has_weight_extension(&p) && is_non_empty_file(&p) {
                return true;
            }
        } else if p.is_dir()
            && let Ok(sub_entries) = fs::read_dir(&p)
        {
            for sub in sub_entries.flatten() {
                let sp = sub.path();
                if sp.is_file() && has_weight_extension(&sp) && is_non_empty_file(&sp) {
                    return true;
                }
            }
        }
    }
    false
}

fn has_weight_extension(path: &Path) -> bool {
    let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    if name == "default-voice.safetensors" {
        return false;
    }
    name.ends_with(".gguf") || name.ends_with(".safetensors")
}

// ---------------------------------------------------------------------------
// macOS Native Speech (`/usr/bin/say`)
// ---------------------------------------------------------------------------

#[cfg(target_os = "macos")]
#[derive(Debug, Clone)]
struct MacSayVoice {
    name: String,
    locale: String,
}

#[cfg(target_os = "macos")]
fn installed_macos_voices() -> &'static [MacSayVoice] {
    static VOICES: OnceLock<Vec<MacSayVoice>> = OnceLock::new();
    VOICES.get_or_init(|| {
        let Ok(output) = Command::new("/usr/bin/say")
            .arg("-v")
            .arg("?")
            .stdin(Stdio::null())
            .output()
        else {
            return Vec::new();
        };
        if !output.status.success() {
            return Vec::new();
        }
        let text = String::from_utf8_lossy(&output.stdout);
        let mut parsed = Vec::new();
        for line in text.lines() {
            // Format: `Samantha            en_US    # Hello! My name is Samantha.`
            let before_comment = line.split('#').next().unwrap_or("").trim_end();
            let mut rev_tokens = before_comment.rsplitn(2, char::is_whitespace);
            let Some(locale_tok) = rev_tokens.next().map(str::trim) else {
                continue;
            };
            let Some(name_tok) = rev_tokens.next().map(str::trim) else {
                continue;
            };
            if !name_tok.is_empty()
                && !name_tok.starts_with('-')
                && !locale_tok.is_empty()
                && locale_tok.contains(['_', '-'])
            {
                parsed.push(MacSayVoice {
                    name: name_tok.to_string(),
                    locale: locale_tok.to_ascii_lowercase(),
                });
            }
        }
        parsed
    })
}

#[cfg(target_os = "macos")]
fn resolve_macos_voice(voice: &str, lang: &str) -> Option<String> {
    let cleaned_voice = voice.trim();
    if cleaned_voice.starts_with('-') || cleaned_voice.chars().any(char::is_control) {
        return None;
    }

    let voices = installed_macos_voices();
    if !cleaned_voice.is_empty() && !cleaned_voice.eq_ignore_ascii_case("default") {
        // Exact match against an installed macOS voice name.
        if let Some(found) = voices
            .iter()
            .find(|v| v.name.eq_ignore_ascii_case(cleaned_voice))
        {
            return Some(found.name.clone());
        }
    }

    // Non-English language request: pick a matching locale voice if installed.
    let lang_prefix = lang
        .trim()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if !lang_prefix.is_empty()
        && lang_prefix != "en"
        && let Some(found) = voices.iter().find(|v| {
            v.locale.starts_with(&format!("{lang_prefix}_"))
                || v.locale.starts_with(&format!("{lang_prefix}-"))
        })
    {
        return Some(found.name.clone());
    }

    None
}

#[cfg(target_os = "macos")]
fn synthesize_macos_say(
    text: &str,
    voice: &str,
    lang: &str,
    speed: f64,
) -> Result<Vec<u8>, LocalSpeechError> {
    let temp_dir = tempfile::Builder::new()
        .prefix("phonon-macos-say-")
        .tempdir()?;
    let txt_path = temp_dir.path().join("utterance.txt");
    let wav_path = temp_dir.path().join("utterance.wav");

    fs::write(&txt_path, text.as_bytes())?;

    // Map 1.0x -> 185 WPM (natural audiobook cadence).
    let wpm = (185.0 * speed.clamp(MIN_SPEED, MAX_SPEED)).round() as u32;
    let resolved_voice = resolve_macos_voice(voice, lang);

    let run_say = |voice_opt: Option<&str>| -> std::io::Result<std::process::Output> {
        let mut cmd = Command::new("/usr/bin/say");
        if let Some(v) = voice_opt {
            cmd.arg("-v").arg(v);
        }
        cmd.arg("-r")
            .arg(wpm.to_string())
            .arg("-f")
            .arg(&txt_path)
            .arg("-o")
            .arg(&wav_path)
            .arg("--file-format=WAVE")
            .arg("--data-format=LEI16@24000")
            .stdin(Stdio::null())
            .output()
    };

    let mut output = run_say(resolved_voice.as_deref())?;
    if !output.status.success() && resolved_voice.is_some() {
        // Retry with the user's configured default macOS voice if specific voice failed.
        output = run_say(None)?;
    }

    if !output.status.success() {
        return Err(LocalSpeechError::NativeCommandFailed(format!(
            "/usr/bin/say failed ({}): {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        )));
    }

    let raw_wav = fs::read(&wav_path)?;
    // Strip macOS AudioToolbox `FLLR` padding chunk into canonical 44-byte 24 kHz mono PCM16 WAV.
    Ok(normalize_wav_bytes(
        &raw_wav,
        Some(CANONICAL_SAMPLE_RATE),
        None,
    )?)
}

// ---------------------------------------------------------------------------
// Linux Native Speech (`piper` / `espeak-ng`)
// ---------------------------------------------------------------------------

#[cfg(target_os = "linux")]
fn find_in_path(binary_name: &str) -> Option<PathBuf> {
    let path_var = env::var_os("PATH")?;
    for dir in env::split_paths(&path_var) {
        let candidate = dir.join(binary_name);
        if is_executable_file(&candidate) {
            return Some(candidate);
        }
    }
    None
}

#[cfg(target_os = "linux")]
fn discover_linux_piper() -> Option<(PathBuf, PathBuf)> {
    let piper_bin = find_in_path("piper")?;
    if let Some(env_model) = env::var_os("PHONON_PIPER_MODEL") {
        let p = PathBuf::from(env_model);
        if is_non_empty_file(&p) {
            return Some((piper_bin, p));
        }
    }
    let home = PathBuf::from(env::var_os("HOME")?);
    for dir in [
        home.join(".local/share/piper"),
        home.join(".cache/phonon/piper"),
    ] {
        if let Ok(entries) = fs::read_dir(&dir) {
            for entry in entries.flatten() {
                let p = entry.path();
                if p.extension().and_then(|e| e.to_str()) == Some("onnx") && is_non_empty_file(&p)
                {
                    return Some((piper_bin, p));
                }
            }
        }
    }
    None
}

#[cfg(target_os = "linux")]
fn synthesize_linux_piper(
    piper_bin: &Path,
    model_path: &Path,
    text: &str,
    speed: f64,
) -> Result<Vec<u8>, LocalSpeechError> {
    let temp_dir = tempfile::Builder::new()
        .prefix("phonon-piper-")
        .tempdir()?;
    let wav_path = temp_dir.path().join("out.wav");
    let length_scale = format!("{:.3}", 1.0 / speed.clamp(MIN_SPEED, MAX_SPEED));

    let mut child = Command::new(piper_bin)
        .arg("--model")
        .arg(model_path)
        .arg("--output_file")
        .arg(&wav_path)
        .arg("--length_scale")
        .arg(length_scale)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()?;

    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(text.as_bytes())?;
    }
    let out = child.wait_with_output()?;
    if !out.status.success() {
        return Err(LocalSpeechError::NativeCommandFailed(format!(
            "piper exited with {}: {}",
            out.status,
            String::from_utf8_lossy(&out.stderr).trim()
        )));
    }
    let raw_wav = fs::read(&wav_path)?;
    Ok(normalize_wav_bytes(
        &raw_wav,
        Some(CANONICAL_SAMPLE_RATE),
        None,
    )?)
}

#[cfg(target_os = "linux")]
fn discover_linux_espeak() -> Option<PathBuf> {
    find_in_path("espeak-ng").or_else(|| find_in_path("espeak"))
}

#[cfg(target_os = "linux")]
fn synthesize_linux_espeak(
    espeak_bin: &Path,
    text: &str,
    lang: &str,
    speed: f64,
) -> Result<Vec<u8>, LocalSpeechError> {
    let temp_dir = tempfile::Builder::new()
        .prefix("phonon-espeak-")
        .tempdir()?;
    let wav_path = temp_dir.path().join("out.wav");
    let wpm = (175.0 * speed.clamp(MIN_SPEED, MAX_SPEED)).round() as u32;

    let safe_lang = lang.trim();
    let mut cmd = Command::new(espeak_bin);
    cmd.arg("--stdin")
        .arg("-w")
        .arg(&wav_path)
        .arg("-s")
        .arg(wpm.to_string());

    if !safe_lang.is_empty()
        && !safe_lang.starts_with('-')
        && safe_lang
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-')
    {
        cmd.arg("-v").arg(safe_lang);
    }

    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()?;

    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(text.as_bytes())?;
    }
    let out = child.wait_with_output()?;
    if !out.status.success() {
        return Err(LocalSpeechError::NativeCommandFailed(format!(
            "espeak-ng exited with {}: {}",
            out.status,
            String::from_utf8_lossy(&out.stderr).trim()
        )));
    }
    let raw_wav = fs::read(&wav_path)?;
    Ok(normalize_wav_bytes(
        &raw_wav,
        Some(CANONICAL_SAMPLE_RATE),
        None,
    )?)
}
