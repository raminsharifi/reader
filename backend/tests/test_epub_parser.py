"""Exercise EPUB 2/3 parsing and the desktop reading workflow."""

from __future__ import annotations

import io
import zipfile
from pathlib import Path

import pytest
from PIL import Image

from app import firecrawl_ocr
from desktop_reader.models import DocumentFormat
from desktop_reader.parsers import DocumentParseError, open_document
from desktop_reader.parsers.epub_parser import ocr_epub_section_images


def _write_epub(path: Path, version: int) -> bytes:
    container = """<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
      <rootfiles><rootfile full-path="OPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>"""
    if version == 3:
        navigation = """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <head><title>Contents</title></head><body><nav epub:type="toc"><ol>
            <li><a href="text/one.xhtml">Chapter One</a><ol>
              <li><a href="text/two.xhtml#end">Chapter Two</a></li>
            </ol></li>
          </ol></nav></body></html>"""
        nav_item = '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
        nav_path, spine_attrs, cover_props = "nav.xhtml", "", ' properties="cover-image"'
    else:
        navigation = """<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head><meta name="dtb:uid" content="urn:reader:test"/></head><docTitle><text>Test Book</text></docTitle>
          <navMap><navPoint id="one" playOrder="1"><navLabel><text>Chapter One</text></navLabel>
            <content src="text/one.xhtml"/><navPoint id="two" playOrder="2">
              <navLabel><text>Chapter Two</text></navLabel><content src="text/two.xhtml#end"/>
            </navPoint></navPoint></navMap></ncx>"""
        nav_item = '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
        nav_path, spine_attrs, cover_props = "toc.ncx", ' toc="ncx"', ""

    package = f"""<package xmlns="http://www.idpf.org/2007/opf" version="{version}.0" unique-identifier="uid">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">urn:reader:test</dc:identifier><dc:title>Test Book</dc:title>
        <dc:creator>Ada Lovelace</dc:creator><dc:language>en-GB</dc:language>
        <dc:publisher>Test Press</dc:publisher><meta name="cover" content="cover"/>
      </metadata>
      <manifest>{nav_item}
        <item id="two" href="text/two.xhtml" media-type="application/xhtml+xml"/>
        <item id="one" href="text/one.xhtml" media-type="application/xhtml+xml"/>
        <item id="cover" href="images/cover.png" media-type="image/png"{cover_props}/>
        <item id="figure" href="images/figure.png" media-type="image/png"/>
      </manifest>
      <spine{spine_attrs}><itemref idref="one"/><itemref idref="two"/></spine>
    </package>"""
    chapter = '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Test</title></head><body>{}</body></html>'
    first = chapter.format(
        '<h1>Opening</h1><p>First sentence. Second sentence.</p>'
        '<div hidden="hidden">Hidden narration.</div>'
        '<img src="../images/figure.png" alt=""/>'
    )
    second = chapter.format('<h1 id="end">Closing</h1><p>Another sentence. The final passage.</p>')
    image = io.BytesIO()
    Image.new("RGB", (10, 12), "white").save(image, format="PNG")
    image_bytes = image.getvalue()
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("mimetype", "application/epub+zip")
        archive.writestr("META-INF/container.xml", container)
        archive.writestr("OPS/content.opf", package)
        archive.writestr(f"OPS/{nav_path}", navigation)
        archive.writestr("OPS/text/one.xhtml", first)
        archive.writestr("OPS/text/two.xhtml", second)
        archive.writestr("OPS/images/cover.png", image_bytes)
        archive.writestr("OPS/images/figure.png", image_bytes)
    return image_bytes


@pytest.mark.parametrize("version", [2, 3])
def test_epub_metadata_spine_navigation_and_sentences(tmp_path, version):
    path = tmp_path / "test.epub"
    cover = _write_epub(path, version)
    document = open_document(path)

    assert document.metadata.format == DocumentFormat.EPUB
    assert document.metadata.title == "Test Book"
    assert document.metadata.author == "Ada Lovelace"
    assert document.metadata.language == "en-GB"
    assert document.metadata.publisher == "Test Press"
    assert document.metadata.cover_image == cover
    assert [section.title for section in document.sections] == ["Chapter One", "Chapter Two"]
    assert document.toc[0].children[0].section_index == 1
    assert [chunk.text for chunk in document.sections[0].chunks] == [
        "Opening", "First sentence.", "Second sentence.",
    ]
    assert document.sections[0].needs_ocr
    assert document.sections[0].images[0].data == cover


