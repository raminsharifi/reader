use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::process::Command;
use std::sync::OnceLock;

use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{ExtendedColorType, ImageEncoder, Rgba, RgbaImage};
use lopdf::content::Content;
use lopdf::{Dictionary, Document, Object, ObjectId};
use regex::Regex;

use crate::chunker::{DEFAULT_MAX_CHARS, build_paragraphs_and_chunks};
use crate::error::{EngineError, EngineResult};
use crate::models::{
    BlockKind, DocumentFormat, DocumentMetadata, DocumentSection, ParsedDocument, TocEntry,
};

const GENERIC_TITLES: &[&str] = &[
    "",
    "untitled",
    "untitled document",
    "unknown",
    "none",
    "null",
];

const MINOR_TITLE_WORDS: &[&str] = &[
    "a", "an", "and", "as", "at", "but", "by", "for", "from", "in", "into", "nor", "of", "on",
    "onto", "or", "per", "the", "to", "up", "via", "vs", "vs.", "with",
];

const TRAILING_CONTINUATION_WORDS: &[&str] = &[
    "a", "an", "and", "are", "as", "at", "be", "been", "being", "but", "by", "can", "could", "did",
    "do", "does", "for", "from", "had", "has", "have", "in", "into", "is", "may", "might", "must",
    "nor", "of", "on", "onto", "or", "shall", "should", "so", "that", "the", "to", "upon", "was",
    "were", "which", "who", "whom", "whose", "will", "with", "would", "yet",
];

const MARGIN_HEIGHT_FRACTION: f64 = 0.10;
const NEARBY_PAGE_OFFSETS: [isize; 4] = [-2, -1, 1, 2];

struct PdfRegexes {
    page_num_1: Regex,
    page_num_2: Regex,
    page_num_3: Regex,
    page_num_4: Regex,
    leading_page_label: Regex,
    trailing_page_label: Regex,
    dehyphenate: Regex,
    soft_hyphen: Regex,
    bullet_line: Regex,
    structural_heading: Regex,
    numbered_heading_prefix: Regex,
    sentence_terminal: Regex,
    trailing_non_alpha: Regex,
}

fn compile_pdf_re(pat: &str) -> Regex {
    match Regex::new(pat) {
        Ok(r) => r,
        Err(_) => unreachable!(),
    }
}

fn pdf_regexes() -> &'static PdfRegexes {
    static RE: OnceLock<PdfRegexes> = OnceLock::new();
    RE.get_or_init(|| {
        let page_label = r"(?:page|pg\.?|p\.)\s*\d{1,5}(?:\s*(?:of|/)\s*\d{1,5})?";
        let margin_sep = r"(?:\s*[|·•–—]\s*|\s+-\s+)";
        PdfRegexes {
            page_num_1: compile_pdf_re(r"^\d{1,5}$"),
            page_num_2: compile_pdf_re(
                r"^(?:[-–—•*]{1,2}\s*\d{1,5}\s*[-–—•*]{1,2}|\[\s*\d{1,5}\s*\]|\(\s*\d{1,5}\s*\))$",
            ),
            page_num_3: compile_pdf_re(
                r"(?i)^(?:page|pg\.?|p\.)\s*\d{1,5}(?:\s*(?:of|/)\s*\d{1,5})?$",
            ),
            page_num_4: compile_pdf_re(r"(?i)^\d{1,5}\s*(?:of|/)\s*\d{1,5}$"),
            leading_page_label: compile_pdf_re(&format!(
                r"(?i)^(?:{page_label}(?:{margin_sep}|\s+)|\d{{1,5}}{margin_sep})"
            )),
            trailing_page_label: compile_pdf_re(&format!(
                r"(?i)(?:(?:{margin_sep}|\s+){page_label}|{margin_sep}\d{{1,5}})$"
            )),
            dehyphenate: compile_pdf_re(r"([A-Za-z])[-\u{00ad}][ \t]*\r?\n\s*([a-z])"),
            soft_hyphen: compile_pdf_re(r"([A-Za-z])[\u{fffe}\x02]\s*([a-z])"),
            bullet_line: compile_pdf_re(r"^\s*(?:[•◦▪▸]\s*|[-*]\s+)(.+)$"),
            structural_heading: compile_pdf_re(
                r"(?i)^(?:(?:chapter|section|part|appendix)\s+(?:[A-Z0-9]+|[IVXLCDM]+)\b.*|(?:abstract|introduction|background|methods|methodology|results|discussion|conclusion|conclusions|summary|references|bibliography|acknowledgements|acknowledgments|preface|foreword|prologue|epilogue)\b.*|(?:\d+(?:\.\d+){0,3}[.)]?|[IVXLCDM]+\.)\s+[A-Z].*)$",
            ),
            numbered_heading_prefix: compile_pdf_re(
                r"^(?:\d+(?:\.\d+){0,3}[.)]?|[IVXLCDM]+\.)\s+(\S+)",
            ),
            sentence_terminal: compile_pdf_re(r#"[.!?…]["'”’)\]]*$"#),
            trailing_non_alpha: compile_pdf_re(r"[^A-Za-z]+$"),
        }
    })
}

/// Parse a local PDF file 100% offline into sections, chunks, metadata, and hierarchical TOC.
pub fn parse_pdf(path: &Path) -> EngineResult<ParsedDocument> {
    parse_pdf_with_options(path, DEFAULT_MAX_CHARS)
}

/// Parse a local PDF file with a custom maximum speech chunk character length.
pub fn parse_pdf_with_options(path: &Path, max_chars: usize) -> EngineResult<ParsedDocument> {
    let meta_fs = std::fs::metadata(path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            EngineError::DocumentNotFound(path.to_path_buf())
        } else {
            EngineError::Parse(format!("Unable to access PDF '{}': {e}", path.display()))
        }
    })?;
    if !meta_fs.is_file() {
        return Err(EngineError::DocumentNotFound(path.to_path_buf()));
    }
    if meta_fs.len() == 0 {
        return Err(EngineError::Parse(format!(
            "PDF file is empty: {}",
            path.display()
        )));
    }

    let resolved_path = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let mut doc = Document::load(&resolved_path).map_err(|e| {
        EngineError::Parse(format!(
            "Failed to parse PDF '{}': {e}",
            resolved_path.display()
        ))
    })?;

    if doc.is_encrypted() && doc.decrypt("").is_err() {
        return Err(EngineError::Parse(format!(
            "PDF '{}' is encrypted with a password and cannot be opened.",
            resolved_path.display()
        )));
    }

    let pages_btree = doc.get_pages();
    if pages_btree.is_empty() {
        return Err(EngineError::Parse(format!(
            "PDF '{}' contains no pages.",
            resolved_path.display()
        )));
    }

    let page_ids: Vec<ObjectId> = pages_btree.values().copied().collect();
    let page_count = page_ids.len();
    let mut obj_to_page_idx: HashMap<ObjectId, usize> = HashMap::with_capacity(page_count);
    for (idx, &oid) in page_ids.iter().enumerate() {
        obj_to_page_idx.insert(oid, idx);
    }

    let (raw_title, raw_author) = extract_pdf_info_metadata(&doc);
    let cleaned_title = raw_title
        .replace('\0', "")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let fallback_stem = resolved_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    let title = if GENERIC_TITLES.contains(&cleaned_title.to_ascii_lowercase().as_str()) {
        fallback_stem
    } else {
        cleaned_title
    };

    let cleaned_author = raw_author
        .replace('\0', "")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let author = if cleaned_author.is_empty() {
        "Unknown Author".to_string()
    } else {
        cleaned_author
    };

    let outline_entries = extract_pdf_outlines(&doc, &obj_to_page_idx, page_count);
    let mut first_bookmark_by_page: HashMap<usize, String> = HashMap::new();
    collect_first_bookmark_per_page(&outline_entries, &mut first_bookmark_by_page);

    let toc = if !outline_entries.is_empty() {
        outline_entries
    } else {
        (0..page_count)
            .map(|idx| TocEntry {
                title: format!("Page {}", idx + 1),
                section_index: idx,
                level: 0,
                children: Vec::new(),
            })
            .collect()
    };

    let mut pages_raw: BTreeMap<usize, (String, Option<(String, String)>)> = BTreeMap::new();
    for (page_idx, &page_id) in page_ids.iter().enumerate() {
        let (page_text, margins) = extract_page_text_and_margins(&doc, page_id, page_count > 1);
        pages_raw.insert(page_idx, (page_text, margins));
    }

    let cleaned_pages = if page_count > 1 {
        remove_running_margins(&pages_raw)
    } else {
        pages_raw
            .iter()
            .map(|(&idx, (txt, _))| (idx, txt.clone()))
            .collect()
    };

    let mut sections = Vec::with_capacity(page_count);
    let mut previous_speech_indices: BTreeMap<usize, BTreeMap<usize, usize>> = BTreeMap::new();

    for (page_idx, cleaned_text) in &cleaned_pages {
        let mut section_title = format!("Page {}", page_idx + 1);
        if let Some(bm_title) = first_bookmark_by_page.get(page_idx) {
            section_title.push_str(" — ");
            section_title.push_str(bm_title);
        }

        let blocks = normalize_pdf_page_text(cleaned_text);
        let (paragraphs, chunks) = build_paragraphs_and_chunks(&blocks, max_chars, false);

        if let Some((orig_text, _)) = pages_raw.get(page_idx)
            && orig_text != cleaned_text
            && !chunks.is_empty()
        {
            let orig_blocks = normalize_pdf_page_text(orig_text);
            let (_, prev_chunks) = build_paragraphs_and_chunks(&orig_blocks, max_chars, false);
            let before_texts: Vec<&str> = prev_chunks.iter().map(|c| c.text.as_str()).collect();
            let after_texts: Vec<&str> = chunks.iter().map(|c| c.text.as_str()).collect();
            let remap = compute_previous_speech_indices(&before_texts, &after_texts);
            if !remap.is_empty() {
                previous_speech_indices.insert(*page_idx, remap);
            }
        }

        let needs_ocr = chunks.is_empty();
        let mut section = DocumentSection::new(*page_idx, section_title);
        section.page_number = Some(*page_idx + 1);
        section.paragraphs = paragraphs;
        section.chunks = chunks;
        section.needs_ocr = needs_ocr;
        section.ocr_applied = false;
        sections.push(section);
    }

    let cover_image = render_pdf_page_png_with_sections(
        &resolved_path,
        0,
        0.5,
        sections.first(),
        page_count,
    )
    .ok();

    let metadata = DocumentMetadata {
        title,
        format: DocumentFormat::Pdf,
        file_path: resolved_path,
        author,
        language: "en".to_string(),
        page_count: Some(page_count),
        chapter_count: page_count,
        cover_image,
        publisher: String::new(),
        description: String::new(),
    };

    Ok(ParsedDocument {
        metadata,
        sections,
        toc,
        previous_speech_indices,
    })
}

fn resolve_obj<'a>(doc: &'a Document, obj: &'a Object) -> Option<&'a Object> {
    match obj {
        Object::Reference(id) => doc.get_object(*id).ok(),
        other => Some(other),
    }
}

fn resolve_dict<'a>(doc: &'a Document, obj: &'a Object) -> Option<&'a Dictionary> {
    match resolve_obj(doc, obj)? {
        Object::Dictionary(d) => Some(d),
        Object::Stream(s) => Some(&s.dict),
        _ => None,
    }
}

fn obj_as_f64(obj: &Object) -> Option<f64> {
    match obj {
        Object::Integer(i) => Some(*i as f64),
        Object::Real(r) => Some((*r) as f64),
        _ => None,
    }
}

