"""Offline PDF parser, page text normalizer, renderer, and Vision OCR integration."""

from __future__ import annotations

import io
import re
import unicodedata
from collections import defaultdict
from contextlib import closing
from difflib import SequenceMatcher
from pathlib import Path
from threading import Lock
from typing import Any

import pypdf
import pypdfium2

from app import firecrawl_ocr
from app.text_chunker import DEFAULT_MAX_CHARS
from desktop_reader.models import (
    BlockKind,
    DocumentFormat,
    DocumentMetadata,
    DocumentSection,
    ParsedDocument,
    TocEntry,
    build_paragraphs_and_chunks,
)
from desktop_reader.parsers import DocumentParseError

# Keep a module-level alias while tracking identity so tests patching either
# `app.firecrawl_ocr.ocr_image_bytes` or `pdf_parser.ocr_image_bytes` work seamlessly.
_ORIG_OCR_IMAGE_BYTES = firecrawl_ocr.ocr_image_bytes
ocr_image_bytes = _ORIG_OCR_IMAGE_BYTES

# PDFium calls must be serialized across the parser, preview, and OCR workers.
_PDFIUM_LOCK = Lock()

_GENERIC_TITLES = frozenset(
    {
        "",
        "untitled",
        "untitled document",
        "unknown",
        "none",
        "null",
    }
)

_LIGATURE_TRANSLATION = str.maketrans(
    {
        "\ufb00": "ff",
        "\ufb01": "fi",
        "\ufb02": "fl",
        "\ufb03": "ffi",
        "\ufb04": "ffl",
    }
)

# Isolated page-number header/footer patterns (matched against a single stripped line).
_PAGE_NUMBER_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"^\d{1,5}$"),
    re.compile(r"^(?:[-–—•*]{1,2}\s*\d{1,5}\s*[-–—•*]{1,2}|\[\s*\d{1,5}\s*\]|\(\s*\d{1,5}\s*\))$"),
    re.compile(r"^(?:page|pg\.?|p\.)\s*\d{1,5}(?:\s*(?:of|/)\s*\d{1,5})?$", re.IGNORECASE),
    re.compile(r"^\d{1,5}\s*(?:of|/)\s*\d{1,5}$", re.IGNORECASE),
)

_PAGE_LABEL = r"(?:page|pg\.?|p\.)\s*\d{1,5}(?:\s*(?:of|/)\s*\d{1,5})?"
_MARGIN_SEPARATOR = r"(?:\s*[|·•–—]\s*|\s+-\s+)"
_LEADING_PAGE_LABEL = re.compile(rf"^(?:{_PAGE_LABEL}(?:{_MARGIN_SEPARATOR}|\s+)|\d{{1,5}}{_MARGIN_SEPARATOR})")
_TRAILING_PAGE_LABEL = re.compile(rf"(?:(?:{_MARGIN_SEPARATOR}|\s+){_PAGE_LABEL}|{_MARGIN_SEPARATOR}\d{{1,5}})$")
_MARGIN_HEIGHT_FRACTION = 0.10
_NEARBY_PAGE_OFFSETS = (-2, -1, 1, 2)

_DEHYPHENATE_RE = re.compile(r"([A-Za-z])[\-\u00ad][ \t]*\r?\n\s*([a-z])")
_PDFIUM_SOFT_HYPHEN_RE = re.compile(r"([A-Za-z])[\ufffe\x02]\s*([a-z])")
_BULLET_LINE_RE = re.compile(r"^\s*(?:[•◦▪▸]\s*|[-*]\s+)(.+)$")

_STRUCTURAL_HEADING_RE = re.compile(
    r"^(?:"
    r"(?:chapter|section|part|appendix)\s+(?:[A-Z0-9]+|[IVXLCDM]+)\b.*|"
    r"(?:abstract|introduction|background|methods|methodology|results|discussion|"
    r"conclusion|conclusions|summary|references|bibliography|acknowledgements|"
    r"acknowledgments|preface|foreword|prologue|epilogue)\b.*|"
    r"(?:\d+(?:\.\d+){0,3}[.)]?|[IVXLCDM]+\.)\s+[A-Z].*"
    r")$",
    re.IGNORECASE,
)

_MINOR_TITLE_WORDS = frozenset(
    {
        "a",
        "an",
        "and",
        "as",
        "at",
        "but",
        "by",
        "for",
        "from",
        "in",
        "into",
        "nor",
        "of",
        "on",
        "onto",
        "or",
        "per",
        "the",
        "to",
        "up",
        "via",
        "vs",
        "vs.",
        "with",
    }
)

