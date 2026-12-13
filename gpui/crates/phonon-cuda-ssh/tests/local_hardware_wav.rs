use phonon_cuda_ssh::{
    CANONICAL_SAMPLE_RATE, ComputeTarget, CudaStatus, LocalHardwareConfig, LocalHardwareEngine,
    SpeechRouter, adjust_speed_wsola, decode_wav_to_mono_f32, encode_pcm16_mono_wav,
    synthesize_pure_rust_voiced_wav,
};

fn assert_canonical_24khz_pcm16_mono_wav(wav: &[u8]) {
    assert!(
        wav.len() > 44,
        "WAV output must have header + non-empty PCM frames (len={})",
        wav.len()
    );
    assert_eq!(&wav[0..4], b"RIFF", "Missing RIFF magic");
    assert_eq!(&wav[8..12], b"WAVE", "Missing WAVE magic");
    assert_eq!(&wav[12..16], b"fmt ", "Canonical WAV must start with fmt chunk");
    assert_eq!(
        u32::from_le_bytes([wav[16], wav[17], wav[18], wav[19]]),
        16,
        "PCM fmt chunk size must be 16"
    );
    assert_eq!(
        u16::from_le_bytes([wav[20], wav[21]]),
        1,
        "Audio format must be PCM (1)"
    );
    assert_eq!(
        u16::from_le_bytes([wav[22], wav[23]]),
        1,
        "Channel count must be mono (1)"
    );
    assert_eq!(
        u32::from_le_bytes([wav[24], wav[25], wav[26], wav[27]]),
        CANONICAL_SAMPLE_RATE,
        "Sample rate must be 24,000 Hz"
    );
    assert_eq!(
        u16::from_le_bytes([wav[34], wav[35]]),
        16,
        "Sample width must be 16-bit"
    );
    assert_eq!(&wav[36..40], b"data", "Canonical data chunk at byte 36");

    let data_size = u32::from_le_bytes([wav[40], wav[41], wav[42], wav[43]]) as usize;
    assert_eq!(
        data_size,
        wav.len() - 44,
        "data chunk size must match exact PCM payload length"
    );
    assert_eq!(data_size % 2, 0, "PCM16 byte length must be even");

    let decoded = decode_wav_to_mono_f32(wav).expect("decode canonical WAV");
    assert_eq!(decoded.sample_rate, CANONICAL_SAMPLE_RATE);
    assert_eq!(decoded.channels, 1);
    assert!(
        decoded.mono_samples.len() > 1000,
        "Expected substantial audio frames, got {}",
        decoded.mono_samples.len()
    );

    let peak = decoded
        .mono_samples
        .iter()
        .fold(0.0f32, |acc, &x| acc.max(x.abs()));
    assert!(
        peak > 0.01,
        "Expected audible non-silent waveform energy, peak={peak}"
    );
}

#[test]
fn synthesizes_on_local_mac_or_linux_hardware_via_speech_router() {
    let router = SpeechRouter::new();
    let status = router
        .connect_target(ComputeTarget::LocalHardware, None)
        .expect("select local hardware");
    assert!(matches!(status, CudaStatus::UsingLocalHardware { .. }));

    // Include tricky punctuation, quotes, shell metacharacters, and hyphens to verify safe temp-file input!
    let utterance = "Hello from local hardware! \"Quotes\", $variables, `backticks`, and --hyphens.";
    let wav = router
        .synthesize(utterance, "Easton", "en", 1.0)
        .expect("local hardware synthesis");

    assert_canonical_24khz_pcm16_mono_wav(&wav);

    // Faster playback speed should also produce valid canonical 24 kHz PCM16 mono WAV.
    let fast_wav = router
        .synthesize("Testing faster reading speed.", "Emma", "en", 1.45)
        .expect("fast local synthesis");
    assert_canonical_24khz_pcm16_mono_wav(&fast_wav);

    // Whitespace-only input returns valid 50 ms silent WAV without failing.
    let silent = router
        .synthesize("   ", "Easton", "en", 1.0)
        .expect("empty synthesis");
    assert_eq!(&silent[0..4], b"RIFF");
    assert_eq!(silent.len(), 44 + 2400);
}

