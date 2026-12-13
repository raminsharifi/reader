use std::sync::OnceLock;

use regex::{Captures, Regex};

use crate::models::{BlockKind, ParagraphBlock, SpeechChunk};

/// Default maximum character count per sentence-bounded speech chunk.
pub const DEFAULT_MAX_CHARS: usize = 280;

const DOT_PLACEHOLDER: char = '\u{2024}';
const DOT_PLACEHOLDER_STR: &str = "\u{2024}";

const GENERIC_ALT_VALUES: &[&str] = &[
    "image",
    "img",
    "photo",
    "picture",
    "pic",
    "icon",
    "logo",
    "thumbnail",
    "avatar",
    "banner",
    "graphic",
    "screenshot",
    "placeholder",
    "untitled",
];

struct CleanerRegexes {
    prose_bail: Regex,
    code_fence: Regex,
    inline_code: Regex,
    md_image: Regex,
    md_link: Regex,
    raw_url: Regex,
    raw_url_full: Regex,
    html_tag: Regex,
    md_heading: Regex,
    md_blockquote: Regex,
    md_list_bullet: Regex,
    md_table_sep: Regex,
    md_hr: Regex,
    em_double_star: Regex,
    em_double_under: Regex,
    em_single_star: Regex,
    em_tilde: Regex,
    escaped_punct: Regex,
    space_before_punct: Regex,
    empty_brackets: Regex,
    multi_space: Regex,
    multi_newline: Regex,
    alt_non_alnum: Regex,
    generic_alt_file: Regex,
    abbrev: Regex,
}

fn compile_regex(pattern: &str) -> Regex {
    match Regex::new(pattern) {
        Ok(re) => re,
        Err(_) => {
            // Unreachable for our compile-time constant patterns, without using `.unwrap()`.
            match Regex::new("$^") {
                Ok(fallback) => fallback,
                Err(_) => unreachable!(),
            }
        }
    }
}

fn regexes() -> &'static CleanerRegexes {
    static INSTANCE: OnceLock<CleanerRegexes> = OnceLock::new();
    INSTANCE.get_or_init(|| CleanerRegexes {
        prose_bail: compile_regex(
            r"(?i)[&`\[\]<>#|*_~\\]|https?://|www\.|\(\s*\)|\s+[,.;:!?]|(?:^|[\r\n])\s*[-+•\d]",
        ),
        code_fence: compile_regex(r"```[\s\S]*?```"),
        inline_code: compile_regex(r"`([^`]+)`"),
        md_image: compile_regex(r#"!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#),
        md_link: compile_regex(r"\[([^\]]+)\]\(([^)]+)\)"),
        raw_url: compile_regex(r"(?i)(?:https?://|www\.)\S+"),
        raw_url_full: compile_regex(r"(?i)^(?:https?://|www\.)\S+$"),
        html_tag: compile_regex(r"<[^>]+>"),
        md_heading: compile_regex(r"(?m)^\s*#{1,6}\s+"),
        md_blockquote: compile_regex(r"(?m)^\s*>\s?"),
        md_list_bullet: compile_regex(r"(?m)^\s*(?:[-*+•]|(?:\d+[.)]))\s+"),
        md_table_sep: compile_regex(r"(?m)^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*$"),
        md_hr: compile_regex(r"(?m)^\s*(?:[-*_]\s*){3,}$"),
        em_double_star: compile_regex(r"\*\*(.+?)\*\*"),
        em_double_under: compile_regex(r"__(.+?)__"),
        em_single_star: compile_regex(r"\*([^\n*]+?)\*"),
        em_tilde: compile_regex(r"~~(.+?)~~"),
        escaped_punct: compile_regex(r"\\([\\`*_{}\[\]()#+\-.!])"),
        space_before_punct: compile_regex(r"\s+([,.;:!?])"),
        empty_brackets: compile_regex(r"\(\s*\)|\[\s*\]"),
        multi_space: compile_regex(r"[ \t]+"),
        multi_newline: compile_regex(r"\n{3,}"),
        alt_non_alnum: compile_regex(r"[^a-z0-9]+"),
        generic_alt_file: compile_regex(r"^(?:img|dsc|pxl|screenshot|image)[ _-]?\d+$"),
        abbrev: compile_regex(
            r"(?i)\b(Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|e\.g|i\.e|Fig|No|Inc|Ltd|Corp|U\.S|U\.K)\.",
        ),
    })
}