/// Decode a PDF Info / Outline string supporting UTF-16BE BOM, UTF-16LE BOM, UTF-8, and PDFDocEncoding.
pub fn decode_pdf_text_string(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let units = bytes[2..]
            .chunks_exact(2)
            .map(|c| u16::from_be_bytes([c[0], c[1]]));
        return char::decode_utf16(units)
            .map(|r| r.unwrap_or('\u{FFFD}'))
            .filter(|&c| c != '\0')
            .collect();
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        let units = bytes[2..]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]));
        return char::decode_utf16(units)
            .map(|r| r.unwrap_or('\u{FFFD}'))
            .filter(|&c| c != '\0')
            .collect();
    }
    if let Ok(utf8) = std::str::from_utf8(bytes) {
        return utf8.replace('\0', "");
    }
    bytes
        .iter()
        .copied()
        .filter(|&b| b != 0)
        .map(pdf_doc_encoding_char)
        .collect()
}

fn pdf_doc_encoding_char(b: u8) -> char {
    match b {
        0x80 => '•',
        0x81 => '†',
        0x82 => '‡',
        0x83 => '…',
        0x84 => '—',
        0x85 => '–',
        0x86 => 'ƒ',
        0x87 => '⁄',
        0x88 => '‹',
        0x89 => '›',
        0x8A => '−',
        0x8B => '‰',
        0x8C => '„',
        0x8D => '“',
        0x8E => '”',
        0x8F => '‘',
        0x90 => '’',
        0x91 => '‚',
        0x92 => '™',
        0x93 => 'ﬁ',
        0x94 => 'ﬂ',
        0x95 => 'Ł',
        0x96 => 'Œ',
        0x97 => 'Š',
        0x98 => 'Ÿ',
        0x99 => 'Ž',
        0x9A => 'ı',
        0x9B => 'ł',
        0x9C => 'œ',
        0x9D => 'š',
        0x9E => 'ž',
        0xA0 => '€',
        other => other as char,
    }
}

fn extract_pdf_info_metadata(doc: &Document) -> (String, String) {
    let Ok(info_ref) = doc.trailer.get(b"Info") else {
        return (String::new(), String::new());
    };
    let Some(info_dict) = resolve_dict(doc, info_ref) else {
        return (String::new(), String::new());
    };
    let get_str = |key: &[u8]| -> String {
        info_dict
            .get(key)
            .ok()
            .and_then(|o| resolve_obj(doc, o))
            .and_then(|o| match o {
                Object::String(bytes, _) => Some(decode_pdf_text_string(bytes)),
                Object::Name(bytes) => Some(decode_pdf_text_string(bytes)),
                _ => None,
            })
            .unwrap_or_default()
    };
    (get_str(b"Title"), get_str(b"Author"))
}

fn extract_pdf_outlines(
    doc: &Document,
    obj_to_page_idx: &HashMap<ObjectId, usize>,
    page_count: usize,
) -> Vec<TocEntry> {
    let Ok(root_ref) = doc.trailer.get(b"Root") else {
        return Vec::new();
    };
    let Some(catalog) = resolve_dict(doc, root_ref) else {
        return Vec::new();
    };
    let Ok(outlines_ref) = catalog.get(b"Outlines") else {
        return Vec::new();
    };
    let Some(outlines_dict) = resolve_dict(doc, outlines_ref) else {
        return Vec::new();
    };
    let Ok(first_obj) = outlines_dict.get(b"First") else {
        return Vec::new();
    };

    let mut visited = HashSet::new();
    walk_outline_siblings(
        doc,
        catalog,
        first_obj,
        obj_to_page_idx,
        page_count,
        0,
        &mut visited,
    )
}

fn walk_outline_siblings(
    doc: &Document,
    catalog: &Dictionary,
    start_obj: &Object,
    obj_to_page_idx: &HashMap<ObjectId, usize>,
    page_count: usize,
    level: usize,
    visited: &mut HashSet<ObjectId>,
) -> Vec<TocEntry> {
    if level > 32 {
        return Vec::new();
    }
    let mut entries = Vec::new();
    let mut current_opt = Some(start_obj);
    let mut steps = 0usize;

    while let Some(cur_obj) = current_opt {
        steps += 1;
        if steps > 10_000 {
            break;
        }
        if let Object::Reference(oid) = cur_obj
            && !visited.insert(*oid)
        {
            break;
        }
        let Some(item_dict) = resolve_dict(doc, cur_obj) else {
            break;
        };

        let raw_title = item_dict
            .get(b"Title")
            .ok()
            .and_then(|o| resolve_obj(doc, o))
            .and_then(|o| match o {
                Object::String(b, _) | Object::Name(b) => Some(decode_pdf_text_string(b)),
                _ => None,
            })
            .unwrap_or_default();

        let dest_page = resolve_outline_item_page(doc, catalog, item_dict, obj_to_page_idx);

        let children = if let Ok(child_first) = item_dict.get(b"First") {
            walk_outline_siblings(
                doc,
                catalog,
                child_first,
                obj_to_page_idx,
                page_count,
                level + 1,
                visited,
            )
        } else {
            Vec::new()
        };

        let resolved_sec = dest_page
            .map(|p| p.min(page_count.saturating_sub(1)))
            .or_else(|| children.first().map(|c| c.section_index));

        if let Some(section_index) = resolved_sec {
            let clean_title = raw_title
                .replace('\0', "")
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ");
            entries.push(TocEntry {
                title: if clean_title.is_empty() {
                    format!("Page {}", section_index + 1)
                } else {
                    clean_title
                },
                section_index,
                level,
                children,
            });
        }

        current_opt = item_dict.get(b"Next").ok();
    }

    entries
}

fn resolve_outline_item_page(
    doc: &Document,
    catalog: &Dictionary,
    item_dict: &Dictionary,
    obj_to_page_idx: &HashMap<ObjectId, usize>,
) -> Option<usize> {
    if let Ok(dest_obj) = item_dict.get(b"Dest")
        && let Some(p) = resolve_dest_object(doc, catalog, dest_obj, obj_to_page_idx, 0)
    {
        return Some(p);
    }
    if let Ok(action_ref) = item_dict.get(b"A")
        && let Some(action_dict) = resolve_dict(doc, action_ref)
    {
        let is_goto = action_dict
            .get(b"S")
            .ok()
            .and_then(|o| resolve_obj(doc, o))
            .map(|o| matches!(o, Object::Name(n) if n == b"GoTo"))
            .unwrap_or(true);
        if is_goto
            && let Ok(d_obj) = action_dict.get(b"D")
        {
            return resolve_dest_object(doc, catalog, d_obj, obj_to_page_idx, 0);
        }
    }
    None
}

fn resolve_dest_object(
    doc: &Document,
    catalog: &Dictionary,
    dest_obj: &Object,
    obj_to_page_idx: &HashMap<ObjectId, usize>,
    depth: usize,
) -> Option<usize> {
    if depth > 6 {
        return None;
    }
    let resolved = resolve_obj(doc, dest_obj)?;
    match resolved {
        Object::Array(arr) => match arr.first()? {
            Object::Reference(page_oid) => obj_to_page_idx.get(page_oid).copied(),
            Object::Integer(idx) if *idx >= 0 => Some(*idx as usize),
            _ => None,
        },
        Object::Dictionary(d) => {
            let inner_d = d.get(b"D").ok()?;
            resolve_dest_object(doc, catalog, inner_d, obj_to_page_idx, depth + 1)
        }
        Object::Name(name) | Object::String(name, _) => {
            if let Ok(dests_ref) = catalog.get(b"Dests")
                && let Some(dests_dict) = resolve_dict(doc, dests_ref)
                && let Ok(found) = dests_dict.get(name)
            {
                return resolve_dest_object(doc, catalog, found, obj_to_page_idx, depth + 1);
            }
            if let Ok(names_ref) = catalog.get(b"Names")
                && let Some(names_dict) = resolve_dict(doc, names_ref)
                && let Ok(dests_tree_ref) = names_dict.get(b"Dests")
                && let Some(dests_tree) = resolve_dict(doc, dests_tree_ref)
                && let Some(found) = lookup_name_tree(doc, dests_tree, name, 0)
            {
                return resolve_dest_object(doc, catalog, found, obj_to_page_idx, depth + 1);
            }
            None
        }
        _ => None,
    }
}

fn lookup_name_tree<'a>(
    doc: &'a Document,
    node: &'a Dictionary,
    target: &[u8],
    depth: usize,
) -> Option<&'a Object> {
    if depth > 16 {
        return None;
    }
    if let Ok(names_obj) = node.get(b"Names")
        && let Some(Object::Array(arr)) = resolve_obj(doc, names_obj)
    {
        for pair in arr.chunks_exact(2) {
            let key_matches = match resolve_obj(doc, &pair[0]) {
                Some(Object::String(k, _) | Object::Name(k)) => k.as_slice() == target,
                _ => false,
            };
            if key_matches {
                return Some(&pair[1]);
            }
        }
    }
    if let Ok(kids_obj) = node.get(b"Kids")
        && let Some(Object::Array(kids)) = resolve_obj(doc, kids_obj)
    {
        for kid_ref in kids {
            if let Some(kid_dict) = resolve_dict(doc, kid_ref)
                && let Some(found) = lookup_name_tree(doc, kid_dict, target, depth + 1)
            {
                return Some(found);
            }
        }
    }
    None
}

fn collect_first_bookmark_per_page(nodes: &[TocEntry], out: &mut HashMap<usize, String>) {
    for node in nodes {
        out.entry(node.section_index)
            .or_insert_with(|| node.title.clone());
        if !node.children.is_empty() {
            collect_first_bookmark_per_page(&node.children, out);
        }
    }
}

// ============================================================================
// Pure-Rust Font & Content-Stream Text Extractor
// ============================================================================

#[derive(Clone, Copy, PartialEq, Eq)]
enum BaseEncoding {
    WinAnsi,
    MacRoman,
    Identity2Byte,
}

struct FontDecoder {
    base_encoding: BaseEncoding,
    differences: HashMap<u16, String>,
    to_unicode_1b: HashMap<u8, String>,
    to_unicode_2b: HashMap<u16, String>,
    prefer_two_byte: bool,
}

impl Default for FontDecoder {
    fn default() -> Self {
        Self {
            base_encoding: BaseEncoding::WinAnsi,
            differences: HashMap::new(),
            to_unicode_1b: HashMap::new(),
            to_unicode_2b: HashMap::new(),
            prefer_two_byte: false,
        }
    }
}

impl FontDecoder {
    fn from_font_dict(doc: &Document, font_dict: &Dictionary) -> Self {
        let mut decoder = Self::default();

        let is_type0 = font_dict
            .get(b"Subtype")
            .ok()
            .and_then(|o| resolve_obj(doc, o))
            .map(|o| matches!(o, Object::Name(n) if n == b"Type0"))
            .unwrap_or(false);

        if let Ok(enc_obj) = font_dict.get(b"Encoding")
            && let Some(resolved_enc) = resolve_obj(doc, enc_obj)
        {
            match resolved_enc {
                Object::Name(name) => {
                    if name == b"MacRomanEncoding" {
                        decoder.base_encoding = BaseEncoding::MacRoman;
                    } else if name == b"Identity-H" || name == b"Identity-V" {
                        decoder.base_encoding = BaseEncoding::Identity2Byte;
                        decoder.prefer_two_byte = true;
                    }
                }
                Object::Dictionary(enc_dict) => {
                    if let Ok(base_obj) = enc_dict.get(b"BaseEncoding")
                        && let Some(Object::Name(base_name)) = resolve_obj(doc, base_obj)
                        && base_name == b"MacRomanEncoding"
                    {
                        decoder.base_encoding = BaseEncoding::MacRoman;
                    }
                    if let Ok(diff_obj) = enc_dict.get(b"Differences")
                        && let Some(Object::Array(arr)) = resolve_obj(doc, diff_obj)
                    {
                        let mut cur_code: u16 = 0;
                        for item in arr {
                            match resolve_obj(doc, item) {
                                Some(Object::Integer(code)) if *code >= 0 && *code <= 65535 => {
                                    cur_code = *code as u16;
                                }
                                Some(Object::Name(glyph_name)) => {
                                    if let Some(s) = glyph_name_to_unicode(glyph_name) {
                                        decoder.differences.insert(cur_code, s);
                                    }
                                    cur_code = cur_code.saturating_add(1);
                                }
                                _ => {}
                            }
                        }
                    }
                }
                _ => {}
            }
        }

        if is_type0 {
            decoder.prefer_two_byte = true;
        }

        if let Ok(tounicode_ref) = font_dict.get(b"ToUnicode")
            && let Some(Object::Stream(stream)) = resolve_obj(doc, tounicode_ref)
        {
            let bytes = stream
                .decompressed_content()
                .unwrap_or_else(|_| stream.content.clone());
            parse_tounicode_cmap(&bytes, &mut decoder);
        }

        decoder
    }

