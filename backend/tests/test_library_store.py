"""Persistence tests for the desktop reader library."""

from __future__ import annotations

import threading
from pathlib import Path

from desktop_reader.library_store import DEFAULT_PREFERENCES, MAX_RECENT_ENTRIES, LibraryStore
from desktop_reader.models import (
    DocumentFormat, DocumentMetadata, DocumentSection,
    ParsedDocument, build_paragraphs_and_chunks,
)


def _make_section(index: int, title: str, sentences: list[str]) -> DocumentSection:
    raw_blocks = [("paragraph", 0, s) for s in sentences]
    paragraphs, chunks = build_paragraphs_and_chunks(raw_blocks)
    return DocumentSection(
        index=index,
        title=title,
        paragraphs=paragraphs,
        chunks=chunks,
    )


def _make_document(
    file_path: Path,
    *,
    title: str = "Sample Book",
    author: str = "Ada Lovelace",
    fmt: DocumentFormat = DocumentFormat.EPUB,
    section_sentences: list[tuple[str, list[str]]] | None = None,
) -> ParsedDocument:
    if section_sentences is None:
        section_sentences = [
            ("Chapter 1", ["First sentence here.", "Second sentence follows.", "Third sentence ends."]),
            ("Chapter 2", ["Chapter two opening.", "Chapter two closing."]),
        ]
    sections = [
        _make_section(idx, sec_title, sents)
        for idx, (sec_title, sents) in enumerate(section_sentences)
    ]
    metadata = DocumentMetadata(
        title=title,
        format=fmt,
        file_path=file_path,
        author=author,
        language="en-US",
        chapter_count=len(sections),
    )
    return ParsedDocument(metadata=metadata, sections=sections)


def test_library_store_default_path_and_preferences(tmp_path: Path) -> None:
    default_store = LibraryStore()
    assert default_store.storage_path == Path.home() / ".document_reader" / "library.json"

    store_file = tmp_path / "library.json"
    store = LibraryStore(store_file)
    prefs = store.get_preferences()
    assert prefs == DEFAULT_PREFERENCES
    assert prefs == {
        "theme": "dark",
        "font_size": 16,
        "voice": "Easton",
        "speed": 1.0,
        "volume": 1.0,
        "auto_advance_sections": True,
        "auto_ocr_scanned_pdf": False,
        "pdf_view_mode": "split",
    }

    updated = store.update_preferences(theme="sepia", font_size=20, voice="Emma", speed=1.25)
    assert updated["theme"] == "sepia"
    assert updated["font_size"] == 20
    assert updated["voice"] == "Emma"
    assert updated["speed"] == 1.25

    reloaded = LibraryStore(store_file)
    assert reloaded.get_preferences() == updated


