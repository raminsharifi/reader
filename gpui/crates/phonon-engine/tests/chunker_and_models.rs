use phonon_engine::{
    BlockKind, DEFAULT_MAX_CHARS, DocumentFormat, DocumentMetadata, DocumentSection,
    ParsedDocument, ReaderPreferences, SPEECH_INDEX_VERSION, SpeechChunk,
    build_paragraphs_and_chunks, build_section_chunks, chunk_text_strings, clean_text_for_speech,
    is_generic_alt,
};
use serde_json::json;
use std::collections::BTreeMap;
use std::path::PathBuf;

#[test]
fn test_clean_text_for_speech_markdown_html_and_entities() {
    let raw = r#"
# Chapter 1: **The** *Beginning*

> A wise quote &amp; reflection &mdash; truly timeless&#33;

Here is a [helpful guide](https://example.com/guide) and a bare link https://example.com/raw
plus [https://strip-me.example.org](https://strip-me.example.org).

```rust
fn ignored_code_block() { println!("skip"); }
```

- First `inline_code` item ()
- Second ***nested emphasis*** and ~~struck~~ item []
- Keep snake_case_identifier intact while unwrapping _true italics_!

![IMG_1024](cover.jpg)
![Diagram of the human cochlea](cochlea.png "Cochlea")

| Col A | Col B |
| :---: | :---: |
| Alpha | Beta  |

<div>HTML <b>tags</b> &nbsp; and   spacing , before ! punctuation .</div>
"#;

    let without_alts = clean_text_for_speech(raw, false);
    assert!(without_alts.contains("Chapter 1: The Beginning"));
    assert!(without_alts.contains("A wise quote & reflection — truly timeless!"));
    assert!(without_alts.contains("helpful guide"));
    assert!(!without_alts.contains("https://"));
    assert!(!without_alts.contains("ignored_code_block"));
    assert!(without_alts.contains("First inline_code item"));
    assert!(without_alts.contains("Second nested emphasis and struck item"));
    assert!(without_alts.contains("snake_case_identifier"));
    assert!(without_alts.contains("true italics!"));
    assert!(!without_alts.contains("Image:"));
    assert!(!without_alts.contains("<div>"));
    assert!(without_alts.contains("HTML tags and spacing, before! punctuation."));

    let with_alts = clean_text_for_speech(raw, true);
    assert!(
        with_alts.contains("Image: Diagram of the human cochlea."),
        "Descriptive alt should be spoken when include_image_alts=true, got: {with_alts}"
    );
    assert!(
        !with_alts.contains("IMG_1024"),
        "Generic camera filename alt must still be suppressed"
    );
}

#[test]
fn test_generic_alt_detection() {
    assert!(is_generic_alt(""));
    assert!(is_generic_alt("  "));
    assert!(is_generic_alt("ab"));
    assert!(is_generic_alt("image"));
    assert!(is_generic_alt("Screenshot_2048"));
    assert!(is_generic_alt("DSC-0091"));
    assert!(is_generic_alt("pxl 99123"));
    assert!(!is_generic_alt(" neural spectrogram of vowel formants "));
}

#[test]
fn test_chunker_protects_all_abbreviations_and_decimals() {
    let text = concat!(
        "Mr. Smith, Mrs. Jones, Ms. Lin, Dr. Patel, and Prof. Green met Sr. Gomez and Jr. Diaz at St. Jude. ",
        "They compared A vs. B, etc. (e.g. model v3.14, i.e. Fig. 2 and No. 5) for Acme Inc., Foo Ltd., and Bar Corp. in the U.S. and U.K. today. ",
        "Final sentence arrives cleanly!"
    );

    let unpacked = chunk_text_strings(text, 500, false);
    assert_eq!(
        unpacked.len(),
        3,
        "Abbreviations and decimals must not trigger mid-sentence splits: {unpacked:?}"
    );
    assert!(unpacked[0].starts_with("Mr. Smith"));
    assert!(unpacked[0].ends_with("St. Jude."));
    assert!(unpacked[1].contains("v3.14"));
    assert!(unpacked[1].contains("U.S. and U.K. today."));
    assert_eq!(unpacked[2], "Final sentence arrives cleanly!");
}

#[test]
fn test_chunker_clause_word_and_unicode_char_splitting() {
    let long_clause_sentence = concat!(
        "First independent clause introduces a complex acoustical phenomenon, ",
        "second clause elaborates on harmonic phase alignment; ",
        "third clause examines Hann window overlap: ",
        "fourth clause — separated by an em-dash — verifies cross-correlation."
    );

    let chunks = chunk_text_strings(long_clause_sentence, 95, false);
    assert!(chunks.len() >= 3, "Expected clause splits, got: {chunks:?}");
    for chunk in &chunks {
        assert!(
            chunk.chars().count() <= 95,
            "Chunk exceeded max_chars=95: len={}, text={chunk:?}",
            chunk.chars().count()
        );
    }

    // Single unbroken multi-byte Unicode token longer than max_chars (clamped floor = 40)
    let unbroken_unicode = "é".repeat(95);
    let sliced = chunk_text_strings(&unbroken_unicode, 40, true);
    assert_eq!(sliced.len(), 3);
    assert_eq!(sliced[0].chars().count(), 40);
    assert_eq!(sliced[1].chars().count(), 40);
    assert_eq!(sliced[2].chars().count(), 15);
}

#[test]
fn test_build_section_chunks_and_search_index_invalidation() {
    let raw_blocks = vec![
        (BlockKind::Heading, 1, "Chapter One".to_string()),
        (
            BlockKind::Paragraph,
            0,
            "Alpha wave propagation. Beta resonance measured at café.".to_string(),
        ),
    ];
    let (mut paragraphs, initial_chunks) =
        build_paragraphs_and_chunks(&raw_blocks, DEFAULT_MAX_CHARS, false);
    assert_eq!(paragraphs.len(), 2);
    assert_eq!(initial_chunks.len(), 3);
    assert!(initial_chunks[0].is_heading);
    assert_eq!(paragraphs[0].chunk_indices, vec![0]);
    assert_eq!(paragraphs[1].chunk_indices, vec![1, 2]);

    // Verify `build_section_chunks` rebuilds bidirectional links identically in-place.
    let rebuilt = build_section_chunks(&mut paragraphs, false);
    assert_eq!(rebuilt, initial_chunks);

    let mut sec = DocumentSection::new(0, "Chapter One");
    sec.paragraphs = paragraphs;
    sec.chunks = rebuilt;

    // NUL-delimited lowercase search blob must NOT match across adjacent chunk boundaries!
    assert!(
        sec.lower_search_blob().contains('\0'),
        "Expected NUL delimiter between chunks"
    );
    assert!(
        sec.search("propagation. beta").is_empty(),
        "Search must not match falsely across NUL-separated chunk boundaries"
    );
    let hits = sec.search("CAFÉ");
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].chunk_index, 2);
    assert!(hits[0].snippet.contains("café"));

    // Mutate chunks, invalidate cache, and confirm updated search hits.
    sec.chunks.push(SpeechChunk {
        chunk_index: 3,
        text: "Newly appended OCR discovery.".to_string(),
        paragraph_index: 1,
        is_heading: false,
        is_ocr: true,
    });
    sec.invalidate_search_cache();

    let doc = ParsedDocument {
        metadata: DocumentMetadata {
            title: "Test Book".into(),
            format: DocumentFormat::Epub,
            file_path: PathBuf::from("/tmp/test.epub"),
            author: "Tester".into(),
            language: "en".into(),
            page_count: None,
            chapter_count: 1,
            cover_image: None,
            publisher: String::new(),
            description: String::new(),
        },
        sections: vec![sec],
        toc: Vec::new(),
        previous_speech_indices: BTreeMap::new(),
    };
    let doc_hits = doc.search("ocr discovery", 10);
    assert_eq!(doc_hits.len(), 1);
    assert_eq!(doc_hits[0].chunk_index, 3);
    assert_eq!(
        DocumentFormat::Pdf.expected_speech_index_version(),
        SPEECH_INDEX_VERSION
    );
}

