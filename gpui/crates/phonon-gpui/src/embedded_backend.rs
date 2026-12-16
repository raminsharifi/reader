use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;

use anyhow::{Context, Result, anyhow, bail};
use chrono::DateTime;
use phonon_cuda_ssh::{
    ComputeTarget, CudaBootstrapStage, CudaSshManager, CudaStatus, DEFAULT_AUDIO_CPP_PACKAGE,
    HardwareScoringTarget, SpeechRouter, assess_catalog_model,
};
use phonon_engine::{
    AudioPlayer, BlockKind as EngineBlockKind, DocumentFormat as EngineDocFormat,
    DocumentSection as EngineSection, EngineError, EngineService, LibraryStore, ParsedDocument,
    SAMPLE_RATE, TocEntry as EngineTocEntry, adjust_speed_wsola, decode_wav_to_pcm16_24k,
    encode_pcm_to_wav, safe_resolve_path,
};
use serde_json::{Value, json};

use crate::backend::{
    BlockKind, BookmarkEntry, ComputeMode, CudaConnectStep, DEFAULT_SPEECH_MODEL_ID,
    DocumentFormat, DocumentSection, EngineReadiness, LibraryEntry, LoadedDocument,
    ModelCatalogEntry, ModelSettings, PlaybackSnapshot, PlaybackStatus, ReaderBackendHandle,
    SearchHit, SectionBlock, SpeechChunk, TocItem, VoiceOption, WavExportProgress,
    sort_model_catalog_downloaded_first,
};
use crate::image_util::{synthesize_pdf_page_png, synthesize_seeded_cover_png};
use crate::theme::{ReaderTheme, clamp_font_size};
use crate::worker_runtime::strip_shorthand_ssh_prefix;

#[derive(Clone)]
struct TrackedDocument {
    engine_doc_id: i64,
    path: PathBuf,
    format: DocumentFormat,
    cover_png: Option<Vec<u8>>,
    section_chunk_counts: Vec<usize>,
    section_titles: Vec<String>,
}

struct EmbeddedState {
    next_engine_doc_id: i64,
    active_doc_key: Option<String>,
    docs: HashMap<String, TrackedDocument>,
    demo_dir: PathBuf,
    voices: Vec<VoiceOption>,
    playback: PlaybackSnapshot,
    utterance_generation: u64,
    utterance_audio_started: bool,
    model_settings: ModelSettings,
    local_speech_model: Option<Value>,
    catalog: Vec<ModelCatalogEntry>,
    compute_mode: ComputeMode,
    connect_generation: u64,
    shutting_down: bool,
    wav_export: Option<WavExportProgress>,
}

/// 100% in-process desktop reader backend powered by [`phonon_engine::EngineService`],
/// [`phonon_engine::AudioPlayer`], and [`phonon_cuda_ssh::SpeechRouter`].
pub struct EmbeddedPhononBackend {
    service: Arc<EngineService>,
    player: Arc<AudioPlayer>,
    router: Arc<SpeechRouter>,
    state: Arc<Mutex<EmbeddedState>>,
    shutdown_cleanups: Arc<AtomicUsize>,
    remote_cleanups: Arc<AtomicUsize>,
    cleaned_up_on_drop: AtomicBool,
}

impl EmbeddedPhononBackend {
    /// Construct the production in-process backend backed by `~/.document_reader/library.json`
    /// (or `PHONON_LIBRARY_PATH`), OS `AudioPlayer` (with headless fallback), and `SpeechRouter`.
    pub fn new_default() -> Result<Self> {
        let store = LibraryStore::new(None).context("Failed to initialize Phonon library store")?;
        let demo_dir = store
            .storage_path()
            .parent()
            .map(|p| p.join("demos"))
            .unwrap_or_else(|| std::env::temp_dir().join("phonon-reader-demos"));
        let service = Arc::new(EngineService::new(store));
        let player = Arc::new(AudioPlayer::new());
        let router = Arc::new(SpeechRouter::new());
        Ok(Self::with_components(service, player, router, demo_dir))
    }

    /// Construct an isolated `EmbeddedPhononBackend` backed by an explicit library file path.
    pub fn with_library_path(path: impl AsRef<Path>) -> Result<Self> {
        let path_ref = path.as_ref();
        let store = LibraryStore::open(path_ref)
            .with_context(|| format!("Failed to open library store at {}", path_ref.display()))?;
        let demo_dir = path_ref
            .parent()
            .map(|p| p.join("phonon-demos"))
            .unwrap_or_else(|| std::env::temp_dir().join("phonon-reader-demos"));
        let service = Arc::new(EngineService::new(store));
        let player = Arc::new(AudioPlayer::new_headless());
        let router = Arc::new(SpeechRouter::new());
        Ok(Self::with_components(service, player, router, demo_dir))
    }

    /// Construct an isolated `EmbeddedPhononBackend` from an existing [`EngineService`].
    pub fn with_engine(service: Arc<EngineService>) -> Self {
        let demo_dir = service
            .library()
            .storage_path()
            .parent()
            .map(|p| p.join("phonon-demos"))
            .unwrap_or_else(|| std::env::temp_dir().join("phonon-reader-demos"));
        let player = Arc::new(AudioPlayer::new_headless());
        let router = Arc::new(SpeechRouter::new());
        Self::with_components(service, player, router, demo_dir)
    }

    /// Construct an `EmbeddedPhononBackend` from pre-configured components (for hermetic tests
    /// injecting `fake-ssh` [`SpeechRouter`] and headless [`AudioPlayer`]).
    pub fn with_components(
        service: Arc<EngineService>,
        player: Arc<AudioPlayer>,
        router: Arc<SpeechRouter>,
        demo_dir: PathBuf,
    ) -> Self {
        let prefs = service.library().get_preferences();
        let speed = (prefs.speed as f32).clamp(0.50, 2.00);
        let volume = (prefs.volume as f32).clamp(0.0, 1.0);
        let muted = volume == 0.0;
        player.set_volume(if muted { 0.88 } else { volume });
        player.set_muted(muted);

        let mut backend_url = prefs.speech_backend.clone().unwrap_or_default();
        let saved_local_model = prefs.speech_model.as_ref().and_then(|v| {
            let obj = v.as_object()?;
            let has_path = obj
                .get("path")
                .and_then(Value::as_str)
                .is_some_and(|p| !p.trim().is_empty());
            let is_managed = obj.get("managed").and_then(Value::as_bool) == Some(true);
            (has_path && !is_managed).then(|| v.clone())
        });
        let mut model_id = prefs
            .speech_model
            .as_ref()
            .and_then(|v| v.get("repo"))
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(DEFAULT_SPEECH_MODEL_ID)
            .to_string();

        let local_summary = router.local_hardware().engine_label();

        let saved_cuda_mode = prefs
            .cuda_mode
            .as_deref()
            .map(str::trim)
            .unwrap_or("")
            .to_ascii_lowercase();
        let candidate_direct_url = if saved_cuda_mode == "direct_url" {
            prefs
                .cuda_address
                .as_deref()
                .map(str::trim)
                .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
                .or_else(|| {
                    prefs
                        .speech_backend
                        .as_deref()
                        .map(str::trim)
                        .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
                })
        } else if saved_cuda_mode.is_empty() {
            prefs
                .speech_backend
                .as_deref()
                .map(str::trim)
                .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
        } else {
            None
        };

        let (compute_mode, local_speech_model) = if let Some(raw_direct_url) = candidate_direct_url
            && let Ok(restored_url) = router.restore_direct_url_target(raw_direct_url)
        {
            backend_url = restored_url.clone();
            let gpu_name = prefs
                .extra
                .get("cuda_gpu_name")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or("Remote CUDA Speech Server")
                .to_string();
            (
                ComputeMode::ConnectedRemoteUrl {
                    url: restored_url,
                    gpu_name,
                },
                None,
            )
        } else {
            // Starting on local Mac/Linux hardware (an ephemeral SSH tunnel is not connected at launch):
            // drop any remote-only `audio.cpp` model descriptor so local Metal/MPS synthesis runs cleanly.
            backend_url.clear();
            if saved_local_model.is_none() {
                model_id = DEFAULT_SPEECH_MODEL_ID.to_string();
            }
            (
                ComputeMode::LocalHardware {
                    summary: local_summary,
                },
                saved_local_model,
            )
        };
        let (voices, active_voice_id) = voices_for_model(&model_id, &prefs.active_voice().to_ascii_lowercase());
        let catalog = default_model_catalog(&model_id);

        Self {
            service,
            player,
            router,
            state: Arc::new(Mutex::new(EmbeddedState {
                next_engine_doc_id: 1,
                active_doc_key: None,
                docs: HashMap::new(),
                demo_dir,
                voices,
                playback: PlaybackSnapshot {
                    status: PlaybackStatus::Stopped,
                    section_index: 0,
                    chunk_index: 0,
                    speed,
                    volume,
                    muted,
                    active_voice_id,
                },
                utterance_generation: 0,
                utterance_audio_started: false,
                model_settings: ModelSettings {
                    backend_url,
                    model_id,
                },
                local_speech_model,
                catalog,
                compute_mode,
                connect_generation: 0,
                shutting_down: false,
                wav_export: None,
            })),
            shutdown_cleanups: Arc::new(AtomicUsize::new(0)),
            remote_cleanups: Arc::new(AtomicUsize::new(0)),
            cleaned_up_on_drop: AtomicBool::new(false),
        }
    }

