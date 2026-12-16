//! Hardware-aware pre-download TTS model runnability scoring (`1..=100`), release-date catalog,
//! footprint estimation, and downloaded-first ordering.

use std::cmp::Ordering;
#[cfg(any(target_os = "macos", target_os = "linux"))]
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Target compute hardware profile against which candidate TTS models are scored before download.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HardwareScoringTarget {
    /// Accelerator backend (`"cuda"`, `"metal"`, `"mps"`, `"vulkan"`, `"cpu"`).
    pub device_kind: String,
    /// Usable accelerator VRAM or unified GPU/system memory budget in MiB.
    pub usable_memory_mb: u32,
}

impl Default for HardwareScoringTarget {
    fn default() -> Self {
        Self::detect_local()
    }
}

impl HardwareScoringTarget {
    /// Detect this machine's local hardware accelerator and usable unified/system memory budget.
    pub fn detect_local() -> Self {
        let total_ram_mb = detected_host_ram_mb();
        #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
        {
            // Apple Silicon unified memory typically permits ~72% working set on Metal GPU.
            let usable = ((u64::from(total_ram_mb) * 72) / 100)
                .clamp(4_096, 196_608) as u32;
            Self {
                device_kind: "metal".to_string(),
                usable_memory_mb: usable,
            }
        }
        #[cfg(not(all(target_os = "macos", target_arch = "aarch64")))]
        {
            #[cfg(target_os = "linux")]
            {
                if std::path::Path::new("/dev/nvidia0").exists() {
                    if let Some(vram) = probe_local_nvidia_vram_mb() {
                        return Self {
                            device_kind: "cuda".to_string(),
                            usable_memory_mb: vram,
                        };
                    }
                    return Self {
                        device_kind: "cuda".to_string(),
                        usable_memory_mb: 12_288,
                    };
                }
            }
            let usable = ((u64::from(total_ram_mb) * 60) / 100)
                .clamp(3_072, 131_072) as u32;
            Self {
                device_kind: "cpu".to_string(),
                usable_memory_mb: usable,
            }
        }
    }

    /// Build a scoring target from an `nvidia-smi` GPU summary string such as
    /// `"NVIDIA GeForce RTX 5070, 12227 MiB"` or `"NVIDIA RTX 4090, 24564 MiB"`.
    pub fn from_cuda_gpu_summary(gpu_summary: &str) -> Self {
        let vram = parse_mib_or_gb_from_summary(gpu_summary).unwrap_or(12_288);
        Self {
            device_kind: "cuda".to_string(),
            usable_memory_mb: vram.max(2_048),
        }
    }

    /// Build a scoring target from an `audio.cpp` `/health` JSON response.
    pub fn from_server_health(health: Option<&Value>, fallback_gpu_summary: Option<&str>) -> Self {
        if let Some(summary) = fallback_gpu_summary
            && let Some(mib) = parse_mib_or_gb_from_summary(summary)
        {
            let backend = health
                .and_then(|h| h.get("backend"))
                .and_then(Value::as_str)
                .unwrap_or("cuda")
                .trim()
                .to_ascii_lowercase();
            return Self {
                device_kind: if backend.is_empty() {
                    "cuda".to_string()
                } else {
                    backend
                },
                usable_memory_mb: mib.max(2_048),
            };
        }

        let backend = health
            .and_then(|h| h.get("backend"))
            .and_then(Value::as_str)
            .unwrap_or("cuda")
            .trim()
            .to_ascii_lowercase();

        let reported_mb = health.and_then(|h| {
            for key in ["vram_mb", "total_vram_mb", "memory_mb", "gpu_memory_mb"] {
                if let Some(v) = h.get(key).and_then(Value::as_u64)
                    && v >= 512
                {
                    return Some(v as u32);
                }
            }
            None
        });

        let default_mb = match backend.as_str() {
            "cuda" | "rocm" => 12_288,
            "metal" | "mps" => 16_384,
            "vulkan" => 8_192,
            _ => 8_192,
        };

        Self {
            device_kind: if backend.is_empty() {
                "cuda".to_string()
            } else {
                backend
            },
            usable_memory_mb: reported_mb.unwrap_or(default_mb),
        }
    }

