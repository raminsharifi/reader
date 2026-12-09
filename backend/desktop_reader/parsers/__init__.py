"""Document parsers for standalone EPUB and PDF reading."""

from __future__ import annotations

from pathlib import Path

from app.text_chunker import DEFAULT_MAX_CHARS
from desktop_reader.models import DocumentFormat, ParsedDocument


class DocumentParseError(RuntimeError):
    """Raised when an EPUB or PDF file cannot be opened or parsed."""


class UnsupportedDocumentError(DocumentParseError):
    """Raised when a file extension is neither .epub nor .pdf."""


def detect_document_format(file_path: str | Path) -> DocumentFormat:
    """Detect whether a file path is an EPUB or PDF based on extension or magic bytes."""
    path = Path(file_path)
    ext = path.suffix.lower()
    if ext == ".epub":
        return DocumentFormat.EPUB
    if ext == ".pdf":
        return DocumentFormat.PDF

    if path.is_file():
        try:
            with path.open("rb") as stream:
                header = stream.read(8)
        except OSError:
            header = b""
        if header.startswith(b"%PDF-"):
            return DocumentFormat.PDF
        if header.startswith(b"PK\x03\x04"):
            return DocumentFormat.EPUB

    raise UnsupportedDocumentError(
        f"Unsupported file format '{ext or path.name}'. Please open an .epub or .pdf file."
    )


def open_document(
    file_path: str | Path,
    *,
    max_chars: int = DEFAULT_MAX_CHARS,
) -> ParsedDocument:
    """Parse an EPUB or PDF file into a structured ParsedDocument."""
    path = Path(file_path).expanduser().resolve()
    if not path.is_file():
        raise DocumentParseError(f"File not found: {path}")

    fmt = detect_document_format(path)
    if fmt == DocumentFormat.EPUB:
        from desktop_reader.parsers.epub_parser import parse_epub

        return parse_epub(path, max_chars=max_chars)
    if fmt == DocumentFormat.PDF:
        from desktop_reader.parsers.pdf_parser import parse_pdf

        return parse_pdf(path, max_chars=max_chars)

    raise UnsupportedDocumentError(f"Unsupported format: {fmt}")


__all__ = [
    "DocumentParseError",
    "UnsupportedDocumentError",
    "detect_document_format",
    "open_document",
]