    pub fn service(&self) -> &Arc<EngineService> {
        &self.service
    }

    pub fn player(&self) -> &Arc<AudioPlayer> {
        &self.player
    }

    pub fn router(&self) -> &Arc<SpeechRouter> {
        &self.router
    }

    /// Return `true` if the user previously dismissed/answered the CUDA compute prompt in preferences.
    pub fn is_cuda_prompt_dismissed(&self) -> bool {
        let prefs = self.service.library().get_preferences();
        if let Some(dismissed) = prefs.cuda_prompt_dismissed {
            return dismissed;
        }
        let answered_mode = prefs
            .cuda_mode
            .as_deref()
            .map(str::trim)
            .is_some_and(|m| {
                m.eq_ignore_ascii_case("local")
                    || m.eq_ignore_ascii_case("cuda_ssh")
                    || m.eq_ignore_ascii_case("direct_url")
            });
        let has_saved_backend = prefs
            .speech_backend
            .as_deref()
            .map(str::trim)
            .is_some_and(|b| !b.is_empty());
        answered_mode || has_saved_backend
    }

    fn ensure_doc_active(&self, document_id: &str) -> Result<TrackedDocument> {
        let tracked = {
            let guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            if let Some(doc) = guard.docs.get(document_id) {
                let is_active = guard.active_doc_key.as_deref() == Some(document_id);
                (Some(doc.clone()), is_active)
            } else {
                (None, false)
            }
        };

        match tracked {
            (Some(doc), true) => Ok(doc),
            (Some(doc), false) => {
                self.service
                    .open_document(doc.engine_doc_id, &doc.path)
                    .with_context(|| {
                        format!("Failed re-activating document {}", doc.path.display())
                    })?;
                if let Ok(mut guard) = self.state.lock() {
                    guard.active_doc_key = Some(document_id.to_string());
                }
                Ok(doc)
            }
            (None, _) => {
                let candidate_path = Path::new(document_id);
                if candidate_path.is_file() {
                    let _ = self.open_document(candidate_path)?;
                    let guard = self
                        .state
                        .lock()
                        .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
                    guard
                        .docs
                        .get(document_id)
                        .or_else(|| {
                            let resolved = safe_resolve_path(candidate_path);
                            guard.docs.get(&resolved)
                        })
                        .cloned()
                        .ok_or_else(|| anyhow!("Document {document_id} not tracked after open"))
                } else {
                    bail!("Unknown document identifier: {document_id}");
                }
            }
        }
    }

    fn resolve_path_for_id(&self, document_id: &str) -> Option<PathBuf> {
        if let Ok(guard) = self.state.lock()
            && let Some(doc) = guard.docs.get(document_id)
        {
            return Some(doc.path.clone());
        }
        for entry in self.service.library().get_recent_entries() {
            if entry.file_path == document_id || safe_resolve_path(Path::new(&entry.file_path)) == document_id {
                return Some(PathBuf::from(entry.file_path));
            }
        }
        let p = PathBuf::from(document_id);
        p.exists().then_some(p)
    }

    fn map_section(
        &self,
        engine_doc_id: i64,
        format: DocumentFormat,
        sec: &EngineSection,
    ) -> DocumentSection {
        let mut blocks = Vec::new();

        for para in &sec.paragraphs {
            let kind = match para.kind {
                EngineBlockKind::Heading => BlockKind::Heading {
                    level: para.heading_level.clamp(1, 6),
                },
                EngineBlockKind::Paragraph => BlockKind::Paragraph,
                EngineBlockKind::Quote => BlockKind::Quote,
                EngineBlockKind::ListItem => BlockKind::ListItem {
                    marker: "•".to_string(),
                },
                EngineBlockKind::Caption => BlockKind::Caption,
                EngineBlockKind::Ocr => BlockKind::Ocr,
            };

            let mut chunks = Vec::new();
            for &chunk_idx in &para.chunk_indices {
                if let Some(ch) = sec.chunks.get(chunk_idx) {
                    chunks.push(SpeechChunk {
                        chunk_index: ch.chunk_index,
                        text: ch.text.clone(),
                    });
                }
            }

            if !chunks.is_empty() {
                blocks.push(SectionBlock { kind, chunks });
            }
        }

        // If a section had chunks without paragraph block mappings, preserve every chunk.
        if blocks.is_empty() && !sec.chunks.is_empty() {
            blocks.push(SectionBlock {
                kind: BlockKind::Paragraph,
                chunks: sec
                    .chunks
                    .iter()
                    .map(|c| SpeechChunk {
                        chunk_index: c.chunk_index,
                        text: c.text.clone(),
                    })
                    .collect(),
            });
        }

        let page_png = if format == DocumentFormat::Pdf {
            match self.service.render_page(engine_doc_id, sec.index, 1.5) {
                Ok(png) if !png.is_empty() => Some(png),
                _ => Some(synthesize_pdf_page_png(
                    480,
                    660,
                    sec.page_number.unwrap_or(sec.index + 1),
                    sec.needs_ocr && !sec.ocr_applied,
                )),
            }
        } else {
            None
        };

        DocumentSection {
            index: sec.index,
            title: if sec.title.trim().is_empty() {
                format!("{} {}", format.section_noun(), sec.index + 1)
            } else {
                sec.title.clone()
            },
            blocks,
            needs_ocr: sec.needs_ocr,
            ocr_applied: sec.ocr_applied,
            page_png,
        }
    }

    fn convert_parsed_document(
        &self,
        doc_key: String,
        engine_doc_id: i64,
        parsed: &ParsedDocument,
        initial_section: usize,
        initial_chunk: usize,
    ) -> LoadedDocument {
        let format = match parsed.metadata.format {
            EngineDocFormat::Epub => DocumentFormat::Epub,
            EngineDocFormat::Pdf => DocumentFormat::Pdf,
        };

        let cover_png = parsed
            .metadata
            .cover_image
            .clone()
            .filter(|b| !b.is_empty())
            .or_else(|| {
                Some(synthesize_seeded_cover_png(
                    168,
                    232,
                    &parsed.metadata.title,
                    &parsed.metadata.author,
                ))
            });

        let sections: Vec<DocumentSection> = parsed
            .sections
            .iter()
            .map(|sec| self.map_section(engine_doc_id, format, sec))
            .collect();

        let mut toc = Vec::new();
        flatten_toc(&parsed.toc, 0, &mut toc);
        if toc.is_empty() {
            for sec in &sections {
                toc.push(TocItem {
                    id: format!("toc-{}", sec.index),
                    title: sec.title.clone(),
                    section_index: sec.index,
                    depth: 0,
                });
            }
        }

        let publisher = (!parsed.metadata.publisher.trim().is_empty())
            .then(|| parsed.metadata.publisher.clone());

        LoadedDocument {
            id: doc_key,
            path: parsed.metadata.file_path.clone(),
            format,
            title: parsed.metadata.title.clone(),
            author: parsed.metadata.author.clone(),
            publisher,
            cover_png,
            toc,
            sections,
            initial_section,
            initial_chunk,
        }
    }

    fn ensure_demo_file(&self, format: DocumentFormat) -> Result<PathBuf> {
        let demo_dir = {
            let guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            guard.demo_dir.clone()
        };
        fs::create_dir_all(&demo_dir)
            .with_context(|| format!("Failed creating demo dir {}", demo_dir.display()))?;

        match format {
            DocumentFormat::Epub => {
                let path = demo_dir.join("Architecture-of-Listening.epub");
                if !path.is_file() {
                    write_demo_epub_archive(&path)?;
                }
                Ok(path)
            }
            DocumentFormat::Pdf => {
                let path = demo_dir.join("Neural-Acoustic-Codecs-24kHz.pdf");
                if !path.is_file() {
                    write_demo_pdf_document(&path)?;
                }
                Ok(path)
            }
        }
    }

    fn active_voice_display_name(state: &EmbeddedState) -> String {
        state
            .voices
            .iter()
            .find(|v| v.id == state.playback.active_voice_id)
            .map(|v| v.name.clone())
            .unwrap_or_else(|| "Easton".to_string())
    }
}

impl ReaderBackendHandle for EmbeddedPhononBackend {
    fn engine_readiness(&self) -> EngineReadiness {
        let ocr = phonon_engine::detect_ocr_engines();
        let ocr_summary = if ocr.is_empty() {
            "24 kHz pitch-preserving WSOLA synthesis".to_string()
        } else {
            format!(
                "24 kHz pitch-preserving WSOLA • offline OCR ({})",
                ocr.join(", ")
            )
        };
        let (active_model, compute_summary) = match self.state.lock() {
            Ok(guard) => (
                guard.model_settings.model_id.clone(),
                guard.compute_mode.header_badge(),
            ),
            Err(_) => (
                DEFAULT_SPEECH_MODEL_ID.to_string(),
                ComputeMode::default_local().header_badge(),
            ),
        };

        EngineReadiness {
            ready: true,
            stage_label: "Embedded Phonon Engine Ready".to_string(),
            detail: ocr_summary,
            active_model,
            compute_summary,
        }
    }

