"""Shared data models and speech-chunk builders for the Desktop EPUB & PDF Reader."""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Literal

from app.text_chunker import DEFAULT_MAX_CHARS, chunk_text_strings, clean_text_for_speech


class DocumentFormat(str, Enum):
    """Supported standalone ebook/document file formats."""

    EPUB = "epub"
    PDF = "pdf"


BlockKind = Literal["heading", "paragraph", "quote", "list_item", "caption", "ocr"]


@dataclass(slots=True)
class SpeechChunk:
    """A single sentence-bounded TTS synthesis unit mapped back to its paragraph."""

    chunk_index: int
    text: str
    paragraph_index: int
    is_heading: bool = False
    is_ocr: bool = False


@dataclass(slots=True)
class ParagraphBlock:
    """A visual paragraph, heading, quote, or OCR block within a section."""

    index: int
    text: str
    kind: BlockKind = "paragraph"
    heading_level: int = 0
    chunk_indices: list[int] = field(default_factory=list)


@dataclass(slots=True)
class EmbeddedImage:
    """An image or figure extracted from an EPUB chapter or PDF page."""

    index: int
    name: str
    alt: str = ""
    media_type: str = "image/png"
    data: bytes | None = None
    ocr_text: str | None = None


@dataclass(slots=True)
class TocEntry:
    """A hierarchical Table of Contents / PDF Outline entry."""

    title: str
    section_index: int
    level: int = 0
    children: list[TocEntry] = field(default_factory=list)


@dataclass(slots=True)
class DocumentSection:
    """One logical unit of a document: an EPUB chapter or a PDF page."""

    index: int
    title: str
    page_number: int | None = None
    paragraphs: list[ParagraphBlock] = field(default_factory=list)
    chunks: list[SpeechChunk] = field(default_factory=list)
    images: list[EmbeddedImage] = field(default_factory=list)
    needs_ocr: bool = False
    ocr_applied: bool = False
    # Lazy lowercase full-text search index (excluded from init/repr/equality).
    _search_cache_len: int = field(default=-1, init=False, repr=False, compare=False)
    _search_cache_first: SpeechChunk | None = field(default=None, init=False, repr=False, compare=False)
    _search_cache_last: SpeechChunk | None = field(default=None, init=False, repr=False, compare=False)
    _search_section_lower: str = field(default="", init=False, repr=False, compare=False)
    _search_chunks_lower: tuple[str, ...] = field(default=(), init=False, repr=False, compare=False)

    def invalidate_search_cache(self) -> None:
        """Invalidate cached lowercase search strings after OCR or chunk mutation."""
        self._search_cache_len = -1
        self._search_cache_first = None
        self._search_cache_last = None
        self._search_section_lower = ""
        self._search_chunks_lower = ()

    def get_lower_search_index(self) -> tuple[str, tuple[str, ...]]:
        """Return `(joined_section_lower, per_chunk_lower)` built lazily and auto-validated."""
        chunks = self.chunks
        n = len(chunks)
        first = chunks[0] if n else None
        last = chunks[-1] if n else None
        if (
            n != self._search_cache_len
            or first is not self._search_cache_first
            or last is not self._search_cache_last
        ):
            lower_chunks = tuple(c.text.lower() for c in chunks)
            # NUL separator prevents false multi-word matches across chunk boundaries while
            # allowing a single C-level substring skip per non-matching section.
            self._search_section_lower = "\x00".join(lower_chunks)
            self._search_chunks_lower = lower_chunks
            self._search_cache_len = n
            self._search_cache_first = first
            self._search_cache_last = last
        return self._search_section_lower, self._search_chunks_lower

    @property
    def plain_text(self) -> str:
        return "\n\n".join(p.text for p in self.paragraphs if p.text.strip())

    @property
    def total_chunks(self) -> int:
        return len(self.chunks)

    @property
    def char_count(self) -> int:
        return sum(len(c.text) for c in self.chunks)


@dataclass(slots=True)
class DocumentMetadata:
    """Book or PDF document metadata."""

    title: str
    format: DocumentFormat
    file_path: Path
    author: str = "Unknown Author"
    language: str = "en"
    page_count: int | None = None
    chapter_count: int = 0
    cover_image: bytes | None = None
    publisher: str = ""
    description: str = ""


@dataclass(slots=True)
class SearchHit:
    """A full-text search result pointing to an exact section and speech chunk."""

    section_index: int
    section_title: str
    chunk_index: int
    snippet: str


@dataclass(slots=True)
class BookmarkEntry:
    """A saved user bookmark inside a document."""

    section_index: int
    chunk_index: int
    label: str
    created_iso: str = ""


@dataclass(slots=True)
class LibraryEntry:
    """Persistent recent-document entry and reading resume position."""

    file_path: str
    title: str
    author: str
    format: str
    last_section_index: int = 0
    last_chunk_index: int = 0
    total_sections: int = 0
    voice: str = "Easton"
    speed: float = 1.0
    last_opened_iso: str = ""
    bookmarks: list[BookmarkEntry] = field(default_factory=list)
    speech_index_version: int = 0


