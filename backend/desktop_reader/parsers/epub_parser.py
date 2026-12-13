"""Offline EPUB 2 & EPUB 3 document parser and embedded-image OCR helper."""

from __future__ import annotations

import base64
import binascii
import mimetypes
import posixpath
import re
import warnings
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from urllib.parse import unquote

import ebooklib
from bs4 import BeautifulSoup, XMLParsedAsHTMLWarning
from bs4.element import (
    Comment,
    Declaration,
    Doctype,
    NavigableString,
    ProcessingInstruction,
    Tag,
)
from ebooklib import epub

import app.firecrawl_ocr as _firecrawl_ocr
from app.firecrawl_ocr import ocr_image_bytes
from app.text_chunker import DEFAULT_MAX_CHARS, _is_generic_alt
from desktop_reader.models import (
    BlockKind,
    DocumentFormat,
    DocumentMetadata,
    DocumentSection,
    EmbeddedImage,
    ParagraphBlock,
    ParsedDocument,
    SpeechChunk,
    TocEntry,
    build_paragraphs_and_chunks,
)
from desktop_reader.parsers import DocumentParseError

_ORIG_OCR_IMAGE_BYTES = _firecrawl_ocr.ocr_image_bytes

_HIDDEN_STYLE_RE = re.compile(
    r"(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b",
    re.IGNORECASE,
)
_XML_ENCODING_RE = re.compile(rb"""encoding\s*=\s*["']([A-Za-z0-9._-]+)["']""")
_DATA_URI_RE = re.compile(
    r"^data:(?P<mime>image/[a-zA-Z0-9.+-]+)?(?P<b64>;base64)?,(?P<data>.*)$",
    re.IGNORECASE | re.DOTALL,
)

_SKIP_TAG_NAMES = frozenset(
    {
        "script",
        "style",
        "head",
        "noscript",
        "template",
        "meta",
        "link",
        "title",
    }
)

_HEADING_LEVELS: dict[str, int] = {
    "h1": 1,
    "h2": 2,
    "h3": 3,
    "h4": 4,
    "h5": 5,
    "h6": 6,
}

_BLOCK_TAG_NAMES = frozenset(
    {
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
    }
)

_AUX_NAV_TOKENS = frozenset(
    {
        "toc",
        "doc-toc",
        "page-list",
        "doc-pagelist",
        "landmarks",
        "loi",
        "lot",
    }
)

_GENERIC_CHAPTER_TITLES = frozenset(
    {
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
    }
)

_HTML_MEDIA_TYPES = frozenset(
    {
        "application/xhtml+xml",
        "text/html",
        "application/html+xml",
        "text/x-oeb1-document",
    }
)


@dataclass(slots=True)
class _ArchiveItem:
    """Normalized manifest or zip resource inside an EPUB container with lazy decompression.

    Why: EPUB archives frequently bundle multi-MB embedded fonts (`.ttf`/`.otf`/`.woff`),
    stylesheets, and unreferenced assets. Backing `_ArchiveItem.data` lazily with the open
    `ZipFile` during `parse_epub` avoids reading or decompressing any unreferenced entry.
    """

    item_id: str
    opf_href: str
    zip_path: str
    media_type: str
    properties: set[str] = field(default_factory=set)
    _data: bytes | None = None
    is_cover_item: bool = False
    is_nav_item: bool = False
    _zf: zipfile.ZipFile | None = field(default=None, repr=False, compare=False)
    _zip_entry: str = field(default="", repr=False, compare=False)
    _loaded: bool = field(default=True, repr=False, compare=False)

    @property
    def data(self) -> bytes | None:
        if not self._loaded:
            self._loaded = True
            if self._zf is not None and self._zip_entry:
                self._data = _read_zip_entry_safe(self._zf, self._zip_entry)
        return self._data

    @data.setter
    def data(self, value: bytes | None) -> None:
        self._data = value
        self._loaded = True

    @property
    def has_source(self) -> bool:
        return self._data is not None or (not self._loaded and bool(self._zip_entry))


@dataclass(slots=True)
class _RawTocNode:
    """Intermediate hierarchical TOC entry before mapping to final section indices."""

    title: str
    href: str
    base_dir: str = ""
    children: list[_RawTocNode] = field(default_factory=list)


@dataclass(slots=True)
class _RawEpubPackage:
    """Unified intermediate representation populated via ebooklib or zipfile+OPF fallback."""

    opf_dir: str
    title: str
    creators: list[str]
    language: str
    publisher: str
    description: str
    cover_image: bytes | None
    items_by_id: dict[str, _ArchiveItem]
    spine_items: list[_ArchiveItem]
    raw_toc: list[_RawTocNode]
    path_lookup: dict[str, _ArchiveItem]
    lower_path_lookup: dict[str, _ArchiveItem]
    basename_lookup: dict[str, _ArchiveItem | None]


@dataclass(slots=True)
class _ChapterCandidate:
    """Parsed spine document prior to empty/nav-only wrapper filtering."""

    item: _ArchiveItem
    html_heading: str
    html_title: str
    paragraphs: list[ParagraphBlock]
    chunks: list[SpeechChunk]
    images: list[EmbeddedImage]

    @property
    def is_empty_or_nav_wrapper(self) -> bool:
        if not self.paragraphs and not self.images:
            return True
        if self.item.is_nav_item and not self.images:
            has_non_heading = any(p.kind != "heading" for p in self.paragraphs)
            if not has_non_heading:
                return True
        return False


def _make_soup(markup: str) -> BeautifulSoup:
    """Parse XHTML/HTML markup with BeautifulSoup without emitting XML-as-HTML warnings."""
    with warnings.catch_warnings():
        warnings.filterwarnings("ignore", category=XMLParsedAsHTMLWarning)
        try:
            return BeautifulSoup(markup, "lxml")
        except Exception:  # noqa: BLE001
            return BeautifulSoup(markup, "html.parser")


def _decode_html_bytes(raw: bytes) -> str:
    """Decode XHTML/HTML bytes into a clean Python string."""
    if not raw:
        return ""
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return raw.decode("utf-16", errors="replace").replace("\x00", "")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig", errors="replace").replace("\x00", "")

    head = raw[:300]
    enc_match = _XML_ENCODING_RE.search(head)
    if enc_match:
        declared = enc_match.group(1).decode("ascii", errors="ignore").strip()
        if declared:
            try:
                return raw.decode(declared).replace("\x00", "")
            except (LookupError, UnicodeDecodeError):
                pass

    try:
        return raw.decode("utf-8").replace("\x00", "")
    except UnicodeDecodeError:
        return raw.decode("cp1252", errors="replace").replace("\x00", "")


def _clean_href_path(href: str) -> str:
    """Strip fragment/query, URL-unquote, and convert backslashes to POSIX slashes."""
    if not href:
        return ""
    base = href.split("#", 1)[0].split("?", 1)[0].strip()
    if not base:
        return ""
    return unquote(base).replace("\\", "/")


def _strip_leading_parent_segments(path: str) -> str:
    """Remove leading './', '/', and '../' segments from a normalized relative path."""
    parts = [seg for seg in path.split("/") if seg and seg != "."]
    while parts and parts[0] == "..":
        parts.pop(0)
    return "/".join(parts)


def _normalize_internal_path(href: str, base_dir: str = "") -> str:
    """Normalize an EPUB internal href relative to base_dir using posixpath.normpath."""
    cleaned = _clean_href_path(href)
    if not cleaned:
        return ""
    if cleaned.startswith("/"):
        norm = posixpath.normpath(cleaned.lstrip("/"))
    elif base_dir:
        norm = posixpath.normpath(posixpath.join(base_dir, cleaned))
    else:
        norm = posixpath.normpath(cleaned)
    if norm in (".", "/"):
        return ""
    return norm


