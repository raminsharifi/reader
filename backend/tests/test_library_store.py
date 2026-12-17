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
        "theme": "light",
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
    assert store.get_preferences()["theme"] == "light"
    assert store.get_entry(book_path) is not None
    assert len(store.list_recent()) == 1
    assert read_calls == 0

    # 2. No-op `update_position` and `update_preferences` skip disk rewrites (`os.replace` / inode change).
    stat_before = store_file.stat()
    store.update_position(book_path, section_index=0, chunk_index=1)
    store.update_preferences(theme="light", font_size=16)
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

        # Even though `theme="light"` and `voice="Easton"` match DEFAULT_PREFERENCES,
        # `update_preferences` must repair the invalid on-disk payload immediately.
        prefs = store.update_preferences(theme="light", voice="Easton")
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
        store.update_preferences(theme="light", voice="Easton")
        assert store_file.stat().st_ino == repaired_stat.st_ino

        # External corruption while `store` is already live is also repaired on default-matching update.
        store_file.write_text(broken_payload, encoding="utf-8")
        store.update_preferences(theme="light", voice="Easton")
        repaired_again = json.loads(store_file.read_text(encoding="utf-8"))
        assert repaired_again["version"] == 1
        assert repaired_again["preferences"] == DEFAULT_PREFERENCES
        assert repaired_again["entries"] == []


def test_sqlite_wal_engine_selection_schema_and_one_time_json_migration(
    tmp_path: Path, monkeypatch
) -> None:
    import json
    import sqlite3

    # Verify engine auto-detection and PHONON_LIBRARY_ENGINE=sqlite behavior while
    # preserving `.json` backward compatibility.
    monkeypatch.setenv("PHONON_LIBRARY_ENGINE", "sqlite")
    env_default_store = LibraryStore()
    assert env_default_store.engine == "sqlite"
    assert env_default_store.storage_path == Path.home() / ".document_reader" / "library.db"
    env_default_store.close()

    explicit_json_store = LibraryStore(tmp_path / "keep_json.json")
    assert explicit_json_store.engine == "json"
    explicit_json_store.update_preferences(theme="light")
    assert json.loads((tmp_path / "keep_json.json").read_text(encoding="utf-8"))["version"] == 1
    monkeypatch.delenv("PHONON_LIBRARY_ENGINE", raising=False)

    for suffix in (".db", ".sqlite", ".sqlite3"):
        s = LibraryStore(tmp_path / f"check{suffix}")
        assert s.engine == "sqlite"
        s.close()

    # Populate a legacy `library.json` with custom preferences, speech model config,
    # multiple books, positions, `speech_index_version`, and bookmarks.
    legacy_dir = tmp_path / "migration"
    json_path = legacy_dir / "library.json"
    json_store = LibraryStore(json_path)
    json_store.update_preferences(
        theme="sepia",
        font_size=22,
        voice="Emma",
        speed=1.35,
        speech_backend="https://tts.example.local",
        speech_model={"repo": "gradium/phonon-31m-en", "engine": "phonon", "voices": ["Easton", "Emma"]},
    )

    epub_doc = _make_document(legacy_dir / "book_a.epub", title="Book Alpha", author="Author A")
    pdf_doc = _make_document(
        legacy_dir / "book_b.pdf",
        title="Paper Beta",
        author="Author B",
        fmt=DocumentFormat.PDF,
    )
    json_store.upsert_document(epub_doc, section_index=1, chunk_index=2, voice="Emma", speed=1.35)
    json_store.add_bookmark(epub_doc.metadata.file_path, 0, 1, "Alpha Quote")
    json_store.add_bookmark(epub_doc.metadata.file_path, 1, 0, "Alpha Ch2")
    json_store.upsert_document(pdf_doc, section_index=0, chunk_index=1, voice="Jack", speed=1.15)
    json_store.add_bookmark(pdf_doc.metadata.file_path, 0, 1, "Beta Theorem")

    legacy_json_bytes_before = json_path.read_bytes()

    # Opening `library.db` automatically migrates `library.json` in a single transaction
    # without deleting or mutating `library.json`.
    db_path = legacy_dir / "library.db"
    with LibraryStore(db_path) as db_store:
        assert db_store.engine == "sqlite"
        assert json_path.exists()
        assert json_path.read_bytes() == legacy_json_bytes_before

        prefs = db_store.get_preferences()
        assert prefs["theme"] == "sepia"
        assert prefs["font_size"] == 22
        assert prefs["voice"] == "Emma"
        assert prefs["speed"] == 1.35
        assert prefs["speech_backend"] == "https://tts.example.local"
        assert prefs["speech_model"]["repo"] == "gradium/phonon-31m-en"

        recent = db_store.list_recent()
        assert [e.title for e in recent] == ["Paper Beta", "Book Alpha"]

        migrated_pdf = db_store.get_entry(pdf_doc.metadata.file_path)
        assert migrated_pdf is not None
        assert migrated_pdf.speech_index_version == 1
        assert migrated_pdf.last_section_index == 0
        assert migrated_pdf.last_chunk_index == 1
        assert migrated_pdf.voice == "Jack"
        assert [b.label for b in migrated_pdf.bookmarks] == ["Beta Theorem"]

        migrated_epub = db_store.get_entry(epub_doc.metadata.file_path)
        assert migrated_epub is not None
        assert migrated_epub.speech_index_version == 0
        assert (migrated_epub.last_section_index, migrated_epub.last_chunk_index) == (1, 2)
        assert [b.label for b in migrated_epub.bookmarks] == ["Alpha Quote", "Alpha Ch2"]

        # Verify normalized SQLite schema, indexes, and WAL mode directly.
        with sqlite3.connect(str(db_path)) as raw_conn:
            mode = raw_conn.execute("PRAGMA journal_mode").fetchone()[0].lower()
            assert mode == "wal"
            tables = {
                row[0]
                for row in raw_conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='table'"
                )
            }
            assert {"meta", "preferences", "entries", "bookmarks"} <= tables
            indexes = {
                row[0]
                for row in raw_conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='index'"
                )
            }
            assert {"idx_entries_last_opened", "idx_entries_resolved_path"} <= indexes

        # Remove all entries in SQLite and verify migration is strictly one-time
        # (reopening `library.db` does NOT re-import `library.json`).
        db_store.remove_entry(epub_doc.metadata.file_path)
        db_store.remove_entry(pdf_doc.metadata.file_path)
        assert db_store.list_recent() == []

    with LibraryStore(db_path) as reopened_db:
        assert reopened_db.list_recent() == []
        assert reopened_db.get_preferences()["theme"] == "sepia"


