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
_MULTI_SPACE_RE = re.compile(r"[ \t]+")
_MULTI_NEWLINE_RE = re.compile(r"\n{3,}")

# Placeholder used to protect abbreviations during sentence splitting.
_DOT_PLACEHOLDER = "\u2024"
_ABBREV_PATTERN = re.compile(
    r"\b(" + "|".join(re.escape(abbr) for abbr in _ABBREVIATIONS) + r")\.",
    re.IGNORECASE,
)
_DECIMAL_PATTERN = re.compile(r"(\d)\.(\d)")
_SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?…])\s+")
_CLAUSE_SPLIT_RE = re.compile(r"(?<=[,;:—–-])\s+")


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
    if not text or not text.strip():
        return ""

    cleaned = html.unescape(text)
    cleaned = cleaned.replace("\r\n", "\n").replace("\r", "\n")

    # Remove fenced code blocks (poor TTS experience; replace with a brief cue if non-empty).
    cleaned = _CODE_FENCE_RE.sub("\n", cleaned)

    # Handle markdown images before links because image syntax starts with '!'.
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
    cleaned = _HTML_TAG_RE.sub(" ", cleaned)
    cleaned = _RAW_URL_RE.sub("", cleaned)

    # Strip markdown structural syntax.
    cleaned = _MD_TABLE_SEP_RE.sub("", cleaned)
    cleaned = _MD_HR_RE.sub("\n", cleaned)
    cleaned = _MD_HEADING_RE.sub("", cleaned)
    cleaned = _MD_BLOCKQUOTE_RE.sub("", cleaned)
    cleaned = _MD_LIST_BULLET_RE.sub("", cleaned)
    cleaned = _INLINE_CODE_RE.sub(r"\1", cleaned)

    # Unwrap nested emphasis markers (e.g. ***bold italic***).
    for _ in range(3):
        updated = _MD_EMPHASIS_RE.sub(r"\2", cleaned)
        if updated == cleaned:
            break
        cleaned = updated

    # Clean table pipes and stray markdown escapes.
    cleaned = cleaned.replace("|", ", ")
    cleaned = re.sub(r"\\([\\`*_{}\[\]()#+\-.!])", r"\1", cleaned)

    # Normalize lines and paragraphs.
    cleaned = _MULTI_NEWLINE_RE.sub("\n\n", cleaned)
    paragraphs: list[str] = []
    for raw_para in cleaned.split("\n\n"):
        lines = [_MULTI_SPACE_RE.sub(" ", line).strip() for line in raw_para.split("\n")]
        lines = [line for line in lines if line]
        if not lines:
            continue
        merged = " ".join(lines)
        merged = re.sub(r"\s+([,.;:!?])", r"\1", merged)
        merged = re.sub(r"\(\s*\)|\[\s*\]", "", merged)
        merged = _MULTI_SPACE_RE.sub(" ", merged).strip()
        if merged:
            paragraphs.append(merged)

    return "\n\n".join(paragraphs)


def _is_generic_alt(alt: str) -> bool:
    """Return True if an image alt string is empty or non-descriptive boilerplate."""
    normalized = re.sub(r"[^a-z0-9]+", " ", alt.lower()).strip()
    if not normalized or len(normalized) < 3:
        return True
    generic_values = {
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
    if normalized in generic_values:
        return True
    if re.fullmatch(r"(?:img|dsc|pxl|screenshot|image)[ _-]?\d+", normalized):
        return True
    return False


def _split_sentences(paragraph: str) -> list[str]:
    """Split a paragraph into sentences while preserving abbreviations and decimals."""
    protected = _ABBREV_PATTERN.sub(lambda m: m.group(1) + _DOT_PLACEHOLDER, paragraph)
    protected = _DECIMAL_PATTERN.sub(lambda m: f"{m.group(1)}{_DOT_PLACEHOLDER}{m.group(2)}", protected)
    raw_sentences = _SENTENCE_SPLIT_RE.split(protected)
    sentences = [
        s.replace(_DOT_PLACEHOLDER, ".").strip()
        for s in raw_sentences
        if s and s.strip()
    ]
    return sentences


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
    if max_chars < 40:
        max_chars = 40

    cleaned = clean_text_for_speech(text, include_image_alts=include_image_alts)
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
                chunks_text.extend(_split_oversized_sentence(sentence, max_chars))
            continue
        current = ""

        for sentence in sentences:
            pieces = _split_oversized_sentence(sentence, max_chars)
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

    return [{"index": idx, "text": chunk} for idx, chunk in enumerate(chunks_text)]