def _candidate_lookup_keys(href: str, *, base_dir: str = "", opf_dir: str = "") -> list[str]:
    """Generate ordered normalized path candidates for matching manifest/zip items."""
    cleaned = _clean_href_path(href)
    if not cleaned:
        return []

    keys: list[str] = []

    def _add(val: str) -> None:
        if val and val != "." and val not in keys:
            keys.append(val)

    if base_dir:
        rel_norm = _normalize_internal_path(cleaned, base_dir)
        _add(rel_norm)
        _add(_strip_leading_parent_segments(rel_norm))
        if opf_dir and not rel_norm.startswith(f"{opf_dir}/"):
            _add(_normalize_internal_path(rel_norm, opf_dir))

    direct_norm = _normalize_internal_path(cleaned)
    _add(direct_norm)
    stripped = _strip_leading_parent_segments(direct_norm)
    _add(stripped)

    if opf_dir:
        if stripped and not stripped.startswith(f"{opf_dir}/"):
            _add(_normalize_internal_path(stripped, opf_dir))
        prefix = f"{opf_dir}/"
        if stripped.startswith(prefix):
            _add(stripped[len(prefix) :])

    return keys


def _sniff_image_media_type(data: bytes | None, path_hint: str = "", declared: str = "") -> str:
    """Determine accurate MIME media type for an embedded image."""
    norm_declared = (declared or "").strip().lower()
    if norm_declared == "image/jpg":
        norm_declared = "image/jpeg"
    if norm_declared.startswith("image/"):
        return norm_declared

    if data:
        if data.startswith(b"\x89PNG\r\n\x1a\n"):
            return "image/png"
        if data.startswith(b"\xff\xd8\xff"):
            return "image/jpeg"
        if data.startswith((b"GIF87a", b"GIF89a")):
            return "image/gif"
        if data.startswith(b"RIFF") and data[8:12] == b"WEBP":
            return "image/webp"
        if data.startswith(b"BM"):
            return "image/bmp"
        if data.startswith((b"II*\x00", b"MM\x00*")):
            return "image/tiff"
        head = data[:256].lstrip()
        if head.startswith(b"<svg") or b"<svg" in head:
            return "image/svg+xml"

    guessed, _ = mimetypes.guess_type(path_hint)
    if guessed and guessed.startswith("image/"):
        return guessed
    return "image/png"


def _clean_metadata_text(value: str) -> str:
    """Normalize metadata text and strip embedded HTML markup if present."""
    if not value:
        return ""
    stripped = value.strip()
    if "<" in stripped and ">" in stripped:
        soup = _make_soup(stripped)
        stripped = soup.get_text(" ")
    return " ".join(stripped.split()).strip()


def _local_xml_name(tag: str) -> str:
    """Strip XML namespace URI `{...}` or prefix from an ElementTree tag name."""
    if "}" in tag:
        return tag.rsplit("}", 1)[-1].lower()
    if ":" in tag:
        return tag.rsplit(":", 1)[-1].lower()
    return tag.lower()


def _register_item_lookups(
    items: list[_ArchiveItem],
    *,
    opf_dir: str,
) -> tuple[
    dict[str, _ArchiveItem],
    dict[str, _ArchiveItem],
    dict[str, _ArchiveItem | None],
]:
    """Index archive items by exact normalized paths, lowercase paths, and unique basenames."""
    exact: dict[str, _ArchiveItem] = {}
    lower: dict[str, _ArchiveItem] = {}
    basenames: dict[str, _ArchiveItem | None] = {}

    for item in items:
        aliases: list[str] = []
        for raw in (item.zip_path, item.opf_href):
            norm = _normalize_internal_path(raw)
            stripped = _strip_leading_parent_segments(norm)
            for candidate in (norm, stripped):
                if candidate and candidate not in aliases:
                    aliases.append(candidate)
            if opf_dir and stripped and not stripped.startswith(f"{opf_dir}/"):
                joined = _normalize_internal_path(stripped, opf_dir)
                if joined and joined not in aliases:
                    aliases.append(joined)
            if opf_dir and stripped.startswith(f"{opf_dir}/"):
                rel = stripped[len(opf_dir) + 1 :]
                if rel and rel not in aliases:
                    aliases.append(rel)

        for alias in aliases:
            exact.setdefault(alias, item)
            lower.setdefault(alias.lower(), item)

        bname = posixpath.basename(item.zip_path or item.opf_href).lower()
        if bname:
            if bname not in basenames:
                basenames[bname] = item
            elif basenames[bname] is not item:
                basenames[bname] = None

    return exact, lower, basenames


def _resolve_archive_item(
    pkg: _RawEpubPackage,
    href: str,
    *,
    base_dir: str = "",
) -> _ArchiveItem | None:
    """Resolve an internal href against a package's path lookup tables."""
    candidates = _candidate_lookup_keys(href, base_dir=base_dir, opf_dir=pkg.opf_dir)
    for key in candidates:
        found = pkg.path_lookup.get(key)
        if found is not None:
            return found
    for key in candidates:
        found = pkg.lower_path_lookup.get(key.lower())
        if found is not None:
            return found

    cleaned = _clean_href_path(href)
    if cleaned:
        bname = posixpath.basename(cleaned).lower()
        unique_item = pkg.basename_lookup.get(bname)
        if unique_item is not None:
            return unique_item
    return None


def _extract_first_image_from_xhtml(
    html_bytes: bytes,
    *,
    html_dir: str,
    pkg_items_exact: dict[str, _ArchiveItem],
    pkg_items_lower: dict[str, _ArchiveItem],
    opf_dir: str,
) -> bytes | None:
    """Extract the first embedded image bytes from a cover XHTML wrapper page."""
    if not html_bytes:
        return None
    soup = _make_soup(_decode_html_bytes(html_bytes))
    img_href = ""
    img_tag = soup.find("img")
    if isinstance(img_tag, Tag):
        img_href = str(img_tag.get("src") or "").strip()
    if not img_href:
        svg_img = soup.find("image")
        if isinstance(svg_img, Tag):
            img_href = _get_svg_image_href(svg_img)

    if not img_href:
        return None

    for key in _candidate_lookup_keys(img_href, base_dir=html_dir, opf_dir=opf_dir):
        item = pkg_items_exact.get(key) or pkg_items_lower.get(key.lower())
        if item is not None and item.data:
            return item.data
    return None


def _find_cover_bytes(
    items: list[_ArchiveItem],
    items_by_id: dict[str, _ArchiveItem],
    *,
    cover_meta_ids: list[str],
    guide_cover_hrefs: list[str],
    exact_lookup: dict[str, _ArchiveItem],
    lower_lookup: dict[str, _ArchiveItem],
    opf_dir: str,
) -> bytes | None:
    """Locate cover image bytes across EPUB 2 and EPUB 3 conventions."""
    # 1. Explicit ITEM_COVER or manifest properties="cover-image"
    for item in items:
        if item.is_cover_item or "cover-image" in item.properties:
            if item.media_type.startswith("image/") or item.is_cover_item:
                if not item.media_type.startswith("application/xhtml") and item.data:
                    return item.data

    # 2. OPF <meta name="cover" content="..."> pointing to an item ID or href
    for ref in cover_meta_ids:
        ref_clean = ref.strip()
        if not ref_clean:
            continue
        target = items_by_id.get(ref_clean)
        if target is None:
            for key in _candidate_lookup_keys(ref_clean, base_dir=opf_dir, opf_dir=opf_dir):
                target = exact_lookup.get(key) or lower_lookup.get(key.lower())
                if target is not None:
                    break
        if target is not None and target.data:
            if target.media_type.startswith("image/"):
                return target.data
            extracted = _extract_first_image_from_xhtml(
                target.data,
                html_dir=posixpath.dirname(target.zip_path),
                pkg_items_exact=exact_lookup,
                pkg_items_lower=lower_lookup,
                opf_dir=opf_dir,
            )
            if extracted:
                return extracted

    # 3. XHTML cover wrapper (properties="cover" or <guide><reference type="cover">)
    for item in items:
        if "cover" in item.properties and not item.media_type.startswith("image/") and item.data:
            extracted = _extract_first_image_from_xhtml(
                item.data,
                html_dir=posixpath.dirname(item.zip_path),
                pkg_items_exact=exact_lookup,
                pkg_items_lower=lower_lookup,
                opf_dir=opf_dir,
            )
            if extracted:
                return extracted

    for g_href in guide_cover_hrefs:
        for key in _candidate_lookup_keys(g_href, base_dir=opf_dir, opf_dir=opf_dir):
            target = exact_lookup.get(key) or lower_lookup.get(key.lower())
            if target is not None and target.data:
                if target.media_type.startswith("image/"):
                    return target.data
                extracted = _extract_first_image_from_xhtml(
                    target.data,
                    html_dir=posixpath.dirname(target.zip_path),
                    pkg_items_exact=exact_lookup,
                    pkg_items_lower=lower_lookup,
                    opf_dir=opf_dir,
                )
                if extracted:
                    return extracted

    # 4. Manifest image item with "cover" in ID or filename (filter name/ID BEFORE
    # touching `item.data` so non-cover assets remain compressed in the ZIP).
    for item in items:
        if item.media_type in _HTML_MEDIA_TYPES:
            continue
        id_lower = (item.item_id or "").lower()
        name_lower = posixpath.basename(item.opf_href or item.zip_path).lower()
        if "cover" not in id_lower and "cover" not in name_lower:
            continue
        raw_data = item.data
        if not raw_data:
            continue
        is_image = item.media_type.startswith("image/") or _sniff_image_media_type(
            raw_data, item.opf_href
        ).startswith("image/")
        if is_image:
            return raw_data

    return None