_TRAILING_CONTINUATION_WORDS = frozenset(
    {
        "a",
        "an",
        "and",
        "are",
        "as",
        "at",
        "be",
        "been",
        "being",
        "but",
        "by",
        "can",
        "could",
        "did",
        "do",
        "does",
        "for",
        "from",
        "had",
        "has",
        "have",
        "in",
        "into",
        "is",
        "may",
        "might",
        "must",
        "nor",
        "of",
        "on",
        "onto",
        "or",
        "shall",
        "should",
        "so",
        "that",
        "the",
        "to",
        "upon",
        "was",
        "were",
        "which",
        "who",
        "whom",
        "whose",
        "will",
        "with",
        "would",
        "yet",
    }
)

_SENTENCE_TERMINAL_RE = re.compile(r"""[.!?…]["'”’)\]]*$""")


def _is_isolated_page_number_line(line: str) -> bool:
    """Return True if a stripped line is a standalone page-number header or footer."""
    stripped = line.strip()
    if not stripped or len(stripped) > 32:
        return False
    return any(pattern.fullmatch(stripped) is not None for pattern in _PAGE_NUMBER_PATTERNS)


def _strip_edge_page_numbers(text: str) -> str:
    """Strip isolated page-number-only lines at the very first or very last non-empty line."""
    lines = text.split("\n")
    non_empty_indices = [idx for idx, line in enumerate(lines) if line.strip()]
    if not non_empty_indices:
        return ""

    first_idx = non_empty_indices[0]
    last_idx = non_empty_indices[-1]

    if _is_isolated_page_number_line(lines[first_idx]):
        lines[first_idx] = ""
    if _is_isolated_page_number_line(lines[last_idx]):
        lines[last_idx] = ""

    return "\n".join(lines)


def _margin_key(line: str) -> str:
    """Match recurrent lines despite whitespace, capitalization, and attached page numbers."""
    line = " ".join(unicodedata.normalize("NFKC", line.replace("\x00", "")).casefold().split())
    if not line or len(line) > 200 or _is_isolated_page_number_line(line):
        return ""
    line = _LEADING_PAGE_LABEL.sub("", line)
    return _TRAILING_PAGE_LABEL.sub("", line).strip()


def _margin_candidates(lines: list[str], regions: tuple[str, str] | None) -> dict[tuple[int, str], int]:
    positions: dict[str, list[int]] = defaultdict(list)
    content_indices = []
    for index, line in enumerate(lines):
        if line.strip() and not _is_isolated_page_number_line(line):
            content_indices.append(index)
        if key := _margin_key(line):
            positions[key].append(index)

    if len(content_indices) < 2:
        return {}
    if regions is None:
        return {
            (side, key): index
            for side, index in enumerate((content_indices[0], content_indices[-1]))
            if (key := _margin_key(lines[index]))
        }

    candidates = {}
    for side, region in enumerate(regions):
        keys = {_margin_key(line) for line in region.splitlines()} - {""}
        edge_indices = content_indices[:len(keys)] if side == 0 else content_indices[-len(keys):]
        for key in keys:
            matches = positions.get(key, [])
            if not matches:
                continue
            # A uniquely matched line is safe even if the PDF wrote its footer before its body.
            # With multiple matches, only remove the copy at the corresponding text boundary.
            index = matches[0] if side == 0 else matches[-1]
            if len(matches) == 1 or index in edge_indices:
                candidates[side, key] = index
    return candidates


def _remove_running_margins(pages: dict[int, tuple[str, tuple[str, str] | None]]) -> dict[int, str]:
    """Remove matching margin lines from neighboring pages, including alternating running heads."""
    lines_by_page = {index: text.splitlines() for index, (text, _) in pages.items()}
    candidates_by_page = {
        index: _margin_candidates(lines_by_page[index], regions)
        for index, (_, regions) in pages.items()
    }
    occurrences: dict[tuple[int, str], set[int]] = defaultdict(set)
    for index, candidates in candidates_by_page.items():
        for candidate in candidates:
            occurrences[candidate].add(index)

    cleaned = {}
    for index, (text, _) in pages.items():
        remove = {
            line_index
            for candidate, line_index in candidates_by_page[index].items()
            if any(index + offset in occurrences[candidate] for offset in _NEARBY_PAGE_OFFSETS)
        }
        if not remove:
            cleaned[index] = text
            continue
        lines = lines_by_page[index]
        remaining = [line for line_index, line in enumerate(lines) if line_index not in remove]
        if any(line.strip() and not _is_isolated_page_number_line(line) for line in remaining):
            cleaned[index] = "\n".join(remaining)
        else:
            cleaned[index] = text
    return cleaned