    fn decode_bytes(&self, raw: &[u8]) -> String {
        let mut out = String::with_capacity(raw.len());
        if self.prefer_two_byte
            && raw.len().is_multiple_of(2)
            && (!self.to_unicode_2b.is_empty() || self.base_encoding == BaseEncoding::Identity2Byte)
        {
            for pair in raw.chunks_exact(2) {
                let code = u16::from_be_bytes([pair[0], pair[1]]);
                if let Some(mapped) = self.to_unicode_2b.get(&code) {
                    out.push_str(mapped);
                } else if let Some(diff) = self.differences.get(&code) {
                    out.push_str(diff);
                } else if code <= 0xFF
                    && let Some(m1) = self.to_unicode_1b.get(&(code as u8))
                {
                    out.push_str(m1);
                } else if let Some(ch) = char::from_u32(code as u32)
                    && ch != '\0'
                {
                    out.push(ch);
                }
            }
            return out;
        }

        for &b in raw {
            if let Some(mapped) = self.to_unicode_1b.get(&b) {
                out.push_str(mapped);
            } else if let Some(mapped2) = self.to_unicode_2b.get(&(b as u16)) {
                out.push_str(mapped2);
            } else if let Some(diff) = self.differences.get(&(b as u16)) {
                out.push_str(diff);
            } else {
                let ch = match self.base_encoding {
                    BaseEncoding::MacRoman => mac_roman_to_char(b),
                    BaseEncoding::WinAnsi | BaseEncoding::Identity2Byte => win_ansi_to_char(b),
                };
                if ch != '\0' {
                    out.push(ch);
                }
            }
        }
        out
    }
}

fn win_ansi_to_char(b: u8) -> char {
    match b {
        0x80 => '€',
        0x82 => '‚',
        0x83 => 'ƒ',
        0x84 => '„',
        0x85 => '…',
        0x86 => '†',
        0x87 => '‡',
        0x88 => 'ˆ',
        0x89 => '‰',
        0x8A => 'Š',
        0x8B => '‹',
        0x8C => 'Œ',
        0x8E => 'Ž',
        0x91 => '‘',
        0x92 => '’',
        0x93 => '“',
        0x94 => '”',
        0x95 => '•',
        0x96 => '–',
        0x97 => '—',
        0x98 => '˜',
        0x99 => '™',
        0x9A => 'š',
        0x9B => '›',
        0x9C => 'œ',
        0x9E => 'ž',
        0x9F => 'Ÿ',
        other => other as char,
    }
}

fn mac_roman_to_char(b: u8) -> char {
    const MAC_ROMAN_HIGH: [char; 128] = [
        'Ä', 'Å', 'Ç', 'É', 'Ñ', 'Ö', 'Ü', 'á', 'à', 'â', 'ä', 'ã', 'å', 'ç', 'é', 'è', 'ê', 'ë',
        'í', 'ì', 'î', 'ï', 'ñ', 'ó', 'ò', 'ô', 'ö', 'õ', 'ú', 'ù', 'û', 'ü', '†', '°', '¢', '£',
        '§', '•', '¶', 'ß', '®', '©', '™', '´', '¨', '≠', 'Æ', 'Ø', '∞', '±', '≤', '≥', '¥', 'µ',
        '∂', '∑', '∏', 'π', '∫', 'ª', 'º', 'Ω', 'æ', 'ø', '¿', '¡', '¬', '√', 'ƒ', '≈', '∆', '«',
        '»', '…', '\u{00A0}', 'À', 'Ã', 'Õ', 'Œ', 'œ', '–', '—', '“', '”', '‘', '’', '÷', '◊', 'ÿ',
        'Ÿ', '⁄', '€', '‹', '›', 'ﬁ', 'ﬂ', '‡', '·', '‚', '„', '‰', 'Â', 'Ê', 'Á', 'Ë', 'È', 'Í',
        'Î', 'Ï', 'Ì', 'Ó', 'Ô', '\u{F8FF}', 'Ò', 'Ú', 'Û', 'Ù', 'ı', 'ˆ', '˜', '¯', '˘', '˙', '˚',
        '¸', '˝', '˛', 'ˇ',
    ];
    if b < 0x80 {
        b as char
    } else {
        MAC_ROMAN_HIGH[(b - 0x80) as usize]
    }
}

fn glyph_name_to_unicode(raw_name: &[u8]) -> Option<String> {
    let name = std::str::from_utf8(raw_name).ok()?;
    let base = name.split('.').next().unwrap_or(name);
    if base.len() == 1 {
        return Some(base.to_string());
    }
    if let Some(hex) = base.strip_prefix("uni") {
        if hex.len().is_multiple_of(4) && !hex.is_empty() {
            let mut out = String::new();
            for chunk in hex.as_bytes().chunks_exact(4) {
                let s = std::str::from_utf8(chunk).ok()?;
                let code = u16::from_str_radix(s, 16).ok()?;
                if let Some(ch) = char::from_u32(code as u32) {
                    out.push(ch);
                }
            }
            if !out.is_empty() {
                return Some(out);
            }
        }
    } else if let Some(hex) = base.strip_prefix('u')
        && (4..=6).contains(&hex.len())
        && hex.bytes().all(|b| b.is_ascii_hexdigit())
        && let Ok(code) = u32::from_str_radix(hex, 16)
        && let Some(ch) = char::from_u32(code)
    {
        return Some(ch.to_string());
    }

    let mapped = match base {
        "space" | "nbspace" => " ",
        "period" => ".",
        "comma" => ",",
        "colon" => ":",
        "semicolon" => ";",
        "exclam" => "!",
        "question" => "?",
        "hyphen" | "minus" | "sfthyphen" => "-",
        "endash" => "–",
        "emdash" => "—",
        "quoteleft" | "quotesingle" => "’",
        "quoteright" => "’",
        "quotedbl" => "\"",
        "quotedblleft" => "“",
        "quotedblright" => "”",
        "parenleft" => "(",
        "parenright" => ")",
        "bracketleft" => "[",
        "bracketright" => "]",
        "braceleft" => "{",
        "braceright" => "}",
        "slash" => "/",
        "backslash" => "\\",
        "ampersand" => "&",
        "percent" => "%",
        "dollar" => "$",
        "numbersign" => "#",
        "at" => "@",
        "asterisk" => "*",
        "plus" => "+",
        "equal" => "=",
        "underscore" => "_",
        "bullet" => "•",
        "ellipsis" => "…",
        "fi" => "fi",
        "fl" => "fl",
        "ff" => "ff",
        "ffi" => "ffi",
        "ffl" => "ffl",
        "zero" => "0",
        "one" => "1",
        "two" => "2",
        "three" => "3",
        "four" => "4",
        "five" => "5",
        "six" => "6",
        "seven" => "7",
        "eight" => "8",
        "nine" => "9",
        _ => return None,
    };
    Some(mapped.to_string())
}

#[derive(Debug)]
enum CmapToken {
    Hex(Vec<u8>),
    ArrayOpen,
    ArrayClose,
    Word(String),
}

fn tokenize_cmap(data: &[u8]) -> Vec<CmapToken> {
    let mut tokens = Vec::new();
    let mut i = 0usize;
    while i < data.len() {
        let b = data[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        if b == b'%' {
            while i < data.len() && data[i] != b'\n' && data[i] != b'\r' {
                i += 1;
            }
            continue;
        }
        if b == b'<' {
            if i + 1 < data.len() && data[i + 1] == b'<' {
                i += 2;
                continue;
            }
            i += 1;
            let mut hex_digits = Vec::new();
            while i < data.len() && data[i] != b'>' {
                if data[i].is_ascii_hexdigit() {
                    hex_digits.push(data[i]);
                }
                i += 1;
            }
            if i < data.len() && data[i] == b'>' {
                i += 1;
            }
            if !hex_digits.len().is_multiple_of(2) {
                hex_digits.push(b'0');
            }
            let mut decoded = Vec::with_capacity(hex_digits.len() / 2);
            for pair in hex_digits.chunks_exact(2) {
                if let (Some(h1), Some(h2)) = (
                    (pair[0] as char).to_digit(16),
                    (pair[1] as char).to_digit(16),
                ) {
                    decoded.push(((h1 << 4) | h2) as u8);
                }
            }
            tokens.push(CmapToken::Hex(decoded));
            continue;
        }
        if b == b'>' {
            i += 1;
            continue;
        }
        if b == b'[' {
            tokens.push(CmapToken::ArrayOpen);
            i += 1;
            continue;
        }
        if b == b']' {
            tokens.push(CmapToken::ArrayClose);
            i += 1;
            continue;
        }
        let start = i;
        while i < data.len()
            && !data[i].is_ascii_whitespace()
            && !matches!(data[i], b'<' | b'>' | b'[' | b']' | b'%')
        {
            i += 1;
        }
        tokens.push(CmapToken::Word(
            String::from_utf8_lossy(&data[start..i]).into_owned(),
        ));
    }
    tokens
}

fn decode_cmap_target(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    if bytes.len() == 1 {
        return (bytes[0] as char).to_string();
    }
    if bytes.len().is_multiple_of(2) {
        let units = bytes
            .chunks_exact(2)
            .map(|c| u16::from_be_bytes([c[0], c[1]]));
        return char::decode_utf16(units)
            .map(|r| r.unwrap_or('\u{FFFD}'))
            .filter(|&c| c != '\0')
            .collect();
    }
    String::from_utf8_lossy(bytes).replace('\0', "")
}

fn hex_bytes_to_code(bytes: &[u8]) -> Option<(u16, bool)> {
    match bytes.len() {
        1 => Some((bytes[0] as u16, false)),
        2 => Some((u16::from_be_bytes([bytes[0], bytes[1]]), true)),
        _ => None,
    }
}

fn increment_be_bytes(base: &[u8], offset: u16) -> Vec<u8> {
    let mut out = base.to_vec();
    let mut carry = offset as u32;
    for b in out.iter_mut().rev() {
        if carry == 0 {
            break;
        }
        let sum = (*b as u32) + carry;
        *b = (sum & 0xFF) as u8;
        carry = sum >> 8;
    }
    out
}

fn parse_tounicode_cmap(data: &[u8], decoder: &mut FontDecoder) {
    let tokens = tokenize_cmap(data);
    let mut i = 0usize;
    let mut count_2b = 0usize;
    let mut count_1b = 0usize;

    while i < tokens.len() {
        match &tokens[i] {
            CmapToken::Word(w) if w == "beginbfchar" => {
                i += 1;
                while i + 1 < tokens.len() {
                    if matches!(&tokens[i], CmapToken::Word(end_w) if end_w == "endbfchar") {
                        i += 1;
                        break;
                    }
                    if let (CmapToken::Hex(src), CmapToken::Hex(dst)) =
                        (&tokens[i], &tokens[i + 1])
                    {
                        let target = decode_cmap_target(dst);
                        if !target.is_empty()
                            && let Some((code, is_2b)) = hex_bytes_to_code(src)
                        {
                            if is_2b {
                                count_2b += 1;
                                decoder.to_unicode_2b.insert(code, target);
                            } else {
                                count_1b += 1;
                                decoder.to_unicode_1b.insert(code as u8, target);
                            }
                        }
                        i += 2;
                    } else {
                        i += 1;
                    }
                }
            }
            CmapToken::Word(w) if w == "beginbfrange" => {
                i += 1;
                while i + 2 < tokens.len() {
                    if matches!(&tokens[i], CmapToken::Word(end_w) if end_w == "endbfrange") {
                        i += 1;
                        break;
                    }
                    let (CmapToken::Hex(start_b), CmapToken::Hex(end_b)) =
                        (&tokens[i], &tokens[i + 1])
                    else {
                        i += 1;
                        continue;
                    };
                    let (Some((start_code, is_2b)), Some((end_code, _))) =
                        (hex_bytes_to_code(start_b), hex_bytes_to_code(end_b))
                    else {
                        i += 3;
                        continue;
                    };
                    if end_code < start_code {
                        i += 3;
                        continue;
                    }

                    match &tokens[i + 2] {
                        CmapToken::Hex(dst_start) => {
                            let span = (end_code - start_code).min(4096);
                            for offset in 0..=span {
                                let code = start_code + offset;
                                let dst_bytes = increment_be_bytes(dst_start, offset);
                                let target = decode_cmap_target(&dst_bytes);
                                if !target.is_empty() {
                                    if is_2b {
                                        count_2b += 1;
                                        decoder.to_unicode_2b.insert(code, target);
                                    } else if code <= 0xFF {
                                        count_1b += 1;
                                        decoder.to_unicode_1b.insert(code as u8, target);
                                    }
                                }
                            }
                            i += 3;
                        }
                        CmapToken::ArrayOpen => {
                            i += 3;
                            let mut offset = 0u16;
                            while i < tokens.len() {
                                match &tokens[i] {
                                    CmapToken::ArrayClose => {
                                        i += 1;
                                        break;
                                    }
                                    CmapToken::Hex(dst) => {
                                        let code = start_code.saturating_add(offset);
                                        if code <= end_code {
                                            let target = decode_cmap_target(dst);
                                            if !target.is_empty() {
                                                if is_2b {
                                                    count_2b += 1;
                                                    decoder.to_unicode_2b.insert(code, target);
                                                } else if code <= 0xFF {
                                                    count_1b += 1;
                                                    decoder
                                                        .to_unicode_1b
                                                        .insert(code as u8, target);
                                                }
                                            }
                                        }
                                        offset = offset.saturating_add(1);
                                        i += 1;
                                    }
                                    _ => {
                                        i += 1;
                                    }
                                }
                            }
                        }
                        _ => {
                            i += 3;
                        }
                    }
                }
            }
            _ => {
                i += 1;
            }
        }
    }

    if count_2b > 0 && count_1b == 0 {
        decoder.prefer_two_byte = true;
    }
}

fn mat_mul(a: [f64; 6], b: [f64; 6]) -> [f64; 6] {
    [
        a[0] * b[0] + a[1] * b[2],
        a[0] * b[1] + a[1] * b[3],
        a[2] * b[0] + a[3] * b[2],
        a[2] * b[1] + a[3] * b[3],
        a[4] * b[0] + a[5] * b[2] + b[4],
        a[4] * b[1] + a[5] * b[3] + b[5],
    ]
}

#[derive(Debug, Clone)]
struct PositionedSpan {
    x: f64,
    end_x: f64,
    y: f64,
    font_size: f64,
    text: String,
}

#[derive(Clone)]
struct GraphicsState {
    ctm: [f64; 6],
    leading: f64,
    char_space: f64,
    word_space: f64,
    horiz_scale: f64,
    rise: f64,
    font_name: Vec<u8>,
    font_size: f64,
}

impl Default for GraphicsState {
    fn default() -> Self {
        Self {
            ctm: [1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
            leading: 0.0,
            char_space: 0.0,
            word_space: 0.0,
            horiz_scale: 100.0,
            rise: 0.0,
            font_name: Vec::new(),
            font_size: 12.0,
        }
    }
}

fn get_inherited_page_attr<'a>(
    doc: &'a Document,
    page_id: ObjectId,
    key: &[u8],
) -> Option<&'a Object> {
    let mut cur_id = Some(page_id);
    let mut visited = HashSet::new();
    while let Some(oid) = cur_id {
        if !visited.insert(oid) {
            break;
        }
        let dict = doc.get_dictionary(oid).ok()?;
        if let Ok(val) = dict.get(key) {
            return resolve_obj(doc, val);
        }
        cur_id = dict.get(b"Parent").ok().and_then(|p| match p {
            Object::Reference(pid) => Some(*pid),
            _ => None,
        });
    }
    None
}

