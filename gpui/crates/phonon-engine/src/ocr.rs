use std::collections::{BTreeMap, HashMap};
#[cfg(all(unix, any(target_os = "macos", test)))]
use std::io::Write;
#[cfg(all(unix, any(target_os = "macos", test)))]
use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
#[cfg(all(unix, any(target_os = "macos", test)))]
use std::sync::{Mutex, OnceLock};

use crate::chunker::{DEFAULT_MAX_CHARS, build_paragraphs_and_chunks};
use crate::error::{EngineError, EngineResult};
use crate::models::{BlockKind, DocumentSection, ParagraphBlock, SpeechChunk};
use crate::pdf::{
    margin_candidates, normalize_pdf_page_text, remove_running_margins, render_pdf_page_png,
};

#[cfg(target_os = "macos")]
const MACOS_VISION_SWIFT_SOURCE: &str = r#"
import Foundation
import Vision
import ImageIO

guard CommandLine.arguments.count > 1 else {
    fputs("Missing image path\n", stderr)
    exit(2)
}

let imagePath = CommandLine.arguments[1]
let imageURL = URL(fileURLWithPath: imagePath)

guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fputs("Failed to decode image\n", stderr)
    exit(3)
}

func recognize(cpuOnly: Bool) throws -> [String] {
    var lines: [String] = []
    var requestError: Error?

    let request = VNRecognizeTextRequest { req, err in
        if let err = err {
            requestError = err
            return
        }
        guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
        for obs in observations {
            if let candidate = obs.topCandidates(1).first {
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }
    }

    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if cpuOnly {
        request.usesCPUOnly = true
    }

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])
    if let err = requestError {
        throw err
    }
    return lines
}

do {
    let lines: [String]
    do {
        lines = try recognize(cpuOnly: false)
    } catch {
        lines = try recognize(cpuOnly: true)
    }
    let data = try JSONSerialization.data(withJSONObject: lines, options: [])
    if let jsonString = String(data: data, encoding: .utf8) {
        print(jsonString)
    }
} catch {
    fputs("Vision exception: \(error.localizedDescription)\n", stderr)
    exit(5)
}
"#;

#[cfg(all(unix, any(target_os = "macos", test)))]
const VISION_HELPER_BINARY_NAME: &str = "phonon-vision-ocr-v2";