def _previous_speech_indices(before: list[str], after: list[str]) -> dict[int, int]:
    """Preserve saved sentence positions when a PDF loses its running margins."""
    mapping = {}
    matcher = SequenceMatcher(None, before, after, autojunk=False)
    for tag, old_start, old_end, new_start, _ in matcher.get_opcodes():
        if tag == "equal":
            mapping.update((old, new_start + old - old_start) for old in range(old_start, old_end))
        else:
            # A bookmark on removed text moves to the next available sentence.
            next_index = min(new_start, len(after) - 1)
            mapping.update(dict.fromkeys(range(old_start, old_end), next_index))
    return mapping


def _is_heading_candidate(line: str) -> bool:
    """Check baseline constraints for a standalone short heading line."""
    if not line or len(line) < 2 or len(line) > 85:
        return False
    if _BULLET_LINE_RE.match(line) or _is_isolated_page_number_line(line):
        return False
    if line.endswith((".", ",", ";")):
        return False
    if not re.search(r"[A-Za-z]", line):
        return False
    if not re.match(r"^(?:[A-Z]|\d)", line):
        return False

    words = line.split()
    if not (1 <= len(words) <= 12):
        return False

    return True


def _is_explicit_heading(line: str) -> bool:
    """Return True for numbered sections or standard structural headings (e.g. '1.2 Methods')."""
    if not _is_heading_candidate(line):
        return False
    # Require numbered headings like "1. Intro" to start with an uppercase title word after the number.
    numbered_match = re.match(r"^(?:\d+(?:\.\d+){0,3}[.)]?|[IVXLCDM]+\.)\s+(\S+)", line)
    if numbered_match:
        first_word = numbered_match.group(1).lstrip("([\"'“‘")
        return bool(first_word and first_word[0].isupper())
    return _STRUCTURAL_HEADING_RE.match(line) is not None


def _is_title_style_heading(line: str) -> bool:
    """Return True if a short candidate line uses ALL-CAPS or Title Case heading capitalization."""
    if not _is_heading_candidate(line):
        return False

    words = line.split()
    if len(words) > 10:
        return False

    last_token = re.sub(r"[^A-Za-z]+$", "", words[-1]).lower()
    if len(words) >= 3 and last_token in _TRAILING_CONTINUATION_WORDS:
        return False

    letters_only = "".join(ch for ch in line if ch.isalpha())
    if len(letters_only) >= 2 and letters_only.isupper():
        return True

    sig_words: list[str] = []
    for idx, raw_word in enumerate(words):
        cleaned = raw_word.lstrip("([\"'“‘").rstrip(")]\"'”’:-–—?")
        if not cleaned or not any(ch.isalpha() for ch in cleaned):
            continue
        if idx > 0 and cleaned.lower() in _MINOR_TITLE_WORDS:
            continue
        sig_words.append(cleaned)

    if not sig_words:
        return False

    cap_count = sum(1 for w in sig_words if w[0].isupper())
    return (cap_count / len(sig_words)) >= 0.75