    pub fn is_gpu_accelerated(&self) -> bool {
        matches!(
            self.device_kind.as_str(),
            "cuda" | "metal" | "mps" | "rocm" | "vulkan"
        )
    }
}

/// Computed pre-download hardware fit score, label, estimated footprint, and release date.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ModelCatalogAssessment {
    /// Hardware runnability score from `1` to `100` (higher = faster & safer memory headroom).
    pub run_score: u8,
    /// Concise human-readable tier (`"Instant"`, `"Fast"`, `"Smooth"`, `"Good"`, `"Heavy"`, `"Low VRAM"`, `"NPU Only"`).
    pub run_fit: String,
    /// Human-readable release date (`"Nov 2025"`, `"Mar 2026"`, `"Oct 2026"`).
    pub release_date: String,
    /// ISO `YYYY-MM` or `YYYY-MM-DD` release date string.
    pub release_iso: String,
    /// Estimated download / weight footprint in MiB.
    pub size_mb: u32,
}

/// Score a model against `hardware` and resolve its release date and download footprint.
pub fn assess_catalog_model(
    id: &str,
    name: &str,
    reported_bytes: Option<u64>,
    hardware: &HardwareScoringTarget,
) -> ModelCatalogAssessment {
    let lower_id = id.trim().to_ascii_lowercase();
    let lower_name = name.trim().to_ascii_lowercase();

    let (release_iso, release_date) = resolve_model_release_date(&lower_id, &lower_name);
    let size_mb = reported_bytes
        .filter(|&b| b >= 512 * 1024)
        .map(|b| ((b + 524_288) / 1_048_576).max(1) as u32)
        .unwrap_or_else(|| estimate_model_size_mb(&lower_id, &lower_name));

    // 1. Hardware accelerator mismatch checks (e.g. Rockchip RK3588 RKNN NPU binaries).
    if lower_id.contains("rk3588") || lower_name.contains("rk3588") || lower_name.contains("rknn") {
        let is_rk = hardware.device_kind.contains("rknn") || hardware.device_kind.contains("rk3588");
        if !is_rk {
            return ModelCatalogAssessment {
                run_score: 15,
                run_fit: "NPU Only".to_string(),
                release_date,
                release_iso,
                size_mb,
            };
        }
    }

    // Auxiliary vocoder / VAE components rather than standalone end-to-end TTS checkpoints.
    if lower_id == "vocos_mel_24khz" || lower_id == "auk_vae_f32" {
        return ModelCatalogAssessment {
            run_score: 58,
            run_fit: "Vocoder".to_string(),
            release_date,
            release_iso,
            size_mb,
        };
    }

    // 2. Memory headroom check (weights + KV/codec/activation working set).
    let runtime_mb = (size_mb as f32) * 1.28 + 180.0;
    let budget_mb = (hardware.usable_memory_mb.max(1_024)) as f32;
    let mem_ratio = runtime_mb / budget_mb;

    if mem_ratio > 1.05 {
        let score = (34.0 - ((mem_ratio - 1.05) * 22.0)).round().clamp(12.0, 34.0) as u8;
        return ModelCatalogAssessment {
            run_score: score,
            run_fit: "Low VRAM".to_string(),
            release_date,
            release_iso,
            size_mb,
        };
    }

    // 3. Base throughput score from footprint & accelerator class.
    let is_gpu = hardware.is_gpu_accelerated();
    let mut score: f32 = if is_gpu {
        if size_mb <= 95 {
            98.0
        } else if size_mb <= 220 {
            95.0
        } else if size_mb <= 550 {
            91.0
        } else if size_mb <= 950 {
            88.0
        } else if size_mb <= 1_650 {
            83.0
        } else if size_mb <= 2_600 {
            79.0
        } else if size_mb <= 4_600 {
            73.0
        } else if size_mb <= 7_200 {
            63.0
        } else {
            54.0
        }
    } else {
        // CPU-only inference degrades much more steeply as parameter count grows.
        if size_mb <= 95 {
            92.0
        } else if size_mb <= 220 {
            87.0
        } else if size_mb <= 550 {
            78.0
        } else if size_mb <= 950 {
            71.0
        } else if size_mb <= 1_650 {
            61.0
        } else if size_mb <= 2_600 {
            52.0
        } else {
            39.0
        }
    };

    // 4. Precision & engine affinity adjustments.
    let is_quantized = lower_id.contains("q8")
        || lower_id.contains("q4")
        || lower_id.contains("q3")
        || lower_id.contains("q2")
        || lower_id.contains("iq3")
        || lower_id.contains("ptq");
    let is_f32 = lower_id.ends_with("_f32") || lower_name.contains(" f32") || lower_name.contains("fp32");
    let is_safetensors = lower_id.contains("safetensors") || lower_id.contains('/');

    if lower_id.contains("phonon_31m") || lower_id == "gradium/phonon-31m-en" {
        score += 1.5;
    } else if lower_id.contains("turbo") || lower_id.contains("flash") || lower_id.contains("nano") {
        score += 1.5;
    }

    if hardware.device_kind == "cuda" {
        if is_quantized {
            score += 1.5;
        } else if is_f32 && size_mb > 300 {
            score -= 3.0;
        }
    } else if hardware.device_kind == "metal" || hardware.device_kind == "mps" {
        if is_safetensors && size_mb <= 350 {
            score += 1.5;
        } else if lower_id.contains("bf16") && size_mb > 2_500 {
            score -= 2.0;
        }
    } else if is_quantized {
        score += 2.5;
    } else if is_f32 && size_mb > 250 {
        score -= 5.0;
    }

    // 5. Tighten score when runtime footprint occupies > 55% of available VRAM/unified memory.
    if mem_ratio > 0.78 {
        score -= (mem_ratio - 0.78) * 65.0 + 8.0;
    } else if mem_ratio > 0.55 {
        score -= (mem_ratio - 0.55) * 32.0;
    }

    let final_score = score.round().clamp(18.0, 99.0) as u8;
    let run_fit = match final_score {
        93..=100 => "Instant",
        84..=92 => "Fast",
        75..=83 => "Smooth",
        62..=74 => "Good",
        42..=61 => "Heavy",
        _ => "Low VRAM",
    }
    .to_string();

    ModelCatalogAssessment {
        run_score: final_score,
        run_fit,
        release_date,
        release_iso,
        size_mb,
    }
}