def test_sqlite_multi_hundred_book_retention_and_point_position_updates(tmp_path: Path) -> None:
    db_path = tmp_path / "large_library.db"
    total_books = 140

    with LibraryStore(db_path) as store:
        assert store.max_entries == 10_000
        for idx in range(total_books):
            book_file = tmp_path / f"volume_{idx:03d}.epub"
            doc = _make_document(book_file, title=f"Volume {idx:03d}")
            store.upsert_document(doc, section_index=0, chunk_index=idx % 3)
            store.add_bookmark(book_file, 0, idx % 3, f"Marker {idx:03d}")

        # `list_recent()` stays bounded to 30 by default for compact wire payloads.
        recent_default = store.list_recent()
        assert len(recent_default) == MAX_RECENT_ENTRIES
        assert recent_default[0].title == "Volume 139"
        assert recent_default[-1].title == "Volume 110"

        # Early books (#0 .. #109) are NOT evicted and preserve bookmarks + reading positions!
        oldest_path = tmp_path / "volume_000.epub"
        mid_path = tmp_path / "volume_042.epub"
        oldest_entry = store.get_entry(oldest_path)
        assert oldest_entry is not None
        assert oldest_entry.title == "Volume 000"
        assert [b.label for b in oldest_entry.bookmarks] == ["Marker 000"]

        store.update_position(oldest_path, section_index=1, chunk_index=1)
        # No-op position update hits O(1) cache cleanly.
        store.update_position(oldest_path, section_index=1, chunk_index=1)

        updated_oldest = store.get_entry(oldest_path)
        assert updated_oldest is not None
        assert (updated_oldest.last_section_index, updated_oldest.last_chunk_index) == (1, 1)

        mid_entry = store.get_entry(mid_path)
        assert mid_entry is not None
        assert [b.label for b in mid_entry.bookmarks] == ["Marker 042"]


