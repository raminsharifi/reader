use std::collections::HashSet;
use std::ffi::OsString;
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

use chrono::{DateTime, Duration as ChronoDuration, SecondsFormat, Utc};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use tempfile::Builder as TempFileBuilder;

use crate::error::{EngineError, EngineResult};
use crate::models::{BookmarkEntry, DocumentFormat, LibraryEntry, ParsedDocument, ReaderPreferences};

/// Maximum number of recent document entries retained by default (`library_store.py` parity).
pub const MAX_RECENT_ENTRIES: usize = 30;

/// Standard 16-byte SQLite 3 file header magic.
pub const SQLITE_HEADER_MAGIC: &[u8; 16] = b"SQLite format 3\0";

const SQLITE_SCHEMA_SQL: &str = "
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
";

/// Active persistence engine for `LibraryStore`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StorageBackend {
    Json,
    Sqlite,
}

#[derive(Debug, Serialize, Deserialize)]
struct JsonLibraryPayload {
    version: u32,
    preferences: ReaderPreferences,
    entries: Vec<LibraryEntry>,
}

/// Expand `~` and lexically normalize `.` and `..` without dereferencing symlinks (`os.path.abspath` parity).
pub fn normalize_file_path(path: &Path) -> String {
    let expanded = expand_tilde(path);
    let abs = if expanded.is_absolute() {
        expanded
    } else {
        std::env::current_dir()
            .unwrap_or_else(|_| PathBuf::from("/"))
            .join(expanded)
    };

    let mut normalized = PathBuf::new();
    for comp in abs.components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                normalized.pop();
            }
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized.to_string_lossy().into_owned()
}

/// Resolve symlinks when possible (including parent directory symlinks like `/tmp` -> `/private/tmp` on macOS).
pub fn safe_resolve_path(path: &Path) -> String {
    let expanded = expand_tilde(path);
    if let Ok(canon) = std::fs::canonicalize(&expanded) {
        return canon.to_string_lossy().into_owned();
    }
    if let (Some(parent), Some(name)) = (expanded.parent(), expanded.file_name())
        && let Ok(canon_parent) = std::fs::canonicalize(parent)
    {
        return canon_parent.join(name).to_string_lossy().into_owned();
    }
    normalize_file_path(&expanded)
}

fn expand_tilde(path: &Path) -> PathBuf {
    let s = path.to_string_lossy();
    if s == "~"
        && let Some(home) = home_dir()
    {
        return home;
    }
    if let Some(rest) = s.strip_prefix("~/")
        && let Some(home) = home_dir()
    {
        return home.join(rest);
    }
    path.to_path_buf()
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

fn set_owner_only_permissions(path: &Path) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
    }
    #[cfg(not(unix))]
    {
        let _ = path;
    }
}

fn quarantine_corrupt_file(path: &Path) -> PathBuf {
    let mut corrupt_os = OsString::from(path.as_os_str());
    corrupt_os.push(".corrupt");
    let corrupt_path = PathBuf::from(corrupt_os);
    let _ = std::fs::rename(path, &corrupt_path);
    corrupt_path
}

fn has_sqlite_magic(path: &Path) -> bool {
    let Ok(mut file) = File::open(path) else {
        return false;
    };
    let mut buf = [0u8; 16];
    file.read_exact(&mut buf).is_ok() && &buf == SQLITE_HEADER_MAGIC
}

fn detect_backend_for_path(path: &Path) -> StorageBackend {
    if path.is_file() && has_sqlite_magic(path) {
        return StorageBackend::Sqlite;
    }
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        let lower = ext.to_ascii_lowercase();
        if matches!(lower.as_str(), "db" | "sqlite" | "sqlite3") {
            return StorageBackend::Sqlite;
        }
        if lower == "json" {
            return StorageBackend::Json;
        }
    }
    if std::env::var("PHONON_LIBRARY_ENGINE")
        .map(|v| v.trim().eq_ignore_ascii_case("sqlite"))
        .unwrap_or(false)
    {
        return StorageBackend::Sqlite;
    }
    StorageBackend::Json
}

fn parse_lenient_bookmark(val: &serde_json::Value) -> Option<BookmarkEntry> {
    let obj = val.as_object()?;
    let sec = obj
        .get("section_index")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0) as usize;
    let chk = obj
        .get("chunk_index")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0) as usize;
    let raw_label = obj
        .get("label")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    let label = if raw_label.is_empty() {
        format!("Section {}", sec + 1)
    } else {
        raw_label.to_string()
    };
    let created_iso = obj
        .get("created_iso")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    Some(BookmarkEntry {
        section_index: sec,
        chunk_index: chk,
        label,
        created_iso,
    })
}

fn parse_lenient_entry(val: &serde_json::Value) -> Option<LibraryEntry> {
    let obj = val.as_object()?;
    let raw_path = obj.get("file_path")?.as_str()?.trim();
    if raw_path.is_empty() {
        return None;
    }
    let file_path = normalize_file_path(Path::new(raw_path));
    let path_obj = Path::new(&file_path);

    let title = obj
        .get("title")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToString::to_string)
        .unwrap_or_else(|| {
            path_obj
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("Untitled")
                .to_string()
        });

    let author = obj
        .get("author")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Unknown Author")
        .to_string();

    let format = obj
        .get("format")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| {
            path_obj
                .extension()
                .and_then(|e| e.to_str())
                .map(|s| s.to_ascii_lowercase())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "epub".to_string())
        });

    let last_section_index = obj
        .get("last_section_index")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0) as usize;
    let last_chunk_index = obj
        .get("last_chunk_index")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0) as usize;
    let total_sections = obj
        .get("total_sections")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0) as usize;

    let voice = obj
        .get("voice")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Easton")
        .to_string();

    let speed = obj
        .get("speed")
        .and_then(|v| v.as_f64())
        .filter(|s| s.is_finite() && *s > 0.0)
        .unwrap_or(1.0);

    let last_opened_iso = obj
        .get("last_opened_iso")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    let speech_index_version = obj
        .get("speech_index_version")
        .and_then(|v| v.as_i64())
        .unwrap_or(0)
        .max(0);

    let mut bookmarks = Vec::new();
    if let Some(arr) = obj.get("bookmarks").and_then(|v| v.as_array()) {
        let mut seen = HashSet::new();
        for item in arr {
            if let Some(bm) = parse_lenient_bookmark(item)
                && seen.insert((bm.section_index, bm.chunk_index))
            {
                bookmarks.push(bm);
            }
        }
    }

    Some(LibraryEntry {
        file_path,
        title,
        author,
        format,
        last_section_index,
        last_chunk_index,
        total_sections,
        voice,
        speed,
        last_opened_iso,
        bookmarks,
        speech_index_version,
    })
}

