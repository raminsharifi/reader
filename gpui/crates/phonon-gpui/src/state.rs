use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;

use crate::backend::{
    BookmarkEntry, ComputeMode, DocumentFormat, DocumentSection, EngineReadiness, LibraryEntry,
    LoadedDocument, ModelCatalogEntry, ModelSettings, PdfViewMode, PlaybackSnapshot,
    PlaybackStatus, ReaderBackendHandle, SearchHit, SidebarTab, VoiceOption, WavExportProgress,
};
use crate::cuda_modal::CudaModalController;
use crate::launch_intro::{LaunchIntroState, LaunchOptions};
use crate::theme::{ReaderTheme, ReaderTypography, step_font_size};

pub const MIN_PDF_ZOOM: f32 = 0.50;
pub const MAX_PDF_ZOOM: f32 = 2.50;
pub const SPEED_PRESETS: [f32; 7] = [0.50, 0.75, 1.00, 1.25, 1.50, 1.75, 2.00];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ActiveModal {
    None,
    ModelSettings,
    WavExport,
    PaletteStudio,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EscapeFocusAction {
    /// A `TextInput` held focus: exit the input and return keyboard focus to the root window `FocusHandle`
    /// without dropping focus to `None` or prematurely dismissing modals/playback.
    ExitTextInputToRootFocus,
    /// Root window `FocusHandle` already held focus: executed the Escape priority stack and preserved root focus.
    HandledOnRootFocus,
}

/// Pure, deterministic UI & playback controller backing `PhononReaderApp`.
///
/// Keeping all domain transitions on `ReaderController` ensures every user interaction
/// (intro timeline, Mac CUDA SSH prompt & cleanup, sentence click-to-read, cross-chapter
/// auto-advance, pre-mute volume restoration, search jumps, bookmarks, offline OCR, and
/// WAV export overwrite protection) is directly unit-testable without requiring a window server.
pub struct ReaderController {
    pub backend: Arc<dyn ReaderBackendHandle>,
    pub theme: ReaderTheme,
    pub font_size_pt: u8,
    pub sidebar_open: bool,
    pub sidebar_tab: SidebarTab,
    pub queue_open: bool,
    pub pdf_view_mode: PdfViewMode,
    pub pdf_zoom: f32,

    pub intro: LaunchIntroState,
    pub cuda_modal: CudaModalController,
    pub active_modal: ActiveModal,

    pub current_doc: Option<LoadedDocument>,
    pub current_section_index: usize,
    pub current_chunk_index: usize,

    pub library: Vec<LibraryEntry>,
    pub bookmarks: Vec<BookmarkEntry>,
    pub search_query: String,
    pub search_hits: Vec<SearchHit>,

    pub voices: Vec<VoiceOption>,
    pub playback: PlaybackSnapshot,
    pub pre_mute_volume: f32,

    pub model_settings: ModelSettings,
    pub model_catalog: Vec<ModelCatalogEntry>,
    pub compute_mode: ComputeMode,
    pub wav_export: Option<WavExportProgress>,
    pub status_banner: Option<String>,
}

impl ReaderController {
    pub fn new(
        backend: Arc<dyn ReaderBackendHandle>,
        options: LaunchOptions,
        is_macos: bool,
        now: Instant,
    ) -> Self {
        let library = backend.list_library();
        let voices = backend.list_voices();
        let playback = backend.playback_snapshot();
        let pre_mute_volume = if playback.volume > 0.0 {
            playback.volume
        } else {
            0.88
        };
        let model_settings = backend.model_settings();
        let model_catalog = backend
            .list_server_models(&model_settings.backend_url)
            .unwrap_or_default();
        let compute_mode = backend.compute_mode();
        let theme = backend.preferred_theme();
        let font_size_pt = backend.preferred_font_size_pt();

        let intro = LaunchIntroState::new(&options, now);
        let prompt_dismissed = backend.is_cuda_prompt_dismissed();
        let mut cuda_modal =
            CudaModalController::with_prompt_dismissed(is_macos, prompt_dismissed);
        if !intro.is_active() {
            cuda_modal.maybe_prompt_on_first_interactive_frame();
        }

        let mut controller = Self {
            backend,
            theme,
            font_size_pt,
            sidebar_open: true,
            sidebar_tab: SidebarTab::Contents,
            queue_open: true,
            pdf_view_mode: PdfViewMode::Split,
            pdf_zoom: 1.0,
            intro,
            cuda_modal,
            active_modal: ActiveModal::None,
            current_doc: None,
            current_section_index: 0,
            current_chunk_index: 0,
            library,
            bookmarks: Vec::new(),
            search_query: String::new(),
            search_hits: Vec::new(),
            voices,
            playback,
            pre_mute_volume,
            model_settings,
            model_catalog,
            compute_mode,
            wav_export: None,
            status_banner: None,
        };

        if let Some(path) = options.initial_document.as_deref()
            && let Err(err) = controller.open_document_path(path)
        {
            controller.status_banner = Some(format!("Failed to open {}: {err}", path.display()));
        }

        controller
    }

    pub fn typography(&self) -> ReaderTypography {
        ReaderTypography::new(i32::from(self.font_size_pt))
    }

    pub fn engine_readiness(&self) -> EngineReadiness {
        self.backend.engine_readiness()
    }

    pub fn tick_frame(&mut self, now: Instant) -> bool {
        let mut changed = false;

        if self.intro.is_active()
            && self.intro.is_reduce_motion()
            && self.backend.engine_readiness().ready
            && self.apply_reduce_motion(true)
        {
            changed = true;
        }

        if self.intro.tick(now) {
            self.cuda_modal.maybe_prompt_on_first_interactive_frame();
            changed = true;
        }

        if self.compute_mode.is_connecting()
            && let Ok(next_mode) = self.cuda_modal.poll_connection_step(&self.backend)
            && next_mode != self.compute_mode
        {
            self.compute_mode = next_mode;
            self.model_settings = self.backend.model_settings();
            changed = true;
        }

        if self.playback.status == PlaybackStatus::Speaking
            && self.backend.poll_sentence_finished()
        {
            let _ = self.advance_sentence_during_playback();
            changed = true;
        }

        if let Some(active_export) = &self.wav_export
            && !active_export.finished
            && let Some(updated) = self.backend.poll_wav_export()
        {
            self.wav_export = Some(updated);
            changed = true;
        }

        changed
    }

    pub fn skip_intro(&mut self) -> bool {
        if self.intro.skip() {
            self.cuda_modal.maybe_prompt_on_first_interactive_frame();
            return true;
        }
        false
    }

    /// Synchronizes OS/app `reduce_motion` preference onto the launch intro:
    /// bypasses the intro as soon as the backend engine is ready, and otherwise keeps the intro frozen
    /// on its settled static frame (`phase = 0.0`, static waveform bars, no 16ms redraw timer).
    pub fn apply_reduce_motion(&mut self, reduce_motion: bool) -> bool {
        let ready = self.backend.engine_readiness().ready;
        if self.intro.set_reduce_motion(reduce_motion, ready) {
            self.cuda_modal.maybe_prompt_on_first_interactive_frame();
            return true;
        }
        false
    }

    pub fn set_theme(&mut self, theme: ReaderTheme) {
        self.theme = theme;
        let _ = self.backend.set_preferred_theme(theme);
    }

    pub fn cycle_theme(&mut self) {
        let next = self.theme.cycle_next();
        self.set_theme(next);
    }

    pub fn adjust_font_size(&mut self, delta: i32) {
        self.font_size_pt = step_font_size(self.font_size_pt, delta);
        let _ = self.backend.set_preferred_font_size_pt(self.font_size_pt);
    }

    pub fn adjust_pdf_zoom(&mut self, delta: f32) {
        self.pdf_zoom = ((self.pdf_zoom + delta) * 100.0).round() / 100.0;
        self.pdf_zoom = self.pdf_zoom.clamp(MIN_PDF_ZOOM, MAX_PDF_ZOOM);
    }

    pub fn reset_pdf_zoom_fit(&mut self) {
        self.pdf_zoom = 1.0;
    }

    pub fn open_document_path(&mut self, path: &Path) -> Result<()> {
        let _ = self.backend.stop_playback();
        let doc = self.backend.open_document(path)?;
        self.apply_loaded_document(doc);
        Ok(())
    }

    pub fn open_demo_document(&mut self, format: DocumentFormat) -> Result<()> {
        let _ = self.backend.stop_playback();
        let doc = self.backend.load_demo_document(format)?;
        self.apply_loaded_document(doc);
        Ok(())
    }

    pub fn open_library_entry(&mut self, document_id: &str) -> Result<()> {
        if document_id == "demo-epub-acoustics" {
            return self.open_demo_document(DocumentFormat::Epub);
        }
        if document_id == "demo-pdf-neural-audio" {
            return self.open_demo_document(DocumentFormat::Pdf);
        }
        if let Some(entry) = self.library.iter().find(|e| e.id == document_id).cloned() {
            return self.open_document_path(&entry.path);
        }
        Ok(())
    }

    pub fn close_current_document(&mut self) {
        let _ = self.stop_playback();
        self.current_doc = None;
        self.bookmarks.clear();
        self.search_hits.clear();
        self.library = self.backend.list_library();
    }

    pub fn remove_library_book(&mut self, document_id: &str) -> Result<()> {
        self.backend.remove_library_entry(document_id)?;
        self.library = self.backend.list_library();
        Ok(())
    }

    fn apply_loaded_document(&mut self, doc: LoadedDocument) {
        let sec = doc.initial_section.min(doc.sections.len().saturating_sub(1));
        let max_chunk = doc
            .sections
            .get(sec)
            .map(DocumentSection::total_chunks)
            .unwrap_or(1)
            .saturating_sub(1);
        let chunk = doc.initial_chunk.min(max_chunk);
        let doc_id = doc.id.clone();

        self.current_doc = Some(doc);
        self.current_section_index = sec;
        self.current_chunk_index = chunk;
        self.bookmarks = self.backend.list_bookmarks(&doc_id);
        self.library = self.backend.list_library();
        self.playback = self.backend.playback_snapshot();
        if !self.search_query.trim().is_empty() {
            self.search_hits = self.backend.search_document(&doc_id, &self.search_query);
        } else {
            self.search_hits.clear();
        }
        self.status_banner = None;
    }

    pub fn current_section(&self) -> Option<&DocumentSection> {
        self.current_doc
            .as_ref()
            .and_then(|doc| doc.sections.get(self.current_section_index))
    }

    pub fn current_chunk_text(&self) -> Option<&str> {
        self.current_section()
            .and_then(|sec| sec.chunk_text(self.current_chunk_index))
    }

    pub fn select_section(&mut self, section_index: usize) -> Result<()> {
        let Some(doc) = &self.current_doc else {
            return Ok(());
        };
        if section_index >= doc.sections.len() {
            return Ok(());
        }
        let was_speaking = self.playback.status == PlaybackStatus::Speaking;
        self.current_section_index = section_index;
        self.current_chunk_index = 0;
        let doc_id = doc.id.clone();
        self.backend.save_reading_progress(&doc_id, section_index, 0)?;
        self.library = self.backend.list_library();

        if was_speaking {
            self.narrate_current_sentence()?;
        } else {
            self.playback = self.backend.stop_playback()?;
        }
        Ok(())
    }

    pub fn prev_section(&mut self) -> Result<()> {
        if self.current_section_index > 0 {
            self.select_section(self.current_section_index - 1)?;
        }
        Ok(())
    }

    pub fn next_section(&mut self) -> Result<()> {
        if let Some(doc) = &self.current_doc
            && self.current_section_index + 1 < doc.sections.len()
        {
            self.select_section(self.current_section_index + 1)?;
        }
        Ok(())
    }

    /// Click any sentence (`SpeechChunk`) to immediately seek and start narration there.
    pub fn click_sentence(&mut self, chunk_index: usize) -> Result<()> {
        let Some(section) = self.current_section() else {
            return Ok(());
        };
        if chunk_index >= section.total_chunks() {
            return Ok(());
        }
        self.current_chunk_index = chunk_index;
        self.narrate_current_sentence()
    }

    pub fn narrate_current_sentence(&mut self) -> Result<()> {
        let (Some(doc), Some(text)) = (
            self.current_doc.as_ref().map(|d| d.id.clone()),
            self.current_chunk_text().map(ToOwned::to_owned),
        ) else {
            return Ok(());
        };
        self.playback = self.backend.start_playback(
            &doc,
            self.current_section_index,
            self.current_chunk_index,
            &text,
        )?;
        self.library = self.backend.list_library();
        Ok(())
    }

    pub fn toggle_play_pause(&mut self) -> Result<()> {
        if self.current_doc.is_none() {
            return Ok(());
        }
        match self.playback.status {
            PlaybackStatus::Speaking | PlaybackStatus::Buffering => {
                self.playback = self.backend.pause_playback()?;
            }
            PlaybackStatus::Paused => {
                self.playback = self.backend.resume_playback()?;
            }
            PlaybackStatus::Stopped => {
                self.narrate_current_sentence()?;
            }
        }
        Ok(())
    }

    pub fn stop_playback(&mut self) -> Result<()> {
        self.playback = self.backend.stop_playback()?;
        Ok(())
    }

    pub fn prev_sentence(&mut self) -> Result<()> {
        let Some(doc) = &self.current_doc else {
            return Ok(());
        };
        let was_speaking = self.playback.status == PlaybackStatus::Speaking;
        if self.current_chunk_index > 0 {
            self.current_chunk_index -= 1;
        } else if self.current_section_index > 0 {
            self.current_section_index -= 1;
            let prev_total = doc
                .sections
                .get(self.current_section_index)
                .map(DocumentSection::total_chunks)
                .unwrap_or(1);
            self.current_chunk_index = prev_total.saturating_sub(1);
        } else {
            return Ok(());
        }

        let doc_id = doc.id.clone();
        self.backend.save_reading_progress(
            &doc_id,
            self.current_section_index,
            self.current_chunk_index,
        )?;
        self.library = self.backend.list_library();

        if was_speaking {
            self.narrate_current_sentence()?;
        }
        Ok(())
    }

    pub fn next_sentence(&mut self) -> Result<()> {
        let Some(doc) = &self.current_doc else {
            return Ok(());
        };
        let was_speaking = self.playback.status == PlaybackStatus::Speaking;
        let current_total = doc
            .sections
            .get(self.current_section_index)
            .map(DocumentSection::total_chunks)
            .unwrap_or(0);

        if self.current_chunk_index + 1 < current_total {
            self.current_chunk_index += 1;
        } else if self.current_section_index + 1 < doc.sections.len() {
            self.current_section_index += 1;
            self.current_chunk_index = 0;
        } else {
            self.playback = self.backend.stop_playback()?;
            return Ok(());
        }

        let doc_id = doc.id.clone();
        self.backend.save_reading_progress(
            &doc_id,
            self.current_section_index,
            self.current_chunk_index,
        )?;
        self.library = self.backend.list_library();

        if was_speaking {
            self.narrate_current_sentence()?;
        }
        Ok(())
    }

    pub fn advance_sentence_during_playback(&mut self) -> Result<bool> {
        let Some(doc) = &self.current_doc else {
            return Ok(false);
        };
        let current_total = doc
            .sections
            .get(self.current_section_index)
            .map(DocumentSection::total_chunks)
            .unwrap_or(0);

        if self.current_chunk_index + 1 < current_total {
            self.current_chunk_index += 1;
            self.narrate_current_sentence()?;
            Ok(true)
        } else if self.current_section_index + 1 < doc.sections.len() {
            self.current_section_index += 1;
            self.current_chunk_index = 0;
            self.narrate_current_sentence()?;
            Ok(true)
        } else {
            self.playback = self.backend.stop_playback()?;
            Ok(false)
        }
    }

    pub fn step_speed(&mut self, delta: f32) -> Result<()> {
        let next = ((self.playback.speed + delta) * 100.0).round() / 100.0;
        self.playback = self.backend.set_playback_speed(next.clamp(0.50, 2.00))?;
        Ok(())
    }

    pub fn cycle_voice(&mut self) -> Result<()> {
        if self.voices.is_empty() {
            return Ok(());
        }
        let pos = self
            .voices
            .iter()
            .position(|v| v.id == self.playback.active_voice_id)
            .unwrap_or(0);
        let next_voice = self.voices[(pos + 1) % self.voices.len()].id.clone();
        self.playback = self.backend.set_voice(&next_voice)?;
        Ok(())
    }

    pub fn set_volume(&mut self, volume: f32) -> Result<()> {
        let clamped = volume.clamp(0.0, 1.0);
        if clamped > 0.0 {
            self.pre_mute_volume = clamped;
        }
        let muted = clamped == 0.0;
        self.playback = self.backend.set_playback_volume(clamped, muted)?;
        Ok(())
    }

    pub fn toggle_mute(&mut self) -> Result<()> {
        if self.playback.muted || self.playback.volume == 0.0 {
            let restored = if self.pre_mute_volume > 0.0 {
                self.pre_mute_volume
            } else {
                0.88
            };
            self.playback = self.backend.set_playback_volume(restored, false)?;
        } else {
            self.pre_mute_volume = self.playback.volume;
            self.playback = self.backend.set_playback_volume(0.0, true)?;
        }
        Ok(())
    }

    pub fn is_current_passage_bookmarked(&self) -> bool {
        self.bookmarks.iter().any(|b| {
            b.section_index == self.current_section_index
                && b.chunk_index == self.current_chunk_index
        })
    }

    pub fn toggle_current_bookmark(&mut self) -> Result<bool> {
        let (Some(doc_id), Some(sec_title), Some(excerpt)) = (
            self.current_doc.as_ref().map(|d| d.id.clone()),
            self.current_section().map(|s| s.title.clone()),
            self.current_chunk_text().map(ToOwned::to_owned),
        ) else {
            return Ok(false);
        };
        let added = self.backend.toggle_bookmark(
            &doc_id,
            self.current_section_index,
            &sec_title,
            self.current_chunk_index,
            &excerpt,
        )?;
        self.bookmarks = self.backend.list_bookmarks(&doc_id);
        Ok(added)
    }

    pub fn delete_bookmark(&mut self, bookmark_id: &str) -> Result<()> {
        let Some(doc_id) = self.current_doc.as_ref().map(|d| d.id.clone()) else {
            return Ok(());
        };
        self.backend.remove_bookmark(&doc_id, bookmark_id)?;
        self.bookmarks = self.backend.list_bookmarks(&doc_id);
        Ok(())
    }

    pub fn jump_to_passage(
        &mut self,
        section_index: usize,
        chunk_index: usize,
        start_narration: bool,
    ) -> Result<()> {
        let Some(doc) = &self.current_doc else {
            return Ok(());
        };
        if section_index >= doc.sections.len() {
            return Ok(());
        }
        let max_chunk = doc.sections[section_index]
            .total_chunks()
            .saturating_sub(1);
        self.current_section_index = section_index;
        self.current_chunk_index = chunk_index.min(max_chunk);
        let doc_id = doc.id.clone();
        self.backend.save_reading_progress(
            &doc_id,
            self.current_section_index,
            self.current_chunk_index,
        )?;
        self.library = self.backend.list_library();
        if start_narration {
            self.narrate_current_sentence()?;
        }
        Ok(())
    }

    pub fn update_search_query(&mut self, query: impl Into<String>) {
        self.search_query = query.into();
        if let Some(doc) = &self.current_doc {
            self.search_hits = self.backend.search_document(&doc.id, &self.search_query);
        } else {
            self.search_hits.clear();
        }
    }

    pub fn run_ocr_on_current_section(&mut self) -> Result<()> {
        let Some(doc_id) = self.current_doc.as_ref().map(|d| d.id.clone()) else {
            return Ok(());
        };
        let updated_section = self
            .backend
            .run_offline_ocr(&doc_id, self.current_section_index)?;
        if let Some(doc) = &mut self.current_doc
            && let Some(slot) = doc.sections.get_mut(self.current_section_index)
        {
            *slot = updated_section;
        }
        self.status_banner = Some("Offline OCR recovered text and added narratable blocks.".into());
        Ok(())
    }

    pub fn refresh_server_models(&mut self, backend_url: &str) -> Result<()> {
        self.model_catalog = self.backend.list_server_models(backend_url)?;
        self.model_settings = self.backend.model_settings();
        Ok(())
    }

    pub fn apply_model_config(&mut self, backend_url: String, model_id: String) -> Result<()> {
        self.model_settings = self.backend.apply_model_settings(ModelSettings {
            backend_url,
            model_id,
        })?;
        self.refresh_model_options()
    }

    pub fn select_catalog_model(&mut self, model_id: &str) -> Result<()> {
        let _ = self.backend.install_or_select_model(model_id)?;
        self.model_settings = self.backend.model_settings();
        self.refresh_model_options()
    }

    pub fn reset_model_default(&mut self) -> Result<()> {
        self.model_settings = self.backend.reset_model_to_local_default()?;
        self.refresh_model_options()
    }

    fn refresh_model_options(&mut self) -> Result<()> {
        self.voices = self.backend.list_voices();
        self.playback = self.backend.playback_snapshot();
        self.model_catalog = self
            .backend
            .list_server_models(&self.model_settings.backend_url)?;
        Ok(())
    }

    pub fn start_wav_export_to_path(&mut self, target_wav_path: &Path) -> Result<WavExportProgress> {
        let (Some(doc), Some(section)) = (
            self.current_doc.as_ref(),
            self.current_section().cloned(),
        ) else {
            anyhow::bail!("Open an EPUB or PDF document before exporting WAV audio.");
        };
        match self
            .backend
            .start_wav_export(&doc.id, &section, &doc.path, target_wav_path)
        {
            Ok(progress) => {
                self.wav_export = Some(progress.clone());
                self.active_modal = ActiveModal::WavExport;
                self.status_banner = None;
                Ok(progress)
            }
            Err(err) => {
                self.status_banner = Some(err.to_string());
                Err(err)
            }
        }
    }

    pub fn default_export_filename(&self) -> String {
        let Some(doc) = &self.current_doc else {
            return "phonon-chapter.wav".to_string();
        };
        let slug: String = doc
            .title
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_lowercase() } else { '-' })
            .collect();
        let clean = slug.trim_matches('-');
        format!(
            "{}-{}-{}.wav",
            if clean.is_empty() { "phonon" } else { clean },
            doc.format.section_noun().to_ascii_lowercase(),
            self.current_section_index + 1
        )
    }

    pub fn dismiss_cuda_modal(&mut self) -> Result<()> {
        self.cuda_modal.dismiss_modal(&self.backend)
    }

    /// Handles Escape key in priority order: Launch Intro -> Open Modals -> Stop Playback.
    pub fn handle_escape(&mut self) -> Result<()> {
        if self.intro.is_active() {
            self.skip_intro();
            return Ok(());
        }
        if self.cuda_modal.is_open {
            let _ = self.cuda_modal.dismiss_modal(&self.backend);
            return Ok(());
        }
        if self.active_modal != ActiveModal::None {
            self.active_modal = ActiveModal::None;
            return Ok(());
        }
        self.stop_playback()
    }

    /// Handles Escape while preserving the root window `FocusHandle`:
    /// if a `TextInput` currently holds focus, exits the input back to the root `FocusHandle` first;
    /// subsequent `Escape` presses advance through the modal/playback priority stack on the root focus.
    pub fn handle_escape_key(&mut self, text_input_focused: bool) -> Result<EscapeFocusAction> {
        if text_input_focused {
            return Ok(EscapeFocusAction::ExitTextInputToRootFocus);
        }
        self.handle_escape()?;
        Ok(EscapeFocusAction::HandledOnRootFocus)
    }

    pub fn shutdown(&mut self) -> Result<()> {
        let res = self.backend.shutdown_and_cleanup();
        self.compute_mode = self.backend.compute_mode();
        self.playback = self.backend.playback_snapshot();
        res
    }

    pub fn sentence_progress_label(&self) -> String {
        let Some(sec) = self.current_section() else {
            return "No active section".to_string();
        };
        let total = sec.total_chunks().max(1);
        let one_based = (self.current_chunk_index + 1).min(total);
        let pct = ((one_based as f32 / total as f32) * 100.0).round() as usize;
        format!("Sentence {one_based} of {total} • {pct}%")
    }

    pub fn active_voice_name(&self) -> String {
        self.voices
            .iter()
            .find(|v| v.id == self.playback.active_voice_id)
            .map(|v| v.name.clone())
            .unwrap_or_else(|| "Easton".to_string())
    }

    pub fn suggested_wav_target(&self) -> PathBuf {
        std::env::temp_dir().join(self.default_export_filename())
    }
}

/// Type alias matching GPUI state terminology alongside [`ReaderController`].
pub type ReaderAppState = ReaderController;
