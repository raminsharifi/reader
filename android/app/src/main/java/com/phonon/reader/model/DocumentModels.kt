package com.phonon.reader.model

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

data class SpeechChunk(
    val chunkIndex: Int,
    val text: String,
    val paragraphIndex: Int,
    val isHeading: Boolean = false,
    val isOcr: Boolean = false
)

data class ParagraphBlock(
    val index: Int,
    val text: String,
    val kind: BlockKind = BlockKind.PARAGRAPH,
    val headingLevel: Int = 0,
    val chunkIndices: List<Int> = emptyList()
)

data class TocEntry(
    val title: String,
    val sectionIndex: Int,
    val level: Int = 0,
    val children: List<TocEntry> = emptyList()
)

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

data class SearchHit(
    val sectionIndex: Int,
    val sectionTitle: String,
    val chunkIndex: Int,
    val snippet: String
)

@Serializable
data class BookmarkEntry(
    val sectionIndex: Int,
    val chunkIndex: Int,
    val label: String,
    val createdIso: String = ""
)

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
    val coverCacheFileName: String? = null
)

data class ParsedDocument(
    val metadata: DocumentMetadata,
    val sections: List<DocumentSection>,
    val toc: List<TocEntry> = emptyList()
) {
    val totalSections: Int get() = sections.size
    val totalChunks: Int get() = sections.sumOf { it.chunks.size }

    fun search(query: String, caseSensitive: Boolean = false, maxHits: Int = 200): List<SearchHit> {
        val needle = query.trim()
        if (needle.isEmpty()) return emptyList()
        val needleCmp = if (caseSensitive) needle else needle.lowercase()

        val hits = mutableListOf<SearchHit>()
        for (section in sections) {
            for (chunk in section.chunks) {
                val haystack = if (caseSensitive) chunk.text else chunk.text.lowercase()
                val pos = haystack.indexOf(needleCmp)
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
