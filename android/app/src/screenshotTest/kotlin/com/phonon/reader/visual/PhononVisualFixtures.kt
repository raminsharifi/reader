package com.phonon.reader.visual

import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalConfiguration
import com.phonon.reader.data.TextChunker
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.model.TocEntry
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.ServerUiState

internal object PhononVisualFixtures {
    val preferences = ReaderPreferences(
        speechBackendUrl = "https://speech.example.invalid",
        narrationProfile = NarrationProfile.STUDIO,
        useSerifFont = true
    )
    val server = ServerUiState(
        installedVoices = setOf("alba", "default"),
        vpnActive = true,
        catalog = listOf(CatalogModel(id = "fixture/voice", name = "Studio Voice", installed = true))
    )
    val playback = PlaybackState(sectionIndex = 1, chunkIndex = 2)

    private val english = EditionCopy(
        title = "A Field Guide to the Night Sky",
        author = "Ada Linden",
        chapterTitle = "The Northern Horizon",
        opening = "At dusk the last fishing boats left the harbour. Above the headland, three stars emerged in the clear evening sky.",
        passage = "Mara waited until the lighthouse went dark between flashes. In that brief silence she could see the pale arc of the Milky Way.",
        previousTitle = "The Observatory",
        nextTitle = "Charting the Constellations",
        secondBook = "Notes from the Lighthouse",
        thirdBook = "A Map of the Coast"
    )
    private val german = EditionCopy(
        title = "Ein ausführliches Beobachtungshandbuch für den nächtlichen Sternenhimmel",
        author = "Ada Linden",
        chapterTitle = "Beobachtungsbedingungen am nördlichen Horizont",
        opening = "In der Abenddämmerung verließen die letzten Fischerboote den Hafen. Über der Landzunge leuchteten drei Sterne am wolkenlosen Abendhimmel.",
        passage = "Mara wartete auf die kurze Dunkelheit zwischen den Lichtsignalen des Leuchtturms. In diesem Augenblick erkannte sie den blassen Bogen der Milchstraße.",
        previousTitle = "Das astronomische Beobachtungszentrum",
        nextTitle = "Kartografierung der Wintersternbilder",
        secondBook = "Aufzeichnungen aus der Leuchtturmwärterwohnung",
        thirdBook = "Übersichtskarte der nördlichen Küstenlandschaft"
    )
    private val arabic = EditionCopy(
        title = "دليل ميداني إلى سماء الليل",
        author = "آدا ليندن",
        chapterTitle = "الأفق الشمالي",
        opening = "عند الغسق غادرت آخر قوارب الصيد الميناء. وظهرت ثلاث نجوم فوق الرأس البحري في سماء المساء الصافية.",
        passage = "انتظرت مارا حتى خفت ضوء المنارة بين ومضتين. وفي تلك اللحظة رأت القوس الشاحب لمجرة درب التبانة.",
        previousTitle = "المرصد",
        nextTitle = "رسم خرائط الكوكبات",
        secondBook = "ملاحظات من المنارة",
        thirdBook = "خريطة الساحل"
    )

    @Composable
    fun edition(): EditionCopy = when (LocalConfiguration.current.locales[0].language) {
        "de" -> german
        "ar" -> arabic
        else -> english
    }
}

internal data class EditionCopy(
    val title: String,
    val author: String,
    val chapterTitle: String,
    val opening: String,
    val passage: String,
    val previousTitle: String,
    val nextTitle: String,
    val secondBook: String,
    val thirdBook: String
) {
    val bookmarks = listOf(BookmarkEntry(sectionIndex = 1, chunkIndex = 2, label = passage))
    private val uri = "content://com.phonon.reader.fixture/sky"

    val document = ParsedDocument(
        metadata = DocumentMetadata(uri, title, DocumentFormat.EPUB, author = author, chapterCount = 3),
        sections = listOf(
            section(0, previousTitle, opening),
            section(1, chapterTitle, opening, passage),
            section(2, nextTitle, passage)
        ),
        toc = listOf(TocEntry(previousTitle, 0), TocEntry(chapterTitle, 1), TocEntry(nextTitle, 2))
    )

    val library = listOf(
        LibraryEntry(
            uri, title, author, lastSectionIndex = 1, lastChunkIndex = 2, totalSections = 3,
            bookmarks = bookmarks, savedProgress = document.progressAt(1, 2)
        ),
        LibraryEntry("content://com.phonon.reader.fixture/lighthouse", secondBook, author, DocumentFormat.PDF, totalSections = 24),
        LibraryEntry("content://com.phonon.reader.fixture/coast", thirdBook, author, totalSections = 6)
    )

    private fun section(index: Int, title: String, vararg passages: String): DocumentSection {
        val chunks = mutableListOf<SpeechChunk>()
        val paragraphs = passages.mapIndexed { passageIndex, text ->
            val start = chunks.size
            for (sentence in TextChunker.chunkTextForSpeech(text)) {
                chunks.add(SpeechChunk(chunks.size, sentence, passageIndex + 1))
            }
            ParagraphBlock(passageIndex + 1, text, chunkIndices = (start until chunks.size).toList())
        }
        return DocumentSection(
            index = index,
            title = title,
            paragraphs = listOf(ParagraphBlock(0, title, BlockKind.HEADING, headingLevel = 1)) + paragraphs,
            chunks = chunks
        )
    }
}
