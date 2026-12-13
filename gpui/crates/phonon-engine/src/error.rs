use std::path::PathBuf;

/// Domain error type for `phonon-engine`.
#[derive(Debug, thiserror::Error)]
pub enum EngineError {
    #[error("File not found: {0}")]
    DocumentNotFound(PathBuf),

    #[error("Unsupported file format '{0}'. Please open an .epub or .pdf file.")]
    UnsupportedFormat(String),

    #[error("{0}")]
    Parse(String),

    #[error("{0}")]
    Render(String),

    #[error("{0}")]
    Ocr(String),

    #[error("{0}")]
    Audio(String),

    #[error("{0}")]
    Library(String),

    #[error("{0}")]
    InvalidOperation(String),

    #[error("The document has changed.")]
    DocumentChanged,

    #[error("Refusing to overwrite source document: {0}")]
    OverwriteProtected(PathBuf),

    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    #[error("JSON error: {0}")]
    Json(#[from] serde_json::Error),

    #[error("SQLite error: {0}")]
    Sqlite(#[from] rusqlite::Error),

    #[error("ZIP archive error: {0}")]
    Zip(#[from] zip::result::ZipError),
}

/// Standard `Result` alias for `phonon-engine` operations.
pub type EngineResult<T> = std::result::Result<T, EngineError>;