@dataclass(slots=True)
class ParsedDocument:
    """Complete parsed representation of an EPUB or PDF file."""

    metadata: DocumentMetadata
    sections: list[DocumentSection]
    toc: list[TocEntry] = field(default_factory=list)
    previous_speech_indices: Mapping[int, dict[int, int]] = field(default_factory=dict)

    @property
    def total_sections(self) -> int:
        return len(self.sections)

    @property
    def total_chunks(self) -> int:
        return sum(len(s.chunks) for s in self.sections)

    def search(self, query: str, *, case_sensitive: bool = False, max_hits: int = 200) -> list[SearchHit]:
        """Search all speech chunks across the document and return matching hits."""
        needle = query.strip()
        if not needle:
            return []
        needle_len = len(needle)

        hits: list[SearchHit] = []
        if not case_sensitive:
            needle_cmp = needle.lower()
            for section in self.sections:
                if not section.chunks:
                    continue
                section_lower, chunks_lower = section.get_lower_search_index()
                # Fast C-level section skip avoids iterating chunks on non-matching pages/chapters.
                if needle_cmp not in section_lower:
                    continue
                for chunk, haystack in zip(section.chunks, chunks_lower):
                    pos = haystack.find(needle_cmp)
                    if pos != -1:
                        text = chunk.text
                        start = max(0, pos - 40)
                        end = min(len(text), pos + needle_len + 60)
                        prefix = "…" if start > 0 else ""
                        suffix = "…" if end < len(text) else ""
                        snippet = f"{prefix}{text[start:end].strip()}{suffix}"
                        hits.append(
                            SearchHit(
                                section_index=section.index,
                                section_title=section.title,
                                chunk_index=chunk.chunk_index,
                                snippet=snippet,
                            )
                        )
                        if len(hits) >= max_hits:
                            return hits
            return hits

        for section in self.sections:
            for chunk in section.chunks:
                text = chunk.text
                pos = text.find(needle)
                if pos != -1:
                    start = max(0, pos - 40)
                    end = min(len(text), pos + needle_len + 60)
                    prefix = "…" if start > 0 else ""
                    suffix = "…" if end < len(text) else ""
                    snippet = f"{prefix}{text[start:end].strip()}{suffix}"
                    hits.append(
                        SearchHit(
                            section_index=section.index,
                            section_title=section.title,
                            chunk_index=chunk.chunk_index,
                            snippet=snippet,
                        )
                    )
                    if len(hits) >= max_hits:
                        return hits
        return hits


def build_paragraphs_and_chunks(
    raw_blocks: list[tuple[BlockKind, int, str]],
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
    is_ocr: bool = False,
) -> tuple[list[ParagraphBlock], list[SpeechChunk]]:
    """Convert raw text blocks into linked ParagraphBlocks and sentence-bounded SpeechChunks.

    Args:
        raw_blocks: Sequence of ``(kind, heading_level, raw_text)`` tuples.
        max_chars: Maximum character length per TTS speech chunk.
        is_ocr: Mark generated chunks as OCR-derived.

    Returns:
        ``(paragraphs, chunks)`` with bidirectional index links.
    """
    paragraphs: list[ParagraphBlock] = []
    chunks: list[SpeechChunk] = []

    for kind, heading_level, raw_text in raw_blocks:
        if not raw_text:
            continue

        # Fast path when upstream PDF/EPUB normalizers already collapsed whitespace.
        if (
            raw_text.isascii()
            and "  " not in raw_text
            and "\n" not in raw_text
            and "\r" not in raw_text
            and "\t" not in raw_text
            and "\x0b" not in raw_text
            and "\x0c" not in raw_text
        ):
            display_text = raw_text.strip()
        else:
            display_text = " ".join(raw_text.split())
        if not display_text:
            continue

        raw_chunk_texts = chunk_text_strings(
            display_text,
            max_chars=max_chars,
            pack_sentences=False,
        )
        if not raw_chunk_texts:
            cleaned = clean_text_for_speech(display_text, include_image_alts=False)
            if not cleaned:
                continue
            raw_chunk_texts = [cleaned]

        para_idx = len(paragraphs)
        is_heading = kind == "heading"
        chunk_is_ocr = is_ocr or kind == "ocr"

        valid_texts = [t for t in (item_text.strip() for item_text in raw_chunk_texts) if t]
        if not valid_texts:
            continue

        base_idx = len(chunks)
        chunks.extend(
            SpeechChunk(
                chunk_index=base_idx + offset,
                text=chunk_text,
                paragraph_index=para_idx,
                is_heading=is_heading,
                is_ocr=chunk_is_ocr,
            )
            for offset, chunk_text in enumerate(valid_texts)
        )
        para_chunk_indices = list(range(base_idx, base_idx + len(valid_texts)))

        paragraphs.append(
            ParagraphBlock(
                index=para_idx,
                text=display_text,
                kind=kind,
                heading_level=heading_level if is_heading else 0,
                chunk_indices=para_chunk_indices,
            )
        )

    return paragraphs, chunks
