import AppKit
import ReaderCore
import ReaderDesign
import ReaderText
import Testing

@Suite("Semantic Formatting, Compact Paragraphs & OCR Placeholders")
struct SemanticFormattingTests {
    @Test("Renders headings, paragraphs, quotes, lists, captions, and OCR blocks with semantic attributes")
    @MainActor
    func semanticParagraphFormatting() throws {
        let chunks = [
            SpeechChunk(index: 0, text: "Chapter One"),
            SpeechChunk(index: 1, text: "Subsection Title"),
            SpeechChunk(index: 2, text: "First body sentence."),
            SpeechChunk(index: 3, text: "Second body sentence."),
            SpeechChunk(index: 4, text: "A memorable quotation."),
            SpeechChunk(index: 5, text: "Bullet point detail."),
            SpeechChunk(index: 6, text: "Scanned figure text.", isOCR: true),
        ]
        let paragraphs = [
            ParagraphBlock(index: 0, kind: .heading, headingLevel: 1, chunkIndices: [0]),
            ParagraphBlock(index: 1, kind: .heading, headingLevel: 3, chunkIndices: [1]),
            ParagraphBlock(index: 2, kind: .paragraph, chunkIndices: [2, 3]),
            ParagraphBlock(index: 3, kind: .quote, chunkIndices: [4]),
            ParagraphBlock(index: 4, kind: .listItem, chunkIndices: [5]),
            ParagraphBlock(index: 5, kind: .caption, chunkIndices: [], unchunkedText: "Figure 1: Non-spoken caption"),
            ParagraphBlock(index: 6, kind: .ocr, chunkIndices: [6]),
        ]
        let section = DocumentSection(
            index: 0,
            title: "Chapter One",
            paragraphs: paragraphs,
            chunks: chunks,
            needsOCR: false,
            ocrApplied: true
        )

        let style = ReaderThemeStyle(theme: .dark, fontSize: 16)
        let layout = ReaderTextLayoutBuilder.build(section: section)
        let attributed = ReaderAttributedTextRenderer.render(layout: layout, style: style)

        #expect(!layout.isEmptyPlaceholder)
        #expect(layout.hasOCRContent)
        #expect(layout.sentenceRanges.count == 7)

        // Compact paragraph reconstruction joins chunks with a single ASCII space
        #expect(layout.plainText.contains("First body sentence. Second body sentence."))
        // Unchunked caption preserved without creating a sentence range
        #expect(layout.plainText.contains("Figure 1: Non-spoken caption"))

        // Heading H1 vs H3 size & bold trait & 1.28 line height
        let h1Range = try #require(layout.range(forChunkIndex: 0))
        let h3Range = try #require(layout.range(forChunkIndex: 1))
        let h1Attrs = attributed.attributes(at: h1Range.utf16Start, effectiveRange: nil)
        let h3Attrs = attributed.attributes(at: h3Range.utf16Start, effectiveRange: nil)
        let h1Font = try #require(h1Attrs[.font] as? NSFont)
        let h3Font = try #require(h3Attrs[.font] as? NSFont)
        let h1Para = try #require(h1Attrs[.paragraphStyle] as? NSParagraphStyle)
        #expect(h1Font.pointSize > h3Font.pointSize)
        #expect(h3Font.pointSize > style.typography.bodyPointSize)
        #expect(NSFontManager.shared.traits(of: h1Font).contains(.boldFontMask))
        #expect(abs(h1Para.lineHeightMultiple - ReaderTypography.headingLineHeightMultiple) < 0.001)

        // Body paragraph uses 1.45 line height
        let bodyRange = try #require(layout.range(forChunkIndex: 2))
        let bodyPara = try #require(attributed.attribute(.paragraphStyle, at: bodyRange.utf16Start, effectiveRange: nil) as? NSParagraphStyle)
        #expect(abs(bodyPara.lineHeightMultiple - ReaderTypography.bodyLineHeightMultiple) < 0.001)

        // Quote block: italic, left indent, quote background, accent "▎ " marker outside chunk range
        let quoteParaMeta = layout.paragraphs[3]
        let quoteRange = try #require(layout.range(forChunkIndex: 4))
        let quoteMarkerOffset = quoteParaMeta.utf16Range.location
        let quoteTextAttrs = attributed.attributes(at: quoteRange.utf16Start, effectiveRange: nil)
        let quoteFont = try #require(quoteTextAttrs[.font] as? NSFont)
        let quoteParaStyle = try #require(quoteTextAttrs[.paragraphStyle] as? NSParagraphStyle)
        #expect(NSFontManager.shared.traits(of: quoteFont).contains(.italicFontMask))
        #expect(quoteParaStyle.firstLineHeadIndent >= ReaderTypography.quoteLeftIndentPoints)
        #expect(quoteTextAttrs[.backgroundColor] != nil)
        let quoteMarkerColor = try #require(attributed.attribute(.foregroundColor, at: quoteMarkerOffset, effectiveRange: nil) as? NSColor)
        #expect(quoteMarkerColor == style.palette.quoteMarker.nsColor)

        // List item: left indent, accent "•  " marker outside chunk range
        let listParaMeta = layout.paragraphs[4]
        let listRange = try #require(layout.range(forChunkIndex: 5))
        let listParaStyle = try #require(attributed.attribute(.paragraphStyle, at: listRange.utf16Start, effectiveRange: nil) as? NSParagraphStyle)
        #expect(listParaStyle.firstLineHeadIndent >= ReaderTypography.listItemLeftIndentPoints)
        let listMarkerColor = try #require(attributed.attribute(.foregroundColor, at: listParaMeta.utf16Range.location, effectiveRange: nil) as? NSColor)
        #expect(listMarkerColor == style.palette.listMarker.nsColor)

        // Caption: italic + muted foreground
        let captionMeta = layout.paragraphs[5]
        let captionAttrs = attributed.attributes(at: captionMeta.utf16Range.location, effectiveRange: nil)
        let captionFont = try #require(captionAttrs[.font] as? NSFont)
        let captionColor = try #require(captionAttrs[.foregroundColor] as? NSColor)
        #expect(NSFontManager.shared.traits(of: captionFont).contains(.italicFontMask))
        #expect(captionColor == style.palette.captionForeground.nsColor)

        // OCR block: inline "[OCR] " tag outside chunk range + chunk isOCR preserved
        let ocrMeta = layout.paragraphs[6]
        let ocrRange = try #require(layout.range(forChunkIndex: 6))
        #expect(ocrRange.isOCR)
        #expect(ocrRange.utf16Start == ocrMeta.utf16Range.location + ReaderTextLayoutBuilder.ocrTagMarker.utf16.count)
        let ocrTagColor = try #require(attributed.attribute(.foregroundColor, at: ocrMeta.utf16Range.location, effectiveRange: nil) as? NSColor)
        #expect(ocrTagColor == style.palette.ocrTagForeground.nsColor)
    }