    fn list_library(&self) -> Vec<LibraryEntry> {
        let recent = self.service.library().get_recent_entries();
        let guard = self.state.lock().ok();

        recent
            .into_iter()
            .map(|entry| {
                let path = PathBuf::from(&entry.file_path);
                let resolved_key = safe_resolve_path(&path);
                let format = if entry.format.eq_ignore_ascii_case("pdf") {
                    DocumentFormat::Pdf
                } else {
                    DocumentFormat::Epub
                };

                let (cover_png, total_chunks_in_section) = guard
                    .as_ref()
                    .and_then(|g| g.docs.get(&resolved_key).or_else(|| g.docs.get(&entry.file_path)))
                    .map(|tracked| {
                        let chunks = tracked
                            .section_chunk_counts
                            .get(entry.last_section_index)
                            .copied()
                            .unwrap_or(1)
                            .max(1);
                        (tracked.cover_png.clone(), chunks)
                    })
                    .unwrap_or_else(|| {
                        let fallback_cover = synthesize_seeded_cover_png(
                            160,
                            224,
                            &entry.title,
                            &entry.author,
                        );
                        (Some(fallback_cover), (entry.last_chunk_index + 1).max(1))
                    });

                let last_opened_epoch_secs = DateTime::parse_from_rfc3339(&entry.last_opened_iso)
                    .map(|dt| dt.timestamp().max(0) as u64)
                    .unwrap_or(1_765_000_000);

                LibraryEntry {
                    id: resolved_key,
                    path,
                    format,
                    title: entry.title,
                    author: entry.author,
                    cover_png,
                    current_section: entry.last_section_index,
                    total_sections: entry.total_sections.max(1),
                    current_chunk: entry.last_chunk_index,
                    total_chunks_in_section,
                    last_opened_epoch_secs,
                }
            })
            .collect()
    }

    fn remove_library_entry(&self, document_id: &str) -> Result<()> {
        if let Some(path) = self.resolve_path_for_id(document_id) {
            self.service.remove_recent(&path)?;
        } else {
            self.service.remove_recent(Path::new(document_id))?;
        }
        Ok(())
    }

    fn open_document(&self, path: &Path) -> Result<LoadedDocument> {
        let engine_doc_id = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            let id = guard.next_engine_doc_id;
            guard.next_engine_doc_id += 1;
            id
        };

        let opened = self
            .service
            .open_document(engine_doc_id, path)
            .with_context(|| format!("Failed to open {}", path.display()))?;

        let doc_key = safe_resolve_path(&opened.document.metadata.file_path);
        let loaded = self.convert_parsed_document(
            doc_key.clone(),
            engine_doc_id,
            &opened.document,
            opened.entry.last_section_index,
            opened.entry.last_chunk_index,
        );

        let tracked = TrackedDocument {
            engine_doc_id,
            path: opened.document.metadata.file_path.clone(),
            format: loaded.format,
            cover_png: loaded.cover_png.clone(),
            section_chunk_counts: loaded.sections.iter().map(DocumentSection::total_chunks).collect(),
            section_titles: loaded.sections.iter().map(|s| s.title.clone()).collect(),
        };

        if let Ok(mut guard) = self.state.lock() {
            guard.active_doc_key = Some(doc_key.clone());
            guard.docs.insert(doc_key, tracked);
        }

