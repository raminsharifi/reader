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


def test_narration_singleflight_coalesces_concurrent_requests(monkeypatch):
    import threading
    from concurrent.futures import ThreadPoolExecutor

    from desktop_reader.speech import SpeechTarget

    worker.narration.cache_clear()
    synth_calls = 0
    call_lock = threading.Lock()
    entered = threading.Event()
    release = threading.Event()

    def slow_synthesize(self, text, voice, lang, speed):
        nonlocal synth_calls
        with call_lock:
            synth_calls += 1
        entered.set()
        release.wait(timeout=3.0)
        return b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 28

    monkeypatch.setattr(SpeechTarget, "synthesize", slow_synthesize)
    target = SpeechTarget()

    with ThreadPoolExecutor(max_workers=6) as pool:
        futures = [
            pool.submit(worker.narration, "Coalesced sentence.", "Easton", "en", 1.0, target)
            for _ in range(6)
        ]
        assert entered.wait(timeout=2.0)
        release.set()
        results = [fut.result(timeout=3.0) for fut in futures]

    assert synth_calls == 1
    assert all(r == results[0] for r in results)

    # Subsequent call hits LRU cache without invoking synthesize again.
    assert worker.narration("Coalesced sentence.", "Easton", "en", 1, target) == results[0]
    assert synth_calls == 1

    worker.narration.cache_clear()


def test_configure_speech_preserves_voice_only_for_same_backend_and_repo(tmp_path, monkeypatch):
    from desktop_reader import speech

    library = worker.LibraryStore(tmp_path / "library.json")
    service = worker.DocumentService(library)

    def fake_configure(backend: str, repo: str, progress=None) -> dict:
        backend_norm = speech.normalize_backend(backend)
        if not backend_norm and not repo:
            return {"speech_backend": "", "speech_model": {}, "speech_model_voice": "default"}
        engine = "phonon" if "phonon" in repo else "audio.cpp"
        voices = ["default", "Bella", "Jasper"] if engine == "audio.cpp" else ["default"]
        return {
            "speech_backend": backend_norm,
            "speech_model": {
                "repo": repo or "kitten_tts_mini",
                "engine": engine,
                "device": "metal",
                "voices": voices,
            },
            "speech_model_voice": "default",
        }

    monkeypatch.setattr(worker, "configure_speech", fake_configure)

    # 1. Initial configuration sets voice to "default", then user selects "Bella".
    res1 = service.execute(
        "configure_speech",
        {"backend": "https://reader.example.ts.net/", "repo": "kitten_tts_mini"},
    )
    assert res1["preferences"]["speech_model_voice"] == "default"
    service.execute("preferences", {"speech_model_voice": "Bella"})
    assert library.get_preferences()["speech_model_voice"] == "Bella"

    # 2. Re-configuring the same (backend, repo) preserves "Bella" (even when repo="" resolves to same repo).
    res_same = service.execute(
        "configure_speech",
        {"backend": "https://reader.example.ts.net", "repo": ""},
    )
    assert res_same["preferences"]["speech_model_voice"] == "Bella"
    assert library.get_preferences()["speech_model_voice"] == "Bella"

    # 3. Switching to a different model repo on the same backend resets voice to "default".
    res_other_repo = service.execute(
        "configure_speech",
        {"backend": "https://reader.example.ts.net", "repo": "other_tts_model"},
    )
    assert res_other_repo["preferences"]["speech_model_voice"] == "default"

    # 4. Phonon engine preserves custom voice IDs even if not listed in `voices`.
    service.execute("configure_speech", {"backend": "", "repo": "gradium/phonon-31m-en"})
    service.execute("preferences", {"speech_model_voice": "CustomNarrator"})
    res_phonon = service.execute("configure_speech", {"backend": "", "repo": "gradium/phonon-31m-en"})
    assert res_phonon["preferences"]["speech_model_voice"] == "CustomNarrator"

    # 5. Resetting to local default (backend="" and repo="") resets voice to "default".
    res_reset = service.execute("configure_speech", {"backend": "", "repo": ""})
    assert res_reset["preferences"]["speech_model"] == {}
    assert res_reset["preferences"]["speech_model_voice"] == "default"