fn parse_box_rect(doc: &Document, obj: &Object) -> Option<(f64, f64, f64, f64)> {
    let Object::Array(arr) = resolve_obj(doc, obj)? else {
        return None;
    };
    if arr.len() < 4 {
        return None;
    }
    let x0 = resolve_obj(doc, &arr[0]).and_then(obj_as_f64)?;
    let y0 = resolve_obj(doc, &arr[1]).and_then(obj_as_f64)?;
    let x1 = resolve_obj(doc, &arr[2]).and_then(obj_as_f64)?;
    let y1 = resolve_obj(doc, &arr[3]).and_then(obj_as_f64)?;
    let left = x0.min(x1);
    let right = x0.max(x1);
    let bottom = y0.min(y1);
    let top = y0.max(y1);
    if right > left && top > bottom {
        Some((left, bottom, right, top))
    } else {
        None
    }
}

fn load_fonts_from_resources(
    doc: &Document,
    resources: Option<&Dictionary>,
    fonts_out: &mut HashMap<Vec<u8>, FontDecoder>,
) {
    let Some(res_dict) = resources else {
        return;
    };
    let Ok(font_entry) = res_dict.get(b"Font") else {
        return;
    };
    let Some(fonts_dict) = resolve_dict(doc, font_entry) else {
        return;
    };
    for (font_key, font_val) in fonts_dict.iter() {
        if let Some(f_dict) = resolve_dict(doc, font_val) {
            fonts_out.insert(font_key.clone(), FontDecoder::from_font_dict(doc, f_dict));
        }
    }
}

fn interpret_content_stream(
    doc: &Document,
    content_bytes: &[u8],
    resources: Option<&Dictionary>,
    base_ctm: [f64; 6],
    fonts: &HashMap<Vec<u8>, FontDecoder>,
    spans_out: &mut Vec<PositionedSpan>,
    depth: usize,
) {
    if depth > 4 || content_bytes.is_empty() {
        return;
    }
    let Ok(decoded) = Content::decode(content_bytes) else {
        return;
    };

    let mut gs = GraphicsState {
        ctm: base_ctm,
        ..GraphicsState::default()
    };
    let mut gs_stack: Vec<GraphicsState> = Vec::new();
    let mut tm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];
    let mut tlm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];

    let emit_decoded_run = |text: String,
                            tm: &mut [f64; 6],
                            gs: &GraphicsState,
                            spans_out: &mut Vec<PositionedSpan>| {
        if text.is_empty() {
            return;
        }
        let rise_mat = [1.0, 0.0, 0.0, 1.0, 0.0, gs.rise];
        let full = mat_mul(mat_mul(rise_mat, *tm), gs.ctm);
        let x = full[4];
        let y = full[5];
        let scale_y = (full[2] * full[2] + full[3] * full[3]).sqrt();
        let scale_x = (full[0] * full[0] + full[1] * full[1]).sqrt();
        let eff_font_size = (gs.font_size.abs() * scale_y.max(scale_x)).max(1.0);

        let char_count = text.chars().count();
        let space_count = text.chars().filter(|&c| c == ' ').count();
        let h_factor = gs.horiz_scale / 100.0;
        let approx_text_advance = ((char_count as f64) * 0.52 * gs.font_size
            + (char_count as f64) * gs.char_space
            + (space_count as f64) * gs.word_space)
            * h_factor;

        *tm = mat_mul([1.0, 0.0, 0.0, 1.0, approx_text_advance, 0.0], *tm);
        let end_full = mat_mul(mat_mul(rise_mat, *tm), gs.ctm);

        spans_out.push(PositionedSpan {
            x,
            end_x: end_full[4].max(x),
            y,
            font_size: eff_font_size,
            text,
        });
    };

    let decode_with_active_font = |bytes: &[u8], gs: &GraphicsState| -> String {
        if let Some(decoder) = fonts.get(&gs.font_name) {
            decoder.decode_bytes(bytes)
        } else {
            FontDecoder::default().decode_bytes(bytes)
        }
    };

    for op in &decoded.operations {
        match op.operator.as_str() {
            "q" => gs_stack.push(gs.clone()),
            "Q" => {
                if let Some(prev) = gs_stack.pop() {
                    gs = prev;
                }
            }
            "cm" if op.operands.len() >= 6 => {
                let mut m = [0.0; 6];
                let mut ok = true;
                for (idx, item) in op.operands.iter().take(6).enumerate() {
                    if let Some(v) = obj_as_f64(item) {
                        m[idx] = v;
                    } else {
                        ok = false;
                        break;
                    }
                }
                if ok {
                    gs.ctm = mat_mul(m, gs.ctm);
                }
            }
            "BT" => {
                tm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];
                tlm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];
            }
            "ET" => {}
            "Tf" if op.operands.len() >= 2 => {
                if let Object::Name(name) = &op.operands[0] {
                    gs.font_name = name.clone();
                }
                if let Some(sz) = obj_as_f64(&op.operands[1]) {
                    gs.font_size = sz;
                }
            }
            "TL" if !op.operands.is_empty() => {
                if let Some(v) = obj_as_f64(&op.operands[0]) {
                    gs.leading = v;
                }
            }
            "Tc" if !op.operands.is_empty() => {
                if let Some(v) = obj_as_f64(&op.operands[0]) {
                    gs.char_space = v;
                }
            }
            "Tw" if !op.operands.is_empty() => {
                if let Some(v) = obj_as_f64(&op.operands[0]) {
                    gs.word_space = v;
                }
            }
            "Tz" if !op.operands.is_empty() => {
                if let Some(v) = obj_as_f64(&op.operands[0]) {
                    gs.horiz_scale = v;
                }
            }
            "Ts" if !op.operands.is_empty() => {
                if let Some(v) = obj_as_f64(&op.operands[0]) {
                    gs.rise = v;
                }
            }
            "Td" if op.operands.len() >= 2 => {
                if let (Some(tx), Some(ty)) =
                    (obj_as_f64(&op.operands[0]), obj_as_f64(&op.operands[1]))
                {
                    tlm = mat_mul([1.0, 0.0, 0.0, 1.0, tx, ty], tlm);
                    tm = tlm;
                }
            }
            "TD" if op.operands.len() >= 2 => {
                if let (Some(tx), Some(ty)) =
                    (obj_as_f64(&op.operands[0]), obj_as_f64(&op.operands[1]))
                {
                    gs.leading = -ty;
                    tlm = mat_mul([1.0, 0.0, 0.0, 1.0, tx, ty], tlm);
                    tm = tlm;
                }
            }
            "Tm" if op.operands.len() >= 6 => {
                let mut m = [0.0; 6];
                let mut ok = true;
                for (idx, item) in op.operands.iter().take(6).enumerate() {
                    if let Some(v) = obj_as_f64(item) {
                        m[idx] = v;
                    } else {
                        ok = false;
                        break;
                    }
                }
                if ok {
                    tlm = m;
                    tm = m;
                }
            }
            "T*" => {
                tlm = mat_mul([1.0, 0.0, 0.0, 1.0, 0.0, -gs.leading], tlm);
                tm = tlm;
            }
            "Tj" if !op.operands.is_empty() => {
                if let Object::String(bytes, _) = &op.operands[0] {
                    let s = decode_with_active_font(bytes, &gs);
                    emit_decoded_run(s, &mut tm, &gs, spans_out);
                }
            }
            "'" if !op.operands.is_empty() => {
                tlm = mat_mul([1.0, 0.0, 0.0, 1.0, 0.0, -gs.leading], tlm);
                tm = tlm;
                if let Object::String(bytes, _) = &op.operands[0] {
                    let s = decode_with_active_font(bytes, &gs);
                    emit_decoded_run(s, &mut tm, &gs, spans_out);
                }
            }
            "\"" if op.operands.len() >= 3 => {
                if let Some(aw) = obj_as_f64(&op.operands[0]) {
                    gs.word_space = aw;
                }
                if let Some(ac) = obj_as_f64(&op.operands[1]) {
                    gs.char_space = ac;
                }
                tlm = mat_mul([1.0, 0.0, 0.0, 1.0, 0.0, -gs.leading], tlm);
                tm = tlm;
                if let Object::String(bytes, _) = &op.operands[2] {
                    let s = decode_with_active_font(bytes, &gs);
                    emit_decoded_run(s, &mut tm, &gs, spans_out);
                }
            }
            "TJ" if !op.operands.is_empty() => {
                if let Object::Array(items) = &op.operands[0] {
                    let mut run_buf = String::new();
                    for elem in items {
                        match elem {
                            Object::String(bytes, _) => {
                                run_buf.push_str(&decode_with_active_font(bytes, &gs));
                            }
                            other => {
                                if let Some(kern) = obj_as_f64(other) {
                                    // Negative TJ displacement moves right; < -180 thousandths of em is a word space.
                                    if kern <= -180.0 {
                                        if !run_buf.is_empty() {
                                            emit_decoded_run(
                                                std::mem::take(&mut run_buf),
                                                &mut tm,
                                                &gs,
                                                spans_out,
                                            );
                                        }
                                        let adv = (-kern / 1000.0)
                                            * gs.font_size
                                            * (gs.horiz_scale / 100.0);
                                        tm = mat_mul([1.0, 0.0, 0.0, 1.0, adv, 0.0], tm);
                                    } else if kern.abs() > 1.0 && run_buf.is_empty() {
                                        let adv = (-kern / 1000.0)
                                            * gs.font_size
                                            * (gs.horiz_scale / 100.0);
                                        tm = mat_mul([1.0, 0.0, 0.0, 1.0, adv, 0.0], tm);
                                    }
                                }
                            }
                        }
                    }
                    if !run_buf.is_empty() {
                        emit_decoded_run(run_buf, &mut tm, &gs, spans_out);
                    }
                }
            }
            "Do" if !op.operands.is_empty() => {
                if let Object::Name(xobj_name) = &op.operands[0]
                    && let Some(res_dict) = resources
                    && let Ok(xobjs_ref) = res_dict.get(b"XObject")
                    && let Some(xobjs_dict) = resolve_dict(doc, xobjs_ref)
                    && let Ok(target_ref) = xobjs_dict.get(xobj_name)
                    && let Some(Object::Stream(xstream)) = resolve_obj(doc, target_ref)
                {
                    let is_form = xstream
                        .dict
                        .get(b"Subtype")
                        .ok()
                        .and_then(|o| resolve_obj(doc, o))
                        .map(|o| matches!(o, Object::Name(n) if n == b"Form"))
                        .unwrap_or(false);
                    if is_form {
                        let mut form_ctm = gs.ctm;
                        if let Ok(mat_obj) = xstream.dict.get(b"Matrix")
                            && let Some(Object::Array(m_arr)) = resolve_obj(doc, mat_obj)
                            && m_arr.len() >= 6
                        {
                            let mut fm = [0.0; 6];
                            let mut ok = true;
                            for (idx, item) in m_arr.iter().take(6).enumerate() {
                                if let Some(v) = resolve_obj(doc, item).and_then(obj_as_f64) {
                                    fm[idx] = v;
                                } else {
                                    ok = false;
                                    break;
                                }
                            }
                            if ok {
                                form_ctm = mat_mul(fm, gs.ctm);
                            }
                        }

                        let form_res = xstream
                            .dict
                            .get(b"Resources")
                            .ok()
                            .and_then(|r| resolve_dict(doc, r));
                        let mut merged_fonts = HashMap::new();
                        for (k, _v) in fonts {
                            // Share parent font decoders if needed by copying or falling back.
                            let _ = k;
                        }
                        if let Some(fres) = form_res {
                            load_fonts_from_resources(doc, Some(fres), &mut merged_fonts);
                        }
                        let active_fonts = if merged_fonts.is_empty() {
                            fonts
                        } else {
                            &merged_fonts
                        };
                        let form_bytes = xstream
                            .decompressed_content()
                            .unwrap_or_else(|_| xstream.content.clone());
                        interpret_content_stream(
                            doc,
                            &form_bytes,
                            form_res.or(resources),
                            form_ctm,
                            active_fonts,
                            spans_out,
                            depth + 1,
                        );
                    }
                }
            }
            _ => {}
        }
    }
}