def test_library_store_roundtrip_positions_and_bookmarks(tmp_path: Path) -> None:
    store_file = tmp_path / "nested" / "library.json"
    store = LibraryStore(store_file)

    book_path = tmp_path / "test_book.epub"
    doc = _make_document(book_path, title="Analytical Engine", author="Charles Babbage")

    entry = store.upsert_document(doc, section_index=0, chunk_index=1, voice="Jack", speed=1.2)
    assert entry.title == "Analytical Engine"
    assert entry.author == "Charles Babbage"
    assert entry.format == "epub"
    assert entry.total_sections == 2
    assert entry.last_section_index == 0
    assert entry.last_chunk_index == 1
    assert entry.voice == "Jack"
    assert entry.speed == 1.2

    # Update reading position and add bookmarks (including duplicate coordinate dedup)
    store.update_position(book_path, section_index=1, chunk_index=1)
    bm1 = store.add_bookmark(book_path, 0, 2, "Important quote")
    bm2 = store.add_bookmark(book_path, 1, 0, "Chapter 2 start")
    assert bm1.label == "Important quote"
    assert bm2.label == "Chapter 2 start"

    # Exact duplicate (section_index, chunk_index) updates label instead of adding another entry
    bm1_updated = store.add_bookmark(book_path, 0, 2, "Revised quote note")
    assert bm1_updated.label == "Revised quote note"

    # Re-open in a fresh LibraryStore instance to verify disk persistence
    reloaded = LibraryStore(store_file)
    fetched = reloaded.get_entry(book_path)
    assert fetched is not None
    assert fetched.last_section_index == 1
    assert fetched.last_chunk_index == 1
    assert len(fetched.bookmarks) == 2
    assert fetched.bookmarks[0].label == "Revised quote note"
    assert fetched.bookmarks[1].label == "Chapter 2 start"

    # Re-upserting with preserve_position=True keeps saved position AND bookmarks
    preserved = reloaded.upsert_document(doc, preserve_position=True, voice="Emma", speed=1.1)
    assert preserved.last_section_index == 1
    assert preserved.last_chunk_index == 1
    assert preserved.voice == "Emma"
    assert len(preserved.bookmarks) == 2

    # Re-upserting with preserve_position=False resets to passed indices while preserving bookmarks
    reset_pos = reloaded.upsert_document(doc, section_index=0, chunk_index=0)
    assert reset_pos.last_section_index == 0
    assert reset_pos.last_chunk_index == 0
    assert len(reset_pos.bookmarks) == 2

    # Remove one bookmark, then remove the entry completely
    reloaded.remove_bookmark(book_path, 0, 2)
    after_bm_remove = reloaded.get_entry(book_path)
    assert after_bm_remove is not None
    assert len(after_bm_remove.bookmarks) == 1
    assert after_bm_remove.bookmarks[0].section_index == 1

    reloaded.remove_entry(book_path)
    assert reloaded.get_entry(book_path) is None
    assert reloaded.list_recent() == []


def test_library_store_max_recent_ordering(tmp_path: Path) -> None:
    store = LibraryStore(tmp_path / "library.json")

    for i in range(35):
        doc = _make_document(
            tmp_path / f"doc_{i:02d}.pdf",
            title=f"Paper {i:02d}",
            fmt=DocumentFormat.PDF,
        )
        store.upsert_document(doc)

    recent = store.list_recent()
    assert len(recent) == MAX_RECENT_ENTRIES
    # Most recently opened (doc_34) is first; oldest surviving (doc_05) is last
    assert recent[0].title == "Paper 34"
    assert recent[-1].title == "Paper 05"
    assert all(
        recent[i].last_opened_iso >= recent[i + 1].last_opened_iso
        for i in range(len(recent) - 1)
    )

    # Reopening Paper 10 bumps it to the top of list_recent()
    reopen_doc = _make_document(
        tmp_path / "doc_10.pdf",
        title="Paper 10",
        fmt=DocumentFormat.PDF,
    )
    store.upsert_document(reopen_doc, preserve_position=True)
    updated_recent = store.list_recent()
    assert updated_recent[0].title == "Paper 10"
    assert len(updated_recent) == MAX_RECENT_ENTRIES


