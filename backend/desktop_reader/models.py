"""Shared data models and speech-chunk builders for the Desktop EPUB & PDF Reader."""

from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Literal

from app.text_chunker import DEFAULT_MAX_CHARS, chunk_text_for_speech, clean_text_for_speech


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
    previous_speech_indices: dict[int, dict[int, int]] = field(default_factory=dict)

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
        if not case_sensitive:
            needle_cmp = needle.lower()
        else:
            needle_cmp = needle

        hits: list[SearchHit] = []
        for section in self.sections:
            for chunk in section.chunks:
                haystack = chunk.text if case_sensitive else chunk.text.lower()
                pos = haystack.find(needle_cmp)
                if pos != -1:
                    start = max(0, pos - 40)
                    end = min(len(chunk.text), pos + len(needle) + 60)
                    prefix = "…" if start > 0 else ""
                    suffix = "…" if end < len(chunk.text) else ""
                    snippet = f"{prefix}{chunk.text[start:end].strip()}{suffix}"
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
        if not raw_text or not raw_text.strip():
            continue

        display_text = " ".join(raw_text.split()).strip()
        if not display_text:
            continue

        raw_chunk_dicts = chunk_text_for_speech(
            display_text,
            max_chars=max_chars,
            pack_sentences=False,
        )
        if not raw_chunk_dicts:
            cleaned = clean_text_for_speech(display_text, include_image_alts=False)
            if not cleaned:
                continue
            raw_chunk_dicts = [{"index": 0, "text": cleaned}]

        para_idx = len(paragraphs)
        para_chunk_indices: list[int] = []
        is_heading = kind == "heading"

        for item in raw_chunk_dicts:
            chunk_text = str(item["text"]).strip()
            if not chunk_text:
                continue
            c_idx = len(chunks)
            chunks.append(
                SpeechChunk(
                    chunk_index=c_idx,
                    text=chunk_text,
                    paragraph_index=para_idx,
                    is_heading=is_heading,
                    is_ocr=is_ocr or kind == "ocr",
                )
            )
            para_chunk_indices.append(c_idx)

        if not para_chunk_indices:
            continue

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
