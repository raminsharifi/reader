use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{BufReader, Read, Seek};
use std::path::Path;
use std::sync::OnceLock;

use base64::Engine as _;
use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};
use regex::Regex;
use zip::ZipArchive;

use crate::chunker::{
    DEFAULT_MAX_CHARS, build_paragraphs_and_chunks, is_generic_alt, unescape_html_entities,
};
use crate::error::{EngineError, EngineResult};
use crate::models::{
    BlockKind, DocumentFormat, DocumentMetadata, DocumentSection, EmbeddedImage, ParagraphBlock,
    ParsedDocument, SpeechChunk, TocEntry,
};

const SKIP_TAG_NAMES: &[&str] = &[
    "script", "style", "head", "noscript", "template", "meta", "link", "title",
];

const VOID_HTML_TAGS: &[&str] = &[
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source",
    "track", "wbr",
];

const BLOCK_TAG_NAMES: &[&str] = &[
    "body",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "p",
    "blockquote",
    "li",
    "figcaption",
    "caption",
    "div",
    "section",
    "article",
    "main",
    "aside",
    "header",
    "footer",
    "figure",
    "ul",
    "ol",
    "dl",
    "dt",
    "dd",
    "pre",
    "table",
    "thead",
    "tbody",
    "tfoot",
    "tr",
    "address",
    "details",
    "summary",
    "hgroup",
    "form",
    "fieldset",
];

const PRUNED_EPUB_TYPES: &[&str] = &[
    "pagebreak",
    "doc-pagebreak",
    "noteref",
    "doc-noteref",
    "page-list",
    "doc-pagelist",
    "landmarks",
    "loi",
    "lot",
];

const GENERIC_CHAPTER_TITLES: &[&str] = &[
    "",
    "untitled",
    "untitled document",
    "unknown",
    "none",
    "document",
    "xhtml",
    "html",
    "chapter",
    "section",
];

const HTML_MEDIA_TYPES: &[&str] = &[
    "application/xhtml+xml",
    "text/html",
    "application/html+xml",
    "text/x-oeb1-document",
];

fn hidden_style_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        match Regex::new(r"(?i)(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b") {
            Ok(r) => r,
            Err(_) => unreachable!(),
        }
    })
}

fn generic_stem_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        match Regex::new(r"(?i)^(?:part|split|page|doc|item)[_-]?\d+$") {
            Ok(r) => r,
            Err(_) => unreachable!(),
        }
    })
}

#[derive(Debug, Clone)]
struct ManifestItem {
    id: String,
    opf_href: String,
    zip_path: String,
    exact_zip_entry: Option<String>,
    media_type: String,
    properties: HashSet<String>,
    is_cover_item: bool,
    is_nav_item: bool,
}

#[derive(Debug, Clone)]
struct RawTocNode {
    title: String,
    href: String,
    base_dir: String,
    children: Vec<RawTocNode>,
}

struct EpubPackage {
    opf_dir: String,
    title: String,
    creators: Vec<String>,
    language: String,
    publisher: String,
    description: String,
    cover_image: Option<Vec<u8>>,
    items: Vec<ManifestItem>,
    spine_indices: Vec<usize>,
    raw_toc: Vec<RawTocNode>,
    exact_lookup: HashMap<String, usize>,
    lower_lookup: HashMap<String, usize>,
    basename_lookup: HashMap<String, Option<usize>>,
}

struct ChapterCandidate {
    item_idx: usize,
    html_heading: String,
    html_title: String,
    paragraphs: Vec<ParagraphBlock>,
    chunks: Vec<SpeechChunk>,
    images: Vec<EmbeddedImage>,
}

impl ChapterCandidate {
    fn is_empty_or_nav_wrapper(&self, is_nav_item: bool) -> bool {
        if self.paragraphs.is_empty() && self.images.is_empty() {
            return true;
        }
        if is_nav_item && self.images.is_empty() {
            let has_non_heading = self.paragraphs.iter().any(|p| p.kind != BlockKind::Heading);
            if !has_non_heading {
                return true;
            }
        }
        false
    }
}

/// Parse an EPUB 2 or EPUB 3 archive from disk into a structured `ParsedDocument`.
pub fn parse_epub(path: &Path) -> EngineResult<ParsedDocument> {
    parse_epub_with_options(path, DEFAULT_MAX_CHARS, true)
}

/// Parse an EPUB 2 or EPUB 3 archive with custom speech chunk limit and alt-caption options.
pub fn parse_epub_with_options(
    path: &Path,
    max_chars: usize,
    include_image_alts: bool,
) -> EngineResult<ParsedDocument> {
    if !path.is_file() {
        return Err(EngineError::DocumentNotFound(path.to_path_buf()));
    }
    let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let file = File::open(&resolved)?;
    let reader = BufReader::new(file);
    parse_epub_reader(reader, &resolved, max_chars, include_image_alts)
}

/// Parse an EPUB archive from any seekable byte stream.
pub fn parse_epub_reader<R: Read + Seek>(
    reader: R,
    source_path: &Path,
    max_chars: usize,
    include_image_alts: bool,
) -> EngineResult<ParsedDocument> {
    let mut archive = ZipArchive::new(reader).map_err(|e| {
        EngineError::Parse(format!(
            "Invalid or corrupt EPUB archive '{}': {e}",
            source_path.display()
        ))
    })?;

    let (opf_zip_path, zip_lower_map) = locate_opf_in_zip(&mut archive)?;
    let pkg = load_package(&mut archive, &opf_zip_path, &zip_lower_map)?;

    let mut all_candidates = Vec::with_capacity(pkg.spine_indices.len());
    for &item_idx in &pkg.spine_indices {
        let candidate = extract_chapter_content(
            &mut archive,
            item_idx,
            &pkg,
            max_chars,
            include_image_alts,
        );
        all_candidates.push(candidate);
    }

    if all_candidates.is_empty() {
        return Err(EngineError::Parse(format!(
            "No readable chapters found in EPUB: {}",
            source_path.display()
        )));
    }

    let non_empty_indices: Vec<usize> = all_candidates
        .iter()
        .enumerate()
        .filter(|(_, c)| !c.is_empty_or_nav_wrapper(pkg.items[c.item_idx].is_nav_item))
        .map(|(idx, _)| idx)
        .collect();

    let kept_indices: Vec<usize> = if !non_empty_indices.is_empty() {
        non_empty_indices
    } else if let Some(non_nav) = all_candidates
        .iter()
        .position(|c| !pkg.items[c.item_idx].is_nav_item)
    {
        vec![non_nav]
    } else {
        vec![0]
    };

    let (toc_entries, toc_section_titles) = build_toc_and_section_titles(
        &pkg.raw_toc,
        &kept_indices,
        &all_candidates,
        &pkg.items,
        &pkg.opf_dir,
    );

    // Move kept candidates into `DocumentSection`s in order.
    let kept_set: HashSet<usize> = kept_indices.iter().copied().collect();
    let mut sections = Vec::with_capacity(kept_indices.len());
    let mut sec_idx = 0usize;
    for (cand_idx, cand) in all_candidates.into_iter().enumerate() {
        if !kept_set.contains(&cand_idx) {
            continue;
        }
        let title = toc_section_titles
            .get(&sec_idx)
            .cloned()
            .filter(|s| !s.is_empty())
            .or_else(|| (!cand.html_heading.is_empty()).then_some(cand.html_heading))
            .or_else(|| (!cand.html_title.is_empty()).then_some(cand.html_title))
            .unwrap_or_else(|| format!("Chapter {}", sec_idx + 1));

        let needs_ocr = cand
            .images
            .iter()
            .any(|img| img.data.is_some() && (img.alt.is_empty() || is_generic_alt(&img.alt)));

        let mut section = DocumentSection::new(sec_idx, title);
        section.page_number = None;
        section.paragraphs = cand.paragraphs;
        section.chunks = cand.chunks;
        section.images = cand.images;
        section.needs_ocr = needs_ocr;
        section.ocr_applied = false;
        sections.push(section);
        sec_idx += 1;
    }

    let final_toc = ensure_complete_toc(toc_entries, &sections);

    let fallback_stem = source_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    let metadata = DocumentMetadata {
        title: if pkg.title.is_empty() {
            fallback_stem
        } else {
            pkg.title
        },
        format: DocumentFormat::Epub,
        file_path: source_path.to_path_buf(),
        author: if pkg.creators.is_empty() {
            "Unknown Author".to_string()
        } else {
            pkg.creators.join(", ")
        },
        language: if pkg.language.is_empty() {
            "en".to_string()
        } else {
            pkg.language
        },
        page_count: None,
        chapter_count: sections.len(),
        cover_image: pkg.cover_image,
        publisher: pkg.publisher,
        description: pkg.description,
    };

    Ok(ParsedDocument {
        metadata,
        sections,
        toc: final_toc,
        previous_speech_indices: Default::default(),
    })
}

fn cp1252_to_char(b: u8) -> char {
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

fn decode_html_bytes(raw: &[u8]) -> String {
    if raw.is_empty() {
        return String::new();
    }
    if raw.starts_with(&[0xFF, 0xFE]) {
        let units = raw[2..]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]));
        return char::decode_utf16(units)
            .map(|r| r.unwrap_or('\u{FFFD}'))
            .filter(|&c| c != '\0')
            .collect();
    }
    if raw.starts_with(&[0xFE, 0xFF]) {
        let units = raw[2..]
            .chunks_exact(2)
            .map(|c| u16::from_be_bytes([c[0], c[1]]));
        return char::decode_utf16(units)
            .map(|r| r.unwrap_or('\u{FFFD}'))
            .filter(|&c| c != '\0')
            .collect();
    }
    let slice = raw.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(raw);
    if let Ok(utf8) = std::str::from_utf8(slice) {
        if utf8.contains('\0') {
            utf8.replace('\0', "")
        } else {
            utf8.to_string()
        }
    } else {
        slice
            .iter()
            .copied()
            .filter(|&b| b != 0)
            .map(cp1252_to_char)
            .collect()
    }
}

