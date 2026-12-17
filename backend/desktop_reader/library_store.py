"""Thread-safe JSON and SQLite WAL persistence for desktop reader library, bookmarks, and preferences."""

from __future__ import annotations

import json
import os
import sqlite3
import stat
import tempfile
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from enum import Enum
from pathlib import Path
from typing import Any, Literal

try:
    from pydantic_core import from_json as _pydantic_from_json
    from pydantic_core import to_json as _pydantic_to_json
except ImportError:  # pragma: no cover - graceful stdlib JSON fallback
    _pydantic_from_json = None
    _pydantic_to_json = None

from desktop_reader.models import BookmarkEntry, LibraryEntry, ParsedDocument

MAX_RECENT_ENTRIES = 30
DEFAULT_SQLITE_MAX_ENTRIES = 10_000
EngineMode = Literal["auto", "json", "sqlite"]

_MISSING_STAT: tuple[int, int, int, int] = (-1, -1, -1, -1)
_SQLITE_SUFFIXES = frozenset({".db", ".sqlite", ".sqlite3"})
_SQLITE_HEADER_MAGIC = b"SQLite format 3\x00"

DEFAULT_PREFERENCES: dict[str, Any] = {
    "theme": "light",
    "font_size": 16,
    "voice": "Easton",
    "speed": 1.0,
    "volume": 1.0,
    "auto_advance_sections": True,
    "auto_ocr_scanned_pdf": False,
    "pdf_view_mode": "split",
}