def test_worker_lanes_do_not_block_behind_slow_ocr_and_preserve_pipelined_open_order(
    tmp_path, monkeypatch
):
    import json
    import os
    import threading

    import pypdf
    from PIL import Image

    from desktop_reader.parsers import pdf_parser

    # Build a 2-page PDF so both `render` and `ocr` work offline.
    pdf_path = tmp_path / "lanes.pdf"
    img = Image.new("RGB", (120, 160), "white")
    img.save(pdf_path, "PDF", save_all=True, append_images=[img])

    other_pdf = tmp_path / "second.pdf"
    writer = pypdf.PdfWriter()
    writer.add_blank_page(width=120, height=160)
    with other_pdf.open("wb") as fh:
        writer.write(fh)

    ocr_started = threading.Event()
    release_ocr = threading.Event()

    def slow_ocr_section(path, section, **kwargs):
        ocr_started.set()
        release_ocr.wait(timeout=4.0)
        section.ocr_applied = True
        section.needs_ocr = False
        return section

    orig_open_doc = worker.open_document
    open_delay_active = threading.Event()

    def delayed_open_document(path, *args, **kwargs):
        if open_delay_active.is_set():
            # Delay `open` briefly so pipelined `render` and `position` arrive while `open` is in-flight.
            threading.Event().wait(0.06)
        return orig_open_doc(path, *args, **kwargs)

    monkeypatch.setattr(pdf_parser, "ocr_pdf_page_section", slow_ocr_section)
    monkeypatch.setattr(worker, "open_document", delayed_open_document)
    monkeypatch.setenv("PHONON_LIBRARY_PATH", str(tmp_path / "worker_lib.json"))

    in_r, in_w = os.pipe()
    out_r, out_w = os.pipe()
    stdin_file = os.fdopen(in_r, "r", encoding="utf-8")
    stdin_writer = os.fdopen(in_w, "w", encoding="utf-8")
    stdout_file = os.fdopen(out_w, "w", encoding="utf-8")
    stdout_reader = os.fdopen(out_r, "r", encoding="utf-8")

    monkeypatch.setattr(worker.sys, "stdin", stdin_file)
    monkeypatch.setattr(worker.sys, "stdout", stdout_file)

    replies: dict[int, dict] = {}
    arrival_order: list[int] = []
    reply_cond = threading.Condition()

    def read_replies() -> None:
        for line in stdout_reader:
            msg = json.loads(line)
            if "result" in msg or "error" in msg:
                with reply_cond:
                    replies[msg["id"]] = msg
                    arrival_order.append(msg["id"])
                    reply_cond.notify_all()

    def send(req_id: int, op: str, **args) -> None:
        stdin_writer.write(json.dumps({"id": req_id, "op": op, "args": args}) + "\n")
        stdin_writer.flush()

    def wait_for_ids(*req_ids: int, timeout: float = 4.0) -> None:
        with reply_cond:
            ok = reply_cond.wait_for(lambda: all(rid in replies for rid in req_ids), timeout=timeout)
        assert ok, f"Timed out waiting for {req_ids}; got {list(replies)}"

    worker_thread = threading.Thread(target=worker.main, daemon=True)
    reader_thread = threading.Thread(target=read_replies, daemon=True)
    worker_thread.start()
    reader_thread.start()

    try:
        # 1. Pipeline `open` -> `render` -> `position` back-to-back while `open` is artificially delayed.
        open_delay_active.set()
        stdin_writer.write(
            json.dumps({"id": 1, "op": "open", "args": {"document": 1, "path": str(pdf_path)}}) + "\n"
            + json.dumps({"id": 2, "op": "render", "args": {"document": 1, "section": 0, "scale": 1.0}}) + "\n"
            + json.dumps({"id": 3, "op": "position", "args": {"path": str(pdf_path), "section": 1, "chunk": 0}}) + "\n"
        )
        stdin_writer.flush()
        wait_for_ids(1, 2, 3)
        open_delay_active.clear()

        assert "error" not in replies[1]
        assert "error" not in replies[2] and replies[2]["result"]["image"]
        assert "error" not in replies[3]

        # 2. Start a slow `ocr` on `documents` lane, then verify `chunk_selection`,
        # `preferences`, `position`, and `render` all complete BEFORE `ocr` finishes!
        send(10, "ocr", document=1, section=0)
        assert ocr_started.wait(timeout=2.0)

        send(11, "chunk_selection", text="First fast sentence. Second fast sentence.")
        send(12, "preferences", theme="sepia")
        send(13, "position", path=str(pdf_path), section=1, chunk=2)
        send(14, "render", document=1, section=1, scale=1.0)

        wait_for_ids(11, 12, 13, 14, timeout=2.0)
        assert 10 not in replies  # OCR is STILL blocked, proving zero head-of-line blocking!
        assert replies[11]["result"]["texts"] == ["First fast sentence.", "Second fast sentence."]
        assert replies[14]["result"]["image"]

        release_ocr.set()
        wait_for_ids(10, timeout=2.0)
        assert "error" not in replies[10]
        for fast_id in (11, 12, 13, 14):
            assert arrival_order.index(fast_id) < arrival_order.index(10)
    finally:
        release_ocr.set()
        stdin_writer.close()
        worker_thread.join(timeout=3.0)
        stdout_file.close()
        reader_thread.join(timeout=2.0)
        stdin_file.close()
        stdout_reader.close()