def _parse_nav_toc_html(nav_bytes: bytes, nav_dir: str) -> list[_RawTocNode]:
    """Parse an EPUB 3 <nav epub:type='toc'> document into hierarchical _RawTocNode entries."""
    if not nav_bytes:
        return []
    soup = _make_soup(_decode_html_bytes(nav_bytes))

    target_nav: Tag | None = None
    all_navs = [n for n in soup.find_all("nav") if isinstance(n, Tag)]
    for nav in all_navs:
        tokens: set[str] = set()
        for attr_key, attr_val in nav.attrs.items():
            key_lower = attr_key.lower()
            if key_lower.endswith("type") or key_lower == "role":
                if isinstance(attr_val, list):
                    tokens.update(str(v).lower() for v in attr_val)
                else:
                    tokens.update(str(attr_val).lower().split())
        if "toc" in tokens or "doc-toc" in tokens:
            target_nav = nav
            break

    if target_nav is None and len(all_navs) == 1:
        target_nav = all_navs[0]
    if target_nav is None:
        return []

    root_list = target_nav.find(["ol", "ul"])
    if not isinstance(root_list, Tag):
        return []

    def _walk_list(list_tag: Tag) -> list[_RawTocNode]:
        nodes: list[_RawTocNode] = []
        for li in list_tag.find_all("li", recursive=False):
            if not isinstance(li, Tag):
                continue
            sub_list: Tag | None = None
            label_tag: Tag | None = None
            anchor_tag: Tag | None = None

            for child in li.children:
                if not isinstance(child, Tag):
                    continue
                cname = (child.name or "").split(":")[-1].lower()
                if cname in ("ol", "ul") and sub_list is None:
                    sub_list = child
                elif cname == "a" and anchor_tag is None:
                    anchor_tag = child
                elif cname in ("span", "p", "div", "strong", "em") and label_tag is None:
                    inner_a = child.find("a")
                    if isinstance(inner_a, Tag) and anchor_tag is None:
                        anchor_tag = inner_a
                    else:
                        label_tag = child

            title = ""
            href = ""
            if anchor_tag is not None:
                title = " ".join(anchor_tag.get_text(" ").split()).strip()
                href = str(anchor_tag.get("href") or "").strip()
            elif label_tag is not None:
                title = " ".join(label_tag.get_text(" ").split()).strip()
            else:
                direct_text = "".join(
                    str(c) for c in li.children if isinstance(c, NavigableString)
                )
                title = " ".join(direct_text.split()).strip()

            children = _walk_list(sub_list) if sub_list is not None else []
            if title or href or children:
                nodes.append(
                    _RawTocNode(
                        title=title or "Section",
                        href=href,
                        base_dir=nav_dir,
                        children=children,
                    )
                )
        return nodes

    return _walk_list(root_list)


def _parse_ncx_toc_xml(ncx_bytes: bytes, ncx_dir: str) -> list[_RawTocNode]:
    """Parse an EPUB 2 NCX <navMap> XML document into hierarchical _RawTocNode entries."""
    if not ncx_bytes:
        return []

    try:
        root = ET.fromstring(_decode_html_bytes(ncx_bytes))
    except ET.ParseError:
        return _parse_ncx_toc_bs4(ncx_bytes, ncx_dir)

    nav_map: ET.Element | None = None
    for elem in root.iter():
        if _local_xml_name(elem.tag) == "navmap":
            nav_map = elem
            break
    if nav_map is None:
        return []

    def _walk_navpoints(parent: ET.Element) -> list[_RawTocNode]:
        entries: list[_RawTocNode] = []
        for child in list(parent):
            if _local_xml_name(child.tag) != "navpoint":
                continue
            label = ""
            src = ""
            for sub in list(child):
                sname = _local_xml_name(sub.tag)
                if sname == "navlabel":
                    for t in sub.iter():
                        if _local_xml_name(t.tag) == "text" and t.text:
                            label = " ".join(t.text.split()).strip()
                            if label:
                                break
                elif sname == "content":
                    src = (sub.attrib.get("src") or "").strip()
            sub_entries = _walk_navpoints(child)
            if label or src or sub_entries:
                entries.append(
                    _RawTocNode(
                        title=label or "Section",
                        href=src,
                        base_dir=ncx_dir,
                        children=sub_entries,
                    )
                )
        return entries

    return _walk_navpoints(nav_map)


def _parse_ncx_toc_bs4(ncx_bytes: bytes, ncx_dir: str) -> list[_RawTocNode]:
    """Forgiving BeautifulSoup fallback for slightly malformed NCX XML files."""
    soup = _make_soup(_decode_html_bytes(ncx_bytes))
    nav_map = soup.find("navmap")
    if not isinstance(nav_map, Tag):
        return []

    def _walk(parent: Tag) -> list[_RawTocNode]:
        entries: list[_RawTocNode] = []
        for np in parent.find_all("navpoint", recursive=False):
            if not isinstance(np, Tag):
                continue
            label = ""
            lbl_tag = np.find("navlabel", recursive=False)
            if isinstance(lbl_tag, Tag):
                label = " ".join(lbl_tag.get_text(" ").split()).strip()
            content_tag = np.find("content", recursive=False)
            src = str(content_tag.get("src") or "").strip() if isinstance(content_tag, Tag) else ""
            children = _walk(np)
            if label or src or children:
                entries.append(
                    _RawTocNode(
                        title=label or "Section",
                        href=src,
                        base_dir=ncx_dir,
                        children=children,
                    )
                )
        return entries

    return _walk(nav_map)


def _convert_ebooklib_toc(raw_toc: Any, *, default_base_dir: str = "") -> list[_RawTocNode]:
    """Convert ebooklib `book.toc` tuples/Links/Sections into `_RawTocNode` trees."""
    if not raw_toc:
        return []

    nodes: list[_RawTocNode] = []
    items = raw_toc if isinstance(raw_toc, (list, tuple)) else [raw_toc]

    for entry in items:
        if isinstance(entry, (list, tuple)) and len(entry) == 2 and not isinstance(
            entry[0], (list, tuple)
        ):
            header, raw_children = entry
            title = " ".join(str(getattr(header, "title", "") or "").split()).strip()
            href = str(getattr(header, "href", "") or "").strip()
            children = _convert_ebooklib_toc(raw_children, default_base_dir=default_base_dir)
            if title or href or children:
                nodes.append(
                    _RawTocNode(
                        title=title or "Section",
                        href=href,
                        base_dir=default_base_dir,
                        children=children,
                    )
                )
        elif isinstance(entry, (list, tuple)):
            nodes.extend(_convert_ebooklib_toc(entry, default_base_dir=default_base_dir))
        else:
            title = " ".join(str(getattr(entry, "title", "") or "").split()).strip()
            href = str(getattr(entry, "href", "") or "").strip()
            if title or href:
                nodes.append(
                    _RawTocNode(
                        title=title or "Section",
                        href=href,
                        base_dir=default_base_dir,
                    )
                )

    return nodes