/// Extract optional byte size from an `audio.cpp` `/v1/ui/models/package-sizes` JSON entry.
pub fn extract_package_size_bytes(obj: &serde_json::Map<String, Value>) -> Option<u64> {
    for key in [
        "total_bytes",
        "size_bytes",
        "download_bytes",
        "bytes",
        "package_bytes",
    ] {
        if let Some(b) = obj.get(key).and_then(Value::as_u64)
            && b > 0
        {
            return Some(b);
        }
    }
    if let Some(mb) = obj.get("size_mb").and_then(Value::as_f64)
        && mb.is_finite()
        && mb > 0.5
    {
        return Some((mb * 1_048_576.0) as u64);
    }
    None
}

/// Compare two catalog entries so **downloaded (`installed == true`) models always come first**,
/// followed by highest `run_score` descending, then case-insensitive display name ascending.
pub fn compare_catalog_entries(
    a_installed: bool,
    a_score: u8,
    a_name: &str,
    b_installed: bool,
    b_score: u8,
    b_name: &str,
) -> Ordering {
    b_installed
        .cmp(&a_installed)
        .then_with(|| b_score.cmp(&a_score))
        .then_with(|| a_name.to_ascii_lowercase().cmp(&b_name.to_ascii_lowercase()))
}

/// Estimate download / weight footprint in MiB from model ID and display title.
pub fn estimate_model_size_mb(lower_id: &str, lower_name: &str) -> u32 {
    if lower_id == "naklecha/caramel-2" {
        return 2280;
    }
    let combined = format!("{lower_id} {lower_name}");

    // Detect billions/millions parameter count from ID/title or known model family architecture.
    let params_millions: f32 = if combined.contains("294k") {
        0.3
    } else if combined.contains("1.40m")
        || combined.contains("1.46m")
        || combined.contains("1.47m")
        || combined.contains("1.50m")
        || combined.contains("1.56m")
        || combined.contains("1.57m")
        || combined.contains("1.83m")
        || combined.contains("2.27m")
        || lower_id.starts_with("sanotts_")
    {
        2.0
    } else if combined.contains("_2m_") || combined.contains(" 2m ") {
        2.5
    } else if combined.contains("_7m_") || combined.contains(" 7m ") {
        7.5
    } else if combined.contains("18m") {
        18.0
    } else if combined.contains("31m") || lower_id == "gradium/phonon-31m-en" {
        31.0
    } else if combined.contains("40m") {
        40.0
    } else if combined.contains("50m") {
        50.0
    } else if combined.contains("80m") || combined.contains("82m") || lower_id.contains("kokoro") {
        82.0
    } else if combined.contains("100m") {
        100.0
    } else if combined.contains("150m") {
        150.0
    } else if combined.contains("357m") || lower_id.contains("magpie") {
        357.0
    } else if combined.contains("7b") {
        7_000.0
    } else if combined.contains("4b") {
        4_000.0
    } else if combined.contains("2b") {
        2_000.0
    } else if combined.contains("1.7b") || combined.contains("1_7b") {
        1_700.0
    } else if combined.contains("1.5b") || combined.contains("1_5b") {
        1_500.0
    } else if combined.contains(" 1b ") || combined.contains("_1b_") {
        1_000.0
    } else if combined.contains("600m") || combined.contains("0.6b") || combined.contains("0_6b") || combined.contains("06b") {
        600.0
    } else if combined.contains("500m") || combined.contains("0.5b") || combined.contains("0_5b") {
        500.0
    } else if lower_id.starts_with("kitten_tts") {
        42.0
    } else if lower_id.starts_with("pocket_tts") {
        75.0
    } else if lower_id.starts_with("piper_") || lower_id.contains("mms-tts") {
        36.0
    } else if lower_id == "vocos_mel_24khz" || lower_id.contains("tiny_voca") || lower_id.contains("inflect_micro") || lower_id.contains("kale_tts") {
        28.0
    } else if lower_id.starts_with("fish_drama3_small") {
        900.0
    } else if lower_id.starts_with("fish_drama3") || lower_id.starts_with("minimax_h3") {
        2_800.0
    } else if lower_id.starts_with("fish_audio_s2")
        || lower_id.starts_with("voxcpm2")
        || lower_id.starts_with("moss_tts")
        || lower_id.starts_with("firered")
        || lower_id.starts_with("zonos2")
    {
        1_100.0
    } else if lower_id.starts_with("xtts_v2") {
        470.0
    } else {
        // Default mid-sized neural TTS backbone (~0.55B)
        550.0
    };

    let bytes_per_param: f32 = if combined.contains("iq3") || combined.contains("q2_") || combined.contains("q3_") {
        0.48
    } else if combined.contains("q4") || combined.contains("ptq") {
        0.65
    } else if combined.contains("q8") {
        1.12
    } else if combined.contains("f16") || combined.contains("bf16") {
        2.05
    } else if combined.contains("f32") || combined.contains("fp32") {
        3.95
    } else {
        // Safetensors / Orig mixed precision
        2.15
    };

    // Add codec / tokenizer overhead (~28 MB for compact models, ~95 MB for >= 500M models).
    let codec_overhead = if params_millions < 120.0 { 28.0 } else { 95.0 };
    ((params_millions * bytes_per_param) + codec_overhead)
        .round()
        .clamp(12.0, 28_000.0) as u32
}