        Ok(loaded)
    }

    fn load_demo_document(&self, format: DocumentFormat) -> Result<LoadedDocument> {
        let demo_path = self.ensure_demo_file(format)?;
        self.open_document(&demo_path)
    }

    fn save_reading_progress(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
    ) -> Result<()> {
        if let Some(path) = self.resolve_path_for_id(document_id) {
            self.service
                .update_position(&path, section_index, chunk_index)?;
        }
        Ok(())
    }

    fn list_bookmarks(&self, document_id: &str) -> Vec<BookmarkEntry> {
        let Some(path) = self.resolve_path_for_id(document_id) else {
            return Vec::new();
        };
        let Some(entry) = self.service.library().get_entry(&path) else {
            return Vec::new();
        };
        let section_titles = self
            .state
            .lock()
            .ok()
            .and_then(|g| g.docs.get(document_id).map(|d| d.section_titles.clone()))
            .unwrap_or_default();

        entry
            .bookmarks
            .into_iter()
            .map(|bm| {
                let sec_title = section_titles
                    .get(bm.section_index)
                    .cloned()
                    .unwrap_or_else(|| format!("Section {}", bm.section_index + 1));
                let created_epoch_secs = DateTime::parse_from_rfc3339(&bm.created_iso)
                    .map(|dt| dt.timestamp().max(0) as u64)
                    .unwrap_or(1_765_000_000);
                BookmarkEntry {
                    id: format!("bm-{}:{}", bm.section_index, bm.chunk_index),
                    document_id: document_id.to_string(),
                    section_index: bm.section_index,
                    section_title: sec_title,
                    chunk_index: bm.chunk_index,
                    excerpt: bm.label,
                    created_epoch_secs,
                }
            })
            .collect()
    }

    fn toggle_bookmark(
        &self,
        document_id: &str,
        section_index: usize,
        _section_title: &str,
        chunk_index: usize,
        excerpt: &str,
    ) -> Result<bool> {
        let tracked = self.ensure_doc_active(document_id)?;
        let already_exists = self
            .service
            .library()
            .get_entry(&tracked.path)
            .is_some_and(|entry| {
                entry
                    .bookmarks
                    .iter()
                    .any(|b| b.section_index == section_index && b.chunk_index == chunk_index)
            });

        if already_exists {
            self.service
                .remove_bookmark(tracked.engine_doc_id, section_index, chunk_index)?;
            Ok(false)
        } else {
            let label: String = excerpt.chars().take(160).collect();
            self.service.add_bookmark(
                tracked.engine_doc_id,
                section_index,
                chunk_index,
                &label,
            )?;
            Ok(true)
        }
    }

    fn remove_bookmark(&self, document_id: &str, bookmark_id: &str) -> Result<()> {
        let coords = bookmark_id
            .strip_prefix("bm-")
            .and_then(|rest| rest.split_once(':'))
            .and_then(|(s, c)| Some((s.parse::<usize>().ok()?, c.parse::<usize>().ok()?)));

        if let Some((sec_idx, chunk_idx)) = coords {
            let tracked = self.ensure_doc_active(document_id)?;
            self.service
                .remove_bookmark(tracked.engine_doc_id, sec_idx, chunk_idx)?;
        }
        Ok(())
    }

    fn search_document(&self, document_id: &str, query: &str) -> Vec<SearchHit> {
        if query.trim().is_empty() {
            return Vec::new();
        }
        let Ok(tracked) = self.ensure_doc_active(document_id) else {
            return Vec::new();
        };
        self.service
            .search(tracked.engine_doc_id, query, 200)
            .unwrap_or_default()
            .into_iter()
            .map(|hit| SearchHit {
                section_index: hit.section_index,
                section_title: hit.section_title,
                chunk_index: hit.chunk_index,
                snippet: hit.snippet,
            })
            .collect()
    }

    fn run_offline_ocr(&self, document_id: &str, section_index: usize) -> Result<DocumentSection> {
        let tracked = self.ensure_doc_active(document_id)?;
        let updated = self
            .service
            .run_ocr(tracked.engine_doc_id, section_index)
            .with_context(|| format!("Offline OCR failed on section {}", section_index + 1))?;

        let mapped = self.map_section(tracked.engine_doc_id, tracked.format, &updated);
        if let Ok(mut guard) = self.state.lock()
            && let Some(doc_meta) = guard.docs.get_mut(document_id)
            && let Some(slot) = doc_meta.section_chunk_counts.get_mut(section_index)
        {
            *slot = mapped.total_chunks();
        }
        Ok(mapped)
    }

    fn list_voices(&self) -> Vec<VoiceOption> {
        self.state
            .lock()
            .map(|g| g.voices.clone())
            .unwrap_or_else(|_| default_voices())
    }

    fn playback_snapshot(&self) -> PlaybackSnapshot {
        self.state
            .lock()
            .map(|g| g.playback.clone())
            .unwrap_or_default()
    }

    fn start_playback(
        &self,
        document_id: &str,
        section_index: usize,
        chunk_index: usize,
        text: &str,
    ) -> Result<PlaybackSnapshot> {
        let _ = self.save_reading_progress(document_id, section_index, chunk_index);
        self.player.stop();

        let (snapshot, generation, voice_name, cache_voice_key, local_model, speed) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            guard.utterance_generation = guard.utterance_generation.wrapping_add(1);
            guard.utterance_audio_started = false;
            guard.playback.status = PlaybackStatus::Speaking;
            guard.playback.section_index = section_index;
            guard.playback.chunk_index = chunk_index;
            let voice = Self::active_voice_display_name(&guard);
            let cache_key = format!("{}@{voice}", guard.model_settings.model_id);
            let spd = guard.playback.speed;
            (
                guard.playback.clone(),
                guard.utterance_generation,
                voice,
                cache_key,
                guard.local_speech_model.clone(),
                spd,
            )
        };

        // Fast path: play immediately on 20-entry decoded PCM LRU cache hit!
        if let Some(cached) = self.player.get_cached(text, &cache_voice_key, f64::from(speed)) {
            self.player
                .play_pcm16(cached.samples.clone(), cached.sample_rate)?;
            if let Ok(mut guard) = self.state.lock()
                && guard.utterance_generation == generation
            {
                guard.utterance_audio_started = true;
            }
            return Ok(snapshot);
        }

        // Background synthesis + pitch-preserving WSOLA time-scale modification + AudioPlayer playback.
        let router = Arc::clone(&self.router);
        let player = Arc::clone(&self.player);
        let state_arc = Arc::clone(&self.state);
        let text_owned = text.to_string();

        thread::spawn(move || {
            let wav_res = router.synthesize_with_local_model(
                &text_owned,
                &voice_name,
                "en",
                1.0,
                local_model.as_ref(),
            );
            let (samples_24k, rate) = match wav_res {
                Ok(wav_bytes) => match decode_wav_to_pcm16_24k(&wav_bytes) {
                    Ok(pcm) => (pcm, SAMPLE_RATE),
                    Err(_) => (vec![0i16; (SAMPLE_RATE as usize) / 20], SAMPLE_RATE),
                },
                Err(_) => (vec![0i16; (SAMPLE_RATE as usize) / 20], SAMPLE_RATE),
            };

            let stretched = adjust_speed_wsola(&samples_24k, rate, f64::from(speed));
            let cached = player.put_cached(
                &text_owned,
                &cache_voice_key,
                f64::from(speed),
                stretched,
                rate,
            );

            if let Ok(mut guard) = state_arc.lock()
                && guard.utterance_generation == generation
            {
                match guard.playback.status {
                    PlaybackStatus::Speaking | PlaybackStatus::Buffering => {
                        let _ = player.play_pcm16(cached.samples.clone(), cached.sample_rate);
                        guard.utterance_audio_started = true;
                    }
                    PlaybackStatus::Paused => {
                        let _ = player.play_pcm16(cached.samples.clone(), cached.sample_rate);
                        player.pause();
                        guard.utterance_audio_started = true;
                    }
                    PlaybackStatus::Stopped => {}
                }
            }
        });

        Ok(snapshot)
    }

    fn pause_playback(&self) -> Result<PlaybackSnapshot> {
        self.player.pause();
        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        if matches!(
            guard.playback.status,
            PlaybackStatus::Speaking | PlaybackStatus::Buffering
        ) {
            guard.playback.status = PlaybackStatus::Paused;
        }
        Ok(guard.playback.clone())
    }

    fn resume_playback(&self) -> Result<PlaybackSnapshot> {
        self.player.resume();
        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.playback.status = PlaybackStatus::Speaking;
        Ok(guard.playback.clone())
    }

    fn stop_playback(&self) -> Result<PlaybackSnapshot> {
        self.player.stop();
        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.utterance_generation = guard.utterance_generation.wrapping_add(1);
        guard.utterance_audio_started = false;
        guard.playback.status = PlaybackStatus::Stopped;
        Ok(guard.playback.clone())
    }

    fn set_playback_speed(&self, speed: f32) -> Result<PlaybackSnapshot> {
        let clamped = speed.clamp(0.50, 2.00);
        let mut patch = serde_json::Map::new();
        patch.insert("speed".into(), json!(f64::from(clamped)));
        let _ = self.service.update_preferences(&patch);

        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.playback.speed = clamped;
        Ok(guard.playback.clone())
    }

    fn set_playback_volume(&self, volume: f32, muted: bool) -> Result<PlaybackSnapshot> {
        let clamped = volume.clamp(0.0, 1.0);
        if !muted && clamped > 0.0 {
            self.player.set_volume(clamped);
        }
        self.player.set_muted(muted || clamped == 0.0);

        let mut patch = serde_json::Map::new();
        patch.insert(
            "volume".into(),
            json!(f64::from(if muted { 0.0 } else { clamped })),
        );
        let _ = self.service.update_preferences(&patch);

        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.playback.volume = clamped;
        guard.playback.muted = muted;
        Ok(guard.playback.clone())
    }

    fn set_voice(&self, voice_id: &str) -> Result<PlaybackSnapshot> {
        let (snapshot, display_name, is_caramel) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            if let Some(found) = guard.voices.iter().find(|v| v.id == voice_id) {
                guard.playback.active_voice_id = found.id.clone();
            }
            let name = Self::active_voice_display_name(&guard);
            (guard.playback.clone(), name, guard.model_settings.model_id == "naklecha/caramel-2")
        };

        let mut patch = serde_json::Map::new();
        let key = if is_caramel { "speech_model_voice" } else { "voice" };
        patch.insert(key.into(), Value::String(display_name));
        let _ = self.service.update_preferences(&patch);
        Ok(snapshot)
    }

    fn poll_sentence_finished(&self) -> bool {
        let should_check = self
            .state
            .lock()
            .ok()
            .is_some_and(|g| g.playback.status == PlaybackStatus::Speaking && g.utterance_audio_started);
        if !should_check {
            return false;
        }
        if self.player.is_finished() {
            if let Ok(mut guard) = self.state.lock() {
                guard.utterance_audio_started = false;
            }
            return true;
        }
        false
    }

    fn model_settings(&self) -> ModelSettings {
        self.state
            .lock()
            .map(|g| g.model_settings.clone())
            .unwrap_or_default()
    }

    fn apply_model_settings(&self, mut settings: ModelSettings) -> Result<ModelSettings> {
        settings.backend_url = settings.backend_url.trim().to_string();
        settings.model_id = settings.model_id.trim().to_string();
        if settings.model_id.is_empty() {
            settings.model_id = DEFAULT_SPEECH_MODEL_ID.to_string();
        }

        if let Ok(mut guard) = self.state.lock() {
            guard.connect_generation = guard.connect_generation.wrapping_add(1);
        }

        let mut prepared_local_model: Option<Value> = None;
        if settings.backend_url.is_empty() {
            let _ = self.router.use_local_hardware();
            if settings.model_id != DEFAULT_SPEECH_MODEL_ID {
                prepared_local_model = self
                    .router
                    .local_hardware()
                    .prepare_local_model(&settings.model_id)
                    .map_err(|e| anyhow!("{e}"))?;
                if let Some(ref m) = prepared_local_model
                    && let Some(repo) = m.get("repo").and_then(Value::as_str)
                {
                    settings.model_id = repo.to_string();
                }
            }
            let mut patch = serde_json::Map::new();
            patch.insert("speech_backend".into(), Value::String(String::new()));
            patch.insert(
                "speech_model".into(),
                prepared_local_model.clone().unwrap_or_else(|| json!({})),
            );
            patch.insert("cuda_mode".into(), Value::String("local".into()));
            patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
            let _ = self.service.update_preferences(&patch);
        } else {
            let cleaned = strip_shorthand_ssh_prefix(&settings.backend_url);
            let target = ComputeTarget::parse(cleaned)
                .map_err(|e| anyhow!("Invalid speech backend `{}`: {e}", settings.backend_url))?;
            self.router
                .connect_target(target.clone(), None)
                .map_err(|e| anyhow!("{e}"))?;
            let configured = self
                .router
                .configure_speech(None, &settings.model_id, None)
                .map_err(|e| anyhow!("{e}"))?;
            if let Some(ref model) = configured.speech_model {
                settings.model_id = model.repo.clone();
            }
            let mut patch = serde_json::Map::new();
            patch.insert(
                "speech_backend".into(),
                Value::String(settings.backend_url.clone()),
            );
            if matches!(target, ComputeTarget::DirectHttp { .. }) {
                patch.insert("cuda_mode".into(), Value::String("direct_url".into()));
                patch.insert(
                    "cuda_address".into(),
                    Value::String(settings.backend_url.clone()),
                );
            }
            patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
            let _ = self.service.update_preferences(&patch);
        }

        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.connect_generation = guard.connect_generation.wrapping_add(1);
        for item in &mut guard.catalog {
            item.active = item.id == settings.model_id;
            if item.active {
                item.installed = true;
            }
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        (guard.voices, guard.playback.active_voice_id) =
            voices_for_model(&settings.model_id, &guard.playback.active_voice_id);
        guard.model_settings = settings.clone();
        guard.local_speech_model = prepared_local_model;
        if settings.backend_url.is_empty() {
            guard.compute_mode = ComputeMode::LocalHardware {
                summary: self.router.local_hardware().engine_label(),
            };
        }
        Ok(settings)
    }

    fn reset_model_to_local_default(&self) -> Result<ModelSettings> {
        let _ = self.select_local_hardware()?;
        let defaults = ModelSettings::default();
        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        guard.connect_generation = guard.connect_generation.wrapping_add(1);
        for item in &mut guard.catalog {
            item.active = item.id == defaults.model_id;
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        guard.model_settings = defaults.clone();
        (guard.voices, guard.playback.active_voice_id) =
            voices_for_model(&defaults.model_id, &guard.playback.active_voice_id);
        Ok(defaults)
    }

    fn list_server_models(&self, backend_url: &str) -> Result<Vec<ModelCatalogEntry>> {
        let trimmed = backend_url.trim();
        let active_id = self
            .state
            .lock()
            .map(|g| g.model_settings.model_id.clone())
            .unwrap_or_else(|_| DEFAULT_SPEECH_MODEL_ID.to_string());

        let remote_result = if !trimmed.is_empty() {
            if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
                self.router.list_speech_catalog(Some(trimmed)).ok()
            } else {
                self.router.list_speech_catalog(None).ok()
            }
        } else if !matches!(self.router.active_target(), ComputeTarget::LocalHardware) {
            self.router.list_speech_catalog(None).ok()
        } else {
            None
        };

        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        if !trimmed.is_empty() {
            guard.model_settings.backend_url = trimmed.to_string();
        }
        if let Some(entries) = remote_result
            && !entries.is_empty()
        {
            guard.catalog = entries
                .into_iter()
                .map(|e| ModelCatalogEntry {
                    active: e.id == active_id,
                    id: e.id,
                    name: e.name,
                    family: "audio.cpp v0.9.8".to_string(),
                    size_mb: e.size_mb.max(1),
                    installed: e.installed,
                    download_progress: e.installed.then_some(1.0),
                    run_score: e.run_score,
                    run_fit: e.run_fit,
                    release_date: e.release_date,
                })
                .collect();
        }
        sort_model_catalog_downloaded_first(&mut guard.catalog);
        Ok(guard.catalog.clone())
    }

    fn install_or_select_model(&self, model_id: &str) -> Result<ModelCatalogEntry> {
        let trimmed = model_id.trim();
        if trimmed.is_empty() {
            bail!("Model ID must not be empty.");
        }

        let mut prepared_local: Option<Value> = None;
        if !matches!(self.router.active_target(), ComputeTarget::LocalHardware) {
            self.router
                .configure_speech(None, trimmed, None)
                .map_err(|e| anyhow!("{e}"))?;
        } else if trimmed != DEFAULT_SPEECH_MODEL_ID && trimmed.contains('/') {
            prepared_local = self
                .router
                .local_hardware()
                .prepare_local_model(trimmed)
                .map_err(|e| anyhow!("{e}"))?;
        }

        let mut guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        if matches!(self.router.active_target(), ComputeTarget::LocalHardware) {
            if trimmed == "naklecha/caramel-2" || guard.model_settings.model_id == "naklecha/caramel-2" {
                let mut patch = serde_json::Map::new();
                patch.insert("speech_backend".into(), Value::String(String::new()));
                patch.insert("speech_model".into(), prepared_local.clone().unwrap_or_else(|| json!({})));
                self.service.update_preferences(&patch)?;
            }
            guard.local_speech_model = prepared_local;
        }
        let mut selected = None;
        for entry in &mut guard.catalog {
            if entry.id == trimmed {
                entry.installed = true;
                entry.active = true;
                entry.download_progress = Some(1.0);
                selected = Some(entry.clone());
            } else {
                entry.active = false;
            }
        }

        (guard.voices, guard.playback.active_voice_id) =
            voices_for_model(trimmed, &guard.playback.active_voice_id);
        guard.model_settings.model_id = trimmed.to_string();
        if let Some(found) = selected {
            sort_model_catalog_downloaded_first(&mut guard.catalog);
            Ok(found)
        } else {
            let a = assess_catalog_model(
                trimmed,
                trimmed,
                None,
                &HardwareScoringTarget::detect_local(),
            );
            let custom = ModelCatalogEntry {
                id: trimmed.to_string(),
                name: trimmed.to_string(),
                family: "Phonon TTS".to_string(),
                size_mb: a.size_mb,
                installed: true,
                active: true,
                download_progress: Some(1.0),
                run_score: a.run_score,
                run_fit: a.run_fit,
                release_date: a.release_date,
            };
            guard.catalog.push(custom.clone());
            sort_model_catalog_downloaded_first(&mut guard.catalog);
            Ok(custom)
        }
    }

    fn compute_mode(&self) -> ComputeMode {
        self.state
            .lock()
            .map(|g| g.compute_mode.clone())
            .unwrap_or_else(|_| ComputeMode::default_local())
    }

    fn select_local_hardware(&self) -> Result<ComputeMode> {
        let local_mode = ComputeMode::LocalHardware {
            summary: self.router.local_hardware().engine_label(),
        };

        let mut patch = serde_json::Map::new();
        patch.insert("speech_backend".into(), Value::String(String::new()));
        patch.insert("speech_model".into(), json!({}));
        patch.insert("cuda_mode".into(), Value::String("local".into()));
        patch.insert("cuda_address".into(), Value::String(String::new()));
        patch.insert("cuda_gpu_name".into(), Value::String(String::new()));
        patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));

        let (had_remote, detached_ssh) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            guard.connect_generation = guard.connect_generation.wrapping_add(1);
            let was_remote = matches!(
                guard.compute_mode,
                ComputeMode::ConnectedCudaSsh { .. }
                    | ComputeMode::ConnectingRemote { .. }
                    | ComputeMode::ConnectedRemoteUrl { .. }
            ) || !matches!(self.router.active_target(), ComputeTarget::LocalHardware);
            let old_mgr = self
                .router
                .detach_to_local_hardware()
                .map_err(|e| anyhow!("{e}"))?;
            guard.model_settings.backend_url.clear();
            guard.local_speech_model = None;
            if !guard.model_settings.model_id.contains('/') {
                guard.model_settings.model_id = DEFAULT_SPEECH_MODEL_ID.to_string();
            }
            guard.compute_mode = local_mode.clone();
            let _ = self.service.update_preferences(&patch);
            (was_remote || old_mgr.is_some(), old_mgr)
        };

        if had_remote {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
        }
        if let Some(mut mgr) = detached_ssh {
            mgr.disconnect_and_cleanup().map_err(|e| anyhow!("{e}"))?;
        }
        Ok(local_mode)
    }

    fn begin_remote_cuda_connect(&self, target: &str) -> Result<ComputeMode> {
        let trimmed = target.trim();
        if trimmed.is_empty() {
            bail!("Please enter an SSH host (e.g. user@gpu-host) or http(s):// speech server URL.");
        }

        let cleaned = strip_shorthand_ssh_prefix(trimmed);
        let parsed_target = ComputeTarget::parse(cleaned)
            .map_err(|e| anyhow!("Invalid remote CUDA target `{trimmed}`: {e}"))?;
        let is_direct_url = matches!(parsed_target, ComputeTarget::DirectHttp { .. });

        let (initial_mode, generation, previous_ssh) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            if guard.shutting_down {
                bail!("Backend is shutting down.");
            }
            guard.connect_generation = guard.connect_generation.wrapping_add(1);
            let gen_id = guard.connect_generation;
            let prev_mgr = self.router.detach_to_local_hardware().ok().flatten();
            let mode = ComputeMode::ConnectingRemote {
                target: trimmed.to_string(),
                step: CudaConnectStep::SshHandshake,
                is_direct_url,
            };
            guard.compute_mode = mode.clone();
            (mode, gen_id, prev_mgr)
        };

        if let Some(mut old_mgr) = previous_ssh {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
            let _ = old_mgr.disconnect_and_cleanup();
        }

        let router = Arc::clone(&self.router);
        let service = Arc::clone(&self.service);
        let state_arc = Arc::clone(&self.state);
        let raw_target = trimmed.to_string();
        let state_for_progress = Arc::clone(&self.state);
        let target_for_progress = raw_target.clone();

        thread::spawn(move || {
            let still_current = state_arc
                .lock()
                .is_ok_and(|g| g.connect_generation == generation && !g.shutting_down);
            if !still_current {
                return;
            }

            match parsed_target {
                ComputeTarget::RemoteCudaSsh(ssh_target) => {
                    let cfg = match router.ssh_config() {
                        Ok(cfg) => cfg,
                        Err(err) => {
                            if let Ok(mut guard) = state_arc.lock()
                                && guard.connect_generation == generation
                                && !guard.shutting_down
                            {
                                guard.compute_mode = ComputeMode::ConnectionFailed {
                                    target: raw_target,
                                    error: err.to_string(),
                                };
                            }
                            return;
                        }
                    };

                    let connect_res =
                        CudaSshManager::connect_with_config(ssh_target.clone(), cfg, |cuda_status| {
                            if let CudaStatus::ConnectingSsh { stage, .. } = cuda_status {
                                let step = match stage {
                                    CudaBootstrapStage::Handshaking => {
                                        CudaConnectStep::SshHandshake
                                    }
                                    CudaBootstrapStage::ProbingNvidiaGpu => {
                                        CudaConnectStep::VerifyingNvidiaGpu
                                    }
                                    CudaBootstrapStage::StartingRemoteServer => {
                                        CudaConnectStep::StartingEphemeralServer
                                    }
                                    CudaBootstrapStage::OpeningEncryptedTunnel
                                    | CudaBootstrapStage::VerifyingHealth => {
                                        CudaConnectStep::ForwardingLoopbackTunnel
                                    }
                                };
                                if let Ok(mut guard) = state_for_progress.lock()
                                    && guard.connect_generation == generation
                                    && !guard.shutting_down
                                {
                                    guard.compute_mode = ComputeMode::ConnectingRemote {
                                        target: target_for_progress.clone(),
                                        step,
                                        is_direct_url,
                                    };
                                }
                            }
                        });

                    match connect_res {
                        Ok(ssh_manager) => {
                            let canonical_target = ssh_manager.target().display_address();
                            let gpu_name = ssh_manager.gpu_name().to_string();
                            let local_tunnel_url = ssh_manager.local_tunnel_url().to_string();

                            let stale_session = {
                                match state_arc.lock() {
                                    Ok(mut guard)
                                        if guard.connect_generation == generation
                                            && !guard.shutting_down =>
                                    {
                                        if router
                                            .install_connected_ssh_session(ssh_target, ssh_manager)
                                            .is_ok()
                                        {
                                            let mut patch = serde_json::Map::new();
                                            patch.insert(
                                                "cuda_mode".into(),
                                                Value::String("cuda_ssh".into()),
                                            );
                                            patch.insert(
                                                "cuda_address".into(),
                                                Value::String(raw_target.clone()),
                                            );
                                            patch.insert(
                                                "cuda_gpu_name".into(),
                                                Value::String(gpu_name.clone()),
                                            );
                                            patch.insert(
                                                "cuda_prompt_dismissed".into(),
                                                Value::Bool(true),
                                            );
                                            let _ = service.update_preferences(&patch);

                                            guard.model_settings.backend_url =
                                                local_tunnel_url.clone();
                                            guard.compute_mode = ComputeMode::ConnectedCudaSsh {
                                                target: canonical_target,
                                                gpu_name,
                                                tunnel_url: local_tunnel_url,
                                            };
                                        }
                                        None
                                    }
                                    _ => Some(ssh_manager),
                                }
                            };

                            if let Some(mut cancelled_mgr) = stale_session {
                                let _ = cancelled_mgr.disconnect_and_cleanup();
                            }
                        }
                        Err(err) => {
                            if let Ok(mut guard) = state_arc.lock()
                                && guard.connect_generation == generation
                                && !guard.shutting_down
                            {
                                guard.compute_mode = ComputeMode::ConnectionFailed {
                                    target: raw_target,
                                    error: err.to_string(),
                                };
                            }
                        }
                    }
                }
                ComputeTarget::DirectHttp { base_url } => {
                    match router.validate_direct_http_target(&base_url) {
                        Ok(normalized_url) => {
                            if let Ok(mut guard) = state_arc.lock()
                                && guard.connect_generation == generation
                                && !guard.shutting_down
                                && router
                                    .install_validated_direct_url(normalized_url.clone())
                                    .is_ok()
                            {
                                if normalized_url.is_empty() {
                                    let mut patch = serde_json::Map::new();
                                    patch.insert(
                                        "speech_backend".into(),
                                        Value::String(String::new()),
                                    );
                                    patch.insert("cuda_mode".into(), Value::String("local".into()));
                                    patch.insert(
                                        "cuda_address".into(),
                                        Value::String(String::new()),
                                    );
                                    patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                                    let _ = service.update_preferences(&patch);

                                    guard.model_settings.backend_url.clear();
                                    guard.local_speech_model = None;
                                    if !guard.model_settings.model_id.contains('/') {
                                        guard.model_settings.model_id =
                                            DEFAULT_SPEECH_MODEL_ID.to_string();
                                    }
                                    guard.compute_mode = ComputeMode::LocalHardware {
                                        summary: router.local_hardware().engine_label(),
                                    };
                                } else {
                                    let mut patch = serde_json::Map::new();
                                    patch.insert(
                                        "speech_backend".into(),
                                        Value::String(normalized_url.clone()),
                                    );
                                    patch.insert(
                                        "cuda_mode".into(),
                                        Value::String("direct_url".into()),
                                    );
                                    patch.insert(
                                        "cuda_address".into(),
                                        Value::String(normalized_url.clone()),
                                    );
                                    patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                                    let _ = service.update_preferences(&patch);

                                    guard.model_settings.backend_url = normalized_url.clone();
                                    guard.compute_mode = ComputeMode::ConnectedRemoteUrl {
                                        url: normalized_url,
                                        gpu_name: "Remote CUDA Speech Server".to_string(),
                                    };
                                }
                            }
                        }
                        Err(err) => {
                            if let Ok(mut guard) = state_arc.lock()
                                && guard.connect_generation == generation
                                && !guard.shutting_down
                            {
                                guard.compute_mode = ComputeMode::ConnectionFailed {
                                    target: raw_target,
                                    error: err.to_string(),
                                };
                            }
                        }
                    }
                }
                ComputeTarget::LocalHardware => {
                    if let Ok(mut guard) = state_arc.lock()
                        && guard.connect_generation == generation
                        && !guard.shutting_down
                    {
                        let detached = router.detach_to_local_hardware().ok().flatten();
                        let mut patch = serde_json::Map::new();
                        patch.insert("speech_backend".into(), Value::String(String::new()));
                        patch.insert("speech_model".into(), json!({}));
                        patch.insert("cuda_mode".into(), Value::String("local".into()));
                        patch.insert("cuda_address".into(), Value::String(String::new()));
                        patch.insert("cuda_gpu_name".into(), Value::String(String::new()));
                        patch.insert("cuda_prompt_dismissed".into(), Value::Bool(true));
                        let _ = service.update_preferences(&patch);

                        guard.model_settings.backend_url.clear();
                        guard.local_speech_model = None;
                        if !guard.model_settings.model_id.contains('/') {
                            guard.model_settings.model_id = DEFAULT_SPEECH_MODEL_ID.to_string();
                        }
                        guard.compute_mode = ComputeMode::LocalHardware {
                            summary: router.local_hardware().engine_label(),
                        };
                        drop(guard);
                        if let Some(mut old_mgr) = detached {
                            let _ = old_mgr.disconnect_and_cleanup();
                        }
                    }
                }
            }
        });

        Ok(initial_mode)
    }

    fn advance_remote_cuda_connect(&self) -> Result<ComputeMode> {
        let guard = self
            .state
            .lock()
            .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
        Ok(guard.compute_mode.clone())
    }

    fn disconnect_and_cleanup_remote_cuda(&self) -> Result<ComputeMode> {
        self.select_local_hardware()
    }

    fn is_cuda_prompt_dismissed(&self) -> bool {
        EmbeddedPhononBackend::is_cuda_prompt_dismissed(self)
    }

    fn set_cuda_prompt_dismissed(&self, dismissed: bool) -> Result<()> {
        let mut patch = serde_json::Map::new();
        patch.insert("cuda_prompt_dismissed".into(), Value::Bool(dismissed));
        self.service.update_preferences(&patch)?;
        Ok(())
    }

    fn preferred_theme(&self) -> ReaderTheme {
        let prefs = self.service.library().get_preferences();
        ReaderTheme::from_id(&prefs.theme)
    }

    fn set_preferred_theme(&self, theme: ReaderTheme) -> Result<()> {
        let mut patch = serde_json::Map::new();
        patch.insert("theme".into(), Value::String(theme.as_id().to_string()));
        self.service.update_preferences(&patch)?;
        Ok(())
    }

    fn preferred_font_size_pt(&self) -> u8 {
        let prefs = self.service.library().get_preferences();
        clamp_font_size(prefs.font_size as i32)
    }

    fn set_preferred_font_size_pt(&self, size_pt: u8) -> Result<()> {
        let clamped = clamp_font_size(i32::from(size_pt));
        let mut patch = serde_json::Map::new();
        patch.insert("font_size".into(), json!(u32::from(clamped)));
        self.service.update_preferences(&patch)?;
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

        let texts: Vec<String> = section
            .all_chunks()
            .into_iter()
            .map(|c| c.text.clone())
            .filter(|t| !t.trim().is_empty())
            .collect();
        if texts.is_empty() {
            bail!("This section has no readable sentences to export.");
        }

        let total_chunks = texts.len();
        let initial = WavExportProgress {
            target_path: target_wav_path.to_path_buf(),
            done_chunks: 0,
            total_chunks,
            finished: false,
            error: None,
        };

        let (voice_name, local_model, speed) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            guard.wav_export = Some(initial.clone());
            (
                Self::active_voice_display_name(&guard),
                guard.local_speech_model.clone(),
                f64::from(guard.playback.speed),
            )
        };

        let service = Arc::clone(&self.service);
        let router = Arc::clone(&self.router);
        let state_arc = Arc::clone(&self.state);
        let out_path = target_wav_path.to_path_buf();

        thread::spawn(move || {
            let progress_state = Arc::clone(&state_arc);
            let export_res = service.export_texts_wav(
                &texts,
                &out_path,
                |sentence| {
                    let raw_wav = router
                        .synthesize_with_local_model(
                            sentence,
                            &voice_name,
                            "en",
                            1.0,
                            local_model.as_ref(),
                        )
                        .map_err(|e| EngineError::InvalidOperation(e.to_string()))?;
                    if (speed - 1.0).abs() <= 1e-3 {
                        return Ok(raw_wav);
                    }
                    let pcm_24k = decode_wav_to_pcm16_24k(&raw_wav)?;
                    let stretched = adjust_speed_wsola(&pcm_24k, SAMPLE_RATE, speed);
                    Ok(encode_pcm_to_wav(&stretched, SAMPLE_RATE))
                },
                move |done, total| {
                    if let Ok(mut guard) = progress_state.lock()
                        && let Some(ref mut exp) = guard.wav_export
                    {
                        exp.done_chunks = done;
                        exp.total_chunks = total;
                    }
                },
            );

            if let Ok(mut guard) = state_arc.lock()
                && let Some(ref mut exp) = guard.wav_export
            {
                match export_res {
                    Ok(_) => {
                        exp.done_chunks = exp.total_chunks;
                        exp.finished = true;
                    }
                    Err(err) => {
                        exp.finished = true;
                        exp.error = Some(err.to_string());
                    }
                }
            }
        });

        Ok(initial)
    }

    fn poll_wav_export(&self) -> Option<WavExportProgress> {
        self.state.lock().ok()?.wav_export.clone()
    }

    fn shutdown_and_cleanup(&self) -> Result<()> {
        self.cleaned_up_on_drop.store(true, Ordering::SeqCst);
        self.shutdown_cleanups.fetch_add(1, Ordering::SeqCst);
        self.player.stop();

        let (had_remote, detached_ssh) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| anyhow!("embedded state mutex poisoned"))?;
            guard.shutting_down = true;
            guard.connect_generation = guard.connect_generation.wrapping_add(1);
            guard.utterance_generation = guard.utterance_generation.wrapping_add(1);
            guard.utterance_audio_started = false;
            guard.playback.status = PlaybackStatus::Stopped;
            let was_remote = matches!(
                guard.compute_mode,
                ComputeMode::ConnectedCudaSsh { .. } | ComputeMode::ConnectingRemote { .. }
            ) || !matches!(self.router.active_target(), ComputeTarget::LocalHardware);
            let old_mgr = self.router.detach_to_local_hardware().ok().flatten();
            if was_remote || old_mgr.is_some() {
                guard.compute_mode = ComputeMode::LocalHardware {
                    summary: self.router.local_hardware().engine_label(),
                };
            }
            (was_remote || old_mgr.is_some(), old_mgr)
        };

        if had_remote {
            self.remote_cleanups.fetch_add(1, Ordering::SeqCst);
        }
        if let Some(mut mgr) = detached_ssh {
            let _ = mgr.disconnect_and_cleanup();
        }
        self.router.local_hardware().shutdown();
        Ok(())
    }

    fn cleanup_invocation_count(&self) -> usize {
        self.shutdown_cleanups.load(Ordering::SeqCst)
    }

    fn remote_cleanup_count(&self) -> usize {
        self.remote_cleanups.load(Ordering::SeqCst)
    }
}