/// Return `true` if an image `alt` string is empty or non-descriptive boilerplate.
pub fn is_generic_alt(alt: &str) -> bool {
    let re = regexes();
    let lower = alt.to_lowercase();
    let normalized = re.alt_non_alnum.replace_all(&lower, " ");
    let normalized = normalized.trim();
    if normalized.is_empty() || normalized.chars().count() < 3 {
        return true;
    }
    if GENERIC_ALT_VALUES.contains(&normalized) {
        return true;
    }
    re.generic_alt_file.is_match(normalized)
}

/// Unescape standard HTML/XML named and numeric character entities.
pub fn unescape_html_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }

    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0usize;

    while i < bytes.len() {
        if bytes[i] == b'&' {
            let max_scan = (i + 32).min(bytes.len());
            if let Some(rel_semi) = bytes[i + 1..max_scan].iter().position(|&b| b == b';') {
                let entity = &input[i + 1..i + 1 + rel_semi];
                if let Some(decoded) = decode_html_entity(entity) {
                    out.push_str(&decoded);
                    i += rel_semi + 2;
                    continue;
                }
            }
        }
        // Append next UTF-8 scalar safely.
        if let Some(ch) = input[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }

    out
}

fn decode_html_entity(entity: &str) -> Option<String> {
    if let Some(num_part) = entity.strip_prefix('#') {
        let code = if let Some(hex) = num_part
            .strip_prefix('x')
            .or_else(|| num_part.strip_prefix('X'))
        {
            u32::from_str_radix(hex, 16).ok()?
        } else {
            num_part.parse::<u32>().ok()?
        };
        if code == 0 {
            return Some(String::new());
        }
        if code == 0xAD {
            // Soft hyphen
            return Some(String::new());
        }
        if code == 0xA0 {
            return Some(" ".to_string());
        }
        let mapped = match code {
            0x80 => '€',
            0x85 => '…',
            0x91 => '‘',
            0x92 => '’',
            0x93 => '“',
            0x94 => '”',
            0x95 => '•',
            0x96 => '–',
            0x97 => '—',
            0x99 => '™',
            c => char::from_u32(c)?,
        };
        return Some(mapped.to_string());
    }

    let replacement = match entity {
        "amp" | "AMP" => "&",
        "lt" | "LT" => "<",
        "gt" | "GT" => ">",
        "quot" | "QUOT" => "\"",
        "apos" | "APOS" => "'",
        "nbsp" | "NBSP" => " ",
        "shy" => "",
        "mdash" => "—",
        "ndash" => "–",
        "hellip" => "…",
        "ldquo" => "“",
        "rdquo" => "”",
        "lsquo" => "‘",
        "rsquo" => "’",
        "bull" => "•",
        "middot" => "·",
        "copy" | "COPY" => "©",
        "reg" | "REG" => "®",
        "trade" => "™",
        "deg" => "°",
        "plusmn" => "±",
        "times" => "×",
        "divide" => "÷",
        "euro" => "€",
        "pound" => "£",
        "yen" => "¥",
        "cent" => "¢",
        "sect" => "§",
        "para" => "¶",
        "laquo" => "«",
        "raquo" => "»",
        "frac12" => "½",
        "frac14" => "¼",
        "frac34" => "¾",
        _ => return None,
    };
    Some(replacement.to_string())
}

fn unwrap_single_underscore_emphasis(input: &str) -> String {
    if !input.contains('_') {
        return input.to_string();
    }
    let chars: Vec<(usize, char)> = input.char_indices().collect();
    let mut out = String::with_capacity(input.len());
    let mut idx = 0usize;

    while idx < chars.len() {
        let (byte_pos, ch) = chars[idx];
        if ch == '_' {
            let prev_is_alnum = idx > 0 && chars[idx - 1].1.is_alphanumeric();
            if !prev_is_alnum {
                // Find closing '_' on the same line not immediately followed by alphanumeric.
                let mut close_idx = None;
                for (scan_idx, &(_, scan_ch)) in chars.iter().enumerate().skip(idx + 1) {
                    if scan_ch == '\n' {
                        break;
                    }
                    if scan_ch == '_' {
                        let next_is_alnum =
                            scan_idx + 1 < chars.len() && chars[scan_idx + 1].1.is_alphanumeric();
                        if !next_is_alnum && scan_idx > idx + 1 {
                            close_idx = Some(scan_idx);
                            break;
                        }
                    }
                }
                if let Some(end_i) = close_idx {
                    let inner_start = byte_pos + 1;
                    let inner_end = chars[end_i].0;
                    out.push_str(&input[inner_start..inner_end]);
                    idx = end_i + 1;
                    continue;
                }
            }
        }
        out.push(ch);
        idx += 1;
    }

    out
}

