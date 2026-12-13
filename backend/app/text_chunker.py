"""Text cleaning and sentence-bounded chunking for natural TTS synthesis."""

from __future__ import annotations

import html
import re
from typing import Iterable

DEFAULT_MAX_CHARS = 280

# Abbreviations that should not trigger sentence splits.
_ABBREVIATIONS = (
    "Mr",
    "Mrs",
    "Ms",
    "Dr",
    "Prof",
    "Sr",
    "Jr",
    "St",
    "vs",
    "etc",
    "e.g",
    "i.e",
    "Fig",
    "No",
    "Inc",
    "Ltd",
    "Corp",
    "U.S",
    "U.K",
)

# Regex patterns for markdown / web cleanup.
_CODE_FENCE_RE = re.compile(r"```[\s\S]*?```")
_INLINE_CODE_RE = re.compile(r"`([^`]+)`")
_MD_IMAGE_RE = re.compile(r"!\[([^\]]*)\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
_MD_LINK_RE = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")
_RAW_URL_RE = re.compile(r"(?:https?://|www\.)\S+", re.IGNORECASE)
_HTML_TAG_RE = re.compile(r"<[^>]+>")
_MD_HEADING_RE = re.compile(r"^\s*#{1,6}\s+", re.MULTILINE)
_MD_BLOCKQUOTE_RE = re.compile(r"^\s*>\s?", re.MULTILINE)
_MD_LIST_BULLET_RE = re.compile(r"^\s*(?:[-*+•]|(?:\d+[.)]))\s+", re.MULTILINE)
_MD_TABLE_SEP_RE = re.compile(r"^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*$", re.MULTILINE)
_MD_HR_RE = re.compile(r"^\s*(?:[-*_]\s*){3,}$", re.MULTILINE)
_MD_EMPHASIS_RE = re.compile(r"(\*\*|__|\*|_|~~)(.+?)\1")
_ESCAPED_PUNCT_RE = re.compile(r"\\([\\`*_{}\[\]()#+\-.!])")
_SPACE_BEFORE_PUNCT_RE = re.compile(r"\s+([,.;:!?])")
_EMPTY_BRACKETS_RE = re.compile(r"\(\s*\)|\[\s*\]")
_MULTI_SPACE_RE = re.compile(r"[ \t]+")
_MULTI_NEWLINE_RE = re.compile(r"\n{3,}")
_ALT_NON_ALNUM_RE = re.compile(r"[^a-z0-9]+")
_GENERIC_ALT_FILE_RE = re.compile(r"(?:img|dsc|pxl|screenshot|image)[ _-]?\d+")

# Single C-level guard detecting any character or prefix that could trigger one of the
# 16 HTML/Markdown/URL/punctuation cleanup transforms. Plain prose skips all 16 scans.
_PROSE_BAIL_RE = re.compile(
    r"[&`\[\]<>#|*_~\\]|https?://|www\.|\(\s*\)|\s+[,.;:!?]|(?:^|[\r\n])\s*[-+•\d]",
    re.IGNORECASE,
)

_GENERIC_ALT_VALUES = frozenset(
    {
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
    }
)

# Placeholder used to protect abbreviations during sentence splitting.
_DOT_PLACEHOLDER = "\u2024"
_ABBREV_PATTERN = re.compile(
    r"\b(" + "|".join(re.escape(abbr) for abbr in _ABBREVIATIONS) + r")\.",
    re.IGNORECASE,
)
_ABBREV_REPL = rf"\1{_DOT_PLACEHOLDER}"
_DECIMAL_PATTERN = re.compile(r"(\d)\.(\d)")
_DECIMAL_REPL = rf"\1{_DOT_PLACEHOLDER}\2"
_SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?…])\s+")
_CLAUSE_SPLIT_RE = re.compile(r"(?<=[,;:—–-])\s+")


def _normalize_paragraphs(cleaned: str) -> str:
    """Collapse internal line breaks, spacing before punctuation, and empty brackets."""
    cleaned = _MULTI_NEWLINE_RE.sub("\n\n", cleaned)
    paragraphs: list[str] = []
    for raw_para in cleaned.split("\n\n"):
        lines = [_MULTI_SPACE_RE.sub(" ", line).strip() for line in raw_para.split("\n")]
        lines = [line for line in lines if line]
        if not lines:
            continue
        merged = " ".join(lines)
        merged = _SPACE_BEFORE_PUNCT_RE.sub(r"\1", merged)
        merged = _EMPTY_BRACKETS_RE.sub("", merged)
        merged = _MULTI_SPACE_RE.sub(" ", merged).strip()
        if merged:
            paragraphs.append(merged)
    return "\n\n".join(paragraphs)


