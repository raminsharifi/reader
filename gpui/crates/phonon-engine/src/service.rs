use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::UNIX_EPOCH;

use anyhow::Context as _;
use base64::Engine as _;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::chunker::{DEFAULT_MAX_CHARS, chunk_text_strings};
use crate::epub::parse_epub;
use crate::error::{EngineError, EngineResult};
use crate::library::LibraryStore;
use crate::models::{
    BookmarkEntry, DocumentFormat, DocumentSection, LibraryEntry, ParsedDocument,
    ReaderPreferences, SearchHit, TocEntry,
};
use crate::ocr::{
    detect_ocr_engines, ocr_epub_section_images, ocr_pdf_page_section_with_cache,
};
use crate::pdf::{parse_pdf, render_pdf_page_png};
use crate::wsola_wav::{SAMPLE_RATE, encode_pcm_to_wav, export_section_wav, export_texts_wav};

/// 4-byte binary IPC magic header (`\x00PHB`) matching `desktop_reader/worker.py`.
pub const BINARY_IPC_MAGIC: &[u8; 4] = b"\x00PHB";

/// Binary IPC frame kind for `"synthesize"` WAV payloads.
pub const BINARY_KIND_SYNTHESIZE: u8 = 1;

/// Binary IPC frame kind for `"render"` PNG payloads.
pub const BINARY_KIND_RENDER: u8 = 2;

/// Maximum binary IPC frame payload (`128 MiB`).
pub const MAX_BINARY_IPC_PAYLOAD: usize = 134_217_728;

/// Typed result of `EngineService::init()`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InitResponse {
    pub preferences: ReaderPreferences,
    pub recent: Vec<LibraryEntry>,
    pub ocr_engines: Vec<String>,
    pub weights_ready: bool,
    pub selected_model_cached: bool,
}

/// Typed result of `EngineService::open_document()`.
#[derive(Debug, Clone)]
pub struct OpenDocumentResponse {
    pub document_id: i64,
    pub document: Arc<ParsedDocument>,
    pub entry: LibraryEntry,
    pub recent: Vec<LibraryEntry>,
}

/// Outbound response produced by `EngineService::handle_worker_op_wire`.
#[derive(Debug, Clone)]
pub enum WorkerWireResponse {
    Json(Value),
    Binary {
        kind: u8,
        request_id: i64,
        payload: Vec<u8>,
    },
}

/// Incremental progress notification emitted before the terminal response of a worker operation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WorkerProgressEvent<'a> {
    Export { done: usize, total: usize },
    Model { phase: &'a str, percent: i32 },
}

/// Pluggable speech synthesis, catalog discovery, and remote CUDA / local compute routing hooks
/// for `EngineService`'s NDJSON + `\x00PHB` binary IPC stdio worker loop.
pub trait WorkerSpeechHooks {
    fn customize_init(&mut self, _service: &EngineService, _init: &mut InitResponse) {}

    fn synthesize(
        &mut self,
        service: &EngineService,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
        args: &serde_json::Map<String, Value>,
    ) -> EngineResult<Vec<u8>>;

    fn list_speech_models(
        &mut self,
        _service: &EngineService,
        _backend: &str,
    ) -> EngineResult<Value> {
        Ok(json!({ "models": [] }))
    }

    fn configure_speech(
        &mut self,
        service: &EngineService,
        backend: &str,
        repo: &str,
        _progress: &mut dyn FnMut(&str, i32),
    ) -> EngineResult<Value> {
        let model_val = if repo.is_empty() {
            json!({})
        } else {
            json!({ "repo": repo, "engine": "phonon", "device": "cpu" })
        };
        let mut patch = serde_json::Map::new();
        patch.insert("speech_backend".into(), Value::String(backend.to_string()));
        patch.insert("speech_model".into(), model_val.clone());
        patch.insert("speech_model_voice".into(), Value::String("default".into()));
        service.update_preferences(&patch)?;
        Ok(json!({
            "preferences": {
                "speech_backend": backend,
                "speech_model": model_val,
                "speech_model_voice": "default",
            },
            "weights_ready": check_local_weights_ready(),
        }))
    }

    fn configure_compute(
        &mut self,
        service: &EngineService,
        mode: &str,
        address: &str,
        _progress: &mut dyn FnMut(&str, i32),
    ) -> EngineResult<Value> {
        let normalized_mode = if mode.eq_ignore_ascii_case("remote") && !address.trim().is_empty() {
            "remote"
        } else {
            "local"
        };
        let clean_addr = if normalized_mode == "local" {
            ""
        } else {
            address.trim()
        };
        let mut patch = serde_json::Map::new();
        patch.insert("cuda_mode".into(), Value::String(normalized_mode.into()));
        patch.insert("cuda_address".into(), Value::String(clean_addr.into()));
        service.update_preferences(&patch)?;
        Ok(json!({
            "mode": normalized_mode,
            "address": clean_addr,
            "gpu_name": "",
            "tunnel_url": "",
            "summary": if normalized_mode == "local" { "Local Hardware" } else { clean_addr },
        }))
    }