/// Resolve `(iso_date, human_release_date)` for any `audio.cpp` package ID or Hugging Face repo.
pub fn resolve_model_release_date(lower_id: &str, lower_name: &str) -> (String, String) {
    if lower_id == "naklecha/caramel-2" {
        return format_year_month(2026, 12);
    }
    // 1. Check explicit embedded YYYYMMDD or YYYY-MM-DD in checkpoint ID/name (e.g. `kitten_tts2_20261021`).
    if let Some((y, m)) = extract_embedded_year_month(lower_id).or_else(|| extract_embedded_year_month(lower_name)) {
        return format_year_month(y, m);
    }

    // 2. Family-level release date catalog covering all 243 audio.cpp packages & curated HF models.
    let (year, month): (u16, u8) = if lower_id.contains("vietneu_tts_v3") || lower_id.contains("vieneu_v3") {
        (2026, 7)
    } else if lower_id.starts_with("lfm3_audio") {
        (2026, 5)
    } else if lower_id.starts_with("fish_drama3")
        || lower_id.starts_with("irodori_tts_v4")
        || lower_id.starts_with("kitten_tts2")
        || lower_id.starts_with("kitten_tts_2")
        || lower_id.starts_with("minimax_h3")
    {
        (2026, 4)
    } else if lower_id.starts_with("voxtral_4b_tts_2603")
        || lower_id.starts_with("voxtral_")
        || lower_id.starts_with("voxcpm2")
        || lower_id.starts_with("ming3_")
        || lower_id.starts_with("ming_3_0")
        || lower_id.starts_with("dots_tts")
    {
        (2026, 3)
    } else if lower_id.starts_with("audio8_tts")
        || lower_id.starts_with("confucius4_tts")
        || lower_id.starts_with("firered")
        || lower_id.starts_with("index_tts2_5")
        || lower_id.starts_with("kugelaudio")
        || lower_id.starts_with("miotts")
        || lower_id.starts_with("omnivoice")
        || lower_id.starts_with("pocket_tts_small")
        || lower_id.starts_with("supertonic_3")
        || lower_id.starts_with("voxmel_tts")
        || lower_id.starts_with("zonos3")
    {
        (2026, 2)
    } else if lower_id.starts_with("auk_")
        || lower_id.starts_with("fish_audio_s2")
        || lower_id.starts_with("inflect_micro")
        || lower_id.starts_with("kale_tts")
        || lower_id.starts_with("libra_tts")
        || lower_id.starts_with("moss_tts")
        || lower_id.starts_with("plapre_3")
        || lower_id.starts_with("qwen3_tts")
        || lower_id.starts_with("soprano_1_1")
        || lower_id.starts_with("sopro_v2")
    {
        (2026, 1)
    } else if lower_id.starts_with("cosyvoice3")
        || lower_id.starts_with("gigaedge_tts")
        || lower_id.starts_with("irodori_tts_500m")
        || lower_id.starts_with("irodori_tts_600m")
        || lower_id.starts_with("m5_tts")
        || lower_id.starts_with("pocket_tts")
    {
        (2025, 12)
    } else if lower_id.contains("phonon_31m")
        || lower_id.contains("phonon_40m")
        || lower_id == "gradium/phonon-31m-en"
        || lower_id.starts_with("dramabox")
        || lower_id.starts_with("echo_tts")
        || lower_id.starts_with("habibi_")
        || lower_id.starts_with("lfm2_audio")
        || lower_id.starts_with("neutts_2e")
        || lower_id.starts_with("voicetut_tts")
    {
        (2025, 11)
    } else if lower_id.starts_with("maya1")
        || lower_id.starts_with("reverb_tts")
        || lower_id.starts_with("sanotts_")
        || lower_id.starts_with("vevo2")
    {
        (2025, 10)
    } else if lower_id.starts_with("chatterbox_turbo")
        || lower_id.starts_with("index_tts2")
        || lower_id.starts_with("tiny_voca")
        || lower_id.starts_with("vibevoice")
        || lower_id.starts_with("voxcpm1")
    {
        (2025, 9)
    } else if lower_id.starts_with("kitten_tts_mini")
        || lower_id.starts_with("zipvoice")
        || lower_id.starts_with("zonos2")
    {
        (2025, 8)
    } else if lower_id.starts_with("breeze_tts_2") || lower_id.starts_with("higgs_audio") {
        (2025, 7)
    } else if lower_id.starts_with("magpie_tts") {
        (2025, 6)
    } else if lower_id.starts_with("chatterbox") || lower_id.starts_with("glm_tts") {
        (2025, 5)
    } else if lower_id.starts_with("outetts") {
        (2025, 4)
    } else if lower_id.contains("orpheus") {
        (2025, 3)
    } else if lower_id.contains("kokoro") {
        (2025, 1)
    } else if lower_id.starts_with("xtts_v2") || lower_id.contains("xtts") {
        (2023, 11)
    } else if lower_id.starts_with("piper_") {
        (2023, 9)
    } else if lower_id == "vocos_mel_24khz" {
        (2023, 6)
    } else if lower_id.contains("mms-tts") {
        (2023, 5)
    } else {
        (2025, 12)
    };

    format_year_month(year, month)
}