fn normalize_paragraphs(cleaned: &str) -> String {
    let re = regexes();
    let collapsed_nl = re.multi_newline.replace_all(cleaned, "\n\n");
    let mut paragraphs = Vec::new();

    for raw_para in collapsed_nl.split("\n\n") {
        let mut lines = Vec::new();
        for line in raw_para.split('\n') {
            let norm_line = re.multi_space.replace_all(line, " ");
            let trimmed = norm_line.trim();
            if !trimmed.is_empty() {
                lines.push(trimmed.to_string());
            }
        }
        if lines.is_empty() {
            continue;
        }
        let merged = lines.join(" ");
        let merged = re.space_before_punct.replace_all(&merged, "$1");
        let merged = re.empty_brackets.replace_all(&merged, "");
        let merged = re.multi_space.replace_all(&merged, " ");
        let trimmed = merged.trim();
        if !trimmed.is_empty() {
            paragraphs.push(trimmed.to_string());
        }
    }

    paragraphs.join("\n\n")
}

/// Strip markdown syntax, raw URLs, and HTML tags so Phonon TTS reads naturally.
pub fn clean_text_for_speech(text: &str, include_image_alts: bool) -> String {
    if text.is_empty() {
        return String::new();
    }
    let stripped = text.trim();
    if stripped.is_empty() {
        return String::new();
    }

    let re = regexes();

    // Fast path for plain prose (>95% of EPUB/PDF blocks).
    if !re.prose_bail.is_match(stripped) {
        if !stripped.contains('\n') && !stripped.contains('\r') {
            if stripped.contains("  ") || stripped.contains('\t') {
                return re.multi_space.replace_all(stripped, " ").trim().to_string();
            }
            return stripped.to_string();
        }
        let norm_newlines = stripped.replace("\r\n", "\n").replace('\r', "\n");
        return normalize_paragraphs(&norm_newlines);
    }

    let mut cleaned = if text.contains('&') {
        unescape_html_entities(text)
    } else {
        text.to_string()
    };
    cleaned = cleaned.replace("\r\n", "\n").replace('\r', "\n");

    if cleaned.contains("```") {
        cleaned = re.code_fence.replace_all(&cleaned, "\n").into_owned();
    }

    if cleaned.contains('[') {
        if cleaned.contains("![") {
            cleaned = re
                .md_image
                .replace_all(&cleaned, |caps: &Captures<'_>| {
                    let alt = caps.get(1).map(|m| m.as_str().trim()).unwrap_or("");
                    if include_image_alts && !alt.is_empty() && !is_generic_alt(alt) {
                        let mut spoken = alt.to_string();
                        if !spoken.ends_with(['.', '!', '?']) {
                            spoken.push('.');
                        }
                        format!(" Image: {spoken} ")
                    } else {
                        " ".to_string()
                    }
                })
                .into_owned();
        }

        cleaned = re
            .md_link
            .replace_all(&cleaned, |caps: &Captures<'_>| {
                let label = caps.get(1).map(|m| m.as_str().trim()).unwrap_or("");
                if re.raw_url_full.is_match(label) {
                    String::new()
                } else {
                    label.to_string()
                }
            })
            .into_owned();
    }

    if cleaned.contains('<') {
        cleaned = re.html_tag.replace_all(&cleaned, " ").into_owned();
    }
    cleaned = re.raw_url.replace_all(&cleaned, "").into_owned();

    if cleaned.contains('|') {
        cleaned = re.md_table_sep.replace_all(&cleaned, "").into_owned();
    }
    cleaned = re.md_hr.replace_all(&cleaned, "\n").into_owned();
    if cleaned.contains('#') {
        cleaned = re.md_heading.replace_all(&cleaned, "").into_owned();
    }
    if cleaned.contains('>') {
        cleaned = re.md_blockquote.replace_all(&cleaned, "").into_owned();
    }
    cleaned = re.md_list_bullet.replace_all(&cleaned, "").into_owned();
    if cleaned.contains('`') {
        cleaned = re.inline_code.replace_all(&cleaned, "$1").into_owned();
    }

    if cleaned.contains(['*', '_', '~']) {
        for _ in 0..3 {
            let prev = cleaned.clone();
            if cleaned.contains("**") {
                cleaned = re.em_double_star.replace_all(&cleaned, "$1").into_owned();
            }
            if cleaned.contains("__") {
                cleaned = re.em_double_under.replace_all(&cleaned, "$1").into_owned();
            }
            if cleaned.contains('*') {
                cleaned = re.em_single_star.replace_all(&cleaned, "$1").into_owned();
            }
            if cleaned.contains('_') {
                cleaned = unwrap_single_underscore_emphasis(&cleaned);
            }
            if cleaned.contains("~~") {
                cleaned = re.em_tilde.replace_all(&cleaned, "$1").into_owned();
            }
            if cleaned == prev {
                break;
            }
        }
    }

    if cleaned.contains('|') {
        cleaned = cleaned.replace('|', ", ");
    }
    if cleaned.contains('\\') {
        cleaned = re.escaped_punct.replace_all(&cleaned, "$1").into_owned();
    }

    normalize_paragraphs(&cleaned)
}