fn extract_page_text_and_margins(
    doc: &Document,
    page_id: ObjectId,
    need_margins: bool,
) -> (String, Option<(String, String)>) {
    let page_box = get_inherited_page_attr(doc, page_id, b"CropBox")
        .and_then(|o| parse_box_rect(doc, o))
        .or_else(|| {
            get_inherited_page_attr(doc, page_id, b"MediaBox")
                .and_then(|o| parse_box_rect(doc, o))
        })
        .unwrap_or((0.0, 0.0, 612.0, 792.0));

    let resources = get_inherited_page_attr(doc, page_id, b"Resources").and_then(|o| match o {
        Object::Dictionary(d) => Some(d),
        _ => None,
    });

    let mut fonts = HashMap::new();
    load_fonts_from_resources(doc, resources, &mut fonts);

    let Ok(content_bytes) = doc.get_page_content(page_id) else {
        return (String::new(), None);
    };

    let mut spans = Vec::new();
    interpret_content_stream(
        doc,
        &content_bytes,
        resources,
        [1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
        &fonts,
        &mut spans,
        0,
    );

    reconstruct_lines_and_margins(spans, page_box, need_margins)
}

fn reconstruct_lines_and_margins(
    mut spans: Vec<PositionedSpan>,
    page_box: (f64, f64, f64, f64),
    need_margins: bool,
) -> (String, Option<(String, String)>) {
    spans.retain(|s| !s.text.is_empty() && s.x.is_finite() && s.y.is_finite());
    if spans.is_empty() {
        return (String::new(), None);
    }

    // Sort top-to-bottom (descending Y), then left-to-right (ascending X).
    spans.sort_by(|a, b| {
        b.y.total_cmp(&a.y)
            .then_with(|| a.x.total_cmp(&b.x))
    });

    struct VisualLine {
        y: f64,
        font_size: f64,
        spans: Vec<PositionedSpan>,
    }

    let mut lines: Vec<VisualLine> = Vec::new();
    for span in spans {
        if let Some(last_line) = lines.last_mut() {
            let tol = (last_line.font_size.max(span.font_size) * 0.45).max(2.5);
            if (last_line.y - span.y).abs() <= tol {
                last_line.spans.push(span);
                continue;
            }
        }
        lines.push(VisualLine {
            y: span.y,
            font_size: span.font_size,
            spans: vec![span],
        });
    }

    let mut rendered_lines: Vec<(f64, f64, String)> = Vec::with_capacity(lines.len());
    for mut line in lines {
        line.spans.sort_by(|a, b| a.x.total_cmp(&b.x));
        let mut buf = String::new();
        let mut prev_end_x: Option<f64> = None;
        let mut prev_start_x: Option<f64> = None;
        let mut prev_text = String::new();

        for sp in line.spans {
            // Skip duplicate fake-bold / shadow overlay glyphs drawn at virtually identical X.
            if let Some(px) = prev_start_x
                && (sp.x - px).abs() < 0.8
                && sp.text == prev_text
            {
                continue;
            }
            if let Some(end_x) = prev_end_x {
                let gap = sp.x - end_x;
                let space_thresh = (line.font_size * 0.18).max(1.5);
                if gap > space_thresh
                    && !buf.ends_with(char::is_whitespace)
                    && !sp.text.starts_with(char::is_whitespace)
                {
                    buf.push(' ');
                }
            }
            buf.push_str(&sp.text);
            prev_start_x = Some(sp.x);
            prev_end_x = Some(sp.end_x.max(sp.x));
            prev_text = sp.text;
        }

        let trimmed = buf.trim().to_string();
        if !trimmed.is_empty() {
            rendered_lines.push((line.y, line.font_size, trimmed));
        }
    }

    if rendered_lines.is_empty() {
        return (String::new(), None);
    }

    // Estimate typical single-line vertical step to preserve paragraph blank lines.
    let mut dy_samples: Vec<f64> = rendered_lines
        .windows(2)
        .map(|w| (w[0].0 - w[1].0).abs())
        .filter(|&d| d > 2.0 && d < 60.0)
        .collect();
    dy_samples.sort_by(f64::total_cmp);
    let median_dy = if dy_samples.is_empty() {
        14.0
    } else {
        dy_samples[dy_samples.len() / 2]
    };

    let mut page_lines = Vec::with_capacity(rendered_lines.len() + 8);
    for (idx, (y, fsize, text)) in rendered_lines.iter().enumerate() {
        if idx > 0 {
            let dy = (rendered_lines[idx - 1].0 - *y).abs();
            let para_gap = (median_dy * 1.65).max(*fsize * 1.65);
            if dy > para_gap {
                page_lines.push(String::new());
            }
        }
        page_lines.push(text.clone());
    }

    let margins = if need_margins {
        let (_left, bottom, _right, top) = page_box;
        let height = (top - bottom).max(1.0);
        let top_cutoff = top - height * MARGIN_HEIGHT_FRACTION;
        let bottom_cutoff = bottom + height * MARGIN_HEIGHT_FRACTION;

        let mut top_lines = Vec::new();
        let mut bottom_lines = Vec::new();
        for (y, _, text) in &rendered_lines {
            if *y >= top_cutoff {
                top_lines.push(text.as_str());
            } else if *y <= bottom_cutoff {
                bottom_lines.push(text.as_str());
            }
        }
        Some((top_lines.join("\n"), bottom_lines.join("\n")))
    } else {
        None
    };

    (page_lines.join("\n"), margins)
}

// ============================================================================
// PDF Running Header/Footer Stripping & Text Normalization
// ============================================================================

pub(crate) fn is_isolated_page_number_line(line: &str) -> bool {
    let stripped = line.trim();
    if stripped.is_empty() || stripped.len() > 32 {
        return false;
    }
    let re = pdf_regexes();
    re.page_num_1.is_match(stripped)
        || re.page_num_2.is_match(stripped)
        || re.page_num_3.is_match(stripped)
        || re.page_num_4.is_match(stripped)
}

fn strip_edge_page_numbers(text: &str) -> String {
    let mut lines: Vec<&str> = text.split('\n').collect();
    let first_idx = lines.iter().position(|l| !l.trim().is_empty());
    let last_idx = lines.iter().rposition(|l| !l.trim().is_empty());
    let (Some(first), Some(last)) = (first_idx, last_idx) else {
        return String::new();
    };
    if is_isolated_page_number_line(lines[first]) {
        lines[first] = "";
    }
    if is_isolated_page_number_line(lines[last]) {
        lines[last] = "";
    }
    lines.join("\n")
}

fn expand_ligatures(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '\0' | '\u{fffe}' | '\x02' => {}
            '\u{fb00}' => out.push_str("ff"),
            '\u{fb01}' => out.push_str("fi"),
            '\u{fb02}' => out.push_str("fl"),
            '\u{fb03}' => out.push_str("ffi"),
            '\u{fb04}' => out.push_str("ffl"),
            other => out.push(other),
        }
    }
    out
}

fn margin_key(line: &str) -> String {
    let norm = expand_ligatures(line)
        .to_lowercase()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    if norm.is_empty() || norm.len() > 200 || is_isolated_page_number_line(&norm) {
        return String::new();
    }
    let re = pdf_regexes();
    let without_leading = re.leading_page_label.replace(&norm, "");
    let without_both = re.trailing_page_label.replace(&without_leading, "");
    without_both.trim().to_string()
}