fn percent_decode(s: &str) -> String {
    if !s.contains('%') {
        return s.to_string();
    }
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let (Some(h1), Some(h2)) = (
                (bytes[i + 1] as char).to_digit(16),
                (bytes[i + 2] as char).to_digit(16),
            )
        {
            out.push(((h1 << 4) | h2) as u8);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn clean_href_path(href: &str) -> String {
    if href.is_empty() {
        return String::new();
    }
    let base = href
        .split('#')
        .next()
        .unwrap_or("")
        .split('?')
        .next()
        .unwrap_or("")
        .trim();
    if base.is_empty() {
        return String::new();
    }
    percent_decode(base).replace('\\', "/")
}

fn posix_dirname(path: &str) -> String {
    match path.rfind('/') {
        Some(idx) => path[..idx].to_string(),
        None => String::new(),
    }
}

fn posix_basename(path: &str) -> &str {
    match path.rfind('/') {
        Some(idx) => &path[idx + 1..],
        None => path,
    }
}

fn posix_normpath(path: &str) -> String {
    let mut stack: Vec<&str> = Vec::new();
    for seg in path.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".." {
            if let Some(&last) = stack.last()
                && last != ".."
            {
                stack.pop();
                continue;
            }
            stack.push("..");
        } else {
            stack.push(seg);
        }
    }
    stack.join("/")
}

fn strip_leading_parent_segments(path: &str) -> String {
    let mut parts: Vec<&str> = path
        .split('/')
        .filter(|s| !s.is_empty() && *s != ".")
        .collect();
    while parts.first() == Some(&"..") {
        parts.remove(0);
    }
    parts.join("/")
}

fn normalize_internal_path(href: &str, base_dir: &str) -> String {
    let cleaned = clean_href_path(href);
    if cleaned.is_empty() {
        return String::new();
    }
    if let Some(stripped) = cleaned.strip_prefix('/') {
        posix_normpath(stripped)
    } else if !base_dir.is_empty() {
        posix_normpath(&format!("{base_dir}/{cleaned}"))
    } else {
        posix_normpath(&cleaned)
    }
}

fn candidate_lookup_keys(href: &str, base_dir: &str, opf_dir: &str) -> Vec<String> {
    let cleaned = clean_href_path(href);
    if cleaned.is_empty() {
        return Vec::new();
    }
    let mut keys = Vec::new();
    let mut add = |val: String| {
        if !val.is_empty() && val != "." && !keys.contains(&val) {
            keys.push(val);
        }
    };

    if !base_dir.is_empty() {
        let rel_norm = normalize_internal_path(&cleaned, base_dir);
        let stripped_rel = strip_leading_parent_segments(&rel_norm);
        add(rel_norm.clone());
        add(stripped_rel);
        if !opf_dir.is_empty() && !rel_norm.starts_with(&format!("{opf_dir}/")) {
            add(normalize_internal_path(&rel_norm, opf_dir));
        }
    }

    let direct_norm = normalize_internal_path(&cleaned, "");
    let stripped = strip_leading_parent_segments(&direct_norm);
    add(direct_norm);
    add(stripped.clone());

    if !opf_dir.is_empty() {
        let prefix = format!("{opf_dir}/");
        if !stripped.is_empty() && !stripped.starts_with(&prefix) {
            add(normalize_internal_path(&stripped, opf_dir));
        }
        if let Some(rest) = stripped.strip_prefix(&prefix) {
            add(rest.to_string());
        }
    }

    keys
}

fn local_xml_name(raw_name: &[u8]) -> String {
    let s = String::from_utf8_lossy(raw_name);
    let after_brace = s.rsplit('}').next().unwrap_or(&s);
    let after_colon = after_brace.rsplit(':').next().unwrap_or(after_brace);
    after_colon.to_ascii_lowercase()
}

fn attr_map(e: &BytesStart<'_>) -> Vec<(String, String)> {
    let mut attrs = Vec::new();
    for attr in e.attributes().with_checks(false).flatten() {
        let key = String::from_utf8_lossy(attr.key.as_ref()).to_ascii_lowercase();
        let raw_val = String::from_utf8_lossy(&attr.value);
        let val = unescape_html_entities(&raw_val);
        attrs.push((key, val));
    }
    attrs
}

fn get_attr<'a>(attrs: &'a [(String, String)], local_key: &str) -> Option<&'a str> {
    for (k, v) in attrs {
        if k == local_key || k.ends_with(&format!(":{local_key}")) {
            return Some(v.as_str());
        }
    }
    None
}

fn read_zip_entry_safe<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    entry_name: &str,
) -> Option<Vec<u8>> {
    let mut entry = archive.by_name(entry_name).ok()?;
    let mut buf = Vec::with_capacity(entry.size().min(16 * 1024 * 1024) as usize);
    entry.read_to_end(&mut buf).ok()?;
    Some(buf)
}

fn locate_opf_in_zip<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
) -> EngineResult<(String, HashMap<String, String>)> {
    let mut lower_map = HashMap::new();
    for i in 0..archive.len() {
        let Ok(file) = archive.by_index_raw(i) else {
            continue;
        };
        if file.is_dir() {
            continue;
        }
        let exact = file.name().to_string();
        let norm = exact.replace('\\', "/");
        let norm = norm.trim_start_matches('/');
        lower_map
            .entry(norm.to_ascii_lowercase())
            .or_insert(exact);
    }

    if lower_map.is_empty() {
        return Err(EngineError::Parse("EPUB archive is empty.".to_string()));
    }

    if let Some(container_entry) = lower_map.get("meta-inf/container.xml").cloned() {
        let container_bytes = read_zip_entry_safe(archive, &container_entry).ok_or_else(|| {
            EngineError::Parse("Corrupt EPUB META-INF/container.xml".to_string())
        })?;
        let container_xml = decode_html_bytes(&container_bytes);
        let mut reader = Reader::from_str(&container_xml);
        reader.config_mut().check_end_names = false;
        let mut opf_candidate = String::new();

        loop {
            match reader.read_event() {
                Ok(Event::Start(e) | Event::Empty(e)) => {
                    if local_xml_name(e.name().as_ref()) == "rootfile" {
                        let attrs = attr_map(&e);
                        if let Some(fp) = get_attr(&attrs, "full-path") {
                            let trimmed = fp.trim();
                            if !trimmed.is_empty() {
                                opf_candidate = trimmed.to_string();
                                break;
                            }
                        }
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }

        if !opf_candidate.is_empty() {
            let norm_opf = normalize_internal_path(&opf_candidate, "");
            if let Some(matched) = lower_map.get(&norm_opf.to_ascii_lowercase()) {
                return Ok((matched.replace('\\', "/"), lower_map));
            }
        }
    }

    // Fallback: locate any `.opf` file in the archive.
    let mut opf_entries: Vec<(&String, &String)> = lower_map
        .iter()
        .filter(|(lower, _)| lower.ends_with(".opf"))
        .collect();
    opf_entries.sort_by(|a, b| a.0.cmp(b.0));
    if let Some((_, exact)) = opf_entries.first() {
        return Ok((exact.replace('\\', "/"), lower_map));
    }

    Err(EngineError::Parse(
        "Archive is not a valid EPUB (missing META-INF/container.xml and OPF package)."
            .to_string(),
    ))
}

fn guess_media_type_from_path(path: &str) -> &'static str {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".xhtml") || lower.ends_with(".xht") {
        "application/xhtml+xml"
    } else if lower.ends_with(".html") || lower.ends_with(".htm") {
        "text/html"
    } else if lower.ends_with(".ncx") {
        "application/x-dtbncx+xml"
    } else if lower.ends_with(".png") {
        "image/png"
    } else if lower.ends_with(".jpg") || lower.ends_with(".jpeg") {
        "image/jpeg"
    } else if lower.ends_with(".webp") {
        "image/webp"
    } else if lower.ends_with(".gif") {
        "image/gif"
    } else if lower.ends_with(".svg") {
        "image/svg+xml"
    } else if lower.ends_with(".bmp") {
        "image/bmp"
    } else {
        ""
    }
}

fn sniff_image_media_type(data: Option<&[u8]>, path_hint: &str, declared: &str) -> String {
    let norm_declared = declared.trim().to_ascii_lowercase();
    if norm_declared == "image/jpg" {
        return "image/jpeg".to_string();
    }
    if norm_declared.starts_with("image/") {
        return norm_declared;
    }

    if let Some(bytes) = data {
        if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            return "image/png".to_string();
        }
        if bytes.starts_with(b"\xff\xd8\xff") {
            return "image/jpeg".to_string();
        }
        if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
            return "image/gif".to_string();
        }
        if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
            return "image/webp".to_string();
        }
        if bytes.starts_with(b"BM") {
            return "image/bmp".to_string();
        }
        if bytes.starts_with(b"II*\x00") || bytes.starts_with(b"MM\x00*") {
            return "image/tiff".to_string();
        }
        let head = &bytes[..bytes.len().min(256)];
        let head_str = String::from_utf8_lossy(head);
        if head_str.trim_start().starts_with("<svg") || head_str.contains("<svg") {
            return "image/svg+xml".to_string();
        }
    }

    let guessed = guess_media_type_from_path(path_hint);
    if guessed.starts_with("image/") {
        return guessed.to_string();
    }
    "image/png".to_string()
}

