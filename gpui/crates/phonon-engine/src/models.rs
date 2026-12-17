use std::collections::BTreeMap;
use std::fmt;
use std::path::PathBuf;
use std::str::FromStr;
use std::sync::RwLock;

use serde::{Deserialize, Deserializer, Serialize};

/// Current speech-chunk index schema version for margin-trimmed PDFs (`library_store.py` parity).
pub const SPEECH_INDEX_VERSION: i64 = 1;

/// Supported standalone ebook/document file formats.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DocumentFormat {
    Epub,
    Pdf,
}

impl DocumentFormat {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Epub => "epub",
            Self::Pdf => "pdf",
        }
    }

    /// Expected `speech_index_version` stored on `LibraryEntry` (`1` for PDF, `0` for EPUB).
    pub fn expected_speech_index_version(self) -> i64 {
        match self {
            Self::Epub => 0,
            Self::Pdf => SPEECH_INDEX_VERSION,
        }
    }
}

impl fmt::Display for DocumentFormat {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl FromStr for DocumentFormat {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.trim().trim_start_matches('.').to_ascii_lowercase().as_str() {
            "epub" => Ok(Self::Epub),
            "pdf" => Ok(Self::Pdf),
            other => Err(format!("Unsupported document format: '{other}'")),
        }
    }
}

/// Visual block classification within a chapter or PDF page.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum BlockKind {
    Heading,
    #[default]
    Paragraph,
    Quote,
    ListItem,
    Caption,
    Ocr,
}

impl BlockKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Heading => "heading",
            Self::Paragraph => "paragraph",
            Self::Quote => "quote",
            Self::ListItem => "list_item",
            Self::Caption => "caption",
            Self::Ocr => "ocr",
        }
    }
}

/// A single sentence-bounded TTS synthesis unit mapped back to its paragraph.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpeechChunk {
    pub chunk_index: usize,
    pub text: String,
    pub paragraph_index: usize,
    #[serde(default)]
    pub is_heading: bool,
    #[serde(default)]
    pub is_ocr: bool,
}

/// A visual paragraph, heading, quote, list item, caption, or OCR block within a section.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ParagraphBlock {
    pub index: usize,
    pub text: String,
    #[serde(default)]
    pub kind: BlockKind,
    #[serde(default)]
    pub heading_level: u8,
    #[serde(default)]
    pub chunk_indices: Vec<usize>,
}

fn default_image_media_type() -> String {
    "image/png".to_string()
}

/// An image or figure extracted from an EPUB chapter or PDF page.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EmbeddedImage {
    pub index: usize,
    pub name: String,
    #[serde(default)]
    pub alt: String,
    #[serde(default = "default_image_media_type")]
    pub media_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<Vec<u8>>,
    #[serde(default)]
    pub ocr_text: Option<String>,
}

/// A hierarchical Table of Contents / PDF Outline entry.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TocEntry {
    pub title: String,
    pub section_index: usize,
    #[serde(default)]
    pub level: usize,
    #[serde(default)]
    pub children: Vec<TocEntry>,
}

#[derive(Debug, Clone)]
struct SectionSearchIndex {
    chunk_count: usize,
    total_text_bytes: usize,
    first_ptr: usize,
    last_ptr: usize,
    section_lower: String,
    chunks_lower: Vec<String>,
}

#[derive(Default)]
struct LazySearchCache(RwLock<Option<SectionSearchIndex>>);

impl fmt::Debug for LazySearchCache {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("LazySearchCache(..)")
    }
}

impl Clone for LazySearchCache {
    fn clone(&self) -> Self {
        Self(RwLock::new(None))
    }
}

/// One logical unit of a document: an EPUB chapter or a PDF page.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct DocumentSection {
    pub index: usize,
    pub title: String,
    #[serde(default)]
    pub page_number: Option<usize>,
    #[serde(default)]
    pub paragraphs: Vec<ParagraphBlock>,
    #[serde(default)]
    pub chunks: Vec<SpeechChunk>,
    #[serde(default)]
    pub images: Vec<EmbeddedImage>,
    #[serde(default)]
    pub needs_ocr: bool,
    #[serde(default)]
    pub ocr_applied: bool,
    #[serde(skip)]
    search_cache: LazySearchCache,
}

impl PartialEq for DocumentSection {
    fn eq(&self, other: &Self) -> bool {
        self.index == other.index
            && self.title == other.title
            && self.page_number == other.page_number
            && self.paragraphs == other.paragraphs
            && self.chunks == other.chunks
            && self.images == other.images
            && self.needs_ocr == other.needs_ocr
            && self.ocr_applied == other.ocr_applied
    }
}

