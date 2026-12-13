pub mod audio;
pub mod chunker;
pub mod epub;
pub mod error;
pub mod library;
pub mod models;
pub mod ocr;
pub mod pdf;
pub mod service;
pub mod wsola_wav;

pub use audio::{AUDIO_CACHE_CAPACITY, AudioCacheKey, AudioPlayer, DecodedAudio};
pub use chunker::{
    DEFAULT_MAX_CHARS, build_paragraphs_and_chunks, build_section_chunks, chunk_text_strings,
    chunk_text_strings_with_options, clean_text_for_speech, is_generic_alt,
    unescape_html_entities,
};
pub use epub::{parse_epub, parse_epub_reader, parse_epub_with_options};
pub use error::{EngineError, EngineResult};
pub use library::{
    LibraryStore, MAX_RECENT_ENTRIES, SQLITE_HEADER_MAGIC, StorageBackend, normalize_file_path,
    safe_resolve_path,
};
pub use models::{
    BlockKind, BookmarkEntry, DocumentFormat, DocumentMetadata, DocumentSection, EmbeddedImage,
    LibraryEntry, ParagraphBlock, ParsedDocument, ReaderPreferences, SPEECH_INDEX_VERSION,
    SearchHit, SpeechChunk, TocEntry,
};
pub use ocr::{
    detect_ocr_engines, ocr_epub_section_images, ocr_epub_section_images_with_max_chars,
    ocr_image_bytes, ocr_pdf_page_section, ocr_pdf_page_section_with_cache,
};
pub use pdf::{
    decode_pdf_text_string, normalize_pdf_page_text, parse_pdf, parse_pdf_with_options,
    render_pdf_page_png,
};
pub use service::{
    BINARY_IPC_MAGIC, BINARY_KIND_RENDER, BINARY_KIND_SYNTHESIZE, EngineService, InitResponse,
    MAX_BINARY_IPC_PAYLOAD, OpenDocumentResponse, WorkerProgressEvent, WorkerSpeechHooks,
    WorkerWireResponse, decode_binary_ipc_frame, detect_document_format, encode_binary_ipc_frame,
    parse_document, section_wire_payload, toc_wire_payload,
};
pub use wsola_wav::{
    EXPORT_SILENCE_SECONDS, MAX_SPEED, MIN_SPEED, SAMPLE_RATE, adjust_speed_wsola,
    decode_wav_to_pcm16, decode_wav_to_pcm16_24k, encode_pcm_to_wav, export_section_wav,
    export_texts_wav, resample_pcm16,
};