#[cfg(all(unix, any(target_os = "macos", test)))]
fn current_effective_uid() -> u32 {
    unsafe extern "C" {
        safe fn geteuid() -> u32;
    }
    geteuid()
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn is_shared_world_tmp_root(path: &Path) -> bool {
    matches!(
        path.to_str(),
        Some("/tmp" | "/tmp/" | "/private/tmp" | "/private/tmp/" | "/var/tmp" | "/var/tmp/" | "/private/var/tmp" | "/private/var/tmp/")
    )
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn verify_existing_owner_ancestor_dir(dir: &Path, euid: u32) -> EngineResult<()> {
    let meta = std::fs::symlink_metadata(dir).map_err(|e| {
        EngineError::Ocr(format!(
            "Unable to inspect Vision OCR cache ancestor {}: {e}",
            dir.display()
        ))
    })?;
    if meta.file_type().is_symlink() {
        return Err(EngineError::Ocr(format!(
            "Refusing symlink in Vision OCR cache ancestor path: {}",
            dir.display()
        )));
    }
    if !meta.file_type().is_dir() {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache ancestor is not a directory: {}",
            dir.display()
        )));
    }
    if meta.uid() != euid {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache ancestor {} is owned by uid {}, expected current euid {}",
            dir.display(),
            meta.uid(),
            euid
        )));
    }
    if (meta.permissions().mode() & 0o002) != 0 {
        return Err(EngineError::Ocr(format!(
            "Refusing world-writable Vision OCR cache ancestor: {}",
            dir.display()
        )));
    }
    Ok(())
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn ensure_owner_ancestor_dir(dir: &Path, euid: u32) -> EngineResult<()> {
    match std::fs::symlink_metadata(dir) {
        Ok(_) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            if let Err(create_err) = std::fs::DirBuilder::new().mode(0o700).create(dir)
                && create_err.kind() != std::io::ErrorKind::AlreadyExists
            {
                return Err(EngineError::Ocr(format!(
                    "Failed to create Vision OCR cache ancestor {}: {create_err}",
                    dir.display()
                )));
            }
        }
        Err(err) => {
            return Err(EngineError::Ocr(format!(
                "Failed to stat Vision OCR cache ancestor {}: {err}",
                dir.display()
            )));
        }
    }
    verify_existing_owner_ancestor_dir(dir, euid)
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn ensure_strict_private_0700_dir(dir: &Path, euid: u32) -> EngineResult<()> {
    match std::fs::symlink_metadata(dir) {
        Ok(_) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            if let Err(create_err) = std::fs::DirBuilder::new().mode(0o700).create(dir)
                && create_err.kind() != std::io::ErrorKind::AlreadyExists
            {
                return Err(EngineError::Ocr(format!(
                    "Failed to create private 0700 Vision OCR cache directory {}: {create_err}",
                    dir.display()
                )));
            }
        }
        Err(err) => {
            return Err(EngineError::Ocr(format!(
                "Failed to inspect Vision OCR cache directory {}: {err}",
                dir.display()
            )));
        }
    }

    let meta = std::fs::symlink_metadata(dir).map_err(|e| {
        EngineError::Ocr(format!(
            "Failed to inspect Vision OCR cache directory {}: {e}",
            dir.display()
        ))
    })?;
    if meta.file_type().is_symlink() {
        return Err(EngineError::Ocr(format!(
            "Refusing symlink Vision OCR cache directory: {}",
            dir.display()
        )));
    }
    if !meta.file_type().is_dir() {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache path is not a regular directory: {}",
            dir.display()
        )));
    }
    if meta.uid() != euid {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache directory {} is owned by uid {}, expected euid {}",
            dir.display(),
            meta.uid(),
            euid
        )));
    }

    if (meta.permissions().mode() & 0o777) != 0o700 {
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)).map_err(|e| {
            EngineError::Ocr(format!(
                "Failed to enforce 0700 permissions on {}: {e}",
                dir.display()
            ))
        })?;
    }

    let verified = std::fs::symlink_metadata(dir).map_err(|e| {
        EngineError::Ocr(format!(
            "Failed to re-verify Vision OCR cache directory {}: {e}",
            dir.display()
        ))
    })?;
    if verified.file_type().is_symlink() || !verified.file_type().is_dir() {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache directory failed post-chmod type check: {}",
            dir.display()
        )));
    }
    if verified.uid() != euid {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache directory {} failed post-chmod uid check",
            dir.display()
        )));
    }
    let verified_mode = verified.permissions().mode();
    if (verified_mode & 0o077) != 0 || (verified_mode & 0o700) != 0o700 {
        return Err(EngineError::Ocr(format!(
            "Vision OCR cache directory {} has insecure mode {:o} (expected 0700)",
            dir.display(),
            verified_mode & 0o777
        )));
    }

    Ok(())
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn verify_private_regular_executable(path: &Path, euid: u32) -> EngineResult<()> {
    let meta = std::fs::symlink_metadata(path).map_err(|e| {
        EngineError::Ocr(format!(
            "Failed to inspect Vision OCR helper binary {}: {e}",
            path.display()
        ))
    })?;
    if meta.file_type().is_symlink() {
        return Err(EngineError::Ocr(format!(
            "Refusing symlink Vision OCR helper binary: {}",
            path.display()
        )));
    }
    if !meta.file_type().is_file() {
        return Err(EngineError::Ocr(format!(
            "Vision OCR helper path is not a regular file: {}",
            path.display()
        )));
    }
    if meta.uid() != euid {
        return Err(EngineError::Ocr(format!(
            "Vision OCR helper {} is owned by uid {}, expected euid {}",
            path.display(),
            meta.uid(),
            euid
        )));
    }
    let mode = meta.permissions().mode();
    if (mode & 0o077) != 0 || (mode & 0o100) == 0 {
        return Err(EngineError::Ocr(format!(
            "Vision OCR helper {} has insecure or non-executable permissions {:o}",
            path.display(),
            mode & 0o777
        )));
    }
    Ok(())
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn resolve_fallback_private_vision_dir(euid: u32) -> EngineResult<PathBuf> {
    static FALLBACK_DIR: OnceLock<Mutex<Option<tempfile::TempDir>>> = OnceLock::new();
    let slot = FALLBACK_DIR.get_or_init(|| Mutex::new(None));
    let mut guard = slot
        .lock()
        .map_err(|_| EngineError::Ocr("Vision OCR fallback cache lock poisoned".to_string()))?;

    if let Some(ref existing) = *guard
        && ensure_strict_private_0700_dir(existing.path(), euid).is_ok()
    {
        return Ok(existing.path().to_path_buf());
    }

    let created = tempfile::Builder::new()
        .prefix("phonon-vision-")
        .permissions(std::fs::Permissions::from_mode(0o700))
        .tempdir()
        .map_err(|e| {
            EngineError::Ocr(format!(
                "Failed to create private 0700 fallback Vision OCR directory: {e}"
            ))
        })?;
    ensure_strict_private_0700_dir(created.path(), euid)?;
    let path = created.path().to_path_buf();
    *guard = Some(created);
    Ok(path)
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn resolve_vision_ocr_cache_dir_with_env(
    home: Option<&Path>,
    xdg_cache_home: Option<&Path>,
) -> EngineResult<PathBuf> {
    let euid = current_effective_uid();

    if let Some(home_dir) = home.filter(|p| !p.as_os_str().is_empty()) {
        if !home_dir.is_absolute() || is_shared_world_tmp_root(home_dir) {
            return Err(EngineError::Ocr(format!(
                "Refusing invalid or shared /tmp HOME for Vision OCR cache: {}",
                home_dir.display()
            )));
        }
        verify_existing_owner_ancestor_dir(home_dir, euid)?;
        let library_dir = home_dir.join("Library");
        ensure_owner_ancestor_dir(&library_dir, euid)?;
        let caches_dir = library_dir.join("Caches");
        ensure_owner_ancestor_dir(&caches_dir, euid)?;
        let app_cache_dir = caches_dir.join("com.phonon.reader");
        ensure_strict_private_0700_dir(&app_cache_dir, euid)?;
        let vision_dir = app_cache_dir.join("vision-ocr");
        ensure_strict_private_0700_dir(&vision_dir, euid)?;
        return Ok(vision_dir);
    }

    if let Some(xdg_dir) = xdg_cache_home.filter(|p| !p.as_os_str().is_empty()) {
        if !xdg_dir.is_absolute() || is_shared_world_tmp_root(xdg_dir) {
            return Err(EngineError::Ocr(format!(
                "Refusing invalid or shared /tmp XDG_CACHE_HOME for Vision OCR cache: {}",
                xdg_dir.display()
            )));
        }
        ensure_owner_ancestor_dir(xdg_dir, euid)?;
        let app_cache_dir = xdg_dir.join("com.phonon.reader");
        ensure_strict_private_0700_dir(&app_cache_dir, euid)?;
        let vision_dir = app_cache_dir.join("vision-ocr");
        ensure_strict_private_0700_dir(&vision_dir, euid)?;
        return Ok(vision_dir);
    }

    resolve_fallback_private_vision_dir(euid)
}

#[cfg(all(unix, any(target_os = "macos", test)))]
fn resolve_vision_ocr_cache_dir() -> EngineResult<PathBuf> {
    let home = std::env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    let xdg = std::env::var_os("XDG_CACHE_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    resolve_vision_ocr_cache_dir_with_env(home.as_deref(), xdg.as_deref())
}

#[cfg(target_os = "macos")]
fn existing_verified_vision_helper() -> Option<PathBuf> {
    let cache_dir = resolve_vision_ocr_cache_dir().ok()?;
    let helper = cache_dir.join(VISION_HELPER_BINARY_NAME);
    verify_private_regular_executable(&helper, current_effective_uid())
        .ok()
        .map(|()| helper)
}

fn binary_on_path(bin_name: &str) -> bool {
    let Some(path_var) = std::env::var_os("PATH") else {
        return false;
    };
    for dir in std::env::split_paths(&path_var) {
        let candidate = dir.join(bin_name);
        if candidate.is_file() {
            return true;
        }
    }
    false
}

/// Detect available offline OCR engines on this machine (`"vision"`, `"tesseract"`).
pub fn detect_ocr_engines() -> Vec<String> {
    let mut engines = Vec::new();

    #[cfg(target_os = "macos")]
    {
        if existing_verified_vision_helper().is_some()
            || Path::new("/usr/bin/swift").is_file()
            || Path::new("/usr/bin/swiftc").is_file()
            || binary_on_path("swiftc")
            || binary_on_path("swift")
        {
            engines.push("vision".to_string());
        }
    }

    if binary_on_path("tesseract") {
        engines.push("tesseract".to_string());
    }

    engines
}

fn guess_image_extension(bytes: &[u8]) -> &'static str {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        ".png"
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        ".jpg"
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        ".gif"
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        ".webp"
    } else if bytes.starts_with(b"BM") {
        ".bmp"
    } else if bytes.starts_with(b"II*\x00") || bytes.starts_with(b"MM\x00*") {
        ".tiff"
    } else {
        ".png"
    }
}

#[cfg(target_os = "macos")]
fn get_or_compile_vision_helper() -> Option<PathBuf> {
    static COMPILE_LOCK: Mutex<()> = Mutex::new(());

    let euid = current_effective_uid();
    let cache_dir = resolve_vision_ocr_cache_dir().ok()?;
    let helper = cache_dir.join(VISION_HELPER_BINARY_NAME);
    if verify_private_regular_executable(&helper, euid).is_ok() {
        return Some(helper);
    }

    let _guard = COMPILE_LOCK.lock().ok()?;
    ensure_strict_private_0700_dir(&cache_dir, euid).ok()?;
    if verify_private_regular_executable(&helper, euid).is_ok() {
        return Some(helper);
    }
    if std::fs::symlink_metadata(&helper).is_ok() && std::fs::remove_file(&helper).is_err() {
        return None;
    }

    let module_cache = cache_dir.join("module-cache");
    ensure_strict_private_0700_dir(&module_cache, euid).ok()?;

    let mut src_file = tempfile::Builder::new()
        .prefix(".vision-ocr-src-")
        .suffix(".swift")
        .permissions(std::fs::Permissions::from_mode(0o600))
        .tempfile_in(&cache_dir)
        .ok()?;
    src_file
        .write_all(MACOS_VISION_SWIFT_SOURCE.as_bytes())
        .and_then(|()| src_file.flush())
        .ok()?;

    let tmp_bin = tempfile::Builder::new()
        .prefix(".phonon-vision-ocr-v2-")
        .suffix(".tmp")
        .permissions(std::fs::Permissions::from_mode(0o700))
        .tempfile_in(&cache_dir)
        .ok()?
        .into_temp_path();

    let compiled_ok = if Path::new("/usr/bin/xcrun").is_file() {
        Command::new("/usr/bin/xcrun")
            .args(["swiftc", "-O", "-module-cache-path"])
            .arg(&module_cache)
            .arg(src_file.path())
            .arg("-o")
            .arg(&tmp_bin)
            .output()
            .is_ok_and(|o| o.status.success())
    } else {
        Command::new("swiftc")
            .args(["-O", "-module-cache-path"])
            .arg(&module_cache)
            .arg(src_file.path())
            .arg("-o")
            .arg(&tmp_bin)
            .output()
            .is_ok_and(|o| o.status.success())
    };

    drop(src_file);

    if !compiled_ok {
        return None;
    }

    let tmp_meta = std::fs::symlink_metadata(&tmp_bin).ok()?;
    if tmp_meta.file_type().is_symlink() || !tmp_meta.file_type().is_file() || tmp_meta.uid() != euid
    {
        return None;
    }
    std::fs::set_permissions(&tmp_bin, std::fs::Permissions::from_mode(0o700)).ok()?;
    verify_private_regular_executable(&tmp_bin, euid).ok()?;
    tmp_bin.persist(&helper).ok()?;
    verify_private_regular_executable(&helper, euid).ok()?;
    Some(helper)
}

#[cfg(target_os = "macos")]
fn run_macos_vision_ocr(image_path: &Path) -> EngineResult<Vec<String>> {
    use std::process::Stdio;

    let output = if let Some(helper) = get_or_compile_vision_helper() {
        Command::new(helper).arg(image_path).output()?
    } else {
        let swift_bin = if Path::new("/usr/bin/swift").is_file() {
            "/usr/bin/swift"
        } else {
            "swift"
        };
        let euid = current_effective_uid();
        let cache_dir = resolve_vision_ocr_cache_dir()?;
        let module_cache = cache_dir.join("module-cache");
        ensure_strict_private_0700_dir(&module_cache, euid)?;
        let mut child = Command::new(swift_bin)
            .arg("-module-cache-path")
            .arg(&module_cache)
            .arg("-")
            .arg(image_path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(MACOS_VISION_SWIFT_SOURCE.as_bytes());
        }
        child.wait_with_output()?
    };

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let stdout = String::from_utf8_lossy(&output.stdout);
        let detail = if !stderr.trim().is_empty() {
            stderr.trim()
        } else {
            stdout.trim()
        };
        return Err(EngineError::Ocr(format!(
            "macOS Vision OCR failed ({}): {detail}",
            output.status
        )));
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    let trimmed = stdout.trim();
    if trimmed.is_empty() {
        return Ok(Vec::new());
    }
    let parsed: Vec<String> = serde_json::from_str(trimmed)
        .map_err(|e| EngineError::Ocr(format!("Invalid Vision OCR JSON output: {e}")))?;
    Ok(parsed
        .into_iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect())
}

fn run_tesseract_ocr(image_path: &Path) -> EngineResult<Vec<String>> {
    let primary = Command::new("tesseract")
        .arg(image_path)
        .arg("stdout")
        .args(["-l", "eng", "--psm", "3"])
        .output();

    let output = match primary {
        Ok(out) if out.status.success() => out,
        _ => Command::new("tesseract")
            .arg(image_path)
            .arg("stdout")
            .args(["--psm", "3"])
            .output()
            .map_err(|e| EngineError::Ocr(format!("Failed to launch tesseract: {e}")))?,
    };

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        return Err(EngineError::Ocr(format!(
            "Tesseract OCR failed ({}): {}",
            output.status,
            stderr.trim()
        )));
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    Ok(stdout
        .lines()
        .map(|l| l.trim().to_string())
        .filter(|l| !l.is_empty())
        .collect())
}

/// Run offline OCR across available local backends (`vision` -> `tesseract`) on raw image bytes.
pub fn ocr_image_bytes(image_bytes: &[u8]) -> EngineResult<String> {
    if image_bytes.is_empty() {
        return Err(EngineError::Ocr("Image payload is empty.".to_string()));
    }

    let engines = detect_ocr_engines();
    if engines.is_empty() {
        return Err(EngineError::Ocr(
            "Local OCR is unavailable: neither macOS Vision nor tesseract was found on PATH."
                .to_string(),
        ));
    }

    let tmpdir = tempfile::tempdir()?;
    let ext = guess_image_extension(image_bytes);
    let img_path: PathBuf = tmpdir.path().join(format!("ocr_input{ext}"));
    std::fs::write(&img_path, image_bytes)?;

    let mut errors = Vec::new();
    for engine in engines {
        let res = match engine.as_str() {
            #[cfg(target_os = "macos")]
            "vision" | "macos_vision" => run_macos_vision_ocr(&img_path),
            "tesseract" => run_tesseract_ocr(&img_path),
            _ => continue,
        };
        match res {
            Ok(lines) => return Ok(lines.join("\n").trim().to_string()),
            Err(err) => errors.push(format!("{engine}: {err}")),
        }
    }

    Err(EngineError::Ocr(format!(
        "Local OCR failed across available engines: {}",
        errors.join("; ")
    )))
}

/// OCR a single PDF page section in-place, rebuilding `BlockKind::Ocr` paragraphs and `is_ocr` speech chunks.
pub fn ocr_pdf_page_section(pdf_path: &Path, section: &mut DocumentSection) -> EngineResult<()> {
    let mut cache = HashMap::new();
    ocr_pdf_page_section_with_cache(
        pdf_path,
        section,
        1,
        2.0,
        DEFAULT_MAX_CHARS,
        &mut cache,
    )
}

fn recognize_pdf_page_cached(
    pdf_path: &Path,
    idx: usize,
    scale: f32,
    recognized_pages: &mut HashMap<usize, String>,
) -> EngineResult<String> {
    if let Some(existing) = recognized_pages.get(&idx) {
        return Ok(existing.clone());
    }
    let png_bytes = render_pdf_page_png(pdf_path, idx, scale)?;
    let text = ocr_image_bytes(&png_bytes)?;
    recognized_pages.insert(idx, text.clone());
    Ok(text)
}

/// OCR a PDF page section while comparing neighboring pages to strip repeated running headers/footers.
pub fn ocr_pdf_page_section_with_cache(
    pdf_path: &Path,
    section: &mut DocumentSection,
    page_count: usize,
    scale: f32,
    max_chars: usize,
    recognized_pages: &mut HashMap<usize, String>,
) -> EngineResult<()> {
    let page_index = section
        .page_number
        .and_then(|p| p.checked_sub(1))
        .unwrap_or(section.index);

    let mut ocr_text = recognize_pdf_page_cached(pdf_path, page_index, scale, recognized_pages)?;

    let raw_lines: Vec<&str> = ocr_text.lines().collect();
    if page_count > 1 && !margin_candidates(&raw_lines, None).is_empty() {
        let mut pages: BTreeMap<usize, (String, Option<(String, String)>)> = BTreeMap::new();
        pages.insert(page_index, (ocr_text.clone(), None));

        for distance in [1usize, 2usize] {
            let mut neighbors = Vec::new();
            if page_index + distance < page_count {
                neighbors.push(page_index + distance);
            }
            if let Some(prev) = page_index.checked_sub(distance) {
                neighbors.push(prev);
            }
            if neighbors.is_empty() {
                continue;
            }
            for &n_idx in &neighbors {
                if let Some(cached) = recognized_pages.get(&n_idx) {
                    pages.insert(n_idx, (cached.clone(), None));
                }
            }
            if !neighbors.iter().any(|n_idx| pages.contains_key(n_idx))
                && let Ok(recognized_neighbor) =
                    recognize_pdf_page_cached(pdf_path, neighbors[0], scale, recognized_pages)
            {
                pages.insert(neighbors[0], (recognized_neighbor, None));
            }
        }

        if let Some(stripped) = remove_running_margins(&pages).remove(&page_index) {
            ocr_text = stripped;
        }
    }

    let normalized_blocks: Vec<(BlockKind, u8, String)> = normalize_pdf_page_text(&ocr_text)
        .into_iter()
        .map(|(_, _, text)| (BlockKind::Ocr, 0, text))
        .collect();

    if !normalized_blocks.is_empty() {
        let (paras, chunks) = build_paragraphs_and_chunks(&normalized_blocks, max_chars, true);
        section.paragraphs = paras;
        section.chunks = chunks;
    }

    section.ocr_applied = true;
    section.needs_ocr = false;
    section.invalidate_search_cache();
    Ok(())
}

/// Run local OCR on unlabeled/unprocessed embedded images in an EPUB section.
pub fn ocr_epub_section_images(section: &mut DocumentSection) -> EngineResult<()> {
    ocr_epub_section_images_with_max_chars(section, DEFAULT_MAX_CHARS)
}

/// Run local OCR on unlabeled/unprocessed embedded images in an EPUB section with custom `max_chars`.
pub fn ocr_epub_section_images_with_max_chars(
    section: &mut DocumentSection,
    max_chars: usize,
) -> EngineResult<()> {
    let mut new_raw_blocks: Vec<(BlockKind, u8, String)> = Vec::new();
    let mut any_ocr_succeeded = false;
    let mut errors = Vec::new();

    for img in &mut section.images {
        let Some(data) = img.data.as_deref() else {
            continue;
        };
        if data.is_empty() || img.ocr_text.is_some() {
            continue;
        }

        match ocr_image_bytes(data) {
            Ok(raw_text) => {
                any_ocr_succeeded = true;
                if !raw_text.trim().is_empty() {
                    img.ocr_text = Some(raw_text.clone());
                    new_raw_blocks.push((BlockKind::Ocr, 0, raw_text));
                }
            }
            Err(err) => errors.push(err.to_string()),
        }
    }

    if !errors.is_empty() && !any_ocr_succeeded {
        return Err(EngineError::Ocr(errors.remove(0)));
    }

    if !new_raw_blocks.is_empty() {
        let (new_paras, new_chunks) =
            build_paragraphs_and_chunks(&new_raw_blocks, max_chars, true);
        let para_offset = section.paragraphs.len();
        let chunk_offset = section.chunks.len();

        for para in new_paras {
            section.paragraphs.push(ParagraphBlock {
                index: para.index + para_offset,
                text: para.text,
                kind: BlockKind::Ocr,
                heading_level: 0,
                chunk_indices: para
                    .chunk_indices
                    .into_iter()
                    .map(|ci| ci + chunk_offset)
                    .collect(),
            });
        }

        for chunk in new_chunks {
            section.chunks.push(SpeechChunk {
                chunk_index: chunk.chunk_index + chunk_offset,
                text: chunk.text,
                paragraph_index: chunk.paragraph_index + para_offset,
                is_heading: false,
                is_ocr: true,
            });
        }
    }

    section.ocr_applied = true;
    section.needs_ocr = false;
    section.invalidate_search_cache();
    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn vision_ocr_cache_dir_uses_owner_only_0700_home_cache_never_shared_tmp_and_rejects_symlinks() {
        let euid = current_effective_uid();

        // 1. Live HOME environment check: never under shared world-writable /tmp or /private/tmp,
        //    real non-symlink directory, owned by current euid, with strict 0700 permissions.
        if let Some(live_home) = std::env::var_os("HOME").filter(|h| !h.is_empty()) {
            let live_home_path = PathBuf::from(&live_home);
            if live_home_path.is_dir() && !is_shared_world_tmp_root(&live_home_path) {
                let live_dir =
                    resolve_vision_ocr_cache_dir().expect("resolve live HOME Vision OCR cache dir");
                assert!(
                    !live_dir.starts_with("/tmp") && !live_dir.starts_with("/private/tmp"),
                    "Vision OCR cache dir {} must never be under shared /tmp when HOME is set",
                    live_dir.display()
                );
                assert_eq!(
                    live_dir,
                    live_home_path
                        .join("Library")
                        .join("Caches")
                        .join("com.phonon.reader")
                        .join("vision-ocr")
                );
                let meta = std::fs::symlink_metadata(&live_dir).expect("symlink_metadata live_dir");
                assert!(!meta.file_type().is_symlink(), "cache dir must not be a symlink");
                assert!(meta.file_type().is_dir(), "cache dir must be a real directory");
                assert_eq!(meta.uid(), euid, "cache dir must be owned by current euid");
                assert_eq!(
                    meta.permissions().mode() & 0o077,
                    0,
                    "cache dir must enforce 0700 (mode & 0o077 == 0)"
                );
            }
        }

        // 2. Hermetic fake HOME test: enforces 0700 on com.phonon.reader, vision-ocr, and module-cache,
        //    even if pre-created with 0755 permissions, and rejects /tmp as HOME.
        assert!(
            resolve_vision_ocr_cache_dir_with_env(Some(Path::new("/tmp")), None).is_err(),
            "Shared /tmp must be rejected as HOME"
        );

        let sandbox = tempfile::Builder::new()
            .prefix("phonon-ocr-home-test-")
            .tempdir()
            .expect("sandbox tempdir");
        let fake_home = sandbox.path().join("user-home");
        std::fs::DirBuilder::new()
            .mode(0o755)
            .create(&fake_home)
            .expect("create fake_home");

        let pre_existing_app_cache = fake_home
            .join("Library")
            .join("Caches")
            .join("com.phonon.reader");
        std::fs::create_dir_all(&pre_existing_app_cache).expect("create pre-existing app cache");
        std::fs::set_permissions(
            &pre_existing_app_cache,
            std::fs::Permissions::from_mode(0o755),
        )
        .expect("set loose 0755 before hardening");

        let resolved = resolve_vision_ocr_cache_dir_with_env(Some(&fake_home), None)
            .expect("resolve Vision OCR cache under fake_home");
        assert_eq!(resolved, pre_existing_app_cache.join("vision-ocr"));

        let module_cache = resolved.join("module-cache");
        ensure_strict_private_0700_dir(&module_cache, euid).expect("create 0700 module-cache");

        for dir in [&pre_existing_app_cache, &resolved, &module_cache] {
            let meta = std::fs::symlink_metadata(dir).expect("symlink_metadata");
            assert!(!meta.file_type().is_symlink());
            assert!(meta.file_type().is_dir());
            assert_eq!(meta.uid(), euid);
            assert_eq!(meta.permissions().mode() & 0o777, 0o700);
            assert_eq!(meta.permissions().mode() & 0o077, 0);
        }

        // 3. XDG_CACHE_HOME fallback when HOME is unset, and private 0700 tempfile fallback when both unset.
        let fake_xdg = sandbox.path().join("xdg-cache");
        let xdg_resolved = resolve_vision_ocr_cache_dir_with_env(None, Some(&fake_xdg))
            .expect("resolve XDG_CACHE_HOME Vision OCR cache");
        assert_eq!(
            xdg_resolved,
            fake_xdg.join("com.phonon.reader").join("vision-ocr")
        );
        let xdg_meta = std::fs::symlink_metadata(&xdg_resolved).expect("xdg symlink_metadata");
        assert!(!xdg_meta.file_type().is_symlink());
        assert_eq!(xdg_meta.uid(), euid);
        assert_eq!(xdg_meta.permissions().mode() & 0o077, 0);

        let fallback_dir = resolve_vision_ocr_cache_dir_with_env(None, None)
            .expect("resolve private fallback tempdir");
        assert_ne!(fallback_dir, Path::new("/tmp/phonon-vision-ocr"));
        assert_ne!(fallback_dir, Path::new("/tmp/phonon-vision-cache"));
        let fb_meta = std::fs::symlink_metadata(&fallback_dir).expect("fallback symlink_metadata");
        assert!(!fb_meta.file_type().is_symlink());
        assert!(fb_meta.file_type().is_dir());
        assert_eq!(fb_meta.uid(), euid);
        assert_eq!(fb_meta.permissions().mode() & 0o077, 0);

        // 4. Symlink rejection for directory components and helper binary.
        let decoy_target = sandbox.path().join("decoy-dir");
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&decoy_target)
            .expect("create decoy dir");

        std::fs::remove_dir_all(&resolved).expect("remove real vision-ocr dir");
        symlink(&decoy_target, &resolved).expect("plant symlink at vision-ocr");
        assert!(
            resolve_vision_ocr_cache_dir_with_env(Some(&fake_home), None).is_err(),
            "Symlinked vision-ocr directory must be rejected"
        );

        let real_bin = decoy_target.join("real-bin");
        std::fs::write(&real_bin, b"#!/bin/sh\nexit 0\n").expect("write real bin");
        std::fs::set_permissions(&real_bin, std::fs::Permissions::from_mode(0o700))
            .expect("chmod 0700 real bin");
        assert!(verify_private_regular_executable(&real_bin, euid).is_ok());

        let symlink_bin = decoy_target.join(VISION_HELPER_BINARY_NAME);
        symlink(&real_bin, &symlink_bin).expect("plant symlink helper binary");
        assert!(
            verify_private_regular_executable(&symlink_bin, euid).is_err(),
            "Symlinked helper binary must be rejected"
        );

        std::fs::set_permissions(&real_bin, std::fs::Permissions::from_mode(0o755))
            .expect("chmod 0755 real bin");
        assert!(
            verify_private_regular_executable(&real_bin, euid).is_err(),
            "Group/world-accessible helper binary (0755) must be rejected"
        );
    }
}