def test_malformed_open_and_non_dict_frames_do_not_deadlock_worker_subprocess(tmp_path):
    import json
    import os
    import subprocess
    import sys
    import threading
    from pathlib import Path

    from PIL import Image

    pdf_path = tmp_path / "gate_safety.pdf"
    img = Image.new("RGB", (100, 120), "white")
    img.save(pdf_path, "PDF", save_all=True, append_images=[img])

    backend_dir = Path(__file__).resolve().parents[1]
    env = os.environ.copy()
    env["PHONON_LIBRARY_PATH"] = str(tmp_path / "subprocess_lib.json")

    proc = subprocess.Popen(
        [sys.executable, "-m", "desktop_reader.worker"],
        cwd=str(backend_dir),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    )
    assert proc.stdin is not None and proc.stdout is not None

    replies: dict[int, dict] = {}
    reply_cond = threading.Condition()

    def read_stdout() -> None:
        assert proc.stdout is not None
        for line in proc.stdout:
            msg = json.loads(line)
            if "result" in msg or "error" in msg:
                with reply_cond:
                    replies[msg["id"]] = msg
                    reply_cond.notify_all()

    reader = threading.Thread(target=read_stdout, daemon=True)
    reader.start()

    try:
        # Send non-dict JSON values, a malformed `open` missing `"id"`, and an `open` with invalid `"args"`,
        # followed immediately by valid `open`, `render`, and `position` requests.
        frames = [
            "[1, 2, 3]",
            '"non-dict-frame"',
            "42",
            json.dumps({"op": "open", "args": {"document": 1, "path": str(pdf_path)}}),
            json.dumps({"op": "open", "args": "not-a-dict"}),
            json.dumps({"id": 99, "op": "open", "args": "not-a-dict"}),
            json.dumps({"id": 1, "op": "open", "args": {"document": 1, "path": str(pdf_path)}}),
            json.dumps({"id": 2, "op": "render", "args": {"document": 1, "section": 0, "scale": 1.0}}),
            json.dumps({"id": 3, "op": "position", "args": {"path": str(pdf_path), "section": 1, "chunk": 0}}),
        ]
        proc.stdin.write("\n".join(frames) + "\n")
        proc.stdin.flush()

        with reply_cond:
            ok = reply_cond.wait_for(
                lambda: all(rid in replies for rid in (99, 1, 2, 3)),
                timeout=5.0,
            )
        assert ok, f"Worker deadlocked after malformed open frame; replies={replies}"

        assert "error" in replies[99]
        assert "error" not in replies[1] and replies[1]["result"]["id"] == 1
        assert "error" not in replies[2] and replies[2]["result"]["image"]
        assert "error" not in replies[3]
    finally:
        proc.stdin.close()
        proc.wait(timeout=5.0)
        reader.join(timeout=2.0)

    assert proc.returncode == 0


