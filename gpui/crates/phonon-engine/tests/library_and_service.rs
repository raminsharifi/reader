use std::io::{Cursor, Write};
use std::path::{Path, PathBuf};

use phonon_engine::{
    BINARY_IPC_MAGIC, BINARY_KIND_RENDER, BINARY_KIND_SYNTHESIZE, DocumentFormat, DocumentMetadata,
    DocumentSection, EngineError, EngineService, LibraryStore, MAX_RECENT_ENTRIES, ParagraphBlock,
    ParsedDocument, ReaderPreferences, SQLITE_HEADER_MAGIC, SpeechChunk, StorageBackend,
    WorkerWireResponse, decode_binary_ipc_frame, encode_binary_ipc_frame, encode_pcm_to_wav,
};
use serde_json::{Value, json};
use zip::ZipWriter;
use zip::write::SimpleFileOptions;

fn make_synthetic_doc(path: &Path, title: &str, fmt: DocumentFormat) -> ParsedDocument {
    let mut sec = DocumentSection::new(0, "Chapter 1");
    sec.paragraphs = vec![ParagraphBlock {
        index: 0,
        text: "Hello Phonon reader world. Second sentence for search.".into(),
        kind: phonon_engine::BlockKind::Paragraph,
        heading_level: 0,
        chunk_indices: vec![0, 1],
    }];
    sec.chunks = vec![
        SpeechChunk {
            chunk_index: 0,
            text: "Hello Phonon reader world.".into(),
            paragraph_index: 0,
            is_heading: false,
            is_ocr: false,
        },
        SpeechChunk {
            chunk_index: 1,
            text: "Second sentence for search.".into(),
            paragraph_index: 0,
            is_heading: false,
            is_ocr: false,
        },
    ];
    ParsedDocument {
        metadata: DocumentMetadata {
            title: title.into(),
            format: fmt,
            file_path: path.to_path_buf(),
            author: "Test Author".into(),
            language: "en".into(),
            page_count: (fmt == DocumentFormat::Pdf).then_some(1),
            chapter_count: 1,
            cover_image: None,
            publisher: String::new(),
            description: String::new(),
        },
        sections: vec![sec],
        toc: Vec::new(),
        previous_speech_indices: Default::default(),
    }
}

fn write_minimal_epub(path: &Path, title: &str, body_sentence: &str) {
    let file = std::fs::File::create(path).expect("create epub");
    let mut zip = ZipWriter::new(file);
    let opts = SimpleFileOptions::default();

    zip.start_file("META-INF/container.xml", opts)
        .expect("container");
    zip.write_all(
        br#"<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#,
    )
    .expect("write container");

    zip.start_file("content.opf", opts).expect("opf");
    write!(
        zip,
        r#"<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>{title}</dc:title>
    <dc:creator>Test Creator</dc:creator>
  </metadata>
  <manifest>
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/></spine>
</package>"#
    )
    .expect("write opf");

    zip.start_file("c1.xhtml", opts).expect("c1");
    write!(
        zip,
        "<html><body><h1>{title}</h1><p>{body_sentence}</p></body></html>"
    )
    .expect("write c1");
    zip.finish().expect("finish epub");
}

