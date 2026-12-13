"""Headless document, library, and speech service for the native reader."""

from __future__ import annotations

import base64
import io
import json
import os
import struct
import sys
import tempfile
import threading
import wave
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np

from app.firecrawl_ocr import detect_ocr_engines
from app.text_chunker import chunk_text_strings
from app.tts_engine import SAMPLE_RATE, has_local_weights, singleflight_lru
from desktop_reader.library_store import LibraryStore
from desktop_reader.models import DocumentFormat, DocumentSection, EmbeddedImage, ParsedDocument, TocEntry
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
                "chunk_indices": list(block.chunk_indices),
                "text": "" if block.chunk_indices else block.text,
            }
            for block in section.paragraphs
        ],
        "chunks": [{"text": chunk.text, "is_ocr": chunk.is_ocr} for chunk in section.chunks],
        "needs_ocr": section.needs_ocr,
        "ocr_applied": section.ocr_applied,
    }


def _toc_payload(entries: list[TocEntry]) -> list[dict]:
    return [
        {
            "title": entry.title,
            "section_index": entry.section_index,
            "level": entry.level,
            "children": _toc_payload(entry.children) if entry.children else [],
        }
        for entry in entries
    ]


def _clone_section_payload(payload: dict) -> dict:
    return {
        "index": payload["index"],
        "title": payload["title"],
        "page_number": payload["page_number"],
        "paragraphs": [
            {
                "kind": p["kind"],
                "heading_level": p["heading_level"],
                "chunk_indices": list(p["chunk_indices"]),
                "text": p["text"],
            }
            for p in payload["paragraphs"]
        ],
        "chunks": [
            {"text": c["text"], "is_ocr": c["is_ocr"]}
            for c in payload["chunks"]
        ],
        "needs_ocr": payload["needs_ocr"],
        "ocr_applied": payload["ocr_applied"],
    }


def _clone_toc_payload(entries: list[dict]) -> list[dict]:
    return [
        {
            "title": entry["title"],
            "section_index": entry["section_index"],
            "level": entry["level"],
            "children": _clone_toc_payload(entry["children"]) if entry["children"] else [],
        }
        for entry in entries
    ]


_DEFAULT_SPEECH_TARGET = SpeechTarget()


@singleflight_lru(maxsize=32)
def _narration_cached(
    text: str,
    voice: str,
    lang: str,
    speed: float,
    target: SpeechTarget,
) -> bytes:
    return target.synthesize(text, voice, lang, speed)


def narration(
    text: str,
    voice: str,
    lang: str,
    speed: float,
    target: SpeechTarget = _DEFAULT_SPEECH_TARGET,
) -> bytes:
    """Synthesize or return cached WAV bytes, coalescing concurrent identical requests."""
    return _narration_cached(text, voice, lang, float(speed), target)


narration.cache_clear = _narration_cached.cache_clear  # type: ignore[attr-defined]


def _extract_wav_pcm16_frames(audio: bytes) -> tuple[bytes, int]:
    """Slice raw PCM16 mono frames directly from canonical 44-byte RIFF WAVs.

    Why: `encode_pcm_to_wav` always emits a standard 44-byte PCM16 mono header;
    direct byte slicing avoids per-sentence `io.BytesIO` + `wave.open` overhead
    during multi-hundred-sentence chapter exports, falling back cleanly for
    non-standard chunk layouts.
    """
    if (
        len(audio) >= 44
        and audio[:4] == b"RIFF"
        and audio[8:16] == b"WAVEfmt "
        and audio[36:40] == b"data"
    ):
        fmt_size, audio_fmt, channels, rate, _, _, bits = struct.unpack_from("<IHHIIHH", audio, 16)
        if fmt_size == 16 and audio_fmt == 1 and channels == 1 and bits == 16:
            (data_size,) = struct.unpack_from("<I", audio, 40)
            if 44 + data_size <= len(audio):
                return audio[44 : 44 + (data_size & ~1)], rate
    with wave.open(io.BytesIO(audio), "rb") as source:
        return source.readframes(source.getnframes()), source.getframerate()