def _locate_opf_in_zip(zf: zipfile.ZipFile) -> tuple[str, dict[str, str]]:
    """Verify the zip archive looks like an EPUB and return `(opf_zip_path, lower_to_exact_names)`."""
    names = [info.filename for info in zf.infolist() if not info.is_dir()]
    if not names:
        raise DocumentParseError("EPUB archive is empty.")

    lower_map: dict[str, str] = {}
    for name in names:
        norm = name.replace("\\", "/").lstrip("/")
        lower_map.setdefault(norm.lower(), name)

    container_entry = lower_map.get("meta-inf/container.xml")
    if container_entry is not None:
        try:
            container_bytes = zf.read(container_entry)
        except (OSError, zipfile.BadZipFile, RuntimeError) as exc:
            raise DocumentParseError(f"Corrupt EPUB container.xml: {exc}") from exc

        container_text = _decode_html_bytes(container_bytes)
        opf_candidate = ""
        try:
            root = ET.fromstring(container_text)
            for elem in root.iter():
                if _local_xml_name(elem.tag) == "rootfile":
                    fp = (elem.attrib.get("full-path") or "").strip()
                    if fp:
                        opf_candidate = fp
                        break
        except ET.ParseError:
            soup = _make_soup(container_text)
            rf = soup.find("rootfile")
            if isinstance(rf, Tag):
                opf_candidate = str(rf.get("full-path") or "").strip()

        if opf_candidate:
            norm_opf = _normalize_internal_path(opf_candidate)
            matched = lower_map.get(norm_opf.lower())
            if matched is not None:
                return matched.replace("\\", "/"), lower_map

    # Fallback for quirky EPUBs: find any .opf file in the zip archive.
    for lower_name, exact_name in lower_map.items():
        if lower_name.endswith(".opf"):
            return exact_name.replace("\\", "/"), lower_map

    raise DocumentParseError(
        "Archive is not a valid EPUB (missing META-INF/container.xml and OPF package)."
    )


def _read_zip_entry_safe(zf: zipfile.ZipFile, entry_name: str) -> bytes | None:
    """Safely read bytes from a zip entry, returning None if missing or unreadable."""
    try:
        return zf.read(entry_name)
    except (KeyError, OSError, zipfile.BadZipFile, RuntimeError):
        return None


def _load_via_ebooklib(
    file_path: Path,
    zf: zipfile.ZipFile,
    opf_zip_path: str,
    zip_lower_map: dict[str, str],
) -> _RawEpubPackage:
    """Load an EPUB via `ebooklib.epub.read_epub` into `_RawEpubPackage`."""
    book = epub.read_epub(str(file_path), options={"ignore_ncx": False})
    opf_dir = posixpath.dirname(opf_zip_path)

    titles = [
        _clean_metadata_text(str(val))
        for val, _ in book.get_metadata("DC", "title")
        if val and str(val).strip()
    ]
    creators = [
        _clean_metadata_text(str(val))
        for val, _ in book.get_metadata("DC", "creator")
        if val and str(val).strip()
    ]
    languages = [
        _clean_metadata_text(str(val))
        for val, _ in book.get_metadata("DC", "language")
        if val and str(val).strip()
    ]
    publishers = [
        _clean_metadata_text(str(val))
        for val, _ in book.get_metadata("DC", "publisher")
        if val and str(val).strip()
    ]
    descriptions = [
        _clean_metadata_text(str(val))
        for val, _ in book.get_metadata("DC", "description")
        if val and str(val).strip()
    ]

    cover_meta_ids: list[str] = []
    for val, attrs in book.get_metadata("OPF", "cover"):
        if isinstance(attrs, dict) and attrs.get("content"):
            cover_meta_ids.append(str(attrs["content"]))
        elif val:
            cover_meta_ids.append(str(val))
    for val, attrs in book.get_metadata("OPF", "meta"):
        if isinstance(attrs, dict) and str(attrs.get("name") or "").lower() == "cover":
            content = str(attrs.get("content") or val or "").strip()
            if content:
                cover_meta_ids.append(content)

    guide_cover_hrefs: list[str] = []
    for g in getattr(book, "guide", []) or []:
        if isinstance(g, dict) and str(g.get("type") or "").lower() == "cover":
            if g.get("href"):
                guide_cover_hrefs.append(str(g["href"]))

    items: list[_ArchiveItem] = []
    items_by_id: dict[str, _ArchiveItem] = {}
    nav_item_obj: _ArchiveItem | None = None
    ncx_item_obj: _ArchiveItem | None = None

    for eb_item in book.get_items():
        item_id = str(eb_item.get_id() or "")
        opf_href = _clean_href_path(str(eb_item.get_name() or getattr(eb_item, "file_name", "") or ""))
        zip_path = _normalize_internal_path(opf_href, opf_dir) if opf_href else ""
        media_type = str(getattr(eb_item, "media_type", "") or "").strip().lower()
        if media_type == "image/jpg":
            media_type = "image/jpeg"

        raw_props = getattr(eb_item, "properties", None) or []
        if isinstance(raw_props, str):
            props = {p.strip().lower() for p in raw_props.split() if p.strip()}
        else:
            props = {str(p).strip().lower() for p in raw_props if str(p).strip()}

        is_cover = (
            eb_item.get_type() == ebooklib.ITEM_COVER
            or isinstance(eb_item, epub.EpubCover)
            or "cover-image" in props
        )
        is_nav = isinstance(eb_item, epub.EpubNav) or "nav" in props
        if is_nav:
            props.add("nav")
        if isinstance(eb_item, epub.EpubCoverHtml):
            props.add("cover")

        data: bytes | None = None
        try:
            raw_content = eb_item.get_content()
            if isinstance(raw_content, str):
                data = raw_content.encode("utf-8")
            elif isinstance(raw_content, (bytes, bytearray)):
                data = bytes(raw_content)
        except Exception:  # noqa: BLE001
            data = None

        if data is None and zip_path:
            exact_entry = zip_lower_map.get(zip_path.lower())
            if exact_entry:
                data = _read_zip_entry_safe(zf, exact_entry)

        arch_item = _ArchiveItem(
            item_id=item_id,
            opf_href=opf_href,
            zip_path=zip_path,
            media_type=media_type,
            properties=props,
            _data=data,
            is_cover_item=is_cover,
            is_nav_item=is_nav,
        )
        items.append(arch_item)
        if item_id:
            items_by_id[item_id] = arch_item
        if is_nav and nav_item_obj is None:
            nav_item_obj = arch_item
        if (
            eb_item.get_type() == ebooklib.ITEM_NAVIGATION
            or media_type == "application/x-dtbncx+xml"
            or opf_href.lower().endswith(".ncx")
        ) and ncx_item_obj is None:
            ncx_item_obj = arch_item

    # Also register any unmanifested image/XHTML files in the zip so relative references still work.
    known_lower = {it.zip_path.lower() for it in items if it.zip_path}
    for lower_name, exact_name in zip_lower_map.items():
        if lower_name in known_lower or lower_name == "mimetype" or lower_name.startswith("meta-inf/"):
            continue
        rel_href = (
            exact_name[len(opf_dir) + 1 :]
            if opf_dir and lower_name.startswith(f"{opf_dir.lower()}/")
            else exact_name
        )
        guessed_mime, _ = mimetypes.guess_type(exact_name)
        items.append(
            _ArchiveItem(
                item_id="",
                opf_href=rel_href,
                zip_path=exact_name.replace("\\", "/"),
                media_type=(guessed_mime or "").lower(),
                _zf=zf,
                _zip_entry=exact_name,
                _loaded=False,
            )
        )

    exact_lookup, lower_lookup, basename_lookup = _register_item_lookups(items, opf_dir=opf_dir)

    spine_items: list[_ArchiveItem] = []
    seen_spine_paths: set[str] = set()
    for spine_entry in book.spine:
        idref = spine_entry[0] if isinstance(spine_entry, (tuple, list)) else spine_entry
        arch_item: _ArchiveItem | None = None
        if isinstance(idref, str):
            arch_item = items_by_id.get(idref)
            if arch_item is None:
                for key in _candidate_lookup_keys(idref, base_dir=opf_dir, opf_dir=opf_dir):
                    arch_item = exact_lookup.get(key) or lower_lookup.get(key.lower())
                    if arch_item is not None:
                        break
        else:
            eb_id = str(getattr(idref, "id", "") or "")
            arch_item = items_by_id.get(eb_id)
        if arch_item is not None and arch_item.zip_path not in seen_spine_paths:
            seen_spine_paths.add(arch_item.zip_path)
            spine_items.append(arch_item)

    if not spine_items:
        raise DocumentParseError("EPUB spine contains no readable chapter documents.")

    # Prefer EPUB 3 <nav> TOC if present, else book.toc (with NCX directory awareness), else NCX XML.
    raw_toc: list[_RawTocNode] = []
    if nav_item_obj is not None and nav_item_obj.data:
        raw_toc = _parse_nav_toc_html(nav_item_obj.data, posixpath.dirname(nav_item_obj.zip_path))
    if not raw_toc and book.toc:
        toc_base = (
            posixpath.dirname(ncx_item_obj.zip_path)
            if ncx_item_obj is not None and nav_item_obj is None
            else opf_dir
        )
        raw_toc = _convert_ebooklib_toc(book.toc, default_base_dir=toc_base)
    if not raw_toc and ncx_item_obj is not None and ncx_item_obj.data:
        raw_toc = _parse_ncx_toc_xml(ncx_item_obj.data, posixpath.dirname(ncx_item_obj.zip_path))

    cover_bytes = _find_cover_bytes(
        items,
        items_by_id,
        cover_meta_ids=cover_meta_ids,
        guide_cover_hrefs=guide_cover_hrefs,
        exact_lookup=exact_lookup,
        lower_lookup=lower_lookup,
        opf_dir=opf_dir,
    )

    return _RawEpubPackage(
        opf_dir=opf_dir,
        title=titles[0] if titles else "",
        creators=creators,
        language=languages[0] if languages else "",
        publisher=publishers[0] if publishers else "",
        description=descriptions[0] if descriptions else "",
        cover_image=cover_bytes,
        items_by_id=items_by_id,
        spine_items=spine_items,
        raw_toc=raw_toc,
        path_lookup=exact_lookup,
        lower_path_lookup=lower_lookup,
        basename_lookup=basename_lookup,
    )