impl Drop for EmbeddedPhononBackend {
    fn drop(&mut self) {
        if !self.cleaned_up_on_drop.swap(true, Ordering::SeqCst) {
            self.player.stop();
            let detached_ssh = if let Ok(mut guard) = self.state.lock() {
                guard.shutting_down = true;
                guard.connect_generation = guard.connect_generation.wrapping_add(1);
                self.router.detach_to_local_hardware().ok().flatten()
            } else {
                None
            };
            if let Some(mut mgr) = detached_ssh {
                let _ = mgr.disconnect_and_cleanup();
            } else {
                let _ = self.router.disconnect_and_cleanup();
            }
            self.router.local_hardware().shutdown();
        }
    }
}

fn flatten_toc(entries: &[EngineTocEntry], depth: usize, out: &mut Vec<TocItem>) {
    for entry in entries {
        out.push(TocItem {
            id: format!("toc-{}-{}", depth, out.len()),
            title: entry.title.clone(),
            section_index: entry.section_index,
            depth,
        });
        flatten_toc(&entry.children, depth + 1, out);
    }
}

fn paths_refer_to_same_file(a: &Path, b: &Path) -> bool {
    if a == b {
        return true;
    }
    safe_resolve_path(a) == safe_resolve_path(b)
}

fn voices_for_model(model: &str, current: &str) -> (Vec<VoiceOption>, String) {
    let voices = if model == "naklecha/caramel-2" {
        ["caramel-2-female", "caramel-2-male"]
            .into_iter()
            .map(|name| VoiceOption {
                id: name.into(),
                name: name.into(),
                description: "Caramel 2 English (48 kHz)".into(),
            })
            .collect()
    } else {
        default_voices()
    };
    let selected = voices.iter().find(|v| v.id == current).unwrap_or(&voices[0]).id.clone();
    (voices, selected)
}

