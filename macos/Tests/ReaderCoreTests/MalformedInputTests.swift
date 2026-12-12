import Foundation
import ReaderCore
import Testing

@Suite("Malformed Worker & Legacy Input Rejection")
struct MalformedInputTests {
    private let decoder = ReaderJSON.makeDecoder()

    @Test("Rejects DocumentSection with out-of-bounds or negative chunk_indices")
    func rejectsOutOfBoundsChunkIndices() {
        let tooHigh = Data(#"""
        {
          "index": 0,
          "title": "Bad Section",
          "paragraphs": [{"kind": "paragraph", "heading_level": 0, "chunk_indices": [0, 3], "text": ""}],
          "chunks": [{"text": "Only one chunk.", "is_ocr": false}],
          "needs_ocr": false,
          "ocr_applied": false
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(DocumentSection.self, from: tooHigh)
        }

        let negative = Data(#"""
        {
          "index": 0,
          "title": "Negative Chunk Index",
          "paragraphs": [{"kind": "paragraph", "heading_level": 0, "chunk_indices": [-1], "text": ""}],
          "chunks": [{"text": "Chunk", "is_ocr": false}]
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(DocumentSection.self, from: negative)
        }
    }

    @Test("Rejects invalid DocumentID, DocumentFormat, ParagraphKind, ReaderTheme, and PDFViewMode")
    func rejectsInvalidEnumsAndIdentifiers() {
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(DocumentID.self, from: Data("0".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(DocumentID.self, from: Data("-5".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(DocumentFormat.self, from: Data(#""docx""#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ParagraphKind.self, from: Data(#""table""#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderTheme.self, from: Data(#""midnight""#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PDFViewMode.self, from: Data(#""columns""#.utf8))
        }
    }

    @Test("Rejects malformed base64 in cover, render image, and synthesize wav")
    func rejectsMalformedBase64Payloads() {
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(RenderPageResult.self, from: Data(#"{"image":"!!!not-base64!!!"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SynthesizeSpeechResult.self, from: Data(#"{"wav":"***invalid***"}"#.utf8))
        }

        let badCoverOpen = Data(#"""
        {
          "id": 1,
          "path": "/tmp/book.epub",
          "title": "Book",
          "format": "epub",
          "cover": "not_valid_base64***",
          "sections": [],
          "toc": [],
          "entry": {"file_path": "/tmp/book.epub", "title": "Book", "format": "epub"},
          "recent": []
        }
        """#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(OpenedDocument.self, from: badCoverOpen)
        }
    }

    @Test("Rejects malformed speech_model, preferences, library entries, TOC, and progress shapes")
    func rejectsMalformedStructures() {
        // Non-object speech_model
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"speech_model": ["invalid"]}"#.utf8))
        }
        // Non-empty speech_model missing repo
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"speech_model": {"engine": "phonon"}}"#.utf8))
        }
        // Invalid preference numeric bounds
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"font_size": 0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"speed": 0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ReaderPreferences.self, from: Data(#"{"volume": -0.5}"#.utf8))
        }
        // Blank library file_path or unsupported explicit/inferred format
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(LibraryEntry.self, from: Data(#"{"file_path": "   "}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(LibraryEntry.self, from: Data(#"{"file_path": "/a/b.txt", "format": "txt"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(LibraryEntry.self, from: Data(#"{"file_path": "/a/b.txt"}"#.utf8))
        }
        // Non-array recent / entries containers must still fail decoding
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(RecentDocumentsResult.self, from: Data(#"{"recent": "not-an-array"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(InitResult.self, from: Data(#"{"recent": {"bad": true}}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(LibrarySnapshot.self, from: Data(#"{"entries": 123}"#.utf8))
        }
        // EmptyOperationResult must still reject non-object payloads
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(EmptyOperationResult.self, from: Data("[]".utf8))
        }
        // PreferencesPatch must reject invalid numeric bounds and speech backend/model keys
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"speech_backend": ""}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"speech_model": {}}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"font_size": 0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"speed": 0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(PreferencesPatch.self, from: Data(#"{"volume": -0.1}"#.utf8))
        }
        // Negative TOC section_index or level
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(TOCEntry.self, from: Data(#"{"title": "Bad", "section_index": -1}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(TOCEntry.self, from: Data(#"{"title": "Bad", "section_index": 0, "level": -2}"#.utf8))
        }
        // Malformed progress arrays/objects
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ExportProgress.self, from: Data("[1]".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ExportProgress.self, from: Data("[1, 2, 3]".utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(ModelConfigurationProgress.self, from: Data(#"{"phase": "  ", "percent": 10}"#.utf8))
        }
        // Blank catalog ID or OCR engine
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(SpeechCatalogEntry.self, from: Data(#"{"id": "", "name": "Empty"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(OCREngine.self, from: Data(#""""#.utf8))
        }
    }
}