def _load_via_zip_opf_fallback(
    zf: zipfile.ZipFile,
    opf_zip_path: str,
    zip_lower_map: dict[str, str],
) -> _RawEpubPackage:
    """Primary single-pass OPF + lazy-ZipFile EPUB loader.

    Why: `ebooklib.epub.read_epub` re-opens the ZIP archive a second time and eagerly
    decompresses every entry (including multi-MB embedded fonts and CSS). Parsing the
    OPF XML directly from the open `ZipFile` with lazy `_ArchiveItem` reads touches only
    OPF, TOC, cover, spine XHTML chapters, and chapter-referenced images.
    """
    opf_entry = zip_lower_map.get(opf_zip_path.lower(), opf_zip_path)
    opf_bytes = _read_zip_entry_safe(zf, opf_entry)
    if not opf_bytes:
        raise DocumentParseError(f"Cannot read OPF package file '{opf_zip_path}' in EPUB archive.")

    opf_dir = posixpath.dirname(opf_zip_path)
    opf_text = _decode_html_bytes(opf_bytes)

    try:
        root = ET.fromstring(opf_text)
    except ET.ParseError as exc:
        raise DocumentParseError(f"Malformed OPF XML in EPUB archive: {exc}") from exc

    titles: list[str] = []
    creators: list[str] = []
    languages: list[str] = []
    publishers: list[str] = []
    descriptions: list[str] = []
    cover_meta_ids: list[str] = []
    guide_cover_hrefs: list[str] = []

    items: list[_ArchiveItem] = []
    items_by_id: dict[str, _ArchiveItem] = {}
    spine_idrefs: list[str] = []
    spine_toc_id = ""

    for child in list(root):
        section_name = _local_xml_name(child.tag)
        if section_name == "metadata":
            for m in child.iter():
                if m is child:
                    continue
                mname = _local_xml_name(m.tag)
                text_val = _clean_metadata_text("".join(m.itertext()))
                if mname == "title" and text_val:
                    titles.append(text_val)
                elif mname == "creator" and text_val:
                    creators.append(text_val)
                elif mname == "language" and text_val:
                    languages.append(text_val)
                elif mname == "publisher" and text_val:
                    publishers.append(text_val)
                elif mname == "description" and text_val:
                    descriptions.append(text_val)
                elif mname == "cover":
                    c_id = (m.attrib.get("content") or text_val).strip()
                    if c_id:
                        cover_meta_ids.append(c_id)
                elif mname == "meta":
                    meta_name = (m.attrib.get("name") or "").strip().lower()
                    meta_prop = (m.attrib.get("property") or "").strip().lower()
                    if meta_name == "cover":
                        c_id = (m.attrib.get("content") or text_val).strip()
                        if c_id:
                            cover_meta_ids.append(c_id)
                    elif meta_prop == "cover-image" and text_val:
                        cover_meta_ids.append(text_val)
        elif section_name == "manifest":
            for it in list(child):
                if _local_xml_name(it.tag) != "item":
                    continue
                item_id = (it.attrib.get("id") or "").strip()
                raw_href = (it.attrib.get("href") or "").strip()
                opf_href = _clean_href_path(raw_href)
                if not opf_href:
                    continue
                media_type = (it.attrib.get("media-type") or "").strip().lower()
                if media_type == "image/jpg":
                    media_type = "image/jpeg"
                props = {
                    p.strip().lower()
                    for p in (it.attrib.get("properties") or "").split()
                    if p.strip()
                }
                zip_path = _normalize_internal_path(opf_href, opf_dir)
                exact_entry = zip_lower_map.get(zip_path.lower())
                if exact_entry is None:
                    stripped = _strip_leading_parent_segments(opf_href)
                    exact_entry = zip_lower_map.get(stripped.lower())

                arch_item = _ArchiveItem(
                    item_id=item_id,
                    opf_href=opf_href,
                    zip_path=(exact_entry or zip_path).replace("\\", "/"),
                    media_type=media_type,
                    properties=props,
                    is_cover_item="cover-image" in props,
                    is_nav_item="nav" in props,
                    _zf=zf if exact_entry else None,
                    _zip_entry=exact_entry or "",
                    _loaded=(exact_entry is None),
                )
                items.append(arch_item)
                if item_id:
                    items_by_id[item_id] = arch_item
        elif section_name == "spine":
            spine_toc_id = (child.attrib.get("toc") or "").strip()
            for ref in list(child):
                if _local_xml_name(ref.tag) == "itemref":
                    idref = (ref.attrib.get("idref") or "").strip()
                    if idref:
                        spine_idrefs.append(idref)
        elif section_name == "guide":
            for ref in list(child):
                if _local_xml_name(ref.tag) == "reference":
                    if (ref.attrib.get("type") or "").strip().lower() == "cover":
                        href = (ref.attrib.get("href") or "").strip()
                        if href:
                            guide_cover_hrefs.append(href)

    known_lower = {it.zip_path.lower() for it in items if it.zip_path}
    for lower_name, exact_name in zip_lower_map.items():
        if lower_name in known_lower or lower_name == "mimetype" or lower_name.startswith("meta-inf/"):
            continue
        rel_href = (
            exact_name[len(opf_dir) + 1 :]
            if opf_dir and lower_name.startswith(f"{opf_dir.lower()}/")
            else exact_name
        )
        guessed_mime, _ = mimetypes.guess_type(exact_name)
        items.append(
            _ArchiveItem(
                item_id="",
                opf_href=rel_href,
                zip_path=exact_name.replace("\\", "/"),
                media_type=(guessed_mime or "").lower(),
                _zf=zf,
                _zip_entry=exact_name,
                _loaded=False,
            )
        )

    exact_lookup, lower_lookup, basename_lookup = _register_item_lookups(items, opf_dir=opf_dir)

    spine_items: list[_ArchiveItem] = []
    seen_paths: set[str] = set()
    for idref in spine_idrefs:
        arch_item = items_by_id.get(idref)
        if arch_item is None:
            for key in _candidate_lookup_keys(idref, base_dir=opf_dir, opf_dir=opf_dir):
                arch_item = exact_lookup.get(key) or lower_lookup.get(key.lower())
                if arch_item is not None:
                    break
        if arch_item is not None and arch_item.has_source and arch_item.zip_path not in seen_paths:
            seen_paths.add(arch_item.zip_path)
            spine_items.append(arch_item)

    if not spine_items:
        # Last-resort fallback for broken spines: collect readable XHTML/HTML manifest items in order.
        for arch_item in items:
            ext = posixpath.splitext(arch_item.zip_path)[1].lower()
            if (
                arch_item.has_source
                and (arch_item.media_type in _HTML_MEDIA_TYPES or ext in (".xhtml", ".html", ".htm"))
                and arch_item.zip_path not in seen_paths
            ):
                seen_paths.add(arch_item.zip_path)
                spine_items.append(arch_item)

    if not spine_items:
        raise DocumentParseError("EPUB archive contains no readable XHTML/HTML chapters.")

    nav_item = next((it for it in items if it.is_nav_item and it.has_source), None)
    ncx_item = items_by_id.get(spine_toc_id) if spine_toc_id else None
    if ncx_item is None or not ncx_item.has_source:
        ncx_item = next(
            (
                it
                for it in items
                if it.has_source
                and (
                    it.media_type == "application/x-dtbncx+xml"
                    or it.zip_path.lower().endswith(".ncx")
                )
            ),
            None,
        )

    raw_toc: list[_RawTocNode] = []
    if nav_item is not None and nav_item.data:
        raw_toc = _parse_nav_toc_html(nav_item.data, posixpath.dirname(nav_item.zip_path))
    if not raw_toc and ncx_item is not None and ncx_item.data:
        raw_toc = _parse_ncx_toc_xml(ncx_item.data, posixpath.dirname(ncx_item.zip_path))

    cover_bytes = _find_cover_bytes(
        items,
        items_by_id,
        cover_meta_ids=cover_meta_ids,
        guide_cover_hrefs=guide_cover_hrefs,
        exact_lookup=exact_lookup,
        lower_lookup=lower_lookup,
        opf_dir=opf_dir,
    )

    return _RawEpubPackage(
        opf_dir=opf_dir,
        title=titles[0] if titles else "",
        creators=creators,
        language=languages[0] if languages else "",
        publisher=publishers[0] if publishers else "",
        description=descriptions[0] if descriptions else "",
        cover_image=cover_bytes,
        items_by_id=items_by_id,
        spine_items=spine_items,
        raw_toc=raw_toc,
        path_lookup=exact_lookup,
        lower_path_lookup=lower_lookup,
        basename_lookup=basename_lookup,
    )