def test_library_store_corrupt_file_recovery_and_thread_safety(tmp_path: Path) -> None:
    store_file = tmp_path / "corrupt_library.json"
    store_file.write_text("{corrupt-json: [not closed", encoding="utf-8")

    # Should not crash on corrupt JSON
    store = LibraryStore(store_file)
    assert store.get_preferences() == DEFAULT_PREFERENCES
    assert store.list_recent() == []

    # Should also handle non-object JSON roots gracefully
    store_file.write_text("[1, 2, 3]", encoding="utf-8")
    assert store.get_preferences() == DEFAULT_PREFERENCES
    assert store.list_recent() == []

    # Concurrent updates from multiple threads should write valid JSON cleanly
    errors: list[Exception] = []

    def _worker(idx: int) -> None:
        try:
            doc = _make_document(tmp_path / f"thread_{idx}.epub", title=f"Thread {idx}")
            store.upsert_document(doc, section_index=0, chunk_index=idx)
            store.add_bookmark(doc.metadata.file_path, 0, idx, f"BM {idx}")
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)

    threads = [threading.Thread(target=_worker, args=(i,)) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    assert errors == []
    reloaded = LibraryStore(store_file)
    assert len(reloaded.list_recent()) == 8


def test_library_store_stat_cache_external_edit_reload_and_noop_skip_writes(
    tmp_path: Path, monkeypatch
) -> None:
    import json

    store_file = tmp_path / "stat_library.json"
    store = LibraryStore(store_file)
    book_path = tmp_path / "cached_book.epub"
    doc = _make_document(book_path, title="Cached Book")
    store.upsert_document(doc, section_index=0, chunk_index=1)

    # 1. Stat-guarded cache hit: repeated reads must not call `Path.read_text`.
    read_calls = 0
    orig_read_text = Path.read_text

    def counted_read_text(self: Path, *args, **kwargs) -> str:
        nonlocal read_calls
        if self == store_file:
            read_calls += 1
        return orig_read_text(self, *args, **kwargs)

    monkeypatch.setattr(Path, "read_text", counted_read_text)
    assert store.get_preferences()["theme"] == "dark"
    assert store.get_entry(book_path) is not None
    assert len(store.list_recent()) == 1
    assert read_calls == 0

    # 2. No-op `update_position` and `update_preferences` skip disk rewrites (`os.replace` / inode change).
    stat_before = store_file.stat()
    store.update_position(book_path, section_index=0, chunk_index=1)
    store.update_preferences(theme="dark", font_size=16)
    stat_after = store_file.stat()
    assert (stat_after.st_ino, stat_after.st_mtime_ns) == (stat_before.st_ino, stat_before.st_mtime_ns)

    # Changing position actually persists a new atomic file version.
    store.update_position(book_path, section_index=1, chunk_index=0)
    assert store.get_entry(book_path).last_section_index == 1
    assert store_file.stat().st_ino != stat_before.st_ino

    # 3. External disk modification invalidates stat guard and reloads immediately.
    raw = json.loads(orig_read_text(store_file, encoding="utf-8"))
    raw["preferences"]["theme"] = "light"
    raw["entries"][0]["last_chunk_index"] = 4
    store_file.write_text(json.dumps(raw), encoding="utf-8")

    assert store.get_preferences()["theme"] == "light"
    assert store.get_entry(book_path).last_chunk_index == 4
    assert read_calls == 1


def test_update_preferences_with_default_values_repairs_corrupt_and_non_dict_disk_payloads(
    tmp_path: Path,
) -> None:
    import json

    for label, broken_payload in (("corrupt", "{corrupt"), ("non_dict", "[1, 2, 3]")):
        store_file = tmp_path / f"repair_{label}.json"
        store_file.write_text(broken_payload, encoding="utf-8")

        store = LibraryStore(store_file)
        assert store.get_preferences() == DEFAULT_PREFERENCES

        # Even though `theme="dark"` and `voice="Easton"` match DEFAULT_PREFERENCES,
        # `update_preferences` must repair the invalid on-disk payload immediately.
        prefs = store.update_preferences(theme="dark", voice="Easton")
        assert prefs == DEFAULT_PREFERENCES

        repaired = json.loads(store_file.read_text(encoding="utf-8"))
        assert isinstance(repaired, dict)
        assert repaired == {
            "version": 1,
            "preferences": DEFAULT_PREFERENCES,
            "entries": [],
        }

        # Once repaired, a subsequent identical `update_preferences` is a true no-op on disk.
        repaired_stat = store_file.stat()
        store.update_preferences(theme="dark", voice="Easton")
        assert store_file.stat().st_ino == repaired_stat.st_ino

        # External corruption while `store` is already live is also repaired on default-matching update.
        store_file.write_text(broken_payload, encoding="utf-8")
        store.update_preferences(theme="dark", voice="Easton")
        repaired_again = json.loads(store_file.read_text(encoding="utf-8"))
        assert repaired_again["version"] == 1
        assert repaired_again["preferences"] == DEFAULT_PREFERENCES
        assert repaired_again["entries"] == []