struct StoreState {
    preferences: ReaderPreferences,
    entries: Vec<LibraryEntry>,
    conn: Option<Connection>,
    last_timestamp: Option<DateTime<Utc>>,
}

impl StoreState {
    fn absorb_iso(&mut self, iso: &str) {
        if iso.is_empty() {
            return;
        }
        if let Ok(parsed) = DateTime::parse_from_rfc3339(iso) {
            let utc = parsed.with_timezone(&Utc);
            if self.last_timestamp.is_none_or(|prev| utc > prev) {
                self.last_timestamp = Some(utc);
            }
        }
    }

    fn next_iso_timestamp(&mut self) -> String {
        let mut now = Utc::now();
        if let Some(prev) = self.last_timestamp
            && now <= prev
        {
            now = prev + ChronoDuration::microseconds(1);
        }
        self.last_timestamp = Some(now);
        now.to_rfc3339_opts(SecondsFormat::Micros, true)
    }
}

/// Thread-safe JSON and bundled SQLite WAL persistence store for documents, bookmarks, and preferences.
pub struct LibraryStore {
    storage_path: PathBuf,
    backend: StorageBackend,
    max_entries: usize,
    state: Mutex<StoreState>,
}

impl LibraryStore {
    /// Default `~/.document_reader/library.json` (or `PHONON_LIBRARY_PATH` / `library.db` if configured).
    pub fn default_path() -> PathBuf {
        if let Some(env_path) = std::env::var_os("PHONON_LIBRARY_PATH")
            && !env_path.is_empty()
        {
            return expand_tilde(&PathBuf::from(env_path));
        }
        let use_sqlite = std::env::var("PHONON_LIBRARY_ENGINE")
            .map(|v| v.trim().eq_ignore_ascii_case("sqlite"))
            .unwrap_or(false);
        let base = home_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join(".document_reader");
        if use_sqlite {
            base.join("library.db")
        } else {
            base.join("library.json")
        }
    }

    /// Construct a `LibraryStore` with automatic JSON vs SQLite WAL detection.
    pub fn new(storage_path: Option<PathBuf>) -> EngineResult<Self> {
        let resolved = match storage_path {
            Some(p) => expand_tilde(&p),
            None => Self::default_path(),
        };
        let backend = detect_backend_for_path(&resolved);
        Self::with_options(resolved, backend, MAX_RECENT_ENTRIES)
    }

    /// Open a `LibraryStore` at `path`, auto-detecting JSON vs SQLite WAL by magic header / extension.
    pub fn open(path: impl AsRef<Path>) -> EngineResult<Self> {
        let resolved = expand_tilde(path.as_ref());
        let backend = detect_backend_for_path(&resolved);
        Self::with_options(resolved, backend, MAX_RECENT_ENTRIES)
    }

    /// Explicitly open `path` in JSON mode.
    pub fn open_json(path: impl AsRef<Path>) -> EngineResult<Self> {
        Self::with_options(
            expand_tilde(path.as_ref()),
            StorageBackend::Json,
            MAX_RECENT_ENTRIES,
        )
    }

    /// Explicitly open `path` in bundled SQLite WAL mode.
    pub fn open_sqlite(path: impl AsRef<Path>) -> EngineResult<Self> {
        Self::with_options(
            expand_tilde(path.as_ref()),
            StorageBackend::Sqlite,
            MAX_RECENT_ENTRIES,
        )
    }

    /// Construct a `LibraryStore` with explicit backend and entry retention cap.
    pub fn with_options(
        storage_path: PathBuf,
        backend: StorageBackend,
        max_entries: usize,
    ) -> EngineResult<Self> {
        let store = Self {
            storage_path,
            backend,
            max_entries: max_entries.max(1),
            state: Mutex::new(StoreState {
                preferences: ReaderPreferences::default(),
                entries: Vec::new(),
                conn: None,
                last_timestamp: None,
            }),
        };

        match backend {
            StorageBackend::Json => store.init_json()?,
            StorageBackend::Sqlite => store.init_sqlite()?,
        }

        Ok(store)
    }

    pub fn storage_path(&self) -> &Path {
        &self.storage_path
    }

    pub fn backend(&self) -> StorageBackend {
        self.backend
    }

    pub fn max_entries(&self) -> usize {
        self.max_entries
    }

    /// Checkpoint and close any open SQLite WAL connection cleanly (`library_store.py::close` parity).
    pub fn close(&self) {
        if let Ok(mut state) = self.state.lock()
            && let Some(conn) = state.conn.take()
        {
            let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
            drop(conn);
        }
    }

    // ========================================================================
    // JSON Backend Helpers
    // ========================================================================