def _is_hidden_element(tag: Tag) -> bool:
    """Return True if an HTML tag is marked hidden via attributes or inline CSS."""
    if tag.has_attr("hidden"):
        return True
    aria_hidden = str(tag.get("aria-hidden") or "").strip().lower()
    if aria_hidden == "true":
        return True
    style = str(tag.get("style") or "")
    if style and _HIDDEN_STYLE_RE.search(style):
        return True
    return False


def _is_aux_nav_element(tag: Tag) -> bool:
    """Return True if a <nav> tag is a Table of Contents, page-list, or landmarks block."""
    tokens: set[str] = set()
    for attr_key, attr_val in tag.attrs.items():
        key_lower = attr_key.lower()
        if key_lower.endswith("type") or key_lower == "role":
            if isinstance(attr_val, list):
                tokens.update(str(v).lower() for v in attr_val)
            else:
                tokens.update(str(attr_val).lower().split())
    return bool(tokens & _AUX_NAV_TOKENS)


def _get_svg_image_href(tag: Tag) -> str:
    """Extract `xlink:href` or `href` from an SVG `<image>` element."""
    for key, val in tag.attrs.items():
        key_lower = key.lower()
        if key_lower in ("xlink:href", "href") or key_lower.endswith(":href"):
            if isinstance(val, list):
                return str(val[0]).strip() if val else ""
            return str(val or "").strip()
    return ""


def _build_embedded_image(
    *,
    index: int,
    raw_src: str,
    alt: str,
    chapter_dir: str,
    pkg: _RawEpubPackage,
) -> EmbeddedImage | None:
    """Resolve an `<img>` or SVG `<image>` source into an `EmbeddedImage`."""
    src = (raw_src or "").strip()
    if not src:
        return None

    data_match = _DATA_URI_RE.match(src)
    if data_match:
        mime = (data_match.group("mime") or "image/png").lower()
        payload = data_match.group("data") or ""
        img_bytes: bytes | None = None
        if data_match.group("b64"):
            try:
                img_bytes = base64.b64decode(re.sub(r"\s+", "", payload), validate=False)
            except (binascii.Error, ValueError):
                img_bytes = None
        else:
            img_bytes = unquote(payload).encode("utf-8")
        ext = mimetypes.guess_extension(mime) or ".png"
        return EmbeddedImage(
            index=index,
            name=f"inline_image_{index}{ext}",
            alt=alt,
            media_type=_sniff_image_media_type(img_bytes, declared=mime),
            data=img_bytes if img_bytes else None,
            ocr_text=None,
        )

    if src.lower().startswith(("http://", "https://")):
        return EmbeddedImage(
            index=index,
            name=src,
            alt=alt,
            media_type=_sniff_image_media_type(None, path_hint=src),
            data=None,
            ocr_text=None,
        )

    resolved_item = _resolve_archive_item(pkg, src, base_dir=chapter_dir)
    if resolved_item is not None:
        media_type = _sniff_image_media_type(
            resolved_item.data,
            path_hint=resolved_item.opf_href or resolved_item.zip_path,
            declared=resolved_item.media_type,
        )
        return EmbeddedImage(
            index=index,
            name=resolved_item.opf_href or resolved_item.zip_path,
            alt=alt,
            media_type=media_type,
            data=resolved_item.data,
            ocr_text=None,
        )

    fallback_name = _normalize_internal_path(src, chapter_dir) or _clean_href_path(src)
    return EmbeddedImage(
        index=index,
        name=fallback_name,
        alt=alt,
        media_type=_sniff_image_media_type(None, path_hint=fallback_name),
        data=None,
        ocr_text=None,
    )


def _is_generic_chapter_title(candidate: str, file_hint: str = "") -> bool:
    """Return True if an HTML `<title>` or heading is blank or non-descriptive boilerplate."""
    cleaned = " ".join(candidate.split()).strip()
    if not cleaned:
        return True
    lower = cleaned.lower()
    if lower in _GENERIC_CHAPTER_TITLES:
        return True
    if file_hint:
        base = posixpath.basename(file_hint).lower()
        stem = posixpath.splitext(base)[0].lower()
        if lower == base or (
            lower == stem and re.fullmatch(r"(?:part|split|page|doc|item)[_-]?\d+", stem)
        ):
            return True
    return False