def test_sqlite_multi_instance_data_version_coherence_and_concurrent_threads(
    tmp_path: Path,
) -> None:
    db_path = tmp_path / "shared_wal.db"
    store1 = LibraryStore(db_path)
    store2 = LibraryStore(db_path)

    try:
        book_a = tmp_path / "shared_a.epub"
        store1.upsert_document(_make_document(book_a, title="Shared A"), section_index=0, chunk_index=0)
        assert store1.get_preferences()["theme"] == "light"

        # Mutate preferences and reading position via `store2` (separate SQLite connection).
        store2.update_preferences(theme="sepia", speed=1.5)
        store2.update_position(book_a, section_index=1, chunk_index=2)
        store2.add_bookmark(book_a, 1, 2, "From Store 2")

        # `store1` detects `PRAGMA data_version` change and reloads transparently!
        assert store1.get_preferences()["theme"] == "sepia"
        assert store1.get_preferences()["speed"] == 1.5
        entry_from_1 = store1.get_entry(book_a)
        assert entry_from_1 is not None
        assert (entry_from_1.last_section_index, entry_from_1.last_chunk_index) == (1, 2)
        assert [b.label for b in entry_from_1.bookmarks] == ["From Store 2"]

        # Stress concurrent multi-threaded writes split across BOTH `store1` and `store2`.
        errors: list[Exception] = []

        def _concurrent_writer(worker_id: int) -> None:
            target_store = store1 if worker_id % 2 == 0 else store2
            try:
                for step in range(5):
                    idx = worker_id * 5 + step
                    bp = tmp_path / f"concurrent_{idx:03d}.epub"
                    doc = _make_document(bp, title=f"Concurrent {idx:03d}")
                    target_store.upsert_document(doc, section_index=0, chunk_index=step % 3)
                    target_store.update_position(bp, section_index=1, chunk_index=step % 2)
                    target_store.add_bookmark(bp, 1, step % 2, f"BM-{idx:03d}")
            except Exception as exc:  # noqa: BLE001
                errors.append(exc)

        threads = [threading.Thread(target=_concurrent_writer, args=(i,)) for i in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

        assert errors == []
        all_recent = store1.list_recent(limit=100)
        assert len(all_recent) == 41  # `shared_a` + 40 concurrent books
        sample_entry = store2.get_entry(tmp_path / "concurrent_017.epub")
        assert sample_entry is not None
        assert sample_entry.last_section_index == 1
        assert [b.label for b in sample_entry.bookmarks] == ["BM-017"]
    finally:
        store1.close()
        store2.close()


def test_sqlite_corrupt_db_self_healing_and_default_preferences_repair(tmp_path: Path) -> None:
    import sqlite3

    for label, corrupt_bytes in (
        ("short_garbage", b"{corrupt-not-sqlite"),
        ("page_garbage", b"NOT_A_SQLITE_DB!" * 300),
    ):
        db_path = tmp_path / f"corrupt_{label}.db"
        db_path.write_bytes(corrupt_bytes)

        with LibraryStore(db_path) as store:
            assert store.engine == "sqlite"
            assert store.get_preferences() == DEFAULT_PREFERENCES
            assert store.list_recent() == []
            assert store.get_entry(tmp_path / "missing.epub") is None

            # Default-matching `update_preferences` must self-heal and replace the corrupt `.db`!
            repaired_prefs = store.update_preferences(theme="light", voice="Easton")
            assert repaired_prefs == DEFAULT_PREFERENCES

            with sqlite3.connect(str(db_path)) as check_conn:
                assert check_conn.execute("PRAGMA quick_check").fetchone()[0] == "ok"

            # Subsequent identical `update_preferences` is a no-op (`data_version` & `pos` unchanged).
            book_file = tmp_path / f"after_repair_{label}.epub"
            store.upsert_document(_make_document(book_file, title="Recovered Book"))
            assert store.get_entry(book_file) is not None

            # External corruption while `store` already holds a live SQLite connection
            # must also recover cleanly and self-heal on default-matching `update_preferences`.
            db_path.write_bytes(corrupt_bytes)
            assert store.get_preferences() == DEFAULT_PREFERENCES
            assert store.list_recent() == []

            store.update_preferences(theme="light", voice="Easton")
            with sqlite3.connect(str(db_path)) as check_conn2:
                assert check_conn2.execute("PRAGMA quick_check").fetchone()[0] == "ok"

        with LibraryStore(db_path) as fresh:
            assert fresh.get_preferences() == DEFAULT_PREFERENCES
            assert fresh.list_recent() == []


def test_sqlite_max_entries_eviction_prunes_pos_cache_and_tables(tmp_path: Path) -> None:
    import sqlite3

    from desktop_reader.library_store import _normalize_file_path

    db_path = tmp_path / "eviction_cache.db"
    books = [tmp_path / f"evict_book_{i}.epub" for i in range(5)]
    norms = [_normalize_file_path(p) for p in books]

    with LibraryStore(db_path, max_entries=3) as store:
        assert store.engine == "sqlite"
        assert store.max_entries == 3

        for idx in range(3):
            doc = _make_document(books[idx], title=f"Book {idx}")
            store.upsert_document(doc, section_index=0, chunk_index=idx)
            store.add_bookmark(books[idx], 0, idx, f"BM {idx}")

        assert set(store._pos_cache.keys()) == {norms[0], norms[1], norms[2]}

        # Inserting a 4th book via `upsert_document` evicts `books[0]` from SQLite AND `_pos_cache`.
        store.upsert_document(
            _make_document(books[3], title="Book 3"),
            section_index=1,
            chunk_index=0,
        )
        assert norms[0] not in store._pos_cache
        assert set(store._pos_cache.keys()) == {norms[1], norms[2], norms[3]}
        assert store.get_entry(books[0]) is None

        # Updating position on an evicted document must remain a no-op and not repopulate `_pos_cache`.
        store.update_position(books[0], section_index=1, chunk_index=2)
        assert norms[0] not in store._pos_cache
        assert store.get_entry(books[0]) is None

        # Inserting a 5th book via `add_bookmark` evicts `books[1]` from SQLite AND `_pos_cache`.
        store.add_bookmark(books[4], 0, 1, "BM 4")
        assert norms[1] not in store._pos_cache
        assert set(store._pos_cache.keys()) == {norms[2], norms[3], norms[4]}
        assert store.get_entry(books[1]) is None

        with sqlite3.connect(str(db_path)) as check_conn:
            persisted_entries = {
                row[0] for row in check_conn.execute("SELECT file_path FROM entries")
            }
            persisted_bm_paths = {
                row[0] for row in check_conn.execute("SELECT DISTINCT file_path FROM bookmarks")
            }
            assert persisted_entries == {norms[2], norms[3], norms[4]}
            assert norms[0] not in persisted_bm_paths
            assert norms[1] not in persisted_bm_paths