    fn compute_status(&mut self, service: &EngineService) -> EngineResult<Value> {
        let prefs = service.library().get_preferences();
        let mode = prefs.cuda_mode.unwrap_or_else(|| "local".to_string());
        let address = prefs.cuda_address.unwrap_or_default();
        let gpu_name = prefs
            .extra
            .get("cuda_gpu_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        Ok(json!({
            "mode": mode,
            "address": address,
            "gpu_name": gpu_name,
            "tunnel_url": "",
            "summary": if address.is_empty() { "Local Hardware".to_string() } else { address },
        }))
    }
}

struct ClosureSpeechHooks<'a, S> {
    synth: &'a mut S,
}

impl<S> WorkerSpeechHooks for ClosureSpeechHooks<'_, S>
where
    S: FnMut(&str, &str, &str, f64) -> EngineResult<Vec<u8>>,
{
    fn synthesize(
        &mut self,
        _service: &EngineService,
        text: &str,
        voice: &str,
        lang: &str,
        speed: f64,
        _args: &serde_json::Map<String, Value>,
    ) -> EngineResult<Vec<u8>> {
        (self.synth)(text, voice, lang, speed)
    }
}

impl WorkerWireResponse {
    /// Encode this response as either a newline-terminated UTF-8 JSON line or a 20-byte `\x00PHB` binary frame.
    pub fn to_wire_bytes(&self) -> EngineResult<Vec<u8>> {
        match self {
            Self::Json(val) => {
                let mut bytes = serde_json::to_vec(val)?;
                bytes.push(b'\n');
                Ok(bytes)
            }
            Self::Binary {
                kind,
                request_id,
                payload,
            } => encode_binary_ipc_frame(*kind, *request_id, payload).ok_or_else(|| {
                EngineError::InvalidOperation("Payload exceeds 128 MiB binary IPC limit".into())
            }),
        }
    }
}

/// Encode a 20-byte `<4sB3sqI` `\x00PHB` binary IPC frame + payload bytes.
pub fn encode_binary_ipc_frame(kind: u8, request_id: i64, payload: &[u8]) -> Option<Vec<u8>> {
    if payload.len() > MAX_BINARY_IPC_PAYLOAD {
        return None;
    }
    let len_u32 = u32::try_from(payload.len()).ok()?;
    let mut out = Vec::with_capacity(20 + payload.len());
    out.extend_from_slice(BINARY_IPC_MAGIC);
    out.push(kind);
    out.extend_from_slice(&[0u8, 0u8, 0u8]);
    out.extend_from_slice(&request_id.to_le_bytes());
    out.extend_from_slice(&len_u32.to_le_bytes());
    out.extend_from_slice(payload);
    Some(out)
}

/// Decode a 20-byte `\x00PHB` binary IPC frame from `buf`, returning `(kind, request_id, payload)`.
pub fn decode_binary_ipc_frame(buf: &[u8]) -> Option<(u8, i64, &[u8])> {
    if buf.len() < 20 || &buf[0..4] != BINARY_IPC_MAGIC {
        return None;
    }
    let kind = buf[4];
    let request_id = i64::from_le_bytes([
        buf[8], buf[9], buf[10], buf[11], buf[12], buf[13], buf[14], buf[15],
    ]);
    let payload_len = u32::from_le_bytes([buf[16], buf[17], buf[18], buf[19]]) as usize;
    if payload_len > MAX_BINARY_IPC_PAYLOAD || buf.len() < 20 + payload_len {
        return None;
    }
    Some((kind, request_id, &buf[20..20 + payload_len]))
}

/// Detect whether `path` is an EPUB or PDF based on file extension or `%PDF-` / `PK\x03\x04` magic bytes.
pub fn detect_document_format(path: &Path) -> EngineResult<DocumentFormat> {
    if let Some(ext) = path.extension().and_then(|s| s.to_str()) {
        let lower = ext.to_ascii_lowercase();
        if lower == "epub" {
            return Ok(DocumentFormat::Epub);
        }
        if lower == "pdf" {
            return Ok(DocumentFormat::Pdf);
        }
    }

    if path.is_file()
        && let Ok(mut file) = File::open(path)
    {
        let mut hdr = [0u8; 8];
        let n = file.read(&mut hdr).unwrap_or(0);
        if n >= 5 && &hdr[..5] == b"%PDF-" {
            return Ok(DocumentFormat::Pdf);
        }
        if n >= 4 && &hdr[..4] == b"PK\x03\x04" {
            return Ok(DocumentFormat::Epub);
        }
    }

    let label = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| format!(".{e}"))
        .or_else(|| path.file_name().and_then(|n| n.to_str()).map(ToString::to_string))
        .unwrap_or_default();
    Err(EngineError::UnsupportedFormat(label))
}

