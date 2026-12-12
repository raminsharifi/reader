import Foundation
import ReaderCore
import Testing

@Suite("Document, Section, Compact Paragraph & TOC Models")
struct DocumentAndSectionTests {
    @Test("Decodes Unicode EPUB open payload with active document identity, compact paragraphs, and recursive TOC")
    func decodeUnicodeEPUBOpenFixture() throws {
        let document = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")

        #expect(document.id == DocumentID(rawValue: 7))
        #expect(document.path == "/Users/reader/Books/世界とCafé.epub")
        #expect(document.title == "世界とCafé — An Illustrated Primer")
        #expect(document.author == "Márquez & 村上春樹")
        #expect(document.publisher == "Éditions du Nord")
        #expect(document.format == .epub)
        #expect(!document.isPDF)
        #expect(document.language == "fr_CA")
        #expect(document.normalizedSpeechLanguage == "fr")
        #expect(document.coverImageData == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        #expect(document.totalSections == 3)
        #expect(document.totalChunks == 8)

        let section0 = try #require(document.section(at: 0))
        #expect(section0.index == 0)
        #expect(section0.pageNumber == nil)
        #expect(!section0.needsOCR)
        #expect(section0.ocrApplied)
        #expect(section0.recognizedOCRChunkCount == 1)
        #expect(section0.chunks.map(\.index) == [0, 1, 2, 3, 4, 5])
        #expect(section0.paragraphs.map(\.index) == [0, 1, 2, 3, 4, 5])
        #expect(section0.paragraphs.map(\.kind) == [.heading, .paragraph, .quote, .listItem, .caption, .ocr])

        // Heading level semantics
        #expect(section0.paragraphs[0].headingLevel == 1)
        #expect(section0.paragraphs[0].effectiveHeadingLevel == 1)
        #expect(section0.paragraphs[1].effectiveHeadingLevel == nil)

        // Compact indexed paragraph reconstruction vs unchunked text
        let multiChunkParagraph = section0.paragraphs[1]
        #expect(multiChunkParagraph.isChunked)
        #expect(multiChunkParagraph.unchunkedText.isEmpty)
        #expect(multiChunkParagraph.chunkIndices == [1, 2])
        #expect(section0.text(for: multiChunkParagraph) == "Première phrase avec naïve et café. これは二番目の文です。")

        let unchunkedCaption = section0.paragraphs[4]
        #expect(!unchunkedCaption.isChunked)
        #expect(unchunkedCaption.unchunkedText == "Figure 1: Schéma non narré — مرحبا بالعالم 🎧")
        #expect(section0.text(for: unchunkedCaption) == "Figure 1: Schéma non narré — مرحبا بالعالم 🎧")

        let ocrParagraph = section0.paragraphs[5]
        #expect(ocrParagraph.kind == .ocr)
        #expect(section0.text(for: ocrParagraph) == "Texte extrait de l’illustration.")
        let allOCRChunks = ocrParagraph.referencedChunks(from: section0.chunks).allSatisfy(\.isOCR)
        #expect(allOCRChunks)

        // Plain text matches DocumentSection.plain_text across chunked and unchunked blocks
        #expect(section0.plainText.contains("Première phrase avec naïve et café. これは二番目の文です。"))
        #expect(section0.plainText.contains("Figure 1: Schéma non narré — مرحبا بالعالم 🎧"))
    }

    @Test("Preserves compact wire format when re-encoding DocumentSection without duplicating chunk text")
    func compactParagraphWireEncodingPreservesWorkerContract() throws {
        let section = DocumentSection(
            index: 0,
            title: "Test",
            paragraphs: [
                ParagraphBlock(kind: .paragraph, headingLevel: 0, chunkIndices: [0, 1], unchunkedText: "Should not be stored"),
                ParagraphBlock(kind: .caption, headingLevel: 0, chunkIndices: [], unchunkedText: "Unchunked caption"),
            ],
            chunks: [
                SpeechChunk(text: "First.", isOCR: false),
                SpeechChunk(text: "Second.", isOCR: true),
            ]
        )

        #expect(section.paragraphs[0].unchunkedText == "")
        #expect(section.paragraphText(at: 0) == "First. Second.")
        #expect(section.paragraphText(at: 1) == "Unchunked caption")

        let encoded = try ReaderJSON.makeEncoder(sortedKeys: true).encode(section)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let paragraphs = try #require(jsonObject["paragraphs"] as? [[String: Any]])
        #expect((paragraphs[0]["text"] as? String) == "")
        #expect((paragraphs[0]["chunk_indices"] as? [Int]) == [0, 1])
        #expect((paragraphs[1]["text"] as? String) == "Unchunked caption")
        #expect((paragraphs[1]["chunk_indices"] as? [Int]) == [])

        let decoded = try ReaderJSON.makeDecoder().decode(DocumentSection.self, from: encoded)
        #expect(decoded == section)
    }

