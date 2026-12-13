"""Thread-safe JSON persistence for desktop reader library, bookmarks, and preferences."""

from __future__ import annotations

import json
import os
import stat
import tempfile
import threading
from datetime import datetime, timedelta, timezone
from enum import Enum
from pathlib import Path
from typing import Any

from desktop_reader.models import BookmarkEntry, LibraryEntry, ParsedDocument

MAX_RECENT_ENTRIES = 30
_MISSING_STAT: tuple[int, int, int, int] = (-1, -1, -1, -1)

DEFAULT_PREFERENCES: dict[str, Any] = {
    "theme": "dark",
    "font_size": 16,
    "voice": "Easton",
    "speed": 1.0,
    "volume": 1.0,
    "auto_advance_sections": True,
    "auto_ocr_scanned_pdf": False,
    "pdf_view_mode": "split",
}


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


class LibraryStore:
    """Thread-safe JSON persistence store for recent documents, bookmarks, and preferences."""

    def __init__(self, storage_path: Path | None = None) -> None:
        if storage_path is None:
            self._storage_path = Path.home() / ".document_reader" / "library.json"
        else:
            self._storage_path = Path(storage_path).expanduser()

        self._lock = threading.RLock()
        self._preferences: dict[str, Any] = dict(DEFAULT_PREFERENCES)
        self._entries: list[LibraryEntry] = []
        self._index_by_norm_path: dict[str, int] = {}
        self._loaded_stat: tuple[int, int, int, int] | None = None
        self._disk_payload_valid: bool = False
        self._last_timestamp: datetime | None = None

        self._load_unlocked()

    @property
    def storage_path(self) -> Path:
        """Return the resolved path to the backing library JSON file."""
        return self._storage_path

    def _stat_storage_unlocked(self) -> tuple[int, int, int, int]:
        """Return `(st_dev, st_ino, st_size, st_mtime_ns)` or `_MISSING_STAT` in 1 syscall."""
        try:
            st = os.stat(self._storage_path)
        except OSError:
            return _MISSING_STAT
        if not stat.S_ISREG(st.st_mode):
            return _MISSING_STAT
        return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)

    def _rebuild_index_unlocked(self) -> None:
        """Synchronize the O(1) normalized file-path -> entry index lookup map."""
        index_map: dict[str, int] = {}
        for idx, entry in enumerate(self._entries):
            index_map.setdefault(entry.file_path, idx)
        self._index_by_norm_path = index_map

    def _reload_if_changed_unlocked(self) -> None:
        """Skip disk read + JSON parse when `(dev, ino, size, mtime_ns)` is unchanged.

        Why: Previously every `get_preferences`, `list_recent`, and `update_position` call
        re-read and JSON-decoded `library.json` from disk. Checking a single `os.stat`
        tuple (~2 µs) serves in-memory state on cache hits while still detecting external
        in-place edits (`st_size`/`st_mtime_ns` change) and atomic replacements (`st_ino`).
        """
        current_stat = self._stat_storage_unlocked()
        if self._loaded_stat is not None and current_stat == self._loaded_stat:
            return
        self._load_unlocked(stat_hint=current_stat)

    def _next_iso_timestamp(self) -> str:
        """Generate a monotonically increasing UTC ISO-8601 timestamp."""
        now = datetime.now(timezone.utc)
        if self._last_timestamp is not None and now <= self._last_timestamp:
            now = self._last_timestamp + timedelta(microseconds=1)
        self._last_timestamp = now
        return now.isoformat()

    def _load_unlocked(self, *, stat_hint: tuple[int, int, int, int] | None = None) -> None:
        """Load state from disk, recovering gracefully from missing or corrupt JSON."""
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
            payload = json.loads(raw_text)
        except (OSError, UnicodeDecodeError, json.JSONDecodeError, TypeError, ValueError):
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
        self._entries = parsed_entries[:MAX_RECENT_ENTRIES]
        self._rebuild_index_unlocked()
        self._loaded_stat = post_stat
        self._disk_payload_valid = True

        for entry in self._entries:
            if entry.last_opened_iso:
                try:
                    ts = datetime.fromisoformat(entry.last_opened_iso)
                    if ts.tzinfo is None:
                        ts = ts.replace(tzinfo=timezone.utc)
                    if self._last_timestamp is None or ts > self._last_timestamp:
                        self._last_timestamp = ts
                except ValueError:
                    pass

    def _save_unlocked(self) -> None:
        """Atomically persist current preferences and entries to JSON."""
        self._entries.sort(key=lambda e: e.last_opened_iso, reverse=True)
        self._entries = self._entries[:MAX_RECENT_ENTRIES]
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
            # Capture the brand-new inode + mtime + size created by `os.replace`.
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

    def get_preferences(self) -> dict[str, Any]:
        """Return a copy of the stored desktop GUI preferences merged with defaults."""
        with self._lock:
            self._reload_if_changed_unlocked()
            return dict(self._preferences)

    def update_preferences(self, **kwargs: Any) -> dict[str, Any]:
        """Update one or more desktop GUI preferences and persist to disk."""
        with self._lock:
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

    def list_recent(self) -> list[LibraryEntry]:
        """Return up to 30 recent documents ordered by last_opened_iso descending."""
        with self._lock:
            self._reload_if_changed_unlocked()
            return [_clone_entry(e) for e in self._entries[:MAX_RECENT_ENTRIES]]

    def get_entry(self, file_path: str | Path) -> LibraryEntry | None:
        """Look up a single LibraryEntry by its file path."""
        with self._lock:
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
            self._reload_if_changed_unlocked()
            norm_path = _normalize_file_path(doc.metadata.file_path)
            idx = self._find_entry_index_unlocked(norm_path)
            existing = self._entries[idx] if idx is not None else None

            fmt_raw = doc.metadata.format
            fmt_str = fmt_raw.value if isinstance(fmt_raw, Enum) else str(fmt_raw)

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
            speech_index_version = 1 if fmt_str == "pdf" else 0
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
        """Update the saved reading position for an existing library document."""
        with self._lock:
            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            entry = self._entries[idx]
            new_sec = max(0, int(section_index))
            new_chk = max(0, int(chunk_index))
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
        with self._lock:
            self._reload_if_changed_unlocked()
            sec_idx = max(0, int(section_index))
            chk_idx = max(0, int(chunk_index))
            clean_label = label.strip() or f"Section {sec_idx + 1}, Chunk {chk_idx + 1}"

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
        with self._lock:
            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            entry = self._entries[idx]
            sec_idx = int(section_index)
            chk_idx = int(chunk_index)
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
            self._reload_if_changed_unlocked()
            idx = self._find_entry_index_unlocked(file_path)
            if idx is None:
                return
            del self._entries[idx]
            self._save_unlocked()
