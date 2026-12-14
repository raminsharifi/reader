//! `phonon-cuda-ssh` — VS Code Server-style automatic Remote CUDA over SSH orchestrator,
//! `audio.cpp` v0.9.8 HTTP speech client, and Mac/Linux local hardware fallback router for
//! the all-in-one Phonon Desktop Reader.

pub mod local_hardware;
pub mod model_scoring;
pub mod speech_client;
pub mod ssh_session;
pub mod target;
pub mod wav;

use anyhow::Context as _;

/// Convenience helper parsing a raw compute address string with [`anyhow::Result`] context.
pub fn parse_compute_target(raw: &str) -> anyhow::Result<ComputeTarget> {
    ComputeTarget::parse(raw)
        .with_context(|| format!("Failed to parse compute target address `{raw}`"))
}

pub use local_hardware::{
    LocalHardwareConfig, LocalHardwareEngine, LocalSpeechError, ManagedLocalAudioCpp,
};
pub use model_scoring::{
    HardwareScoringTarget, ModelCatalogAssessment, assess_catalog_model, compare_catalog_entries,
    estimate_model_size_mb, extract_package_size_bytes, resolve_model_release_date,
};
pub use speech_client::{
    CONFIGURE_TEST_PHRASE, ConfigureSpeechResult, ConfiguredSpeechModel, CudaProgressCallback,
    DEFAULT_AUDIO_CPP_PACKAGE, ModelProgressCallback, SpeechCatalogEntry, SpeechError,
    SpeechRouter, audio_cpp_package_catalog,
};
pub use ssh_session::{
    CudaBootstrapStage, CudaConnectionStage, CudaReadyPayload, CudaSshConfig, CudaSshError,
    CudaSshManager, CudaStatus, build_master_ssh_args, generate_remote_bootstrap_script,
};
pub use target::{
    ComputePreference, ComputeTarget, SHELL_METACHARACTERS, SshTarget, TargetParseError,
    normalize_backend, parse_direct_http_url, validate_hex_session_id,
};
pub use wav::{
    CANONICAL_SAMPLE_RATE, DecodedWav, MAX_SPEED, MIN_SPEED, WavError, adjust_speed_wsola,
    decode_wav_to_mono_f32, encode_pcm16_mono_wav, normalize_wav_bytes, resample_mono,
    silent_wav_50ms, synthesize_pure_rust_voiced_wav,
};