fn protect_decimals(input: &str) -> String {
    if !input.contains('.') {
        return input.to_string();
    }
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len() + 8);
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'.'
            && i > 0
            && i + 1 < bytes.len()
            && bytes[i - 1].is_ascii_digit()
            && bytes[i + 1].is_ascii_digit()
        {
            out.push(DOT_PLACEHOLDER);
            i += 1;
            continue;
        }
        if let Some(ch) = input[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out
}

/// Zero-lookbehind UTF-8 scanner matching `re.split(r"(?<=[DELIMS])\s+", input)`.
fn split_after_delimiters<F>(input: &str, is_delim: F) -> Vec<&str>
where
    F: Fn(char) -> bool,
{
    let mut segments = Vec::new();
    let mut seg_start = 0usize;
    let mut iter = input.char_indices().peekable();

    while let Some((byte_idx, ch)) = iter.next() {
        if is_delim(ch)
            && let Some(&(_, next_ch)) = iter.peek()
            && next_ch.is_whitespace()
        {
            let seg_end = byte_idx + ch.len_utf8();
            segments.push(&input[seg_start..seg_end]);

            // Consume contiguous whitespace run.
            let mut next_start = input.len();
            while let Some(&(_, ws_ch)) = iter.peek() {
                if ws_ch.is_whitespace() {
                    iter.next();
                } else {
                    if let Some(&(nb, _)) = iter.peek() {
                        next_start = nb;
                    }
                    break;
                }
            }
            seg_start = next_start;
        }
    }

    if seg_start <= input.len() {
        segments.push(&input[seg_start..]);
    }
    segments
}

fn char_len(s: &str) -> usize {
    if s.is_ascii() {
        s.len()
    } else {
        s.chars().count()
    }
}

fn split_sentences(paragraph: &str) -> Vec<String> {
    let has_dot = paragraph.contains('.');
    if !has_dot
        && !paragraph.contains('!')
        && !paragraph.contains('?')
        && !paragraph.contains('…')
    {
        let s = paragraph.trim();
        return if s.is_empty() {
            Vec::new()
        } else {
            vec![s.to_string()]
        };
    }

    let protected = if has_dot {
        let re = regexes();
        let after_abbrev =
            re.abbrev
                .replace_all(paragraph, |caps: &Captures<'_>| {
                    let prefix = caps.get(1).map(|m| m.as_str()).unwrap_or("");
                    format!("{prefix}{DOT_PLACEHOLDER}")
                });
        protect_decimals(&after_abbrev)
    } else {
        paragraph.to_string()
    };

    let has_placeholder = protected.contains(DOT_PLACEHOLDER);
    let raw_parts = split_after_delimiters(&protected, |ch| matches!(ch, '.' | '!' | '?' | '…'));

    let mut out = Vec::with_capacity(raw_parts.len());
    for part in raw_parts {
        let trimmed = part.trim();
        if trimmed.is_empty() {
            continue;
        }
        if has_placeholder && trimmed.contains(DOT_PLACEHOLDER) {
            out.push(trimmed.replace(DOT_PLACEHOLDER_STR, "."));
        } else {
            out.push(trimmed.to_string());
        }
    }
    out
}