fn exercise_library_store_contract(store: &LibraryStore, work_dir: &Path) {
    // 1. Preferences round-trip (standard + speech + CUDA + extra fields)
    let mut prefs = store.get_preferences();
    assert_eq!(prefs.theme, "light");
    prefs.theme = "dark".into();
    prefs.font_size = 22;
    prefs.cuda_mode = Some("remote".into());
    prefs.cuda_address = Some("gpu.local:9000".into());
    prefs.cuda_prompt_dismissed = Some(true);
    prefs.speech_backend = Some("https://speech.example.com".into());
    prefs.speech_model = Some(json!({"repo": "gradium/phonon-31m-en"}));
    prefs.speech_model_voice = Some("Kelly".into());
    prefs
        .extra
        .insert("preserved_custom_key".into(), json!("exact_value"));
    store.update_preferences(prefs.clone()).expect("save prefs");
    assert_eq!(store.get_preferences(), prefs);

    // 2. Symlink / path resolution + position + bookmarks
    let real_book = work_dir.join("real_book.epub");
    std::fs::write(&real_book, b"book").expect("create real file");
    let alias_book = work_dir.join("symlink_book.epub");
    #[cfg(unix)]
    std::os::unix::fs::symlink(&real_book, &alias_book).expect("symlink book");
    #[cfg(not(unix))]
    let alias_book = real_book.clone();

    let doc = make_synthetic_doc(&alias_book, "Symlinked Odyssey", DocumentFormat::Epub);
    let opened = store
        .record_open(&doc, "Emma", 1.25)
        .expect("record_open via symlink");
    assert_eq!(opened.title, "Symlinked Odyssey");

    // Update position & add bookmarks via canonical `real_book` path!
    store
        .update_position(&real_book, 4, 12)
        .expect("update_position via canonical path");
    let bm1 = store
        .add_bookmark(&real_book, 4, 12, "Key Scene")
        .expect("add bookmark");
    assert_eq!(bm1.label, "Key Scene");

    // Duplicate coordinate updates label in-place without duplicating
    let bm1_updated = store
        .add_bookmark(&alias_book, 4, 12, "Renamed Key Scene")
        .expect("update bookmark label");
    assert_eq!(bm1_updated.created_iso, bm1.created_iso);

    store
        .add_bookmark(&real_book, 5, 0, "Chapter 6 Start")
        .expect("second bookmark");

    // Re-opening preserves reading position and deduplicated bookmarks
    let reopened = store
        .record_open(&doc, "Emma", 1.25)
        .expect("reopen preserves state");
    assert_eq!(reopened.last_section_index, 4);
    assert_eq!(reopened.last_chunk_index, 12);
    assert_eq!(reopened.bookmarks.len(), 2);
    assert_eq!(reopened.bookmarks[0].label, "Renamed Key Scene");

    store
        .remove_bookmark(&real_book, 4, 12)
        .expect("remove first bookmark");
    let after_rm_bm = store.get_entry(&alias_book).expect("get_entry");
    assert_eq!(after_rm_bm.bookmarks.len(), 1);
    assert_eq!(after_rm_bm.bookmarks[0].section_index, 5);

    store
        .remove_entry(&real_book)
        .expect("remove_entry via canonical path");
    assert!(store.get_entry(&alias_book).is_none());

    // 3. Enforce 30-entry cap (`MAX_RECENT_ENTRIES = 30`) across 36 distinct books!
    for idx in 0..36 {
        let p = work_dir.join(format!("book_{idx:02}.pdf"));
        let d = make_synthetic_doc(&p, &format!("Book {idx:02}"), DocumentFormat::Pdf);
        store.record_open(&d, "Easton", 1.0).expect("record book");
    }

    let recent = store.get_recent_entries();
    assert_eq!(recent.len(), MAX_RECENT_ENTRIES);
    assert_eq!(recent[0].title, "Book 35", "Most recent book must be first");
    assert_eq!(
        recent[MAX_RECENT_ENTRIES - 1].title,
        "Book 06",
        "Oldest 6 books (00..05) must be evicted"
    );
    assert!(
        store.get_entry(&work_dir.join("book_00.pdf")).is_none(),
        "Evicted entry must not remain in store"
    );
}

#[test]
fn test_library_store_json_mode_permissions_and_corrupt_recovery() {
    let dir = tempfile::tempdir().expect("tempdir");
    let json_path = dir.path().join("library.json");

    // Seed corrupt JSON and verify quarantine to `library.json.corrupt`!
    std::fs::write(&json_path, b"{broken json payload!!!").expect("write corrupt json");
    let store = LibraryStore::open(&json_path).expect("recover from corrupt json");
    assert_eq!(store.backend(), StorageBackend::Json);
    let corrupt_backup = dir.path().join("library.json.corrupt");
    assert!(
        corrupt_backup.is_file(),
        "Corrupt library.json must be renamed to library.json.corrupt"
    );
    assert_eq!(store.get_preferences(), ReaderPreferences::default());
    assert!(store.get_recent_entries().is_empty());

    exercise_library_store_contract(&store, dir.path());

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(&json_path)
            .expect("stat library.json")
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600, "library.json must have 0600 permissions");
    }

    // Reopen from disk to confirm full round-trip durability
    let reopened = LibraryStore::open(&json_path).expect("reopen json store");
    assert_eq!(reopened.get_recent_entries().len(), MAX_RECENT_ENTRIES);
    assert_eq!(
        reopened.get_preferences().extra.get("preserved_custom_key"),
        Some(&json!("exact_value"))
    );
}