impl Eq for DocumentSection {}

impl DocumentSection {
    pub fn new(index: usize, title: impl Into<String>) -> Self {
        Self {
            index,
            title: title.into(),
            ..Self::default()
        }
    }

    /// Invalidate cached lowercase search strings after OCR or chunk mutation.
    pub fn invalidate_search_cache(&mut self) {
        if let Ok(slot) = self.search_cache.0.get_mut() {
            *slot = None;
        } else if let Ok(mut guard) = self.search_cache.0.write() {
            *guard = None;
        }
    }

    fn cache_signature(&self) -> (usize, usize, usize, usize) {
        let count = self.chunks.len();
        let total_bytes = self.chunks.iter().map(|c| c.text.len()).sum();
        let first_ptr = self
            .chunks
            .first()
            .map(|c| c.text.as_ptr() as usize)
            .unwrap_or(0);
        let last_ptr = self
            .chunks
            .last()
            .map(|c| c.text.as_ptr() as usize)
            .unwrap_or(0);
        (count, total_bytes, first_ptr, last_ptr)
    }

    fn build_search_index(&self) -> SectionSearchIndex {
        let (chunk_count, total_text_bytes, first_ptr, last_ptr) = self.cache_signature();
        let chunks_lower: Vec<String> = self
            .chunks
            .iter()
            .map(|c| {
                if c.text.is_ascii() {
                    c.text.to_ascii_lowercase()
                } else {
                    c.text.to_lowercase()
                }
            })
            .collect();
        // NUL separator prevents false multi-word matches across chunk boundaries while
        // allowing a single fast substring skip per non-matching section.
        let section_lower = chunks_lower.join("\0");
        SectionSearchIndex {
            chunk_count,
            total_text_bytes,
            first_ptr,
            last_ptr,
            section_lower,
            chunks_lower,
        }
    }

    fn with_search_index<R>(&self, f: impl FnOnce(&SectionSearchIndex) -> R) -> R {
        let sig = self.cache_signature();
        if let Ok(guard) = self.search_cache.0.read()
            && let Some(idx) = guard.as_ref()
            && (
                idx.chunk_count,
                idx.total_text_bytes,
                idx.first_ptr,
                idx.last_ptr,
            ) == sig
        {
            return f(idx);
        }

        let built = self.build_search_index();
        if let Ok(mut guard) = self.search_cache.0.write() {
            let slot = guard.insert(built);
            f(slot)
        } else {
            f(&built)
        }
    }

    /// Search speech chunks in this section using the cached NUL-delimited lowercase index.
    pub fn search(&self, query_lower: &str) -> Vec<SearchHit> {
        self.search_with_limit(query_lower, usize::MAX)
    }

    pub(crate) fn search_with_limit(&self, query_lower: &str, max_hits: usize) -> Vec<SearchHit> {
        if max_hits == 0 || self.chunks.is_empty() {
            return Vec::new();
        }
        let trimmed = query_lower.trim();
        if trimmed.is_empty() || trimmed.contains('\0') {
            return Vec::new();
        }
        let needle = if trimmed.is_ascii() {
            trimmed.to_ascii_lowercase()
        } else {
            trimmed.to_lowercase()
        };
        if needle.is_empty() {
            return Vec::new();
        }

        self.with_search_index(|index| {
            if !index.section_lower.contains(&needle) {
                return Vec::new();
            }
            let mut hits = Vec::new();
            for (chunk, haystack) in self.chunks.iter().zip(index.chunks_lower.iter()) {
                if let Some(byte_pos) = haystack.find(&needle) {
                    let snippet = build_case_insensitive_snippet(&chunk.text, &needle, byte_pos);
                    hits.push(SearchHit {
                        section_index: self.index,
                        section_title: self.title.clone(),
                        chunk_index: chunk.chunk_index,
                        snippet,
                    });
                    if hits.len() >= max_hits {
                        break;
                    }
                }
            }
            hits
        })
    }

    /// Return the joined NUL-delimited lowercase section index string (primarily for diagnostics/tests).
    pub fn lower_search_blob(&self) -> String {
        self.with_search_index(|idx| idx.section_lower.clone())
    }

