"""Comprehensive offline unit tests for desktop_reader.parsers.pdf_parser."""

from __future__ import annotations

import io
import json
from pathlib import Path
from typing import Any

import pypdf
import pytest
from PIL import Image
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

from app import firecrawl_ocr
from desktop_reader.models import DocumentFormat, DocumentSection
from desktop_reader.parsers import DocumentParseError, open_document
from desktop_reader.parsers.pdf_parser import (
    normalize_pdf_page_text,
    ocr_pdf_page_section,
    parse_pdf,
    render_pdf_page_png,
)


def _escape_pdf_literal(text: str) -> str:
    """Escape parentheses and backslashes for raw PDF string literals."""
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def _add_text_page(
    writer: pypdf.PdfWriter,
    lines: list[tuple[int, int, int, str]],
    *,
    width: int = 612,
    height: int = 792,
) -> Any:
    """Add a page with raw PDF BT/ET text operators at (dx, dy, font_size, text)."""
    page = writer.add_blank_page(width=width, height=height)
    font = DictionaryObject(
        {
            NameObject("/Type"): NameObject("/Font"),
            NameObject("/Subtype"): NameObject("/Type1"),
            NameObject("/BaseFont"): NameObject("/Helvetica"),
        }
    )
    font_ref = writer._add_object(font)
    page[NameObject("/Resources")] = DictionaryObject(
        {
            NameObject("/Font"): DictionaryObject({NameObject("/F1"): font_ref}),
        }
    )

    ops = ["BT"]
    for dx, dy, font_size, text in lines:
        escaped = _escape_pdf_literal(text)
        ops.append(f"/F1 {font_size} Tf")
        ops.append(f"{dx} {dy} Td ({escaped}) Tj")
    ops.append("ET")

    stream = DecodedStreamObject()
    stream.set_data("\n".join(ops).encode("latin-1"))
    page[NameObject("/Contents")] = writer._add_object(stream)
    return page


def _build_sample_multipage_pdf(pdf_path: Path) -> Path:
    """Create a 3-page PDF with real text streams, hyphenation, page numbers, metadata, and nested outlines."""
    writer = pypdf.PdfWriter()

    # Page 1: header page number, numbered heading, hyphenated wrap, bullet items.
    _add_text_page(
        writer,
        [
            (290, 760, 10, "- 1 -"),
            (-218, -40, 16, "1. Introduction to Offline Reading"),
            (0, -26, 12, "This desktop application delivers extraordi-"),
            (0, -16, 12, "nary neural speech synthesis across local PDF"),
            (0, -16, 12, "documents without cloud latency."),
            (0, -26, 14, "Key Highlights"),
            (0, -20, 12, "- Zero cloud dependency during playback."),
            (0, -16, 12, "* Sentence-accurate synchronization."),
        ],
    )

    # Page 2: prose paragraphs with hyphenated line break and footer "Page 2 of 3".
    _add_text_page(
        writer,
        [
            (72, 720, 14, "1.1 System Architecture"),
            (0, -24, 12, "The parser performs automatic transforma-"),
            (0, -16, 12, "tion of fragmented PDF lines into clean prose"),
            (0, -16, 12, "spanning 42 distinct phonetic units."),
            (0, -580, 10, "Page 2 of 3"),
        ],
    )

    # Page 3: no bookmark pointing here, bare numeric footer "3".
    _add_text_page(
        writer,
        [
            (72, 720, 14, "Conclusion"),
            (0, -24, 12, "Offline accessibility remains reliable everywhere."),
            (220, -600, 10, "3"),
        ],
    )

    writer.add_metadata(
        {
            "/Title": "Offline Reader Architecture Guide",
            "/Author": "Ada Lovelace",
        }
    )

    ch1 = writer.add_outline_item(title="Chapter 1: Foundations", page_number=0)
    sec1_1 = writer.add_outline_item(
        title="Section 1.1: System Architecture",
        page_number=1,
        parent=ch1,
    )
    writer.add_outline_item(
        title="Deep Dive: Text Reflow",
        page_number=1,
        parent=sec1_1,
    )

    with pdf_path.open("wb") as fh:
        writer.write(fh)
    return pdf_path