def test_open_and_ocr_return_detached_payloads_isolated_from_book_cache(tmp_path, monkeypatch):
    from desktop_reader.models import (
        DocumentFormat,
        DocumentMetadata,
        DocumentSection,
        ParagraphBlock,
        ParsedDocument,
        SpeechChunk,
        TocEntry,
    )
    from desktop_reader.parsers import pdf_parser

    parse_calls = 0

    def fake_open_document(path):
        nonlocal parse_calls
        parse_calls += 1
        section = DocumentSection(
            index=0,
            title="Chapter 1",
            page_number=1,
            paragraphs=[
                ParagraphBlock(index=0, text="Opening sentence.", kind="paragraph", chunk_indices=[0]),
                ParagraphBlock(index=1, text="Figure caption", kind="caption", chunk_indices=[]),
            ],
            chunks=[SpeechChunk(chunk_index=0, text="Opening sentence.", paragraph_index=0)],
            needs_ocr=True,
        )
        toc = [
            TocEntry(
                title="Part I",
                section_index=0,
                level=0,
                children=[TocEntry(title="Chapter 1", section_index=0, level=1)],
            )
        ]
        return ParsedDocument(
            metadata=DocumentMetadata(title="Isolated Book", format=DocumentFormat.PDF, file_path=path),
            sections=[section],
            toc=toc,
        )

    def fake_ocr_pdf_page_section(path, section, **kwargs):
        section.paragraphs = [
            ParagraphBlock(index=0, text="Recognized OCR sentence.", kind="ocr", chunk_indices=[0])
        ]
        section.chunks = [
            SpeechChunk(chunk_index=0, text="Recognized OCR sentence.", paragraph_index=0, is_ocr=True)
        ]
        section.needs_ocr = False
        section.ocr_applied = True
        return section

    monkeypatch.setattr(worker, "open_document", fake_open_document)
    monkeypatch.setattr(pdf_parser, "ocr_pdf_page_section", fake_ocr_pdf_page_section)

    book_file = tmp_path / "isolated.pdf"
    book_file.write_bytes(b"%PDF-1.4 isolated")
    service = worker.DocumentService(worker.LibraryStore(tmp_path / "library.json"))

    # 1. Open and aggressively mutate every returned dict/list in-place.
    opened = service.execute("open", {"document": 1, "path": str(book_file)})
    assert parse_calls == 1

    opened["sections"][0]["title"] = "CORRUPTED TITLE"
    opened["sections"][0]["paragraphs"][0]["chunk_indices"].append(999)
    opened["sections"][0]["paragraphs"].clear()
    opened["sections"][0]["chunks"][0]["text"] = "CORRUPTED CHUNK"
    opened["sections"][0]["chunks"].clear()
    opened["toc"][0]["title"] = "CORRUPTED PART"
    opened["toc"][0]["children"][0]["title"] = "CORRUPTED CHILD"
    opened["toc"][0]["children"].clear()

    # Re-opening hits the cached `_Book` (no re-parse) and must return pristine snapshots.
    reopened = service.execute("open", {"document": 2, "path": str(book_file)})
    assert parse_calls == 1
    assert reopened["sections"][0]["title"] == "Chapter 1"
    assert len(reopened["sections"][0]["paragraphs"]) == 2
    assert reopened["sections"][0]["paragraphs"][0]["chunk_indices"] == [0]
    assert reopened["sections"][0]["chunks"] == [{"text": "Opening sentence.", "is_ocr": False}]
    assert reopened["toc"] == [
        {
            "title": "Part I",
            "section_index": 0,
            "level": 0,
            "children": [{"title": "Chapter 1", "section_index": 0, "level": 1, "children": []}],
        }
    ]
    assert service._active.document.sections[0].paragraphs[0].chunk_indices == [0]

    # 2. Run `ocr` and mutate the returned `section` payload in-place.
    ocr_res = service.execute("ocr", {"document": 2, "section": 0})
    ocr_res["section"]["title"] = "MUTATED OCR TITLE"
    ocr_res["section"]["paragraphs"][0]["chunk_indices"].clear()
    ocr_res["section"]["chunks"][0]["text"] = "MUTATED OCR CHUNK"
    ocr_res["section"]["chunks"].clear()

    after_ocr_open = service.execute("open", {"document": 3, "path": str(book_file)})
    assert parse_calls == 1
    assert after_ocr_open["sections"][0]["title"] == "Chapter 1"
    assert after_ocr_open["sections"][0]["ocr_applied"] is True
    assert after_ocr_open["sections"][0]["paragraphs"][0]["chunk_indices"] == [0]
    assert after_ocr_open["sections"][0]["chunks"] == [
        {"text": "Recognized OCR sentence.", "is_ocr": True}
    ]
    assert service._active.document.sections[0].paragraphs[0].chunk_indices == [0]