def clean_text_for_speech(
    text: str,
    *,
    include_image_alts: bool = False,
) -> str:
    """Strip markdown syntax, raw URLs, and HTML so Phonon reads naturally.

    Args:
        text: Raw web page text or Firecrawl markdown.
        include_image_alts: If True, keep meaningful markdown image alt text
            as spoken sentences ("Image: ..."). Otherwise strip image tags.
    """
    if not text:
        return ""
    stripped = text.strip()
    if not stripped:
        return ""

    # Fast path for plain prose (covers >95% of EPUB/PDF blocks): one compiled C scan
    # proves none of the 16 HTML/Markdown/URL/escape regexes can match.
    if _PROSE_BAIL_RE.search(stripped) is None:
        if "\n" not in stripped and "\r" not in stripped:
            if "  " in stripped or "\t" in stripped:
                return _MULTI_SPACE_RE.sub(" ", stripped).strip()
            return stripped
        return _normalize_paragraphs(stripped.replace("\r\n", "\n").replace("\r", "\n"))

    cleaned = html.unescape(text) if "&" in text else text
    cleaned = cleaned.replace("\r\n", "\n").replace("\r", "\n")

    # Remove fenced code blocks (poor TTS experience; replace with a brief cue if non-empty).
    if "```" in cleaned:
        cleaned = _CODE_FENCE_RE.sub("\n", cleaned)

    # Handle markdown images before links because image syntax starts with '!'.
    if "[" in cleaned:
        if "![" in cleaned:
            def _replace_image(match: re.Match[str]) -> str:
                alt = match.group(1).strip()
                if include_image_alts and alt and not _is_generic_alt(alt):
                    if alt[-1] not in ".!?":
                        alt = f"{alt}."
                    return f" Image: {alt} "
                return " "

            cleaned = _MD_IMAGE_RE.sub(_replace_image, cleaned)

        # Convert markdown links [label](url) -> label (unless label itself is a raw URL).
        def _replace_link(match: re.Match[str]) -> str:
            label = match.group(1).strip()
            if _RAW_URL_RE.fullmatch(label):
                return ""
            return label

        cleaned = _MD_LINK_RE.sub(_replace_link, cleaned)

    # Remove remaining HTML tags and raw URLs.
    if "<" in cleaned:
        cleaned = _HTML_TAG_RE.sub(" ", cleaned)
    cleaned = _RAW_URL_RE.sub("", cleaned)

    # Strip markdown structural syntax.
    if "|" in cleaned:
        cleaned = _MD_TABLE_SEP_RE.sub("", cleaned)
    cleaned = _MD_HR_RE.sub("\n", cleaned)
    if "#" in cleaned:
        cleaned = _MD_HEADING_RE.sub("", cleaned)
    if ">" in cleaned:
        cleaned = _MD_BLOCKQUOTE_RE.sub("", cleaned)
    cleaned = _MD_LIST_BULLET_RE.sub("", cleaned)
    if "`" in cleaned:
        cleaned = _INLINE_CODE_RE.sub(r"\1", cleaned)

    # Unwrap nested emphasis markers (e.g. ***bold italic***).
    if "*" in cleaned or "_" in cleaned or "~" in cleaned:
        for _ in range(3):
            updated = _MD_EMPHASIS_RE.sub(r"\2", cleaned)
            if updated == cleaned:
                break
            cleaned = updated

    # Clean table pipes and stray markdown escapes.
    if "|" in cleaned:
        cleaned = cleaned.replace("|", ", ")
    if "\\" in cleaned:
        cleaned = _ESCAPED_PUNCT_RE.sub(r"\1", cleaned)

    return _normalize_paragraphs(cleaned)


def _is_generic_alt(alt: str) -> bool:
    """Return True if an image alt string is empty or non-descriptive boilerplate."""
    normalized = _ALT_NON_ALNUM_RE.sub(" ", alt.lower()).strip()
    if not normalized or len(normalized) < 3:
        return True
    if normalized in _GENERIC_ALT_VALUES:
        return True
    if _GENERIC_ALT_FILE_RE.fullmatch(normalized):
        return True
    return False


def _split_sentences(paragraph: str) -> list[str]:
    """Split a paragraph into sentences while preserving abbreviations and decimals."""
    has_dot = "." in paragraph
    if not has_dot and "!" not in paragraph and "?" not in paragraph and "…" not in paragraph:
        s = paragraph.strip()
        return [s] if s else []

    if has_dot:
        protected = _ABBREV_PATTERN.sub(_ABBREV_REPL, paragraph)
        protected = _DECIMAL_PATTERN.sub(_DECIMAL_REPL, protected)
    else:
        protected = paragraph

    raw_sentences = _SENTENCE_SPLIT_RE.split(protected)
    if _DOT_PLACEHOLDER in protected:
        return [
            s.replace(_DOT_PLACEHOLDER, ".").strip()
            for s in raw_sentences
            if s and s.strip()
        ]
    return [s.strip() for s in raw_sentences if s and s.strip()]