    /// Plain display text joining non-empty paragraphs with blank lines.
    pub fn plain_text(&self) -> String {
        let mut out = String::new();
        for p in &self.paragraphs {
            if !p.text.trim().is_empty() {
                if !out.is_empty() {
                    out.push_str("\n\n");
                }
                out.push_str(&p.text);
            }
        }
        out
    }

    pub fn total_chunks(&self) -> usize {
        self.chunks.len()
    }

    pub fn char_count(&self) -> usize {
        self.chunks.iter().map(|c| c.text.chars().count()).sum()
    }
}

fn build_case_insensitive_snippet(text: &str, needle_lower: &str, lower_byte_pos: usize) -> String {
    if text.is_ascii() && needle_lower.is_ascii() {
        let start = lower_byte_pos.saturating_sub(40);
        let end = (lower_byte_pos + needle_lower.len() + 60).min(text.len());
        let prefix = if start > 0 { "…" } else { "" };
        let suffix = if end < text.len() { "…" } else { "" };
        return format!("{prefix}{}{suffix}", text[start..end].trim());
    }

    // Map byte offsets in `text.to_lowercase()` back to exact character indices in `text`.
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let total_chars = chars.len();
    if total_chars == 0 {
        return String::new();
    }

    let lower_end_byte = lower_byte_pos + needle_lower.len();
    let mut cur_lower_bytes = 0usize;
    let mut match_start_char = 0usize;
    let mut match_end_char = total_chars;
    let mut found_start = false;

    for (char_idx, &(_, ch)) in chars.iter().enumerate() {
        let char_lower_len: usize = ch.to_lowercase().map(char::len_utf8).sum();
        let next_lower_bytes = cur_lower_bytes + char_lower_len;
        if !found_start && next_lower_bytes > lower_byte_pos {
            match_start_char = char_idx;
            found_start = true;
        }
        if found_start && next_lower_bytes >= lower_end_byte {
            match_end_char = char_idx + 1;
            break;
        }
        cur_lower_bytes = next_lower_bytes;
    }

    let start_char = match_start_char.saturating_sub(40);
    let end_char = (match_end_char + 60).min(total_chars);
    let start_byte = chars[start_char].0;
    let end_byte = if end_char < total_chars {
        chars[end_char].0
    } else {
        text.len()
    };

    let prefix = if start_char > 0 { "…" } else { "" };
    let suffix = if end_char < total_chars { "…" } else { "" };
    format!("{prefix}{}{suffix}", text[start_byte..end_byte].trim())
}

fn build_exact_snippet(text: &str, byte_pos: usize, needle_byte_len: usize) -> String {
    if text.is_ascii() {
        let start = byte_pos.saturating_sub(40);
        let end = (byte_pos + needle_byte_len + 60).min(text.len());
        let prefix = if start > 0 { "…" } else { "" };
        let suffix = if end < text.len() { "…" } else { "" };
        return format!("{prefix}{}{suffix}", text[start..end].trim());
    }

    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let total_chars = chars.len();
    let match_start_char = chars
        .partition_point(|&(b, _)| b < byte_pos)
        .min(total_chars.saturating_sub(1));
    let match_end_char = chars
        .partition_point(|&(b, _)| b < byte_pos + needle_byte_len)
        .min(total_chars);

    let start_char = match_start_char.saturating_sub(40);
    let end_char = (match_end_char + 60).min(total_chars);
    let start_byte = chars[start_char].0;
    let end_byte = if end_char < total_chars {
        chars[end_char].0
    } else {
        text.len()
    };
    let prefix = if start_char > 0 { "…" } else { "" };
    let suffix = if end_char < total_chars { "…" } else { "" };
    format!("{prefix}{}{suffix}", text[start_byte..end_byte].trim())
}

fn default_author() -> String {
    "Unknown Author".to_string()
}

fn default_language() -> String {
    "en".to_string()
}

/// Book or PDF document metadata.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentMetadata {
    pub title: String,
    pub format: DocumentFormat,
    pub file_path: PathBuf,
    #[serde(default = "default_author")]
    pub author: String,
    #[serde(default = "default_language")]
    pub language: String,
    #[serde(default)]
    pub page_count: Option<usize>,
    #[serde(default)]
    pub chapter_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover_image: Option<Vec<u8>>,
    #[serde(default)]
    pub publisher: String,
    #[serde(default)]
    pub description: String,
}

/// A full-text search result pointing to an exact section and speech chunk.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SearchHit {
    pub section_index: usize,
    pub section_title: String,
    pub chunk_index: usize,
    pub snippet: String,
}