def _extract_chapter_content(
    item: _ArchiveItem,
    pkg: _RawEpubPackage,
    *,
    max_chars: int,
    include_image_alts: bool,
) -> _ChapterCandidate:
    """Parse one XHTML spine chapter into blocks, chunks, headings, and embedded images."""
    html_text = _decode_html_bytes(item.data or b"")
    soup = _make_soup(html_text)
    chapter_dir = posixpath.dirname(item.zip_path)

    html_title = ""
    head_tag = soup.find("head")
    title_tag = head_tag.find("title") if isinstance(head_tag, Tag) else soup.find("title")
    if isinstance(title_tag, Tag):
        raw_t = " ".join(title_tag.get_text(" ").split()).strip()
        if not _is_generic_chapter_title(raw_t, item.opf_href):
            html_title = raw_t

    # Why: `_walk` already prunes `_SKIP_TAG_NAMES`, `_is_hidden_element`, and auxiliary
    # `<nav>` subtrees at every visited `Tag` in O(1), avoiding three eager `soup.find_all`
    # full-DOM list allocations and in-place `.decompose()` tree mutations per chapter.
    raw_blocks: list[tuple[BlockKind, int, str]] = []
    images: list[EmbeddedImage] = []
    inline_parts: list[str] = []
    first_heading = ""

    def _flush(kind: BlockKind, level: int) -> None:
        nonlocal first_heading
        if not inline_parts:
            return
        joined = "".join(inline_parts)
        inline_parts.clear()
        normalized = " ".join(joined.split()).strip()
        if not normalized:
            return
        raw_blocks.append((kind, level, normalized))
        if (
            not first_heading
            and kind == "heading"
            and level in (1, 2, 3)
            and not _is_generic_chapter_title(normalized, item.opf_href)
        ):
            first_heading = normalized

    def _record_image(src: str, alt: str) -> None:
        alt_clean = " ".join((alt or "").split()).strip()
        emb = _build_embedded_image(
            index=len(images),
            raw_src=src,
            alt=alt_clean,
            chapter_dir=chapter_dir,
            pkg=pkg,
        )
        if emb is None:
            return
        images.append(emb)
        if include_image_alts and alt_clean and not _is_generic_alt(alt_clean):
            raw_blocks.append(("caption", 0, f"Figure: {alt_clean}"))

    def _walk(node: Any, active_kind: BlockKind, active_level: int) -> None:
        if isinstance(node, (Comment, Doctype, Declaration, ProcessingInstruction)):
            return
        if isinstance(node, NavigableString):
            inline_parts.append(str(node))
            return
        if not isinstance(node, Tag):
            return

        name = (node.name or "").split(":")[-1].lower()
        if not name or name in _SKIP_TAG_NAMES:
            return
        if _is_hidden_element(node):
            return
        if name == "nav" and (item.is_nav_item or _is_aux_nav_element(node)):
            return

        if name in ("br", "hr"):
            inline_parts.append(" ")
            return

        if name == "img":
            _flush(active_kind, active_level)
            src = str(node.get("src") or node.get("data-src") or "").strip()
            alt = str(node.get("alt") or node.get("aria-label") or "").strip()
            _record_image(src, alt)
            return

        if name == "svg":
            _flush(active_kind, active_level)
            svg_aria = str(node.get("aria-label") or "").strip()
            for img_el in node.find_all("image"):
                if not isinstance(img_el, Tag) or _is_hidden_element(img_el):
                    continue
                parent = img_el.parent
                hidden_anc = False
                while isinstance(parent, Tag) and parent is not node:
                    if _is_hidden_element(parent):
                        hidden_anc = True
                        break
                    parent = parent.parent
                if hidden_anc:
                    continue
                href = _get_svg_image_href(img_el)
                alt = str(img_el.get("alt") or img_el.get("aria-label") or svg_aria or "").strip()
                _record_image(href, alt)
            return

        if name == "image":
            _flush(active_kind, active_level)
            href = _get_svg_image_href(node)
            alt = str(node.get("alt") or node.get("aria-label") or "").strip()
            _record_image(href, alt)
            return

        if name in ("td", "th"):
            inline_parts.append(" ")
            for child in node.children:
                _walk(child, active_kind, active_level)
            inline_parts.append(" ")
            return

        if name in _BLOCK_TAG_NAMES:
            _flush(active_kind, active_level)
            if name in _HEADING_LEVELS:
                child_kind: BlockKind = "heading"
                child_level = _HEADING_LEVELS[name]
            elif name == "blockquote":
                child_kind = "quote"
                child_level = 0
            elif name == "li":
                child_kind = "list_item"
                child_level = 0
            elif name in ("figcaption", "caption"):
                child_kind = "caption"
                child_level = 0
            else:
                child_kind = "paragraph" if active_kind == "heading" else active_kind
                child_level = 0

            for child in node.children:
                _walk(child, child_kind, child_level)
            _flush(child_kind, child_level)
            return

        # Inline element (span, em, strong, a, code, sup, sub, etc.)
        for child in node.children:
            _walk(child, active_kind, active_level)

    root_el = soup.find("body")
    walk_target = root_el if isinstance(root_el, Tag) else soup
    _walk(walk_target, "paragraph", 0)
    _flush("paragraph", 0)

    paragraphs, chunks = build_paragraphs_and_chunks(raw_blocks, max_chars=max_chars)
    return _ChapterCandidate(
        item=item,
        html_heading=first_heading,
        html_title=html_title,
        paragraphs=paragraphs,
        chunks=chunks,
        images=images,
    )


def _build_toc_and_section_titles(
    raw_toc: list[_RawTocNode],
    kept_candidates: list[_ChapterCandidate],
    all_candidates: list[_ChapterCandidate],
    *,
    opf_dir: str,
) -> tuple[list[TocEntry], dict[int, str]]:
    """Map raw TOC nodes to final 0-based section indices and infer chapter titles."""
    path_to_sec_idx: dict[str, int] = {}
    lower_to_sec_idx: dict[str, int] = {}
    basename_to_sec_idx: dict[str, int | None] = {}

    def _register_candidate_paths(cand: _ChapterCandidate, sec_idx: int, *, overwrite: bool) -> None:
        item = cand.item
        for raw_p in (item.zip_path, item.opf_href):
            norm = _normalize_internal_path(raw_p)
            stripped = _strip_leading_parent_segments(norm)
            aliases = [norm, stripped]
            if opf_dir and stripped and not stripped.startswith(f"{opf_dir}/"):
                aliases.append(_normalize_internal_path(stripped, opf_dir))
            if opf_dir and stripped.startswith(f"{opf_dir}/"):
                aliases.append(stripped[len(opf_dir) + 1 :])
            for alias in aliases:
                if not alias:
                    continue
                if overwrite or alias not in path_to_sec_idx:
                    path_to_sec_idx[alias] = sec_idx
                if overwrite or alias.lower() not in lower_to_sec_idx:
                    lower_to_sec_idx[alias.lower()] = sec_idx

        bname = posixpath.basename(item.zip_path or item.opf_href).lower()
        if bname:
            if bname not in basename_to_sec_idx:
                basename_to_sec_idx[bname] = sec_idx
            elif basename_to_sec_idx[bname] != sec_idx:
                basename_to_sec_idx[bname] = None

    kept_id_map: dict[int, int] = {}
    for sec_idx, cand in enumerate(kept_candidates):
        kept_id_map[id(cand)] = sec_idx
        _register_candidate_paths(cand, sec_idx, overwrite=True)

    # Map any skipped wrapper spine items to the nearest following kept chapter index.
    next_kept_idx = 0
    for cand in all_candidates:
        if id(cand) in kept_id_map:
            next_kept_idx = kept_id_map[id(cand)]
        else:
            fallback_idx = min(next_kept_idx, max(0, len(kept_candidates) - 1))
            _register_candidate_paths(cand, fallback_idx, overwrite=False)

    def _resolve_href_to_index(href: str, base_dir: str) -> int | None:
        if not href:
            return None
        keys = _candidate_lookup_keys(href, base_dir=base_dir, opf_dir=opf_dir)
        for k in keys:
            if k in path_to_sec_idx:
                return path_to_sec_idx[k]
        for k in keys:
            if k.lower() in lower_to_sec_idx:
                return lower_to_sec_idx[k.lower()]
        cleaned = _clean_href_path(href)
        if cleaned:
            bname = posixpath.basename(cleaned).lower()
            b_idx = basename_to_sec_idx.get(bname)
            if b_idx is not None:
                return b_idx
        return None

    toc_title_unfragmented: dict[int, str] = {}
    toc_title_any: dict[int, str] = {}

    def _convert_node(node: _RawTocNode, level: int) -> TocEntry | None:
        direct_idx = _resolve_href_to_index(node.href, node.base_dir)
        child_entries: list[TocEntry] = []
        for child in node.children:
            converted = _convert_node(child, level + 1)
            if converted is not None:
                child_entries.append(converted)

        sec_idx = direct_idx
        if sec_idx is None and child_entries:
            sec_idx = child_entries[0].section_index
        if sec_idx is None:
            return None

        clean_title = " ".join(node.title.split()).strip() or f"Chapter {sec_idx + 1}"

        # Record preferred chapter title when this node explicitly links to the section
        # (ignoring pure group headers whose href was empty or synthesized from their first child).
        is_synthesized_group = bool(
            node.children
            and node.href
            and node.children[0].href
            and node.href.strip() == node.children[0].href.strip()
            and "#" in node.href
        )
        if direct_idx is not None and not is_synthesized_group:
            if not _is_generic_chapter_title(clean_title):
                has_fragment = "#" in node.href
                if not has_fragment and direct_idx not in toc_title_unfragmented:
                    toc_title_unfragmented[direct_idx] = clean_title
                if direct_idx not in toc_title_any:
                    toc_title_any[direct_idx] = clean_title

        return TocEntry(
            title=clean_title,
            section_index=sec_idx,
            level=level,
            children=child_entries,
        )

    toc_entries: list[TocEntry] = []
    for root_node in raw_toc:
        converted = _convert_node(root_node, 0)
        if converted is not None:
            toc_entries.append(converted)

    section_titles: dict[int, str] = {}
    for sec_idx in range(len(kept_candidates)):
        if sec_idx in toc_title_unfragmented:
            section_titles[sec_idx] = toc_title_unfragmented[sec_idx]
        elif sec_idx in toc_title_any:
            section_titles[sec_idx] = toc_title_any[sec_idx]

    return toc_entries, section_titles