def test_epub_image_ocr_adds_sentences_once(tmp_path, monkeypatch):
    path = tmp_path / "test.epub"
    cover = _write_epub(path, 3)
    section = open_document(path).sections[0]

    def recognize(image_bytes, *, max_chunk_chars):
        assert image_bytes == cover
        return {"success": True, "text": "Figure label. Figure annotation."}

    monkeypatch.setattr(firecrawl_ocr, "ocr_image_bytes", recognize)
    ocr_epub_section_images(section)
    ocr_epub_section_images(section)
    assert section.ocr_applied and not section.needs_ocr
    assert [chunk.text for chunk in section.chunks if chunk.is_ocr] == [
        "Figure label.", "Figure annotation.",
    ]
    assert section.paragraphs[-1].chunk_indices == [3, 4]


def test_corrupt_epub_is_reported(tmp_path):
    path = tmp_path / "broken.epub"
    path.write_bytes(b"corrupt book")
    with pytest.raises(DocumentParseError, match="corrupt EPUB"):
        open_document(path)


def test_worker_serves_epub_search_bookmarks_and_resume(tmp_path):
    from desktop_reader.library_store import LibraryStore
    from desktop_reader.worker import DocumentService

    path = tmp_path / "worker.epub"
    _write_epub(path, 3)
    library_path = tmp_path / "library.json"
    service = DocumentService(LibraryStore(library_path))
    result = service.execute("open", {"path": str(path), "document": 1})
    assert result["title"] == "Test Book"
    assert result["cover"]
    assert "images" not in result["sections"][0]
    assert result["sections"][0]["chunks"][2]["text"] == "Second sentence."
    hits = service.execute("search", {"document": 1, "query": "final passage"})["hits"]
    assert [(hit["section_index"], hit["chunk_index"]) for hit in hits] == [(1, 2)]
    service.execute("position", {"path": str(path), "section": 1, "chunk": 2})
    service.execute("bookmark", {"document": 1, "section": 1, "chunk": 2, "label": "Final passage"})

    reopened = DocumentService(LibraryStore(library_path))
    entry = reopened.execute("open", {"path": str(path), "document": 2})["entry"]
    assert (entry["last_section_index"], entry["last_chunk_index"]) == (1, 2)
    assert entry["bookmarks"][0]["label"] == "Final passage"
    with pytest.raises(ValueError, match="document has changed"):
        reopened.execute("search", {"document": 1, "query": "passage"})


def test_epub_skips_unreferenced_font_decompression_and_refreshes_search_after_ocr(
    tmp_path, monkeypatch
):
    path = tmp_path / "fonts.epub"
    cover = _write_epub(path, 3)
    with zipfile.ZipFile(path, "a") as archive:
        archive.writestr("OPS/fonts/heavy.ttf", b"\x00\x01\x00\x00" * 4096)
        archive.writestr("OPS/styles/book.css", "body { font-family: serif; }")

    read_entries: list[str] = []
    orig_read = zipfile.ZipFile.read

    def tracked_read(self: zipfile.ZipFile, name, *args, **kwargs):
        entry_name = name.filename if isinstance(name, zipfile.ZipInfo) else str(name)
        read_entries.append(entry_name)
        return orig_read(self, name, *args, **kwargs)

    monkeypatch.setattr(zipfile.ZipFile, "read", tracked_read)
    doc = open_document(path)
    assert "OPS/fonts/heavy.ttf" not in read_entries
    assert "OPS/styles/book.css" not in read_entries
    assert doc.metadata.cover_image == cover

    # Prime the lazy lowercase search index, then verify OCR invalidates it cleanly.
    assert doc.search("Opening")[0].section_index == 0
    assert doc.search("Diagram insight") == []

    monkeypatch.setattr(
        firecrawl_ocr,
        "ocr_image_bytes",
        lambda image_bytes, *, max_chunk_chars: {"success": True, "text": "Diagram insight."},
    )
    ocr_epub_section_images(doc.sections[0])
    hits = doc.search("diagram insight")
    assert len(hits) == 1 and hits[0].section_index == 0
