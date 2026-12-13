package com.phonon.reader.data

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.TocEntry
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.security.MessageDigest

/**
 * Loads EPUB, PDF, or shared/pasted text documents into a [ParsedDocument] and caches
 * a local copy of SAF documents so high-DPI PDF rendering and re-opening work reliably.
 */
class DocumentLoader(private val context: Context) {

    private val docsCacheDir: File = File(context.filesDir, "documents").apply { mkdirs() }

    data class LoadedDocument(
        val document: ParsedDocument,
        val cachedFile: File?
    )

    suspend fun loadUri(uri: Uri): LoadedDocument = withContext(Dispatchers.IO) {
        val displayName = resolveDisplayName(uri) ?: "Document"
        val mime = context.contentResolver.getType(uri).orEmpty().lowercase()
        val format = detectFormat(displayName, mime)
        val fallbackTitle = displayName.substringBeforeLast('.').ifBlank { displayName }

        val ext = when (format) {
            DocumentFormat.EPUB -> "epub"
            DocumentFormat.PDF -> "pdf"
            DocumentFormat.TEXT -> "txt"
        }
        val cacheKey = sha256Short(uri.toString())
        val cachedFile = File(docsCacheDir, "$cacheKey.$ext")

        context.contentResolver.openInputStream(uri)?.use { input ->
            cachedFile.outputStream().use { output ->
                input.copyTo(output)
            }
        } ?: throw IllegalArgumentException("Could not open selected document.")

        val parsed = when (format) {
            DocumentFormat.EPUB -> EpubParser.parse(cachedFile, uri.toString(), fallbackTitle)
            DocumentFormat.PDF -> PdfDocumentParser.parse(cachedFile, uri.toString(), fallbackTitle)
            DocumentFormat.TEXT -> parsePlainText(cachedFile.readText(Charsets.UTF_8), uri.toString(), fallbackTitle)
        }
        LoadedDocument(parsed, cachedFile)
    }

    suspend fun loadCachedOrUri(uriString: String): LoadedDocument = withContext(Dispatchers.IO) {
        if (uriString.startsWith("text://")) {
            val id = uriString.removePrefix("text://")
            val textFile = File(docsCacheDir, "$id.txt")
            if (!textFile.exists()) {
                throw IllegalArgumentException("Saved text note no longer exists.")
            }
            val raw = textFile.readText(Charsets.UTF_8)
            val lines = raw.lines()
            val title = lines.firstOrNull()?.removePrefix("#TITLE:")?.trim().orEmpty().ifBlank { "Quick Read" }
            val body = if (lines.firstOrNull()?.startsWith("#TITLE:") == true) {
                lines.drop(1).joinToString("\n")
            } else {
                raw
            }
            return@withContext LoadedDocument(parsePlainText(body, uriString, title), textFile)
        }

        val uri = Uri.parse(uriString)
        // Prefer reopening via SAF URI if still permitted, else fall back to cached copy.
        val openResult = runCatching { loadUri(uri) }
        if (openResult.isSuccess) return@withContext openResult.getOrThrow()

        val cacheKey = sha256Short(uriString)
        val epubCache = File(docsCacheDir, "$cacheKey.epub")
        if (epubCache.exists()) {
            return@withContext LoadedDocument(
                EpubParser.parse(epubCache, uriString, "Document"),
                epubCache
            )
        }
        val pdfCache = File(docsCacheDir, "$cacheKey.pdf")
        if (pdfCache.exists()) {
            return@withContext LoadedDocument(
                PdfDocumentParser.parse(pdfCache, uriString, "Document"),
                pdfCache
            )
        }
        throw openResult.exceptionOrNull() ?: IllegalArgumentException("Could not reopen document.")
    }

    suspend fun createQuickReadDocument(title: String, rawText: String): LoadedDocument = withContext(Dispatchers.IO) {
        val trimmed = rawText.trim()
        require(trimmed.isNotEmpty()) { "Enter or paste text to read." }
        val effectiveTitle = title.trim().ifEmpty {
            trimmed.lineSequence().firstOrNull { it.isNotBlank() }?.take(48)?.trim() ?: "Quick Read"
        }
        val id = sha256Short("${System.currentTimeMillis()}:$effectiveTitle:${trimmed.take(120)}")
        val uriString = "text://$id"
        val file = File(docsCacheDir, "$id.txt")
        file.writeText("#TITLE:$effectiveTitle\n$trimmed", Charsets.UTF_8)
        LoadedDocument(parsePlainText(trimmed, uriString, effectiveTitle), file)
    }

    suspend fun deleteCachedCopy(uriString: String): Unit = withContext(Dispatchers.IO) {
        if (uriString.startsWith("text://")) {
            runCatching { File(docsCacheDir, "${uriString.removePrefix("text://")}.txt").delete() }
            return@withContext
        }
        val cacheKey = sha256Short(uriString)
        runCatching { File(docsCacheDir, "$cacheKey.epub").delete() }
        runCatching { File(docsCacheDir, "$cacheKey.pdf").delete() }
        runCatching { File(docsCacheDir, "$cacheKey.txt").delete() }
    }

    private fun parsePlainText(rawText: String, uriString: String, title: String): ParsedDocument {
        val rawParagraphs = rawText
            .replace("\r\n", "\n")
            .replace("\r", "\n")
            .split(Regex("\\n\\s*\\n+"))
            .map { it.trim() }
            .filter { it.isNotEmpty() }

        val blocks = rawParagraphs.map { Triple(BlockKind.PARAGRAPH, 0, it) }
        val (paragraphs, chunks) = TextChunker.buildParagraphsAndChunks(blocks)
        if (chunks.isEmpty()) {
            throw IllegalArgumentException("No speakable text found.")
        }

        val section = DocumentSection(
            index = 0,
            title = title,
            paragraphs = paragraphs,
            chunks = chunks
        )
        return ParsedDocument(
            metadata = DocumentMetadata(
                uriString = uriString,
                title = title,
                format = DocumentFormat.TEXT,
                author = "Shared / Pasted Text",
                chapterCount = 1
            ),
            sections = listOf(section),
            toc = listOf(TocEntry(title = title, sectionIndex = 0, level = 0))
        )
    }

    private fun resolveDisplayName(uri: Uri): String? {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) return cursor.getString(idx)
            }
        }
        return uri.lastPathSegment
    }

    private fun detectFormat(displayName: String, mime: String): DocumentFormat {
        val lower = displayName.lowercase()
        return when {
            lower.endsWith(".epub") || mime.contains("epub") -> DocumentFormat.EPUB
            lower.endsWith(".pdf") || mime.contains("pdf") -> DocumentFormat.PDF
            lower.endsWith(".txt") || lower.endsWith(".md") || mime.startsWith("text/") -> DocumentFormat.TEXT
            else -> throw IllegalArgumentException("Unsupported file format: $displayName. Choose an EPUB, PDF, or text file.")
        }
    }

    private fun sha256Short(input: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
        return digest.take(12).joinToString("") { "%02x".format(it) }
    }
}