fn split_by_words(text: &str, max_chars: usize) -> Vec<String> {
    let mut segments = Vec::new();
    let mut current = String::new();
    let mut current_chars = 0usize;

    for word in text.split_whitespace() {
        let word_chars = char_len(word);
        if word_chars > max_chars {
            if !current.is_empty() {
                segments.push(std::mem::take(&mut current));
                current_chars = 0;
            }
            // Slice oversized single token cleanly on UTF-8 char boundaries.
            let mut chunk = String::new();
            let mut count = 0usize;
            for ch in word.chars() {
                chunk.push(ch);
                count += 1;
                if count == max_chars {
                    segments.push(std::mem::take(&mut chunk));
                    count = 0;
                }
            }
            if !chunk.is_empty() {
                segments.push(chunk);
            }
            continue;
        }

        if current.is_empty() {
            current.push_str(word);
            current_chars = word_chars;
        } else if current_chars + 1 + word_chars <= max_chars {
            current.push(' ');
            current.push_str(word);
            current_chars += 1 + word_chars;
        } else {
            segments.push(std::mem::take(&mut current));
            current.push_str(word);
            current_chars = word_chars;
        }
    }

    if !current.is_empty() {
        segments.push(current);
    }
    segments
}

fn split_oversized_sentence(sentence: &str, max_chars: usize) -> Vec<String> {
    if char_len(sentence) <= max_chars {
        return vec![sentence.to_string()];
    }

    let clauses: Vec<&str> = split_after_delimiters(sentence, |ch| {
        matches!(ch, ',' | ';' | ':' | '—' | '–' | '-')
    })
    .into_iter()
    .map(str::trim)
    .filter(|c| !c.is_empty())
    .collect();

    if clauses.len() > 1 {
        let mut packed = Vec::new();
        let mut current = String::new();
        let mut current_chars = 0usize;

        for clause in clauses {
            let clause_chars = char_len(clause);
            if clause_chars > max_chars {
                if !current.is_empty() {
                    packed.push(std::mem::take(&mut current));
                    current_chars = 0;
                }
                packed.extend(split_by_words(clause, max_chars));
            } else if current.is_empty() {
                current.push_str(clause);
                current_chars = clause_chars;
            } else if current_chars + 1 + clause_chars <= max_chars {
                current.push(' ');
                current.push_str(clause);
                current_chars += 1 + clause_chars;
            } else {
                packed.push(std::mem::take(&mut current));
                current.push_str(clause);
                current_chars = clause_chars;
            }
        }

        if !current.is_empty() {
            packed.push(current);
        }
        return packed;
    }

    split_by_words(sentence, max_chars)
}

/// Clean and split text into sentence-bounded chunk strings.
pub fn chunk_text_strings(text: &str, max_chars: usize, pack_sentences: bool) -> Vec<String> {
    chunk_text_strings_with_options(text, max_chars, false, &[], pack_sentences)
}

/// Clean and split text into sentence-bounded chunk strings with optional alt/OCR descriptions.
pub fn chunk_text_strings_with_options(
    text: &str,
    max_chars: usize,
    include_image_alts: bool,
    extra_image_descriptions: &[String],
    pack_sentences: bool,
) -> Vec<String> {
    let effective_max = max_chars.max(40);
    let cleaned = clean_text_for_speech(text, include_image_alts);

    let mut paragraphs: Vec<String> = if cleaned.is_empty() {
        Vec::new()
    } else if !cleaned.contains("\n\n") {
        vec![cleaned]
    } else {
        cleaned
            .split("\n\n")
            .filter(|p| !p.trim().is_empty())
            .map(ToString::to_string)
            .collect()
    };

    for desc in extra_image_descriptions {
        let cleaned_desc = clean_text_for_speech(desc, false);
        if !cleaned_desc.is_empty() {
            paragraphs.push(cleaned_desc);
        }
    }

    let mut chunks_text = Vec::new();

    for paragraph in &paragraphs {
        let sentences = split_sentences(paragraph);
        if !pack_sentences {
            for sentence in sentences {
                if char_len(&sentence) <= effective_max {
                    chunks_text.push(sentence);
                } else {
                    chunks_text.extend(split_oversized_sentence(&sentence, effective_max));
                }
            }
            continue;
        }

        let mut current = String::new();
        let mut current_chars = 0usize;

        for sentence in sentences {
            let pieces = if char_len(&sentence) <= effective_max {
                vec![sentence]
            } else {
                split_oversized_sentence(&sentence, effective_max)
            };

            for piece in pieces {
                let piece_chars = char_len(&piece);
                if current.is_empty() {
                    current = piece;
                    current_chars = piece_chars;
                } else if current_chars + 1 + piece_chars <= effective_max {
                    current.push(' ');
                    current.push_str(&piece);
                    current_chars += 1 + piece_chars;
                } else {
                    chunks_text.push(std::mem::take(&mut current));
                    current = piece;
                    current_chars = piece_chars;
                }
            }
        }

        if !current.is_empty() {
            chunks_text.push(current);
        }
    }

    chunks_text
}