def _collect_covered_sections(entries: list[TocEntry], out: set[int]) -> None:
    for entry in entries:
        out.add(entry.section_index)
        if entry.children:
            _collect_covered_sections(entry.children, out)


def _ensure_complete_toc(toc: list[TocEntry], sections: list[DocumentSection]) -> list[TocEntry]:
    """Ensure `toc` provides navigation for all sections even if the EPUB's TOC is empty or partial."""
    if not sections:
        return []
    if not toc:
        return [
            TocEntry(title=sec.title, section_index=sec.index, level=0)
            for sec in sections
        ]

    covered: set[int] = set()
    _collect_covered_sections(toc, covered)
    missing = [sec for sec in sections if sec.index not in covered]
    if not missing:
        return toc

    augmented = list(toc)
    for sec in missing:
        new_entry = TocEntry(title=sec.title, section_index=sec.index, level=0)
        insert_at = len(augmented)
        for idx, existing in enumerate(augmented):
            if existing.section_index > sec.index:
                insert_at = idx
                break
        augmented.insert(insert_at, new_entry)
    return augmented


def parse_epub(
    file_path: str | Path,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
    include_image_alts: bool = True,
) -> ParsedDocument:
    """Parse an EPUB 2 or EPUB 3 file offline into a structured `ParsedDocument`.

    Args:
        file_path: Path to the `.epub` archive on disk.
        max_chars: Maximum character length per sentence-bounded `SpeechChunk`.
        include_image_alts: When True, emit `"Figure: <alt>"` caption blocks for
            embedded images that carry descriptive alt text.

    Returns:
        A `ParsedDocument` containing book metadata, chapters in OPF spine order,
        sentence-bounded speech chunks, embedded images, and hierarchical TOC.

    Raises:
        DocumentParseError: If the file does not exist, is corrupt, or is not a valid EPUB.
    """
    resolved_path = Path(file_path).expanduser().resolve()
    if not resolved_path.is_file():
        raise DocumentParseError(f"EPUB file not found: {resolved_path}")

    try:
        zf_ctx = zipfile.ZipFile(resolved_path, "r")
    except (zipfile.BadZipFile, OSError, EOFError) as exc:
        raise DocumentParseError(f"Invalid or corrupt EPUB archive '{resolved_path}': {exc}") from exc

    with zf_ctx as zf:
        opf_zip_path, zip_lower_map = _locate_opf_in_zip(zf)
        try:
            pkg = _load_via_zip_opf_fallback(zf, opf_zip_path, zip_lower_map)
        except Exception:  # noqa: BLE001 - fall back to ebooklib only if direct OPF parse fails
            pkg = _load_via_ebooklib(resolved_path, zf, opf_zip_path, zip_lower_map)

        all_candidates: list[_ChapterCandidate] = [
            _extract_chapter_content(
                spine_item,
                pkg,
                max_chars=max_chars,
                include_image_alts=include_image_alts,
            )
            for spine_item in pkg.spine_items
        ]
        # Detach the open ZipFile handle from lazy archive items before closing `zf`.
        for arch_item in pkg.path_lookup.values():
            arch_item._zf = None

    if not all_candidates:
        raise DocumentParseError(f"No readable chapters found in EPUB: {resolved_path}")

    non_empty_candidates = [c for c in all_candidates if not c.is_empty_or_nav_wrapper]
    if non_empty_candidates:
        kept_candidates = non_empty_candidates
    else:
        # Preserve at least one DocumentSection for minimal-text valid EPUBs.
        non_nav = [c for c in all_candidates if not c.item.is_nav_item]
        kept_candidates = [non_nav[0]] if non_nav else [all_candidates[0]]

    toc_entries, toc_section_titles = _build_toc_and_section_titles(
        pkg.raw_toc,
        kept_candidates,
        all_candidates,
        opf_dir=pkg.opf_dir,
    )

    sections: list[DocumentSection] = []
    for sec_idx, cand in enumerate(kept_candidates):
        title = (
            toc_section_titles.get(sec_idx)
            or cand.html_heading
            or cand.html_title
            or f"Chapter {sec_idx + 1}"
        )
        needs_ocr = any(
            img.data is not None and (not img.alt or _is_generic_alt(img.alt))
            for img in cand.images
        )
        sections.append(
            DocumentSection(
                index=sec_idx,
                title=title,
                page_number=None,
                paragraphs=cand.paragraphs,
                chunks=cand.chunks,
                images=cand.images,
                needs_ocr=needs_ocr,
                ocr_applied=False,
            )
        )

    final_toc = _ensure_complete_toc(toc_entries, sections)

    metadata = DocumentMetadata(
        title=pkg.title or resolved_path.stem,
        format=DocumentFormat.EPUB,
        file_path=resolved_path,
        author=", ".join(pkg.creators) if pkg.creators else "Unknown Author",
        language=pkg.language or "en",
        page_count=None,
        chapter_count=len(sections),
        cover_image=pkg.cover_image,
        publisher=pkg.publisher,
        description=pkg.description,
    )

    return ParsedDocument(
        metadata=metadata,
        sections=sections,
        toc=final_toc,
    )


def _invoke_ocr_image_bytes(image_bytes: bytes, *, max_chunk_chars: int) -> dict[str, Any]:
    """Call `ocr_image_bytes`, honoring monkeypatches on either `epub_parser` or `firecrawl_ocr`."""
    fn = (
        ocr_image_bytes
        if ocr_image_bytes is not _ORIG_OCR_IMAGE_BYTES
        else _firecrawl_ocr.ocr_image_bytes
    )
    return fn(image_bytes, max_chunk_chars=max_chunk_chars)


def ocr_epub_section_images(
    section: DocumentSection,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
) -> DocumentSection:
    """Run local OCR on unlabeled/unprocessed embedded images in an EPUB section.

    For each `EmbeddedImage` in `section.images` with raw `data` bytes and no
    `ocr_text` yet, invokes `app.firecrawl_ocr.ocr_image_bytes(...)`, stores
    extracted text on `img.ocr_text`, and appends consistent `ParagraphBlock(kind="ocr")`
    and `SpeechChunk(is_ocr=True)` entries onto `section`.
    """
    new_raw_blocks: list[tuple[BlockKind, int, str]] = []
    any_ocr_succeeded = False
    errors: list[str] = []

    for img in section.images:
        if not img.data or img.ocr_text:
            continue

        result = _invoke_ocr_image_bytes(img.data, max_chunk_chars=max_chars)
        if not result.get("success"):
            errors.append(result.get("message") or "Local OCR failed.")
            continue

        any_ocr_succeeded = True
        raw_text = result.get("text")
        if isinstance(raw_text, str) and raw_text.strip():
            img.ocr_text = raw_text
            new_raw_blocks.append(("ocr", 0, raw_text))

    if errors and not any_ocr_succeeded:
        raise DocumentParseError(errors[0])

    if new_raw_blocks:
        new_paras, new_chunks = build_paragraphs_and_chunks(
            new_raw_blocks,
            max_chars=max_chars,
            is_ocr=True,
        )
        para_offset = len(section.paragraphs)
        chunk_offset = len(section.chunks)

        for para in new_paras:
            section.paragraphs.append(
                ParagraphBlock(
                    index=para.index + para_offset,
                    text=para.text,
                    kind="ocr",
                    heading_level=0,
                    chunk_indices=[ci + chunk_offset for ci in para.chunk_indices],
                )
            )

        for chunk in new_chunks:
            section.chunks.append(
                SpeechChunk(
                    chunk_index=chunk.chunk_index + chunk_offset,
                    text=chunk.text,
                    paragraph_index=chunk.paragraph_index + para_offset,
                    is_heading=False,
                    is_ocr=True,
                )
            )
        section.invalidate_search_cache()

    if any_ocr_succeeded:
        section.ocr_applied = True
        section.needs_ocr = bool(errors)

    return section


__all__ = [
    "ocr_epub_section_images",
    "parse_epub",
]
