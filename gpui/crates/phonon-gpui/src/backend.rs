use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, anyhow, bail};
use phonon_cuda_ssh::{
    HardwareScoringTarget, assess_catalog_model, compare_catalog_entries,
};
use serde::{Deserialize, Serialize};

use crate::image_util::{synthesize_pdf_page_png, synthesize_seeded_cover_png};
use crate::theme::{DEFAULT_FONT_SIZE_PT, ReaderTheme, clamp_font_size};

pub const DEFAULT_SPEECH_MODEL_ID: &str = "gradium/phonon-31m-en";
pub const MAX_RECENT_LIBRARY_BOOKS: usize = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DocumentFormat {
    Epub,
    Pdf,
}

impl DocumentFormat {
    pub fn badge(self) -> &'static str {
        match self {
            Self::Epub => "EPUB",
            Self::Pdf => "PDF",
        }
    }

    pub fn section_noun(self) -> &'static str {
        match self {
            Self::Epub => "Chapter",
            Self::Pdf => "Page",
        }
    }

    pub fn from_path(path: &Path) -> Self {
        match path
            .extension()
            .and_then(|ext| ext.to_str())
            .map(|ext| ext.to_ascii_lowercase())
            .as_deref()
        {
            Some("pdf") => Self::Pdf,
            _ => Self::Epub,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum PdfViewMode {
    #[default]
    Split,
    Text,
    Page,
}

impl PdfViewMode {
    pub const ALL: [Self; 3] = [Self::Split, Self::Text, Self::Page];

    pub fn label(self) -> &'static str {
        match self {
            Self::Split => "Split",
            Self::Text => "Text",
            Self::Page => "Page",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum SidebarTab {
    #[default]
    Contents,
    Bookmarks,
    Search,
    Library,
}

impl SidebarTab {
    pub const ALL: [Self; 4] = [Self::Contents, Self::Bookmarks, Self::Search, Self::Library];

    pub fn label(self) -> &'static str {
        match self {
            Self::Contents => "Contents",
            Self::Bookmarks => "Bookmarks",
            Self::Search => "Search",
            Self::Library => "Library",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TocItem {
    pub id: String,
    pub title: String,
    pub section_index: usize,
    pub depth: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum BlockKind {
    Heading { level: u8 },
    Paragraph,
    Quote,
    ListItem { marker: String },
    Caption,
    Ocr,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpeechChunk {
    pub chunk_index: usize,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SectionBlock {
    pub kind: BlockKind,
    pub chunks: Vec<SpeechChunk>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentSection {
    pub index: usize,
    pub title: String,
    pub blocks: Vec<SectionBlock>,
    pub needs_ocr: bool,
    pub ocr_applied: bool,
    pub page_png: Option<Vec<u8>>,
}

impl DocumentSection {
    pub fn total_chunks(&self) -> usize {
        self.blocks.iter().map(|b| b.chunks.len()).sum()
    }

    pub fn all_chunks(&self) -> Vec<&SpeechChunk> {
        self.blocks.iter().flat_map(|b| b.chunks.iter()).collect()
    }

    pub fn chunk_text(&self, chunk_index: usize) -> Option<&str> {
        self.blocks
            .iter()
            .flat_map(|b| b.chunks.iter())
            .find(|c| c.chunk_index == chunk_index)
            .map(|c| c.text.as_str())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoadedDocument {
    pub id: String,
    pub path: PathBuf,
    pub format: DocumentFormat,
    pub title: String,
    pub author: String,
    pub publisher: Option<String>,
    pub cover_png: Option<Vec<u8>>,
    pub toc: Vec<TocItem>,
    pub sections: Vec<DocumentSection>,
    pub initial_section: usize,
    pub initial_chunk: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LibraryEntry {
    pub id: String,
    pub path: PathBuf,
    pub format: DocumentFormat,
    pub title: String,
    pub author: String,
    pub cover_png: Option<Vec<u8>>,
    pub current_section: usize,
    pub total_sections: usize,
    pub current_chunk: usize,
    pub total_chunks_in_section: usize,
    pub last_opened_epoch_secs: u64,
}

impl LibraryEntry {
    pub fn progress_fraction(&self) -> f32 {
        if self.total_sections == 0 {
            return 0.0;
        }
        let section_base = self.current_section as f32 / self.total_sections as f32;
        let intra = if self.total_chunks_in_section > 0 {
            (self.current_chunk as f32 / self.total_chunks_in_section as f32)
                / self.total_sections as f32
        } else {
            0.0
        };
        (section_base + intra).clamp(0.0, 1.0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BookmarkEntry {
    pub id: String,
    pub document_id: String,
    pub section_index: usize,
    pub section_title: String,
    pub chunk_index: usize,
    pub excerpt: String,
    pub created_epoch_secs: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SearchHit {
    pub section_index: usize,
    pub section_title: String,
    pub chunk_index: usize,
    pub snippet: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VoiceOption {
    pub id: String,
    pub name: String,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ModelCatalogEntry {
    pub id: String,
    pub name: String,
    pub family: String,
    pub size_mb: u32,
    pub installed: bool,
    pub active: bool,
    pub download_progress: Option<f32>,
    #[serde(default)]
    pub run_score: u8,
    #[serde(default)]
    pub run_fit: String,
    #[serde(default)]
    pub release_date: String,
}

/// Sort catalog entries with **downloaded (`installed == true`) models first** (active first
/// among downloaded), then by highest hardware `run_score`, then alphabetically by name.
pub fn sort_model_catalog_downloaded_first(entries: &mut [ModelCatalogEntry]) {
    entries.sort_by(|a, b| {
        b.installed
            .cmp(&a.installed)
            .then_with(|| (b.installed && b.active).cmp(&(a.installed && a.active)))
            .then_with(|| {
                compare_catalog_entries(
                    a.installed,
                    a.run_score,
                    &a.name,
                    b.installed,
                    b.run_score,
                    &b.name,
                )
            })
    });
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ModelSettings {
    pub backend_url: String,
    pub model_id: String,
}

impl Default for ModelSettings {
    fn default() -> Self {
        Self {
            backend_url: String::new(),
            model_id: DEFAULT_SPEECH_MODEL_ID.to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EngineReadiness {
    pub ready: bool,
    pub stage_label: String,
    pub detail: String,
    pub active_model: String,
    pub compute_summary: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum CudaConnectStep {
    SshHandshake,
    VerifyingNvidiaGpu,
    StartingEphemeralServer,
    ForwardingLoopbackTunnel,
}

impl CudaConnectStep {
    pub const ALL: [Self; 4] = [
        Self::SshHandshake,
        Self::VerifyingNvidiaGpu,
        Self::StartingEphemeralServer,
        Self::ForwardingLoopbackTunnel,
    ];

    pub fn number(self) -> u8 {
        match self {
            Self::SshHandshake => 1,
            Self::VerifyingNvidiaGpu => 2,
            Self::StartingEphemeralServer => 3,
            Self::ForwardingLoopbackTunnel => 4,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::SshHandshake => "1. SSH Handshake",
            Self::VerifyingNvidiaGpu => "2. Verifying NVIDIA CUDA GPU",
            Self::StartingEphemeralServer => "3. Starting Ephemeral Remote Server",
            Self::ForwardingLoopbackTunnel => "4. Forwarding Encrypted Loopback Tunnel",
        }
    }

    pub fn next(self) -> Option<Self> {
        match self {
            Self::SshHandshake => Some(Self::VerifyingNvidiaGpu),
            Self::VerifyingNvidiaGpu => Some(Self::StartingEphemeralServer),
            Self::StartingEphemeralServer => Some(Self::ForwardingLoopbackTunnel),
            Self::ForwardingLoopbackTunnel => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ComputeMode {
    LocalHardware {
        summary: String,
    },
    ConnectingRemote {
        target: String,
        step: CudaConnectStep,
        is_direct_url: bool,
    },
    ConnectedCudaSsh {
        target: String,
        gpu_name: String,
        tunnel_url: String,
    },
    ConnectedRemoteUrl {
        url: String,
        gpu_name: String,
    },
    ConnectionFailed {
        target: String,
        error: String,
    },
}

impl ComputeMode {
    pub fn default_local() -> Self {
        let summary = if cfg!(target_os = "macos") {
            "Mac Hardware • Metal".to_string()
        } else {
            "Local Hardware • CPU / Vulkan".to_string()
        };
        Self::LocalHardware { summary }
    }

    pub fn header_badge(&self) -> String {
        match self {
            Self::LocalHardware { summary } => format!("Compute: {summary}"),
            Self::ConnectingRemote { step, .. } => format!("Compute: {}", step.label()),
            Self::ConnectedCudaSsh { gpu_name, .. } => format!("CUDA SSH • {gpu_name}"),
            Self::ConnectedRemoteUrl { gpu_name, .. } => format!("CUDA URL • {gpu_name}"),
            Self::ConnectionFailed { .. } => "Compute: Connection Error".to_string(),
        }
    }

    pub fn is_remote_ssh_connected(&self) -> bool {
        matches!(self, Self::ConnectedCudaSsh { .. })
    }

    pub fn is_connecting(&self) -> bool {
        matches!(self, Self::ConnectingRemote { .. })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum PlaybackStatus {
    #[default]
    Stopped,
    Buffering,
    Speaking,
    Paused,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlaybackSnapshot {
    pub status: PlaybackStatus,
    pub section_index: usize,
    pub chunk_index: usize,
    pub speed: f32,
    pub volume: f32,
    pub muted: bool,
    pub active_voice_id: String,
}

impl Default for PlaybackSnapshot {
    fn default() -> Self {
        Self {
            status: PlaybackStatus::Stopped,
            section_index: 0,
            chunk_index: 0,
            speed: 1.0,
            volume: 0.88,
            muted: false,
            active_voice_id: "easton".to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WavExportProgress {
    pub target_path: PathBuf,
    pub done_chunks: usize,
    pub total_chunks: usize,
    pub finished: bool,
    pub error: Option<String>,
}

/// Clean adapter contract between the GPUI desktop shell (`phonon-gpui`) and
/// the embedded document/TTS engine (`phonon-engine`) + remote CUDA SSH tunnel (`phonon-cuda-ssh`).
pub trait ReaderBackendHandle: Send + Sync + 'static {
    fn engine_readiness(&self) -> EngineReadiness;

    fn list_library(&self) -> Vec<LibraryEntry>;
    fn remove_library_entry(&self, document_id: &str) -> Result<()>;

    fn open_document(&self, path: &Path) -> Result<LoadedDocument>;
    fn load_demo_document(&self, format: DocumentFormat) -> Result<LoadedDocument>;
    fn save_reading_progress(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
    ) -> Result<()>;

    fn list_bookmarks(&self, document_id: &str) -> Vec<BookmarkEntry>;
    fn toggle_bookmark(
        &self,
        document_id: &str,
        section_index: usize,
        section_title: &str,
        chunk_index: usize,
        excerpt: &str,
    ) -> Result<bool>;
    fn remove_bookmark(&self, document_id: &str, bookmark_id: &str) -> Result<()>;

    fn search_document(&self, document_id: &str, query: &str) -> Vec<SearchHit>;
    fn run_offline_ocr(&self, document_id: &str, section_index: usize) -> Result<DocumentSection>;

    fn list_voices(&self) -> Vec<VoiceOption>;
    fn playback_snapshot(&self) -> PlaybackSnapshot;
    fn start_playback(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
        text: &str,
    ) -> Result<PlaybackSnapshot>;
    fn pause_playback(&self) -> Result<PlaybackSnapshot>;
    fn resume_playback(&self) -> Result<PlaybackSnapshot>;
    fn stop_playback(&self) -> Result<PlaybackSnapshot>;
    fn set_playback_speed(&self, speed: f32) -> Result<PlaybackSnapshot>;
    fn set_playback_volume(&self, volume: f32, muted: bool) -> Result<PlaybackSnapshot>;
    fn set_voice(&self, voice_id: &str) -> Result<PlaybackSnapshot>;
    fn poll_sentence_finished(&self) -> bool;

    fn model_settings(&self) -> ModelSettings;
    fn apply_model_settings(&self, settings: ModelSettings) -> Result<ModelSettings>;
    fn reset_model_to_local_default(&self) -> Result<ModelSettings>;
    fn list_server_models(&self, backend_url: &str) -> Result<Vec<ModelCatalogEntry>>;
    fn install_or_select_model(&self, model_id: &str) -> Result<ModelCatalogEntry>;

    fn compute_mode(&self) -> ComputeMode;
    fn select_local_hardware(&self) -> Result<ComputeMode>;
    fn begin_remote_cuda_connect(&self, target: &str) -> Result<ComputeMode>;
    fn advance_remote_cuda_connect(&self) -> Result<ComputeMode>;
    fn disconnect_and_cleanup_remote_cuda(&self) -> Result<ComputeMode>;
    fn is_cuda_prompt_dismissed(&self) -> bool {
        false
    }
    fn set_cuda_prompt_dismissed(&self, _dismissed: bool) -> Result<()> {
        Ok(())
    }

    fn preferred_theme(&self) -> ReaderTheme {
        ReaderTheme::default()
    }
    fn set_preferred_theme(&self, _theme: ReaderTheme) -> Result<()> {
        Ok(())
    }
    fn preferred_font_size_pt(&self) -> u8 {
        DEFAULT_FONT_SIZE_PT
    }
    fn set_preferred_font_size_pt(&self, _size_pt: u8) -> Result<()> {
        Ok(())
    }

    fn start_wav_export(
        &self,
        document_id: &str,
        section: &DocumentSection,
        source_doc_path: &Path,
        target_wav_path: &Path,
    ) -> Result<WavExportProgress>;
    fn poll_wav_export(&self) -> Option<WavExportProgress>;

    fn shutdown_and_cleanup(&self) -> Result<()>;
    fn cleanup_invocation_count(&self) -> usize;
    fn remote_cleanup_count(&self) -> usize;
}

struct DemoState {
    documents: HashMap<String, LoadedDocument>,
    library: Vec<LibraryEntry>,
    bookmarks: HashMap<String, Vec<BookmarkEntry>>,
    voices: Vec<VoiceOption>,
    playback: PlaybackSnapshot,
    utterance_deadline: Option<Instant>,
    model_settings: ModelSettings,
    catalog: Vec<ModelCatalogEntry>,
    compute_mode: ComputeMode,
    cuda_prompt_dismissed: bool,
    preferred_theme: ReaderTheme,
    preferred_font_size_pt: u8,
    wav_export: Option<WavExportProgress>,
    write_wav_to_disk: bool,
    next_id_counter: u64,
}

/// Complete standalone in-process implementation of `ReaderBackendHandle` so
/// `phonon-gpui` compiles, runs interactively, and passes 100% of integration/unit
/// tests standalone before or alongside `phonon-engine` + `phonon-cuda-ssh`.
pub struct StandaloneDemoBackend {
    state: Mutex<DemoState>,
    shutdown_cleanups: AtomicUsize,
    remote_cleanups: AtomicUsize,
}

impl Default for StandaloneDemoBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl StandaloneDemoBackend {
    pub fn new() -> Self {
        let epub_demo = build_demo_epub();
        let pdf_demo = build_demo_pdf();

        let library = vec![
            make_library_entry(&epub_demo, 0, 1, now_epoch_secs()),
            make_library_entry(&pdf_demo, 1, 0, now_epoch_secs().saturating_sub(3600)),
        ];

        let mut documents = HashMap::new();
        documents.insert(epub_demo.id.clone(), epub_demo);
        documents.insert(pdf_demo.id.clone(), pdf_demo);

        let voices = vec![
            VoiceOption {
                id: "easton".to_string(),
                name: "Easton".to_string(),
                description: "Warm editorial narrator (24 kHz)".to_string(),
            },
            VoiceOption {
                id: "claire".to_string(),
                name: "Claire".to_string(),
                description: "Crisp studio technical voice".to_string(),
            },
            VoiceOption {
                id: "marcus".to_string(),
                name: "Marcus".to_string(),
                description: "Deep baritone long-form book voice".to_string(),
            },
        ];

        let hw = HardwareScoringTarget::detect_local();
        let make_demo_entry =
            |id: &str, name: &str, family: &str, size_mb: u32, installed: bool, active: bool| {
                let a = assess_catalog_model(
                    id,
                    name,
                    Some(u64::from(size_mb) * 1_048_576),
                    &hw,
                );
                ModelCatalogEntry {
                    id: id.to_string(),
                    name: name.to_string(),
                    family: family.to_string(),
                    size_mb: a.size_mb,
                    installed,
                    active,
                    download_progress: installed.then_some(1.0),
                    run_score: a.run_score,
                    run_fit: a.run_fit,
                    release_date: a.release_date,
                }
            };
        let mut catalog = vec![
            make_demo_entry(
                DEFAULT_SPEECH_MODEL_ID,
                "Phonon 31M English (q8)",
                "Gradium Phonon",
                65,
                true,
                true,
            ),
            make_demo_entry(
                "audio-cpp/kokoro-82m-gguf",
                "Kokoro 82M Multi-Voice GGUF",
                "Kokoro TTS",
                168,
                true,
                false,
            ),
            make_demo_entry(
                "facebook/mms-tts-eng",
                "Meta MMS-TTS English",
                "Transformers VITS",
                142,
                false,
                false,
            ),
            make_demo_entry(
                "audio-cpp/orpheus-150m-en-q8",
                "Orpheus 150M Expressive (q8)",
                "audio.cpp v0.9.8",
                210,
                false,
                false,
            ),
        ];
        sort_model_catalog_downloaded_first(&mut catalog);

        Self {
            state: Mutex::new(DemoState {
                documents,
                library,
                bookmarks: HashMap::new(),
                voices,
                playback: PlaybackSnapshot::default(),
                utterance_deadline: None,
                model_settings: ModelSettings::default(),
                catalog,
                compute_mode: ComputeMode::default_local(),
                cuda_prompt_dismissed: false,
                preferred_theme: ReaderTheme::default(),
                preferred_font_size_pt: DEFAULT_FONT_SIZE_PT,
                wav_export: None,
                write_wav_to_disk: true,
                next_id_counter: 100,
            }),
            shutdown_cleanups: AtomicUsize::new(0),
            remote_cleanups: AtomicUsize::new(0),
        }
    }
}

impl ReaderBackendHandle for StandaloneDemoBackend {
    fn engine_readiness(&self) -> EngineReadiness {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        EngineReadiness {
            ready: true,
            stage_label: "Embedded Phonon Engine Ready".to_string(),
            detail: "24 kHz pitch-preserving synthesis • offline OCR active".to_string(),
            active_model: guard.model_settings.model_id.clone(),
            compute_summary: guard.compute_mode.header_badge(),
        }
    }

    fn list_library(&self) -> Vec<LibraryEntry> {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.library.clone()
    }

    fn remove_library_entry(&self, document_id: &str) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.library.retain(|item| item.id != document_id);
        Ok(())
    }

    fn open_document(&self, path: &Path) -> Result<LoadedDocument> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");

        if let Some(existing) = guard
            .documents
            .values()
            .find(|doc| doc.path == path)
            .cloned()
        {
            let (resume_sec, resume_chunk) = guard
                .library
                .iter()
                .find(|entry| entry.id == existing.id)
                .map(|entry| (entry.current_section, entry.current_chunk))
                .unwrap_or((existing.initial_section, existing.initial_chunk));
            let mut doc = existing;
            doc.initial_section = resume_sec.min(doc.sections.len().saturating_sub(1));
            doc.initial_chunk = resume_chunk;
            upsert_library_entry(&mut guard.library, &doc, doc.initial_section, doc.initial_chunk);
            return Ok(doc);
        }

        let doc = build_document_from_path(path)?;
        upsert_library_entry(&mut guard.library, &doc, doc.initial_section, doc.initial_chunk);
        guard.documents.insert(doc.id.clone(), doc.clone());
        Ok(doc)
    }

    fn load_demo_document(&self, format: DocumentFormat) -> Result<LoadedDocument> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let id = match format {
            DocumentFormat::Epub => "demo-epub-acoustics",
            DocumentFormat::Pdf => "demo-pdf-neural-audio",
        };
        let mut doc = guard
            .documents
            .get(id)
            .cloned()
            .ok_or_else(|| anyhow!("demo document {id} missing"))?;
        if let Some(entry) = guard.library.iter().find(|e| e.id == id) {
            doc.initial_section = entry.current_section.min(doc.sections.len().saturating_sub(1));
            doc.initial_chunk = entry.current_chunk;
        }
        upsert_library_entry(&mut guard.library, &doc, doc.initial_section, doc.initial_chunk);
        Ok(doc)
    }

    fn save_reading_progress(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
    ) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if let Some(doc) = guard.documents.get_mut(document_id) {
            doc.initial_section = section_index.min(doc.sections.len().saturating_sub(1));
            doc.initial_chunk = chunk_index;
            let doc_clone = doc.clone();
            upsert_library_entry(&mut guard.library, &doc_clone, section_index, chunk_index);
        }
        Ok(())
    }

    fn list_bookmarks(&self, document_id: &str) -> Vec<BookmarkEntry> {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard
            .bookmarks
            .get(document_id)
            .cloned()
            .unwrap_or_default()
    }

    fn toggle_bookmark(
        &self,
        document_id: &str,
        section_index: usize,
        section_title: &str,
        chunk_index: usize,
        excerpt: &str,
    ) -> Result<bool> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.next_id_counter += 1;
        let next_id = guard.next_id_counter;
        let entries = guard.bookmarks.entry(document_id.to_string()).or_default();
        if let Some(pos) = entries
            .iter()
            .position(|b| b.section_index == section_index && b.chunk_index == chunk_index)
        {
            entries.remove(pos);
            return Ok(false);
        }

        entries.push(BookmarkEntry {
            id: format!("bm-{next_id}"),
            document_id: document_id.to_string(),
            section_index,
            section_title: section_title.to_string(),
            chunk_index,
            excerpt: excerpt.chars().take(160).collect(),
            created_epoch_secs: now_epoch_secs(),
        });
        Ok(true)
    }

    fn remove_bookmark(&self, document_id: &str, bookmark_id: &str) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if let Some(entries) = guard.bookmarks.get_mut(document_id) {
            entries.retain(|b| b.id != bookmark_id);
        }
        Ok(())
    }

    fn search_document(&self, document_id: &str, query: &str) -> Vec<SearchHit> {
        let needle = query.trim().to_lowercase();
        if needle.is_empty() {
            return Vec::new();
        }
        let guard = self.state.lock().expect("demo state mutex poisoned");
        let Some(doc) = guard.documents.get(document_id) else {
            return Vec::new();
        };

        let mut hits = Vec::new();
        for section in &doc.sections {
            for chunk in section.all_chunks() {
                if chunk.text.to_lowercase().contains(&needle) {
                    hits.push(SearchHit {
                        section_index: section.index,
                        section_title: section.title.clone(),
                        chunk_index: chunk.chunk_index,
                        snippet: chunk.text.clone(),
                    });
                }
            }
        }
        hits
    }

    fn run_offline_ocr(&self, document_id: &str, section_index: usize) -> Result<DocumentSection> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let doc = guard
            .documents
            .get_mut(document_id)
            .ok_or_else(|| anyhow!("unknown document {document_id}"))?;
        let section = doc
            .sections
            .get_mut(section_index)
            .ok_or_else(|| anyhow!("section {section_index} out of bounds"))?;

        if !section.ocr_applied {
            let base_idx = section.total_chunks();
            section.ocr_applied = true;
            section.needs_ocr = false;
            section.blocks.push(SectionBlock {
                kind: BlockKind::Ocr,
                chunks: vec![
                    SpeechChunk {
                        chunk_index: base_idx,
                        text: "Offline OCR recovered figure plate: Acoustic token latency remains sub-18 milliseconds across streaming chapter boundaries.".to_string(),
                    },
                    SpeechChunk {
                        chunk_index: base_idx + 1,
                        text: "Scanned margin annotation: Pitch-preserving time-scale modification maintains natural prosody from 0.50x up to 2.00x playback speed.".to_string(),
                    },
                ],
            });
        }
        let updated = section.clone();
        let doc_clone = doc.clone();
        upsert_library_entry(&mut guard.library, &doc_clone, section_index, 0);
        Ok(updated)
    }

    fn list_voices(&self) -> Vec<VoiceOption> {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.voices.clone()
    }

    fn playback_snapshot(&self) -> PlaybackSnapshot {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.clone()
    }

    fn start_playback(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
        text: &str,
    ) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.status = PlaybackStatus::Speaking;
        guard.playback.section_index = section_index;
        guard.playback.chunk_index = chunk_index;

        let word_count = text.split_whitespace().count().max(4) as f32;
        let secs = ((word_count / 3.1) / guard.playback.speed.max(0.5)).clamp(1.2, 7.5);
        guard.utterance_deadline = Some(Instant::now() + Duration::from_secs_f32(secs));

        if let Some(doc) = guard.documents.get(document_id).cloned() {
            upsert_library_entry(&mut guard.library, &doc, section_index, chunk_index);
        }
        Ok(guard.playback.clone())
    }

    fn pause_playback(&self) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if guard.playback.status == PlaybackStatus::Speaking
            || guard.playback.status == PlaybackStatus::Buffering
        {
            guard.playback.status = PlaybackStatus::Paused;
            guard.utterance_deadline = None;
        }
        Ok(guard.playback.clone())
    }

    fn resume_playback(&self) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.status = PlaybackStatus::Speaking;
        guard.utterance_deadline = Some(Instant::now() + Duration::from_millis(2200));
        Ok(guard.playback.clone())
    }

    fn stop_playback(&self) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.status = PlaybackStatus::Stopped;
        guard.utterance_deadline = None;
        Ok(guard.playback.clone())
    }

    fn set_playback_speed(&self, speed: f32) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.speed = speed.clamp(0.50, 2.00);
        Ok(guard.playback.clone())
    }

    fn set_playback_volume(&self, volume: f32, muted: bool) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.volume = volume.clamp(0.0, 1.0);
        guard.playback.muted = muted;
        Ok(guard.playback.clone())
    }

    fn set_voice(&self, voice_id: &str) -> Result<PlaybackSnapshot> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if guard.voices.iter().any(|v| v.id == voice_id) {
            guard.playback.active_voice_id = voice_id.to_string();
        }
        Ok(guard.playback.clone())
    }

    fn poll_sentence_finished(&self) -> bool {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if guard.playback.status != PlaybackStatus::Speaking {
            return false;
        }
        if let Some(deadline) = guard.utterance_deadline
            && Instant::now() >= deadline
        {
            guard.utterance_deadline = None;
            return true;
        }
        false
    }

    fn model_settings(&self) -> ModelSettings {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.model_settings.clone()
    }

    fn apply_model_settings(&self, mut settings: ModelSettings) -> Result<ModelSettings> {
        settings.backend_url = settings.backend_url.trim().to_string();
        settings.model_id = settings.model_id.trim().to_string();
        if settings.model_id.is_empty() {
            settings.model_id = DEFAULT_SPEECH_MODEL_ID.to_string();
        }

        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        for item in &mut guard.catalog {
            item.active = item.id == settings.model_id;
            if item.active {
                item.installed = true;
            }
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        guard.model_settings = settings.clone();
        Ok(settings)
    }

    fn reset_model_to_local_default(&self) -> Result<ModelSettings> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let defaults = ModelSettings::default();
        for item in &mut guard.catalog {
            item.active = item.id == defaults.model_id;
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        guard.model_settings = defaults.clone();
        Ok(defaults)
    }

    fn list_server_models(&self, backend_url: &str) -> Result<Vec<ModelCatalogEntry>> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if !backend_url.trim().is_empty() {
            guard.model_settings.backend_url = backend_url.trim().to_string();
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        Ok(guard.catalog.clone())
    }

    fn install_or_select_model(&self, model_id: &str) -> Result<ModelCatalogEntry> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let mut selected = None;
        for entry in &mut guard.catalog {
            if entry.id == model_id {
                entry.installed = true;
                entry.active = true;
                entry.download_progress = Some(1.0);
                selected = Some(entry.clone());
            } else {
                entry.active = false;
            }
        }
        if let Some(found) = selected {
            guard.model_settings.model_id = found.id.clone();
            sort_model_catalog_downloaded_first(&mut guard.catalog);
            Ok(found)
        } else {
            let a = assess_catalog_model(
                model_id,
                model_id,
                None,
                &HardwareScoringTarget::detect_local(),
            );
            let custom = ModelCatalogEntry {
                id: model_id.to_string(),
                name: model_id.to_string(),
                family: "Hugging Face TTS".to_string(),
                size_mb: a.size_mb,
                installed: true,
                active: true,
                download_progress: Some(1.0),
                run_score: a.run_score,
                run_fit: a.run_fit,
                release_date: a.release_date,
            };
            guard.model_settings.model_id = model_id.to_string();
            guard.catalog.push(custom.clone());
            sort_model_catalog_downloaded_first(&mut guard.catalog);
            Ok(custom)
        }
    }

    fn compute_mode(&self) -> ComputeMode {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.compute_mode.clone()
    }

    fn select_local_hardware(&self) -> Result<ComputeMode> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if guard.compute_mode.is_remote_ssh_connected() {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
        }
        let mode = ComputeMode::default_local();
        guard.compute_mode = mode.clone();
        guard.cuda_prompt_dismissed = true;
        Ok(mode)
    }

    fn begin_remote_cuda_connect(&self, target: &str) -> Result<ComputeMode> {
        let trimmed = target.trim();
        if trimmed.is_empty() {
            bail!("Please enter an SSH host (e.g. user@gpu-host) or http(s):// speech server URL.");
        }

        let is_direct_url = trimmed.starts_with("http://") || trimmed.starts_with("https://");
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let mode = ComputeMode::ConnectingRemote {
            target: trimmed.to_string(),
            step: CudaConnectStep::SshHandshake,
            is_direct_url,
        };
        guard.compute_mode = mode.clone();
        Ok(mode)
    }

    fn advance_remote_cuda_connect(&self) -> Result<ComputeMode> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let next_mode = match guard.compute_mode.clone() {
            ComputeMode::ConnectingRemote {
                target,
                step,
                is_direct_url,
            } => {
                if let Some(next_step) = step.next() {
                    ComputeMode::ConnectingRemote {
                        target,
                        step: next_step,
                        is_direct_url,
                    }
                } else if is_direct_url {
                    guard.model_settings.backend_url = target.clone();
                    guard.cuda_prompt_dismissed = true;
                    ComputeMode::ConnectedRemoteUrl {
                        url: target,
                        gpu_name: "NVIDIA RTX 4090 (24 GB CUDA)".to_string(),
                    }
                } else {
                    let tunnel_url = "http://127.0.0.1:18765".to_string();
                    guard.model_settings.backend_url = tunnel_url.clone();
                    guard.cuda_prompt_dismissed = true;
                    ComputeMode::ConnectedCudaSsh {
                        target,
                        gpu_name: "NVIDIA RTX 4090 (24 GB CUDA)".to_string(),
                        tunnel_url,
                    }
                }
            }
            other => other,
        };
        guard.compute_mode = next_mode.clone();
        Ok(next_mode)
    }

    fn disconnect_and_cleanup_remote_cuda(&self) -> Result<ComputeMode> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        if matches!(
            guard.compute_mode,
            ComputeMode::ConnectedCudaSsh { .. }
                | ComputeMode::ConnectingRemote { .. }
                | ComputeMode::ConnectedRemoteUrl { .. }
        ) {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
        }
        if guard.model_settings.backend_url == "http://127.0.0.1:18765" {
            guard.model_settings.backend_url.clear();
        }
        let local = ComputeMode::default_local();
        guard.compute_mode = local.clone();
        guard.cuda_prompt_dismissed = true;
        Ok(local)
    }

    fn is_cuda_prompt_dismissed(&self) -> bool {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.cuda_prompt_dismissed
    }

    fn set_cuda_prompt_dismissed(&self, dismissed: bool) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.cuda_prompt_dismissed = dismissed;
        Ok(())
    }

    fn preferred_theme(&self) -> ReaderTheme {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.preferred_theme
    }

    fn set_preferred_theme(&self, theme: ReaderTheme) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.preferred_theme = theme;
        Ok(())
    }

    fn preferred_font_size_pt(&self) -> u8 {
        let guard = self.state.lock().expect("demo state mutex poisoned");
        guard.preferred_font_size_pt
    }

    fn set_preferred_font_size_pt(&self, size_pt: u8) -> Result<()> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.preferred_font_size_pt = clamp_font_size(i32::from(size_pt));
        Ok(())
    }

    fn start_wav_export(
        &self,
        _document_id: &str,
        section: &DocumentSection,
        source_doc_path: &Path,
        target_wav_path: &Path,
    ) -> Result<WavExportProgress> {
        if paths_refer_to_same_file(source_doc_path, target_wav_path) {
            bail!(
                "Refusing to overwrite source document {} with WAV export.",
                source_doc_path.display()
            );
        }

        let total_chunks = section.total_chunks().max(1);
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let progress = WavExportProgress {
            target_path: target_wav_path.to_path_buf(),
            done_chunks: 0,
            total_chunks,
            finished: false,
            error: None,
        };
        guard.wav_export = Some(progress.clone());
        Ok(progress)
    }

    fn poll_wav_export(&self) -> Option<WavExportProgress> {
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        let write_wav = guard.write_wav_to_disk;
        let progress = guard.wav_export.as_mut()?;
        if !progress.finished {
            progress.done_chunks = (progress.done_chunks + 1).min(progress.total_chunks);
            if progress.done_chunks >= progress.total_chunks {
                progress.finished = true;
                if write_wav
                    && let Some(parent) = progress.target_path.parent()
                    && parent.exists()
                    && let Err(err) = write_silent_24khz_wav(&progress.target_path, 4800)
                {
                    progress.error = Some(err.to_string());
                }
            }
        }
        Some(progress.clone())
    }

    fn shutdown_and_cleanup(&self) -> Result<()> {
        self.shutdown_cleanups.fetch_add(1, Ordering::SeqCst);
        let mut guard = self.state.lock().expect("demo state mutex poisoned");
        guard.playback.status = PlaybackStatus::Stopped;
        guard.utterance_deadline = None;
        if matches!(
            guard.compute_mode,
            ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectingRemote { .. }
        ) {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
            guard.compute_mode = ComputeMode::default_local();
        }
        Ok(())
    }

    fn cleanup_invocation_count(&self) -> usize {
        self.shutdown_cleanups.load(Ordering::SeqCst)
    }

    fn remote_cleanup_count(&self) -> usize {
        self.remote_cleanups.load(Ordering::SeqCst)
    }
}

fn paths_refer_to_same_file(a: &Path, b: &Path) -> bool {
    if a == b {
        return true;
    }
    match (fs::canonicalize(a), fs::canonicalize(b)) {
        (Ok(ca), Ok(cb)) => ca == cb,
        _ => false,
    }
}

fn write_silent_24khz_wav(path: &Path, sample_count: usize) -> Result<()> {
    let sample_rate: u32 = 24_000;
    let num_channels: u16 = 1;
    let bits_per_sample: u16 = 16;
    let byte_rate = sample_rate * u32::from(num_channels) * u32::from(bits_per_sample / 8);
    let block_align = num_channels * (bits_per_sample / 8);
    let data_bytes = (sample_count * 2) as u32;
    let riff_size = 36 + data_bytes;

    let mut bytes = Vec::with_capacity(44 + data_bytes as usize);
    bytes.extend_from_slice(b"RIFF");
    bytes.extend_from_slice(&riff_size.to_le_bytes());
    bytes.extend_from_slice(b"WAVEfmt ");
    bytes.extend_from_slice(&16_u32.to_le_bytes());
    bytes.extend_from_slice(&1_u16.to_le_bytes());
    bytes.extend_from_slice(&num_channels.to_le_bytes());
    bytes.extend_from_slice(&sample_rate.to_le_bytes());
    bytes.extend_from_slice(&byte_rate.to_le_bytes());
    bytes.extend_from_slice(&block_align.to_le_bytes());
    bytes.extend_from_slice(&bits_per_sample.to_le_bytes());
    bytes.extend_from_slice(b"data");
    bytes.extend_from_slice(&data_bytes.to_le_bytes());
    bytes.resize(44 + data_bytes as usize, 0);

    fs::write(path, bytes).with_context(|| format!("failed writing WAV to {}", path.display()))
}

fn upsert_library_entry(
    library: &mut Vec<LibraryEntry>,
    doc: &LoadedDocument,
    section_index: usize,
    chunk_index: usize,
) {
    let entry = make_library_entry(doc, section_index, chunk_index, now_epoch_secs());
    library.retain(|item| item.id != doc.id);
    library.insert(0, entry);
    if library.len() > MAX_RECENT_LIBRARY_BOOKS {
        library.truncate(MAX_RECENT_LIBRARY_BOOKS);
    }
}

fn make_library_entry(
    doc: &LoadedDocument,
    section_index: usize,
    chunk_index: usize,
    timestamp: u64,
) -> LibraryEntry {
    let clamped_sec = section_index.min(doc.sections.len().saturating_sub(1));
    let total_chunks = doc
        .sections
        .get(clamped_sec)
        .map(DocumentSection::total_chunks)
        .unwrap_or(1);
    LibraryEntry {
        id: doc.id.clone(),
        path: doc.path.clone(),
        format: doc.format,
        title: doc.title.clone(),
        author: doc.author.clone(),
        cover_png: doc.cover_png.clone(),
        current_section: clamped_sec,
        total_sections: doc.sections.len(),
        current_chunk: chunk_index.min(total_chunks.saturating_sub(1)),
        total_chunks_in_section: total_chunks,
        last_opened_epoch_secs: timestamp,
    }
}

fn now_epoch_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(1_765_000_000)
}

fn build_document_from_path(path: &Path) -> Result<LoadedDocument> {
    let format = DocumentFormat::from_path(path);
    let stem = path
        .file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or("Untitled Document")
        .replace(['_', '-'], " ");

    let id = format!("doc-{}", path.to_string_lossy());
    let cover_png = Some(synthesize_seeded_cover_png(
        160,
        224,
        &stem,
        "Local Library Document",
    ));

    // If the file is UTF-8 plain text (or small readable file), split sentences directly;
    // otherwise synthesize structured preview sections until `phonon-engine` is attached.
    let extracted_paragraphs: Vec<String> = fs::read_to_string(path)
        .ok()
        .map(|raw| {
            raw.split("\n\n")
                .map(str::trim)
                .filter(|p| !p.is_empty())
                .take(12)
                .map(ToOwned::to_owned)
                .collect()
        })
        .filter(|v: &Vec<String>| !v.is_empty())
        .unwrap_or_else(|| {
            vec![
                format!(
                    "{stem} opened in Phonon Reader with GPU-accelerated typography and sentence-level speech synchronization."
                ),
                "Click any sentence in this section to jump narration directly to that passage, or press Space to toggle playback.".to_string(),
                "Bookmarks, full-text search across chapters and pages, WAV audio export, and offline scanned-page OCR run natively inside the desktop workspace.".to_string(),
            ]
        });

    let mut chunk_idx = 0_usize;
    let mut blocks = vec![SectionBlock {
        kind: BlockKind::Heading { level: 1 },
        chunks: vec![SpeechChunk {
            chunk_index: {
                let c = chunk_idx;
                chunk_idx += 1;
                c
            },
            text: stem.clone(),
        }],
    }];

    for para in extracted_paragraphs {
        let sentences: Vec<SpeechChunk> = split_into_sentences(&para)
            .into_iter()
            .map(|sentence| {
                let idx = chunk_idx;
                chunk_idx += 1;
                SpeechChunk {
                    chunk_index: idx,
                    text: sentence,
                }
            })
            .collect();
        if !sentences.is_empty() {
            blocks.push(SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: sentences,
            });
        }
    }

    let section = DocumentSection {
        index: 0,
        title: match format {
            DocumentFormat::Epub => format!("Chapter 1 — {stem}"),
            DocumentFormat::Pdf => format!("Page 1 — {stem}"),
        },
        blocks,
        needs_ocr: format == DocumentFormat::Pdf,
        ocr_applied: false,
        page_png: (format == DocumentFormat::Pdf)
            .then(|| synthesize_pdf_page_png(480, 660, 1, false)),
    };

    Ok(LoadedDocument {
        id,
        path: path.to_path_buf(),
        format,
        title: stem.clone(),
        author: "Local Library Document".to_string(),
        publisher: Some("Phonon Offline Reader".to_string()),
        cover_png,
        toc: vec![TocItem {
            id: "toc-0".to_string(),
            title: section.title.clone(),
            section_index: 0,
            depth: 0,
        }],
        sections: vec![section],
        initial_section: 0,
        initial_chunk: 0,
    })
}

fn split_into_sentences(paragraph: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    for ch in paragraph.chars() {
        current.push(ch);
        if matches!(ch, '.' | '!' | '?') {
            let trimmed = current.trim();
            if !trimmed.is_empty() {
                out.push(trimmed.to_string());
            }
            current.clear();
        }
    }
    let tail = current.trim();
    if !tail.is_empty() {
        out.push(tail.to_string());
    }
    out
}

fn build_demo_epub() -> LoadedDocument {
    let ch1 = DocumentSection {
        index: 0,
        title: "1. The Architecture of Listening".to_string(),
        needs_ocr: false,
        ocr_applied: false,
        page_png: None,
        blocks: vec![
            SectionBlock {
                kind: BlockKind::Heading { level: 1 },
                chunks: vec![SpeechChunk {
                    chunk_index: 0,
                    text: "Chapter One: The Architecture of Listening".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: vec![
                    SpeechChunk {
                        chunk_index: 1,
                        text: "Reading with both eye and ear transforms dense prose into a living acoustic space.".to_string(),
                    },
                    SpeechChunk {
                        chunk_index: 2,
                        text: "Phonon aligns every synthesized sentence with crisp GPU-rendered typography so your focus never drifts.".to_string(),
                    },
                ],
            },
            SectionBlock {
                kind: BlockKind::Quote,
                chunks: vec![SpeechChunk {
                    chunk_index: 3,
                    text: "A well-paced voice reveals the hidden cadence that silent skimming leaves behind.".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::ListItem {
                    marker: "•".to_string(),
                },
                chunks: vec![SpeechChunk {
                    chunk_index: 4,
                    text: "Lookahead sentence prefetching eliminates pauses across paragraph and chapter transitions.".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Caption,
                chunks: vec![SpeechChunk {
                    chunk_index: 5,
                    text: "Figure 1.1 — 24 kHz mono acoustic waveform rendered with pitch-preserving time stretch.".to_string(),
                }],
            },
        ],
    };

    let ch2 = DocumentSection {
        index: 1,
        title: "2. Resonant Typography & Cadence".to_string(),
        needs_ocr: false,
        ocr_applied: false,
        page_png: None,
        blocks: vec![
            SectionBlock {
                kind: BlockKind::Heading { level: 1 },
                chunks: vec![SpeechChunk {
                    chunk_index: 0,
                    text: "Chapter Two: Resonant Typography and Cadence".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: vec![
                    SpeechChunk {
                        chunk_index: 1,
                        text: "Obsidian Dark, Editorial Light, and Warm Sepia palettes preserve WCAG contrast in every ambient lighting environment.".to_string(),
                    },
                    SpeechChunk {
                        chunk_index: 2,
                        text: "Click any sentence anywhere on the page to seek narration instantaneously.".to_string(),
                    },
                ],
            },
        ],
    };

    let ch3 = DocumentSection {
        index: 2,
        title: "2.1 Hybrid Local & Remote CUDA Acceleration".to_string(),
        needs_ocr: true,
        ocr_applied: false,
        page_png: None,
        blocks: vec![
            SectionBlock {
                kind: BlockKind::Heading { level: 2 },
                chunks: vec![SpeechChunk {
                    chunk_index: 0,
                    text: "Section 2.1: Hybrid Local and Remote CUDA Acceleration".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: vec![
                    SpeechChunk {
                        chunk_index: 1,
                        text: "When a remote NVIDIA workstation is reachable over SSH, Phonon tunnels inference privately over loopback and cleans up automatically on exit.".to_string(),
                    },
                    SpeechChunk {
                        chunk_index: 2,
                        text: "Without a remote GPU, narration runs 100% locally on your machine's native hardware.".to_string(),
                    },
                ],
            },
        ],
    };

    LoadedDocument {
        id: "demo-epub-acoustics".to_string(),
        path: PathBuf::from("/library/Architecture-of-Listening.epub"),
        format: DocumentFormat::Epub,
        title: "The Architecture of Listening".to_string(),
        author: "Elena Vance".to_string(),
        publisher: Some("Meridian Acoustic Press".to_string()),
        cover_png: Some(synthesize_seeded_cover_png(
            168,
            232,
            "The Architecture of Listening",
            "Elena Vance",
        )),
        toc: vec![
            TocItem {
                id: "toc-ch1".to_string(),
                title: "1. The Architecture of Listening".to_string(),
                section_index: 0,
                depth: 0,
            },
            TocItem {
                id: "toc-ch2".to_string(),
                title: "2. Resonant Typography & Cadence".to_string(),
                section_index: 1,
                depth: 0,
            },
            TocItem {
                id: "toc-ch2-1".to_string(),
                title: "2.1 Hybrid Local & Remote CUDA".to_string(),
                section_index: 2,
                depth: 1,
            },
        ],
        sections: vec![ch1, ch2, ch3],
        initial_section: 0,
        initial_chunk: 1,
    }
}

fn build_demo_pdf() -> LoadedDocument {
    let p1 = DocumentSection {
        index: 0,
        title: "Page 1 — Neural Acoustic Codecs at 24 kHz".to_string(),
        needs_ocr: false,
        ocr_applied: false,
        page_png: Some(synthesize_pdf_page_png(480, 660, 1, false)),
        blocks: vec![
            SectionBlock {
                kind: BlockKind::Heading { level: 1 },
                chunks: vec![SpeechChunk {
                    chunk_index: 0,
                    text: "Neural Acoustic Codecs for Low-Latency Book Narration".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: vec![
                    SpeechChunk {
                        chunk_index: 1,
                        text: "Abstract: Compact quantized speech transformers achieve studio clarity within a 65 megabyte memory footprint.".to_string(),
                    },
                    SpeechChunk {
                        chunk_index: 2,
                        text: "Reflowed PDF paragraphs strip running headers and rejoin hyphenated line breaks automatically.".to_string(),
                    },
                ],
            },
        ],
    };

    let p2 = DocumentSection {
        index: 1,
        title: "Page 2 — Scanned Archival Plate (Needs OCR)".to_string(),
        needs_ocr: true,
        ocr_applied: false,
        page_png: Some(synthesize_pdf_page_png(480, 660, 2, true)),
        blocks: vec![
            SectionBlock {
                kind: BlockKind::Heading { level: 2 },
                chunks: vec![SpeechChunk {
                    chunk_index: 0,
                    text: "Page 2: Scanned Archival Plate".to_string(),
                }],
            },
            SectionBlock {
                kind: BlockKind::Caption,
                chunks: vec![SpeechChunk {
                    chunk_index: 1,
                    text: "This page contains a high-resolution scanned figure plate ready for one-click offline OCR.".to_string(),
                }],
            },
        ],
    };

    LoadedDocument {
        id: "demo-pdf-neural-audio".to_string(),
        path: PathBuf::from("/library/Neural-Acoustic-Codecs-24kHz.pdf"),
        format: DocumentFormat::Pdf,
        title: "Neural Acoustic Codecs at 24 kHz".to_string(),
        author: "Gradium Research Collective".to_string(),
        publisher: Some("Journal of Real-Time Speech Systems".to_string()),
        cover_png: Some(synthesize_seeded_cover_png(
            168,
            232,
            "Neural Acoustic Codecs at 24 kHz",
            "Gradium Research Collective",
        )),
        toc: vec![
            TocItem {
                id: "pdf-p1".to_string(),
                title: "Page 1 — Abstract & Reflow".to_string(),
                section_index: 0,
                depth: 0,
            },
            TocItem {
                id: "pdf-p2".to_string(),
                title: "Page 2 — Scanned Archival Plate".to_string(),
                section_index: 1,
                depth: 0,
            },
        ],
        sections: vec![p1, p2],
        initial_section: 1,
        initial_chunk: 0,
    }
}