def _split_oversized_sentence(sentence: str, max_chars: int) -> list[str]:
    """Split a single sentence longer than max_chars at clauses or word boundaries."""
    if len(sentence) <= max_chars:
        return [sentence]

    clauses = [c.strip() for c in _CLAUSE_SPLIT_RE.split(sentence) if c.strip()]
    if len(clauses) > 1:
        packed: list[str] = []
        current = ""
        for clause in clauses:
            if len(clause) > max_chars:
                if current:
                    packed.append(current)
                    current = ""
                packed.extend(_split_by_words(clause, max_chars))
            elif not current:
                current = clause
            elif len(current) + 1 + len(clause) <= max_chars:
                current = f"{current} {clause}"
            else:
                packed.append(current)
                current = clause
        if current:
            packed.append(current)
        return packed

    return _split_by_words(sentence, max_chars)


def _split_by_words(text: str, max_chars: int) -> list[str]:
    """Split text on whitespace so each segment stays within max_chars."""
    words = text.split()
    segments: list[str] = []
    current = ""

    for word in words:
        if len(word) > max_chars:
            if current:
                segments.append(current)
                current = ""
            for i in range(0, len(word), max_chars):
                segments.append(word[i : i + max_chars])
            continue

        if not current:
            current = word
        elif len(current) + 1 + len(word) <= max_chars:
            current = f"{current} {word}"
        else:
            segments.append(current)
            current = word

    if current:
        segments.append(current)

    return segments


def chunk_text_strings(
    text: str,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
    include_image_alts: bool = False,
    extra_image_descriptions: Iterable[str] | None = None,
    pack_sentences: bool = True,
) -> list[str]:
    """Clean and split text into sentence-bounded chunk strings without dict allocations.

    Why: `build_paragraphs_and_chunks` and `worker.chunk_selection` only need raw `str`
    chunks; returning `list[str]` directly eliminates tens of thousands of transient
    `{"index": idx, "text": chunk}` dictionary allocations per book open.
    """
    if max_chars < 40:
        max_chars = 40

    cleaned = clean_text_for_speech(text, include_image_alts=include_image_alts)
    if not cleaned:
        paragraphs: list[str] = []
    elif "\n\n" not in cleaned:
        paragraphs = [cleaned]
    else:
        paragraphs = [p for p in cleaned.split("\n\n") if p.strip()]

    if extra_image_descriptions:
        for desc in extra_image_descriptions:
            cleaned_desc = clean_text_for_speech(desc, include_image_alts=False)
            if cleaned_desc:
                paragraphs.append(cleaned_desc)

    chunks_text: list[str] = []

    for paragraph in paragraphs:
        sentences = _split_sentences(paragraph)
        if not pack_sentences:
            for sentence in sentences:
                if len(sentence) <= max_chars:
                    chunks_text.append(sentence)
                else:
                    chunks_text.extend(_split_oversized_sentence(sentence, max_chars))
            continue
        current = ""

        for sentence in sentences:
            pieces = (
                [sentence]
                if len(sentence) <= max_chars
                else _split_oversized_sentence(sentence, max_chars)
            )
            for piece in pieces:
                if not current:
                    current = piece
                elif len(current) + 1 + len(piece) <= max_chars:
                    current = f"{current} {piece}"
                else:
                    chunks_text.append(current)
                    current = piece

        if current:
            chunks_text.append(current)

    return chunks_text


def chunk_text_for_speech(
    text: str,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
    include_image_alts: bool = False,
    extra_image_descriptions: Iterable[str] | None = None,
    pack_sentences: bool = True,
) -> list[dict[str, int | str]]:
    """Clean and split web text or markdown into sentence-bounded speech chunks.

    Args:
        text: Raw web text or Firecrawl markdown.
        max_chars: Maximum character length per chunk (default 280).
        include_image_alts: Whether to inline descriptive markdown image alt texts.
        extra_image_descriptions: Optional additional image/OCR descriptions to append.
        pack_sentences: Whether to combine consecutive sentences into one chunk.

    Returns:
        List of ``{"index": int, "text": str}`` chunk dictionaries.
    """
    chunks_text = chunk_text_strings(
        text,
        max_chars=max_chars,
        include_image_alts=include_image_alts,
        extra_image_descriptions=extra_image_descriptions,
        pack_sentences=pack_sentences,
    )
    return [{"index": idx, "text": chunk} for idx, chunk in enumerate(chunks_text)]