#[test]
fn test_library_store_sqlite_wal_mode_and_legacy_json_migration() {
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("library.db");
    let store = LibraryStore::open(&db_path).expect("open sqlite store");
    assert_eq!(store.backend(), StorageBackend::Sqlite);

    exercise_library_store_contract(&store, dir.path());
    store.close();

    // Verify file header magic (`SQLite format 3\0`) and auto-detection even with non-db extension!
    let raw_db = std::fs::read(&db_path).expect("read sqlite file");
    assert!(raw_db.starts_with(SQLITE_HEADER_MAGIC));
    let magic_copy = dir.path().join("custom_store_without_db_ext.dat");
    std::fs::copy(&db_path, &magic_copy).expect("copy db");
    let auto_detected = LibraryStore::open(&magic_copy).expect("detect sqlite by header magic");
    assert_eq!(auto_detected.backend(), StorageBackend::Sqlite);
    assert_eq!(auto_detected.get_recent_entries().len(), MAX_RECENT_ENTRIES);

    // Verify automatic legacy `sibling.json` -> `sibling.db` migration on initial creation!
    let mig_dir = tempfile::tempdir().expect("mig_dir");
    let legacy_json = mig_dir.path().join("migrated.json");
    let json_store = LibraryStore::open_json(&legacy_json).expect("legacy json");
    let sample_doc = make_synthetic_doc(
        &mig_dir.path().join("migrated_book.epub"),
        "Migrated Classic",
        DocumentFormat::Epub,
    );
    json_store
        .record_open(&sample_doc, "Leo", 1.4)
        .expect("record in legacy json");
    json_store
        .add_bookmark(&sample_doc.metadata.file_path, 0, 1, "Migrated Bookmark")
        .expect("add legacy bookmark");

    let target_sqlite = mig_dir.path().join("migrated.db");
    let migrated_store = LibraryStore::open_sqlite(&target_sqlite).expect("migrate to sqlite");
    let migrated_entries = migrated_store.get_recent_entries();
    assert_eq!(migrated_entries.len(), 1);
    assert_eq!(migrated_entries[0].title, "Migrated Classic");
    assert_eq!(migrated_entries[0].voice, "Leo");
    assert_eq!(migrated_entries[0].bookmarks.len(), 1);
    assert_eq!(migrated_entries[0].bookmarks[0].label, "Migrated Bookmark");
}