fn default_voices() -> Vec<VoiceOption> {
    vec![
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
    ]
}

fn is_hf_repo_cached_locally(repo_id: &str) -> bool {
    let hub_dir = std::env::var_os("HF_HUB_CACHE")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HF_HOME")
                .filter(|v| !v.is_empty())
                .map(|h| PathBuf::from(h).join("hub"))
        })
        .or_else(|| {
            std::env::var_os("HOME")
                .filter(|v| !v.is_empty())
                .map(|h| PathBuf::from(h).join(".cache/huggingface/hub"))
        });
    let Some(hub) = hub_dir else {
        return false;
    };
    let folder = format!("models--{}", repo_id.replace('/', "--"));
    let snapshots = hub.join(folder).join("snapshots");
    if repo_id == "naklecha/caramel-2" {
        let path = snapshots.join("c9d3330b16626cbbf49339387c67386326aed792");
        return ["config.json", "tokenizer.json", "voices.safetensors", "vocoder.safetensors", "model.safetensors"]
            .iter()
            .all(|name| path.join(name).is_file());
    }
    fs::read_dir(snapshots)
        .ok()
        .is_some_and(|mut it| it.any(|e| e.ok().is_some_and(|d| d.path().is_dir())))
}

fn default_model_catalog(active_id: &str) -> Vec<ModelCatalogEntry> {
    let hw = HardwareScoringTarget::detect_local();
    let make_entry = |id: &str, name: &str, family: &str, installed: bool| {
        let a = assess_catalog_model(id, name, None, &hw);
        ModelCatalogEntry {
            id: id.to_string(),
            name: name.to_string(),
            family: family.to_string(),
            size_mb: a.size_mb,
            installed,
            active: active_id == id,
            download_progress: installed.then_some(1.0),
            run_score: a.run_score,
            run_fit: a.run_fit,
            release_date: a.release_date,
        }
    };
    let mut items = vec![
        make_entry(
            DEFAULT_SPEECH_MODEL_ID,
            "Phonon 31M English",
            "Gradium Phonon",
            true,
        ),
        make_entry(
            DEFAULT_AUDIO_CPP_PACKAGE,
            "Phonon 31m English Q8_0 GGUF",
            "audio.cpp v0.9.8",
            true,
        ),
        #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
        make_entry(
            "naklecha/caramel-2",
            "Caramel 2 · English",
            "Apple Silicon MLX",
            is_hf_repo_cached_locally("naklecha/caramel-2"),
        ),
        make_entry(
            "facebook/mms-tts-eng",
            "Meta MMS-TTS English",
            "Hugging Face VITS",
            is_hf_repo_cached_locally("facebook/mms-tts-eng") || active_id == "facebook/mms-tts-eng",
        ),
        make_entry(
            "kokoro_82m_q8_0",
            "Kokoro 82M Q8_0 GGUF",
            "audio.cpp v0.9.8",
            active_id == "kokoro_82m_q8_0",
        ),
        make_entry(
            "qwen3_tts_0_6b_customvoice_q8_0",
            "Qwen3 TTS 12Hz 0.6B CustomVoice Q8_0",
            "audio.cpp v0.9.8",
            active_id == "qwen3_tts_0_6b_customvoice_q8_0",
        ),
    ];
    sort_model_catalog_downloaded_first(&mut items);
    items
}