    fn init_json(&self) -> EngineResult<()> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;
        self.load_json_into(&mut state);
        Ok(())
    }

    fn load_json_into(&self, state: &mut StoreState) {
        if !self.storage_path.exists() {
            state.preferences = ReaderPreferences::default();
            state.entries.clear();
            return;
        }

        let raw_bytes = match std::fs::read(&self.storage_path) {
            Ok(b) => b,
            Err(_) => {
                state.preferences = ReaderPreferences::default();
                state.entries.clear();
                return;
            }
        };

        let parsed_val: Option<serde_json::Value> = std::str::from_utf8(&raw_bytes)
            .ok()
            .and_then(|s| serde_json::from_str(s).ok());

        let Some(serde_json::Value::Object(root_obj)) = parsed_val else {
            // Quarantine corrupt file to `<filename>.corrupt` (e.g. `library.json.corrupt`) and start clean.
            quarantine_corrupt_file(&self.storage_path);
            state.preferences = ReaderPreferences::default();
            state.entries.clear();
            return;
        };

        state.preferences = root_obj
            .get("preferences")
            .and_then(|v| v.as_object())
            .map(ReaderPreferences::from_json_map)
            .unwrap_or_default();

        let mut parsed_entries = Vec::new();
        if let Some(arr) = root_obj.get("entries").and_then(|v| v.as_array()) {
            let mut seen_paths = HashSet::new();
            for item in arr {
                if let Some(entry) = parse_lenient_entry(item)
                    && seen_paths.insert(entry.file_path.clone())
                {
                    state.absorb_iso(&entry.last_opened_iso);
                    parsed_entries.push(entry);
                }
            }
        }

        parsed_entries.sort_by(|a, b| b.last_opened_iso.cmp(&a.last_opened_iso));
        parsed_entries.truncate(self.max_entries);
        state.entries = parsed_entries;
    }

    fn save_json_from(&self, state: &mut StoreState) -> EngineResult<()> {
        state
            .entries
            .sort_by(|a, b| b.last_opened_iso.cmp(&a.last_opened_iso));
        state.entries.truncate(self.max_entries);

        let payload = JsonLibraryPayload {
            version: 1,
            preferences: state.preferences.clone(),
            entries: state.entries.clone(),
        };
        let serialized = serde_json::to_vec_pretty(&payload)?;

        let parent = self
            .storage_path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        std::fs::create_dir_all(parent)?;

        let prefix = format!(
            ".{}.",
            self.storage_path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("library.json")
        );
        let mut tmp = TempFileBuilder::new()
            .prefix(&prefix)
            .suffix(".tmp")
            .tempfile_in(parent)?;

        set_owner_only_permissions(tmp.path());
        tmp.write_all(&serialized)?;
        tmp.flush()?;
        tmp.as_file().sync_all()?;
        tmp.persist(&self.storage_path)
            .map_err(|e| EngineError::Io(e.error))?;
        set_owner_only_permissions(&self.storage_path);
        Ok(())
    }

    fn find_json_entry_index(entries: &[LibraryEntry], target: &Path) -> Option<usize> {
        let norm_target = normalize_file_path(target);
        if let Some(pos) = entries.iter().position(|e| e.file_path == norm_target) {
            return Some(pos);
        }
        let resolved_target = safe_resolve_path(target);
        if let Some(pos) = entries.iter().position(|e| e.file_path == resolved_target) {
            return Some(pos);
        }
        entries
            .iter()
            .position(|e| safe_resolve_path(Path::new(&e.file_path)) == resolved_target)
    }

    // ========================================================================
    // SQLite WAL Backend Helpers
    // ========================================================================

    fn init_sqlite(&self) -> EngineResult<()> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        let sibling_json = self.sibling_legacy_json_path();
        let has_sibling = sibling_json.as_ref().is_some_and(|p| p.is_file());
        if !self.storage_path.exists() && !has_sibling {
            // Defer creating `.db` on disk until the first write (matching `library_store.py`).
            state.preferences = ReaderPreferences::default();
            return Ok(());
        }

        self.ensure_sqlite_conn(&mut state)?;
        Ok(())
    }

    fn sibling_legacy_json_path(&self) -> Option<PathBuf> {
        if self
            .storage_path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("json"))
        {
            return None;
        }
        let candidate = self.storage_path.with_extension("json");
        (candidate != self.storage_path).then_some(candidate)
    }

    fn read_legacy_json_for_migration(&self) -> Option<(ReaderPreferences, Vec<LibraryEntry>)> {
        let sibling = self.sibling_legacy_json_path()?;
        if !sibling.is_file() {
            return None;
        }
        let raw = std::fs::read_to_string(sibling).ok()?;
        let val: serde_json::Value = serde_json::from_str(&raw).ok()?;
        let obj = val.as_object()?;

        let prefs = obj
            .get("preferences")
            .and_then(|v| v.as_object())
            .map(ReaderPreferences::from_json_map)
            .unwrap_or_default();

        let mut entries = Vec::new();
        if let Some(arr) = obj.get("entries").and_then(|v| v.as_array()) {
            let mut seen = HashSet::new();
            for item in arr {
                if let Some(e) = parse_lenient_entry(item)
                    && seen.insert(e.file_path.clone())
                {
                    entries.push(e);
                }
            }
        }
        entries.sort_by(|a, b| b.last_opened_iso.cmp(&a.last_opened_iso));
        entries.truncate(self.max_entries);
        Some((prefs, entries))
    }

    fn ensure_sqlite_conn(&self, state: &mut StoreState) -> EngineResult<()> {
        if state.conn.is_some() {
            return Ok(());
        }

        if let Some(parent) = self
            .storage_path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
        {
            std::fs::create_dir_all(parent)?;
        }

        if self.storage_path.is_file()
            && let Ok(meta) = std::fs::metadata(&self.storage_path)
            && meta.len() > 0
            && !has_sqlite_magic(&self.storage_path)
        {
            quarantine_corrupt_file(&self.storage_path);
            let _ = std::fs::remove_file(format!("{}-wal", self.storage_path.display()));
            let _ = std::fs::remove_file(format!("{}-shm", self.storage_path.display()));
        }

        let is_new_file = !self.storage_path.exists();
        let conn = match Connection::open(&self.storage_path) {
            Ok(c) => c,
            Err(_) => {
                quarantine_corrupt_file(&self.storage_path);
                Connection::open(&self.storage_path)?
            }
        };

        if is_new_file {
            set_owner_only_permissions(&self.storage_path);
        }

        conn.execute_batch(
            "
            PRAGMA busy_timeout = 5000;
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            PRAGMA temp_store = MEMORY;
            ",
        )?;
        conn.execute_batch(SQLITE_SCHEMA_SQL)?;

        let meta_count: i64 =
            conn.query_row("SELECT COUNT(*) FROM meta", [], |row| row.get(0))?;

        if meta_count == 0 {
            let migrated = self.read_legacy_json_for_migration();
            let tx = conn.unchecked_transaction()?;
            if let Some((mig_prefs, mig_entries)) = migrated {
                for (k, v) in mig_prefs.to_json_map() {
                    let v_str = serde_json::to_string(&v)?;
                    tx.execute(
                        "INSERT OR REPLACE INTO preferences(key, value_json) VALUES (?1, ?2)",
                        params![k, v_str],
                    )?;
                }
                for entry in mig_entries {
                    let resolved_p = safe_resolve_path(Path::new(&entry.file_path));
                    tx.execute(
                        "
                        INSERT OR REPLACE INTO entries(
                            file_path, resolved_path, title, author, format,
                            last_section_index, last_chunk_index, total_sections,
                            voice, speed, last_opened_iso, speech_index_version
                        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                        ",
                        params![
                            entry.file_path,
                            resolved_p,
                            entry.title,
                            entry.author,
                            entry.format,
                            entry.last_section_index as i64,
                            entry.last_chunk_index as i64,
                            entry.total_sections as i64,
                            entry.voice,
                            entry.speed,
                            entry.last_opened_iso,
                            entry.speech_index_version,
                        ],
                    )?;
                    for bm in entry.bookmarks {
                        tx.execute(
                            "
                            INSERT OR REPLACE INTO bookmarks(
                                file_path, section_index, chunk_index, label, created_iso
                            ) VALUES (?1, ?2, ?3, ?4, ?5)
                            ",
                            params![
                                entry.file_path,
                                bm.section_index as i64,
                                bm.chunk_index as i64,
                                bm.label,
                                bm.created_iso,
                            ],
                        )?;
                    }
                }
                tx.execute(
                    "INSERT OR REPLACE INTO meta(key, value) VALUES ('migrated_from_json', '1')",
                    [],
                )?;
            } else {
                for (k, v) in state.preferences.to_json_map() {
                    let v_str = serde_json::to_string(&v)?;
                    tx.execute(
                        "INSERT OR REPLACE INTO preferences(key, value_json) VALUES (?1, ?2)",
                        params![k, v_str],
                    )?;
                }
            }
            tx.execute(
                "INSERT OR REPLACE INTO meta(key, value) VALUES ('schema_version', '1')",
                [],
            )?;
            tx.commit()?;
        }

        // Load preferences & highest timestamp from SQLite.
        let mut pref_map = ReaderPreferences::default().to_json_map();
        {
            let mut stmt = conn.prepare("SELECT key, value_json FROM preferences")?;
            let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
            for row in rows.flatten() {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&row.1) {
                    pref_map.insert(row.0, val);
                }
            }
        }
        state.preferences = ReaderPreferences::from_json_map(&pref_map);

        if let Ok(Some(max_iso)) = conn
            .query_row(
                "SELECT MAX(last_opened_iso) FROM entries",
                [],
                |r| r.get::<_, Option<String>>(0),
            )
            .optional()
            .map(Option::flatten)
        {
            state.absorb_iso(&max_iso);
        }

        set_owner_only_permissions(&self.storage_path);
        state.conn = Some(conn);
        Ok(())
    }

    fn load_sqlite_bookmarks(conn: &Connection, file_path: &str) -> EngineResult<Vec<BookmarkEntry>> {
        let mut stmt = conn.prepare(
            "
            SELECT section_index, chunk_index, label, created_iso
            FROM bookmarks
            WHERE file_path = ?1
            ORDER BY rowid ASC
            ",
        )?;
        let rows = stmt.query_map(params![file_path], |row| {
            Ok(BookmarkEntry {
                section_index: row.get::<_, i64>(0)?.max(0) as usize,
                chunk_index: row.get::<_, i64>(1)?.max(0) as usize,
                label: row.get(2)?,
                created_iso: row.get(3)?,
            })
        })?;
        let mut out = Vec::new();
        for bm in rows {
            out.push(bm?);
        }
        Ok(out)
    }

    fn find_sqlite_entry(conn: &Connection, target: &Path) -> EngineResult<Option<LibraryEntry>> {
        let norm_target = normalize_file_path(target);
        if let Some(entry) = Self::query_sqlite_entry_by_exact_path(conn, &norm_target)? {
            return Ok(Some(entry));
        }

        let resolved_target = safe_resolve_path(target);
        if resolved_target != norm_target
            && let Some(entry) = Self::query_sqlite_entry_by_exact_path(conn, &resolved_target)?
        {
            return Ok(Some(entry));
        }

        let row_opt = conn
            .query_row(
                "
                SELECT file_path, title, author, format, last_section_index, last_chunk_index,
                       total_sections, voice, speed, last_opened_iso, speech_index_version
                FROM entries
                WHERE resolved_path = ?1
                ORDER BY last_opened_iso DESC
                LIMIT 1
                ",
                params![resolved_target],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, i64>(4)?.max(0) as usize,
                        row.get::<_, i64>(5)?.max(0) as usize,
                        row.get::<_, i64>(6)?.max(0) as usize,
                        row.get::<_, String>(7)?,
                        row.get::<_, f64>(8)?,
                        row.get::<_, String>(9)?,
                        row.get::<_, i64>(10)?.max(0),
                    ))
                },
            )
            .optional()?;

        let Some(r) = row_opt else {
            return Ok(None);
        };
        let bookmarks = Self::load_sqlite_bookmarks(conn, &r.0)?;
        Ok(Some(LibraryEntry {
            file_path: r.0,
            title: r.1,
            author: r.2,
            format: r.3,
            last_section_index: r.4,
            last_chunk_index: r.5,
            total_sections: r.6,
            voice: r.7,
            speed: r.8,
            last_opened_iso: r.9,
            bookmarks,
            speech_index_version: r.10,
        }))
    }

    fn query_sqlite_entry_by_exact_path(
        conn: &Connection,
        exact_path: &str,
    ) -> EngineResult<Option<LibraryEntry>> {
        let row_opt = conn
            .query_row(
                "
                SELECT file_path, title, author, format, last_section_index, last_chunk_index,
                       total_sections, voice, speed, last_opened_iso, speech_index_version
                FROM entries
                WHERE file_path = ?1
                ",
                params![exact_path],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, i64>(4)?.max(0) as usize,
                        row.get::<_, i64>(5)?.max(0) as usize,
                        row.get::<_, i64>(6)?.max(0) as usize,
                        row.get::<_, String>(7)?,
                        row.get::<_, f64>(8)?,
                        row.get::<_, String>(9)?,
                        row.get::<_, i64>(10)?.max(0),
                    ))
                },
            )
            .optional()?;

        let Some(r) = row_opt else {
            return Ok(None);
        };
        let bookmarks = Self::load_sqlite_bookmarks(conn, &r.0)?;
        Ok(Some(LibraryEntry {
            file_path: r.0,
            title: r.1,
            author: r.2,
            format: r.3,
            last_section_index: r.4,
            last_chunk_index: r.5,
            total_sections: r.6,
            voice: r.7,
            speed: r.8,
            last_opened_iso: r.9,
            bookmarks,
            speech_index_version: r.10,
        }))
    }

    fn trim_sqlite_entries(conn: &Connection, max_entries: usize) -> EngineResult<()> {
        let total: i64 = conn.query_row("SELECT COUNT(*) FROM entries", [], |r| r.get(0))?;
        if (total as usize) > max_entries {
            conn.execute(
                "
                DELETE FROM entries
                WHERE file_path IN (
                    SELECT file_path FROM entries
                    ORDER BY last_opened_iso DESC, file_path ASC
                    LIMIT -1 OFFSET ?1
                )
                ",
                params![max_entries as i64],
            )?;
        }
        Ok(())
    }

    // ========================================================================
    // Public Persistence API
    // ========================================================================

    /// Return a clone of the current stored `ReaderPreferences`.
    pub fn get_preferences(&self) -> ReaderPreferences {
        let Ok(mut state) = self.state.lock() else {
            return ReaderPreferences::default();
        };
        if self.backend == StorageBackend::Sqlite && state.conn.is_none() && self.storage_path.exists()
        {
            let _ = self.ensure_sqlite_conn(&mut state);
        }
        state.preferences.clone()
    }

    /// Replace preferences in full and persist atomically to disk.
    pub fn update_preferences(&self, prefs: ReaderPreferences) -> EngineResult<ReaderPreferences> {
        let map = prefs.to_json_map();
        self.patch_preferences(&map)
    }

    /// Apply a partial JSON object patch onto stored preferences and persist atomically to disk.
    pub fn patch_preferences(
        &self,
        patch: &serde_json::Map<String, serde_json::Value>,
    ) -> EngineResult<ReaderPreferences> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        match self.backend {
            StorageBackend::Json => {
                state.preferences.apply_patch(patch);
                self.save_json_from(&mut state)?;
                Ok(state.preferences.clone())
            }
            StorageBackend::Sqlite => {
                self.ensure_sqlite_conn(&mut state)?;
                state.preferences.apply_patch(patch);
                let full_map = state.preferences.to_json_map();
                if let Some(conn) = state.conn.as_mut() {
                    let tx = conn.unchecked_transaction()?;
                    for (k, v) in &full_map {
                        let v_str = serde_json::to_string(v)?;
                        tx.execute(
                            "
                            INSERT INTO preferences(key, value_json) VALUES (?1, ?2)
                            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json
                            ",
                            params![k, v_str],
                        )?;
                    }
                    tx.commit()?;
                }
                Ok(state.preferences.clone())
            }
        }
    }

    /// Record opening a parsed document while preserving saved reading position and bookmarks.
    pub fn record_open(
        &self,
        doc: &ParsedDocument,
        voice: &str,
        speed: f64,
    ) -> EngineResult<LibraryEntry> {
        self.upsert_document(doc, 0, 0, voice, speed, true)
    }

    /// Insert or update a document entry in the library while preserving bookmarks and migrating speech indices.
    pub fn upsert_document(
        &self,
        doc: &ParsedDocument,
        section_index: usize,
        chunk_index: usize,
        voice: &str,
        speed: f64,
        preserve_position: bool,
    ) -> EngineResult<LibraryEntry> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        let norm_path = normalize_file_path(&doc.metadata.file_path);
        let resolved_path = safe_resolve_path(&doc.metadata.file_path);
        let fmt_str = doc.metadata.format.as_str().to_string();
        let target_version = match doc.metadata.format {
            DocumentFormat::Epub => DocumentFormat::Epub.expected_speech_index_version(),
            DocumentFormat::Pdf => DocumentFormat::Pdf.expected_speech_index_version(),
        };

        let clean_voice = {
            let v = voice.trim();
            if v.is_empty() { "Easton" } else { v }
        };
        let clean_speed = if speed.is_finite() && speed > 0.0 {
            speed
        } else {
            1.0
        };
        let clean_title = if doc.metadata.title.trim().is_empty() {
            Path::new(&norm_path)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("Untitled")
                .to_string()
        } else {
            doc.metadata.title.clone()
        };
        let clean_author = if doc.metadata.author.trim().is_empty() {
            "Unknown Author".to_string()
        } else {
            doc.metadata.author.clone()
        };

        match self.backend {
            StorageBackend::Json => {
                let existing_idx = Self::find_json_entry_index(&state.entries, Path::new(&norm_path));
                let existing = existing_idx.map(|i| state.entries[i].clone());

                let (resolved_sec, mut resolved_chk) = match (&existing, preserve_position) {
                    (Some(ex), true) => (ex.last_section_index, ex.last_chunk_index),
                    _ => (section_index, chunk_index),
                };

                let mut bookmarks = existing
                    .as_ref()
                    .map(|ex| ex.bookmarks.clone())
                    .unwrap_or_default();

                if let Some(ex) = &existing
                    && ex.speech_index_version < target_version
                {
                    if preserve_position
                        && let Some(sec_map) = doc.previous_speech_indices.get(&resolved_sec)
                        && let Some(&new_chk) = sec_map.get(&resolved_chk)
                    {
                        resolved_chk = new_chk;
                    }
                    let mut remapped = false;
                    for bm in &mut bookmarks {
                        if let Some(sec_map) = doc.previous_speech_indices.get(&bm.section_index)
                            && let Some(&new_chk) = sec_map.get(&bm.chunk_index)
                            && new_chk != bm.chunk_index
                        {
                            bm.chunk_index = new_chk;
                            remapped = true;
                        }
                    }
                    if remapped {
                        let mut seen = HashSet::new();
                        bookmarks.retain(|b| seen.insert((b.section_index, b.chunk_index)));
                    }
                }

                let opened_iso = state.next_iso_timestamp();
                let entry = LibraryEntry {
                    file_path: norm_path,
                    title: clean_title,
                    author: clean_author,
                    format: fmt_str,
                    last_section_index: resolved_sec,
                    last_chunk_index: resolved_chk,
                    total_sections: doc.total_sections(),
                    voice: clean_voice.to_string(),
                    speed: clean_speed,
                    last_opened_iso: opened_iso,
                    bookmarks,
                    speech_index_version: target_version,
                };

                if let Some(idx) = existing_idx {
                    state.entries[idx] = entry.clone();
                } else {
                    state.entries.push(entry.clone());
                }
                self.save_json_from(&mut state)?;
                Ok(entry)
            }
            StorageBackend::Sqlite => {
                self.ensure_sqlite_conn(&mut state)?;
                let existing = match state.conn.as_ref() {
                    Some(conn) => Self::find_sqlite_entry(conn, Path::new(&norm_path))?,
                    None => None,
                };

                let (resolved_sec, mut resolved_chk) = match (&existing, preserve_position) {
                    (Some(ex), true) => (ex.last_section_index, ex.last_chunk_index),
                    _ => (section_index, chunk_index),
                };

                let mut bookmarks = existing
                    .as_ref()
                    .map(|ex| ex.bookmarks.clone())
                    .unwrap_or_default();
                let mut remapped_bookmarks = false;

                if let Some(ex) = &existing
                    && ex.speech_index_version < target_version
                {
                    if preserve_position
                        && let Some(sec_map) = doc.previous_speech_indices.get(&resolved_sec)
                        && let Some(&new_chk) = sec_map.get(&resolved_chk)
                    {
                        resolved_chk = new_chk;
                    }
                    for bm in &mut bookmarks {
                        if let Some(sec_map) = doc.previous_speech_indices.get(&bm.section_index)
                            && let Some(&new_chk) = sec_map.get(&bm.chunk_index)
                            && new_chk != bm.chunk_index
                        {
                            bm.chunk_index = new_chk;
                            remapped_bookmarks = true;
                        }
                    }
                    if remapped_bookmarks {
                        let mut seen = HashSet::new();
                        bookmarks.retain(|b| seen.insert((b.section_index, b.chunk_index)));
                    }
                }

                let opened_iso = state.next_iso_timestamp();
                let entry = LibraryEntry {
                    file_path: norm_path.clone(),
                    title: clean_title,
                    author: clean_author,
                    format: fmt_str,
                    last_section_index: resolved_sec,
                    last_chunk_index: resolved_chk,
                    total_sections: doc.total_sections(),
                    voice: clean_voice.to_string(),
                    speed: clean_speed,
                    last_opened_iso: opened_iso,
                    bookmarks: bookmarks.clone(),
                    speech_index_version: target_version,
                };

                let max_cap = self.max_entries;
                if let Some(conn) = state.conn.as_mut() {
                    let tx = conn.unchecked_transaction()?;
                    let alias_changed = existing
                        .as_ref()
                        .is_some_and(|ex| ex.file_path != norm_path);
                    if let Some(ex) = &existing
                        && alias_changed
                    {
                        tx.execute(
                            "DELETE FROM entries WHERE file_path = ?1",
                            params![ex.file_path],
                        )?;
                    }

                    tx.execute(
                        "
                        INSERT INTO entries(
                            file_path, resolved_path, title, author, format,
                            last_section_index, last_chunk_index, total_sections,
                            voice, speed, last_opened_iso, speech_index_version
                        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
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
                        ",
                        params![
                            entry.file_path,
                            resolved_path,
                            entry.title,
                            entry.author,
                            entry.format,
                            entry.last_section_index as i64,
                            entry.last_chunk_index as i64,
                            entry.total_sections as i64,
                            entry.voice,
                            entry.speed,
                            entry.last_opened_iso,
                            entry.speech_index_version,
                        ],
                    )?;

                    if alias_changed || remapped_bookmarks {
                        tx.execute(
                            "DELETE FROM bookmarks WHERE file_path = ?1",
                            params![norm_path],
                        )?;
                        for bm in &bookmarks {
                            tx.execute(
                                "
                                INSERT INTO bookmarks(
                                    file_path, section_index, chunk_index, label, created_iso
                                ) VALUES (?1, ?2, ?3, ?4, ?5)
                                ",
                                params![
                                    norm_path,
                                    bm.section_index as i64,
                                    bm.chunk_index as i64,
                                    bm.label,
                                    bm.created_iso,
                                ],
                            )?;
                        }
                    }

                    if existing.is_none() {
                        Self::trim_sqlite_entries(&tx, max_cap)?;
                    }
                    tx.commit()?;
                }

                Ok(entry)
            }
        }
    }

    /// Update the saved reading position `(section, chunk)` for an existing library entry.
    pub fn update_position(&self, path: &Path, section: usize, chunk: usize) -> EngineResult<()> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        match self.backend {
            StorageBackend::Json => {
                let Some(idx) = Self::find_json_entry_index(&state.entries, path) else {
                    return Ok(());
                };
                if state.entries[idx].last_section_index == section
                    && state.entries[idx].last_chunk_index == chunk
                {
                    return Ok(());
                }
                state.entries[idx].last_section_index = section;
                state.entries[idx].last_chunk_index = chunk;
                self.save_json_from(&mut state)
            }
            StorageBackend::Sqlite => {
                if state.conn.is_none() && self.storage_path.exists() {
                    self.ensure_sqlite_conn(&mut state)?;
                }
                let Some(conn) = state.conn.as_mut() else {
                    return Ok(());
                };
                let Some(found) = Self::find_sqlite_entry(conn, path)? else {
                    return Ok(());
                };
                if found.last_section_index == section && found.last_chunk_index == chunk {
                    return Ok(());
                }
                conn.execute(
                    "UPDATE entries SET last_section_index = ?1, last_chunk_index = ?2 WHERE file_path = ?3",
                    params![section as i64, chunk as i64, found.file_path],
                )?;
                Ok(())
            }
        }
    }

    /// Look up a single `LibraryEntry` by file path (resolving symlinks seamlessly).
    pub fn get_entry(&self, path: &Path) -> Option<LibraryEntry> {
        let mut state = self.state.lock().ok()?;
        match self.backend {
            StorageBackend::Json => {
                let idx = Self::find_json_entry_index(&state.entries, path)?;
                Some(state.entries[idx].clone())
            }
            StorageBackend::Sqlite => {
                if state.conn.is_none() && self.storage_path.exists() {
                    self.ensure_sqlite_conn(&mut state).ok()?;
                }
                let conn = state.conn.as_ref()?;
                Self::find_sqlite_entry(conn, path).ok().flatten()
            }
        }
    }

    /// Return up to `MAX_RECENT_ENTRIES` (`30`) recent documents sorted by `last_opened_iso` descending.
    pub fn get_recent_entries(&self) -> Vec<LibraryEntry> {
        self.list_recent(self.max_entries.min(MAX_RECENT_ENTRIES))
    }

    /// Return up to `limit` recent documents sorted by `last_opened_iso` descending.
    pub fn list_recent(&self, limit: usize) -> Vec<LibraryEntry> {
        if limit == 0 {
            return Vec::new();
        }
        let Ok(mut state) = self.state.lock() else {
            return Vec::new();
        };

        match self.backend {
            StorageBackend::Json => state.entries.iter().take(limit).cloned().collect(),
            StorageBackend::Sqlite => {
                if state.conn.is_none() && self.storage_path.exists()
                    && self.ensure_sqlite_conn(&mut state).is_err()
                {
                    return Vec::new();
                }
                let Some(conn) = state.conn.as_ref() else {
                    return Vec::new();
                };
                let Ok(mut stmt) = conn.prepare(
                    "
                    SELECT file_path, title, author, format, last_section_index, last_chunk_index,
                           total_sections, voice, speed, last_opened_iso, speech_index_version
                    FROM entries
                    ORDER BY last_opened_iso DESC
                    LIMIT ?1
                    ",
                ) else {
                    return Vec::new();
                };
                let Ok(rows) = stmt.query_map(params![limit as i64], |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, i64>(4)?.max(0) as usize,
                        row.get::<_, i64>(5)?.max(0) as usize,
                        row.get::<_, i64>(6)?.max(0) as usize,
                        row.get::<_, String>(7)?,
                        row.get::<_, f64>(8)?,
                        row.get::<_, String>(9)?,
                        row.get::<_, i64>(10)?.max(0),
                    ))
                }) else {
                    return Vec::new();
                };

                let mut entries = Vec::new();
                for r in rows.flatten() {
                    let bms = Self::load_sqlite_bookmarks(conn, &r.0).unwrap_or_default();
                    entries.push(LibraryEntry {
                        file_path: r.0,
                        title: r.1,
                        author: r.2,
                        format: r.3,
                        last_section_index: r.4,
                        last_chunk_index: r.5,
                        total_sections: r.6,
                        voice: r.7,
                        speed: r.8,
                        last_opened_iso: r.9,
                        bookmarks: bms,
                        speech_index_version: r.10,
                    });
                }
                entries
            }
        }
    }

    /// Remove an entry (and its bookmarks) from the library if present.
    pub fn remove_entry(&self, path: &Path) -> EngineResult<()> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        match self.backend {
            StorageBackend::Json => {
                let Some(idx) = Self::find_json_entry_index(&state.entries, path) else {
                    return Ok(());
                };
                state.entries.remove(idx);
                self.save_json_from(&mut state)
            }
            StorageBackend::Sqlite => {
                if state.conn.is_none() && self.storage_path.exists() {
                    self.ensure_sqlite_conn(&mut state)?;
                }
                let Some(conn) = state.conn.as_mut() else {
                    return Ok(());
                };
                let Some(found) = Self::find_sqlite_entry(conn, path)? else {
                    return Ok(());
                };
                conn.execute(
                    "DELETE FROM entries WHERE file_path = ?1",
                    params![found.file_path],
                )?;
                Ok(())
            }
        }
    }

    /// Add or update a bookmark at `(section, chunk)` without duplicating coordinates.
    pub fn add_bookmark(
        &self,
        path: &Path,
        section: usize,
        chunk: usize,
        label: &str,
    ) -> EngineResult<BookmarkEntry> {
        let clean_label = {
            let trimmed = label.trim();
            if trimmed.is_empty() {
                format!("Section {}, Chunk {}", section + 1, chunk + 1)
            } else {
                trimmed.to_string()
            }
        };

        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        match self.backend {
            StorageBackend::Json => {
                let entry_idx = match Self::find_json_entry_index(&state.entries, path) {
                    Some(i) => i,
                    None => {
                        let norm_path = normalize_file_path(path);
                        let p = Path::new(&norm_path);
                        let opened_iso = state.next_iso_timestamp();
                        state.entries.push(LibraryEntry {
                            file_path: norm_path.clone(),
                            title: p
                                .file_stem()
                                .and_then(|s| s.to_str())
                                .unwrap_or("Untitled")
                                .to_string(),
                            author: "Unknown Author".to_string(),
                            format: p
                                .extension()
                                .and_then(|e| e.to_str())
                                .map(|s| s.to_ascii_lowercase())
                                .filter(|s| !s.is_empty())
                                .unwrap_or_else(|| "epub".to_string()),
                            last_section_index: 0,
                            last_chunk_index: 0,
                            total_sections: 0,
                            voice: "Easton".to_string(),
                            speed: 1.0,
                            last_opened_iso: opened_iso,
                            bookmarks: Vec::new(),
                            speech_index_version: 0,
                        });
                        state.entries.len() - 1
                    }
                };

                if let Some(existing_bm) = state.entries[entry_idx]
                    .bookmarks
                    .iter_mut()
                    .find(|b| b.section_index == section && b.chunk_index == chunk)
                {
                    existing_bm.label = clean_label;
                    let result = existing_bm.clone();
                    self.save_json_from(&mut state)?;
                    return Ok(result);
                }

                let created_iso = state.next_iso_timestamp();
                let new_bm = BookmarkEntry {
                    section_index: section,
                    chunk_index: chunk,
                    label: clean_label,
                    created_iso,
                };
                state.entries[entry_idx].bookmarks.push(new_bm.clone());
                self.save_json_from(&mut state)?;
                Ok(new_bm)
            }
            StorageBackend::Sqlite => {
                self.ensure_sqlite_conn(&mut state)?;
                let found_path = state
                    .conn
                    .as_ref()
                    .and_then(|c| Self::find_sqlite_entry(c, path).ok().flatten())
                    .map(|e| e.file_path);

                let (matched_path, maybe_new_opened_iso) = match found_path {
                    Some(fp) => (fp, None),
                    None => (normalize_file_path(path), Some(state.next_iso_timestamp())),
                };

                let existing_created_iso: Option<String> = match state.conn.as_ref() {
                    Some(conn) => conn
                        .query_row(
                            "
                            SELECT created_iso FROM bookmarks
                            WHERE file_path = ?1 AND section_index = ?2 AND chunk_index = ?3
                            ",
                            params![matched_path, section as i64, chunk as i64],
                            |r| r.get(0),
                        )
                        .optional()?,
                    None => None,
                };

                let created_iso = match existing_created_iso.clone() {
                    Some(ts) => ts,
                    None => state.next_iso_timestamp(),
                };

                let max_cap = self.max_entries;
                if let Some(conn) = state.conn.as_mut() {
                    let tx = conn.unchecked_transaction()?;
                    if let Some(opened_iso) = maybe_new_opened_iso {
                        let p = Path::new(&matched_path);
                        let title = p
                            .file_stem()
                            .and_then(|s| s.to_str())
                            .unwrap_or("Untitled");
                        let fmt = p
                            .extension()
                            .and_then(|e| e.to_str())
                            .map(|s| s.to_ascii_lowercase())
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "epub".to_string());
                        tx.execute(
                            "
                            INSERT INTO entries(
                                file_path, resolved_path, title, author, format,
                                last_section_index, last_chunk_index, total_sections,
                                voice, speed, last_opened_iso, speech_index_version
                            ) VALUES (?1, ?2, ?3, 'Unknown Author', ?4, 0, 0, 0, 'Easton', 1.0, ?5, 0)
                            ",
                            params![
                                matched_path,
                                safe_resolve_path(p),
                                title,
                                fmt,
                                opened_iso,
                            ],
                        )?;
                        Self::trim_sqlite_entries(&tx, max_cap)?;
                    }

                    if existing_created_iso.is_some() {
                        tx.execute(
                            "
                            UPDATE bookmarks SET label = ?1
                            WHERE file_path = ?2 AND section_index = ?3 AND chunk_index = ?4
                            ",
                            params![clean_label, matched_path, section as i64, chunk as i64],
                        )?;
                    } else {
                        tx.execute(
                            "
                            INSERT INTO bookmarks(
                                file_path, section_index, chunk_index, label, created_iso
                            ) VALUES (?1, ?2, ?3, ?4, ?5)
                            ",
                            params![
                                matched_path,
                                section as i64,
                                chunk as i64,
                                clean_label,
                                created_iso,
                            ],
                        )?;
                    }
                    tx.commit()?;
                }

                Ok(BookmarkEntry {
                    section_index: section,
                    chunk_index: chunk,
                    label: clean_label,
                    created_iso,
                })
            }
        }
    }

    /// Remove a bookmark matching `(section, chunk)` if present.
    pub fn remove_bookmark(&self, path: &Path, section: usize, chunk: usize) -> EngineResult<()> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| EngineError::Library("LibraryStore lock poisoned".to_string()))?;

        match self.backend {
            StorageBackend::Json => {
                let Some(idx) = Self::find_json_entry_index(&state.entries, path) else {
                    return Ok(());
                };
                let before_len = state.entries[idx].bookmarks.len();
                state.entries[idx]
                    .bookmarks
                    .retain(|b| !(b.section_index == section && b.chunk_index == chunk));
                if state.entries[idx].bookmarks.len() != before_len {
                    self.save_json_from(&mut state)?;
                }
                Ok(())
            }
            StorageBackend::Sqlite => {
                if state.conn.is_none() && self.storage_path.exists() {
                    self.ensure_sqlite_conn(&mut state)?;
                }
                let Some(conn) = state.conn.as_mut() else {
                    return Ok(());
                };
                let Some(found) = Self::find_sqlite_entry(conn, path)? else {
                    return Ok(());
                };
                conn.execute(
                    "DELETE FROM bookmarks WHERE file_path = ?1 AND section_index = ?2 AND chunk_index = ?3",
                    params![found.file_path, section as i64, chunk as i64],
                )?;
                Ok(())
            }
        }
    }
}