fn format_year_month(year: u16, month: u8) -> (String, String) {
    let m = month.clamp(1, 12);
    let month_name = match m {
        1 => "Jan",
        2 => "Feb",
        3 => "Mar",
        4 => "Apr",
        5 => "May",
        6 => "Jun",
        7 => "Jul",
        8 => "Aug",
        9 => "Sep",
        10 => "Oct",
        11 => "Nov",
        _ => "Dec",
    };
    (format!("{year:04}-{m:02}"), format!("{month_name} {year}"))
}

fn extract_embedded_year_month(text: &str) -> Option<(u16, u8)> {
    let bytes = text.as_bytes();
    // Look for `202[3-9]MM` or `202[3-9]-MM`
    for i in 0..bytes.len() {
        if i + 6 <= bytes.len()
            && bytes[i] == b'2'
            && bytes[i + 1] == b'0'
            && bytes[i + 2] == b'2'
            && bytes[i + 3].is_ascii_digit()
        {
            let year = 2020 + u16::from(bytes[i + 3] - b'0');
            let rest = &bytes[i + 4..];
            let month_slice = if rest.starts_with(b"-") && rest.len() >= 3 {
                &rest[1..3]
            } else if rest.len() >= 2 {
                &rest[0..2]
            } else {
                continue;
            };
            if month_slice[0].is_ascii_digit() && month_slice[1].is_ascii_digit() {
                let month = (month_slice[0] - b'0') * 10 + (month_slice[1] - b'0');
                if (1..=12).contains(&month) {
                    return Some((year, month));
                }
            }
        }
    }
    None
}