#[test]
fn test_engine_service_typed_methods_worker_json_and_phb_binary_ipc() {
    let dir = tempfile::tempdir().expect("tempdir");
    let store = LibraryStore::open_sqlite(dir.path().join("service.db")).expect("sqlite store");
    let service = EngineService::new(store);

    let book_a = dir.path().join("alpha.epub");
    let book_b = dir.path().join("beta.epub");
    write_minimal_epub(&book_a, "Alpha Book", "Quantum acoustics enables crystal clear narration.");
    write_minimal_epub(&book_b, "Beta Book", "Secondary cached volume for fast switching.");

    let init = service.init();
    assert!(init.recent.is_empty());

    let open_a = service.open_document(1, &book_a).expect("open book A");
    assert_eq!(open_a.document.metadata.title, "Alpha Book");
    assert_eq!(open_a.recent.len(), 1);

    // Switch to B and back to A to exercise active + 1-book-LRU cache
    let _open_b = service.open_document(2, &book_b).expect("open book B");
    assert!(matches!(
        service.search(1, "quantum", 10),
        Err(EngineError::DocumentChanged)
    ));
    let reopen_a = service.open_document(3, &book_a).expect("reopen book A from 1-book LRU");
    assert_eq!(reopen_a.recent.len(), 2);

    let hits = service.search(3, "crystal clear", 10).expect("search book A");
    assert_eq!(hits.len(), 1);

    let bms = service
        .add_bookmark(3, 0, 0, "Opening Heading")
        .expect("add bookmark");
    assert_eq!(bms.len(), 1);
    let bms_after = service.remove_bookmark(3, 0, 0).expect("remove bookmark");
    assert!(bms_after.is_empty());

    let chunks = service.chunk_selection("Dr. Smith measured 3.14 volts! Remarkable result.");
    assert_eq!(chunks.len(), 2);

    // Worker JSON protocol (`handle_worker_op`)
    let open_resp = service.handle_worker_op(&json!({
        "id": 42,
        "op": "open",
        "args": { "document": 10, "path": book_a.to_string_lossy() }
    }));
    assert_eq!(open_resp["id"], 42);
    assert_eq!(open_resp["result"]["title"], "Alpha Book");

    let search_resp = service.handle_worker_op(&json!({
        "id": 43,
        "op": "search",
        "args": { "document": 10, "query": "narration" }
    }));
    assert_eq!(search_resp["result"]["hits"].as_array().map(Vec::len), Some(1));

    // `\x00PHB` Binary IPC framing round-trip
    let sample_wav = encode_pcm_to_wav(&[100, -100, 200, -200], 24_000);
    let mut synth_fn =
        |_text: &str, _voice: &str, _lang: &str, _speed: f64| Ok(sample_wav.clone());
    let mut noop_prog = |_d: usize, _t: usize| {};
    let wire_resp = service.handle_worker_op_wire(
        &json!({
            "id": 77,
            "op": "synthesize",
            "args": { "text": "Hello", "voice": "Easton", "lang": "en", "speed": 1.0 }
        }),
        true,
        &mut synth_fn,
        &mut noop_prog,
    );
    assert!(matches!(
        wire_resp,
        WorkerWireResponse::Binary {
            kind: BINARY_KIND_SYNTHESIZE,
            request_id: 77,
            ..
        }
    ));
    let wire_bytes = wire_resp.to_wire_bytes().expect("wire bytes");
    assert_eq!(&wire_bytes[0..4], BINARY_IPC_MAGIC);
    let (decoded_kind, decoded_id, decoded_payload) =
        decode_binary_ipc_frame(&wire_bytes).expect("decode PHB frame");
    assert_eq!(decoded_kind, BINARY_KIND_SYNTHESIZE);
    assert_eq!(decoded_id, 77);
    assert_eq!(decoded_payload, sample_wav.as_slice());

    let manual_render_frame =
        encode_binary_ipc_frame(BINARY_KIND_RENDER, -9, b"PNGDATA").expect("encode frame");
    let (rk, rid, rp) = decode_binary_ipc_frame(&manual_render_frame).expect("decode render frame");
    assert_eq!(rk, BINARY_KIND_RENDER);
    assert_eq!(rid, -9);
    assert_eq!(rp, b"PNGDATA");

    // Embedded stdio worker loop verification (`init` + `export` with progress notifications)
    let export_dest = PathBuf::from(dir.path().join("stdio_export.wav"));
    let stdin_lines = format!(
        "{}\n{}\n",
        json!({"id": 1, "op": "init", "args": {}}),
        json!({
            "id": 2,
            "op": "export",
            "args": {
                "path": export_dest.to_string_lossy(),
                "texts": ["One.", "Two."],
                "voice": "Easton",
                "lang": "en",
                "speed": 1.0
            }
        })
    );
    let mut stdout_buf = Vec::new();
    service
        .run_stdio_worker_loop(
            Cursor::new(stdin_lines.into_bytes()),
            &mut stdout_buf,
            false,
            |_t, _v, _l, _s| Ok(sample_wav.clone()),
        )
        .expect("stdio worker loop");

    let out_str = String::from_utf8(stdout_buf).expect("utf8 stdout");
    let lines: Vec<Value> = out_str
        .lines()
        .map(|l| serde_json::from_str(l).expect("valid json line"))
        .collect();
    // Line 0: init result; Line 1: progress [1,2]; Line 2: progress [2,2]; Line 3: export result
    assert_eq!(lines.len(), 4);
    assert_eq!(lines[1]["progress"], json!([1, 2]));
    assert_eq!(lines[2]["progress"], json!([2, 2]));
    assert!(export_dest.is_file());
}