pub(crate) fn margin_candidates(
    lines: &[&str],
    regions: Option<&(String, String)>,
) -> HashMap<(usize, String), usize> {
    let mut out = HashMap::new();

    let Some((top_region, bottom_region)) = regions else {
        let first_idx = lines.iter().position(|line| {
            let clean = line.replace('\0', "");
            !clean.trim().is_empty() && !is_isolated_page_number_line(&clean)
        });
        let Some(f_idx) = first_idx else {
            return out;
        };
        let last_idx = (f_idx + 1..lines.len()).rev().find(|&idx| {
            let clean = lines[idx].replace('\0', "");
            !clean.trim().is_empty() && !is_isolated_page_number_line(&clean)
        });
        let Some(l_idx) = last_idx else {
            return out;
        };
        for (side, idx) in [(0usize, f_idx), (1usize, l_idx)] {
            let key = margin_key(lines[idx]);
            if !key.is_empty() {
                out.insert((side, key), idx);
            }
        }
        return out;
    };

    let side_keys: [HashSet<String>; 2] = [
        top_region
            .lines()
            .map(margin_key)
            .filter(|k| !k.is_empty())
            .collect(),
        bottom_region
            .lines()
            .map(margin_key)
            .filter(|k| !k.is_empty())
            .collect(),
    ];
    let wanted: HashSet<&String> = side_keys[0].iter().chain(side_keys[1].iter()).collect();
    if wanted.is_empty() {
        return out;
    }

    let mut positions: HashMap<String, Vec<usize>> = HashMap::new();
    let mut content_indices: Vec<usize> = Vec::new();
    for (idx, &line) in lines.iter().enumerate() {
        let clean = line.replace('\0', "");
        let stripped = clean.trim();
        if stripped.is_empty() {
            continue;
        }
        if !is_isolated_page_number_line(stripped) {
            content_indices.push(idx);
        }
        if stripped.len() <= 220 {
            let norm = expand_ligatures(stripped)
                .to_lowercase()
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ");
            if wanted.iter().any(|wk| norm.contains(wk.as_str())) {
                let key = margin_key(stripped);
                if wanted.contains(&key) {
                    positions.entry(key).or_default().push(idx);
                }
            }
        }
    }

    if content_indices.len() < 2 {
        return out;
    }

    for (side, keys) in side_keys.iter().enumerate() {
        if keys.is_empty() {
            continue;
        }
        let edge_slice = if side == 0 {
            &content_indices[..keys.len().min(content_indices.len())]
        } else {
            let start = content_indices.len().saturating_sub(keys.len());
            &content_indices[start..]
        };
        for key in keys {
            if let Some(matches) = positions.get(key)
                && !matches.is_empty()
            {
                let chosen = if side == 0 {
                    matches[0]
                } else {
                    matches[matches.len() - 1]
                };
                if matches.len() == 1 || edge_slice.contains(&chosen) {
                    out.insert((side, key.clone()), chosen);
                }
            }
        }
    }

    out
}

/// Remove matching running headers and footers across neighboring pages (including alternating heads).
pub(crate) fn remove_running_margins(
    pages: &BTreeMap<usize, (String, Option<(String, String)>)>,
) -> BTreeMap<usize, String> {
    let lines_by_page: BTreeMap<usize, Vec<&str>> = pages
        .iter()
        .map(|(&idx, (text, _))| (idx, text.lines().collect()))
        .collect();

    let candidates_by_page: BTreeMap<usize, HashMap<(usize, String), usize>> = pages
        .iter()
        .map(|(&idx, (_, regions))| {
            let lines = lines_by_page
                .get(&idx)
                .map(Vec::as_slice)
                .unwrap_or(&[]);
            (idx, margin_candidates(lines, regions.as_ref()))
        })
        .collect();

    let mut occurrences: HashMap<(usize, String), HashSet<usize>> = HashMap::new();
    for (&page_idx, cands) in &candidates_by_page {
        for cand_key in cands.keys() {
            occurrences
                .entry(cand_key.clone())
                .or_default()
                .insert(page_idx);
        }
    }

    let mut cleaned = BTreeMap::new();
    for (&page_idx, (text, _)) in pages {
        let Some(cands) = candidates_by_page.get(&page_idx) else {
            cleaned.insert(page_idx, text.clone());
            continue;
        };
        let mut remove_lines = HashSet::new();
        for (cand_key, &line_idx) in cands {
            if let Some(seen_pages) = occurrences.get(cand_key) {
                let has_neighbor = NEARBY_PAGE_OFFSETS.iter().any(|&offset| {
                    let target = (page_idx as isize) + offset;
                    target >= 0 && seen_pages.contains(&(target as usize))
                });
                if has_neighbor {
                    remove_lines.insert(line_idx);
                }
            }
        }

        if remove_lines.is_empty() {
            cleaned.insert(page_idx, text.clone());
            continue;
        }

        let lines = &lines_by_page[&page_idx];
        let remaining: Vec<&str> = lines
            .iter()
            .enumerate()
            .filter(|(li, _)| !remove_lines.contains(li))
            .map(|(_, &l)| l)
            .collect();

        let has_remaining_body = remaining.iter().any(|l| {
            let clean = l.replace('\0', "");
            !clean.trim().is_empty() && !is_isolated_page_number_line(&clean)
        });

        if has_remaining_body {
            cleaned.insert(page_idx, remaining.join("\n"));
        } else {
            cleaned.insert(page_idx, text.clone());
        }
    }

    cleaned
}

fn compute_previous_speech_indices(before: &[&str], after: &[&str]) -> BTreeMap<usize, usize> {
    let mut mapping = BTreeMap::new();
    if before.is_empty() || after.is_empty() {
        return mapping;
    }

    // Simple monotonic greedy/LCS index alignment preserving saved sentence positions.
    let mut new_cursor = 0usize;
    for (old_idx, &old_text) in before.iter().enumerate() {
        if let Some(rel) = after[new_cursor..].iter().position(|&s| s == old_text) {
            let matched = new_cursor + rel;
            mapping.insert(old_idx, matched);
            new_cursor = matched + 1;
        } else {
            mapping.insert(old_idx, new_cursor.min(after.len() - 1));
        }
    }
    mapping
}

fn is_heading_candidate(line: &str) -> bool {
    if line.len() < 2 || line.len() > 85 {
        return false;
    }
    if line.ends_with(['.', ',', ';']) {
        return false;
    }
    let Some(first_ch) = line.chars().next() else {
        return false;
    };
    if !first_ch.is_ascii_uppercase() && !first_ch.is_ascii_digit() {
        return false;
    }
    let word_count = line.split_whitespace().count();
    if !(1..=12).contains(&word_count) {
        return false;
    }
    if !line.chars().any(|c| c.is_ascii_alphabetic()) {
        return false;
    }
    let re = pdf_regexes();
    if re.bullet_line.is_match(line) || is_isolated_page_number_line(line) {
        return false;
    }
    true
}

fn is_explicit_heading(line: &str) -> bool {
    if !is_heading_candidate(line) {
        return false;
    }
    let re = pdf_regexes();
    if let Some(caps) = re.numbered_heading_prefix.captures(line)
        && let Some(m) = caps.get(1)
    {
        let first_word = m
            .as_str()
            .trim_start_matches(['(', '[', '"', '\'', '“', '‘']);
        return first_word.chars().next().is_some_and(char::is_uppercase);
    }
    re.structural_heading.is_match(line)
}

fn is_title_style_heading(line: &str) -> bool {
    if !is_heading_candidate(line) {
        return false;
    }
    let words: Vec<&str> = line.split_whitespace().collect();
    if words.len() > 10 || words.is_empty() {
        return false;
    }

    let re = pdf_regexes();
    if words.len() >= 3 {
        let last_clean = re
            .trailing_non_alpha
            .replace(words[words.len() - 1], "")
            .to_ascii_lowercase();
        if TRAILING_CONTINUATION_WORDS.contains(&last_clean.as_str()) {
            return false;
        }
    }

    let letters: Vec<char> = line.chars().filter(|c| c.is_alphabetic()).collect();
    if letters.len() >= 2 && letters.iter().all(|c| c.is_uppercase()) {
        return true;
    }

    let mut sig_words = Vec::new();
    for (idx, &raw_word) in words.iter().enumerate() {
        let cleaned = raw_word
            .trim_start_matches(['(', '[', '"', '\'', '“', '‘'])
            .trim_end_matches([')', ']', '"', '\'', '”', '’', ':', '-', '–', '—', '?']);
        if cleaned.is_empty() || !cleaned.chars().any(char::is_alphabetic) {
            continue;
        }
        if idx > 0 && MINOR_TITLE_WORDS.contains(&cleaned.to_ascii_lowercase().as_str()) {
            continue;
        }
        sig_words.push(cleaned);
    }

    if sig_words.is_empty() {
        return false;
    }

    let cap_count = sig_words
        .iter()
        .filter(|w| w.chars().next().is_some_and(char::is_uppercase))
        .count();
    (cap_count as f64 / sig_words.len() as f64) >= 0.75
}

/// Normalize raw extracted PDF page text into typed logical blocks (`Heading`, `ListItem`, `Paragraph`).
pub fn normalize_pdf_page_text(raw_text: &str) -> Vec<(BlockKind, u8, String)> {
    if raw_text.trim().is_empty() {
        return Vec::new();
    }

    let re = pdf_regexes();
    let after_soft = re.soft_hyphen.replace_all(raw_text, "$1$2");
    let mut cleaned = expand_ligatures(&after_soft)
        .replace("\r\n", "\n")
        .replace('\r', "\n");

    cleaned = strip_edge_page_numbers(&cleaned);
    if cleaned.trim().is_empty() {
        return Vec::new();
    }

    for _ in 0..3 {
        let updated = re.dehyphenate.replace_all(&cleaned, "$1$2").into_owned();
        if updated == cleaned {
            break;
        }
        cleaned = updated;
    }
    cleaned = cleaned.replace('\u{00ad}', "");

    let raw_lines: Vec<&str> = cleaned.split('\n').collect();
    let total_lines = raw_lines.len();
    let stripped_lines: Vec<String> = raw_lines
        .iter()
        .map(|line| line.split_whitespace().collect::<Vec<_>>().join(" "))
        .collect();

    let mut next_non_empty_arr: Vec<Option<&str>> = vec![None; total_lines];
    let mut blank_before_next_arr: Vec<bool> = vec![true; total_lines];
    let mut seen_next: Option<&str> = None;
    let mut gap_since_next = true;

    for rev_idx in (0..total_lines).rev() {
        next_non_empty_arr[rev_idx] = seen_next;
        blank_before_next_arr[rev_idx] = gap_since_next;
        let s_line = stripped_lines[rev_idx].as_str();
        if !s_line.is_empty() {
            seen_next = Some(s_line);
            gap_since_next = false;
        } else {
            gap_since_next = true;
        }
    }

    let mut blocks: Vec<(BlockKind, u8, String)> = Vec::new();
    let mut para_parts: Vec<String> = Vec::new();
    let mut list_parts: Vec<String> = Vec::new();
    let mut prev_was_blank = true;

    let flush_list = |list_parts: &mut Vec<String>, blocks: &mut Vec<(BlockKind, u8, String)>| {
        if !list_parts.is_empty() {
            let merged = list_parts.join(" ");
            list_parts.clear();
            if !merged.is_empty() {
                blocks.push((BlockKind::ListItem, 0, merged));
            }
        }
    };

    let flush_para = |para_parts: &mut Vec<String>, blocks: &mut Vec<(BlockKind, u8, String)>| {
        if !para_parts.is_empty() {
            let merged = para_parts.join(" ");
            para_parts.clear();
            if !merged.is_empty() {
                blocks.push((BlockKind::Paragraph, 0, merged));
            }
        }
    };

    for idx in 0..total_lines {
        let raw_line = raw_lines[idx];
        let stripped = stripped_lines[idx].as_str();
        if stripped.is_empty() {
            flush_list(&mut list_parts, &mut blocks);
            flush_para(&mut para_parts, &mut blocks);
            prev_was_blank = true;
            continue;
        }

        let next_non_empty = next_non_empty_arr[idx];
        let blank_before_next = blank_before_next_arr[idx];

        if let Some(caps) = re.bullet_line.captures(raw_line) {
            flush_list(&mut list_parts, &mut blocks);
            flush_para(&mut para_parts, &mut blocks);
            if let Some(m) = caps.get(1) {
                let item_text = m.as_str().split_whitespace().collect::<Vec<_>>().join(" ");
                if !item_text.is_empty() {
                    list_parts.push(item_text);
                }
            }
            prev_was_blank = false;
            continue;
        }

        let mut is_heading = false;
        if is_heading_candidate(stripped) {
            let followed_by_lowercase_wrap = !blank_before_next
                && next_non_empty
                    .and_then(|s| s.chars().next())
                    .is_some_and(|c| c.is_ascii_lowercase());

            if !followed_by_lowercase_wrap {
                let can_start_heading = prev_was_blank
                    || (para_parts.is_empty() && list_parts.is_empty())
                    || para_parts
                        .last()
                        .is_some_and(|last| re.sentence_terminal.is_match(last))
                    || list_parts
                        .last()
                        .is_some_and(|last| re.sentence_terminal.is_match(last));

                if can_start_heading {
                    if is_explicit_heading(stripped) {
                        is_heading = true;
                    } else if is_title_style_heading(stripped)
                        && (next_non_empty.is_some() || prev_was_blank)
                    {
                        is_heading = true;
                    } else if prev_was_blank
                        && blank_before_next
                        && next_non_empty.is_some()
                    {
                        let words: Vec<&str> = stripped.split_whitespace().collect();
                        if words.len() <= 8
                            && let Some(&last_w) = words.last()
                        {
                            let last_clean = re
                                .trailing_non_alpha
                                .replace(last_w, "")
                                .to_ascii_lowercase();
                            if !TRAILING_CONTINUATION_WORDS.contains(&last_clean.as_str()) {
                                is_heading = true;
                            }
                        }
                    }
                }
            }
        }

        if is_heading {
            flush_list(&mut list_parts, &mut blocks);
            flush_para(&mut para_parts, &mut blocks);
            blocks.push((BlockKind::Heading, 2, stripped.to_string()));
            prev_was_blank = false;
            continue;
        }

        if !list_parts.is_empty() {
            let leading_indent =
                raw_line.len() - raw_line.trim_start_matches([' ', '\t']).len();
            let starts_lower = stripped
                .chars()
                .next()
                .is_some_and(|c| c.is_ascii_lowercase());
            let prev_unterminated = list_parts
                .last()
                .is_some_and(|frag| !re.sentence_terminal.is_match(frag));

            if leading_indent >= 2 || starts_lower || prev_unterminated {
                list_parts.push(stripped.to_string());
                prev_was_blank = false;
                continue;
            }
            flush_list(&mut list_parts, &mut blocks);
        }

        para_parts.push(stripped.to_string());
        prev_was_blank = false;
    }

    flush_list(&mut list_parts, &mut blocks);
    flush_para(&mut para_parts, &mut blocks);
    blocks
}