def test_parse_multipage_pdf_metadata_outlines_and_reflow(tmp_path: Path) -> None:
    pdf_path = _build_sample_multipage_pdf(tmp_path / "guide.pdf")

    doc = parse_pdf(pdf_path)

    # Metadata verification
    assert doc.metadata.title == "Offline Reader Architecture Guide"
    assert doc.metadata.author == "Ada Lovelace"
    assert doc.metadata.language == "en"
    assert doc.metadata.format == DocumentFormat.PDF
    assert doc.metadata.file_path == pdf_path.resolve()
    assert doc.metadata.page_count == 3
    assert doc.metadata.chapter_count == 3
    assert doc.metadata.cover_image is not None
    assert doc.metadata.cover_image.startswith(b"\x89PNG\r\n\x1a\n")

    with Image.open(io.BytesIO(doc.metadata.cover_image)) as cover_img:
        # 612x792 rendered at thumbnail scale=0.5 -> 306x396
        assert cover_img.size == (306, 396)

    # Hierarchical TOC / Outlines verification
    assert len(doc.toc) == 1
    top_entry = doc.toc[0]
    assert top_entry.title == "Chapter 1: Foundations"
    assert top_entry.section_index == 0
    assert top_entry.level == 0
    assert len(top_entry.children) == 1

    child_entry = top_entry.children[0]
    assert child_entry.title == "Section 1.1: System Architecture"
    assert child_entry.section_index == 1
    assert child_entry.level == 1
    assert len(child_entry.children) == 1

    grandchild_entry = child_entry.children[0]
    assert grandchild_entry.title == "Deep Dive: Text Reflow"
    assert grandchild_entry.section_index == 1
    assert grandchild_entry.level == 2

    # Per-page sections, bookmark titles, de-hyphenation, and page-number stripping
    assert doc.total_sections == 3
    sec0, sec1, sec2 = doc.sections

    assert sec0.index == 0
    assert sec0.page_number == 1
    assert sec0.title == "Page 1 — Chapter 1: Foundations"
    assert sec0.needs_ocr is False
    assert sec0.ocr_applied is False
    assert "extraordinary neural speech synthesis" in sec0.plain_text
    assert "extraordi-" not in sec0.plain_text
    assert "- 1 -" not in sec0.plain_text

    para_kinds_0 = [p.kind for p in sec0.paragraphs]
    assert "heading" in para_kinds_0
    assert para_kinds_0.count("list_item") == 2
    assert any(c.is_heading for c in sec0.chunks)

    # Page 2 has two bookmarks pointing to page_idx=1; first bookmark title must win.
    assert sec1.index == 1
    assert sec1.page_number == 2
    assert sec1.title == "Page 2 — Section 1.1: System Architecture"
    assert sec1.needs_ocr is False
    assert "automatic transformation of fragmented PDF lines" in sec1.plain_text
    assert "42 distinct phonetic units" in sec1.plain_text
    assert "Page 2 of 3" not in sec1.plain_text

    # Page 3 has no bookmark targeting page_idx=2 -> plain "Page 3".
    assert sec2.index == 2
    assert sec2.page_number == 3
    assert sec2.title == "Page 3"
    assert sec2.needs_ocr is False
    assert "Offline accessibility remains reliable everywhere." in sec2.plain_text
    assert sec2.plain_text.strip() != "3"
    assert not any(c.text.strip() == "3" for c in sec2.chunks)

    # Search across de-hyphenated speech chunks
    hits = doc.search("extraordinary")
    assert len(hits) == 1
    assert hits[0].section_index == 0


def test_parse_pdf_fallback_metadata_and_flat_toc(tmp_path: Path) -> None:
    pdf_path = tmp_path / "my_research_paper.pdf"
    writer = pypdf.PdfWriter()
    _add_text_page(writer, [(72, 720, 12, "First page content with readable sentences.")])
    _add_text_page(writer, [(72, 720, 12, "Second page content with additional remarks.")])
    writer.add_metadata({"/Title": "Untitled", "/Author": "   "})
    with pdf_path.open("wb") as fh:
        writer.write(fh)

    doc = parse_pdf(pdf_path)

    assert doc.metadata.title == "my_research_paper"
    assert doc.metadata.author == "Unknown Author"
    assert [ (e.title, e.section_index, e.level) for e in doc.toc ] == [
        ("Page 1", 0, 0),
        ("Page 2", 1, 0),
    ]
    # Without real outline bookmarks, section titles remain "Page N" (not "Page N — Page N")
    assert [s.title for s in doc.sections] == ["Page 1", "Page 2"]