def test_open_wire_json_matches_execute_open_initially_on_reopen_and_after_ocr(
    tmp_path, monkeypatch
):
    import json

    from desktop_reader.models import (
        DocumentFormat,
        DocumentMetadata,
        DocumentSection,
        ParagraphBlock,
        ParsedDocument,
        SpeechChunk,
        TocEntry,
    )
    from desktop_reader.parsers import pdf_parser

    parse_calls = 0

    def fake_open_document(path):
        nonlocal parse_calls
        parse_calls += 1
        sections = [
            DocumentSection(
                index=0,
                title='Chapter 1 — "Quoted" & Unicode café',
                page_number=1,
                paragraphs=[
                    ParagraphBlock(index=0, text="Alpha sentence.", kind="paragraph", chunk_indices=[0]),
                    ParagraphBlock(index=1, text="Figure 1 note", kind="caption", chunk_indices=[]),
                ],
                chunks=[SpeechChunk(chunk_index=0, text="Alpha sentence.", paragraph_index=0)],
                needs_ocr=True,
            ),
            DocumentSection(
                index=1,
                title="Chapter 2",
                page_number=2,
                paragraphs=[
                    ParagraphBlock(index=0, text="Beta sentence.", kind="paragraph", chunk_indices=[0]),
                ],
                chunks=[SpeechChunk(chunk_index=0, text="Beta sentence.", paragraph_index=0)],
                needs_ocr=False,
            ),
        ]
        toc = [
            TocEntry(
                title="Part I",
                section_index=0,
                level=0,
                children=[TocEntry(title="Chapter 2", section_index=1, level=1)],
            )
        ]
        return ParsedDocument(
            metadata=DocumentMetadata(
                title='Wire "Splicing" Book — Vol. 1',
                format=DocumentFormat.PDF,
                file_path=path,
                author="Ada Lovelace",
                publisher="Analytical Press",
                language="en-US",
                cover_image=b"\x89PNG\r\n\x1a\ncoverbytes",
            ),
            sections=sections,
            toc=toc,
        )

    def fake_ocr_pdf_page_section(path, section, **kwargs):
        section.paragraphs = [
            ParagraphBlock(index=0, text="OCR updated text — résumé.", kind="ocr", chunk_indices=[0])
        ]
        section.chunks = [
            SpeechChunk(
                chunk_index=0,
                text="OCR updated text — résumé.",
                paragraph_index=0,
                is_ocr=True,
            )
        ]
        section.needs_ocr = False
        section.ocr_applied = True
        return section

    monkeypatch.setattr(worker, "open_document", fake_open_document)
    monkeypatch.setattr(pdf_parser, "ocr_pdf_page_section", fake_ocr_pdf_page_section)
    monkeypatch.setattr(
        worker.LibraryStore,
        "_next_iso_timestamp",
        lambda self: "2026-12-12T15:00:00+00:00",
    )

    book_file = tmp_path / "wire_equiv.pdf"
    book_file.write_bytes(b"%PDF-1.4 wire")

    wire_service = worker.DocumentService(worker.LibraryStore(tmp_path / "wire_lib.json"))
    dict_service = worker.DocumentService(worker.LibraryStore(tmp_path / "dict_lib.json"))

    # 1. Initial open
    wire_1 = wire_service.open_wire_json(101, {"document": 1, "path": str(book_file)})
    dict_1 = dict_service.execute("open", {"document": 1, "path": str(book_file)})
    parsed_1 = json.loads(wire_1.decode("utf-8"))
    assert parsed_1["id"] == 101
    assert parsed_1["result"] == dict_1
    assert parse_calls == 2  # Once per independent DocumentService instance

    # 2. Cached reopen (no re-parse, reuses cached `sections_json_bytes` & `toc_json_bytes`)
    wire_service.execute("position", {"path": str(book_file), "section": 1, "chunk": 0})
    dict_service.execute("position", {"path": str(book_file), "section": 1, "chunk": 0})
    wire_2 = wire_service.open_wire_json(102, {"document": 2, "path": str(book_file)})
    dict_2 = dict_service.execute("open", {"document": 2, "path": str(book_file)})
    assert parse_calls == 2
    assert json.loads(wire_2.decode("utf-8")) == {"id": 102, "result": dict_2}

    # 3. OCR mutates section 0 -> invalidates `sections_json_bytes` and updates fragment[0]
    wire_service.execute("ocr", {"document": 2, "section": 0})
    dict_service.execute("ocr", {"document": 2, "section": 0})
    assert wire_service._active.sections_json_bytes is None

    wire_3 = wire_service.open_wire_json(103, {"document": 3, "path": str(book_file)})
    dict_3 = dict_service.execute("open", {"document": 3, "path": str(book_file)})
    assert wire_service._active.sections_json_bytes is not None
    assert json.loads(wire_3.decode("utf-8")) == {"id": 103, "result": dict_3}
    assert json.loads(wire_3)["result"]["sections"][0]["chunks"] == [
        {"text": "OCR updated text — résumé.", "is_ocr": True}
    ]