/// A saved user bookmark inside a document.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BookmarkEntry {
    pub section_index: usize,
    pub chunk_index: usize,
    pub label: String,
    #[serde(default)]
    pub created_iso: String,
}

fn default_voice() -> String {
    "Easton".to_string()
}

fn default_speed() -> f64 {
    1.0
}

fn default_volume() -> f64 {
    1.0
}

fn default_theme() -> String {
    "light".to_string()
}

fn default_font_size() -> u32 {
    16
}

fn default_true() -> bool {
    true
}

fn default_pdf_view_mode() -> String {
    "split".to_string()
}

/// Persistent recent-document entry and reading resume position.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LibraryEntry {
    pub file_path: String,
    pub title: String,
    #[serde(default = "default_author")]
    pub author: String,
    pub format: String,
    #[serde(default)]
    pub last_section_index: usize,
    #[serde(default)]
    pub last_chunk_index: usize,
    #[serde(default)]
    pub total_sections: usize,
    #[serde(default = "default_voice")]
    pub voice: String,
    #[serde(default = "default_speed")]
    pub speed: f64,
    #[serde(default)]
    pub last_opened_iso: String,
    #[serde(default)]
    pub bookmarks: Vec<BookmarkEntry>,
    #[serde(default)]
    pub speech_index_version: i64,
}

/// Complete parsed representation of an EPUB or PDF file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ParsedDocument {
    pub metadata: DocumentMetadata,
    pub sections: Vec<DocumentSection>,
    #[serde(default)]
    pub toc: Vec<TocEntry>,
    #[serde(default)]
    pub previous_speech_indices: BTreeMap<usize, BTreeMap<usize, usize>>,
}

impl ParsedDocument {
    pub fn total_sections(&self) -> usize {
        self.sections.len()
    }

    pub fn total_chunks(&self) -> usize {
        self.sections.iter().map(|s| s.chunks.len()).sum()
    }

    /// Case-insensitive full-text search across all speech chunks in the document.
    pub fn search(&self, query: &str, max_hits: usize) -> Vec<SearchHit> {
        let trimmed = query.trim();
        if trimmed.is_empty() || trimmed.contains('\0') || max_hits == 0 {
            return Vec::new();
        }
        let query_lower = if trimmed.is_ascii() {
            trimmed.to_ascii_lowercase()
        } else {
            trimmed.to_lowercase()
        };

        let mut hits = Vec::new();
        for section in &self.sections {
            let remaining = max_hits.saturating_sub(hits.len());
            if remaining == 0 {
                break;
            }
            let mut sec_hits = section.search_with_limit(&query_lower, remaining);
            hits.append(&mut sec_hits);
            if hits.len() >= max_hits {
                hits.truncate(max_hits);
                break;
            }
        }
        hits
    }

    /// Case-sensitive full-text search across all speech chunks in the document.
    pub fn search_case_sensitive(&self, query: &str, max_hits: usize) -> Vec<SearchHit> {
        let needle = query.trim();
        if needle.is_empty() || max_hits == 0 {
            return Vec::new();
        }

        let mut hits = Vec::new();
        for section in &self.sections {
            for chunk in &section.chunks {
                if let Some(pos) = chunk.text.find(needle) {
                    let snippet = build_exact_snippet(&chunk.text, pos, needle.len());
                    hits.push(SearchHit {
                        section_index: section.index,
                        section_title: section.title.clone(),
                        chunk_index: chunk.chunk_index,
                        snippet,
                    });
                    if hits.len() >= max_hits {
                        return hits;
                    }
                }
            }
        }
        hits
    }
}

fn deserialize_lenient_font_size<'de, D>(deserializer: D) -> Result<u32, D::Error>
where
    D: Deserializer<'de>,
{
    let val = Option::<serde_json::Value>::deserialize(deserializer)?;
    let parsed = match val {
        Some(serde_json::Value::Number(n)) => n
            .as_i64()
            .or_else(|| n.as_f64().map(|f| f.round() as i64))
            .filter(|&v| v > 0)
            .map(|v| v as u32),
        Some(serde_json::Value::String(s)) => s.trim().parse::<u32>().ok().filter(|&v| v > 0),
        _ => None,
    };
    Ok(parsed.unwrap_or_else(default_font_size))
}