def export_wav(args: dict, progress) -> dict:
    target = Path(args["path"]).expanduser()
    texts = args["texts"]
    if not texts:
        raise ValueError("There is no text to export.")
    speech_target = SpeechTarget.from_request(args)
    target.parent.mkdir(parents=True, exist_ok=True)
    # Preallocate inter-sentence silence padding once outside the synthesis loop.
    silence_gap = b"\x00\x00" * round(SAMPLE_RATE * 0.22)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".phonon-export-", delete=False) as temp:
            temporary = Path(temp.name)
            with wave.open(temp, "wb") as output:
                output.setparams((1, 2, SAMPLE_RATE, 0, "NONE", "not compressed"))
                for index, text in enumerate(texts):
                    audio = narration(text, args["voice"], args["lang"], args["speed"], speech_target)
                    frames, rate = _extract_wav_pcm16_frames(audio)
                    if rate != SAMPLE_RATE and frames:
                        samples = np.frombuffer(frames, dtype="<i2")
                        count = round(len(samples) * SAMPLE_RATE / rate)
                        frames = np.interp(
                            np.linspace(0, len(samples) - 1, count),
                            np.arange(len(samples)),
                            samples,
                        ).astype("<i2").tobytes()
                    if index:
                        output.writeframes(silence_gap)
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
    cover_b64: str
    section_payloads: list[dict]
    toc_payload: list[dict]
    ocr_lock: threading.Lock = field(default_factory=threading.Lock)
    _retainable: bool | None = None

    @classmethod
    def from_document(cls, document: ParsedDocument, fingerprint: tuple) -> _Book:
        """Precompute wire payloads once so book switches/reopens return in O(1)."""
        return cls(
            document=document,
            fingerprint=fingerprint,
            ocr_text={},
            cover_b64=encode(document.metadata.cover_image),
            section_payloads=[section_payload(section) for section in document.sections],
            toc_payload=_toc_payload(document.toc),
        )

    def can_retain(self) -> bool:
        """Bound inactive-book memory in a single short-circuiting pass (cached until OCR)."""
        if self._retainable is not None:
            return self._retainable

        doc = self.document
        if len(doc.sections) > 2000:
            self._retainable = False
            return False

        image_bytes = len(doc.metadata.cover_image) if doc.metadata.cover_image else 0
        if image_bytes > 12_000_000:
            self._retainable = False
            return False

        total_chunks = 0
        total_blocks_and_images = 0
        chunk_chars = 0
        para_chars = 0
        for sec in doc.sections:
            chunks = sec.chunks
            paras = sec.paragraphs
            imgs = sec.images
            total_chunks += len(chunks)
            total_blocks_and_images += len(paras) + len(imgs)
            if total_chunks > 40000 or total_blocks_and_images > 40000:
                self._retainable = False
                return False
            for ch in chunks:
                chunk_chars += len(ch.text)
            if chunk_chars > 4_000_000:
                self._retainable = False
                return False
            for para in paras:
                para_chars += len(para.text)
            if para_chars > 4_000_000:
                self._retainable = False
                return False
            for img in imgs:
                if img.data:
                    image_bytes += len(img.data)
            if image_bytes > 12_000_000:
                self._retainable = False
                return False

        self._retainable = True
        return True


def _clone_section_for_ocr(section: DocumentSection) -> DocumentSection:
    """Copy mutable section lists so OCR runs outside `_state_lock` without cross-thread mutation."""
    return DocumentSection(
        index=section.index,
        title=section.title,
        page_number=section.page_number,
        paragraphs=list(section.paragraphs),
        chunks=list(section.chunks),
        images=[
            EmbeddedImage(
                index=img.index,
                name=img.name,
                alt=img.alt,
                media_type=img.media_type,
                data=img.data,
                ocr_text=img.ocr_text,
            )
            for img in section.images
        ],
        needs_ocr=section.needs_ocr,
        ocr_applied=section.ocr_applied,
    )