def normalize_pdf_page_text(raw_text: str) -> list[tuple[BlockKind, int, str]]:
    """Normalize raw extracted PDF page text into typed logical blocks.

    Steps:
    1. Clean NULs, ligatures, and pdfium soft-hyphen markers.
    2. Strip isolated page-number-only header/footer lines at page boundaries.
    3. De-hyphenate words split across line wraps.
    4. Group lines into ``("heading", 2, ...)``, ``("list_item", 0, ...)``,
       and reflowed single-spaced ``("paragraph", 0, ...)`` blocks.
    """
    if not raw_text or not raw_text.strip():
        return []

    cleaned = raw_text.replace("\x00", "").translate(_LIGATURE_TRANSLATION)
    cleaned = _PDFIUM_SOFT_HYPHEN_RE.sub(r"\1\2", cleaned)
    cleaned = cleaned.replace("\ufffe", "").replace("\x02", "")
    cleaned = cleaned.replace("\r\n", "\n").replace("\r", "\n")

    cleaned = _strip_edge_page_numbers(cleaned)
    if not cleaned.strip():
        return []

    # Repeat de-hyphenation pass to handle words split across consecutive line wraps.
    for _ in range(3):
        updated = _DEHYPHENATE_RE.sub(r"\1\2", cleaned)
        if updated == cleaned:
            break
        cleaned = updated
    cleaned = cleaned.replace("\u00ad", "")

    raw_lines = cleaned.split("\n")
    total_lines = len(raw_lines)

    blocks: list[tuple[BlockKind, int, str]] = []
    para_parts: list[str] = []
    list_parts: list[str] = []
    prev_was_blank = True

    def _flush_paragraph() -> None:
        if para_parts:
            merged = " ".join(" ".join(para_parts).split()).strip()
            para_parts.clear()
            if merged:
                blocks.append(("paragraph", 0, merged))

    def _flush_list_item() -> None:
        if list_parts:
            merged = " ".join(" ".join(list_parts).split()).strip()
            list_parts.clear()
            if merged:
                blocks.append(("list_item", 0, merged))

    def _flush_all() -> None:
        _flush_list_item()
        _flush_paragraph()

    for idx, raw_line in enumerate(raw_lines):
        stripped = " ".join(raw_line.split()).strip()
        if not stripped:
            _flush_all()
            prev_was_blank = True
            continue

        # Look ahead to the next non-empty line and check whether a blank line intervenes.
        next_non_empty: str | None = None
        blank_before_next = False
        for look_idx in range(idx + 1, total_lines):
            candidate = " ".join(raw_lines[look_idx].split()).strip()
            if not candidate:
                blank_before_next = True
            else:
                next_non_empty = candidate
                break
        if next_non_empty is None:
            blank_before_next = True

        # 1. Bullet list items (`•`, `- `, `* `).
        bullet_match = _BULLET_LINE_RE.match(raw_line)
        if bullet_match:
            _flush_all()
            item_text = " ".join(bullet_match.group(1).split()).strip()
            if item_text:
                list_parts.append(item_text)
            prev_was_blank = False
            continue

        # 2. Check for standalone short heading.
        can_start_heading = (
            prev_was_blank
            or (not para_parts and not list_parts)
            or (
                bool(para_parts)
                and _SENTENCE_TERMINAL_RE.search(para_parts[-1]) is not None
            )
            or (
                bool(list_parts)
                and _SENTENCE_TERMINAL_RE.search(list_parts[-1]) is not None
            )
        )
        followed_by_lowercase_wrap = (
            not blank_before_next
            and next_non_empty is not None
            and bool(re.match(r"^[a-z]", next_non_empty))
        )

        is_heading = False
        if can_start_heading and not followed_by_lowercase_wrap and _is_heading_candidate(stripped):
            if _is_explicit_heading(stripped):
                is_heading = True
            elif _is_title_style_heading(stripped) and (next_non_empty is not None or prev_was_blank):
                is_heading = True
            elif (
                prev_was_blank
                and blank_before_next
                and next_non_empty is not None
                and len(stripped.split()) <= 8
                and re.sub(r"[^A-Za-z]+$", "", stripped.split()[-1]).lower()
                not in _TRAILING_CONTINUATION_WORDS
            ):
                is_heading = True

        if is_heading:
            _flush_all()
            blocks.append(("heading", 2, stripped))
            prev_was_blank = False
            continue

        # 3. Continuation of an unpunctuated wrapped list item vs regular body paragraph.
        if list_parts:
            leading_indent = len(raw_line) - len(raw_line.lstrip(" \t"))
            last_list_fragment = list_parts[-1]
            if (
                leading_indent >= 2
                or re.match(r"^[a-z]", stripped)
                or _SENTENCE_TERMINAL_RE.search(last_list_fragment) is None
            ):
                list_parts.append(stripped)
                prev_was_blank = False
                continue
            _flush_list_item()

        para_parts.append(stripped)
        prev_was_blank = False

    _flush_all()
    return blocks


