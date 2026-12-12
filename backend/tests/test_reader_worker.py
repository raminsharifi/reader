"""Verify the headless WAV export consumed by the native reader."""

import io
import wave

import pytest

from desktop_reader import worker


def test_export_is_atomic_and_reports_progress(tmp_path, monkeypatch):
    audio = io.BytesIO()
    with wave.open(audio, "wb") as wav:
        wav.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
        wav.writeframes(b"\x03\x00" * 240)
    target = tmp_path / "export.wav"
    args = {"path": str(target), "voice": "Easton", "lang": "en", "speed": 1.0,
            "texts": ["First sentence.", "Second sentence."]}
    progress = []
    monkeypatch.setattr(worker, "narration", lambda *args: audio.getvalue())
    assert worker.export_wav(args, lambda done, total: progress.append((done, total)))["path"] == str(target)
    assert progress == [(1, 2), (2, 2)]
    original = target.read_bytes()
    with wave.open(io.BytesIO(original), "rb") as wav:
        assert wav.getframerate() == 24_000
        assert wav.getnframes() == 480 + round(24_000 * 0.22)

    def interrupted(text, *args):
        if text.startswith("Second"):
            raise RuntimeError("Synthesis interrupted")
        return audio.getvalue()

    monkeypatch.setattr(worker, "narration", interrupted)
    with pytest.raises(RuntimeError, match="Synthesis interrupted"):
        worker.export_wav(args, lambda done, total: None)
    assert target.read_bytes() == original
    assert list(tmp_path.iterdir()) == [target]


def test_payload_keeps_ocr_and_unchunked_text_without_duplicate_body():
    from desktop_reader.models import DocumentSection, ParagraphBlock, SpeechChunk

    page = DocumentSection(
        index=0, title="Test",
        paragraphs=[ParagraphBlock(0, "Body", chunk_indices=[0]), ParagraphBlock(1, "Caption")],
        chunks=[SpeechChunk(0, "Body", 0, is_ocr=True)],
    )
    payload = worker.section_payload(page)
    assert payload["paragraphs"][0]["text"] == ""
    assert payload["paragraphs"][0]["chunk_indices"] == [0]
    assert payload["paragraphs"][1]["text"] == "Caption"
    assert payload["chunks"] == [{"text": "Body", "is_ocr": True}]
    assert page.paragraphs[0].text == "Body"


def test_book_switch_reuses_parser_but_refreshes_position_and_source(tmp_path, monkeypatch):
    from desktop_reader.models import DocumentFormat, DocumentMetadata, DocumentSection, ParsedDocument

    calls = []

    def parse(path):
        calls.append(path)
        return ParsedDocument(DocumentMetadata(path.stem, DocumentFormat.PDF, path),
                              [DocumentSection(0, "One"), DocumentSection(1, "Two")])

    monkeypatch.setattr(worker, "open_document", parse)
    service = worker.DocumentService(worker.LibraryStore(tmp_path / "library.json"))
    book = tmp_path / "first.pdf"
    other = tmp_path / "second.pdf"
    book.write_bytes(b"first")
    other.write_bytes(b"second")

    def load(path, revision):
        return service.execute("open", {"document": revision, "path": str(path)})

    load(book, 1)
    service.execute("position", {"path": str(book), "section": 1, "chunk": 0})
    load(other, 2)
    assert load(book, 3)["entry"]["last_section_index"] == 1
    assert len(calls) == 2
    with pytest.raises(ValueError, match="changed"):
        service.execute("search", {"document": 1, "query": "hello"})
    book.write_bytes(b"edited")
    load(book, 4)
    assert len(calls) == 3
    book.unlink()
    with pytest.raises(FileNotFoundError):
        load(book, 5)