// ============================================================================
// High-DPI Visual PDF Page PNG Renderer (CoreGraphics + Poppler/MuPDF + Pure-Rust)
// ============================================================================

/// Render a 0-based PDF page to lossless PNG bytes at `scale` (e.g. `2.0` -> 144 DPI).
pub fn render_pdf_page_png(path: &Path, page_index: usize, scale: f32) -> EngineResult<Vec<u8>> {
    if !scale.is_finite() || scale <= 0.0 {
        return Err(EngineError::Render(format!(
            "PDF render scale must be positive and finite, got {scale}"
        )));
    }
    if !path.is_file() {
        return Err(EngineError::DocumentNotFound(path.to_path_buf()));
    }

    #[cfg(target_os = "macos")]
    {
        match macos_cg::render_page_core_graphics(path, page_index, scale) {
            Ok(png_bytes) => return Ok(png_bytes),
            Err(EngineError::Render(msg)) if msg.contains("out of bounds") => {
                return Err(EngineError::Render(msg));
            }
            Err(_) => {
                // Fall through to CLI/software fallback if CoreGraphics rejects a quirk PDF.
            }
        }
    }

    render_pdf_page_png_fallback(path, page_index, scale, None)
}

fn render_pdf_page_png_with_sections(
    path: &Path,
    page_index: usize,
    scale: f32,
    preparsed_section: Option<&DocumentSection>,
    known_page_count: usize,
) -> EngineResult<Vec<u8>> {
    if !scale.is_finite() || scale <= 0.0 {
        return Err(EngineError::Render(format!(
            "PDF render scale must be positive and finite, got {scale}"
        )));
    }
    if page_index >= known_page_count {
        return Err(EngineError::Render(format!(
            "PDF page_index {page_index} out of bounds for PDF with {known_page_count} page(s)."
        )));
    }

    #[cfg(target_os = "macos")]
    {
        if let Ok(png_bytes) = macos_cg::render_page_core_graphics(path, page_index, scale) {
            return Ok(png_bytes);
        }
    }

    render_pdf_page_png_fallback(path, page_index, scale, preparsed_section)
}

#[cfg(target_os = "macos")]
mod macos_cg {
    use std::ffi::{CString, c_char, c_int, c_void};
    use std::os::unix::ffi::OsStrExt;
    use std::path::Path;

    use crate::error::{EngineError, EngineResult};
    use super::encode_rgba_to_png;

    type CGFloat = f64;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGPoint {
        x: CGFloat,
        y: CGFloat,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGSize {
        width: CGFloat,
        height: CGFloat,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGRect {
        origin: CGPoint,
        size: CGSize,
    }

    const K_CG_PDF_MEDIA_BOX: c_int = 0;
    const K_CG_PDF_CROP_BOX: c_int = 1;
    // kCGImageAlphaPremultipliedLast (1) | kCGBitmapByteOrder32Big (4 << 12 = 16384)
    const K_RGBA8_PREMULTIPLIED_BIG: u32 = 1 | (4 << 12);

    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGDataProviderCreateWithFilename(filename: *const c_char) -> *mut c_void;
        fn CGDataProviderRelease(provider: *mut c_void);

        fn CGPDFDocumentCreateWithProvider(provider: *mut c_void) -> *mut c_void;
        fn CGPDFDocumentRelease(document: *mut c_void);
        fn CGPDFDocumentIsUnlocked(document: *mut c_void) -> bool;
        fn CGPDFDocumentGetNumberOfPages(document: *mut c_void) -> usize;
        fn CGPDFDocumentGetPage(document: *mut c_void, page_number: usize) -> *mut c_void;

        fn CGPDFPageGetBoxRect(page: *mut c_void, rect_box: c_int) -> CGRect;
        fn CGPDFPageGetRotationAngle(page: *mut c_void) -> c_int;

        fn CGColorSpaceCreateDeviceRGB() -> *mut c_void;
        fn CGColorSpaceRelease(space: *mut c_void);

        fn CGBitmapContextCreate(
            data: *mut c_void,
            width: usize,
            height: usize,
            bits_per_component: usize,
            bytes_per_row: usize,
            space: *mut c_void,
            bitmap_info: u32,
        ) -> *mut c_void;
        fn CGContextRelease(c: *mut c_void);
        fn CGContextSetRGBFillColor(
            c: *mut c_void,
            red: CGFloat,
            green: CGFloat,
            blue: CGFloat,
            alpha: CGFloat,
        );
        fn CGContextFillRect(c: *mut c_void, rect: CGRect);
        fn CGContextSaveGState(c: *mut c_void);
        fn CGContextRestoreGState(c: *mut c_void);
        fn CGContextScaleCTM(c: *mut c_void, sx: CGFloat, sy: CGFloat);
        fn CGContextTranslateCTM(c: *mut c_void, tx: CGFloat, ty: CGFloat);
        fn CGContextRotateCTM(c: *mut c_void, angle: CGFloat);
        fn CGContextSetInterpolationQuality(c: *mut c_void, quality: c_int);
        fn CGContextSetAllowsAntialiasing(c: *mut c_void, allows: bool);
        fn CGContextSetShouldAntialias(c: *mut c_void, should: bool);
        fn CGContextDrawPDFPage(c: *mut c_void, page: *mut c_void);
    }

    struct ProviderGuard(*mut c_void);
    impl Drop for ProviderGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CGDataProviderRelease(self.0) };
            }
        }
    }

    struct PdfDocGuard(*mut c_void);
    impl Drop for PdfDocGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CGPDFDocumentRelease(self.0) };
            }
        }
    }

    struct ColorSpaceGuard(*mut c_void);
    impl Drop for ColorSpaceGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CGColorSpaceRelease(self.0) };
            }
        }
    }

    struct ContextGuard(*mut c_void);
    impl Drop for ContextGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CGContextRelease(self.0) };
            }
        }
    }

    pub(super) fn render_page_core_graphics(
        path: &Path,
        page_index: usize,
        scale: f32,
    ) -> EngineResult<Vec<u8>> {
        let c_path = CString::new(path.as_os_str().as_bytes()).map_err(|_| {
            EngineError::Render(format!("Invalid file path containing NUL: {}", path.display()))
        })?;

        let provider = ProviderGuard(unsafe { CGDataProviderCreateWithFilename(c_path.as_ptr()) });
        if provider.0.is_null() {
            return Err(EngineError::Render(format!(
                "CoreGraphics could not open PDF data provider for '{}'",
                path.display()
            )));
        }

        let pdf_doc = PdfDocGuard(unsafe { CGPDFDocumentCreateWithProvider(provider.0) });
        if pdf_doc.0.is_null() {
            return Err(EngineError::Render(format!(
                "CoreGraphics could not parse PDF document '{}'",
                path.display()
            )));
        }

        if unsafe { !CGPDFDocumentIsUnlocked(pdf_doc.0) } {
            return Err(EngineError::Render(format!(
                "PDF '{}' is locked/encrypted.",
                path.display()
            )));
        }

        let total_pages = unsafe { CGPDFDocumentGetNumberOfPages(pdf_doc.0) };
        if page_index >= total_pages {
            return Err(EngineError::Render(format!(
                "PDF page_index {page_index} out of bounds for PDF with {total_pages} page(s)."
            )));
        }

        // CoreGraphics PDF page indices are 1-based!
        let page = unsafe { CGPDFDocumentGetPage(pdf_doc.0, page_index + 1) };
        if page.is_null() {
            return Err(EngineError::Render(format!(
                "CoreGraphics returned null for page {} of '{}'",
                page_index + 1,
                path.display()
            )));
        }

        let mut box_rect = unsafe { CGPDFPageGetBoxRect(page, K_CG_PDF_CROP_BOX) };
        if box_rect.size.width <= 0.0 || box_rect.size.height <= 0.0 {
            box_rect = unsafe { CGPDFPageGetBoxRect(page, K_CG_PDF_MEDIA_BOX) };
        }
        if box_rect.size.width <= 0.0 || box_rect.size.height <= 0.0 {
            box_rect = CGRect {
                origin: CGPoint { x: 0.0, y: 0.0 },
                size: CGSize {
                    width: 612.0,
                    height: 792.0,
                },
            };
        }

        let rotation = unsafe { CGPDFPageGetRotationAngle(page) }.rem_euclid(360);
        let (vis_w, vis_h) = if rotation == 90 || rotation == 270 {
            (box_rect.size.height, box_rect.size.width)
        } else {
            (box_rect.size.width, box_rect.size.height)
        };

        let scale_f = f64::from(scale);
        let pixel_w = ((vis_w * scale_f).round() as usize).clamp(1, 8192);
        let pixel_h = ((vis_h * scale_f).round() as usize).clamp(1, 8192);
        let bytes_per_row = pixel_w * 4;
        let mut pixels = vec![255u8; pixel_h * bytes_per_row];

        let color_space = ColorSpaceGuard(unsafe { CGColorSpaceCreateDeviceRGB() });
        if color_space.0.is_null() {
            return Err(EngineError::Render(
                "CoreGraphics failed to create DeviceRGB color space.".to_string(),
            ));
        }

        let ctx = ContextGuard(unsafe {
            CGBitmapContextCreate(
                pixels.as_mut_ptr().cast::<c_void>(),
                pixel_w,
                pixel_h,
                8,
                bytes_per_row,
                color_space.0,
                K_RGBA8_PREMULTIPLIED_BIG,
            )
        });
        if ctx.0.is_null() {
            return Err(EngineError::Render(
                "CoreGraphics failed to allocate RGBA bitmap context.".to_string(),
            ));
        }

        unsafe {
            CGContextSetRGBFillColor(ctx.0, 1.0, 1.0, 1.0, 1.0);
            CGContextFillRect(
                ctx.0,
                CGRect {
                    origin: CGPoint { x: 0.0, y: 0.0 },
                    size: CGSize {
                        width: pixel_w as CGFloat,
                        height: pixel_h as CGFloat,
                    },
                },
            );
            // kCGInterpolationHigh = 3
            CGContextSetInterpolationQuality(ctx.0, 3);
            CGContextSetAllowsAntialiasing(ctx.0, true);
            CGContextSetShouldAntialias(ctx.0, true);

            CGContextSaveGState(ctx.0);
            let sx = (pixel_w as CGFloat) / vis_w;
            let sy = (pixel_h as CGFloat) / vis_h;
            CGContextScaleCTM(ctx.0, sx, sy);

            match rotation {
                90 => {
                    CGContextTranslateCTM(ctx.0, 0.0, box_rect.size.width);
                    CGContextRotateCTM(ctx.0, -std::f64::consts::FRAC_PI_2);
                }
                180 => {
                    CGContextTranslateCTM(ctx.0, box_rect.size.width, box_rect.size.height);
                    CGContextRotateCTM(ctx.0, std::f64::consts::PI);
                }
                270 => {
                    CGContextTranslateCTM(ctx.0, box_rect.size.height, 0.0);
                    CGContextRotateCTM(ctx.0, std::f64::consts::FRAC_PI_2);
                }
                _ => {}
            }

            CGContextTranslateCTM(ctx.0, -box_rect.origin.x, -box_rect.origin.y);
            CGContextDrawPDFPage(ctx.0, page);
            CGContextRestoreGState(ctx.0);
        }

        // Composite any semi-transparent premultiplied pixels onto white (alpha = 255).
        for px in pixels.chunks_exact_mut(4) {
            if px[3] < 255 {
                let bg = 255u16 - u16::from(px[3]);
                px[0] = (u16::from(px[0]) + bg).min(255) as u8;
                px[1] = (u16::from(px[1]) + bg).min(255) as u8;
                px[2] = (u16::from(px[2]) + bg).min(255) as u8;
                px[3] = 255;
            }
        }

        encode_rgba_to_png(&pixels, pixel_w as u32, pixel_h as u32)
    }
}