#[test]
fn pure_rust_harmonic_fallback_and_wsola_produce_clean_24khz_wav() {
    let engine = LocalHardwareEngine::with_config(LocalHardwareConfig {
        force_pure_rust_fallback: true,
        ..Default::default()
    });
    let wav = engine
        .synthesize(
            "Smooth multi-harmonic voiced cadence without clicks.",
            "Kelly",
            "en",
            1.1,
        )
        .expect("pure-rust fallback synthesis");
    assert_canonical_24khz_pcm16_mono_wav(&wav);

    let direct_wav = synthesize_pure_rust_voiced_wav("Warm baritone cadence?", "Jack", 0.9);
    let decoded = decode_wav_to_mono_f32(&direct_wav).expect("decode direct");
    let stretched = adjust_speed_wsola(&decoded.mono_samples, 1.5, CANONICAL_SAMPLE_RATE);
    assert!(stretched.len() < decoded.mono_samples.len());
    let reencoded = encode_pcm16_mono_wav(&stretched, CANONICAL_SAMPLE_RATE);
    assert_canonical_24khz_pcm16_mono_wav(&reencoded);
}

#[cfg(unix)]
#[test]
fn managed_local_audiocpp_sidecar_uses_platform_backend_and_cleans_up_on_drop() {
    use std::fs;
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::thread;
    use std::time::{Duration, Instant};

    let tmp = tempfile::Builder::new()
        .prefix("phonon-local-sidecar-test-")
        .tempdir()
        .expect("tempdir");

    let bin_path = tmp.path().join("audiocpp_server");
    let models_root = tmp.path().join("models");
    let phonon_dir = models_root.join("phonon-31m-en");
    fs::create_dir_all(&phonon_dir).expect("create phonon_dir");
    fs::write(phonon_dir.join("phonon-31m-en-q8_0.gguf"), b"GGUF_WEIGHTS").expect("write gguf");
    fs::write(
        phonon_dir.join("default-voice.safetensors"),
        b"VOICE_WEIGHTS",
    )
    .expect("write voice");

    let pid_file = tmp.path().join("sidecar.pid");
    let backend_file = tmp.path().join("sidecar.backend");

    let script = format!(
        r#"#!/usr/bin/env python3
import json, math, os, signal, struct, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

def arg(flag, default=""):
    if flag in sys.argv:
        i = sys.argv.index(flag)
        if i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return default

port = int(arg("--port", "8765"))
backend = arg("--backend", "cpu")
with open({pid_file:?}, "w") as f:
    f.write(str(os.getpid()))
with open({backend_file:?}, "w") as f:
    f.write(backend)

def wav_bytes():
    sr = 24000
    samples = [int(6000 * math.sin(2.0 * math.pi * 180.0 * i / sr)) for i in range(4800)]
    pcm = struct.pack(f"<{{len(samples)}}h", *samples)
    hdr = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(pcm), b"WAVE", b"fmt ", 16, 1, 1, sr, sr * 2, 2, 16, b"data", len(pcm))
    return hdr + pcm

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/health":
            b = json.dumps({{"status": "ok", "backend": backend}}).encode()
        elif self.path == "/v1/models":
            b = json.dumps({{"data": [{{"id": "gradium/phonon-31m-en", "task": "tts", "mode": "offline"}}]}}).encode()
        else:
            self.send_response(404); self.end_headers(); return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        if n: self.rfile.read(n)
        w = wav_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(w)))
        self.end_headers()
        self.wfile.write(w)

signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
"#,
        pid_file = pid_file.display().to_string(),
        backend_file = backend_file.display().to_string(),
    );

    fs::write(&bin_path, script).expect("write mock sidecar");
    fs::set_permissions(&bin_path, fs::Permissions::from_mode(0o755)).expect("chmod sidecar");

    let sidecar_pid = {
        let engine = LocalHardwareEngine::with_config(LocalHardwareConfig {
            audiocpp_binary: Some(bin_path),
            models_root: Some(models_root),
            disable_local_audiocpp: false,
            force_pure_rust_fallback: false,
        });
        let wav = engine
            .synthesize("Hello from local Apple Silicon Metal sidecar.", "Easton", "en", 1.0)
            .expect("sidecar synthesis");
        assert_canonical_24khz_pcm16_mono_wav(&wav);

        let recorded_backend = fs::read_to_string(&backend_file).expect("read sidecar backend");
        #[cfg(target_os = "macos")]
        assert_eq!(recorded_backend.trim(), "metal");

        fs::read_to_string(&pid_file)
            .expect("read sidecar pid")
            .trim()
            .parse::<u32>()
            .expect("parse pid")
        // `engine` drops here!
    };

    let deadline = Instant::now() + Duration::from_secs(3);
    let mut dead = false;
    while Instant::now() < deadline {
        let alive = Command::new("kill")
            .arg("-0")
            .arg(sidecar_pid.to_string())
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false);
        if !alive {
            dead = true;
            break;
        }
        thread::sleep(Duration::from_millis(40));
    }
    assert!(dead, "Local audiocpp_server sidecar PID {sidecar_pid} must be terminated on Drop");
}