/// Parse an EPUB or PDF document from `path` into a `ParsedDocument`.
pub fn parse_document(path: &Path) -> EngineResult<ParsedDocument> {
    if !path.is_file() {
        return Err(EngineError::DocumentNotFound(path.to_path_buf()));
    }
    match detect_document_format(path)? {
        DocumentFormat::Epub => parse_epub(path),
        DocumentFormat::Pdf => parse_pdf(path),
    }
}

/// Build the compact wire JSON representation of a `DocumentSection` (`worker.py::section_payload` parity).
pub fn section_wire_payload(section: &DocumentSection) -> Value {
    let paragraphs: Vec<Value> = section
        .paragraphs
        .iter()
        .map(|block| {
            json!({
                "kind": block.kind,
                "heading_level": block.heading_level,
                "chunk_indices": block.chunk_indices,
                "text": if block.chunk_indices.is_empty() { block.text.as_str() } else { "" },
            })
        })
        .collect();

    let chunks: Vec<Value> = section
        .chunks
        .iter()
        .map(|chunk| {
            json!({
                "text": chunk.text,
                "is_ocr": chunk.is_ocr,
            })
        })
        .collect();

    json!({
        "index": section.index,
        "title": section.title,
        "page_number": section.page_number,
        "paragraphs": paragraphs,
        "chunks": chunks,
        "needs_ocr": section.needs_ocr,
        "ocr_applied": section.ocr_applied,
    })
}

/// Build the wire JSON representation of a hierarchical `TocEntry` slice.
pub fn toc_wire_payload(entries: &[TocEntry]) -> Value {
    Value::Array(
        entries
            .iter()
            .map(|entry| {
                json!({
                    "title": entry.title,
                    "section_index": entry.section_index,
                    "level": entry.level,
                    "children": toc_wire_payload(&entry.children),
                })
            })
            .collect(),
    )
}

fn encode_b64(bytes: Option<&[u8]>) -> String {
    match bytes {
        Some(b) if !b.is_empty() => base64::engine::general_purpose::STANDARD.encode(b),
        _ => String::new(),
    }
}

fn check_local_weights_ready() -> bool {
    if let Some(dir) = std::env::var_os("PHONON_MODEL_DIR") {
        let p = PathBuf::from(dir);
        if dir_has_visible_files(&p) {
            return true;
        }
    }
    let hf_hub = std::env::var_os("HF_HUB_CACHE")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HF_HOME").map(|h| PathBuf::from(h).join("hub")))
        .or_else(|| {
            std::env::var_os("HOME")
                .map(|h| PathBuf::from(h).join(".cache/huggingface/hub"))
        });

    if let Some(hub_dir) = hf_hub {
        let snaps = hub_dir
            .join("models--gradium--phonon-31m-en")
            .join("snapshots");
        if let Ok(entries) = std::fs::read_dir(snaps) {
            for entry in entries.flatten() {
                if dir_has_visible_files(&entry.path()) {
                    return true;
                }
            }
        }
    }
    false
}

fn dir_has_visible_files(dir: &Path) -> bool {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return false;
    };
    for entry in entries.flatten() {
        if !entry.file_name().to_string_lossy().starts_with('.') {
            return true;
        }
    }
    false
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileFingerprint {
    path: PathBuf,
    size: u64,
    mtime_nanos: u128,
    dev: u64,
    ino: u64,
}

impl FileFingerprint {
    fn of(path: &Path) -> EngineResult<Self> {
        let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let meta = std::fs::metadata(&resolved).map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                EngineError::DocumentNotFound(resolved.clone())
            } else {
                EngineError::Io(e)
            }
        })?;
        let mtime_nanos = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_nanos())
            .unwrap_or(0);

        #[cfg(unix)]
        let (dev, ino) = {
            use std::os::unix::fs::MetadataExt;
            (meta.dev(), meta.ino())
        };
        #[cfg(not(unix))]
        let (dev, ino) = (0u64, 0u64);

        Ok(Self {
            path: resolved,
            size: meta.len(),
            mtime_nanos,
            dev,
            ino,
        })
    }
}

#[derive(Clone)]
struct CachedBook {
    document: Arc<ParsedDocument>,
    fingerprint: FileFingerprint,
    ocr_pages: HashMap<usize, String>,
}