fn encode_rgba_to_png(rgba: &[u8], width: u32, height: u32) -> EngineResult<Vec<u8>> {
    let mut png_bytes = Vec::with_capacity((width as usize * height as usize) / 2 + 1024);
    let encoder =
        PngEncoder::new_with_quality(&mut png_bytes, CompressionType::Fast, FilterType::Adaptive);
    encoder
        .write_image(rgba, width, height, ExtendedColorType::Rgba8)
        .map_err(|e| EngineError::Render(format!("PNG encoding failed: {e}")))?;
    Ok(png_bytes)
}

fn render_pdf_page_png_fallback(
    path: &Path,
    page_index: usize,
    scale: f32,
    preparsed_section: Option<&DocumentSection>,
) -> EngineResult<Vec<u8>> {
    // Verify page bounds and extract text if needed for pure-Rust software preview fallback.
    let doc = Document::load(path).map_err(|e| {
        EngineError::Render(format!("Failed to open PDF '{}': {e}", path.display()))
    })?;
    let pages = doc.get_pages();
    let total_pages = pages.len();
    if page_index >= total_pages {
        return Err(EngineError::Render(format!(
            "PDF page_index {page_index} out of bounds for PDF with {total_pages} page(s)."
        )));
    }

    let dpi = ((72.0 * scale).round() as u32).clamp(36, 600);
    let page_1based = page_index + 1;

    // 1. Try Poppler `pdftoppm` if installed.
    if let Ok(tmpdir) = tempfile::tempdir() {
        let prefix = tmpdir.path().join("page");
        if let Ok(status) = Command::new("pdftoppm")
            .arg("-png")
            .arg("-r")
            .arg(dpi.to_string())
            .arg("-f")
            .arg(page_1based.to_string())
            .arg("-l")
            .arg(page_1based.to_string())
            .arg("-singlefile")
            .arg(path)
            .arg(&prefix)
            .output()
            && status.status.success()
        {
            let png_path = tmpdir.path().join("page.png");
            if let Ok(bytes) = std::fs::read(png_path)
                && bytes.starts_with(b"\x89PNG\r\n\x1a\n")
            {
                return Ok(bytes);
            }
        }

        // 2. Try MuPDF `mutool draw` if installed.
        let mutool_out = tmpdir.path().join("mutool_page.png");
        if let Ok(status) = Command::new("mutool")
            .arg("draw")
            .arg("-F")
            .arg("png")
            .arg("-r")
            .arg(dpi.to_string())
            .arg("-o")
            .arg(&mutool_out)
            .arg(path)
            .arg(page_1based.to_string())
            .output()
            && status.status.success()
            && let Ok(bytes) = std::fs::read(mutool_out)
            && bytes.starts_with(b"\x89PNG\r\n\x1a\n")
        {
            return Ok(bytes);
        }
    }

    // 3. Pure-Rust crisp PNG page preview synthesized from extracted page paragraphs.
    let text_lines: Vec<String> = if let Some(sec) = preparsed_section {
        sec.paragraphs.iter().map(|p| p.text.clone()).collect()
    } else if let Some(&page_id) = pages.values().nth(page_index) {
        let (raw_txt, _) = extract_page_text_and_margins(&doc, page_id, false);
        normalize_pdf_page_text(&raw_txt)
            .into_iter()
            .map(|(_, _, t)| t)
            .collect()
    } else {
        Vec::new()
    };

    render_software_text_preview_png(&text_lines, page_1based, scale)
}

/// Pure-Rust software page preview renderer guaranteeing valid PNG output without external binaries.
pub(crate) fn render_software_text_preview_png(
    paragraphs: &[String],
    page_number: usize,
    scale: f32,
) -> EngineResult<Vec<u8>> {
    let width = ((612.0 * scale).round() as u32).clamp(240, 4096);
    let height = ((792.0 * scale).round() as u32).clamp(320, 4096);
    let mut img = RgbaImage::from_pixel(width, height, Rgba([255, 255, 255, 255]));

    let border = Rgba([226, 230, 236, 255]);
    for x in 0..width {
        img.put_pixel(x, 0, border);
        img.put_pixel(x, height - 1, border);
    }
    for y in 0..height {
        img.put_pixel(0, y, border);
        img.put_pixel(width - 1, y, border);
    }

    let px_scale = (scale.round() as u32).clamp(1, 4);
    let glyph_adv_x = 6 * px_scale;
    let line_step_y = 10 * px_scale;
    let margin_x = (36 * px_scale).min(width / 8);
    let mut cursor_y = (36 * px_scale).min(height / 10);
    let max_cols = ((width.saturating_sub(margin_x * 2)) / glyph_adv_x.max(1)).max(16) as usize;

    let ink = Rgba([30, 34, 42, 255]);
    let muted = Rgba([130, 138, 150, 255]);

    draw_bitmap_line(&mut img, margin_x, cursor_y, px_scale, muted, &format!("Page {page_number}"));
    cursor_y += line_step_y * 2;

    for para in paragraphs {
        if cursor_y + line_step_y >= height.saturating_sub(margin_x) {
            break;
        }
        let mut line = String::new();
        for word in para.split_whitespace() {
            if !line.is_empty() && line.len() + 1 + word.len() > max_cols {
                draw_bitmap_line(&mut img, margin_x, cursor_y, px_scale, ink, &line);
                line.clear();
                cursor_y += line_step_y;
                if cursor_y + line_step_y >= height.saturating_sub(margin_x) {
                    break;
                }
            }
            if !line.is_empty() {
                line.push(' ');
            }
            line.push_str(word);
        }
        if !line.is_empty() && cursor_y + line_step_y < height.saturating_sub(margin_x) {
            draw_bitmap_line(&mut img, margin_x, cursor_y, px_scale, ink, &line);
            cursor_y += line_step_y + (line_step_y / 2);
        }
    }

    encode_rgba_to_png(img.as_raw(), width, height)
}

fn draw_bitmap_line(
    img: &mut RgbaImage,
    start_x: u32,
    start_y: u32,
    px_scale: u32,
    color: Rgba<u8>,
    text: &str,
) {
    let mut x = start_x;
    for ch in text.chars() {
        if x + 6 * px_scale >= img.width() {
            break;
        }
        let rows = glyph_5x7(ch);
        for (ry, &bits) in rows.iter().enumerate() {
            for rx in 0..5u32 {
                if (bits >> (4 - rx)) & 1 == 1 {
                    for dy in 0..px_scale {
                        for dx in 0..px_scale {
                            let px = x + rx * px_scale + dx;
                            let py = start_y + (ry as u32) * px_scale + dy;
                            if px < img.width() && py < img.height() {
                                img.put_pixel(px, py, color);
                            }
                        }
                    }
                }
            }
        }
        x += 6 * px_scale;
    }
}

fn glyph_5x7(ch: char) -> [u8; 7] {
    match ch.to_ascii_uppercase() {
        ' ' => [0, 0, 0, 0, 0, 0, 0],
        '.' => [0, 0, 0, 0, 0, 0b00100, 0b00100],
        ',' => [0, 0, 0, 0, 0, 0b00100, 0b01000],
        ':' => [0, 0b00100, 0, 0, 0, 0b00100, 0],
        '-' | '–' | '—' => [0, 0, 0, 0b11111, 0, 0, 0],
        '!' => [0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0, 0b00100],
        '?' => [0b01110, 0b10001, 0b00010, 0b00100, 0b00100, 0, 0b00100],
        '0' => [0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110],
        '1' => [0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110],
        '2' => [0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111],
        '3' => [0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110],
        '4' => [0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010],
        '5' => [0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110],
        '6' => [0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110],
        '7' => [0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000],
        '8' => [0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110],
        '9' => [0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100],
        'A' => [0b01110, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001],
        'B' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10001, 0b10001, 0b11110],
        'C' => [0b01110, 0b10001, 0b10000, 0b10000, 0b10000, 0b10001, 0b01110],
        'D' => [0b11100, 0b10010, 0b10001, 0b10001, 0b10001, 0b10010, 0b11100],
        'E' => [0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b11111],
        'F' => [0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b10000],
        'G' => [0b01110, 0b10001, 0b10000, 0b10111, 0b10001, 0b10001, 0b01111],
        'H' => [0b10001, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001],
        'I' => [0b01110, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110],
        'J' => [0b00111, 0b00010, 0b00010, 0b00010, 0b00010, 0b10010, 0b01100],
        'K' => [0b10001, 0b10010, 0b10100, 0b11000, 0b10100, 0b10010, 0b10001],
        'L' => [0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b11111],
        'M' => [0b10001, 0b11011, 0b10101, 0b10101, 0b10001, 0b10001, 0b10001],
        'N' => [0b10001, 0b11001, 0b10101, 0b10011, 0b10001, 0b10001, 0b10001],
        'O' => [0b01110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110],
        'P' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10000, 0b10000, 0b10000],
        'Q' => [0b01110, 0b10001, 0b10001, 0b10001, 0b10101, 0b10010, 0b01101],
        'R' => [0b11110, 0b10001, 0b10001, 0b11110, 0b10100, 0b10010, 0b10001],
        'S' => [0b01111, 0b10000, 0b10000, 0b01110, 0b00001, 0b00001, 0b11110],
        'T' => [0b11111, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100],
        'U' => [0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110],
        'V' => [0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01010, 0b00100],
        'W' => [0b10001, 0b10001, 0b10001, 0b10101, 0b10101, 0b11011, 0b10001],
        'X' => [0b10001, 0b10001, 0b01010, 0b00100, 0b01010, 0b10001, 0b10001],
        'Y' => [0b10001, 0b10001, 0b01010, 0b00100, 0b00100, 0b00100, 0b00100],
        'Z' => [0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b11111],
        _ => [0b01110, 0b10001, 0b00100, 0b01010, 0b10001, 0b01110, 0],
    }
}