fn write_demo_epub_archive(target: &Path) -> Result<()> {
    use std::io::Cursor;

    // Build a valid minimal EPUB 3 ZIP archive using phonon-engine's zip dependency format
    // via a standard uncompressed/deflate ZIP builder or lopdf/stored ZIP structure.
    let mut entries: Vec<(&str, &[u8])> = Vec::new();
    let mimetype = b"application/epub+zip";
    let container_xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"#;
    let content_opf = br#"<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:phonon-demo-epub-acoustics</dc:identifier>
    <dc:title>The Architecture of Listening</dc:title>
    <dc:creator>Elena Vance</dc:creator>
    <dc:publisher>Meridian Acoustic Press</dc:publisher>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch3" href="ch3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="ch3"/>
  </spine>
</package>"#;
    let nav_xhtml = br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <ol>
      <li><a href="ch1.xhtml">1. The Architecture of Listening</a></li>
      <li><a href="ch2.xhtml">2. Resonant Typography &amp; Cadence</a>
        <ol><li><a href="ch3.xhtml">2.1 Hybrid Local &amp; Remote CUDA</a></li></ol>
      </li>
    </ol>
  </nav>
</body>
</html>"#;
    let ch1_xhtml = br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>1. The Architecture of Listening</title></head>
<body>
  <h1>Chapter One: The Architecture of Listening</h1>
  <p>Reading with both eye and ear transforms dense prose into a living acoustic space. Phonon aligns every synthesized sentence with crisp GPU-rendered typography so your focus never drifts.</p>
  <blockquote>A well-paced voice reveals the hidden cadence that silent skimming leaves behind.</blockquote>
  <ul><li>Lookahead sentence prefetching eliminates pauses across paragraph and chapter transitions.</li></ul>
</body></html>"#;
    let ch2_xhtml = br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>2. Resonant Typography &amp; Cadence</title></head>
<body>
  <h1>Chapter Two: Resonant Typography and Cadence</h1>
  <p>Obsidian Dark, Editorial Light, and Warm Sepia palettes preserve WCAG contrast in every ambient lighting environment. Click any sentence anywhere on the page to seek narration instantaneously.</p>
</body></html>"#;
    let ch3_xhtml = br#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>2.1 Hybrid Local &amp; Remote CUDA Acceleration</title></head>
<body>
  <h2>Section 2.1: Hybrid Local and Remote CUDA Acceleration</h2>
  <p>When a remote NVIDIA workstation is reachable over SSH, Phonon tunnels inference privately over loopback and cleans up automatically on exit. Without a remote GPU, narration runs 100% locally on your machine's native hardware.</p>
</body></html>"#;

    entries.push(("mimetype", mimetype));
    entries.push(("META-INF/container.xml", container_xml));
    entries.push(("OEBPS/content.opf", content_opf));
    entries.push(("OEBPS/nav.xhtml", nav_xhtml));
    entries.push(("OEBPS/ch1.xhtml", ch1_xhtml));
    entries.push(("OEBPS/ch2.xhtml", ch2_xhtml));
    entries.push(("OEBPS/ch3.xhtml", ch3_xhtml));

    let mut buf = Cursor::new(Vec::new());
    write_stored_zip(&mut buf, &entries)?;
    fs::write(target, buf.into_inner())
        .with_context(|| format!("Failed writing demo EPUB to {}", target.display()))
}