impl CachedBook {
    fn can_retain(&self) -> bool {
        let doc = &self.document;
        if doc.sections.len() > 2000 {
            return false;
        }
        let mut image_bytes = doc
            .metadata
            .cover_image
            .as_ref()
            .map_or(0usize, Vec::len);
        if image_bytes > 12_000_000 {
            return false;
        }

        let mut total_chunks = 0usize;
        let mut total_blocks_and_imgs = 0usize;
        let mut chunk_chars = 0usize;
        let mut para_chars = 0usize;

        for sec in &doc.sections {
            total_chunks += sec.chunks.len();
            total_blocks_and_imgs += sec.paragraphs.len() + sec.images.len();
            if total_chunks > 40_000 || total_blocks_and_imgs > 40_000 {
                return false;
            }
            for ch in &sec.chunks {
                chunk_chars += ch.text.len();
            }
            if chunk_chars > 4_000_000 {
                return false;
            }
            for p in &sec.paragraphs {
                para_chars += p.text.len();
            }
            if para_chars > 4_000_000 {
                return false;
            }
            for img in &sec.images {
                if let Some(d) = &img.data {
                    image_bytes += d.len();
                }
            }
            if image_bytes > 12_000_000 {
                return false;
            }
        }
        true
    }
}

#[derive(Default)]
struct ServiceState {
    active: Option<CachedBook>,
    previous: Option<CachedBook>,
    document_id: i64,
}

/// Unified in-process document, OCR, search, export, and library service (+ JSON/`\x00PHB` worker adapter).
pub struct EngineService {
    library: Arc<LibraryStore>,
    state: Mutex<ServiceState>,
}

impl EngineService {
    /// Construct an `EngineService` wrapping an owned `LibraryStore`.
    pub fn new(library: LibraryStore) -> Self {
        Self::from_shared_library(Arc::new(library))
    }

    /// Construct an `EngineService` sharing an `Arc<LibraryStore>`.
    pub fn from_shared_library(library: Arc<LibraryStore>) -> Self {
        Self {
            library,
            state: Mutex::new(ServiceState::default()),
        }
    }

    /// Construct an `EngineService` backed by the default `~/.document_reader/library.json` (or `.db`) store.
    pub fn with_default_library() -> EngineResult<Self> {
        Ok(Self::new(LibraryStore::new(None)?))
    }

    /// Access the underlying `LibraryStore`.
    pub fn library(&self) -> &LibraryStore {
        &self.library
    }

    /// Return `(document_id, Arc<ParsedDocument>)` for the currently active book, if any.
    pub fn active_document(&self) -> Option<(i64, Arc<ParsedDocument>)> {
        let guard = self.state.lock().ok()?;
        let active = guard.active.as_ref()?;
        Some((guard.document_id, active.document.clone()))
    }

    /// Initialize service state (`preferences`, `recent`, `ocr_engines`, `weights_ready`).
    pub fn init(&self) -> InitResponse {
        let preferences = self.library.get_preferences();
        let recent = self.library.get_recent_entries();
        let ocr_engines = detect_ocr_engines();
        let weights_ready = check_local_weights_ready();
        let selected_model_cached = preferences
            .speech_model
            .as_ref()
            .and_then(|v| v.get("path"))
            .and_then(|v| v.as_str())
            .is_some_and(|p| dir_has_visible_files(Path::new(p)));

        InitResponse {
            preferences,
            recent,
            ocr_engines,
            weights_ready,
            selected_model_cached,
        }
    }

    fn load_or_reuse_book(&self, path: &Path) -> EngineResult<CachedBook> {
        let fp = FileFingerprint::of(path)?;
        if let Ok(guard) = self.state.lock() {
            if let Some(active) = &guard.active
                && active.fingerprint == fp
            {
                return Ok(active.clone());
            }
            if let Some(prev) = &guard.previous
                && prev.fingerprint == fp
            {
                return Ok(prev.clone());
            }
        }

        let parsed = parse_document(&fp.path)?;
        Ok(CachedBook {
            document: Arc::new(parsed),
            fingerprint: fp,
            ocr_pages: HashMap::new(),
        })
    }

    /// Open and parse an EPUB or PDF document, update the active + 1-book-LRU cache, and record open in `LibraryStore`.
    pub fn open_document(
        &self,
        document_id: i64,
        path: &Path,
    ) -> EngineResult<OpenDocumentResponse> {
        let book = self.load_or_reuse_book(path)?;
        let prefs = self.library.get_preferences();
        let entry =
            self.library
                .record_open(&book.document, prefs.active_voice(), prefs.speed)?;
        let recent = self.library.get_recent_entries();

        let mut guard = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("EngineService lock poisoned".into()))?;
        let is_same_as_active = guard
            .active
            .as_ref()
            .is_some_and(|a| a.fingerprint == book.fingerprint);

        if !is_same_as_active {
            if let Some(old_active) = guard.active.take()
                && old_active.fingerprint.path != book.fingerprint.path
                && old_active.can_retain()
            {
                guard.previous = Some(old_active);
            }
            guard.active = Some(book.clone());
        }
        guard.document_id = document_id;

