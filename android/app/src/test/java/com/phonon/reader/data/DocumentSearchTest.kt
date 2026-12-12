package com.phonon.reader.data

import com.phonon.reader.model.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DocumentSearchTest {
    private val document = ParsedDocument(
        DocumentMetadata("test", "Book", DocumentFormat.TEXT),
        listOf(DocumentSection(0, "Chapter", chunks = listOf(
            SpeechChunk(0, "İ".repeat(60) + "Needle", 0),
            SpeechChunk(1, "needle", 1)
        )))
    )

    @Test fun preservesOriginalOffsetsWhenCaseMappingChangesLength() {
        assertEquals("…" + "İ".repeat(40) + "Needle", document.search(" needle ").first().snippet)
        assertEquals(1, document.search("needle", caseSensitive = true).single().chunkIndex)
    }

    @Test fun respectsLimitsAndEmptyQueries() {
        assertTrue(document.search("  ").isEmpty())
        assertTrue(document.search("needle", maxHits = 0).isEmpty())
        assertEquals(0, document.search("needle", maxHits = 1).single().chunkIndex)
    }
}
