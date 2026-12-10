package com.phonon.reader.data

import com.phonon.reader.model.BlockKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TextChunkerTest {

    @Test
    fun preservesAbbreviationsAndDecimalsWhenSplittingSentences() {
        val text = "Dr. Smith measured 3.14 seconds at St. Jude. Next, he noted e.g. 2.5x speedup! Done?"
        val chunks = TextChunker.chunkTextForSpeech(text, packSentences = false)
        assertEquals(
            listOf(
                "Dr. Smith measured 3.14 seconds at St. Jude.",
                "Next, he noted e.g. 2.5x speedup!",
                "Done?"
            ),
            chunks
        )
    }

    @Test
    fun cleansMarkdownAndUrls() {
        val md = "## Heading\n\nCheck [this paper](https://example.com/a.pdf) and **bold** text at https://example.com today."
        val cleaned = TextChunker.cleanTextForSpeech(md)
        assertEquals("Heading\n\nCheck this paper and bold text at today.", cleaned)
    }

    @Test
    fun splitsOversizedSentenceWithinMaxChars() {
        val longSentence = (1..40).joinToString(", ") { "clause number $it with extra words" }
        val chunks = TextChunker.chunkTextForSpeech(longSentence, maxChars = 120, packSentences = false)
        assertTrue(chunks.size > 3)
        assertTrue(chunks.all { it.length <= 120 })
    }

    @Test
    fun buildsLinkedParagraphsAndChunks() {
        val blocks = listOf(
            Triple(BlockKind.HEADING, 1, "Chapter One"),
            Triple(BlockKind.PARAGRAPH, 0, "First sentence. Second sentence.")
        )
        val (paragraphs, chunks) = TextChunker.buildParagraphsAndChunks(blocks)
        assertEquals(2, paragraphs.size)
        assertEquals(3, chunks.size)
        assertEquals(listOf(0), paragraphs[0].chunkIndices)
        assertEquals(listOf(1, 2), paragraphs[1].chunkIndices)
        assertTrue(chunks[0].isHeading)
        assertEquals(1, chunks[2].paragraphIndex)
    }
}