        Ok(OpenDocumentResponse {
            document_id,
            document: book.document,
            entry,
            recent,
        })
    }

    fn require_active_book(&self, document_id: i64) -> EngineResult<CachedBook> {
        let guard = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("EngineService lock poisoned".into()))?;
        let Some(active) = &guard.active else {
            return Err(EngineError::DocumentChanged);
        };
        if guard.document_id != document_id {
            return Err(EngineError::DocumentChanged);
        }
        Ok(active.clone())
    }

    /// Render a 0-based PDF page of the active document to lossless PNG bytes at `scale`.
    pub fn render_page(
        &self,
        document_id: i64,
        section_index: usize,
        scale: f32,
    ) -> EngineResult<Vec<u8>> {
        let active = self.require_active_book(document_id)?;
        render_pdf_page_png(&active.document.metadata.file_path, section_index, scale)
    }

    /// Full-text search across all speech chunks of the active document.
    pub fn search(
        &self,
        document_id: i64,
        query: &str,
        max_hits: usize,
    ) -> EngineResult<Vec<SearchHit>> {
        let active = self.require_active_book(document_id)?;
        Ok(active.document.search(query, max_hits))
    }

    /// Run offline OCR on `section_index` of the active EPUB or PDF document, updating the cached document in-place.
    pub fn run_ocr(
        &self,
        document_id: i64,
        section_index: usize,
    ) -> EngineResult<DocumentSection> {
        let active_snapshot = self.require_active_book(document_id)?;
        let doc = &active_snapshot.document;
        if section_index >= doc.sections.len() {
            return Err(EngineError::InvalidOperation(format!(
                "Section index {section_index} out of bounds (total sections: {})",
                doc.sections.len()
            )));
        }

        let mut working_section = doc.sections[section_index].clone();
        let mut ocr_cache = active_snapshot.ocr_pages;

        match doc.metadata.format {
            DocumentFormat::Pdf => {
                ocr_pdf_page_section_with_cache(
                    &doc.metadata.file_path,
                    &mut working_section,
                    doc.sections.len(),
                    2.0,
                    DEFAULT_MAX_CHARS,
                    &mut ocr_cache,
                )?;
            }
            DocumentFormat::Epub => {
                ocr_epub_section_images(&mut working_section)?;
            }
        }
        working_section.invalidate_search_cache();

        let mut guard = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("EngineService lock poisoned".into()))?;
        if guard.document_id != document_id {
            return Err(EngineError::DocumentChanged);
        }
        if let Some(active) = guard.active.as_mut() {
            let mut updated_doc = (*active.document).clone();
            if section_index < updated_doc.sections.len() {
                updated_doc.sections[section_index] = working_section.clone();
            }
            active.document = Arc::new(updated_doc);
            active.ocr_pages = ocr_cache;
        }

        Ok(working_section)
    }

    /// Add or update a bookmark on the active document and return the updated bookmark list.
    pub fn add_bookmark(
        &self,
        document_id: i64,
        section_index: usize,
        chunk_index: usize,
        label: &str,
    ) -> EngineResult<Vec<BookmarkEntry>> {
        let active = self.require_active_book(document_id)?;
        let path = &active.document.metadata.file_path;
        self.library
            .add_bookmark(path, section_index, chunk_index, label)?;
        Ok(self
            .library
            .get_entry(path)
            .map(|e| e.bookmarks)
            .unwrap_or_default())
    }

    /// Remove a bookmark from the active document and return the updated bookmark list.
    pub fn remove_bookmark(
        &self,
        document_id: i64,
        section_index: usize,
        chunk_index: usize,
    ) -> EngineResult<Vec<BookmarkEntry>> {
        let active = self.require_active_book(document_id)?;
        let path = &active.document.metadata.file_path;
        self.library
            .remove_bookmark(path, section_index, chunk_index)?;
        Ok(self
            .library
            .get_entry(path)
            .map(|e| e.bookmarks)
            .unwrap_or_default())
    }

    /// Update reading position `(section_index, chunk_index)` for `path` in `LibraryStore`.
    pub fn update_position(
        &self,
        path: &Path,
        section_index: usize,
        chunk_index: usize,
    ) -> EngineResult<()> {
        self.library
            .update_position(path, section_index, chunk_index)
    }

    /// Patch persistent `ReaderPreferences` with a partial JSON map.
    pub fn update_preferences(
        &self,
        patch: &serde_json::Map<String, Value>,
    ) -> EngineResult<ReaderPreferences> {
        self.library.patch_preferences(patch)
    }

    /// Replace persistent `ReaderPreferences` in full.
    pub fn set_preferences(&self, prefs: ReaderPreferences) -> EngineResult<ReaderPreferences> {
        self.library.update_preferences(prefs)
    }

    /// Remove `path` from recent library entries, clearing the 1-book inactive cache slot.
    pub fn remove_recent(&self, path: &Path) -> EngineResult<Vec<LibraryEntry>> {
        self.library.remove_entry(path)?;
        if let Ok(mut guard) = self.state.lock() {
            guard.previous = None;
        }
        Ok(self.library.get_recent_entries())
    }

    /// Clean and split arbitrary user-selected text into unpacked sentence strings (`pack_sentences = false`).
    pub fn chunk_selection(&self, text: &str) -> Vec<String> {
        chunk_text_strings(text, DEFAULT_MAX_CHARS, false)
    }

    /// Export `section_index` of the active document to a `24_000` Hz `.wav` file with `180 ms` silence gaps.
    pub fn export_wav<S, P>(
        &self,
        document_id: i64,
        section_index: usize,
        output_path: &Path,
        synthesize_chunk: S,
        progress: P,
    ) -> EngineResult<PathBuf>
    where
        S: FnMut(&str) -> EngineResult<Vec<u8>>,
        P: FnMut(usize, usize),
    {
        let active = self.require_active_book(document_id)?;
        let doc = &active.document;
        let section = doc.sections.get(section_index).ok_or_else(|| {
            EngineError::InvalidOperation(format!("Section {section_index} out of bounds"))
        })?;
        export_section_wav(
            section,
            output_path,
            Some(&doc.metadata.file_path),
            synthesize_chunk,
            progress,
        )
    }

    /// Export a slice of sentence strings to a `24_000` Hz `.wav` file while guarding any active source document.
    pub fn export_texts_wav<S, P>(
        &self,
        texts: &[String],
        output_path: &Path,
        synthesize_chunk: S,
        progress: P,
    ) -> EngineResult<PathBuf>
    where
        S: FnMut(&str) -> EngineResult<Vec<u8>>,
        P: FnMut(usize, usize),
    {
        let active_source = self
            .active_document()
            .map(|(_, doc)| doc.metadata.file_path.clone());
        export_texts_wav(
            texts,
            output_path,
            active_source.as_deref(),
            synthesize_chunk,
            progress,
        )
    }

    // ========================================================================
    // JSON + `\x00PHB` Worker Protocol Adapter (`desktop_reader/worker.py` parity)
    // ========================================================================

    /// Handle a single JSON worker request (`{"id": ..., "op": ..., "args": {...}}`) and return JSON response.
    pub fn handle_worker_op(&self, request: &Value) -> Value {
        let mut default_synth = |_text: &str, _voice: &str, _lang: &str, _speed: f64| {
            // 50 ms silent 24 kHz WAV fallback when no external TTS synthesizer closure is attached.
            let silence = vec![0i16; (SAMPLE_RATE as usize) / 20];
            Ok(encode_pcm_to_wav(&silence, SAMPLE_RATE))
        };
        let mut noop_progress = |_done: usize, _total: usize| {};
        match self.handle_worker_op_wire(
            request,
            false,
            &mut default_synth,
            &mut noop_progress,
        ) {
            WorkerWireResponse::Json(val) => val,
            WorkerWireResponse::Binary {
                kind,
                request_id,
                payload,
            } => {
                let field = if kind == BINARY_KIND_SYNTHESIZE {
                    "wav"
                } else {
                    "image"
                };
                json!({
                    "id": request_id,
                    "result": {
                        field: encode_b64(Some(&payload)),
                    }
                })
            }
        }
    }

    /// Handle a worker operation with optional `\x00PHB` binary IPC framing and custom speech synthesis closure.
    pub fn handle_worker_op_wire<S, P>(
        &self,
        request: &Value,
        binary_ipc: bool,
        synthesizer: &mut S,
        export_progress: &mut P,
    ) -> WorkerWireResponse
    where
        S: FnMut(&str, &str, &str, f64) -> EngineResult<Vec<u8>>,
        P: FnMut(usize, usize),
    {
        let mut hooks = ClosureSpeechHooks { synth: synthesizer };
        let mut emit = |evt: WorkerProgressEvent<'_>| {
            if let WorkerProgressEvent::Export { done, total } = evt {
                export_progress(done, total);
            }
        };
        self.handle_worker_op_with_hooks(request, binary_ipc, &mut hooks, &mut emit)
    }

    /// Handle a worker operation with optional `\x00PHB` binary IPC framing and full [`WorkerSpeechHooks`].
    pub fn handle_worker_op_with_hooks<H, E>(
        &self,
        request: &Value,
        binary_ipc: bool,
        hooks: &mut H,
        emit_progress: &mut E,
    ) -> WorkerWireResponse
    where
        H: WorkerSpeechHooks,
        E: FnMut(WorkerProgressEvent<'_>),
    {
        let req_id = request.get("id").cloned().unwrap_or(Value::Null);
        let req_id_i64 = req_id.as_i64();
        let Some(op) = request.get("op").and_then(|v| v.as_str()) else {
            return WorkerWireResponse::Json(json!({
                "id": req_id,
                "error": "Missing 'op' string in worker request.",
            }));
        };
        let empty_map = serde_json::Map::new();
        let args = request
            .get("args")
            .and_then(|v| v.as_object())
            .unwrap_or(&empty_map);

        let outcome: EngineResult<WorkerWireResponse> = (|| match op {
            "init" => {
                let mut res = self.init();
                hooks.customize_init(self, &mut res);
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": res,
                })))
            }
            "chunk_selection" => {
                let text = args.get("text").and_then(|v| v.as_str()).unwrap_or("");
                let texts = self.chunk_selection(text);
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "texts": texts },
                })))
            }
            "preferences" => {
                self.update_preferences(args)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": {},
                })))
            }
            "configure_speech" => {
                let backend = args
                    .get("backend")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let repo = args
                    .get("repo")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let mut model_prog = |phase: &str, percent: i32| {
                    emit_progress(WorkerProgressEvent::Model { phase, percent });
                };
                let result = hooks.configure_speech(self, &backend, &repo, &mut model_prog)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": result,
                })))
            }
            "list_speech_models" => {
                let backend = args
                    .get("backend")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim();
                let result = hooks.list_speech_models(self, backend)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": result,
                })))
            }
            "configure_compute" => {
                let mode = args
                    .get("mode")
                    .and_then(|v| v.as_str())
                    .unwrap_or("local")
                    .trim();
                let address = args
                    .get("address")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim();
                let mut model_prog = |phase: &str, percent: i32| {
                    emit_progress(WorkerProgressEvent::Model { phase, percent });
                };
                let result = hooks.configure_compute(self, mode, address, &mut model_prog)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": result,
                })))
            }
            "compute_status" => {
                let result = hooks.compute_status(self)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": result,
                })))
            }
            "position" => {
                let path = args
                    .get("path")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| EngineError::InvalidOperation("Missing 'path'".into()))?;
                let section = args
                    .get("section")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let chunk = args
                    .get("chunk")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                self.update_position(Path::new(path), section, chunk)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": {},
                })))
            }
            "remove_recent" => {
                let path = args
                    .get("path")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| EngineError::InvalidOperation("Missing 'path'".into()))?;
                let recent = self.remove_recent(Path::new(path))?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "recent": recent },
                })))
            }
            "open" => {
                let path = args
                    .get("path")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| EngineError::InvalidOperation("Missing 'path'".into()))?;
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(1);
                let opened = self.open_document(doc_id, Path::new(path))?;
                let meta = &opened.document.metadata;
                let sections: Vec<Value> = opened
                    .document
                    .sections
                    .iter()
                    .map(section_wire_payload)
                    .collect();
                let toc = toc_wire_payload(&opened.document.toc);
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": {
                        "id": opened.document_id,
                        "path": meta.file_path.to_string_lossy(),
                        "title": meta.title,
                        "author": meta.author,
                        "publisher": meta.publisher,
                        "format": meta.format.as_str(),
                        "language": meta.language,
                        "cover": encode_b64(meta.cover_image.as_deref()),
                        "sections": sections,
                        "toc": toc,
                        "entry": opened.entry,
                        "recent": opened.recent,
                    }
                })))
            }
            "render" => {
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .ok_or(EngineError::DocumentChanged)?;
                let section = args
                    .get("section")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let scale = args
                    .get("scale")
                    .and_then(|v| v.as_f64())
                    .unwrap_or(2.0) as f32;
                let png_bytes = self.render_page(doc_id, section, scale)?;
                if binary_ipc
                    && let Some(id_num) = req_id_i64
                    && png_bytes.len() <= MAX_BINARY_IPC_PAYLOAD
                {
                    return Ok(WorkerWireResponse::Binary {
                        kind: BINARY_KIND_RENDER,
                        request_id: id_num,
                        payload: png_bytes,
                    });
                }
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "image": encode_b64(Some(&png_bytes)) },
                })))
            }
            "search" => {
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .ok_or(EngineError::DocumentChanged)?;
                let query = args.get("query").and_then(|v| v.as_str()).unwrap_or("");
                let hits = self.search(doc_id, query, 200)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "hits": hits },
                })))
            }
            "ocr" => {
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .ok_or(EngineError::DocumentChanged)?;
                let section = args
                    .get("section")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let updated = self.run_ocr(doc_id, section)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "section": section_wire_payload(&updated) },
                })))
            }
            "bookmark" => {
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .ok_or(EngineError::DocumentChanged)?;
                let section = args
                    .get("section")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let chunk = args
                    .get("chunk")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let label = args.get("label").and_then(|v| v.as_str()).unwrap_or("");
                let bookmarks = self.add_bookmark(doc_id, section, chunk, label)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "bookmarks": bookmarks },
                })))
            }
            "remove_bookmark" => {
                let doc_id = args
                    .get("document")
                    .and_then(|v| v.as_i64())
                    .ok_or(EngineError::DocumentChanged)?;
                let section = args
                    .get("section")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let chunk = args
                    .get("chunk")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0) as usize;
                let bookmarks = self.remove_bookmark(doc_id, section, chunk)?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "bookmarks": bookmarks },
                })))
            }
            "synthesize" => {
                let text = args.get("text").and_then(|v| v.as_str()).unwrap_or("");
                let voice = args
                    .get("voice")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Easton");
                let lang = args.get("lang").and_then(|v| v.as_str()).unwrap_or("en");
                let speed = args.get("speed").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let wav_bytes = hooks.synthesize(self, text, voice, lang, speed, args)?;
                if binary_ipc
                    && let Some(id_num) = req_id_i64
                    && wav_bytes.len() <= MAX_BINARY_IPC_PAYLOAD
                {
                    return Ok(WorkerWireResponse::Binary {
                        kind: BINARY_KIND_SYNTHESIZE,
                        request_id: id_num,
                        payload: wav_bytes,
                    });
                }
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "wav": encode_b64(Some(&wav_bytes)) },
                })))
            }
            "export" => {
                let out_path = args
                    .get("path")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| EngineError::InvalidOperation("Missing 'path'".into()))?;
                let texts: Vec<String> = args
                    .get("texts")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|v| v.as_str().map(ToString::to_string))
                            .collect()
                    })
                    .unwrap_or_default();
                let voice = args
                    .get("voice")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Easton")
                    .to_string();
                let lang = args
                    .get("lang")
                    .and_then(|v| v.as_str())
                    .unwrap_or("en")
                    .to_string();
                let speed = args.get("speed").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let written = self.export_texts_wav(
                    &texts,
                    Path::new(out_path),
                    |t| hooks.synthesize(self, t, &voice, &lang, speed, args),
                    |done, total| emit_progress(WorkerProgressEvent::Export { done, total }),
                )?;
                Ok(WorkerWireResponse::Json(json!({
                    "id": req_id,
                    "result": { "path": written.to_string_lossy() },
                })))
            }
            other => Err(EngineError::InvalidOperation(format!(
                "Unknown document operation: {other}"
            ))),
        })();

        match outcome {
            Ok(resp) => resp,
            Err(err) => WorkerWireResponse::Json(json!({
                "id": req_id,
                "error": err.to_string(),
            })),
        }
    }

    /// Run a JSON-lines / `\x00PHB` binary IPC stdio worker loop until `reader` reaches EOF.
    pub fn run_stdio_worker_loop<R, W, S>(
        &self,
        reader: R,
        writer: W,
        binary_ipc: bool,
        mut synthesizer: S,
    ) -> anyhow::Result<()>
    where
        R: BufRead,
        W: Write,
        S: FnMut(&str, &str, &str, f64) -> EngineResult<Vec<u8>>,
    {
        let mut hooks = ClosureSpeechHooks {
            synth: &mut synthesizer,
        };
        self.run_stdio_worker_loop_with_hooks(reader, writer, binary_ipc, &mut hooks)
    }

    /// Run a JSON-lines / `\x00PHB` binary IPC stdio worker loop backed by [`WorkerSpeechHooks`]
    /// until `reader` reaches EOF, emitting both `"progress"` (`[done, total]`) and
    /// `"model_progress"` (`{"phase": ..., "percent": ...}`) frames before terminal replies.
    pub fn run_stdio_worker_loop_with_hooks<R, W, H>(
        &self,
        reader: R,
        mut writer: W,
        binary_ipc: bool,
        hooks: &mut H,
    ) -> anyhow::Result<()>
    where
        R: BufRead,
        W: Write,
        H: WorkerSpeechHooks,
    {
        for line_res in reader.lines() {
            let line = line_res.context("Failed reading worker stdin line")?;
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            let Ok(req_val) = serde_json::from_str::<Value>(trimmed) else {
                continue;
            };
            if !req_val.is_object() {
                continue;
            }
            let req_id = req_val.get("id").cloned().unwrap_or(Value::Null);
            let mut progress_out = |evt: WorkerProgressEvent<'_>| {
                let frame = match evt {
                    WorkerProgressEvent::Export { done, total } => json!({
                        "id": req_id,
                        "progress": [done, total],
                    }),
                    WorkerProgressEvent::Model { phase, percent } => json!({
                        "id": req_id,
                        "model_progress": {
                            "phase": phase,
                            "percent": percent,
                        },
                    }),
                };
                if let Ok(mut progress_bytes) = serde_json::to_vec(&frame) {
                    progress_bytes.push(b'\n');
                    let _ = writer.write_all(&progress_bytes);
                    let _ = writer.flush();
                }
            };
            let wire_resp =
                self.handle_worker_op_with_hooks(&req_val, binary_ipc, hooks, &mut progress_out);
            let wire_bytes = wire_resp
                .to_wire_bytes()
                .context("Failed encoding worker wire response")?;
            writer
                .write_all(&wire_bytes)
                .context("Failed writing worker wire response")?;
            writer.flush().context("Failed flushing worker stdout")?;
        }
        Ok(())
    }
}
