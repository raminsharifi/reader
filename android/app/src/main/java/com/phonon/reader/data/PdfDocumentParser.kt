package com.phonon.reader.data

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.TocEntry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.File
import kotlin.math.roundToInt

/**
 * Native Android PDF parser & high-DPI visual page renderer.
 * - Uses PDFBox-Android for local text extraction, outline parsing, line de-hyphenation,
 *   paragraph reflow, and running header/footer suppression.
 * - Uses Android's hardware-accelerated [PdfRenderer] for crisp QHD+ page visuals.
 */
object PdfDocumentParser {

    private val PAGE_NUMBER_ONLY_RE = Regex("^[-–—\\s]*(?:page\\s+)?\\d+(?:\\s*/\\s*\\d+|\\s+of\\s+\\d+)?[-–—\\s]*$", RegexOption.IGNORE_CASE)
    private val ALNUM_RE = Regex("[A-Za-z0-9]")

    fun parse(file: File, uriString: String, fallbackTitle: String): ParsedDocument {
        PDDocument.load(file).use { pdDoc ->
            val pageCount = pdDoc.numberOfPages
            if (pageCount <= 0) {
                throw IllegalArgumentException("This PDF contains no pages.")
            }

            val info = pdDoc.documentInformation
            val title = info?.title?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackTitle
            val author = info?.author?.trim()?.takeIf { it.isNotEmpty() } ?: "Unknown Author"

            val stripper = PDFTextStripper().apply {
                sortByPosition = true
                lineSeparator = "\n"
                paragraphEnd = "\n\n"
            }

            // First pass: collect raw lines per page to detect repeated running headers & footers
            val rawPageLines = ArrayList<List<String>>(pageCount)
            for (page in 1..pageCount) {
                stripper.startPage = page
                stripper.endPage = page
                val raw = runCatching { stripper.getText(pdDoc) }.getOrDefault("")
                val lines = raw.replace("\r\n", "\n").replace("\r", "\n").split("\n")
                rawPageLines.add(lines)
            }

            val repeatedEdgeLines = detectRepeatedHeadersFooters(rawPageLines)

            val sections = ArrayList<DocumentSection>(pageCount)
            for (pageIndex in 0 until pageCount) {
                val pageNum = pageIndex + 1
                val blocks = reflowPdfPageLines(rawPageLines[pageIndex], repeatedEdgeLines)
                val (paragraphs, chunks) = TextChunker.buildParagraphsAndChunks(blocks)
                val alnumCount = chunks.sumOf { ALNUM_RE.findAll(it.text).count() }
                val needsOcr = alnumCount < 30

                sections.add(
                    DocumentSection(
                        index = pageIndex,
                        title = "Page $pageNum",
                        pageNumber = pageNum,
                        paragraphs = paragraphs,
                        chunks = chunks,
                        needsOcr = needsOcr,
                        ocrApplied = false
                    )
                )
            }

            val outlineToc = extractOutline(pdDoc)
            val toc = outlineToc.ifEmpty {
                sections.map { TocEntry(title = it.title, sectionIndex = it.index, level = 0) }
            }

            val coverBytes = runCatching {
                renderPageBitmap(file, 0, targetWidthPx = 420)?.let { bitmap ->
                    java.io.ByteArrayOutputStream().use { out ->
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 82, out)
                        bitmap.recycle()
                        out.toByteArray()
                    }
                }
            }.getOrNull()

            return ParsedDocument(
                metadata = DocumentMetadata(
                    uriString = uriString,
                    title = title,
                    format = DocumentFormat.PDF,
                    author = author,
                    language = "en",
                    pageCount = pageCount,
                    chapterCount = pageCount,
                    coverImageBytes = coverBytes
                ),
                sections = sections,
                toc = toc
            )
        }
    }

    /**
     * Render a PDF page at high resolution (suitable for Galaxy S26 Ultra QHD+ display).
     */
    fun renderPageBitmap(file: File, pageIndex: Int, targetWidthPx: Int = 1440): Bitmap? {
        if (!file.exists()) return null
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { renderer ->
                if (pageIndex < 0 || pageIndex >= renderer.pageCount) return null
                renderer.openPage(pageIndex).use { page ->
                    val safeWidth = targetWidthPx.coerceIn(320, 3200)
                    val scale = safeWidth.toFloat() / page.width.coerceAtLeast(1)
                    val targetHeight = (page.height * scale).roundToInt().coerceIn(320, 4800)
                    val bitmap = Bitmap.createBitmap(safeWidth, targetHeight, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(bitmap)
                    canvas.drawColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    return bitmap
                }
            }
        }
    }

    private fun detectRepeatedHeadersFooters(pages: List<List<String>>): Set<String> {
        if (pages.size < 4) return emptySet()
        val edgeCounts = mutableMapOf<String, Int>()
        for (lines in pages) {
            val nonBlank = lines.map { it.trim() }.filter { it.isNotEmpty() }
            if (nonBlank.isEmpty()) continue
            val candidates = buildSet {
                add(normalizeRunningEdge(nonBlank.first()))
                if (nonBlank.size > 1) add(normalizeRunningEdge(nonBlank.last()))
            }
            for (cand in candidates) {
                if (cand.length in 3..90) {
                    edgeCounts[cand] = (edgeCounts[cand] ?: 0) + 1
                }
            }
        }
        val threshold = (pages.size * 0.35).coerceAtLeast(3.0)
        return edgeCounts.filterValues { it >= threshold }.keys
    }

    private fun normalizeRunningEdge(line: String): String =
        line.replace(Regex("\\d+"), "#").replace(Regex("\\s+"), " ").trim().lowercase()

    private fun reflowPdfPageLines(
        rawLines: List<String>,
        repeatedEdges: Set<String>
    ): List<Triple<BlockKind, Int, String>> {
        val cleanedLines = mutableListOf<String>()
        val nonBlankIndices = rawLines.indices.filter { rawLines[it].isNotBlank() }
        val firstNonBlank = nonBlankIndices.firstOrNull()
        val lastNonBlank = nonBlankIndices.lastOrNull()

        for (i in rawLines.indices) {
            val trimmed = rawLines[i].trim()
            if (trimmed.isEmpty()) {
                cleanedLines.add("")
                continue
            }
            if ((i == firstNonBlank || i == lastNonBlank)) {
                if (PAGE_NUMBER_ONLY_RE.matches(trimmed)) continue
                if (normalizeRunningEdge(trimmed) in repeatedEdges) continue
            }
            cleanedLines.add(trimmed)
        }

        val paragraphs = mutableListOf<String>()
        val buffer = StringBuilder()

        fun flushBuffer() {
            val text = buffer.toString().trim()
            if (text.isNotEmpty()) paragraphs.add(text)
            buffer.clear()
        }

        for (line in cleanedLines) {
            if (line.isEmpty()) {
                flushBuffer()
                continue
            }
            if (buffer.isEmpty()) {
                buffer.append(line)
            } else {
                val prev = buffer.toString()
                // De-hyphenate words split across lines (e.g., "transfor-\nmation" -> "transformation")
                if (prev.endsWith("-") && prev.length >= 2 && prev[prev.length - 2].isLetter() && line.first().isLowerCase()) {
                    buffer.deleteCharAt(buffer.length - 1)
                    buffer.append(line)
                } else {
                    buffer.append(' ').append(line)
                }
            }
        }
        flushBuffer()

        return paragraphs.mapIndexed { idx, para ->
            val kind = if (idx == 0 && para.length <= 90 && !para.endsWith(".") && para.count { it == ' ' } <= 12) {
                BlockKind.HEADING
            } else {
                BlockKind.PARAGRAPH
            }
            Triple(kind, if (kind == BlockKind.HEADING) 2 else 0, para)
        }
    }

    private fun extractOutline(pdDoc: PDDocument): List<TocEntry> {
        val outline = pdDoc.documentCatalog?.documentOutline ?: return emptyList()

        fun walk(first: PDOutlineItem?, level: Int): List<TocEntry> {
            val items = mutableListOf<TocEntry>()
            var current = first
            while (current != null) {
                val title = current.title?.trim().orEmpty()
                val page = runCatching { current.findDestinationPage(pdDoc) }.getOrNull()
                val pageIndex = if (page != null) pdDoc.pages.indexOf(page) else -1
                val children = walk(current.firstChild, level + 1)
                if (title.isNotEmpty() && (pageIndex >= 0 || children.isNotEmpty())) {
                    items.add(
                        TocEntry(
                            title = title,
                            sectionIndex = if (pageIndex >= 0) pageIndex else children.first().sectionIndex,
                            level = level,
                            children = children
                        )
                    )
                }
                current = current.nextSibling
            }
            return items
        }

        return walk(outline.firstChild, 0)
    }
}