def _fingerprint(path: Path) -> tuple:
    info = path.stat()
    return path, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


class DocumentService:
    def __init__(self, library: LibraryStore) -> None:
        self.library = library
        self._state_lock = threading.RLock()
        self._open_lock = threading.Lock()
        self._pending_opens = 0
        self._open_idle = threading.Event()
        self._open_idle.set()
        self._active: _Book | None = None
        self._previous: _Book | None = None
        self.document_id = 0

    def mark_open_queued(self) -> None:
        """Clear `_open_idle` before dispatching `open` so pipelined `render`/`position` preserve ordering."""
        with self._open_lock:
            self._pending_opens += 1
            self._open_idle.clear()

    def mark_open_done(self) -> None:
        """Signal waiting `render`/`position` lanes once all in-flight `open` transitions complete."""
        with self._open_lock:
            self._pending_opens = max(0, self._pending_opens - 1)
            if self._pending_opens == 0:
                self._open_idle.set()

    def _load(self, filename: str) -> _Book:
        path = Path(filename).expanduser().resolve()
        key = _fingerprint(path)
        with self._state_lock:
            for book in (self._active, self._previous):
                if book is not None and book.fingerprint == key:
                    return book
        return _Book.from_document(open_document(path), key)

    def recent(self) -> list[dict]:
        return [asdict(entry) for entry in self.library.list_recent()]

    def execute(
        self,
        op: str,
        args: dict,
        model_progress: ModelProgress | None = None,
        *,
        _open_prequeued: bool = False,
    ) -> dict:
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
            current_prefs = self.library.get_preferences()
            configured = configure_speech(args.get("backend", ""), args.get("repo", ""), model_progress)
            new_model = configured.get("speech_model")
            if (
                isinstance(new_model, dict)
                and new_model
                and configured.get("speech_backend", "") == current_prefs.get("speech_backend", "")
                and new_model.get("repo") == (current_prefs.get("speech_model") or {}).get("repo")
            ):
                existing_voice = str(current_prefs.get("speech_model_voice") or "").strip()
                if existing_voice and existing_voice != "default":
                    if (
                        new_model.get("engine") == "phonon"
                        or existing_voice in (new_model.get("voices") or ())
                    ):
                        configured["speech_model_voice"] = existing_voice
            self.library.update_preferences(**configured)
            return {"preferences": configured, "weights_ready": has_local_weights()}
        if op == "list_speech_models":
            return {"models": list_speech_catalog(args.get("backend", ""))}
        if op == "chunk_selection":
            return {"texts": chunk_text_strings(args["text"], pack_sentences=False)}
        if op == "preferences":
            self.library.update_preferences(**args)
            return {}
        if op == "position":
            # Wait only if an `open` is in-flight so pipelined `open` -> `position` preserves
            # ordering without ever blocking behind `render` or `ocr`.
            self._open_idle.wait()
            self.library.update_position(args["path"], args["section"], args["chunk"])
            return {}
        if op == "remove_recent":
            self.library.remove_entry(args["path"])
            with self._state_lock:
                self._previous = None
            return {"recent": self.recent()}
        if op == "open":
            if not _open_prequeued:
                self.mark_open_queued()
            try:
                book = self._load(args["path"])
                document = book.document
                preferences = self.library.get_preferences()
                entry = self.library.upsert_document(
                    document, voice=preferences["voice"], speed=preferences["speed"],
                    preserve_position=True,
                )
                meta = document.metadata
                with self._state_lock:
                    if self._active is not book:
                        old = self._active
                        self._previous = (
                            old
                            if old and old.fingerprint[0] != book.fingerprint[0] and old.can_retain()
                            else None
                        )
                        self._active = book
                    self.document_id = args["document"]
                    sections_snapshot = [_clone_section_payload(s) for s in book.section_payloads]
                    toc_snapshot = _clone_toc_payload(book.toc_payload)
                return {
                    "id": args["document"],
                    "path": str(meta.file_path),
                    "title": meta.title,
                    "author": meta.author,
                    "publisher": meta.publisher,
                    "format": meta.format.value,
                    "language": meta.language,
                    "cover": book.cover_b64,
                    "sections": sections_snapshot,
                    "toc": toc_snapshot,
                    "entry": asdict(entry),
                    "recent": self.recent(),
                }
            finally:
                self.mark_open_done()

        if op == "render":
            # Wait only if an `open` is currently transitioning `document_id`, allowing
            # page rendering to run concurrently with `ocr`, `chunk_selection`, and `position`.
            self._open_idle.wait()

        with self._state_lock:
            active_book = self._active
            active_doc_id = self.document_id
        if active_book is None or active_doc_id != args.get("document"):
            raise ValueError("The document has changed.")
        document = active_book.document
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
            with active_book.ocr_lock:
                with self._state_lock:
                    base_section = document.sections[index]
                    page_count = len(document.sections)
                working_section = _clone_section_for_ocr(base_section)
                if document.metadata.format == DocumentFormat.PDF:
                    from desktop_reader.parsers.pdf_parser import ocr_pdf_page_section

                    working_section = ocr_pdf_page_section(
                        path,
                        working_section,
                        page_count=page_count,
                        recognized_pages=active_book.ocr_text,
                    )
                else:
                    from desktop_reader.parsers.epub_parser import ocr_epub_section_images

                    working_section = ocr_epub_section_images(working_section)
                working_section.invalidate_search_cache()
                updated_payload = section_payload(working_section)
                with self._state_lock:
                    document.sections[index] = working_section
                    active_book.section_payloads[index] = updated_payload
                    active_book._retainable = None
            return {"section": _clone_section_payload(updated_payload)}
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

    def execute(request: dict, open_prequeued: bool = False) -> None:
        request_id = None
        delegated_open_release = False
        try:
            request_id = request["id"]
            op = request["op"]
            raw_args = request.get("args")
            args = raw_args if isinstance(raw_args, dict) else {}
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
                if open_prequeued and op == "open":
                    delegated_open_release = True
                result = service.execute(op, args, _open_prequeued=delegated_open_release)
            emit({"id": request_id, "result": result})
        except Exception as exc:
            if request_id is not None:
                emit({"id": request_id, "error": str(exc) or type(exc).__name__})
        finally:
            if open_prequeued and not delegated_open_release:
                service.mark_open_done()

    # Why: Isolate stateless text chunking, fast library persistence, and PDF page
    # rendering from heavy `open`/`ocr` operations on `documents` to eliminate
    # head-of-line p99 latency spikes during active reading and OCR.
    with (
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-doc") as documents,
        ThreadPoolExecutor(max_workers=2, thread_name_prefix="reader-text") as text_ops,
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-lib") as library_ops,
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-render") as render_ops,
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-speech") as speech,
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-export") as exports,
        ThreadPoolExecutor(max_workers=1, thread_name_prefix="reader-model") as model_setup,
    ):
        lanes = {
            "chunk_selection": text_ops,
            "preferences": library_ops,
            "position": library_ops,
            "render": render_ops,
            "synthesize": speech,
            "export": exports,
            "configure_speech": model_setup,
            "list_speech_models": model_setup,
        }
        for line in sys.stdin:
            if not line.strip():
                continue
            try:
                request = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(request, dict):
                continue
            op_name = request.get("op")
            is_open = op_name == "open"
            if is_open:
                service.mark_open_queued()
            lane = lanes.get(op_name, documents) if isinstance(op_name, str) else documents
            try:
                lane.submit(execute, request, is_open)
            except BaseException:
                if is_open:
                    service.mark_open_done()
                raise


if __name__ == "__main__":
    main()