_SQLITE_SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS preferences (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS entries (
    file_path TEXT PRIMARY KEY,
    resolved_path TEXT NOT NULL,
    title TEXT NOT NULL,
    author TEXT NOT NULL,
    format TEXT NOT NULL,
    last_section_index INTEGER NOT NULL,
    last_chunk_index INTEGER NOT NULL,
    total_sections INTEGER NOT NULL,
    voice TEXT NOT NULL,
    speed REAL NOT NULL,
    last_opened_iso TEXT NOT NULL,
    speech_index_version INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_entries_last_opened ON entries(last_opened_iso DESC);
CREATE INDEX IF NOT EXISTS idx_entries_resolved_path ON entries(resolved_path);
CREATE TABLE IF NOT EXISTS bookmarks (
    file_path TEXT NOT NULL REFERENCES entries(file_path) ON DELETE CASCADE,
    section_index INTEGER NOT NULL,
    chunk_index INTEGER NOT NULL,
    label TEXT NOT NULL,
    created_iso TEXT NOT NULL,
    PRIMARY KEY (file_path, section_index, chunk_index)
);
"""


def _from_json(raw: bytes | str) -> Any:
    if _pydantic_from_json is not None:
        return _pydantic_from_json(raw)
    return json.loads(raw)


def _to_json_str(value: Any) -> str:
    if _pydantic_to_json is not None:
        try:
            return _pydantic_to_json(value).decode("utf-8")
        except (TypeError, ValueError):
            pass
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _normalize_file_path(file_path: str | Path) -> str:
    """Normalize a file path to an absolute string without breaking symlinks like /tmp."""
    expanded = os.path.expanduser(str(file_path))
    return os.path.abspath(expanded)


def _safe_resolve_path(file_path: str | Path) -> str:
    """Resolve symlinks when possible for fallback path matching."""
    try:
        return str(Path(file_path).expanduser().resolve())
    except OSError:
        return _normalize_file_path(file_path)


def _clone_bookmark(bookmark: BookmarkEntry) -> BookmarkEntry:
    return BookmarkEntry(
        section_index=bookmark.section_index,
        chunk_index=bookmark.chunk_index,
        label=bookmark.label,
        created_iso=bookmark.created_iso,
    )


def _clone_entry(entry: LibraryEntry) -> LibraryEntry:
    return LibraryEntry(
        file_path=entry.file_path,
        title=entry.title,
        author=entry.author,
        format=entry.format,
        last_section_index=entry.last_section_index,
        last_chunk_index=entry.last_chunk_index,
        total_sections=entry.total_sections,
        voice=entry.voice,
        speed=entry.speed,
        last_opened_iso=entry.last_opened_iso,
        bookmarks=[_clone_bookmark(b) for b in entry.bookmarks],
        speech_index_version=entry.speech_index_version,
    )


def _entry_to_dict(entry: LibraryEntry) -> dict[str, Any]:
    return {
        "file_path": entry.file_path,
        "title": entry.title,
        "author": entry.author,
        "format": entry.format,
        "last_section_index": entry.last_section_index,
        "last_chunk_index": entry.last_chunk_index,
        "total_sections": entry.total_sections,
        "voice": entry.voice,
        "speed": entry.speed,
        "last_opened_iso": entry.last_opened_iso,
        "speech_index_version": entry.speech_index_version,
        "bookmarks": [
            {
                "section_index": b.section_index,
                "chunk_index": b.chunk_index,
                "label": b.label,
                "created_iso": b.created_iso,
            }
            for b in entry.bookmarks
        ],
    }


def _parse_bookmark(raw: Any) -> BookmarkEntry | None:
    if not isinstance(raw, dict):
        return None
    try:
        section_index = max(0, int(raw.get("section_index", 0)))
        chunk_index = max(0, int(raw.get("chunk_index", 0)))
        label = str(raw.get("label", "")).strip() or f"Section {section_index + 1}"
        created_iso = str(raw.get("created_iso", ""))
        return BookmarkEntry(
            section_index=section_index,
            chunk_index=chunk_index,
            label=label,
            created_iso=created_iso,
        )
    except (TypeError, ValueError):
        return None


def _parse_entry(raw: Any) -> LibraryEntry | None:
    if not isinstance(raw, dict):
        return None
    raw_path = raw.get("file_path")
    if not isinstance(raw_path, str) or not raw_path.strip():
        return None
    try:
        file_path = _normalize_file_path(raw_path)
        title = str(raw.get("title") or Path(file_path).stem)
        author = str(raw.get("author") or "Unknown Author")
        fmt = str(raw.get("format") or Path(file_path).suffix.lstrip(".").lower() or "epub")
        last_section_index = max(0, int(raw.get("last_section_index", 0)))
        last_chunk_index = max(0, int(raw.get("last_chunk_index", 0)))
        total_sections = max(0, int(raw.get("total_sections", 0)))
        voice = str(raw.get("voice") or "Easton")
        speed = float(raw.get("speed", 1.0))
        last_opened_iso = str(raw.get("last_opened_iso") or "")
        speech_index_version = max(0, int(raw.get("speech_index_version", 0)))

        bookmarks: list[BookmarkEntry] = []
        raw_bookmarks = raw.get("bookmarks", [])
        if isinstance(raw_bookmarks, list):
            seen_coords: set[tuple[int, int]] = set()
            for item in raw_bookmarks:
                bm = _parse_bookmark(item)
                if bm is not None:
                    coord = (bm.section_index, bm.chunk_index)
                    if coord not in seen_coords:
                        seen_coords.add(coord)
                        bookmarks.append(bm)

        return LibraryEntry(
            file_path=file_path,
            title=title,
            author=author,
            format=fmt,
            last_section_index=last_section_index,
            last_chunk_index=last_chunk_index,
            total_sections=total_sections,
            voice=voice,
            speed=speed,
            last_opened_iso=last_opened_iso,
            bookmarks=bookmarks,
            speech_index_version=speech_index_version,
        )
    except (TypeError, ValueError):
        return None


def _resolve_store_config(
    storage_path: Path | None,
    engine: EngineMode | None,
    max_entries: int | None,
) -> tuple[Path, Literal["json", "sqlite"], int]:
    raw_engine = "auto" if engine is None else str(engine).strip().lower()
    if raw_engine not in {"auto", "json", "sqlite"}:
        raise ValueError(f"Unsupported LibraryStore engine: {engine!r}")

    env_sqlite = os.environ.get("PHONON_LIBRARY_ENGINE", "").strip().lower() == "sqlite"
    active_engine: Literal["json", "sqlite"]

    if storage_path is None:
        if raw_engine == "sqlite" or (raw_engine == "auto" and env_sqlite):
            active_engine = "sqlite"
            resolved_path = Path.home() / ".document_reader" / "library.db"
        else:
            active_engine = "json"
            resolved_path = Path.home() / ".document_reader" / "library.json"
    else:
        resolved_path = Path(storage_path).expanduser()
        suffix = resolved_path.suffix.lower()
        if raw_engine == "sqlite":
            active_engine = "sqlite"
        elif raw_engine == "json":
            active_engine = "json"
        elif suffix in _SQLITE_SUFFIXES:
            active_engine = "sqlite"
        elif suffix == ".json":
            active_engine = "json"
        elif env_sqlite:
            active_engine = "sqlite"
        else:
            active_engine = "json"

    if max_entries is not None:
        resolved_max = max(1, int(max_entries))
    elif active_engine == "sqlite":
        resolved_max = DEFAULT_SQLITE_MAX_ENTRIES
    else:
        resolved_max = MAX_RECENT_ENTRIES

    return resolved_path, active_engine, resolved_max


class LibraryStore:
    """Thread-safe JSON or SQLite WAL persistence store for documents, bookmarks, and preferences."""

    def __init__(
        self,
        storage_path: Path | None = None,
        *,
        engine: EngineMode | None = None,
        max_entries: int | None = None,
    ) -> None:
        resolved_path, active_engine, resolved_max = _resolve_store_config(
            storage_path, engine, max_entries
        )
        self._storage_path = resolved_path
        self._engine: Literal["json", "sqlite"] = active_engine
        self._max_entries = resolved_max

        self._lock = threading.RLock()
        self._preferences: dict[str, Any] = dict(DEFAULT_PREFERENCES)
        self._entries: list[LibraryEntry] = []
        self._index_by_norm_path: dict[str, int] = {}
        self._loaded_stat: tuple[int, int, int, int] | None = None
        self._disk_payload_valid: bool = False
        self._last_timestamp: datetime | None = None

        # SQLite WAL engine state.
        self._conn: sqlite3.Connection | None = None
        self._db_identity: tuple[int, int] | None = None
        self._loaded_data_version: int | None = None
        self._pos_cache: dict[str, tuple[int, int]] = {}

        if self._engine == "sqlite":
            self._init_sqlite_unlocked()
        else:
            self._load_unlocked()

    @property
    def storage_path(self) -> Path:
        """Return the resolved path to the backing library file (`.json` or `.db`)."""
        return self._storage_path

    @property
    def engine(self) -> Literal["json", "sqlite"]:
        """Return the active persistence engine (`'json'` or `'sqlite'`)."""
        return self._engine

    @property
    def max_entries(self) -> int:
        """Return the maximum number of retained library entries."""
        return self._max_entries

    def close(self) -> None:
        """Close any open SQLite connection cleanly so file descriptors never leak."""
        with self._lock:
            self._close_sqlite_conn_unlocked()

    def __enter__(self) -> LibraryStore:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.close()

    def __del__(self) -> None:
        conn = getattr(self, "_conn", None)
        if conn is not None:
            try:
                conn.close()
            except Exception:  # noqa: BLE001
                pass
            self._conn = None

    def _stat_storage_unlocked(self) -> tuple[int, int, int, int]:
        """Return `(st_dev, st_ino, st_size, st_mtime_ns)` or `_MISSING_STAT` in 1 syscall."""
        try:
            st = os.stat(self._storage_path)
        except OSError:
            return _MISSING_STAT
        if not stat.S_ISREG(st.st_mode):
            return _MISSING_STAT
        return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)

    def _absorb_iso_timestamp_unlocked(self, iso_value: str) -> None:
        if not iso_value:
            return
        try:
            ts = datetime.fromisoformat(iso_value)
            if ts.tzinfo is None:
                ts = ts.replace(tzinfo=timezone.utc)
            if self._last_timestamp is None or ts > self._last_timestamp:
                self._last_timestamp = ts
        except ValueError:
            pass

    def _next_iso_timestamp(self) -> str:
        """Generate a monotonically increasing UTC ISO-8601 timestamp."""
        now = datetime.now(timezone.utc)
        if self._last_timestamp is not None and now <= self._last_timestamp:
            now = self._last_timestamp + timedelta(microseconds=1)
        self._last_timestamp = now
        return now.isoformat()

    # -------------------------------------------------------------------------
    # JSON Engine
    # -------------------------------------------------------------------------

    def _rebuild_index_unlocked(self) -> None:
        """Synchronize the O(1) normalized file-path -> entry index lookup map."""
        index_map: dict[str, int] = {}
        for idx, entry in enumerate(self._entries):
            index_map.setdefault(entry.file_path, idx)
        self._index_by_norm_path = index_map

    def _reload_if_changed_unlocked(self) -> None:
        """Skip disk read + JSON parse when `(dev, ino, size, mtime_ns)` is unchanged."""
        current_stat = self._stat_storage_unlocked()
        if self._loaded_stat is not None and current_stat == self._loaded_stat:
            return
        self._load_unlocked(stat_hint=current_stat)

    def _load_unlocked(self, *, stat_hint: tuple[int, int, int, int] | None = None) -> None:
        """Load state from JSON on disk, recovering gracefully from missing or corrupt payloads."""
        current_stat = stat_hint if stat_hint is not None else self._stat_storage_unlocked()
        if current_stat == _MISSING_STAT:
            self._preferences = dict(DEFAULT_PREFERENCES)
            self._entries = []
            self._index_by_norm_path = {}
            self._loaded_stat = _MISSING_STAT
            self._disk_payload_valid = False
            return

        try:
            raw_text = self._storage_path.read_text(encoding="utf-8")
            # Re-stat after read so `_loaded_stat` reflects the exact file version parsed.
            post_stat = self._stat_storage_unlocked()
            payload = _from_json(raw_text)
        except (OSError, UnicodeDecodeError, TypeError, ValueError):
            self._preferences = dict(DEFAULT_PREFERENCES)
            self._entries = []
            self._index_by_norm_path = {}
            self._loaded_stat = self._stat_storage_unlocked()
            self._disk_payload_valid = False
            return

        if not isinstance(payload, dict):
            self._preferences = dict(DEFAULT_PREFERENCES)
            self._entries = []
            self._index_by_norm_path = {}
            self._loaded_stat = post_stat
            self._disk_payload_valid = False
            return

        merged_prefs = dict(DEFAULT_PREFERENCES)
        raw_prefs = payload.get("preferences")
        if isinstance(raw_prefs, dict):
            merged_prefs.update(raw_prefs)
        self._preferences = merged_prefs

        parsed_entries: list[LibraryEntry] = []
        raw_entries = payload.get("entries")
        if isinstance(raw_entries, list):
            seen_paths: set[str] = set()
            for item in raw_entries:
                entry = _parse_entry(item)
                if entry is not None and entry.file_path not in seen_paths:
                    seen_paths.add(entry.file_path)
                    parsed_entries.append(entry)

        parsed_entries.sort(key=lambda e: e.last_opened_iso, reverse=True)
        self._entries = parsed_entries[: self._max_entries]
        self._rebuild_index_unlocked()
        self._loaded_stat = post_stat
        self._disk_payload_valid = True

        for entry in self._entries:
            self._absorb_iso_timestamp_unlocked(entry.last_opened_iso)

    def _save_unlocked(self) -> None:
        """Atomically persist current preferences and entries to JSON."""
        self._entries.sort(key=lambda e: e.last_opened_iso, reverse=True)
        self._entries = self._entries[: self._max_entries]
        self._rebuild_index_unlocked()

        payload = {
            "version": 1,
            "preferences": dict(self._preferences),
            "entries": [_entry_to_dict(e) for e in self._entries],
        }
        serialized = json.dumps(payload, indent=2, ensure_ascii=False)

        parent_dir = self._storage_path.parent
        parent_dir.mkdir(parents=True, exist_ok=True)

        fd, tmp_name = tempfile.mkstemp(
            prefix=f".{self._storage_path.name}.",
            suffix=".tmp",
            dir=str(parent_dir),
        )
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as tmp_file:
                tmp_file.write(serialized)
                tmp_file.flush()
                os.fsync(tmp_file.fileno())
            os.replace(tmp_name, self._storage_path)
            self._loaded_stat = self._stat_storage_unlocked()
            self._disk_payload_valid = True
        except BaseException:
            self._loaded_stat = None
            self._disk_payload_valid = False
            try:
                if os.path.exists(tmp_name):
                    os.unlink(tmp_name)
            except OSError:
                pass
            raise

    def _find_entry_index_unlocked(self, file_path: str | Path) -> int | None:
        norm_target = _normalize_file_path(file_path)
        idx = self._index_by_norm_path.get(norm_target)
        if idx is not None:
            return idx

        resolved_target = _safe_resolve_path(file_path)
        idx = self._index_by_norm_path.get(resolved_target)
        if idx is not None:
            return idx

        for fallback_idx, entry in enumerate(self._entries):
            if _safe_resolve_path(entry.file_path) == resolved_target:
                return fallback_idx

        return None

    # -------------------------------------------------------------------------
    # SQLite WAL Engine
    # -------------------------------------------------------------------------

    def _close_sqlite_conn_unlocked(self) -> None:
        if self._conn is not None:
            try:
                self._conn.close()
            except sqlite3.Error:
                pass
            self._conn = None
        self._db_identity = None
        self._loaded_data_version = None
        self._pos_cache.clear()

    def _mark_sqlite_corrupt_unlocked(self) -> None:
        corrupt_snapshot: bytes | None = None
        if self._conn is not None:
            st = self._stat_storage_unlocked()
            if (
                st != _MISSING_STAT
                and 0 < st[2] <= 65536
                and not self._has_valid_sqlite_header_unlocked(st[2])
            ):
                try:
                    corrupt_snapshot = self._storage_path.read_bytes()
                except OSError:
                    corrupt_snapshot = None
        self._close_sqlite_conn_unlocked()
        if corrupt_snapshot is not None:
            for sidecar in (
                Path(f"{self._storage_path}-wal"),
                Path(f"{self._storage_path}-shm"),
            ):
                try:
                    sidecar.unlink(missing_ok=True)
                except OSError:
                    pass
            try:
                if self._storage_path.read_bytes() != corrupt_snapshot:
                    self._storage_path.write_bytes(corrupt_snapshot)
            except OSError:
                pass
        self._preferences = dict(DEFAULT_PREFERENCES)
        self._loaded_stat = self._stat_storage_unlocked()
        self._disk_payload_valid = False

    def _has_valid_sqlite_header_unlocked(self, file_size: int) -> bool:
        if file_size == 0:
            return True
        if file_size < len(_SQLITE_HEADER_MAGIC):
            return False
        try:
            with self._storage_path.open("rb") as fh:
                return fh.read(len(_SQLITE_HEADER_MAGIC)) == _SQLITE_HEADER_MAGIC
        except OSError:
            return False

    @contextmanager
    def _sqlite_tx_unlocked(self, conn: sqlite3.Connection) -> Iterator[sqlite3.Connection]:
        conn.execute("BEGIN IMMEDIATE")
        try:
            yield conn
            conn.execute("COMMIT")
        except BaseException:
            try:
                conn.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise

    def _sibling_legacy_json_path(self) -> Path | None:
        if self._storage_path.suffix.lower() == ".json":
            return None
        candidate = self._storage_path.with_suffix(".json")
        if candidate == self._storage_path:
            return None
        return candidate

    def _read_legacy_json_for_migration(self) -> tuple[dict[str, Any], list[LibraryEntry]] | None:
        sibling = self._sibling_legacy_json_path()
        if sibling is None or not sibling.is_file():
            return None
        try:
            raw_text = sibling.read_text(encoding="utf-8")
            payload = _from_json(raw_text)
        except (OSError, UnicodeDecodeError, TypeError, ValueError):
            return None
        if not isinstance(payload, dict):
            return None

        merged_prefs = dict(DEFAULT_PREFERENCES)
        raw_prefs = payload.get("preferences")
        if isinstance(raw_prefs, dict):
            merged_prefs.update(raw_prefs)

        parsed_entries: list[LibraryEntry] = []
        raw_entries = payload.get("entries")
        if isinstance(raw_entries, list):
            seen_paths: set[str] = set()
            for item in raw_entries:
                entry = _parse_entry(item)
                if entry is not None and entry.file_path not in seen_paths:
                    seen_paths.add(entry.file_path)
                    parsed_entries.append(entry)
        parsed_entries.sort(key=lambda e: e.last_opened_iso, reverse=True)
        return merged_prefs, parsed_entries[: self._max_entries]

    def _init_sqlite_unlocked(self) -> None:
        current_stat = self._stat_storage_unlocked()
        sibling = self._sibling_legacy_json_path()
        has_sibling_json = sibling is not None and sibling.is_file()
        if current_stat == _MISSING_STAT and not has_sibling_json:
            # Defer creating empty `.db` on disk until the first write (avoid touching
            # `~/.document_reader/` during read-only default construction).
            self._preferences = dict(DEFAULT_PREFERENCES)
            self._loaded_stat = _MISSING_STAT
            self._disk_payload_valid = False
            return
        self._connect_and_boot_sqlite_unlocked(allow_migration=True)

    def _connect_and_boot_sqlite_unlocked(
        self,
        *,
        allow_migration: bool,
        seed_preferences: dict[str, Any] | None = None,
    ) -> bool:
        self._close_sqlite_conn_unlocked()
        current_stat = self._stat_storage_unlocked()
        if current_stat != _MISSING_STAT and not self._has_valid_sqlite_header_unlocked(
            current_stat[2]
        ):
            self._mark_sqlite_corrupt_unlocked()
            return False

        try:
            self._storage_path.parent.mkdir(parents=True, exist_ok=True)
            conn = sqlite3.connect(
                str(self._storage_path),
                timeout=5.0,
                isolation_level=None,
                check_same_thread=False,
            )
            conn.execute("PRAGMA busy_timeout=5000")
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute("PRAGMA synchronous=NORMAL")
            conn.execute("PRAGMA foreign_keys=ON")
            conn.execute("PRAGMA temp_store=MEMORY")

            conn.executescript(_SQLITE_SCHEMA_SQL)
            (meta_count,) = conn.execute("SELECT COUNT(*) FROM meta").fetchone()

            if meta_count == 0:
                migrated = self._read_legacy_json_for_migration() if allow_migration else None
                with self._sqlite_tx_unlocked(conn):
                    (recheck_meta,) = conn.execute("SELECT COUNT(*) FROM meta").fetchone()
                    if recheck_meta == 0:
                        if migrated is not None:
                            mig_prefs, mig_entries = migrated
                            conn.executemany(
                                "INSERT OR REPLACE INTO preferences(key, value_json) VALUES (?, ?)",
                                [(k, _to_json_str(v)) for k, v in mig_prefs.items()],
                            )
                            for entry in mig_entries:
                                conn.execute(
                                    """
                                    INSERT OR REPLACE INTO entries(
                                        file_path, resolved_path, title, author, format,
                                        last_section_index, last_chunk_index, total_sections,
                                        voice, speed, last_opened_iso, speech_index_version
                                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                                    """,
                                    (
                                        entry.file_path,
                                        _safe_resolve_path(entry.file_path),
                                        entry.title,
                                        entry.author,
                                        entry.format,
                                        entry.last_section_index,
                                        entry.last_chunk_index,
                                        entry.total_sections,
                                        entry.voice,
                                        entry.speed,
                                        entry.last_opened_iso,
                                        entry.speech_index_version,
                                    ),
                                )
                                if entry.bookmarks:
                                    conn.executemany(
                                        """
                                        INSERT OR REPLACE INTO bookmarks(
                                            file_path, section_index, chunk_index, label, created_iso
                                        ) VALUES (?, ?, ?, ?, ?)
                                        """,
                                        [
                                            (
                                                entry.file_path,
                                                bm.section_index,
                                                bm.chunk_index,
                                                bm.label,
                                                bm.created_iso,
                                            )
                                            for bm in entry.bookmarks
                                        ],
                                    )
                            conn.execute(
                                "INSERT OR REPLACE INTO meta(key, value) VALUES ('migrated_from_json', '1')"
                            )
                        else:
                            init_prefs = (
                                dict(seed_preferences)
                                if seed_preferences is not None
                                else dict(DEFAULT_PREFERENCES)
                            )
                            conn.executemany(
                                "INSERT OR REPLACE INTO preferences(key, value_json) VALUES (?, ?)",
                                [(k, _to_json_str(v)) for k, v in init_prefs.items()],
                            )
                        conn.execute(
                            "INSERT OR REPLACE INTO meta(key, value) VALUES ('schema_version', '1')"
                        )

            self._conn = conn
            self._reload_sqlite_cache_unlocked()
            post_stat = self._stat_storage_unlocked()
            self._loaded_stat = post_stat
            self._db_identity = (post_stat[0], post_stat[1]) if post_stat != _MISSING_STAT else None
            self._disk_payload_valid = True
            return True
        except (sqlite3.DatabaseError, OSError):
            try:
                conn.close()  # type: ignore[possibly-undefined]
            except Exception:  # noqa: BLE001
                pass
            self._mark_sqlite_corrupt_unlocked()
            return False

    def _reload_sqlite_cache_unlocked(self) -> None:
        conn = self._conn
        assert conn is not None
        merged = dict(DEFAULT_PREFERENCES)
        for key, value_json in conn.execute("SELECT key, value_json FROM preferences"):
            try:
                merged[str(key)] = _from_json(value_json)
            except (TypeError, ValueError):
                continue
        self._preferences = merged
        self._pos_cache.clear()
        row = conn.execute("SELECT MAX(last_opened_iso) FROM entries").fetchone()
        if row and row[0]:
            self._absorb_iso_timestamp_unlocked(str(row[0]))
        (dv,) = conn.execute("PRAGMA data_version").fetchone()
        self._loaded_data_version = int(dv)

    def _refresh_sqlite_after_write_unlocked(self) -> None:
        conn = self._conn
        assert conn is not None
        (dv,) = conn.execute("PRAGMA data_version").fetchone()
        self._loaded_data_version = int(dv)
        post_stat = self._stat_storage_unlocked()
        self._loaded_stat = post_stat
        if post_stat != _MISSING_STAT:
            self._db_identity = (post_stat[0], post_stat[1])
        self._disk_payload_valid = True

    def _sync_sqlite_unlocked(self) -> None:
        """Synchronize in-memory cache with SQLite `(db_stat, PRAGMA data_version)`."""
        current_stat = self._stat_storage_unlocked()

        if self._conn is None:
            if current_stat == _MISSING_STAT:
                if self._loaded_stat != _MISSING_STAT:
                    self._preferences = dict(DEFAULT_PREFERENCES)
                    self._loaded_stat = _MISSING_STAT
                    self._disk_payload_valid = False
                return
            if (
                not self._disk_payload_valid
                and self._loaded_stat is not None
                and current_stat == self._loaded_stat
            ):
                return
            self._connect_and_boot_sqlite_unlocked(allow_migration=True)
            return

        if current_stat == _MISSING_STAT:
            self._mark_sqlite_corrupt_unlocked()
            return

        if self._db_identity is not None and (current_stat[0], current_stat[1]) != self._db_identity:
            self._connect_and_boot_sqlite_unlocked(allow_migration=False)
            return

        if current_stat != self._loaded_stat:
            if not self._has_valid_sqlite_header_unlocked(current_stat[2]):
                self._mark_sqlite_corrupt_unlocked()
                return
            try:
                qc_row = self._conn.execute("PRAGMA quick_check(1)").fetchone()
                if not qc_row or qc_row[0] != "ok":
                    self._mark_sqlite_corrupt_unlocked()
                    return
                self._reload_sqlite_cache_unlocked()
                self._loaded_stat = current_stat
                return
            except sqlite3.DatabaseError:
                self._mark_sqlite_corrupt_unlocked()
                return

        try:
            (dv,) = self._conn.execute("PRAGMA data_version").fetchone()
            if int(dv) != self._loaded_data_version:
                self._reload_sqlite_cache_unlocked()
        except sqlite3.DatabaseError:
            self._mark_sqlite_corrupt_unlocked()

    def _ensure_writable_sqlite_unlocked(self) -> sqlite3.Connection:
        """Return a healthy writable SQLite connection, replacing a missing or corrupt `.db` cleanly."""
        if self._conn is not None and self._disk_payload_valid:
            return self._conn

        current_stat = self._stat_storage_unlocked()
        is_missing = current_stat == _MISSING_STAT
        preserved_prefs = dict(self._preferences)
        self._close_sqlite_conn_unlocked()

        if not is_missing:
            # Self-heal corrupt `.db` file and any stale `-wal` / `-shm` sidecars.
            for candidate in (
                self._storage_path,
                Path(f"{self._storage_path}-wal"),
                Path(f"{self._storage_path}-shm"),
            ):
                try:
                    candidate.unlink(missing_ok=True)
                except OSError:
                    pass

        ok = self._connect_and_boot_sqlite_unlocked(
            allow_migration=is_missing,
            seed_preferences=preserved_prefs if not is_missing else None,
        )
        if not ok or self._conn is None:
            raise sqlite3.DatabaseError(
                f"Failed to initialize SQLite library database at {self._storage_path}"
            )
        return self._conn

    def _find_sqlite_entry_row_unlocked(
        self, conn: sqlite3.Connection, file_path: str | Path
    ) -> sqlite3.Row | tuple[Any, ...] | None:
        cols = (
            "file_path, resolved_path, title, author, format, last_section_index, "
            "last_chunk_index, total_sections, voice, speed, last_opened_iso, speech_index_version"
        )
        norm_target = _normalize_file_path(file_path)
        row = conn.execute(f"SELECT {cols} FROM entries WHERE file_path = ?", (norm_target,)).fetchone()
        if row is not None:
            return row

        resolved_target = _safe_resolve_path(file_path)
        if resolved_target != norm_target:
            row = conn.execute(
                f"SELECT {cols} FROM entries WHERE file_path = ?", (resolved_target,)
            ).fetchone()
            if row is not None:
                return row

        return conn.execute(
            f"SELECT {cols} FROM entries WHERE resolved_path = ? ORDER BY last_opened_iso DESC LIMIT 1",
            (resolved_target,),
        ).fetchone()

    def _find_sqlite_matched_path_unlocked(
        self, conn: sqlite3.Connection, file_path: str | Path
    ) -> tuple[str, int, int] | None:
        norm_target = _normalize_file_path(file_path)
        row = conn.execute(
            "SELECT file_path, last_section_index, last_chunk_index FROM entries WHERE file_path = ?",
            (norm_target,),
        ).fetchone()
        if row is not None:
            return str(row[0]), int(row[1]), int(row[2])

        resolved_target = _safe_resolve_path(file_path)
        if resolved_target != norm_target:
            row = conn.execute(
                "SELECT file_path, last_section_index, last_chunk_index FROM entries WHERE file_path = ?",
                (resolved_target,),
            ).fetchone()
            if row is not None:
                return str(row[0]), int(row[1]), int(row[2])

        row = conn.execute(
            """
            SELECT file_path, last_section_index, last_chunk_index
            FROM entries
            WHERE resolved_path = ?
            ORDER BY last_opened_iso DESC
            LIMIT 1
            """,
            (resolved_target,),
        ).fetchone()
        if row is not None:
            return str(row[0]), int(row[1]), int(row[2])
        return None

    def _load_sqlite_bookmarks_unlocked(
        self, conn: sqlite3.Connection, file_path: str
    ) -> list[BookmarkEntry]:
        rows = conn.execute(
            """
            SELECT section_index, chunk_index, label, created_iso
            FROM bookmarks
            WHERE file_path = ?
            ORDER BY rowid ASC
            """,
            (file_path,),
        ).fetchall()
        return [
            BookmarkEntry(
                section_index=int(sec),
                chunk_index=int(chk),
                label=str(lbl),
                created_iso=str(created),
            )
            for sec, chk, lbl, created in rows
        ]

    def _row_to_entry_unlocked(
        self, row: tuple[Any, ...], bookmarks: list[BookmarkEntry]
    ) -> LibraryEntry:
        return LibraryEntry(
            file_path=str(row[0]),
            title=str(row[2]),
            author=str(row[3]),
            format=str(row[4]),
            last_section_index=int(row[5]),
            last_chunk_index=int(row[6]),
            total_sections=int(row[7]),
            voice=str(row[8]),
            speed=float(row[9]),
            last_opened_iso=str(row[10]),
            bookmarks=bookmarks,
            speech_index_version=int(row[11]),
        )

    def _trim_sqlite_entries_unlocked(self, conn: sqlite3.Connection) -> None:
        (total_count,) = conn.execute("SELECT COUNT(*) FROM entries").fetchone()
        if int(total_count) > self._max_entries:
            evicted_rows = conn.execute(
                """
                SELECT file_path FROM entries
                ORDER BY last_opened_iso DESC, file_path ASC
                LIMIT -1 OFFSET ?
                """,
                (self._max_entries,),
            ).fetchall()
            conn.execute(
                """
                DELETE FROM entries
                WHERE file_path IN (
                    SELECT file_path FROM entries
                    ORDER BY last_opened_iso DESC, file_path ASC
                    LIMIT -1 OFFSET ?
                )
                """,
                (self._max_entries,),
            )
            for (evicted_path,) in evicted_rows:
                self._pos_cache.pop(str(evicted_path), None)

    # -------------------------------------------------------------------------
    # Public API
    # -------------------------------------------------------------------------

    def get_preferences(self) -> dict[str, Any]:
        """Return a copy of the stored desktop GUI preferences merged with defaults."""
        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
            else:
                self._reload_if_changed_unlocked()
            return dict(self._preferences)

    def update_preferences(self, **kwargs: Any) -> dict[str, Any]:
        """Update one or more desktop GUI preferences and persist to disk."""
        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if (
                    self._disk_payload_valid
                    and self._loaded_stat != _MISSING_STAT
                    and all(
                        k in self._preferences
                        and self._preferences[k] == v
                        and type(self._preferences[k]) is type(v)
                        for k, v in kwargs.items()
                    )
                ):
                    return dict(self._preferences)
                self._preferences.update(kwargs)
                conn = self._ensure_writable_sqlite_unlocked()
                # `_ensure_writable_sqlite_unlocked` may have migrated sibling JSON on initial creation.
                self._preferences.update(kwargs)
                if kwargs:
                    with self._sqlite_tx_unlocked(conn):
                        conn.executemany(
                            """
                            INSERT INTO preferences(key, value_json) VALUES (?, ?)
                            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json
                            """,
                            [(k, _to_json_str(v)) for k, v in kwargs.items()],
                        )
                self._refresh_sqlite_after_write_unlocked()
                return dict(self._preferences)

            self._reload_if_changed_unlocked()
            if (
                self._disk_payload_valid
                and self._loaded_stat != _MISSING_STAT
                and all(
                    k in self._preferences
                    and self._preferences[k] == v
                    and type(self._preferences[k]) is type(v)
                    for k, v in kwargs.items()
                )
            ):
                return dict(self._preferences)
            self._preferences.update(kwargs)
            self._save_unlocked()
            return dict(self._preferences)

    def list_recent(self, limit: int = MAX_RECENT_ENTRIES) -> list[LibraryEntry]:
        """Return up to `limit` (default 30) recent documents ordered by `last_opened_iso` descending."""
        capped = max(0, int(limit))
        if capped == 0:
            return []

        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if self._conn is None:
                    return []
                conn = self._conn
                rows = conn.execute(
                    """
                    SELECT
                        file_path, resolved_path, title, author, format,
                        last_section_index, last_chunk_index, total_sections,
                        voice, speed, last_opened_iso, speech_index_version
                    FROM entries
                    ORDER BY last_opened_iso DESC
                    LIMIT ?
                    """,
                    (capped,),
                ).fetchall()
                if not rows:
                    return []
                paths = [str(r[0]) for r in rows]
                placeholders = ",".join("?" for _ in paths)
                bm_by_path: dict[str, list[BookmarkEntry]] = {p: [] for p in paths}
                for fp, sec, chk, lbl, created in conn.execute(
                    f"""
                    SELECT file_path, section_index, chunk_index, label, created_iso
                    FROM bookmarks
                    WHERE file_path IN ({placeholders})
                    ORDER BY rowid ASC
                    """,
                    paths,
                ):
                    bm_by_path[str(fp)].append(
                        BookmarkEntry(
                            section_index=int(sec),
                            chunk_index=int(chk),
                            label=str(lbl),
                            created_iso=str(created),
                        )
                    )
                return [
                    self._row_to_entry_unlocked(row, bm_by_path[str(row[0])]) for row in rows
                ]

            self._reload_if_changed_unlocked()
            return [_clone_entry(e) for e in self._entries[:capped]]

    def get_entry(self, file_path: str | Path) -> LibraryEntry | None:
        """Look up a single LibraryEntry by its file path."""
        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if self._conn is None:
                    return None
                row = self._find_sqlite_entry_row_unlocked(self._conn, file_path)
                if row is None:
                    return None
                bookmarks = self._load_sqlite_bookmarks_unlocked(self._conn, str(row[0]))
                return self._row_to_entry_unlocked(row, bookmarks)

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return None
            return _clone_entry(self._entries[idx])

    def upsert_document(
        self,
        doc: ParsedDocument,
        *,
        section_index: int = 0,
        chunk_index: int = 0,
        voice: str = "Easton",
        speed: float = 1.0,
        preserve_position: bool = False,
    ) -> LibraryEntry:
        """Insert or update a document entry in the library while preserving bookmarks."""
        with self._lock:
            norm_path = _normalize_file_path(doc.metadata.file_path)
            fmt_raw = doc.metadata.format
            fmt_str = fmt_raw.value if isinstance(fmt_raw, Enum) else str(fmt_raw)
            speech_index_version = 1 if fmt_str == "pdf" else 0

            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                conn = self._ensure_writable_sqlite_unlocked()
                existing_row = self._find_sqlite_entry_row_unlocked(conn, norm_path)
                existing: LibraryEntry | None = None
                if existing_row is not None:
                    existing_bms = self._load_sqlite_bookmarks_unlocked(
                        conn, str(existing_row[0])
                    )
                    existing = self._row_to_entry_unlocked(existing_row, existing_bms)

                if existing is not None and preserve_position:
                    resolved_section = existing.last_section_index
                    resolved_chunk = existing.last_chunk_index
                else:
                    resolved_section = max(0, int(section_index))
                    resolved_chunk = max(0, int(chunk_index))

                bookmarks = (
                    [_clone_bookmark(b) for b in existing.bookmarks]
                    if existing is not None
                    else []
                )
                remapped_bookmarks = False
                if existing is not None and existing.speech_index_version < speech_index_version:
                    if preserve_position:
                        indices = doc.previous_speech_indices.get(resolved_section, {})
                        resolved_chunk = indices.get(resolved_chunk, resolved_chunk)
                    for bookmark in bookmarks:
                        indices = doc.previous_speech_indices.get(bookmark.section_index, {})
                        new_chk = indices.get(bookmark.chunk_index, bookmark.chunk_index)
                        if new_chk != bookmark.chunk_index:
                            bookmark.chunk_index = new_chk
                            remapped_bookmarks = True

                # Deduplicate any bookmark coordinates that collided after remapping.
                if remapped_bookmarks:
                    deduped: list[BookmarkEntry] = []
                    seen_coords: set[tuple[int, int]] = set()
                    for bm in bookmarks:
                        coord = (bm.section_index, bm.chunk_index)
                        if coord not in seen_coords:
                            seen_coords.add(coord)
                            deduped.append(bm)
                    bookmarks = deduped

                entry = LibraryEntry(
                    file_path=norm_path,
                    title=doc.metadata.title or Path(norm_path).stem,
                    author=doc.metadata.author or "Unknown Author",
                    format=fmt_str,
                    last_section_index=resolved_section,
                    last_chunk_index=resolved_chunk,
                    total_sections=doc.total_sections,
                    voice=(voice or "Easton").strip() or "Easton",
                    speed=float(speed),
                    last_opened_iso=self._next_iso_timestamp(),
                    bookmarks=bookmarks,
                    speech_index_version=speech_index_version,
                )
                resolved_path = _safe_resolve_path(norm_path)

                with self._sqlite_tx_unlocked(conn):
                    alias_changed = existing is not None and existing.file_path != norm_path
                    if alias_changed:
                        conn.execute(
                            "DELETE FROM entries WHERE file_path = ?", (existing.file_path,)
                        )
                        self._pos_cache.pop(existing.file_path, None)

                    conn.execute(
                        """
                        INSERT INTO entries(
                            file_path, resolved_path, title, author, format,
                            last_section_index, last_chunk_index, total_sections,
                            voice, speed, last_opened_iso, speech_index_version
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(file_path) DO UPDATE SET
                            resolved_path = excluded.resolved_path,
                            title = excluded.title,
                            author = excluded.author,
                            format = excluded.format,
                            last_section_index = excluded.last_section_index,
                            last_chunk_index = excluded.last_chunk_index,
                            total_sections = excluded.total_sections,
                            voice = excluded.voice,
                            speed = excluded.speed,
                            last_opened_iso = excluded.last_opened_iso,
                            speech_index_version = excluded.speech_index_version
                        """,
                        (
                            entry.file_path,
                            resolved_path,
                            entry.title,
                            entry.author,
                            entry.format,
                            entry.last_section_index,
                            entry.last_chunk_index,
                            entry.total_sections,
                            entry.voice,
                            entry.speed,
                            entry.last_opened_iso,
                            entry.speech_index_version,
                        ),
                    )

                    if alias_changed or remapped_bookmarks:
                        conn.execute("DELETE FROM bookmarks WHERE file_path = ?", (norm_path,))
                        if bookmarks:
                            conn.executemany(
                                """
                                INSERT INTO bookmarks(
                                    file_path, section_index, chunk_index, label, created_iso
                                ) VALUES (?, ?, ?, ?, ?)
                                """,
                                [
                                    (
                                        norm_path,
                                        bm.section_index,
                                        bm.chunk_index,
                                        bm.label,
                                        bm.created_iso,
                                    )
                                    for bm in bookmarks
                                ],
                            )

                    if existing is None:
                        self._trim_sqlite_entries_unlocked(conn)

                self._pos_cache[norm_path] = (entry.last_section_index, entry.last_chunk_index)
                self._refresh_sqlite_after_write_unlocked()
                return _clone_entry(entry)

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(norm_path)
            existing = self._entries[idx] if idx is not None else None

            if existing is not None and preserve_position:
                resolved_section = existing.last_section_index
                resolved_chunk = existing.last_chunk_index
            else:
                resolved_section = max(0, int(section_index))
                resolved_chunk = max(0, int(chunk_index))

            bookmarks = (
                [_clone_bookmark(b) for b in existing.bookmarks]
                if existing is not None
                else []
            )
            if existing is not None and existing.speech_index_version < speech_index_version:
                if preserve_position:
                    indices = doc.previous_speech_indices.get(resolved_section, {})
                    resolved_chunk = indices.get(resolved_chunk, resolved_chunk)
                for bookmark in bookmarks:
                    indices = doc.previous_speech_indices.get(bookmark.section_index, {})
                    bookmark.chunk_index = indices.get(bookmark.chunk_index, bookmark.chunk_index)

            entry = LibraryEntry(
                file_path=norm_path,
                title=doc.metadata.title or Path(norm_path).stem,
                author=doc.metadata.author or "Unknown Author",
                format=fmt_str,
                last_section_index=resolved_section,
                last_chunk_index=resolved_chunk,
                total_sections=doc.total_sections,
                voice=(voice or "Easton").strip() or "Easton",
                speed=float(speed),
                last_opened_iso=self._next_iso_timestamp(),
                bookmarks=bookmarks,
                speech_index_version=speech_index_version,
            )

            if idx is not None:
                self._entries[idx] = entry
            else:
                self._entries.append(entry)

            self._save_unlocked()
            return _clone_entry(entry)

    def update_position(
        self,
        file_path: str | Path,
        section_index: int,
        chunk_index: int,
    ) -> None:
        """Update the saved reading position for an existing library document in O(1)."""
        new_sec = max(0, int(section_index))
        new_chk = max(0, int(chunk_index))

        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if self._conn is None:
                    return
                conn = self._conn
                norm_target = _normalize_file_path(file_path)
                cached_pos = self._pos_cache.get(norm_target)
                if cached_pos is not None:
                    if cached_pos == (new_sec, new_chk):
                        return
                    matched_path = norm_target
                else:
                    found = self._find_sqlite_matched_path_unlocked(conn, file_path)
                    if found is None:
                        return
                    matched_path, cur_sec, cur_chk = found
                    if cur_sec == new_sec and cur_chk == new_chk:
                        self._pos_cache[matched_path] = (cur_sec, cur_chk)
                        return

                with self._sqlite_tx_unlocked(conn):
                    conn.execute(
                        "UPDATE entries SET last_section_index = ?, last_chunk_index = ? WHERE file_path = ?",
                        (new_sec, new_chk, matched_path),
                    )
                self._pos_cache[matched_path] = (new_sec, new_chk)
                self._refresh_sqlite_after_write_unlocked()
                return

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            entry = self._entries[idx]
            if entry.last_section_index == new_sec and entry.last_chunk_index == new_chk:
                return
            entry.last_section_index = new_sec
            entry.last_chunk_index = new_chk
            self._save_unlocked()

    def add_bookmark(
        self,
        file_path: str | Path,
        section_index: int,
        chunk_index: int,
        label: str,
    ) -> BookmarkEntry:
        """Add or update a bookmark at (section_index, chunk_index) without duplicating."""
        sec_idx = max(0, int(section_index))
        chk_idx = max(0, int(chunk_index))
        clean_label = label.strip() or f"Section {sec_idx + 1}, Chunk {chk_idx + 1}"

        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                conn = self._ensure_writable_sqlite_unlocked()
                found = self._find_sqlite_matched_path_unlocked(conn, file_path)
                created_iso = ""

                with self._sqlite_tx_unlocked(conn):
                    if found is None:
                        matched_path = _normalize_file_path(file_path)
                        opened_iso = self._next_iso_timestamp()
                        conn.execute(
                            """
                            INSERT INTO entries(
                                file_path, resolved_path, title, author, format,
                                last_section_index, last_chunk_index, total_sections,
                                voice, speed, last_opened_iso, speech_index_version
                            ) VALUES (?, ?, ?, ?, ?, 0, 0, 0, 'Easton', 1.0, ?, 0)
                            """,
                            (
                                matched_path,
                                _safe_resolve_path(matched_path),
                                Path(matched_path).stem,
                                "Unknown Author",
                                Path(matched_path).suffix.lstrip(".").lower() or "epub",
                                opened_iso,
                            ),
                        )
                        self._pos_cache[matched_path] = (0, 0)
                        self._trim_sqlite_entries_unlocked(conn)
                    else:
                        matched_path = found[0]

                    existing_bm_row = conn.execute(
                        """
                        SELECT created_iso FROM bookmarks
                        WHERE file_path = ? AND section_index = ? AND chunk_index = ?
                        """,
                        (matched_path, sec_idx, chk_idx),
                    ).fetchone()

                    if existing_bm_row is not None:
                        created_iso = str(existing_bm_row[0])
                        conn.execute(
                            """
                            UPDATE bookmarks SET label = ?
                            WHERE file_path = ? AND section_index = ? AND chunk_index = ?
                            """,
                            (clean_label, matched_path, sec_idx, chk_idx),
                        )
                    else:
                        created_iso = self._next_iso_timestamp()
                        conn.execute(
                            """
                            INSERT INTO bookmarks(
                                file_path, section_index, chunk_index, label, created_iso
                            ) VALUES (?, ?, ?, ?, ?)
                            """,
                            (matched_path, sec_idx, chk_idx, clean_label, created_iso),
                        )

                self._refresh_sqlite_after_write_unlocked()
                return BookmarkEntry(
                    section_index=sec_idx,
                    chunk_index=chk_idx,
                    label=clean_label,
                    created_iso=created_iso,
                )

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                norm_path = _normalize_file_path(file_path)
                entry = LibraryEntry(
                    file_path=norm_path,
                    title=Path(norm_path).stem,
                    author="Unknown Author",
                    format=Path(norm_path).suffix.lstrip(".").lower() or "epub",
                    last_opened_iso=self._next_iso_timestamp(),
                )
                self._entries.append(entry)
            else:
                entry = self._entries[idx]

            for existing_bm in entry.bookmarks:
                if (
                    existing_bm.section_index == sec_idx
                    and existing_bm.chunk_index == chk_idx
                ):
                    existing_bm.label = clean_label
                    self._save_unlocked()
                    return _clone_bookmark(existing_bm)

            new_bm = BookmarkEntry(
                section_index=sec_idx,
                chunk_index=chk_idx,
                label=clean_label,
                created_iso=self._next_iso_timestamp(),
            )
            entry.bookmarks.append(new_bm)
            self._save_unlocked()
            return _clone_bookmark(new_bm)

    def remove_bookmark(
        self,
        file_path: str | Path,
        section_index: int,
        chunk_index: int,
    ) -> None:
        """Remove a bookmark matching (section_index, chunk_index) if present."""
        sec_idx = int(section_index)
        chk_idx = int(chunk_index)

        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if self._conn is None:
                    return
                conn = self._conn
                found = self._find_sqlite_matched_path_unlocked(conn, file_path)
                if found is None:
                    return
                matched_path = found[0]
                with self._sqlite_tx_unlocked(conn):
                    cur = conn.execute(
                        """
                        DELETE FROM bookmarks
                        WHERE file_path = ? AND section_index = ? AND chunk_index = ?
                        """,
                        (matched_path, sec_idx, chk_idx),
                    )
                if cur.rowcount > 0:
                    self._refresh_sqlite_after_write_unlocked()
                return

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            entry = self._entries[idx]
            filtered = [
                b
                for b in entry.bookmarks
                if not (b.section_index == sec_idx and b.chunk_index == chk_idx)
            ]
            if len(filtered) != len(entry.bookmarks):
                entry.bookmarks = filtered
                self._save_unlocked()

    def remove_entry(self, file_path: str | Path) -> None:
        """Remove a document entry from the library if present."""
        with self._lock:
            if self._engine == "sqlite":
                self._sync_sqlite_unlocked()
                if self._conn is None:
                    return
                conn = self._conn
                found = self._find_sqlite_matched_path_unlocked(conn, file_path)
                if found is None:
                    return
                matched_path = found[0]
                with self._sqlite_tx_unlocked(conn):
                    conn.execute("DELETE FROM entries WHERE file_path = ?", (matched_path,))
                self._pos_cache.pop(matched_path, None)
                self._refresh_sqlite_after_write_unlocked()
                return

            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            del self._entries[idx]
            self._save_unlocked()