def test_running_pdf_margins_skip_alternating_heads_and_numbered_footers(tmp_path: Path) -> None:
    writer = pypdf.PdfWriter()
    for number in range(1, 6):
        header = "Research Notes" if number % 2 else "Field Guide"
        # Body text uses the same words as the running header on page 2.
        body = "Field Guide" if number == 2 else "This is the main page content."
        if number == 3:
            # A PDF may write the footer before the main text in its content stream.
            lines = [(65, 42, 9, f"Reader Press | {number}"), (0, 712, 10, header), (0, -90, 12, body)]
        else:
            lines = [(65, 754, 10, header), (0, -85, 12, body),
                     (0, -34, 12, f"Body sentence on page {number}."),
                     (0, -593, 9, f"Reader Press | {number}")]
        _add_text_page(writer, lines)
    path = tmp_path / "running-margins.pdf"
    writer.write(path)

    document = parse_pdf(path)
    assert not document.search("Research Notes")
    assert not document.search("Reader Press")
    field_guide = document.search("Field Guide")
    assert len(field_guide) == 1 and field_guide[0].section_index == 1
    assert document.sections[2].plain_text == "This is the main page content."
    assert all(section.chunks for section in document.sections)
    assert "Body sentence on page 5." in document.sections[4].plain_text


def test_repeating_body_edges_and_unique_margin_text_are_preserved(tmp_path: Path) -> None:
    writer = pypdf.PdfWriter()
    for number in range(1, 3):
        _add_text_page(writer, [(65, 674, 12, "Safety Instructions"),
                                (0, -24, 12, f"Apply the procedure for station {number}."),
                                (0, -500, 12, "End of procedure.")])
    _add_text_page(writer, [(65, 754, 10, "Unique appendix heading"),
                            (0, -90, 12, "Unique page content.")])
    path = tmp_path / "keep-body-text.pdf"
    writer.write(path)

    document = parse_pdf(path)
    assert len(document.search("Safety Instructions")) == 2
    assert len(document.search("End of procedure.")) == 2
    assert len(document.search("Unique appendix heading")) == 1


def test_existing_pdf_bookmarks_and_resume_are_remapped_once(tmp_path: Path) -> None:
    from desktop_reader.library_store import LibraryStore

    writer = pypdf.PdfWriter()
    for number in range(1, 3):
        _add_text_page(writer, [(65, 754, 10, "Research Notes"),
                                (0, -90, 12, f"Opening sentence {number}. Bookmarked sentence {number}.")])
    path = tmp_path / "existing-book.pdf"
    writer.write(path)
    library_path = tmp_path / "library.json"
    library_path.write_text(json.dumps({"entries": [{
        "file_path": str(path), "format": "pdf", "last_chunk_index": 2,
        "bookmarks": [{"section_index": 0, "chunk_index": 2, "label": "Bookmarked sentence 1."}],
    }]}), encoding="utf-8")

    document = parse_pdf(path)
    for _ in range(2):
        entry = LibraryStore(library_path).upsert_document(document, preserve_position=True)
        assert entry.last_chunk_index == entry.bookmarks[0].chunk_index == 1
        assert document.sections[0].chunks[entry.last_chunk_index].text == "Bookmarked sentence 1."


def test_normalize_pdf_page_text_blocks_dehyphenation_and_headers() -> None:
    raw = (
        "Page 12\n\n"
        "2. Experimental Setup\n\n"
        "Modern Operating Systems\n"
        "provide built-in neural recogni-\n"
        "tion for complex docu-\r\n"
        "   ments across 12 languages.\n\n"
        "• First bullet item wrapping\n"
        "  onto a second line.\n"
        "- Second bullet item.\n"
        "* Third bullet item.\n\n"
        "- 12 -\n"
    )

    blocks = normalize_pdf_page_text(raw)

    assert blocks[0] == ("heading", 2, "2. Experimental Setup")
    # "Modern Operating Systems" is followed directly by lowercase "provide ...",
    # so it must stay merged inside the paragraph rather than splitting as a false heading!
    assert blocks[1] == (
        "paragraph",
        0,
        "Modern Operating Systems provide built-in neural recognition "
        "for complex documents across 12 languages.",
    )
    assert blocks[2] == ("list_item", 0, "First bullet item wrapping onto a second line.")
    assert blocks[3] == ("list_item", 0, "Second bullet item.")
    assert blocks[4] == ("list_item", 0, "Third bullet item.")
    assert len(blocks) == 5