def render_pdf_page_png(
    file_path: str | Path,
    page_index: int,
    *,
    scale: float = 2.0,
) -> bytes:
    """Render a 0-based PDF page to PNG bytes offline using pypdfium2."""
    if scale <= 0:
        raise ValueError(f"scale must be positive, got {scale}")

    path = Path(file_path).expanduser().resolve()
    if not path.is_file():
        raise DocumentParseError(f"PDF file not found: {path}")
    try:
        if path.stat().st_size == 0:
            raise DocumentParseError(f"PDF file is empty: {path}")
    except OSError as exc:
        raise DocumentParseError(f"Unable to access PDF file '{path}': {exc}") from exc

    with _PDFIUM_LOCK:
        return _render_pdf_page_png(path, page_index, scale)


def _render_pdf_page_png(path: Path, page_index: int, scale: float) -> bytes:
    pdf: pypdfium2.PdfDocument | None = None
    page: Any = None
    bitmap: Any = None
    pil_image: Any = None

    try:
        try:
            pdf = pypdfium2.PdfDocument(str(path))
        except Exception as exc:
            raise DocumentParseError(f"Failed to open PDF '{path}': {exc}") from exc

        total_pages = len(pdf)
        if page_index < 0 or page_index >= total_pages:
            raise IndexError(
                f"PDF page_index {page_index} out of bounds for PDF with {total_pages} page(s)."
            )

        try:
            page = pdf[page_index]
            bitmap = page.render(scale=scale)
            pil_image = bitmap.to_pil()
            buffer = io.BytesIO()
            pil_image.save(buffer, format="PNG")
            return buffer.getvalue()
        except IndexError:
            raise
        except Exception as exc:
            raise DocumentParseError(
                f"Failed to render page {page_index} of PDF '{path}': {exc}"
            ) from exc
    finally:
        if pil_image is not None:
            try:
                pil_image.close()
            except Exception:
                pass
        if bitmap is not None:
            try:
                bitmap.close()
            except Exception:
                pass
        if page is not None:
            try:
                page.close()
            except Exception:
                pass
        if pdf is not None:
            try:
                pdf.close()
            except Exception:
                pass


def _extract_outline_entries(
    reader: pypdf.PdfReader,
    raw_outline: list[Any],
    page_count: int,
    *,
    level: int = 0,
) -> list[TocEntry]:
    """Recursively convert pypdf nested outline items into TocEntry trees."""
    entries: list[TocEntry] = []

    for item in raw_outline:
        if isinstance(item, list):
            child_level = (entries[-1].level + 1) if entries else level
            children = _extract_outline_entries(
                reader,
                item,
                page_count,
                level=child_level,
            )
            if entries:
                entries[-1].children.extend(children)
            else:
                entries.extend(children)
            continue

        try:
            dest_page = reader.get_destination_page_number(item)
        except Exception:
            dest_page = None

        if dest_page is None:
            continue

        section_index = max(0, min(page_count - 1, int(dest_page)))
        raw_title = getattr(item, "title", None)
        if not raw_title and hasattr(item, "get"):
            try:
                raw_title = item.get("/Title")
            except Exception:
                raw_title = None

        clean_title = " ".join(str(raw_title or "").replace("\x00", "").split()).strip()
        if not clean_title:
            clean_title = f"Page {section_index + 1}"

        entries.append(
            TocEntry(
                title=clean_title,
                section_index=section_index,
                level=level,
            )
        )

    return entries


def _collect_first_bookmark_per_page(toc: list[TocEntry]) -> dict[int, str]:
    """Map each 0-based page index to the first outline bookmark title targeting it."""
    first_by_page: dict[int, str] = {}

    def _walk(nodes: list[TocEntry]) -> None:
        for node in nodes:
            first_by_page.setdefault(node.section_index, node.title)
            if node.children:
                _walk(node.children)

    _walk(toc)
    return first_by_page


def _extract_pdfium_margins(page: pypdfium2.PdfPage, text: pypdfium2.PdfTextPage) -> tuple[str, str]:
    left, bottom, right, top = page.get_bbox()
    rotation = page.get_rotation()
    if rotation in (90, 270):
        inset = (right - left) * _MARGIN_HEIGHT_FRACTION
        first = text.get_text_bounded(right=left + inset)
        last = text.get_text_bounded(left=right - inset)
        return (first, last) if rotation == 90 else (last, first)
    inset = (top - bottom) * _MARGIN_HEIGHT_FRACTION
    first = text.get_text_bounded(bottom=top - inset)
    last = text.get_text_bounded(top=bottom + inset)
    return (last, first) if rotation == 180 else (first, last)


