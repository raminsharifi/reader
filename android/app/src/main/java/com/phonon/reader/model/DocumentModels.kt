package com.phonon.reader.model

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import kotlinx.serialization.Serializable

@Serializable
enum class DocumentFormat {
    EPUB,
    PDF,
    TEXT
}

@Serializable
enum class BlockKind {
    HEADING,
    PARAGRAPH,
    QUOTE,
    LIST_ITEM,
    CAPTION,
    OCR
}

@Immutable
data class SpeechChunk(
    val chunkIndex: Int,
    val text: String,
    val paragraphIndex: Int,
    val isHeading: Boolean = false,
    val isOcr: Boolean = false
)

@Immutable
data class ParagraphBlock(
    val index: Int,
    val text: String,
    val kind: BlockKind = BlockKind.PARAGRAPH,
    val headingLevel: Int = 0,
    val chunkIndices: List<Int> = emptyList()
)

@Immutable
data class TocEntry(
    val title: String,
    val sectionIndex: Int,
    val level: Int = 0,
    val children: List<TocEntry> = emptyList()
)

@Immutable
data class DocumentSection(
    val index: Int,
    val title: String,
    val pageNumber: Int? = null,
    val paragraphs: List<ParagraphBlock> = emptyList(),
    val chunks: List<SpeechChunk> = emptyList(),
    val needsOcr: Boolean = false,
    val ocrApplied: Boolean = false
) {
    val totalChunks: Int get() = chunks.size
    val plainText: String get() = paragraphs.filter { it.text.isNotBlank() }.joinToString("\n\n") { it.text }
}

@Stable
data class DocumentMetadata(
    val uriString: String,
    val title: String,
    val format: DocumentFormat,
    val author: String = "Unknown Author",
    val language: String = "en",
    val pageCount: Int? = null,
    val chapterCount: Int = 0,
    val coverImageBytes: ByteArray? = null,
    val publisher: String = "",
    val description: String = ""
)

@Immutable
data class SearchHit(
    val sectionIndex: Int,
    val sectionTitle: String,
    val chunkIndex: Int,
    val snippet: String
)

@Immutable
@Serializable
data class BookmarkEntry(
    val sectionIndex: Int,
    val chunkIndex: Int,
    val label: String,
    val createdIso: String = ""
)

@Immutable
@Serializable
data class LibraryEntry(
    val uriString: String,
    val title: String,
    val author: String = "Unknown Author",
    val format: DocumentFormat = DocumentFormat.EPUB,
    val lastSectionIndex: Int = 0,
    val lastChunkIndex: Int = 0,
    val totalSections: Int = 0,
    val voice: String = "default",
    val speed: Float = 1.0f,
    val lastOpenedEpochMs: Long = 0L,
    val bookmarks: List<BookmarkEntry> = emptyList(),
    val coverCacheFileName: String? = null,
    val savedProgress: Double? = null
) {
    // Older libraries have no sentence counts until the document is next opened.
    val readingProgress: Double
        get() = savedProgress?.coerceIn(0.0, 1.0) ?: if (totalSections > 0) {
            lastSectionIndex.coerceIn(0, totalSections - 1).toDouble() / totalSections
        } else 0.0
}

@Immutable
data class ParsedDocument(
    val metadata: DocumentMetadata,
    val sections: List<DocumentSection>,
    val toc: List<TocEntry> = emptyList()
) {
    val totalSections: Int get() = sections.size
    // Build once per parsed document (including OCR replacements) so advancing is O(1).
    private val chunkOffsets = IntArray(sections.size + 1).also { offsets ->
        sections.forEachIndexed { i, section -> offsets[i + 1] = offsets[i] + section.totalChunks }
    }
    val totalChunks: Int get() = chunkOffsets.last()

    fun progressAt(sectionIndex: Int, chunkIndex: Int, sentenceFinished: Boolean = false): Double {
        val section = sections.getOrNull(sectionIndex) ?: return 0.0
        val count = section.totalChunks
        val completed = if (count == 0) 0 else {
            chunkIndex.coerceIn(0, count - 1) + if (sentenceFinished) 1 else 0
        }
        // A scanned PDF can gain sentences as pages are recognized. Keep page weights stable.
        if (metadata.format == DocumentFormat.PDF || totalChunks == 0) {
            return (sectionIndex + completed.toDouble() / count.coerceAtLeast(1)) / totalSections
        }
        return (chunkOffsets[sectionIndex] + completed).toDouble() / totalChunks
    }

    fun search(query: String, caseSensitive: Boolean = false, maxHits: Int = 200): List<SearchHit> {
        val needle = query.trim()
        if (needle.isEmpty() || maxHits <= 0) return emptyList()

        val hits = mutableListOf<SearchHit>()
        for (section in sections) {
            for (chunk in section.chunks) {
                val pos = chunk.text.indexOf(needle, ignoreCase = !caseSensitive)
                if (pos != -1) {
                    val start = (pos - 40).coerceAtLeast(0)
                    val end = (pos + needle.length + 60).coerceAtMost(chunk.text.length)
                    val prefix = if (start > 0) "…" else ""
                    val suffix = if (end < chunk.text.length) "…" else ""
                    val snippet = "$prefix${chunk.text.substring(start, end).trim()}$suffix"
                    hits.add(
                        SearchHit(
                            sectionIndex = section.index,
                            sectionTitle = section.title,
                            chunkIndex = chunk.chunkIndex,
                            snippet = snippet
                        )
                    )
                    if (hits.size >= maxHits) return hits
                }
            }
        }
        return hits
    }
}
