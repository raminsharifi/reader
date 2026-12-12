"""Headless document, library, and speech service for the native reader."""

from __future__ import annotations

import base64
import io
import json
import os
import sys
import tempfile
import threading
import wave
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass
from functools import lru_cache
from pathlib import Path

import numpy as np

from app.firecrawl_ocr import detect_ocr_engines
from app.text_chunker import chunk_text_for_speech
from app.tts_engine import SAMPLE_RATE, has_local_weights
from desktop_reader.library_store import LibraryStore
from desktop_reader.models import DocumentFormat, DocumentSection, ParsedDocument
from desktop_reader.parsers import open_document
from desktop_reader.speech import ModelProgress, SpeechTarget, configure_speech, list_speech_catalog


def encode(data: bytes | None) -> str:
    return base64.b64encode(data).decode("ascii") if data else ""


def section_payload(section: DocumentSection) -> dict:
    return {
        "index": section.index,
        "title": section.title,
        "page_number": section.page_number,
        # The reader reconstructs paragraphs from indexed chunks. Only
        # unchunked blocks need a separate text copy in the wire format.
        "paragraphs": [
            {
                "kind": block.kind,
                "heading_level": block.heading_level,
                "chunk_indices": block.chunk_indices,
                "text": "" if block.chunk_indices else block.text,
            }
            for block in section.paragraphs
        ],
        "chunks": [{"text": chunk.text, "is_ocr": chunk.is_ocr} for chunk in section.chunks],
        "needs_ocr": section.needs_ocr,
        "ocr_applied": section.ocr_applied,
    }


@lru_cache(maxsize=32)
def narration(text: str, voice: str, lang: str, speed: float, target: SpeechTarget = SpeechTarget()) -> bytes:
    return target.synthesize(text, voice, lang, speed)


def export_wav(args: dict, progress) -> dict:
    target = Path(args["path"]).expanduser()
    texts = args["texts"]
    if not texts:
        raise ValueError("There is no text to export.")
    speech_target = SpeechTarget.from_request(args)
    target.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".phonon-export-", delete=False) as temp:
            temporary = Path(temp.name)
            with wave.open(temp, "wb") as output:
                output.setparams((1, 2, SAMPLE_RATE, 0, "NONE", "not compressed"))
                for index, text in enumerate(texts):
                    audio = narration(text, args["voice"], args["lang"], args["speed"], speech_target)
                    with wave.open(io.BytesIO(audio), "rb") as source:
                        frames = source.readframes(source.getnframes())
                        rate = source.getframerate()
                    if rate != SAMPLE_RATE and frames:
                        samples = np.frombuffer(frames, dtype="<i2")
                        count = round(len(samples) * SAMPLE_RATE / rate)
                        frames = np.interp(
                            np.linspace(0, len(samples) - 1, count),
                            np.arange(len(samples)),
                            samples,
                        ).astype("<i2").tobytes()
                    if index:
                        output.writeframes(b"\0\0" * round(SAMPLE_RATE * 0.22))
                    output.writeframes(frames)
                    progress(index + 1, len(texts))
        temporary.replace(target)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return {"path": str(target)}


@dataclass(slots=True)
class _Book:
    document: ParsedDocument
    fingerprint: tuple
    ocr_text: dict[int, str]

    def can_retain(self) -> bool:
        # Keep only one inactive book. Bound image-heavy EPUBs and large
        # extracted texts independently of their compressed file sizes.
        doc = self.document
        return (
            len(doc.sections) <= 2000
            and doc.total_chunks <= 40000
            and sum(len(s.paragraphs) + len(s.images) for s in doc.sections) <= 40000
            and sum(s.char_count for s in doc.sections) <= 4_000_000
            and sum(len(p.text) for s in doc.sections for p in s.paragraphs) <= 4_000_000
            and len(doc.metadata.cover_image or b"") + sum(
                len(image.data or b"") for s in doc.sections for image in s.images
            ) <= 12_000_000
        )


def _fingerprint(path: Path) -> tuple:
    info = path.stat()
    return path, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