def _extract_pdfium_page(
    pdf: pypdfium2.PdfDocument, page_index: int, *, need_text: bool, need_margins: bool,
) -> tuple[str, tuple[str, str] | None]:
    """Read physical margin text and supply a fallback when pypdf found no text."""
    fallback = ""
    try:
        with closing(pdf[page_index]) as page, closing(page.get_textpage()) as text:
            if need_text:
                fallback = text.get_text_range() or ""
            if need_margins:
                return fallback, _extract_pdfium_margins(page, text)
    except Exception:
        pass
    return fallback, None


def parse_pdf(
    file_path: str | Path,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
) -> ParsedDocument:
    """Parse a local PDF document 100% offline into sections, chunks, metadata, and TOC."""
    path = Path(file_path).expanduser().resolve()
    if not path.is_file():
        raise DocumentParseError(f"PDF file not found: {path}")

    try:
        if path.stat().st_size == 0:
            raise DocumentParseError(f"PDF file is empty: {path}")
    except OSError as exc:
        raise DocumentParseError(f"Unable to read PDF file '{path}': {exc}") from exc

    try:
        reader = pypdf.PdfReader(str(path), strict=False)
    except Exception as exc:
        raise DocumentParseError(f"Failed to parse PDF '{path}': {exc}") from exc

    if reader.is_encrypted:
        try:
            decrypted = bool(reader.decrypt(""))
        except Exception as exc:
            raise DocumentParseError(
                f"Encrypted PDF '{path}' could not be decrypted: {exc}"
            ) from exc
        if not decrypted:
            raise DocumentParseError(
                f"PDF '{path}' is encrypted with a password and cannot be opened."
            )

    try:
        page_count = len(reader.pages)
    except Exception as exc:
        raise DocumentParseError(f"Failed to read pages from PDF '{path}': {exc}") from exc

    if page_count <= 0:
        raise DocumentParseError(f"PDF '{path}' contains no pages.")

    # Extract document metadata (/Title and /Author) with clean fallbacks.
    raw_meta: Any = None
    try:
        raw_meta = reader.metadata
    except Exception:
        raw_meta = None

    raw_title = ""
    raw_author = ""
    if raw_meta is not None:
        try:
            raw_title = str(getattr(raw_meta, "title", None) or raw_meta.get("/Title") or "")
        except Exception:
            raw_title = ""
        try:
            raw_author = str(getattr(raw_meta, "author", None) or raw_meta.get("/Author") or "")
        except Exception:
            raw_author = ""

    cleaned_title = " ".join(raw_title.replace("\x00", "").split()).strip()
    if cleaned_title.lower() in _GENERIC_TITLES:
        title = path.stem
    else:
        title = cleaned_title

    cleaned_author = " ".join(raw_author.replace("\x00", "").split()).strip()
    author = cleaned_author if cleaned_author else "Unknown Author"

    cover_image: bytes | None = None
    try:
        cover_image = render_pdf_page_png(path, 0, scale=0.5)
    except Exception:
        cover_image = None

    metadata = DocumentMetadata(
        title=title,
        author=author,
        language="en",
        format=DocumentFormat.PDF,
        file_path=path,
        page_count=page_count,
        chapter_count=page_count,
        cover_image=cover_image,
    )

    # Extract hierarchical PDF outlines/bookmarks if available.
    outline_entries: list[TocEntry] = []
    try:
        raw_outline = reader.outline
        if isinstance(raw_outline, list) and raw_outline:
            outline_entries = _extract_outline_entries(reader, raw_outline, page_count, level=0)
    except Exception:
        outline_entries = []

    first_bookmark_by_page = _collect_first_bookmark_per_page(outline_entries)
    if outline_entries:
        toc = outline_entries
    else:
        toc = [
            TocEntry(title=f"Page {page_idx + 1}", section_index=page_idx, level=0)
            for page_idx in range(page_count)
        ]

    pages: dict[int, tuple[str, tuple[str, str] | None]] = {}
    pdfium_doc: pypdfium2.PdfDocument | None = None
    pdfium_open_attempted = False

    try:
        for page_idx in range(page_count):
            raw_text = ""
            try:
                raw_text = reader.pages[page_idx].extract_text() or ""
            except Exception:
                raw_text = ""

            need_text = not raw_text.strip()
            need_margins = page_count > 1
            margins = None
            if need_text or need_margins:
                with _PDFIUM_LOCK:
                    if not pdfium_open_attempted:
                        pdfium_open_attempted = True
                        try:
                            pdfium_doc = pypdfium2.PdfDocument(str(path))
                        except Exception:
                            pdfium_doc = None
                    if pdfium_doc is not None and page_idx < len(pdfium_doc):
                        fallback, margins = _extract_pdfium_page(
                            pdfium_doc, page_idx, need_text=need_text, need_margins=need_margins,
                        )
                        if need_text:
                            raw_text = fallback
            pages[page_idx] = raw_text, margins
    finally:
        if pdfium_doc is not None:
            with _PDFIUM_LOCK:
                pdfium_doc.close()

    sections = []
    previous_speech_indices = {}
    cleaned_pages = _remove_running_margins(pages) if page_count > 1 else {0: pages[0][0]}
    for page_idx, raw_text in cleaned_pages.items():
        section_title = f"Page {page_idx + 1}"
        if bookmark_title := first_bookmark_by_page.get(page_idx):
            section_title += f" — {bookmark_title}"
        blocks = normalize_pdf_page_text(raw_text)
        paragraphs, chunks = build_paragraphs_and_chunks(blocks, max_chars=max_chars)
        original_text, _ = pages[page_idx]
        if raw_text != original_text and chunks:
            _, previous = build_paragraphs_and_chunks(normalize_pdf_page_text(original_text), max_chars=max_chars)
            previous_speech_indices[page_idx] = _previous_speech_indices(
                [chunk.text for chunk in previous], [chunk.text for chunk in chunks],
            )
        sections.append(DocumentSection(
            index=page_idx,
            title=section_title,
            page_number=page_idx + 1,
            paragraphs=paragraphs,
            chunks=chunks,
            needs_ocr=not chunks,
        ))

    return ParsedDocument(
        metadata=metadata,
        sections=sections,
        toc=toc,
        previous_speech_indices=previous_speech_indices,
    )