fn clean_metadata_text(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let stripped = if trimmed.contains('<') && trimmed.contains('>') {
        // Strip inline HTML tags inside `<dc:description>` etc.
        let mut out = String::with_capacity(trimmed.len());
        let mut in_tag = false;
        for ch in trimmed.chars() {
            if ch == '<' {
                in_tag = true;
                out.push(' ');
            } else if ch == '>' {
                in_tag = false;
            } else if !in_tag {
                out.push(ch);
            }
        }
        out
    } else {
        trimmed.to_string()
    };
    stripped.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn register_item_lookups(
    items: &[ManifestItem],
    opf_dir: &str,
) -> (
    HashMap<String, usize>,
    HashMap<String, usize>,
    HashMap<String, Option<usize>>,
) {
    let mut exact = HashMap::new();
    let mut lower = HashMap::new();
    let mut basenames: HashMap<String, Option<usize>> = HashMap::new();

    for (idx, item) in items.iter().enumerate() {
        let mut aliases = Vec::new();
        for raw in [&item.zip_path, &item.opf_href] {
            let norm = normalize_internal_path(raw, "");
            let stripped = strip_leading_parent_segments(&norm);
            for cand in [&norm, &stripped] {
                if !cand.is_empty() && !aliases.contains(cand) {
                    aliases.push(cand.clone());
                }
            }
            if !opf_dir.is_empty() && !stripped.is_empty() {
                let prefix = format!("{opf_dir}/");
                if !stripped.starts_with(&prefix) {
                    let joined = normalize_internal_path(&stripped, opf_dir);
                    if !joined.is_empty() && !aliases.contains(&joined) {
                        aliases.push(joined);
                    }
                } else if let Some(rel) = stripped.strip_prefix(&prefix)
                    && !rel.is_empty()
                {
                    let rel_str = rel.to_string();
                    if !aliases.contains(&rel_str) {
                        aliases.push(rel_str);
                    }
                }
            }
        }

        for alias in aliases {
            exact.entry(alias.clone()).or_insert(idx);
            lower.entry(alias.to_ascii_lowercase()).or_insert(idx);
        }

        let bname_src = if !item.zip_path.is_empty() {
            &item.zip_path
        } else {
            &item.opf_href
        };
        let bname = posix_basename(bname_src).to_ascii_lowercase();
        if !bname.is_empty() {
            match basenames.get(&bname) {
                None => {
                    basenames.insert(bname, Some(idx));
                }
                Some(Some(existing)) if *existing != idx => {
                    basenames.insert(bname, None);
                }
                _ => {}
            }
        }
    }

    (exact, lower, basenames)
}

fn resolve_item_index(
    href: &str,
    base_dir: &str,
    opf_dir: &str,
    exact_lookup: &HashMap<String, usize>,
    lower_lookup: &HashMap<String, usize>,
    basename_lookup: &HashMap<String, Option<usize>>,
) -> Option<usize> {
    let candidates = candidate_lookup_keys(href, base_dir, opf_dir);
    for key in &candidates {
        if let Some(&idx) = exact_lookup.get(key) {
            return Some(idx);
        }
    }
    for key in &candidates {
        if let Some(&idx) = lower_lookup.get(&key.to_ascii_lowercase()) {
            return Some(idx);
        }
    }
    let cleaned = clean_href_path(href);
    if !cleaned.is_empty() {
        let bname = posix_basename(&cleaned).to_ascii_lowercase();
        if let Some(Some(idx)) = basename_lookup.get(&bname) {
            return Some(*idx);
        }
    }
    None
}

fn load_package<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    opf_zip_path: &str,
    zip_lower_map: &HashMap<String, String>,
) -> EngineResult<EpubPackage> {
    let opf_entry = zip_lower_map
        .get(&opf_zip_path.to_ascii_lowercase())
        .map(String::as_str)
        .unwrap_or(opf_zip_path);
    let opf_bytes = read_zip_entry_safe(archive, opf_entry).ok_or_else(|| {
        EngineError::Parse(format!(
            "Cannot read OPF package file '{opf_zip_path}' in EPUB archive."
        ))
    })?;

    let opf_dir = posix_dirname(opf_zip_path);
    let opf_xml = decode_html_bytes(&opf_bytes);

    let mut reader = Reader::from_str(&opf_xml);
    reader.config_mut().check_end_names = false;

    let mut titles = Vec::new();
    let mut creators = Vec::new();
    let mut languages = Vec::new();
    let mut publishers = Vec::new();
    let mut descriptions = Vec::new();
    let mut cover_meta_ids = Vec::new();
    let mut guide_cover_hrefs = Vec::new();

    let mut items = Vec::new();
    let mut items_by_id: HashMap<String, usize> = HashMap::new();
    let mut spine_idrefs = Vec::new();
    let mut spine_toc_id = String::new();

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum OpfSection {
        None,
        Metadata,
        Manifest,
        Spine,
        Guide,
    }

    let mut section = OpfSection::None;
    let mut active_meta_tag: Option<(String, Vec<(String, String)>, String)> = None;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = local_xml_name(e.name().as_ref());
                let attrs = attr_map(&e);
                match name.as_str() {
                    "metadata" => section = OpfSection::Metadata,
                    "manifest" => section = OpfSection::Manifest,
                    "spine" => {
                        section = OpfSection::Spine;
                        if let Some(toc_attr) = get_attr(&attrs, "toc") {
                            spine_toc_id = toc_attr.trim().to_string();
                        }
                    }
                    "guide" => section = OpfSection::Guide,
                    _ => match section {
                        OpfSection::Metadata => {
                            active_meta_tag = Some((name, attrs, String::new()));
                        }
                        OpfSection::Manifest if name == "item" => {
                            push_manifest_item(&attrs, &opf_dir, zip_lower_map, &mut items, &mut items_by_id);
                        }
                        OpfSection::Spine if name == "itemref" => {
                            if let Some(idref) = get_attr(&attrs, "idref") {
                                let trimmed = idref.trim();
                                if !trimmed.is_empty() {
                                    spine_idrefs.push(trimmed.to_string());
                                }
                            }
                        }
                        OpfSection::Guide if name == "reference" => {
                            if get_attr(&attrs, "type")
                                .map(|t| t.trim().eq_ignore_ascii_case("cover"))
                                .unwrap_or(false)
                                && let Some(href) = get_attr(&attrs, "href")
                            {
                                let trimmed = href.trim();
                                if !trimmed.is_empty() {
                                    guide_cover_hrefs.push(trimmed.to_string());
                                }
                            }
                        }
                        _ => {}
                    },
                }
            }
            Ok(Event::Empty(e)) => {
                let name = local_xml_name(e.name().as_ref());
                let attrs = attr_map(&e);
                match section {
                    OpfSection::Metadata => {
                        record_opf_metadata(&name, &attrs, "", &mut titles, &mut creators, &mut languages, &mut publishers, &mut descriptions, &mut cover_meta_ids);
                    }
                    OpfSection::Manifest if name == "item" => {
                        push_manifest_item(&attrs, &opf_dir, zip_lower_map, &mut items, &mut items_by_id);
                    }
                    OpfSection::Spine if name == "itemref" => {
                        if let Some(idref) = get_attr(&attrs, "idref") {
                            let trimmed = idref.trim();
                            if !trimmed.is_empty() {
                                spine_idrefs.push(trimmed.to_string());
                            }
                        }
                    }
                    OpfSection::Guide if name == "reference" => {
                        if get_attr(&attrs, "type")
                            .map(|t| t.trim().eq_ignore_ascii_case("cover"))
                            .unwrap_or(false)
                            && let Some(href) = get_attr(&attrs, "href")
                        {
                            let trimmed = href.trim();
                            if !trimmed.is_empty() {
                                guide_cover_hrefs.push(trimmed.to_string());
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Text(t)) => {
                if let Some((_, _, buf)) = active_meta_tag.as_mut() {
                    let s = String::from_utf8_lossy(t.as_ref());
                    buf.push_str(&unescape_html_entities(&s));
                }
            }
            Ok(Event::CData(t)) => {
                if let Some((_, _, buf)) = active_meta_tag.as_mut() {
                    buf.push_str(&String::from_utf8_lossy(t.as_ref()));
                }
            }
            Ok(Event::End(e)) => {
                let name = local_xml_name(e.name().as_ref());
                match name.as_str() {
                    "metadata" | "manifest" | "spine" | "guide" => {
                        section = OpfSection::None;
                        active_meta_tag = None;
                    }
                    _ if section == OpfSection::Metadata => {
                        if let Some((open_name, attrs, text)) = active_meta_tag.take() {
                            record_opf_metadata(
                                &open_name,
                                &attrs,
                                &text,
                                &mut titles,
                                &mut creators,
                                &mut languages,
                                &mut publishers,
                                &mut descriptions,
                                &mut cover_meta_ids,
                            );
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Eof) => break,
            Err(err) => {
                return Err(EngineError::Parse(format!(
                    "Malformed OPF XML in EPUB archive: {err}"
                )));
            }
            _ => {}
        }
    }

    // Register unmanifested files in the ZIP so relative references still work.
    let known_lower: HashSet<String> = items
        .iter()
        .filter(|it| !it.zip_path.is_empty())
        .map(|it| it.zip_path.to_ascii_lowercase())
        .collect();

    let mut extra_entries: Vec<(&String, &String)> = zip_lower_map.iter().collect();
    extra_entries.sort_by(|a, b| a.0.cmp(b.0));
    let opf_prefix_lower = if opf_dir.is_empty() {
        String::new()
    } else {
        format!("{}/", opf_dir.to_ascii_lowercase())
    };
    for (lower_name, exact_name) in extra_entries {
        if known_lower.contains(lower_name)
            || lower_name == "mimetype"
            || lower_name.starts_with("meta-inf/")
        {
            continue;
        }
        let norm_exact = exact_name.replace('\\', "/");
        let rel_href = if !opf_prefix_lower.is_empty() && lower_name.starts_with(&opf_prefix_lower)
        {
            norm_exact[opf_dir.len() + 1..].to_string()
        } else {
            norm_exact.clone()
        };
        let media_type = guess_media_type_from_path(&norm_exact).to_string();
        items.push(ManifestItem {
            id: String::new(),
            opf_href: rel_href,
            zip_path: norm_exact,
            exact_zip_entry: Some(exact_name.clone()),
            media_type,
            properties: HashSet::new(),
            is_cover_item: false,
            is_nav_item: false,
        });
    }

    let (exact_lookup, lower_lookup, basename_lookup) = register_item_lookups(&items, &opf_dir);

    let mut spine_indices = Vec::new();
    let mut seen_spine_paths = HashSet::new();
    for idref in &spine_idrefs {
        let resolved = items_by_id.get(idref).copied().or_else(|| {
            resolve_item_index(
                idref,
                &opf_dir,
                &opf_dir,
                &exact_lookup,
                &lower_lookup,
                &basename_lookup,
            )
        });
        if let Some(idx) = resolved {
            let item = &items[idx];
            if item.exact_zip_entry.is_some() && seen_spine_paths.insert(item.zip_path.clone()) {
                spine_indices.push(idx);
            }
        }
    }

    if spine_indices.is_empty() {
        for (idx, item) in items.iter().enumerate() {
            let lower_path = item.zip_path.to_ascii_lowercase();
            let is_html_ext = lower_path.ends_with(".xhtml")
                || lower_path.ends_with(".html")
                || lower_path.ends_with(".htm");
            if item.exact_zip_entry.is_some()
                && (HTML_MEDIA_TYPES.contains(&item.media_type.as_str()) || is_html_ext)
                && seen_spine_paths.insert(item.zip_path.clone())
            {
                spine_indices.push(idx);
            }
        }
    }

    if spine_indices.is_empty() {
        return Err(EngineError::Parse(
            "EPUB archive contains no readable XHTML/HTML chapters.".to_string(),
        ));
    }

    // Parse TOC: prefer EPUB 3 `<nav>` item, fallback to EPUB 2 NCX.
    let nav_idx = items
        .iter()
        .position(|it| it.is_nav_item && it.exact_zip_entry.is_some());
    let ncx_idx = if !spine_toc_id.is_empty() {
        items_by_id
            .get(&spine_toc_id)
            .copied()
            .filter(|&i| items[i].exact_zip_entry.is_some())
    } else {
        None
    }
    .or_else(|| {
        items.iter().position(|it| {
            it.exact_zip_entry.is_some()
                && (it.media_type == "application/x-dtbncx+xml"
                    || it.zip_path.to_ascii_lowercase().ends_with(".ncx"))
        })
    });

    let mut raw_toc = Vec::new();
    if let Some(n_idx) = nav_idx
        && let Some(entry_name) = items[n_idx].exact_zip_entry.as_deref()
        && let Some(nav_bytes) = read_zip_entry_safe(archive, entry_name)
    {
        raw_toc = parse_nav_toc_html(&nav_bytes, &posix_dirname(&items[n_idx].zip_path));
    }
    if raw_toc.is_empty()
        && let Some(c_idx) = ncx_idx
        && let Some(entry_name) = items[c_idx].exact_zip_entry.as_deref()
        && let Some(ncx_bytes) = read_zip_entry_safe(archive, entry_name)
    {
        raw_toc = parse_ncx_toc_xml(&ncx_bytes, &posix_dirname(&items[c_idx].zip_path));
    }

    let cover_image = find_cover_bytes(
        archive,
        &items,
        &items_by_id,
        &cover_meta_ids,
        &guide_cover_hrefs,
        &exact_lookup,
        &lower_lookup,
        &basename_lookup,
        &opf_dir,
    );

    Ok(EpubPackage {
        opf_dir,
        title: titles.into_iter().next().unwrap_or_default(),
        creators,
        language: languages.into_iter().next().unwrap_or_default(),
        publisher: publishers.into_iter().next().unwrap_or_default(),
        description: descriptions.into_iter().next().unwrap_or_default(),
        cover_image,
        items,
        spine_indices,
        raw_toc,
        exact_lookup,
        lower_lookup,
        basename_lookup,
    })
}

#[allow(clippy::too_many_arguments)]
fn record_opf_metadata(
    name: &str,
    attrs: &[(String, String)],
    raw_text: &str,
    titles: &mut Vec<String>,
    creators: &mut Vec<String>,
    languages: &mut Vec<String>,
    publishers: &mut Vec<String>,
    descriptions: &mut Vec<String>,
    cover_meta_ids: &mut Vec<String>,
) {
    let text_val = clean_metadata_text(raw_text);
    match name {
        "title" if !text_val.is_empty() => titles.push(text_val),
        "creator" if !text_val.is_empty() => creators.push(text_val),
        "language" if !text_val.is_empty() => languages.push(text_val),
        "publisher" if !text_val.is_empty() => publishers.push(text_val),
        "description" if !text_val.is_empty() => descriptions.push(text_val),
        "cover" => {
            let cid = get_attr(attrs, "content").unwrap_or(&text_val).trim();
            if !cid.is_empty() {
                cover_meta_ids.push(cid.to_string());
            }
        }
        "meta" => {
            let meta_name = get_attr(attrs, "name").unwrap_or("").trim();
            let meta_prop = get_attr(attrs, "property").unwrap_or("").trim();
            if meta_name.eq_ignore_ascii_case("cover") {
                let cid = get_attr(attrs, "content").unwrap_or(&text_val).trim();
                if !cid.is_empty() {
                    cover_meta_ids.push(cid.to_string());
                }
            } else if meta_prop.eq_ignore_ascii_case("cover-image") && !text_val.is_empty() {
                cover_meta_ids.push(text_val);
            }
        }
        _ => {}
    }
}

fn push_manifest_item(
    attrs: &[(String, String)],
    opf_dir: &str,
    zip_lower_map: &HashMap<String, String>,
    items: &mut Vec<ManifestItem>,
    items_by_id: &mut HashMap<String, usize>,
) {
    let id = get_attr(attrs, "id").unwrap_or("").trim().to_string();
    let raw_href = get_attr(attrs, "href").unwrap_or("").trim();
    let opf_href = clean_href_path(raw_href);
    if opf_href.is_empty() {
        return;
    }

    let mut media_type = get_attr(attrs, "media-type")
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    if media_type == "image/jpg" {
        media_type = "image/jpeg".to_string();
    }

    let properties: HashSet<String> = get_attr(attrs, "properties")
        .unwrap_or("")
        .split_whitespace()
        .map(|p| p.trim().to_ascii_lowercase())
        .filter(|p| !p.is_empty())
        .collect();

    let zip_path = normalize_internal_path(&opf_href, opf_dir);
    let exact_entry = zip_lower_map
        .get(&zip_path.to_ascii_lowercase())
        .cloned()
        .or_else(|| {
            let stripped = strip_leading_parent_segments(&opf_href);
            zip_lower_map.get(&stripped.to_ascii_lowercase()).cloned()
        });

    let resolved_zip_path = exact_entry
        .as_deref()
        .map(|s| s.replace('\\', "/"))
        .unwrap_or(zip_path);

    let is_cover_item = properties.contains("cover-image");
    let is_nav_item = properties.contains("nav");
    let idx = items.len();
    items.push(ManifestItem {
        id: id.clone(),
        opf_href,
        zip_path: resolved_zip_path,
        exact_zip_entry: exact_entry,
        media_type,
        properties,
        is_cover_item,
        is_nav_item,
    });
    if !id.is_empty() {
        items_by_id.insert(id, idx);
    }
}

fn extract_first_image_from_xhtml<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    html_bytes: &[u8],
    html_dir: &str,
    items: &[ManifestItem],
    exact_lookup: &HashMap<String, usize>,
    lower_lookup: &HashMap<String, usize>,
    basename_lookup: &HashMap<String, Option<usize>>,
    opf_dir: &str,
) -> Option<Vec<u8>> {
    if html_bytes.is_empty() {
        return None;
    }
    let markup = decode_html_bytes(html_bytes);
    let mut reader = Reader::from_str(&markup);
    reader.config_mut().check_end_names = false;
    let mut img_href = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e) | Event::Empty(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if name == "img" {
                    let attrs = attr_map(&e);
                    if let Some(src) = get_attr(&attrs, "src") {
                        let s = src.trim();
                        if !s.is_empty() {
                            img_href = s.to_string();
                            break;
                        }
                    }
                } else if name == "image" {
                    let attrs = attr_map(&e);
                    if let Some(href) = get_attr(&attrs, "href") {
                        let s = href.trim();
                        if !s.is_empty() {
                            img_href = s.to_string();
                            break;
                        }
                    }
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    if img_href.is_empty() {
        return None;
    }

    let target_idx = resolve_item_index(
        &img_href,
        html_dir,
        opf_dir,
        exact_lookup,
        lower_lookup,
        basename_lookup,
    )?;
    let entry_name = items[target_idx].exact_zip_entry.as_deref()?;
    read_zip_entry_safe(archive, entry_name)
}

#[allow(clippy::too_many_arguments)]
fn find_cover_bytes<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    items: &[ManifestItem],
    items_by_id: &HashMap<String, usize>,
    cover_meta_ids: &[String],
    guide_cover_hrefs: &[String],
    exact_lookup: &HashMap<String, usize>,
    lower_lookup: &HashMap<String, usize>,
    basename_lookup: &HashMap<String, Option<usize>>,
    opf_dir: &str,
) -> Option<Vec<u8>> {
    // 1. Explicit `properties="cover-image"` manifest item.
    for item in items {
        if (item.is_cover_item || item.properties.contains("cover-image"))
            && !item.media_type.starts_with("application/xhtml")
            && let Some(entry_name) = item.exact_zip_entry.as_deref()
            && let Some(data) = read_zip_entry_safe(archive, entry_name)
            && !data.is_empty()
        {
            return Some(data);
        }
    }

    // 2. OPF `<meta name="cover" content="...">` pointing to an item ID or href.
    for raw_ref in cover_meta_ids {
        let ref_clean = raw_ref.trim();
        if ref_clean.is_empty() {
            continue;
        }
        let target_idx = items_by_id.get(ref_clean).copied().or_else(|| {
            resolve_item_index(
                ref_clean,
                opf_dir,
                opf_dir,
                exact_lookup,
                lower_lookup,
                basename_lookup,
            )
        });
        if let Some(idx) = target_idx {
            let item = &items[idx];
            if let Some(entry_name) = item.exact_zip_entry.as_deref()
                && let Some(data) = read_zip_entry_safe(archive, entry_name)
                && !data.is_empty()
            {
                if item.media_type.starts_with("image/") {
                    return Some(data);
                }
                if let Some(extracted) = extract_first_image_from_xhtml(
                    archive,
                    &data,
                    &posix_dirname(&item.zip_path),
                    items,
                    exact_lookup,
                    lower_lookup,
                    basename_lookup,
                    opf_dir,
                ) {
                    return Some(extracted);
                }
            }
        }
    }

    // 3. XHTML cover wrapper (`properties="cover"` or `<guide><reference type="cover">`).
    for item in items {
        if item.properties.contains("cover")
            && !item.media_type.starts_with("image/")
            && let Some(entry_name) = item.exact_zip_entry.as_deref()
            && let Some(data) = read_zip_entry_safe(archive, entry_name)
            && let Some(extracted) = extract_first_image_from_xhtml(
                archive,
                &data,
                &posix_dirname(&item.zip_path),
                items,
                exact_lookup,
                lower_lookup,
                basename_lookup,
                opf_dir,
            )
        {
            return Some(extracted);
        }
    }

    for g_href in guide_cover_hrefs {
        if let Some(idx) = resolve_item_index(
            g_href,
            opf_dir,
            opf_dir,
            exact_lookup,
            lower_lookup,
            basename_lookup,
        ) {
            let item = &items[idx];
            if let Some(entry_name) = item.exact_zip_entry.as_deref()
                && let Some(data) = read_zip_entry_safe(archive, entry_name)
                && !data.is_empty()
            {
                if item.media_type.starts_with("image/") {
                    return Some(data);
                }
                if let Some(extracted) = extract_first_image_from_xhtml(
                    archive,
                    &data,
                    &posix_dirname(&item.zip_path),
                    items,
                    exact_lookup,
                    lower_lookup,
                    basename_lookup,
                    opf_dir,
                ) {
                    return Some(extracted);
                }
            }
        }
    }

    // 4. Manifest image item with "cover" in ID or filename.
    for item in items {
        if HTML_MEDIA_TYPES.contains(&item.media_type.as_str()) {
            continue;
        }
        let id_lower = item.id.to_ascii_lowercase();
        let bname_src = if !item.opf_href.is_empty() {
            &item.opf_href
        } else {
            &item.zip_path
        };
        let name_lower = posix_basename(bname_src).to_ascii_lowercase();
        if !id_lower.contains("cover") && !name_lower.contains("cover") {
            continue;
        }
        let Some(entry_name) = item.exact_zip_entry.as_deref() else {
            continue;
        };
        let Some(raw_data) = read_zip_entry_safe(archive, entry_name) else {
            continue;
        };
        if raw_data.is_empty() {
            continue;
        }
        let is_image = item.media_type.starts_with("image/")
            || sniff_image_media_type(Some(&raw_data), &item.opf_href, "").starts_with("image/");
        if is_image {
            return Some(raw_data);
        }
    }

    None
}

fn nav_has_toc_token(attrs: &[(String, String)]) -> bool {
    for (k, v) in attrs {
        if k.ends_with("type") || k == "role" {
            for tok in v.split_whitespace() {
                if tok.eq_ignore_ascii_case("toc") || tok.eq_ignore_ascii_case("doc-toc") {
                    return true;
                }
            }
        }
    }
    false
}

fn parse_nav_toc_html(nav_bytes: &[u8], nav_dir: &str) -> Vec<RawTocNode> {
    if nav_bytes.is_empty() {
        return Vec::new();
    }
    let markup = decode_html_bytes(nav_bytes);

    // First check how many `<nav>` blocks exist and whether an explicit `toc`/`doc-toc` nav exists.
    let mut count_reader = Reader::from_str(&markup);
    count_reader.config_mut().check_end_names = false;
    let mut total_navs = 0usize;
    let mut has_explicit_toc_nav = false;
    loop {
        match count_reader.read_event() {
            Ok(Event::Start(e)) if local_xml_name(e.name().as_ref()) == "nav" => {
                total_navs += 1;
                if nav_has_toc_token(&attr_map(&e)) {
                    has_explicit_toc_nav = true;
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    if total_navs == 0 || (total_navs > 1 && !has_explicit_toc_nav) {
        return Vec::new();
    }

    #[derive(Default)]
    struct LiFrame {
        anchor_href: Option<String>,
        anchor_text: String,
        fallback_text: String,
        children: Vec<RawTocNode>,
    }

    let mut reader = Reader::from_str(&markup);
    reader.config_mut().check_end_names = false;

    let mut inside_target_nav = false;
    let mut nav_depth = 0usize;
    let mut list_stack: Vec<Vec<RawTocNode>> = Vec::new();
    let mut li_stack: Vec<LiFrame> = Vec::new();
    let mut anchor_depth = 0usize;
    let mut result = Vec::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if VOID_HTML_TAGS.contains(&name.as_str()) {
                    continue;
                }
                if !inside_target_nav {
                    if name == "nav" {
                        let attrs = attr_map(&e);
                        if !has_explicit_toc_nav || nav_has_toc_token(&attrs) {
                            inside_target_nav = true;
                            nav_depth = 1;
                        }
                    }
                    continue;
                }

                if name == "nav" {
                    nav_depth += 1;
                    continue;
                }

                match name.as_str() {
                    "ol" | "ul" => {
                        list_stack.push(Vec::new());
                    }
                    "li" if !list_stack.is_empty() => {
                        li_stack.push(LiFrame::default());
                    }
                    "a" if !li_stack.is_empty() => {
                        let attrs = attr_map(&e);
                        if let Some(li) = li_stack.last_mut()
                            && li.anchor_href.is_none()
                        {
                            li.anchor_href =
                                Some(get_attr(&attrs, "href").unwrap_or("").trim().to_string());
                            anchor_depth = 1;
                        } else if anchor_depth > 0 {
                            anchor_depth += 1;
                        }
                    }
                    _ if anchor_depth > 0 => {
                        anchor_depth += 1;
                    }
                    _ => {}
                }
            }
            Ok(Event::Text(t)) if inside_target_nav => {
                let decoded = unescape_html_entities(&String::from_utf8_lossy(t.as_ref()));
                if let Some(li) = li_stack.last_mut() {
                    if anchor_depth > 0 {
                        li.anchor_text.push_str(&decoded);
                    } else {
                        li.fallback_text.push_str(&decoded);
                    }
                }
            }
            Ok(Event::CData(t)) if inside_target_nav => {
                let decoded = String::from_utf8_lossy(t.as_ref());
                if let Some(li) = li_stack.last_mut() {
                    if anchor_depth > 0 {
                        li.anchor_text.push_str(&decoded);
                    } else {
                        li.fallback_text.push_str(&decoded);
                    }
                }
            }
            Ok(Event::End(e)) if inside_target_nav => {
                let name = local_xml_name(e.name().as_ref());
                if VOID_HTML_TAGS.contains(&name.as_str()) {
                    continue;
                }
                if anchor_depth > 0 {
                    anchor_depth -= 1;
                }
                match name.as_str() {
                    "nav" => {
                        nav_depth = nav_depth.saturating_sub(1);
                        if nav_depth == 0 {
                            if let Some(top_list) = list_stack.into_iter().next()
                                && result.is_empty()
                            {
                                result = top_list;
                            }
                            break;
                        }
                    }
                    "ol" | "ul" => {
                        if let Some(completed_list) = list_stack.pop() {
                            if let Some(parent_li) = li_stack.last_mut() {
                                if parent_li.children.is_empty() {
                                    parent_li.children = completed_list;
                                }
                            } else if list_stack.is_empty() && result.is_empty() {
                                result = completed_list;
                            }
                        }
                    }
                    "li" => {
                        if let Some(li) = li_stack.pop() {
                            let raw_title = if !li.anchor_text.trim().is_empty() {
                                &li.anchor_text
                            } else {
                                &li.fallback_text
                            };
                            let title = raw_title.split_whitespace().collect::<Vec<_>>().join(" ");
                            let href = li.anchor_href.unwrap_or_default();
                            if (!title.is_empty() || !href.is_empty() || !li.children.is_empty())
                                && let Some(cur_list) = list_stack.last_mut()
                            {
                                cur_list.push(RawTocNode {
                                    title: if title.is_empty() {
                                        "Section".to_string()
                                    } else {
                                        title
                                    },
                                    href,
                                    base_dir: nav_dir.to_string(),
                                    children: li.children,
                                });
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    result
}

fn parse_ncx_toc_xml(ncx_bytes: &[u8], ncx_dir: &str) -> Vec<RawTocNode> {
    if ncx_bytes.is_empty() {
        return Vec::new();
    }
    let markup = decode_html_bytes(ncx_bytes);
    let mut reader = Reader::from_str(&markup);
    reader.config_mut().check_end_names = false;

    #[derive(Default)]
    struct NavPointFrame {
        label: String,
        src: String,
        in_nav_label: bool,
        in_text: bool,
        text_buf: String,
        children: Vec<RawTocNode>,
    }

    let mut in_nav_map = false;
    let mut stack: Vec<NavPointFrame> = Vec::new();
    let mut root_nodes = Vec::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = local_xml_name(e.name().as_ref());
                match name.as_str() {
                    "navmap" => in_nav_map = true,
                    "navpoint" if in_nav_map => {
                        stack.push(NavPointFrame::default());
                    }
                    "navlabel" if !stack.is_empty() => {
                        if let Some(top) = stack.last_mut() {
                            top.in_nav_label = true;
                        }
                    }
                    "text" if !stack.is_empty() => {
                        if let Some(top) = stack.last_mut()
                            && top.in_nav_label
                        {
                            top.in_text = true;
                            top.text_buf.clear();
                        }
                    }
                    "content" if !stack.is_empty() => {
                        let attrs = attr_map(&e);
                        if let Some(top) = stack.last_mut()
                            && top.src.is_empty()
                            && let Some(src) = get_attr(&attrs, "src")
                        {
                            top.src = src.trim().to_string();
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Empty(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if name == "content"
                    && let Some(top) = stack.last_mut()
                    && top.src.is_empty()
                {
                    let attrs = attr_map(&e);
                    if let Some(src) = get_attr(&attrs, "src") {
                        top.src = src.trim().to_string();
                    }
                }
            }
            Ok(Event::Text(t)) => {
                if let Some(top) = stack.last_mut()
                    && top.in_text
                {
                    let s = String::from_utf8_lossy(t.as_ref());
                    top.text_buf.push_str(&unescape_html_entities(&s));
                }
            }
            Ok(Event::CData(t)) => {
                if let Some(top) = stack.last_mut()
                    && top.in_text
                {
                    top.text_buf.push_str(&String::from_utf8_lossy(t.as_ref()));
                }
            }
            Ok(Event::End(e)) => {
                let name = local_xml_name(e.name().as_ref());
                match name.as_str() {
                    "navmap" => break,
                    "text" => {
                        if let Some(top) = stack.last_mut()
                            && top.in_text
                        {
                            top.in_text = false;
                            let cleaned = top
                                .text_buf
                                .split_whitespace()
                                .collect::<Vec<_>>()
                                .join(" ");
                            if !cleaned.is_empty() && top.label.is_empty() {
                                top.label = cleaned;
                            }
                        }
                    }
                    "navlabel" => {
                        if let Some(top) = stack.last_mut() {
                            top.in_nav_label = false;
                            top.in_text = false;
                        }
                    }
                    "navpoint" if in_nav_map => {
                        if let Some(frame) = stack.pop()
                            && (!frame.label.is_empty()
                                || !frame.src.is_empty()
                                || !frame.children.is_empty())
                        {
                            let node = RawTocNode {
                                title: if frame.label.is_empty() {
                                    "Section".to_string()
                                } else {
                                    frame.label
                                },
                                href: frame.src,
                                base_dir: ncx_dir.to_string(),
                                children: frame.children,
                            };
                            if let Some(parent) = stack.last_mut() {
                                parent.children.push(node);
                            } else {
                                root_nodes.push(node);
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    root_nodes
}

fn is_hidden_attrs(attrs: &[(String, String)]) -> bool {
    for (k, v) in attrs {
        if k == "hidden" {
            return true;
        }
        if k == "aria-hidden" && v.trim().eq_ignore_ascii_case("true") {
            return true;
        }
        if k == "style" && !v.is_empty() && hidden_style_re().is_match(v) {
            return true;
        }
    }
    false
}

fn has_pruned_epub_type(attrs: &[(String, String)]) -> bool {
    for (k, v) in attrs {
        if k.ends_with("type") || k == "role" {
            for tok in v.split_whitespace() {
                let lower = tok.to_ascii_lowercase();
                if PRUNED_EPUB_TYPES.contains(&lower.as_str()) {
                    return true;
                }
            }
        }
    }
    false
}

fn is_generic_chapter_title(candidate: &str, file_hint: &str) -> bool {
    let cleaned = candidate.split_whitespace().collect::<Vec<_>>().join(" ");
    if cleaned.is_empty() {
        return true;
    }
    let lower = cleaned.to_ascii_lowercase();
    if GENERIC_CHAPTER_TITLES.contains(&lower.as_str()) {
        return true;
    }
    if !file_hint.is_empty() {
        let base = posix_basename(file_hint).to_ascii_lowercase();
        let stem = base
            .rsplit_once('.')
            .map(|(s, _)| s)
            .unwrap_or(&base);
        if lower == base || (lower == stem && generic_stem_re().is_match(stem)) {
            return true;
        }
    }
    false
}

fn build_embedded_image<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    index: usize,
    raw_src: &str,
    alt: &str,
    chapter_dir: &str,
    pkg: &EpubPackage,
) -> Option<EmbeddedImage> {
    let src = raw_src.trim();
    if src.is_empty() {
        return None;
    }

    // Handle `data:image/...;base64,...` inline data URIs.
    if let Some(rest) = src.strip_prefix("data:").or_else(|| src.strip_prefix("DATA:"))
        && let Some((header, payload)) = rest.split_once(',')
    {
        let is_b64 = header.to_ascii_lowercase().contains(";base64");
        let mime_part = header
            .split(';')
            .next()
            .unwrap_or("")
            .trim()
            .to_ascii_lowercase();
        let declared_mime = if mime_part.starts_with("image/") {
            mime_part
        } else {
            "image/png".to_string()
        };

        let img_bytes = if is_b64 {
            let compact: String = payload.chars().filter(|c| !c.is_whitespace()).collect();
            base64::engine::general_purpose::STANDARD
                .decode(compact)
                .ok()
                .filter(|b| !b.is_empty())
        } else {
            let decoded = percent_decode(payload).into_bytes();
            (!decoded.is_empty()).then_some(decoded)
        };

        let media_type = sniff_image_media_type(img_bytes.as_deref(), "", &declared_mime);
        let ext = match media_type.as_str() {
            "image/jpeg" => ".jpg",
            "image/webp" => ".webp",
            "image/gif" => ".gif",
            "image/svg+xml" => ".svg",
            _ => ".png",
        };
        return Some(EmbeddedImage {
            index,
            name: format!("inline_image_{index}{ext}"),
            alt: alt.to_string(),
            media_type,
            data: img_bytes,
            ocr_text: None,
        });
    }

    let lower_src = src.to_ascii_lowercase();
    if lower_src.starts_with("http://") || lower_src.starts_with("https://") {
        return Some(EmbeddedImage {
            index,
            name: src.to_string(),
            alt: alt.to_string(),
            media_type: sniff_image_media_type(None, src, ""),
            data: None,
            ocr_text: None,
        });
    }

    if let Some(item_idx) = resolve_item_index(
        src,
        chapter_dir,
        &pkg.opf_dir,
        &pkg.exact_lookup,
        &pkg.lower_lookup,
        &pkg.basename_lookup,
    ) {
        let item = &pkg.items[item_idx];
        let data = item
            .exact_zip_entry
            .as_deref()
            .and_then(|entry| read_zip_entry_safe(archive, entry));
        let name = if !item.opf_href.is_empty() {
            item.opf_href.clone()
        } else {
            item.zip_path.clone()
        };
        let media_type = sniff_image_media_type(data.as_deref(), &name, &item.media_type);
        return Some(EmbeddedImage {
            index,
            name,
            alt: alt.to_string(),
            media_type,
            data,
            ocr_text: None,
        });
    }

    let fallback_name = {
        let norm = normalize_internal_path(src, chapter_dir);
        if norm.is_empty() {
            clean_href_path(src)
        } else {
            norm
        }
    };
    Some(EmbeddedImage {
        index,
        name: fallback_name.clone(),
        alt: alt.to_string(),
        media_type: sniff_image_media_type(None, &fallback_name, ""),
        data: None,
        ocr_text: None,
    })
}

fn heading_level_for_tag(tag: &str) -> Option<u8> {
    match tag {
        "h1" => Some(1),
        "h2" => Some(2),
        "h3" => Some(3),
        "h4" => Some(4),
        "h5" => Some(5),
        "h6" => Some(6),
        _ => None,
    }
}

/// Parse one spine XHTML document in a single streaming `quick-xml` pass.
fn extract_chapter_content<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    item_idx: usize,
    pkg: &EpubPackage,
    max_chars: usize,
    include_image_alts: bool,
) -> ChapterCandidate {
    let item = &pkg.items[item_idx];
    let raw_bytes = item
        .exact_zip_entry
        .as_deref()
        .and_then(|entry| read_zip_entry_safe(archive, entry))
        .unwrap_or_default();
    let html_text = decode_html_bytes(&raw_bytes);
    let chapter_dir = posix_dirname(&item.zip_path);

    #[derive(Clone)]
    struct ElementFrame {
        tag: String,
        kind: BlockKind,
        heading_level: u8,
        is_block: bool,
        is_cell: bool,
        skip_text: bool,
        in_svg: bool,
        in_head_title: bool,
        svg_aria_label: String,
    }

    let mut reader = Reader::from_str(&html_text);
    reader.config_mut().check_end_names = false;

    let mut stack: Vec<ElementFrame> = Vec::new();
    let mut inline_buf = String::new();
    let mut head_title_buf = String::new();
    let mut html_title = String::new();
    let mut first_heading = String::new();
    let mut raw_blocks: Vec<(BlockKind, u8, String)> = Vec::new();
    let mut images: Vec<EmbeddedImage> = Vec::new();

    let flush_inline = |inline_buf: &mut String,
                        kind: BlockKind,
                        level: u8,
                        raw_blocks: &mut Vec<(BlockKind, u8, String)>,
                        first_heading: &mut String| {
        if inline_buf.is_empty() {
            return;
        }
        let normalized = inline_buf
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        inline_buf.clear();
        if normalized.is_empty() {
            return;
        }
        let final_text = if kind == BlockKind::ListItem && !normalized.starts_with('•') {
            format!("• {normalized}")
        } else {
            normalized.clone()
        };
        if first_heading.is_empty()
            && kind == BlockKind::Heading
            && (1..=3).contains(&level)
            && !is_generic_chapter_title(&normalized, &item.opf_href)
        {
            *first_heading = normalized;
        }
        raw_blocks.push((kind, level, final_text));
    };

    let active_context = |stack: &[ElementFrame]| -> (BlockKind, u8, bool, bool, bool, String) {
        if let Some(top) = stack.last() {
            (
                top.kind,
                top.heading_level,
                top.skip_text,
                top.in_svg,
                top.in_head_title,
                top.svg_aria_label.clone(),
            )
        } else {
            (
                BlockKind::Paragraph,
                0,
                false,
                false,
                false,
                String::new(),
            )
        }
    };

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if name.is_empty() {
                    continue;
                }
                let attrs = attr_map(&e);
                let is_void = VOID_HTML_TAGS.contains(&name.as_str());
                let (cur_kind, cur_level, parent_skip, parent_svg, parent_head_title, parent_svg_aria) =
                    active_context(&stack);

                let in_head = stack.iter().any(|f| f.tag == "head");
                let is_head_title = in_head && name == "title" && !is_hidden_attrs(&attrs);

                let this_hidden_or_pruned = is_hidden_attrs(&attrs)
                    || has_pruned_epub_type(&attrs)
                    || name == "nav"
                    || SKIP_TAG_NAMES.contains(&name.as_str());

                // Handle void tags & self-contained media elements without pushing unclosed void tags.
                if is_void {
                    if !parent_skip && !parent_svg && !this_hidden_or_pruned {
                        if matches!(name.as_str(), "br" | "hr") {
                            inline_buf.push(' ');
                        } else if name == "img" {
                            flush_inline(
                                &mut inline_buf,
                                cur_kind,
                                cur_level,
                                &mut raw_blocks,
                                &mut first_heading,
                            );
                            let src = get_attr(&attrs, "src")
                                .or_else(|| get_attr(&attrs, "data-src"))
                                .unwrap_or("")
                                .trim();
                            let alt = get_attr(&attrs, "alt")
                                .or_else(|| get_attr(&attrs, "aria-label"))
                                .unwrap_or("")
                                .split_whitespace()
                                .collect::<Vec<_>>()
                                .join(" ");
                            if let Some(emb) = build_embedded_image(
                                archive,
                                images.len(),
                                src,
                                &alt,
                                &chapter_dir,
                                pkg,
                            ) {
                                images.push(emb);
                                if include_image_alts && !alt.is_empty() && !is_generic_alt(&alt) {
                                    raw_blocks.push((
                                        BlockKind::Caption,
                                        0,
                                        format!("Figure: {alt}"),
                                    ));
                                }
                            }
                        }
                    }
                    continue;
                }

                // SVG `<image>` (inside `<svg>` or standalone) when not inside a hidden ancestor.
                if name == "image" && !is_hidden_attrs(&attrs) && !parent_skip {
                    flush_inline(
                        &mut inline_buf,
                        cur_kind,
                        cur_level,
                        &mut raw_blocks,
                        &mut first_heading,
                    );
                    let href = get_attr(&attrs, "href").unwrap_or("").trim();
                    let raw_alt = get_attr(&attrs, "alt")
                        .or_else(|| get_attr(&attrs, "aria-label"))
                        .filter(|s| !s.trim().is_empty())
                        .unwrap_or(&parent_svg_aria);
                    let alt = raw_alt.split_whitespace().collect::<Vec<_>>().join(" ");
                    if let Some(emb) = build_embedded_image(
                        archive,
                        images.len(),
                        href,
                        &alt,
                        &chapter_dir,
                        pkg,
                    ) {
                        images.push(emb);
                        if include_image_alts && !alt.is_empty() && !is_generic_alt(&alt) {
                            raw_blocks.push((BlockKind::Caption, 0, format!("Figure: {alt}")));
                        }
                    }
                }

                let is_svg = parent_svg || name == "svg";
                if name == "svg" && !parent_skip && !this_hidden_or_pruned {
                    flush_inline(
                        &mut inline_buf,
                        cur_kind,
                        cur_level,
                        &mut raw_blocks,
                        &mut first_heading,
                    );
                }

                let svg_aria = if name == "svg" {
                    get_attr(&attrs, "aria-label")
                        .unwrap_or("")
                        .trim()
                        .to_string()
                } else {
                    parent_svg_aria
                };

                let skip_text = parent_skip || this_hidden_or_pruned;
                let is_cell = matches!(name.as_str(), "td" | "th");
                let is_block = !skip_text && !is_svg && BLOCK_TAG_NAMES.contains(&name.as_str());

                if is_cell && !skip_text && !is_svg {
                    inline_buf.push(' ');
                }

                let (child_kind, child_level) = if is_block {
                    flush_inline(
                        &mut inline_buf,
                        cur_kind,
                        cur_level,
                        &mut raw_blocks,
                        &mut first_heading,
                    );
                    if let Some(h_lvl) = heading_level_for_tag(&name) {
                        (BlockKind::Heading, h_lvl)
                    } else if name == "blockquote" {
                        (BlockKind::Quote, 0)
                    } else if name == "li" {
                        (BlockKind::ListItem, 0)
                    } else if matches!(name.as_str(), "figcaption" | "caption") {
                        (BlockKind::Caption, 0)
                    } else if cur_kind == BlockKind::Heading {
                        (BlockKind::Paragraph, 0)
                    } else {
                        (cur_kind, 0)
                    }
                } else {
                    (cur_kind, cur_level)
                };

                stack.push(ElementFrame {
                    tag: name,
                    kind: child_kind,
                    heading_level: child_level,
                    is_block,
                    is_cell,
                    skip_text,
                    in_svg: is_svg,
                    in_head_title: parent_head_title || is_head_title,
                    svg_aria_label: svg_aria,
                });
            }
            Ok(Event::Empty(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if name.is_empty() {
                    continue;
                }
                let attrs = attr_map(&e);
                let (cur_kind, cur_level, parent_skip, parent_svg, _, parent_svg_aria) =
                    active_context(&stack);

                if is_hidden_attrs(&attrs) || has_pruned_epub_type(&attrs) || parent_skip {
                    continue;
                }

                if !parent_svg && matches!(name.as_str(), "br" | "hr") {
                    inline_buf.push(' ');
                } else if !parent_svg && name == "img" {
                    flush_inline(
                        &mut inline_buf,
                        cur_kind,
                        cur_level,
                        &mut raw_blocks,
                        &mut first_heading,
                    );
                    let src = get_attr(&attrs, "src")
                        .or_else(|| get_attr(&attrs, "data-src"))
                        .unwrap_or("")
                        .trim();
                    let alt = get_attr(&attrs, "alt")
                        .or_else(|| get_attr(&attrs, "aria-label"))
                        .unwrap_or("")
                        .split_whitespace()
                        .collect::<Vec<_>>()
                        .join(" ");
                    if let Some(emb) = build_embedded_image(
                        archive,
                        images.len(),
                        src,
                        &alt,
                        &chapter_dir,
                        pkg,
                    ) {
                        images.push(emb);
                        if include_image_alts && !alt.is_empty() && !is_generic_alt(&alt) {
                            raw_blocks.push((BlockKind::Caption, 0, format!("Figure: {alt}")));
                        }
                    }
                } else if name == "image" {
                    flush_inline(
                        &mut inline_buf,
                        cur_kind,
                        cur_level,
                        &mut raw_blocks,
                        &mut first_heading,
                    );
                    let href = get_attr(&attrs, "href").unwrap_or("").trim();
                    let raw_alt = get_attr(&attrs, "alt")
                        .or_else(|| get_attr(&attrs, "aria-label"))
                        .filter(|s| !s.trim().is_empty())
                        .unwrap_or(&parent_svg_aria);
                    let alt = raw_alt.split_whitespace().collect::<Vec<_>>().join(" ");
                    if let Some(emb) = build_embedded_image(
                        archive,
                        images.len(),
                        href,
                        &alt,
                        &chapter_dir,
                        pkg,
                    ) {
                        images.push(emb);
                        if include_image_alts && !alt.is_empty() && !is_generic_alt(&alt) {
                            raw_blocks.push((BlockKind::Caption, 0, format!("Figure: {alt}")));
                        }
                    }
                }
            }
            Ok(Event::Text(t)) => {
                let (_, _, skip_text, in_svg, in_head_title, _) = active_context(&stack);
                if in_head_title {
                    let s = String::from_utf8_lossy(t.as_ref());
                    head_title_buf.push_str(&unescape_html_entities(&s));
                } else if !skip_text && !in_svg {
                    let s = String::from_utf8_lossy(t.as_ref());
                    inline_buf.push_str(&unescape_html_entities(&s));
                }
            }
            Ok(Event::CData(t)) => {
                let (_, _, skip_text, in_svg, in_head_title, _) = active_context(&stack);
                if in_head_title {
                    head_title_buf.push_str(&String::from_utf8_lossy(t.as_ref()));
                } else if !skip_text && !in_svg {
                    inline_buf.push_str(&String::from_utf8_lossy(t.as_ref()));
                }
            }
            Ok(Event::End(e)) => {
                let name = local_xml_name(e.name().as_ref());
                if name.is_empty() || VOID_HTML_TAGS.contains(&name.as_str()) {
                    continue;
                }
                if let Some(pos) = stack.iter().rposition(|f| f.tag == name) {
                    while stack.len() > pos {
                        if let Some(popped) = stack.pop() {
                            if popped.in_head_title && popped.tag == "title" && html_title.is_empty()
                            {
                                let candidate = head_title_buf
                                    .split_whitespace()
                                    .collect::<Vec<_>>()
                                    .join(" ");
                                if !is_generic_chapter_title(&candidate, &item.opf_href) {
                                    html_title = candidate;
                                }
                            }
                            if popped.is_cell && !popped.skip_text && !popped.in_svg {
                                inline_buf.push(' ');
                            }
                            if popped.is_block {
                                flush_inline(
                                    &mut inline_buf,
                                    popped.kind,
                                    popped.heading_level,
                                    &mut raw_blocks,
                                    &mut first_heading,
                                );
                            }
                        }
                    }
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    flush_inline(
        &mut inline_buf,
        BlockKind::Paragraph,
        0,
        &mut raw_blocks,
        &mut first_heading,
    );

    let (paragraphs, chunks) = build_paragraphs_and_chunks(&raw_blocks, max_chars, false);
    ChapterCandidate {
        item_idx,
        html_heading: first_heading,
        html_title,
        paragraphs,
        chunks,
        images,
    }
}

fn build_toc_and_section_titles(
    raw_toc: &[RawTocNode],
    kept_indices: &[usize],
    all_candidates: &[ChapterCandidate],
    items: &[ManifestItem],
    opf_dir: &str,
) -> (Vec<TocEntry>, HashMap<usize, String>) {
    let mut path_to_sec_idx: HashMap<String, usize> = HashMap::new();
    let mut lower_to_sec_idx: HashMap<String, usize> = HashMap::new();
    let mut basename_to_sec_idx: HashMap<String, Option<usize>> = HashMap::new();

    let mut register_candidate = |item: &ManifestItem, sec_idx: usize, overwrite: bool| {
        for raw_p in [&item.zip_path, &item.opf_href] {
            let norm = normalize_internal_path(raw_p, "");
            let stripped = strip_leading_parent_segments(&norm);
            let mut aliases = vec![norm, stripped.clone()];
            if !opf_dir.is_empty() && !stripped.is_empty() {
                let prefix = format!("{opf_dir}/");
                if !stripped.starts_with(&prefix) {
                    aliases.push(normalize_internal_path(&stripped, opf_dir));
                } else if let Some(rel) = stripped.strip_prefix(&prefix) {
                    aliases.push(rel.to_string());
                }
            }
            for alias in aliases {
                if alias.is_empty() {
                    continue;
                }
                if overwrite || !path_to_sec_idx.contains_key(&alias) {
                    path_to_sec_idx.insert(alias.clone(), sec_idx);
                }
                let lower = alias.to_ascii_lowercase();
                if overwrite || !lower_to_sec_idx.contains_key(&lower) {
                    lower_to_sec_idx.insert(lower, sec_idx);
                }
            }
        }

        let bname_src = if !item.zip_path.is_empty() {
            &item.zip_path
        } else {
            &item.opf_href
        };
        let bname = posix_basename(bname_src).to_ascii_lowercase();
        if !bname.is_empty() {
            match basename_to_sec_idx.get(&bname) {
                None => {
                    basename_to_sec_idx.insert(bname, Some(sec_idx));
                }
                Some(Some(existing)) if *existing != sec_idx => {
                    basename_to_sec_idx.insert(bname, None);
                }
                _ => {}
            }
        }
    };

    let mut cand_to_sec: HashMap<usize, usize> = HashMap::new();
    for (sec_idx, &cand_idx) in kept_indices.iter().enumerate() {
        cand_to_sec.insert(cand_idx, sec_idx);
        register_candidate(&items[all_candidates[cand_idx].item_idx], sec_idx, true);
    }

    // Map skipped wrapper spine items to the nearest following kept chapter index.
    let mut next_kept_sec = kept_indices.len().saturating_sub(1);
    for (cand_idx, cand) in all_candidates.iter().enumerate().rev() {
        if let Some(&sec_idx) = cand_to_sec.get(&cand_idx) {
            next_kept_sec = sec_idx;
        } else {
            register_candidate(&items[cand.item_idx], next_kept_sec, false);
        }
    }

    let resolve_href = |href: &str, base_dir: &str| -> Option<usize> {
        if href.is_empty() {
            return None;
        }
        let keys = candidate_lookup_keys(href, base_dir, opf_dir);
        for k in &keys {
            if let Some(&idx) = path_to_sec_idx.get(k) {
                return Some(idx);
            }
        }
        for k in &keys {
            if let Some(&idx) = lower_to_sec_idx.get(&k.to_ascii_lowercase()) {
                return Some(idx);
            }
        }
        let cleaned = clean_href_path(href);
        if !cleaned.is_empty() {
            let bname = posix_basename(&cleaned).to_ascii_lowercase();
            if let Some(Some(idx)) = basename_to_sec_idx.get(&bname) {
                return Some(*idx);
            }
        }
        None
    };

    let mut toc_title_unfragmented: HashMap<usize, String> = HashMap::new();
    let mut toc_title_any: HashMap<usize, String> = HashMap::new();

    #[allow(clippy::too_many_arguments)]
    fn convert_node(
        node: &RawTocNode,
        level: usize,
        resolve_href: &dyn Fn(&str, &str) -> Option<usize>,
        toc_title_unfragmented: &mut HashMap<usize, String>,
        toc_title_any: &mut HashMap<usize, String>,
    ) -> Option<TocEntry> {
        let direct_idx = resolve_href(&node.href, &node.base_dir);
        let mut child_entries = Vec::new();
        for child in &node.children {
            if let Some(converted) = convert_node(
                child,
                level + 1,
                resolve_href,
                toc_title_unfragmented,
                toc_title_any,
            ) {
                child_entries.push(converted);
            }
        }

        let sec_idx = direct_idx.or_else(|| child_entries.first().map(|c| c.section_index))?;
        let cleaned = node.title.split_whitespace().collect::<Vec<_>>().join(" ");
        let clean_title = if cleaned.is_empty() {
            format!("Chapter {}", sec_idx + 1)
        } else {
            cleaned
        };

        let is_synthesized_group = !node.children.is_empty()
            && !node.href.is_empty()
            && !node.children[0].href.is_empty()
            && node.href.trim() == node.children[0].href.trim()
            && node.href.contains('#');

        if let Some(d_idx) = direct_idx
            && !is_synthesized_group
            && !is_generic_chapter_title(&clean_title, "")
        {
            let has_fragment = node.href.contains('#');
            if !has_fragment {
                toc_title_unfragmented
                    .entry(d_idx)
                    .or_insert_with(|| clean_title.clone());
            }
            toc_title_any
                .entry(d_idx)
                .or_insert_with(|| clean_title.clone());
        }

        Some(TocEntry {
            title: clean_title,
            section_index: sec_idx,
            level,
            children: child_entries,
        })
    }

    let mut toc_entries = Vec::new();
    for root in raw_toc {
        if let Some(entry) = convert_node(
            root,
            0,
            &resolve_href,
            &mut toc_title_unfragmented,
            &mut toc_title_any,
        ) {
            toc_entries.push(entry);
        }
    }

    let mut section_titles = HashMap::new();
    for sec_idx in 0..kept_indices.len() {
        if let Some(t) = toc_title_unfragmented.get(&sec_idx) {
            section_titles.insert(sec_idx, t.clone());
        } else if let Some(t) = toc_title_any.get(&sec_idx) {
            section_titles.insert(sec_idx, t.clone());
        }
    }

    (toc_entries, section_titles)
}

fn collect_covered_sections(entries: &[TocEntry], out: &mut HashSet<usize>) {
    for entry in entries {
        out.insert(entry.section_index);
        if !entry.children.is_empty() {
            collect_covered_sections(&entry.children, out);
        }
    }
}

fn ensure_complete_toc(toc: Vec<TocEntry>, sections: &[DocumentSection]) -> Vec<TocEntry> {
    if sections.is_empty() {
        return Vec::new();
    }
    if toc.is_empty() {
        return sections
            .iter()
            .map(|sec| TocEntry {
                title: sec.title.clone(),
                section_index: sec.index,
                level: 0,
                children: Vec::new(),
            })
            .collect();
    }

    let mut covered = HashSet::new();
    collect_covered_sections(&toc, &mut covered);
    let missing: Vec<&DocumentSection> = sections
        .iter()
        .filter(|sec| !covered.contains(&sec.index))
        .collect();
    if missing.is_empty() {
        return toc;
    }

    let mut augmented = toc;
    for sec in missing {
        let new_entry = TocEntry {
            title: sec.title.clone(),
            section_index: sec.index,
            level: 0,
            children: Vec::new(),
        };
        let insert_at = augmented
            .iter()
            .position(|existing| existing.section_index > sec.index)
            .unwrap_or(augmented.len());
        augmented.insert(insert_at, new_entry);
    }
    augmented
}