fn collapse_display_whitespace(raw_text: &str) -> String {
    if raw_text.is_ascii()
        && !raw_text.contains("  ")
        && !raw_text.contains('\n')
        && !raw_text.contains('\r')
        && !raw_text.contains('\t')
        && !raw_text.contains('\x0b')
        && !raw_text.contains('\x0c')
    {
        raw_text.trim().to_string()
    } else {
        raw_text.split_whitespace().collect::<Vec<_>>().join(" ")
    }
}

/// Build sentence-bounded `SpeechChunk`s for an in-place slice of `ParagraphBlock`s,
/// updating every paragraph's `index` and `chunk_indices`.
pub fn build_section_chunks(paragraphs: &mut [ParagraphBlock], is_ocr: bool) -> Vec<SpeechChunk> {
    let mut chunks = Vec::new();

    for (para_idx, para) in paragraphs.iter_mut().enumerate() {
        para.index = para_idx;
        let display_text = collapse_display_whitespace(&para.text);
        para.text = display_text;
        para.chunk_indices.clear();

        if para.text.is_empty() {
            continue;
        }

        let mut raw_chunk_texts = chunk_text_strings(&para.text, DEFAULT_MAX_CHARS, false);
        if raw_chunk_texts.is_empty() {
            let cleaned = clean_text_for_speech(&para.text, false);
            if !cleaned.is_empty() {
                raw_chunk_texts.push(cleaned);
            }
        }

        let is_heading = para.kind == BlockKind::Heading;
        if !is_heading {
            para.heading_level = 0;
        }
        let chunk_is_ocr = is_ocr || para.kind == BlockKind::Ocr;

        for item_text in raw_chunk_texts {
            let trimmed = item_text.trim();
            if trimmed.is_empty() {
                continue;
            }
            let chunk_index = chunks.len();
            para.chunk_indices.push(chunk_index);
            chunks.push(SpeechChunk {
                chunk_index,
                text: trimmed.to_string(),
                paragraph_index: para_idx,
                is_heading,
                is_ocr: chunk_is_ocr,
            });
        }
    }

    chunks
}

/// Convert raw `(kind, heading_level, raw_text)` tuples into linked `ParagraphBlock`s and `SpeechChunk`s.
pub fn build_paragraphs_and_chunks(
    raw_blocks: &[(BlockKind, u8, String)],
    max_chars: usize,
    is_ocr: bool,
) -> (Vec<ParagraphBlock>, Vec<SpeechChunk>) {
    let mut paragraphs = Vec::new();
    let mut chunks = Vec::new();

    for (kind, heading_level, raw_text) in raw_blocks {
        if raw_text.is_empty() {
            continue;
        }
        let display_text = collapse_display_whitespace(raw_text);
        if display_text.is_empty() {
            continue;
        }

        let mut raw_chunk_texts = chunk_text_strings(&display_text, max_chars, false);
        if raw_chunk_texts.is_empty() {
            let cleaned = clean_text_for_speech(&display_text, false);
            if cleaned.is_empty() {
                continue;
            }
            raw_chunk_texts.push(cleaned);
        }

        let valid_texts: Vec<String> = raw_chunk_texts
            .into_iter()
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .collect();
        if valid_texts.is_empty() {
            continue;
        }

        let para_idx = paragraphs.len();
        let is_heading = *kind == BlockKind::Heading;
        let chunk_is_ocr = is_ocr || *kind == BlockKind::Ocr;
        let base_idx = chunks.len();

        let mut para_chunk_indices = Vec::with_capacity(valid_texts.len());
        for (offset, chunk_text) in valid_texts.into_iter().enumerate() {
            let chunk_index = base_idx + offset;
            para_chunk_indices.push(chunk_index);
            chunks.push(SpeechChunk {
                chunk_index,
                text: chunk_text,
                paragraph_index: para_idx,
                is_heading,
                is_ocr: chunk_is_ocr,
            });
        }

        paragraphs.append(&mut vec![ParagraphBlock {
            index: para_idx,
            text: display_text,
            kind: *kind,
            heading_level: if is_heading { *heading_level } else { 0 },
            chunk_indices: para_chunk_indices,
        }]);
    }

    (paragraphs, chunks)
}