fn deserialize_lenient_speed<'de, D>(deserializer: D) -> Result<f64, D::Error>
where
    D: Deserializer<'de>,
{
    let val = Option::<serde_json::Value>::deserialize(deserializer)?;
    let parsed = match val {
        Some(serde_json::Value::Number(n)) => n.as_f64().filter(|v| v.is_finite() && *v > 0.0),
        Some(serde_json::Value::String(s)) => s
            .trim()
            .parse::<f64>()
            .ok()
            .filter(|v| v.is_finite() && *v > 0.0),
        _ => None,
    };
    Ok(parsed.unwrap_or_else(default_speed))
}

fn deserialize_lenient_volume<'de, D>(deserializer: D) -> Result<f64, D::Error>
where
    D: Deserializer<'de>,
{
    let val = Option::<serde_json::Value>::deserialize(deserializer)?;
    let parsed = match val {
        Some(serde_json::Value::Number(n)) => n.as_f64().filter(|v| v.is_finite() && *v >= 0.0),
        Some(serde_json::Value::String(s)) => s
            .trim()
            .parse::<f64>()
            .ok()
            .filter(|v| v.is_finite() && *v >= 0.0),
        _ => None,
    };
    Ok(parsed.unwrap_or_else(default_volume))
}

/// Persistent desktop reader preferences (`DEFAULT_PREFERENCES` + speech/CUDA + round-trip extra keys).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReaderPreferences {
    #[serde(default = "default_theme")]
    pub theme: String,
    #[serde(
        default = "default_font_size",
        deserialize_with = "deserialize_lenient_font_size"
    )]
    pub font_size: u32,
    #[serde(default = "default_voice")]
    pub voice: String,
    #[serde(
        default = "default_speed",
        deserialize_with = "deserialize_lenient_speed"
    )]
    pub speed: f64,
    #[serde(
        default = "default_volume",
        deserialize_with = "deserialize_lenient_volume"
    )]
    pub volume: f64,
    #[serde(default = "default_true")]
    pub auto_advance_sections: bool,
    #[serde(default)]
    pub auto_ocr_scanned_pdf: bool,
    #[serde(default = "default_pdf_view_mode")]
    pub pdf_view_mode: String,

    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speech_backend: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speech_model: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speech_model_voice: Option<String>,

    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cuda_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cuda_address: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cuda_prompt_dismissed: Option<bool>,

    #[serde(flatten, default)]
    pub extra: BTreeMap<String, serde_json::Value>,
}

impl Default for ReaderPreferences {
    fn default() -> Self {
        Self {
            theme: default_theme(),
            font_size: default_font_size(),
            voice: default_voice(),
            speed: default_speed(),
            volume: default_volume(),
            auto_advance_sections: true,
            auto_ocr_scanned_pdf: false,
            pdf_view_mode: default_pdf_view_mode(),
            speech_backend: None,
            speech_model: None,
            speech_model_voice: None,
            cuda_mode: None,
            cuda_address: None,
            cuda_prompt_dismissed: None,
            extra: BTreeMap::new(),
        }
    }
}

impl ReaderPreferences {
    /// Convert preferences into a JSON object map preserving all standard, speech, CUDA, and extra fields.
    pub fn to_json_map(&self) -> serde_json::Map<String, serde_json::Value> {
        match serde_json::to_value(self) {
            Ok(serde_json::Value::Object(map)) => map,
            _ => serde_json::Map::new(),
        }
    }

    /// Reconstruct `ReaderPreferences` from a raw JSON map, merging missing standard keys with defaults.
    pub fn from_json_map(map: &serde_json::Map<String, serde_json::Value>) -> Self {
        serde_json::from_value(serde_json::Value::Object(map.clone())).unwrap_or_default()
    }

    /// Apply a partial JSON object patch in-place, preserving all unmentioned fields and extra keys.
    pub fn apply_patch(&mut self, patch: &serde_json::Map<String, serde_json::Value>) {
        let mut map = self.to_json_map();
        for (k, v) in patch {
            map.insert(k.clone(), v.clone());
        }
        *self = Self::from_json_map(&map);
    }

    /// Active voice accounting for an active custom/remote `speech_model`.
    pub fn active_voice(&self) -> &str {
        let has_model = match &self.speech_model {
            Some(serde_json::Value::Object(obj)) => !obj.is_empty(),
            Some(serde_json::Value::Null) | None => false,
            Some(_) => true,
        };
        if has_model {
            self.speech_model_voice
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or("default")
        } else {
            let trimmed = self.voice.trim();
            if trimmed.is_empty() {
                "Easton"
            } else {
                trimmed
            }
        }
    }
}
