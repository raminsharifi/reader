package com.phonon.reader.model

import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Test

class ReadingProgressTest {
    private fun document(format: DocumentFormat, vararg counts: Int) = ParsedDocument(
        DocumentMetadata("book", "Fixture", format),
        counts.mapIndexed { section, count ->
            DocumentSection(section, "Section $section", chunks = List(count) { SpeechChunk(it, "Sentence.", it) })
        }
    )

    @Test
    fun unequalChaptersUseThePositionBeforeTheCurrentSentence() {
        val book = document(DocumentFormat.EPUB, 4, 0, 1, 2, 1, 1, 1)
        assertEquals(0.0, book.progressAt(0, 0), 0.0)
        assertEquals(0.1, book.progressAt(0, 1), 0.0)
        assertEquals(0.4, book.progressAt(2, 0), 0.0)
        assertEquals(0.9, book.progressAt(6, 0), 0.0)
        assertEquals(1.0, book.progressAt(6, 0, sentenceFinished = true), 0.0)
    }

    @Test
    fun quickReadAndEmptyDocumentsHaveDefinedProgress() {
        val text = document(DocumentFormat.TEXT, 4)
        assertEquals(0.0, text.progressAt(0, 0), 0.0)
        assertEquals(0.75, text.progressAt(0, 3), 0.0)
        assertEquals(1.0, text.progressAt(0, 3, sentenceFinished = true), 0.0)
        assertEquals(0.0, document(DocumentFormat.TEXT).progressAt(0, 0), 0.0)
        assertEquals(0.0, document(DocumentFormat.EPUB, 0).progressAt(0, 0), 0.0)
    }

    @Test
    fun scannedPagesRetainTheirWeightAfterOcr() {
        val scanned = document(DocumentFormat.PDF, 2, 0, 4, 0)
        assertEquals(0.25, scanned.progressAt(1, 0), 0.0)
        assertEquals(0.625, scanned.progressAt(2, 2), 0.0)
        assertEquals(0.75, scanned.progressAt(2, 3, sentenceFinished = true), 0.0)
        val recognized = document(DocumentFormat.PDF, 2, 20, 4, 1)
        assertEquals(0.375, recognized.progressAt(1, 10), 0.0)
        assertEquals(0.625, recognized.progressAt(2, 2), 0.0)
        assertEquals(1.0, recognized.progressAt(3, 0, sentenceFinished = true), 0.0)
    }

    @Test
    fun olderLibraryEntriesStartAtTheChapterBoundaryAndNewFractionsSurviveReload() {
        val old = Json.decodeFromString<LibraryEntry>(
            """{"uriString":"book","title":"Fixture","totalSections":7,"lastSectionIndex":0,"lastChunkIndex":0}"""
        )
        assertEquals(0.0, old.readingProgress, 0.0)
        assertEquals(2.0 / 7, old.copy(lastSectionIndex = 2).readingProgress, 0.0)
        val saved = old.copy(lastChunkIndex = 1, savedProgress = 0.0123)
        val restored = Json.decodeFromString<LibraryEntry>(Json.encodeToString(saved))
        assertEquals(saved, restored)
        assertEquals(0.0123, restored.readingProgress, 0.0)
    }
}