#[test]
fn test_reader_preferences_preserves_standard_speech_cuda_and_unknown_fields() {
    let raw_json = json!({
        "theme": "sepia",
        "font_size": 20,
        "voice": "Emma",
        "speed": 1.35,
        "volume": 0.85,
        "auto_advance_sections": false,
        "auto_ocr_scanned_pdf": true,
        "pdf_view_mode": "page",
        "speech_backend": "https://tts.example.ts.net",
        "speech_model": { "repo": "gradium_phonon_31m_en_q8_0", "engine": "audio.cpp" },
        "speech_model_voice": "Leo",
        "cuda_mode": "remote",
        "cuda_address": "100.64.0.12:8080",
        "cuda_prompt_dismissed": true,
        "custom_future_flag": { "nested": [1, 2, 3] },
        "window_sidebar_width": 312
    });

    let prefs: ReaderPreferences = serde_json::from_value(raw_json.clone()).expect("valid prefs");
    assert_eq!(prefs.theme, "sepia");
    assert_eq!(prefs.font_size, 20);
    assert_eq!(prefs.voice, "Emma");
    assert_eq!(prefs.active_voice(), "Leo");
    assert_eq!(
        prefs.cuda_mode.as_deref(),
        Some("remote")
    );
    assert_eq!(
        prefs.cuda_address.as_deref(),
        Some("100.64.0.12:8080")
    );
    assert_eq!(prefs.cuda_prompt_dismissed, Some(true));
    assert_eq!(
        prefs.extra.get("window_sidebar_width"),
        Some(&json!(312))
    );

    let round_tripped = serde_json::to_value(&prefs).expect("serialize prefs");
    assert_eq!(round_tripped, raw_json);
}