    @Test("Renders OCR placeholder and empty section placeholder appropriately")
    @MainActor
    func ocrAndEmptyPlaceholders() throws {
        let style = ReaderThemeStyle(theme: .dark, fontSize: 16)

        let scanned = DocumentSection(index: 0, title: "Scan Page", paragraphs: [], chunks: [], needsOCR: true)
        let scannedLayout = ReaderTextLayoutBuilder.build(section: scanned)
        #expect(scannedLayout.placeholderKind == .needsOCR)
        #expect(scannedLayout.isEmptyPlaceholder)
        #expect(scannedLayout.sentenceRanges.isEmpty)
        #expect(scannedLayout.plainText == ReaderTextLayoutBuilder.ocrPlaceholderMessage)
        let scannedAttr = ReaderAttributedTextRenderer.render(layout: scannedLayout, style: style)
        let scannedColor = try #require(scannedAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(scannedColor == style.palette.badgeWarningForeground.nsColor)

        let empty = DocumentSection(index: 1, title: "Blank Page", paragraphs: [], chunks: [], needsOCR: false)
        let emptyLayout = ReaderTextLayoutBuilder.build(section: empty)
        #expect(emptyLayout.placeholderKind == .empty)
        #expect(emptyLayout.isEmptyPlaceholder)
        #expect(emptyLayout.sentenceRanges.isEmpty)
        #expect(emptyLayout.plainText == ReaderTextLayoutBuilder.emptySectionMessage)
        let emptyAttr = ReaderAttributedTextRenderer.render(layout: emptyLayout, style: style)
        let emptyColor = try #require(emptyAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(emptyColor == style.palette.textMuted.nsColor)
    }
}