class DocumentService:
    def __init__(self, library: LibraryStore) -> None:
        self.library = library
        self._active: _Book | None = None
        self._previous: _Book | None = None
        self.document_id = 0

    def _load(self, filename: str) -> _Book:
        path = Path(filename).expanduser().resolve()
        key = _fingerprint(path)
        for book in (self._active, self._previous):
            if book is not None and book.fingerprint == key:
                return book
        return _Book(open_document(path), key, {})

    def recent(self) -> list[dict]:
        return [asdict(entry) for entry in self.library.list_recent()]

    def execute(self, op: str, args: dict, model_progress: ModelProgress | None = None) -> dict:
        if op == "init":
            preferences = self.library.get_preferences()
            selection = SpeechTarget.from_request({"backend": preferences.get("speech_backend", ""),
                                                   "model": preferences.get("speech_model", {})})
            return {
                "preferences": preferences,
                "recent": self.recent(),
                "ocr_engines": detect_ocr_engines(),
                "weights_ready": has_local_weights(),
                "selected_model_cached": selection.local_model.available() if selection.local_model else False,
            }
        if op == "configure_speech":
            configured = configure_speech(args.get("backend", ""), args.get("repo", ""), model_progress)
            self.library.update_preferences(**configured)
            return {"preferences": configured, "weights_ready": has_local_weights()}
        if op == "list_speech_models":
            return {"models": list_speech_catalog(args.get("backend", ""))}
        if op == "chunk_selection":
            return {"texts": [chunk["text"] for chunk in chunk_text_for_speech(args["text"], pack_sentences=False)]}
        if op == "preferences":
            self.library.update_preferences(**args)
            return {}
        if op == "position":
            self.library.update_position(args["path"], args["section"], args["chunk"])
            return {}
        if op == "remove_recent":
            self.library.remove_entry(args["path"])
            self._previous = None
            return {"recent": self.recent()}
        if op == "open":
            book = self._load(args["path"])
            document = book.document
            preferences = self.library.get_preferences()
            entry = self.library.upsert_document(
                document, voice=preferences["voice"], speed=preferences["speed"],
                preserve_position=True,
            )
            meta = document.metadata
            result = {
                "id": args["document"],
                "path": str(meta.file_path),
                "title": meta.title,
                "author": meta.author,
                "publisher": meta.publisher,
                "format": meta.format.value,
                "language": meta.language,
                "cover": encode(meta.cover_image),
                "sections": [section_payload(section) for section in document.sections],
                "toc": [asdict(item) for item in document.toc],
                "entry": asdict(entry),
                "recent": self.recent(),
            }
            if self._active is not book:
                old = self._active
                self._previous = old if old and old.fingerprint[0] != book.fingerprint[0] and old.can_retain() else None
                self._active = book
            self.document_id = args["document"]
            return result

        if self._active is None or self.document_id != args.get("document"):
            raise ValueError("The document has changed.")
        document = self._active.document
        path = document.metadata.file_path

        if op == "bookmark":
            self.library.add_bookmark(path, args["section"], args["chunk"], args["label"])
        elif op == "remove_bookmark":
            self.library.remove_bookmark(path, args["section"], args["chunk"])
        elif op == "search":
            return {"hits": [asdict(hit) for hit in document.search(args["query"])]}
        elif op == "render":
            from desktop_reader.parsers.pdf_parser import render_pdf_page_png

            return {"image": encode(render_pdf_page_png(path, args["section"], scale=args["scale"]))}
        elif op == "ocr":
            index = args["section"]
            section = document.sections[index]
            if document.metadata.format == DocumentFormat.PDF:
                from desktop_reader.parsers.pdf_parser import ocr_pdf_page_section

                section = ocr_pdf_page_section(
                    path, section, page_count=len(document.sections), recognized_pages=self._active.ocr_text,
                )
            else:
                from desktop_reader.parsers.epub_parser import ocr_epub_section_images

                section = ocr_epub_section_images(section)
            document.sections[index] = section
            return {"section": section_payload(section)}
        else:
            raise ValueError(f"Unknown document operation: {op}")
        entry = self.library.get_entry(path)
        return {"bookmarks": [asdict(bookmark) for bookmark in entry.bookmarks] if entry else []}


def main() -> None:
    os.environ.update(PHONON_OFFLINE="true", HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    protocol = sys.stdout
    sys.stdout = sys.stderr
    output_lock = threading.Lock()
    library_path = os.environ.get("PHONON_LIBRARY_PATH")
    service = DocumentService(LibraryStore(Path(library_path) if library_path else None))

    def emit(message: dict) -> None:
        with output_lock:
            protocol.write(json.dumps(message, ensure_ascii=False) + "\n")
            protocol.flush()

    def execute(request: dict) -> None:
        request_id = request["id"]
        try:
            op, args = request["op"], request.get("args", {})
            if op == "synthesize":
                result = {"wav": encode(narration(
                    args["text"], args["voice"], args["lang"], args["speed"], SpeechTarget.from_request(args),
                ))}
            elif op == "export":
                result = export_wav(
                    args, lambda done, total: emit({"id": request_id, "progress": [done, total]}),
                )
            elif op == "configure_speech":
                result = service.execute(op, args, lambda phase, percent: emit({
                    "id": request_id, "model_progress": {"phase": phase, "percent": percent},
                }))
            else:
                result = service.execute(op, args)
            emit({"id": request_id, "result": result})
        except Exception as exc:
            emit({"id": request_id, "error": str(exc) or type(exc).__name__})

    with (
        ThreadPoolExecutor(max_workers=1) as documents,
        ThreadPoolExecutor(max_workers=1) as speech,
        ThreadPoolExecutor(max_workers=1) as exports,
        ThreadPoolExecutor(max_workers=1) as model_setup,
    ):
        lanes = {
            "synthesize": speech, "export": exports,
            "configure_speech": model_setup, "list_speech_models": model_setup,
        }
        for line in sys.stdin:
            request = json.loads(line)
            lanes.get(request["op"], documents).submit(execute, request)


if __name__ == "__main__":
    main()