    @Test("Recursive TOC preserves deep nesting, order, depth, and section lookup")
    func recursiveTOCHierarchy() throws {
        let document = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")
        #expect(document.toc.count == 2)

        let rootPart = document.toc[0]
        #expect(rootPart.level == 0)
        #expect(rootPart.nodeCount == 4)
        #expect(rootPart.maxDepth == 4)

        let flattened = document.toc.flattenedTOC()
        #expect(flattened.map(\.title) == [
            "Partie I — Découverte",
            "Chapitre 1 — Café & 日本語",
            "1.1 Notes illustrées",
            "1.1.1 Gravure",
            "Épilogue",
        ])
        #expect(flattened.map(\.level) == [0, 1, 2, 3, 0])
        #expect(document.toc.firstTOCEntry(forSection: 1)?.title == "1.1.1 Gravure")
        #expect(document.toc.firstTOCEntry(forSection: 2)?.title == "Épilogue")
        #expect(document.toc.firstTOCEntry(forSection: 99) == nil)

        // Round-trip recursive TOC encoding
        let encoded = try ReaderJSON.makeEncoder().encode(document.toc)
        let decoded = try ReaderJSON.makeDecoder().decode([TOCEntry].self, from: encoded)
        #expect(decoded == document.toc)
    }

    @Test("PDF open fixture and OCR section replacement preserve OCR flags and document identity")
    func pdfOCRFlagsAndSectionReplacement() throws {
        let pdf = try FixtureLoader.decode(OpenedDocument.self, named: "open_pdf_ocr_and_legacy")
        #expect(pdf.id == DocumentID(rawValue: 12))
        #expect(pdf.isPDF)
        #expect(pdf.coverImageData == nil)
        #expect(pdf.entry.speechIndexVersion == 1)
        #expect(!pdf.entry.requiresSpeechIndexMigration)

        let scannedPage = try #require(pdf.section(at: 1))
        #expect(scannedPage.pageNumber == 2)
        #expect(scannedPage.needsOCR)
        #expect(!scannedPage.ocrApplied)
        #expect(!scannedPage.hasReadableText)

        let ocrResult = try FixtureLoader.decode(OCRSectionResult.self, named: "ocr_section_result")
        #expect(!ocrResult.section.needsOCR)
        #expect(ocrResult.section.ocrApplied)
        #expect(ocrResult.section.recognizedOCRChunkCount == 2)

        let updatedPDF = try pdf.replacingSection(at: 1, with: ocrResult.section)
        #expect(updatedPDF.id == pdf.id)
        #expect(updatedPDF.section(at: 1)?.ocrApplied == true)
        #expect(updatedPDF.section(at: 1)?.plainText == "The scanner recovered this sentence. And a second OCR sentence.")
        #expect(updatedPDF.totalChunks == 7)

        // Mismatched section index or out-of-bounds replacement must be rejected
        #expect(throws: ReaderError.self) {
            _ = try pdf.replacingSection(at: 0, with: ocrResult.section)
        }
        #expect(throws: ReaderError.self) {
            _ = try pdf.replacingSection(at: -1, with: ocrResult.section)
        }
        #expect(throws: ReaderError.self) {
            _ = try pdf.replacingSection(at: 99, with: ocrResult.section)
        }
    }

    @Test("EPUB partial OCR fixture preserves existing chunks, appends OCR chunks, and keeps needs_ocr with ocr_applied")
    func epubPartialOCRFixtureAndReplacement() throws {
        let epub = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")
        let epubOCR = try FixtureLoader.decode(OCRSectionResult.self, named: "ocr_epub_partial_result")

        let section = epubOCR.section
        #expect(section.index == 2)
        #expect(section.pageNumber == nil)
        #expect(section.ocrApplied)
        #expect(section.needsOCR)
        #expect(section.totalChunks == 4)
        #expect(section.recognizedOCRChunkCount == 2)
        #expect(section.chunks.map(\.isOCR) == [false, false, true, true])
        #expect(section.paragraphs.map(\.kind) == [.heading, .paragraph, .ocr])
        #expect(section.paragraphText(at: 0) == "Épilogue")
        #expect(section.paragraphText(at: 1) == "Fin du voyage.")
        #expect(section.paragraphText(at: 2) == "Diagram caption recovered by OCR. Second appended OCR sentence.")

        let updatedEPUB = try epub.replacingSection(at: 2, with: section)
        #expect(updatedEPUB.id == epub.id)
        #expect(updatedEPUB.section(at: 2)?.ocrApplied == true)
        #expect(updatedEPUB.section(at: 2)?.needsOCR == true)
        #expect(updatedEPUB.totalChunks == 10)

        #expect(throws: ReaderError.self) {
            _ = try epub.replacingSection(at: 0, with: section)
        }
    }

    @Test("DocumentSection.characterCount counts Unicode code points matching Python len() for combining marks and ZWJ emoji")
    func sectionCharacterCountMatchesPythonCodePoints() {
        let combiningChunk = "cafe\u{0301} n\u{0303}" // 5 + 1 + 2 = 8 scalars (6 graphemes)
        let zwjFamily = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}" // 7 scalars (1 grapheme)
        let skinToneThumb = "\u{1F44D}\u{1F3FD}" // 2 scalars (1 grapheme)
        let technologist = "\u{1F468}\u{200D}\u{1F4BB}" // 3 scalars (1 grapheme)

        #expect(combiningChunk.count == 6)
        #expect(combiningChunk.unicodeScalars.count == 8)
        #expect(zwjFamily.count == 1)
        #expect(zwjFamily.unicodeScalars.count == 7)
        #expect(skinToneThumb.count == 1)
        #expect(skinToneThumb.unicodeScalars.count == 2)
        #expect(technologist.count == 1)
        #expect(technologist.unicodeScalars.count == 3)

        let section = DocumentSection(
            index: 0,
            title: "Unicode",
            chunks: [
                SpeechChunk(text: combiningChunk),
                SpeechChunk(text: zwjFamily),
                SpeechChunk(text: "\(skinToneThumb)\(technologist)"),
            ]
        )
        #expect(section.characterCount == 8 + 7 + 5)
    }

    @Test("Position clamping and sentence navigation skip empty sections cleanly")
    func positionClampingAndSentenceNavigation() throws {
        let document = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")

        // Clamping beyond bounds
        #expect(document.clampedPosition(ReadingPosition(sectionIndex: 99, chunkIndex: 99)) == ReadingPosition(sectionIndex: 2, chunkIndex: 1))
        #expect(document.clampedPosition(ReadingPosition(sectionIndex: 1, chunkIndex: 5)) == ReadingPosition(sectionIndex: 1, chunkIndex: 0))

        // Forward across empty section 1 -> section 2 chunk 0
        let endOfSection0 = ReadingPosition(sectionIndex: 0, chunkIndex: 5)
        #expect(document.nextSentence(from: endOfSection0, delta: 1, crossSection: false) == nil)
        #expect(document.nextSentence(from: endOfSection0, delta: 1, crossSection: true) == ReadingPosition(sectionIndex: 2, chunkIndex: 0))

        // Backward across empty section 1 -> section 0 last chunk
        let startOfSection2 = ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        #expect(document.nextSentence(from: startOfSection2, delta: -1, crossSection: false) == nil)
        #expect(document.nextSentence(from: startOfSection2, delta: -1, crossSection: true) == ReadingPosition(sectionIndex: 0, chunkIndex: 5))

        // End of document returns nil
        let endOfDoc = ReadingPosition(sectionIndex: 2, chunkIndex: 1)
        #expect(document.nextSentence(from: endOfDoc, delta: 1, crossSection: true) == nil)
    }

    @Test("Heading level clamps to 1...6 and defaults unspecified headings to level 2")
    func headingLevelClamping() {
        #expect(ParagraphBlock(kind: .heading, headingLevel: 0).effectiveHeadingLevel == 2)
        #expect(ParagraphBlock(kind: .heading, headingLevel: 1).effectiveHeadingLevel == 1)
        #expect(ParagraphBlock(kind: .heading, headingLevel: 6).effectiveHeadingLevel == 6)
        #expect(ParagraphBlock(kind: .heading, headingLevel: 9).effectiveHeadingLevel == 6)
        #expect(ParagraphBlock(kind: .paragraph, headingLevel: 3).effectiveHeadingLevel == nil)
    }

    @Test("nextSentence handles Int.max chunk index and extreme deltas without arithmetic overflow")
    func nextSentenceOverflowBoundaries() throws {
        let document = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_unicode_toc")

        // Unclamped Int.max chunk index advancing forward must not overflow
        let maxChunkInSection0 = ReadingPosition(sectionIndex: 0, chunkIndex: Int.max)
        #expect(document.nextSentence(from: maxChunkInSection0, delta: 1, crossSection: false) == nil)
        #expect(
            document.nextSentence(from: maxChunkInSection0, delta: 1, crossSection: true)
                == ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        )
        #expect(
            document.nextSentence(from: maxChunkInSection0, delta: Int.max, crossSection: true)
                == ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        )

        // Near Int.max with positive delta that crosses Int.max must not overflow
        let nearMaxChunk = ReadingPosition(sectionIndex: 0, chunkIndex: Int.max - 2)
        #expect(document.nextSentence(from: nearMaxChunk, delta: 5, crossSection: false) == nil)
        #expect(
            document.nextSentence(from: nearMaxChunk, delta: 5, crossSection: true)
                == ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        )

        // Unclamped Int.max chunk index in final section returns nil cleanly
        let maxChunkInLastSection = ReadingPosition(sectionIndex: 2, chunkIndex: Int.max)
        #expect(document.nextSentence(from: maxChunkInLastSection, delta: 1, crossSection: true) == nil)

        // Extreme negative delta (Int.min) must not overflow
        let startOfSection2 = ReadingPosition(sectionIndex: 2, chunkIndex: 0)
        #expect(document.nextSentence(from: startOfSection2, delta: Int.min, crossSection: false) == nil)
        #expect(
            document.nextSentence(from: startOfSection2, delta: Int.min, crossSection: true)
                == ReadingPosition(sectionIndex: 0, chunkIndex: 5)
        )
        #expect(document.nextSentence(from: .start, delta: Int.min, crossSection: true) == nil)
    }

    @Test("DocumentID.next wraps safely at Int.max and normalizes nonpositive IDs without overflow or collisions")
    func documentIDNextOverflowAndCollisionFreeBoundaries() throws {
        let encoder = ReaderJSON.makeEncoder()
        let decoder = ReaderJSON.makeDecoder()

        let nearMax = DocumentID(rawValue: Int.max - 1)
        let maxID = nearMax.next()
        #expect(maxID == DocumentID(rawValue: Int.max))
        #expect(maxID != nearMax)

        // Advancing from Int.max must not overflow, must stay valid (> 0), and must not collide with Int.max
        let wrapped = maxID.next()
        #expect(wrapped == DocumentID(rawValue: 1))
        #expect(wrapped != maxID)
        #expect(wrapped.rawValue > 0)

        let afterWrap = wrapped.next()
        #expect(afterWrap == DocumentID(rawValue: 2))
        #expect(afterWrap != wrapped)

        // Wrapped identifier round-trips cleanly through Codable wire validation
        let roundTripped = try decoder.decode(DocumentID.self, from: try encoder.encode(wrapped))
        #expect(roundTripped == wrapped)

        // Nonpositive sentinel or out-of-range IDs advance safely to positive ID 1 without collision
        for nonPositive in [DocumentID(rawValue: 0), DocumentID(rawValue: -1), DocumentID(rawValue: Int.min)] {
            let nextID = nonPositive.next()
            #expect(nextID == DocumentID(rawValue: 1))
            #expect(nextID != nonPositive)
        }
    }
}