def _recognize_pdf_page(file_path: str | Path, page_index: int, scale: float, max_chars: int) -> str:
    png_bytes = render_pdf_page_png(file_path, page_index, scale=scale)

    ocr_fn = (
        ocr_image_bytes
        if ocr_image_bytes is not _ORIG_OCR_IMAGE_BYTES
        else firecrawl_ocr.ocr_image_bytes
    )
    result = ocr_fn(png_bytes, max_chunk_chars=max_chars)

    if not result.get("success"):
        raise DocumentParseError(result.get("message") or "Local OCR failed.")
    return str(result.get("text") or "").strip()


def ocr_pdf_page_section(
    file_path: str | Path,
    section: DocumentSection,
    *,
    scale: float = 2.0,
    max_chars: int = DEFAULT_MAX_CHARS,
    page_count: int = 1,
    recognized_pages: dict[int, str] | None = None,
) -> DocumentSection:
    """OCR the current page, comparing nearby OCR text for recurring headers and footers."""
    page_index = (section.page_number - 1) if section.page_number is not None else section.index
    cache = recognized_pages if recognized_pages is not None else {}

    def recognize(index: int) -> str:
        if index not in cache:
            cache[index] = _recognize_pdf_page(file_path, index, scale, max_chars)
        return cache[index]

    ocr_text = recognize(page_index)
    if page_count > 1 and _margin_candidates(ocr_text.splitlines(), None):
        # One consecutive and one facing page cover both ordinary and alternating running heads.
        pages = {page_index: (ocr_text, None)}
        for distance in (1, 2):
            neighbors = [index for index in (page_index + distance, page_index - distance) if 0 <= index < page_count]
            if not neighbors:
                continue
            for index in neighbors:
                if index in cache:
                    pages[index] = cache[index], None
            if not any(index in pages for index in neighbors):
                try:
                    pages[neighbors[0]] = recognize(neighbors[0]), None
                except DocumentParseError:
                    # A comparison page is optional; report OCR errors only for the requested page.
                    pass
        ocr_text = _remove_running_margins(pages)[page_index]

    blocks = normalize_pdf_page_text(ocr_text)
    if blocks:
        section.paragraphs, section.chunks = build_paragraphs_and_chunks(
            blocks,
            max_chars=max_chars,
            is_ocr=True,
        )

    section.ocr_applied = True
    section.needs_ocr = len(section.chunks) == 0
    return section


__all__ = [
    "normalize_pdf_page_text",
    "ocr_pdf_page_section",
    "parse_pdf",
    "render_pdf_page_png",
]