def test_scanned_image_pdf_needs_ocr_render_and_mocked_ocr(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    scanned_pdf = tmp_path / "scanned_scan.pdf"
    page_img_1 = Image.new("RGB", (200, 300), color=(245, 245, 240))
    page_img_2 = Image.new("RGB", (200, 300), color=(230, 235, 250))
    page_img_1.save(scanned_pdf, "PDF", save_all=True, append_images=[page_img_2])

    doc = parse_pdf(scanned_pdf)
    assert doc.metadata.page_count == 2
    assert len(doc.sections) == 2
    assert all(sec.needs_ocr is True for sec in doc.sections)
    assert all(sec.ocr_applied is False for sec in doc.sections)
    assert all(sec.chunks == [] for sec in doc.sections)

    # Verify render_pdf_page_png dimensions and valid PNG header
    png_bytes = render_pdf_page_png(scanned_pdf, 0, scale=2.0)
    assert png_bytes.startswith(b"\x89PNG\r\n\x1a\n")
    with Image.open(io.BytesIO(png_bytes)) as rendered:
        assert rendered.format == "PNG"
        assert rendered.size == (400, 600)

    captured_calls: list[tuple[bytes, int]] = []

    def _fake_ocr_image_bytes(
        image_bytes: bytes,
        *,
        max_chunk_chars: int = 280,
    ) -> dict[str, Any]:
        captured_calls.append((image_bytes, max_chunk_chars))
        return {
            "success": True,
            "available": True,
            "engine": "macos_vision",
            "text": (
                "14\n"
                "Scanned Chapter Heading\n\n"
                "This scanned paragraph contains hyphen-\n"
                "ated words recovered by offline Vision OCR."
            ),
            "lines": [],
            "chunks": [],
            "message": "Mocked OCR success",
        }

    monkeypatch.setattr(firecrawl_ocr, "ocr_image_bytes", _fake_ocr_image_bytes)

    updated_sec = ocr_pdf_page_section(scanned_pdf, doc.sections[0], scale=1.5, max_chars=200)
    assert updated_sec is doc.sections[0]
    assert len(captured_calls) == 1
    assert captured_calls[0][0].startswith(b"\x89PNG\r\n\x1a\n")
    assert captured_calls[0][1] == 200

    assert updated_sec.ocr_applied is True
    assert updated_sec.needs_ocr is False
    assert len(updated_sec.paragraphs) == 2
    assert updated_sec.paragraphs[0].kind == "heading"
    assert updated_sec.paragraphs[0].text == "Scanned Chapter Heading"
    assert "hyphenated words recovered by offline Vision OCR." in updated_sec.plain_text
    assert len(updated_sec.chunks) >= 2
    assert all(chunk.is_ocr is True for chunk in updated_sec.chunks)

    # Page 2 remains un-OCR'd until requested; verify empty OCR response keeps needs_ocr=True.
    monkeypatch.setattr(
        firecrawl_ocr,
        "ocr_image_bytes",
        lambda image_bytes, *, max_chunk_chars=280: {
            "success": True,
            "available": True,
            "engine": "macos_vision",
            "text": "   ",
            "lines": [],
            "chunks": [],
            "message": "No text",
        },
    )
    blank_sec = DocumentSection(index=1, title="Page 2", page_number=None, needs_ocr=True)
    ocr_pdf_page_section(scanned_pdf, blank_sec, scale=1.0)
    assert blank_sec.ocr_applied is True
    assert blank_sec.needs_ocr is True
    assert blank_sec.chunks == []


def test_worker_ocr_compares_nearby_pages_and_reuses_recognized_text(tmp_path, monkeypatch) -> None:
    from desktop_reader.library_store import LibraryStore
    from desktop_reader.parsers import pdf_parser
    from desktop_reader.worker import DocumentService

    path = tmp_path / "scan.pdf"
    image = Image.new("RGB", (200, 300), "white")
    image.save(path, "PDF", save_all=True, append_images=[image, image])
    recognized = []

    def recognize(_path, index, _scale, _max_chars):
        recognized.append(index)
        title = "Scanned Field Notes" if index % 2 == 0 else "Alternate Header"
        return f"{title}\nPage-specific body for scan {index}.\nArchive Copy | Page {index + 1}"

    monkeypatch.setattr(pdf_parser, "_recognize_pdf_page", recognize)
    worker = DocumentService(LibraryStore(tmp_path / "library.json"))
    worker.execute("open", {"path": str(path), "document": 1})
    first = worker.execute("ocr", {"document": 1, "section": 0})["section"]
    assert [chunk["text"] for chunk in first["chunks"]] == ["Page-specific body for scan 0."]
    assert recognized == [0, 1, 2]

    last = worker.execute("ocr", {"document": 1, "section": 2})["section"]
    assert [chunk["text"] for chunk in last["chunks"]] == ["Page-specific body for scan 2."]
    assert recognized == [0, 1, 2]


def test_pdfium_fallback_when_pypdf_yields_empty_text(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    pdf_path = tmp_path / "fallback.pdf"
    writer = pypdf.PdfWriter()
    _add_text_page(
        writer,
        [
            (72, 720, 12, "Fallback extraction recovers hyphen-"),
            (0, -16, 12, "ated text through pypdfium2 cleanly."),
        ],
    )
    with pdf_path.open("wb") as fh:
        writer.write(fh)

    # Simulate pypdf failing to decode a font encoding / returning empty text on the page.
    monkeypatch.setattr(pypdf.PageObject, "extract_text", lambda self, *a, **kw: "")

    doc = parse_pdf(pdf_path)
    assert len(doc.sections) == 1
    assert doc.sections[0].needs_ocr is False
    assert "Fallback extraction recovers hyphenated text through pypdfium2 cleanly." in (
        doc.sections[0].plain_text
    )


def test_error_handling_and_open_document_integration(tmp_path: Path) -> None:
    # 1. Missing PDF file
    missing = tmp_path / "does_not_exist.pdf"
    with pytest.raises(DocumentParseError):
        parse_pdf(missing)
    with pytest.raises(DocumentParseError):
        render_pdf_page_png(missing, 0)

    # 2. Empty PDF file
    empty_pdf = tmp_path / "empty.pdf"
    empty_pdf.write_bytes(b"")
    with pytest.raises(DocumentParseError):
        parse_pdf(empty_pdf)
    with pytest.raises(DocumentParseError):
        render_pdf_page_png(empty_pdf, 0)

    # 3. Corrupt PDF payload
    corrupt_pdf = tmp_path / "corrupt.pdf"
    corrupt_pdf.write_bytes(b"%PDF-1.7\nTHIS_IS_CORRUPT_GARBAGE_STREAM")
    with pytest.raises(DocumentParseError):
        parse_pdf(corrupt_pdf)
    with pytest.raises(DocumentParseError):
        render_pdf_page_png(corrupt_pdf, 0)
    with pytest.raises(DocumentParseError):
        open_document(corrupt_pdf)

    # 4. Encrypted password-protected PDF
    encrypted_pdf = tmp_path / "locked.pdf"
    enc_writer = pypdf.PdfWriter()
    enc_writer.add_blank_page(width=200, height=200)
    enc_writer.encrypt(user_password="top-secret-password", owner_password="owner-password")
    with encrypted_pdf.open("wb") as fh:
        enc_writer.write(fh)
    with pytest.raises(DocumentParseError):
        parse_pdf(encrypted_pdf)

    # 5. Out-of-range page_index on valid PDF + open_document() integration
    valid_pdf = _build_sample_multipage_pdf(tmp_path / "valid_integration.pdf")
    with pytest.raises(IndexError):
        render_pdf_page_png(valid_pdf, 3)
    with pytest.raises(IndexError):
        render_pdf_page_png(valid_pdf, -1)

    parsed = open_document(valid_pdf, max_chars=160)
    assert parsed.metadata.format == DocumentFormat.PDF
    assert parsed.metadata.title == "Offline Reader Architecture Guide"
    assert parsed.total_sections == 3
    assert parsed.total_chunks >= 4
    assert all(len(c.text) <= 160 for s in parsed.sections for c in s.chunks)


def test_lazy_speech_index_map_defers_computation_and_render_cache_invalidates_on_edit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from desktop_reader.parsers import pdf_parser

    # 1. Margin-trimmed PDF creates `_LazySpeechIndexMap` without eagerly computing diffs.
    writer = pypdf.PdfWriter()
    for page_no in (1, 2):
        _add_text_page(
            writer,
            [
                (65, 754, 10, "Recurring Header"),
                (0, -90, 12, f"Body sentence A on page {page_no}. Body sentence B on page {page_no}."),
            ],
        )
    margin_pdf = tmp_path / "lazy_remap.pdf"
    writer.write(margin_pdf)

    doc = parse_pdf(margin_pdf)
    remap = doc.previous_speech_indices
    assert isinstance(remap, pdf_parser._LazySpeechIndexMap)
    assert len(remap) == 2
    assert 0 in remap
    assert remap._resolved == {}  # Not computed during `parse_pdf`!

    page0_map = remap.get(0)
    assert page0_map == {0: 0, 1: 0, 2: 1}
    assert 0 in remap._resolved and 1 not in remap._resolved

    # 2. Cached `pypdfium2.PdfDocument` render handle reuses open handle on unchanged PDF
    # and invalidates immediately when the file is edited on disk.
    render_pdf = tmp_path / "cached_render.pdf"
    w1 = pypdf.PdfWriter()
    w1.add_blank_page(width=200, height=300)
    w1.write(render_pdf)

    orig_pdf_doc = pdf_parser.pypdfium2.PdfDocument
    opens = 0

    def tracked_pdf_doc(*args, **kwargs):
        nonlocal opens
        opens += 1
        return orig_pdf_doc(*args, **kwargs)

    with pdf_parser._PDFIUM_LOCK:
        pdf_parser._close_cached_pdfium_unlocked()
    monkeypatch.setattr(pdf_parser.pypdfium2, "PdfDocument", tracked_pdf_doc)

    png1 = render_pdf_page_png(render_pdf, 0, scale=1.0)
    png2 = render_pdf_page_png(render_pdf, 0, scale=1.5)
    assert opens == 1  # Second render reused the cached PDFium document handle!
    with Image.open(io.BytesIO(png1)) as im1, Image.open(io.BytesIO(png2)) as im2:
        assert im1.size == (200, 300)
        assert im2.size == (300, 450)

    # Overwrite the PDF on disk with different page dimensions and page count.
    w2 = pypdf.PdfWriter()
    w2.add_blank_page(width=320, height=240)
    w2.add_blank_page(width=320, height=240)
    w2.write(render_pdf)

    png_edited = render_pdf_page_png(render_pdf, 1, scale=1.0)
    assert opens == 2  # File stat change invalidated the old handle and opened the edited PDF!
    with Image.open(io.BytesIO(png_edited)) as im_ed:
        assert im_ed.size == (320, 240)


def test_remove_running_margins_strips_ascii_headers_with_embedded_nul_bytes_and_ascii_whitespace() -> None:
    from desktop_reader.parsers.pdf_parser import _margin_candidates, _remove_running_margins

    pages_with_regions = {
        0: (
            "Research\x00 Notes\nFirst page body sentence.\nReader\x00 Press | 1",
            ("Research\x00 Notes", "Reader\x00 Press | 1"),
        ),
        1: (
            "Research \x00 Notes\nSecond page body sentence.\nReader \x00 Press | 2",
            ("Research \x00 Notes", "Reader \x00 Press | 2"),
        ),
        2: (
            "R\x00e\x00s\x00e\x00a\x00r\x00c\x00h\x00 Notes\nThird page body sentence.\nReader Press\x00 | 3",
            ("R\x00e\x00s\x00e\x00a\x00r\x00c\x00h\x00 Notes", "Reader Press\x00 | 3"),
        ),
    }
    cleaned = _remove_running_margins(pages_with_regions)
    assert cleaned == {
        0: "First page body sentence.",
        1: "Second page body sentence.",
        2: "Third page body sentence.",
    }

    # Direct `_margin_candidates` check with embedded NULs and ASCII vertical-tab / form-feed / CR whitespace.
    cands = _margin_candidates(
        ["Research\x00\x0bNotes", "Main body paragraph.", "Reader\x0cPress\r | 9"],
        ("Research Notes", "Reader Press | 9"),
    )
    assert cands == {(0, "research notes"): 0, (1, "reader press"): 2}