fn parse_mib_or_gb_from_summary(summary: &str) -> Option<u32> {
    let tokens: Vec<&str> = summary
        .split(|c: char| c.is_whitespace() || c == ',' || c == '(' || c == ')')
        .filter(|s| !s.is_empty())
        .collect();
    for pair in tokens.windows(2) {
        let unit = pair[1].to_ascii_lowercase();
        if (unit == "mib" || unit == "mb")
            && let Ok(val) = pair[0].parse::<f64>()
            && val >= 512.0
        {
            return Some(val.round() as u32);
        }
        if (unit == "gib" || unit == "gb")
            && let Ok(val) = pair[0].parse::<f64>()
            && val >= 1.0
        {
            return Some((val * 1024.0).round() as u32);
        }
    }
    None
}

fn detected_host_ram_mb() -> u32 {
    static HOST_RAM_MB: OnceLock<u32> = OnceLock::new();
    *HOST_RAM_MB.get_or_init(|| {
        #[cfg(target_os = "macos")]
        {
            if let Ok(out) = Command::new("/usr/sbin/sysctl")
                .args(["-n", "hw.memsize"])
                .stdin(Stdio::null())
                .output()
                && out.status.success()
                && let Ok(bytes) = String::from_utf8_lossy(&out.stdout).trim().parse::<u64>()
                && bytes >= 1_073_741_824
            {
                return (bytes / 1_048_576) as u32;
            }
            16_384
        }
        #[cfg(target_os = "linux")]
        {
            if let Ok(meminfo) = std::fs::read_to_string("/proc/meminfo") {
                for line in meminfo.lines() {
                    if let Some(rest) = line.strip_prefix("MemTotal:") {
                        let kb_str = rest
                            .trim()
                            .split_whitespace()
                            .next()
                            .unwrap_or("0");
                        if let Ok(kb) = kb_str.parse::<u64>()
                            && kb >= 1_048_576
                        {
                            return (kb / 1024) as u32;
                        }
                    }
                }
            }
            16_384
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux")))]
        {
            16_384
        }
    })
}

#[cfg(target_os = "linux")]
fn probe_local_nvidia_vram_mb() -> Option<u32> {
    let out = Command::new("nvidia-smi")
        .args(["--query-gpu=memory.total", "--format=csv,noheader,nounits"])
        .stdin(Stdio::null())
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .next()?
        .trim()
        .parse::<u32>()
        .ok()
        .filter(|&v| v >= 1024)
}