def test_binary_phb_ipc_framing_and_classic_ndjson_fallback_in_subprocess(tmp_path):
    import base64
    import json
    import os
    import struct
    import subprocess
    import sys
    from pathlib import Path

    import pypdf
    from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

    pdf_path = tmp_path / "binary_ipc.pdf"
    writer = pypdf.PdfWriter()
    page = writer.add_blank_page(width=180, height=220)
    font = writer._add_object(
        DictionaryObject({
            NameObject("/Type"): NameObject("/Font"),
            NameObject("/Subtype"): NameObject("/Type1"),
            NameObject("/BaseFont"): NameObject("/Helvetica"),
        })
    )
    page[NameObject("/Resources")] = DictionaryObject({
        NameObject("/Font"): DictionaryObject({NameObject("/F1"): font}),
    })
    stream = DecodedStreamObject()
    stream.set_data(b"BT /F1 12 Tf 24 180 Td (Binary framing verification sentence.) Tj ET")
    page[NameObject("/Contents")] = writer._add_object(stream)
    with pdf_path.open("wb") as fh:
        writer.write(fh)

    # Also verify in-process `DocumentService.render_raw` vs `execute("render", ...)`.
    local_service = worker.DocumentService(worker.LibraryStore(tmp_path / "inproc_lib.json"))
    local_service.execute("open", {"document": 1, "path": str(pdf_path)})
    raw_expected_png = local_service.render_raw({"document": 1, "section": 0, "scale": 1.0})
    assert raw_expected_png.startswith(b"\x89PNG\r\n\x1a\n")
    b64_render = local_service.execute("render", {"document": 1, "section": 0, "scale": 1.0})
    assert base64.b64decode(b64_render["image"]) == raw_expected_png
    with pytest.raises(ValueError, match="document has changed"):
        local_service.render_raw({"document": 999, "section": 0, "scale": 1.0})

    backend_dir = Path(__file__).resolve().parents[1]

    def read_exact(pipe, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = pipe.read(n - len(buf))
            if not chunk:
                raise EOFError(f"Unexpected EOF reading {n} bytes (got {len(buf)})")
            buf.extend(chunk)
        return bytes(buf)

    def read_next_frame(pipe):
        first = pipe.read(1)
        if not first:
            raise EOFError("Worker stdout closed")
        if first == b"\x00":
            rest_hdr = read_exact(pipe, 19)
            hdr = first + rest_hdr
            magic, kind, pad, req_id, payload_len = struct.unpack("<4sB3sqI", hdr)
            assert magic == b"\x00PHB"
            assert pad == b"\x00\x00\x00"
            payload = read_exact(pipe, payload_len)
            return ("binary", req_id, kind, payload)
        line = first + pipe.readline()
        msg = json.loads(line.decode("utf-8"))
        return ("json", msg["id"], None, msg)

    # 1. Subprocess with `PHONON_BINARY_IPC=1`: `synthesize` (kind=1) and `render` (kind=2)
    # emit 20-byte `\x00PHB` frames while `init`, `open`, `search`, errors, and non-int64 IDs
    # emit UTF-8 NDJSON lines without mid-frame interleaving.
    env_bin = os.environ.copy()
    env_bin["PHONON_LIBRARY_PATH"] = str(tmp_path / "bin_worker_lib.json")
    env_bin["PHONON_BINARY_IPC"] = "1"

    with subprocess.Popen(
        [sys.executable, "-m", "desktop_reader.worker"],
        cwd=str(backend_dir),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env_bin,
    ) as proc:
        assert proc.stdin is not None and proc.stdout is not None
        requests = [
            {"id": 1, "op": "init", "args": {}},
            {"id": 2, "op": "open", "args": {"document": 10, "path": str(pdf_path)}},
            {
                "id": 3,
                "op": "render",
                "args": {"document": 10, "section": 0, "scale": 1.0},
            },
            {
                "id": -4,
                "op": "synthesize",
                "args": {"text": "   ", "voice": "Easton", "lang": "en", "speed": 1.0},
            },
            {"id": 5, "op": "search", "args": {"document": 10, "query": "framing"}},
            {
                "id": 6,
                "op": "render",
                "args": {"document": 999, "section": 0, "scale": 1.0},
            },
            {
                "id": "str-7",
                "op": "render",
                "args": {"document": 10, "section": 0, "scale": 1.0},
            },
        ]
        for req in requests:
            proc.stdin.write((json.dumps(req) + "\n").encode("utf-8"))
        proc.stdin.flush()

        received = {}
        while len(received) < len(requests):
            ftype, rid, kind, body = read_next_frame(proc.stdout)
            if ftype == "json" and "result" not in body and "error" not in body:
                continue
            received[rid] = (ftype, kind, body)

        proc.stdin.close()
        proc.wait(timeout=5.0)
        assert proc.returncode == 0

    assert received[1][0] == "json" and "preferences" in received[1][2]["result"]
    assert received[2][0] == "json" and received[2][2]["result"]["id"] == 10
    assert received[5][0] == "json" and len(received[5][2]["result"]["hits"]) == 1
    assert received[6][0] == "json" and "changed" in received[6][2]["error"]

    # Binary `render` frame (kind == 2, raw PNG signature)
    assert received[3][0] == "binary" and received[3][1] == 2
    assert received[3][2].startswith(b"\x89PNG\r\n\x1a\n")
    assert received[3][2] == raw_expected_png

    # Binary `synthesize` frame with negative int64 ID (kind == 1, raw RIFF WAVE bytes)
    assert received[-4][0] == "binary" and received[-4][1] == 1
    wav_payload = received[-4][2]
    assert wav_payload[:4] == b"RIFF" and wav_payload[8:16] == b"WAVEfmt "
    with wave.open(io.BytesIO(wav_payload), "rb") as parsed_wav:
        assert parsed_wav.getframerate() == 24_000
        assert parsed_wav.getnchannels() == 1

    # String request_id falls back cleanly to Base64 NDJSON even when PHONON_BINARY_IPC=1
    assert received["str-7"][0] == "json"
    assert base64.b64decode(received["str-7"][2]["result"]["image"]) == raw_expected_png

    # 2. Subprocess with `PHONON_BINARY_IPC` unset: emits classic Base64 NDJSON for both ops.
    env_classic = os.environ.copy()
    env_classic.pop("PHONON_BINARY_IPC", None)
    env_classic["PHONON_LIBRARY_PATH"] = str(tmp_path / "classic_worker_lib.json")

    with subprocess.Popen(
        [sys.executable, "-m", "desktop_reader.worker"],
        cwd=str(backend_dir),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env_classic,
    ) as proc:
        assert proc.stdin is not None and proc.stdout is not None
        for req in (
            {"id": 1, "op": "open", "args": {"document": 1, "path": str(pdf_path)}},
            {"id": 2, "op": "render", "args": {"document": 1, "section": 0, "scale": 1.0}},
            {
                "id": 3,
                "op": "synthesize",
                "args": {"text": "   ", "voice": "Easton", "lang": "en", "speed": 1.0},
            },
        ):
            proc.stdin.write((json.dumps(req) + "\n").encode("utf-8"))
        proc.stdin.flush()

        classic = {}
        while len(classic) < 3:
            ftype, rid, kind, body = read_next_frame(proc.stdout)
            assert ftype == "json"
            classic[rid] = body

        proc.stdin.close()
        proc.wait(timeout=5.0)
        assert proc.returncode == 0

    assert base64.b64decode(classic[2]["result"]["image"]) == raw_expected_png
    assert base64.b64decode(classic[3]["result"]["wav"]).startswith(b"RIFF")