fn write_stored_zip<W: Write>(writer: &mut W, files: &[(&str, &[u8])]) -> Result<()> {
    struct CentralRecord {
        name: Vec<u8>,
        crc32: u32,
        size: u32,
        offset: u32,
    }

    let mut offset: u32 = 0;
    let mut records = Vec::with_capacity(files.len());

    for &(name, data) in files {
        let name_bytes = name.as_bytes().to_vec();
        let crc = crc32_ieee(data);
        let size = data.len() as u32;
        let name_len = name_bytes.len() as u16;

        let mut local = Vec::with_capacity(30 + name_bytes.len());
        local.extend_from_slice(&0x0403_4b50_u32.to_le_bytes());
        local.extend_from_slice(&20_u16.to_le_bytes()); // version needed
        local.extend_from_slice(&0_u16.to_le_bytes()); // flags
        local.extend_from_slice(&0_u16.to_le_bytes()); // method 0 = STORED
        local.extend_from_slice(&0_u16.to_le_bytes()); // mod time
        local.extend_from_slice(&0_u16.to_le_bytes()); // mod date
        local.extend_from_slice(&crc.to_le_bytes());
        local.extend_from_slice(&size.to_le_bytes());
        local.extend_from_slice(&size.to_le_bytes());
        local.extend_from_slice(&name_len.to_le_bytes());
        local.extend_from_slice(&0_u16.to_le_bytes()); // extra len
        local.extend_from_slice(&name_bytes);

        writer.write_all(&local)?;
        writer.write_all(data)?;

        records.push(CentralRecord {
            name: name_bytes,
            crc32: crc,
            size,
            offset,
        });
        offset += (local.len() as u32) + size;
    }

    let cd_start = offset;
    let mut cd_size: u32 = 0;
    for rec in &records {
        let name_len = rec.name.len() as u16;
        let mut cd = Vec::with_capacity(46 + rec.name.len());
        cd.extend_from_slice(&0x0201_4b50_u32.to_le_bytes());
        cd.extend_from_slice(&20_u16.to_le_bytes()); // version made by
        cd.extend_from_slice(&20_u16.to_le_bytes()); // version needed
        cd.extend_from_slice(&0_u16.to_le_bytes()); // flags
        cd.extend_from_slice(&0_u16.to_le_bytes()); // method 0 = STORED
        cd.extend_from_slice(&0_u16.to_le_bytes());
        cd.extend_from_slice(&0_u16.to_le_bytes());
        cd.extend_from_slice(&rec.crc32.to_le_bytes());
        cd.extend_from_slice(&rec.size.to_le_bytes());
        cd.extend_from_slice(&rec.size.to_le_bytes());
        cd.extend_from_slice(&name_len.to_le_bytes());
        cd.extend_from_slice(&0_u16.to_le_bytes()); // extra
        cd.extend_from_slice(&0_u16.to_le_bytes()); // comment
        cd.extend_from_slice(&0_u16.to_le_bytes()); // disk
        cd.extend_from_slice(&0_u16.to_le_bytes()); // internal attr
        cd.extend_from_slice(&0_u32.to_le_bytes()); // external attr
        cd.extend_from_slice(&rec.offset.to_le_bytes());
        cd.extend_from_slice(&rec.name);
        writer.write_all(&cd)?;
        cd_size += cd.len() as u32;
    }

    let count = records.len() as u16;
    let mut eocd = Vec::with_capacity(22);
    eocd.extend_from_slice(&0x0605_4b50_u32.to_le_bytes());
    eocd.extend_from_slice(&0_u16.to_le_bytes());
    eocd.extend_from_slice(&0_u16.to_le_bytes());
    eocd.extend_from_slice(&count.to_le_bytes());
    eocd.extend_from_slice(&count.to_le_bytes());
    eocd.extend_from_slice(&cd_size.to_le_bytes());
    eocd.extend_from_slice(&cd_start.to_le_bytes());
    eocd.extend_from_slice(&0_u16.to_le_bytes());
    writer.write_all(&eocd)?;
    Ok(())
}

fn crc32_ieee(bytes: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &b in bytes {
        crc ^= u32::from(b);
        for _ in 0..8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB8_8320;
            } else {
                crc >>= 1;
            }
        }
    }
    !crc
}

fn write_demo_pdf_document(target: &Path) -> Result<()> {
    let stream1 = b"BT /F1 18 Tf 56 730 Td (Neural Acoustic Codecs for Low-Latency Book Narration) Tj /F1 12 Tf 0 -32 Td (Compact quantized speech transformers achieve studio clarity within a 65 MB memory footprint.) Tj 0 -20 Td (Reflowed PDF paragraphs strip running headers and rejoin hyphenated line breaks automatically.) Tj ET";
    let stream2 = b"BT /F1 16 Tf 56 730 Td (Page 2: Scanned Archival Plate and Acoustic Benchmarks) Tj /F1 12 Tf 0 -28 Td (Pitch-preserving WSOLA time-scale modification maintains natural prosody from 0.50x to 2.00x.) Tj ET";

    let mut objects: Vec<Vec<u8>> = Vec::new();
    objects.push(b"<< /Type /Catalog /Pages 2 0 R >>".to_vec());
    objects.push(b"<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>".to_vec());
    objects.push(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 7 0 R >> >> /Contents 4 0 R >>"
            .to_vec(),
    );
    objects.push(format_pdf_stream(stream1));
    objects.push(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 7 0 R >> >> /Contents 6 0 R >>"
            .to_vec(),
    );
    objects.push(format_pdf_stream(stream2));
    objects.push(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".to_vec());
    objects.push(
        b"<< /Title (Neural Acoustic Codecs at 24 kHz) /Author (Gradium Research Collective) >>"
            .to_vec(),
    );

    let mut out = Vec::new();
    out.extend_from_slice(b"%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");
    let mut offsets = vec![0usize];
    for (idx, obj) in objects.iter().enumerate() {
        offsets.push(out.len());
        out.extend_from_slice(format!("{} 0 obj\n", idx + 1).as_bytes());
        out.extend_from_slice(obj);
        out.extend_from_slice(b"\nendobj\n");
    }
    let xref_offset = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n", offsets.len()).as_bytes());
    out.extend_from_slice(b"0000000000 65535 f \n");
    for &off in &offsets[1..] {
        out.extend_from_slice(format!("{off:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(
        format!(
            "trailer\n<< /Size {} /Root 1 0 R /Info 8 0 R >>\nstartxref\n{xref_offset}\n%%EOF\n",
            offsets.len()
        )
        .as_bytes(),
    );
    fs::write(target, out)
        .with_context(|| format!("Failed writing demo PDF to {}", target.display()))
}

fn format_pdf_stream(content: &[u8]) -> Vec<u8> {
    let mut v = format!("<< /Length {} >>\nstream\n", content.len()).into_bytes();
    v.extend_from_slice(content);
    v.extend_from_slice(b"\nendstream");
    v
}
