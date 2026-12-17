package com.phonon.reader.ui.screens

import android.app.Application
import android.view.View
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.core.view.drawToBitmap
import androidx.window.core.layout.WindowHeightSizeClass
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.model.TocEntry
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.theme.PhononReaderTheme
import com.phonon.reader.ui.theme.ReaderPalettes
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32], application = Application::class, qualifiers = "en-rUS-w900dp-h700dp-land")
class ReaderAdaptiveTest {
    @get:Rule
    val compose = createComposeRule()

    private val preferences = ReaderPreferences()
    private val document = ParsedDocument(
        metadata = DocumentMetadata("content://fixture/adaptive", "The Evening Sky", DocumentFormat.EPUB),
        sections = (0..1).map { sectionIndex ->
            val paragraphs = List(24) { index ->
                ParagraphBlock(index, "Paragraph ${index + 1} in chapter ${sectionIndex + 1}.", chunkIndices = listOf(index))
            }
            DocumentSection(
                index = sectionIndex,
                title = if (sectionIndex == 0) "The Harbour" else "The Observatory",
                paragraphs = paragraphs,
                chunks = paragraphs.map { SpeechChunk(it.index, it.text, paragraphIndex = it.index) }
            )
        },
        toc = listOf(TocEntry("The Harbour", 0, children = listOf(TocEntry("The Observatory", 1, 1))))
    )
    private val bookmark = BookmarkEntry(sectionIndex = 1, chunkIndex = 4, label = "A saved passage")

    @Test
    fun controlsFitInOneRowAt320dpWithLargeTextAndOverflowDispatches() {
        var playClicks = 0
        var speedClicks = 0
        val height = mutableStateOf(WindowHeightSizeClass.MEDIUM)
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                TestReader(
                    window = ReaderWindowSize(ReaderWindowWidth.CompactSmall, height.value),
                    modifier = Modifier.size(320.dp, if (height.value == WindowHeightSizeClass.COMPACT) 360.dp else 640.dp),
                    onPlay = { playClicks++ },
                    onSpeed = { speedClicks++ }
                )
            }
        }
        for (heightClass in listOf(WindowHeightSizeClass.MEDIUM, WindowHeightSizeClass.COMPACT)) {
            compose.runOnIdle { height.value = heightClass }
            val labels = listOf("Previous chapter", "Previous sentence", "Play", "Next sentence", "Next chapter", "More reader controls")
            val bounds = labels.map { label ->
                val control = compose.onNodeWithContentDescription(label).assertIsDisplayed()
                val bounds = control.fetchSemanticsNode().boundsInRoot
                val unclipped = control.getUnclippedBoundsInRoot()
                with(compose.density) {
                    assertEquals((unclipped.right - unclipped.left).toPx(), bounds.width, 1f)
                    assertEquals((unclipped.bottom - unclipped.top).toPx(), bounds.height, 1f)
                }
                bounds
            }
            val minimumSize = with(compose.density) { 48.dp.roundToPx() }
            assertTrue(bounds.all { it.width >= minimumSize && it.height >= minimumSize && it.top == bounds.first().top })
            assertTrue(bounds.zipWithNext().all { (left, right) -> left.right <= right.left })
            val readingArea = compose.onNode(hasScrollAction()).fetchSemanticsNode().boundsInRoot
            assertTrue(readingArea.height >= with(compose.density) { 160.dp.roundToPx() })
            assertTrue(readingArea.bottom <= bounds.first().top)
            compose.onNodeWithContentDescription("Play").performClick()
        }
        compose.onNodeWithContentDescription("More reader controls").performClick()
        compose.onNodeWithText("Speed Dial").performClick()
        compose.runOnIdle {
            assertEquals(2, playClicks)
            assertEquals(1, speedClicks)
        }
    }

    @Test
    fun expandedNavigationDispatchesActionsAndCanBeCollapsed() {
        var selectedSection = -1
        var selectedBookmark: BookmarkEntry? = null
        var removedBookmark: BookmarkEntry? = null
        var sheetRequests = 0
        val width = mutableStateOf(ReaderWindowWidth.Expanded)
        compose.setContent {
            TestReader(
                window = ReaderWindowSize(width.value, WindowHeightSizeClass.MEDIUM),
                modifier = Modifier.size(if (width.value == ReaderWindowWidth.Expanded) 840.dp else 600.dp, 640.dp),
                onOpenContents = { sheetRequests++ },
                onSelectSection = { selectedSection = it },
                onSelectBookmark = { selectedBookmark = it },
                onRemoveBookmark = { removedBookmark = it }
            )
        }

        compose.onNodeWithText("The Observatory").assertIsDisplayed().performClick()
        compose.onNode(hasText("Bookmarks") and isSelectable()).performClick()
        compose.onNodeWithText(bookmark.label).assertIsDisplayed().performClick()
        compose.onNodeWithContentDescription("Delete bookmark").performClick()
        compose.onNodeWithContentDescription("Collapse navigation panel").performClick()
        compose.onNodeWithText("The Observatory").assertDoesNotExist()
        compose.onNodeWithContentDescription("Contents").performClick()
        compose.onNodeWithText("The Observatory").assertIsDisplayed()

        compose.runOnIdle { width.value = ReaderWindowWidth.Medium }
        compose.onNodeWithContentDescription("Collapse navigation panel").assertDoesNotExist()
        compose.onNodeWithContentDescription("Contents").performClick()

        compose.runOnIdle {
            assertEquals(1, selectedSection)
            assertEquals(bookmark, selectedBookmark)
            assertEquals(bookmark, removedBookmark)
            assertEquals(1, sheetRequests)
        }
    }

    @Test
    fun restoredScrollOffsetStaysUntilPlaybackMovesToAnotherParagraph() {
        val restoration = StateRestorationTester(compose)
        val activeChunk = mutableIntStateOf(2)
        val viewportHeight = mutableStateOf(200.dp)
        lateinit var listState: LazyListState
        lateinit var scope: CoroutineScope
        restoration.setContent {
            scope = rememberCoroutineScope()
            listState = rememberReaderTextListState(
                section = document.sections.first(),
                activeChunkIndex = activeChunk.intValue,
                isPdf = false,
                showText = true,
                reducedMotion = true
            )
            LazyColumn(
                modifier = Modifier.height(viewportHeight.value),
                state = listState
            ) {
                items(document.sections.first().paragraphs.size + 1) {
                    Box(Modifier.size(100.dp, 60.dp))
                }
            }
        }
        compose.runOnIdle {
            assertEquals(3, listState.firstVisibleItemIndex)
            scope.launch { listState.scrollToItem(8, 17) }
        }
        compose.runOnIdle { viewportHeight.value = 300.dp }
        restoration.emulateSavedInstanceStateRestore()
        compose.runOnIdle {
            assertEquals(8, listState.firstVisibleItemIndex)
            assertEquals(17, listState.firstVisibleItemScrollOffset)
            activeChunk.intValue = 5
        }
        compose.runOnIdle {
            assertEquals(6, listState.firstVisibleItemIndex)
            assertEquals(0, listState.firstVisibleItemScrollOffset)
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun playingAdvancesThePaintedHighlightWithinOneParagraph() {
        // Identical sentences keep the same layout even when the active link changes.
        val passage = "Stay here. Stay here."
        val section = DocumentSection(
            0, "Repeat",
            paragraphs = listOf(ParagraphBlock(0, passage, chunkIndices = listOf(0, 1))),
            chunks = List(2) { SpeechChunk(it, "Stay here.", 0) }
        )
        val book = document.copy(sections = listOf(section))
        val active = mutableIntStateOf(0)
        lateinit var view: View
        compose.setContent {
            view = LocalView.current
            TestReader(
                window = ReaderWindowSize(ReaderWindowWidth.CompactLarge, WindowHeightSizeClass.COMPACT),
                modifier = Modifier.size(480.dp, 360.dp),
                book = book,
                playback = PlaybackState(isPlaying = true, chunkIndex = active.intValue),
                motion = 1f
            )
        }

        fun highlightCenter(): Float {
            val bounds = compose.onNodeWithText(passage, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val pixels = compose.runOnIdle { view.drawToBitmap().asImageBitmap().toPixelMap() }
            val fill = ReaderPalettes.Light.highlightBg
            var sum = 0L
            var count = 0
            for (y in bounds.top.toInt() until bounds.bottom.toInt()) for (x in bounds.left.toInt() until bounds.right.toInt()) {
                val pixel = pixels[x, y]
                if (abs(pixel.green - fill.green) < 0.03f &&
                    abs(pixel.red - fill.red) < 0.03f &&
                    abs(pixel.blue - fill.blue) < 0.03f) {
                    sum += x - bounds.left.toInt()
                    count++
                }
            }
            assertTrue("No sentence background painted", count > 50)
            return sum.toFloat() / count
        }

        val first = highlightCenter()
        compose.runOnIdle { active.intValue = 1 }
        val second = highlightCenter()
        assertTrue("Highlight stayed at $first instead of moving right ($second)", second > first * 2f)
        compose.runOnIdle { active.intValue = 0 }
        assertEquals(first, highlightCenter(), 2f)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun followsLaterSentencesWithinALongParagraphInBothDirections() {
        val lines = List(14) { "Field note $it describes the changing tides." }
        val section = DocumentSection(
            0, "Field notes",
            paragraphs = listOf(ParagraphBlock(0, lines.joinToString(" "), chunkIndices = lines.indices.toList())),
            chunks = lines.mapIndexed { index, line -> SpeechChunk(index, line, 0) }
        )
        val book = document.copy(sections = listOf(section))
        val active = mutableIntStateOf(0)
        compose.setContent {
            TestReader(
                window = ReaderWindowSize(ReaderWindowWidth.CompactMedium, WindowHeightSizeClass.COMPACT),
                modifier = Modifier.size(360.dp, 360.dp),
                book = book,
                playback = PlaybackState(isPlaying = true, chunkIndex = active.intValue)
            )
        }
        val paragraph = compose.onNode(hasText(lines.last(), substring = true), useUnmergedTree = true)
        val viewport = compose.onNode(hasScrollAction()).getUnclippedBoundsInRoot()
        val start = paragraph.getUnclippedBoundsInRoot()
        assertTrue("Expected tall paragraph $start in $viewport", start.bottom > viewport.bottom)
        compose.runOnIdle { active.intValue = lines.lastIndex }
        assertTrue("Last sentence below the dock", paragraph.getUnclippedBoundsInRoot().bottom <= viewport.bottom)
        compose.runOnIdle { active.intValue = 0 }
        assertTrue("First sentence above the header", paragraph.getUnclippedBoundsInRoot().top >= viewport.top)
    }

    @Test
    fun minimizeAndExpandWhileSpeakingKeepsTransportAvailableAndRestoresTheChoice() {
        val minimized = mutableStateOf(false)
        val restoration = StateRestorationTester(compose)
        var playClicks = 0
        restoration.setContent {
            TestReader(
                window = ReaderWindowSize(ReaderWindowWidth.CompactMedium, WindowHeightSizeClass.EXPANDED),
                modifier = Modifier.size(360.dp, 700.dp),
                playback = PlaybackState(isPlaying = true, chunkIndex = 4),
                onPlay = { playClicks++ },
                minimized = minimized.value,
                onPanelChange = { minimized.value = it }
            )
        }
        val text = compose.onNode(hasScrollAction())
        val fullHeight = text.fetchSemanticsNode().boundsInRoot.height
        compose.onNodeWithContentDescription("Minimize playback controls").assertIsDisplayed().performClick()
        assertTrue(text.fetchSemanticsNode().boundsInRoot.height > fullHeight + with(compose.density) { 100.dp.toPx() })
        restoration.emulateSavedInstanceStateRestore()
        val buttons = listOf("Previous sentence", "Pause", "Next sentence", "More reader controls", "Expand playback controls")
        val bounds = buttons.map { compose.onNodeWithContentDescription(it).assertIsDisplayed().fetchSemanticsNode().boundsInRoot }
        val minimum = with(compose.density) { 48.dp.roundToPx() }
        assertTrue(bounds.all { it.width >= minimum && it.height >= minimum })
        assertTrue(bounds.zipWithNext().all { (a, b) -> a.right <= b.left })
        compose.onNodeWithContentDescription("Expand playback controls").performClick()
        assertEquals(fullHeight, text.fetchSemanticsNode().boundsInRoot.height, 1f)
        assertEquals(0, playClicks)
        compose.onNodeWithContentDescription("Pause").performClick()
        assertEquals(1, playClicks)
    }

    @Composable
    private fun TestReader(
        window: ReaderWindowSize,
        modifier: Modifier,
        book: ParsedDocument = document,
        playback: PlaybackState = PlaybackState(),
        motion: Float = 0f,
        minimized: Boolean = false,
        onPanelChange: (Boolean) -> Unit = {},
        onPlay: () -> Unit = {},
        onSpeed: () -> Unit = {},
        onOpenContents: () -> Unit = {},
        onSelectSection: (Int) -> Unit = {},
        onSelectBookmark: (BookmarkEntry) -> Unit = {},
        onRemoveBookmark: (BookmarkEntry) -> Unit = {}
    ) {
        PhononReaderTheme(preferences.theme) {
            CompositionLocalProvider(LocalReaderWindowSize provides window, LocalSystemMotionScale provides motion) {
                Box(modifier) {
                    ReaderScreen(
                        document = book,
                        shaderClock = remember { ShaderTimeSource() },
                        preferences = preferences.copy(playbackPanelMinimized = minimized),
                        onPanelMinimizedChange = onPanelChange,
                        playbackState = playback,
                        bookmarks = listOf(bookmark),
                        pdfBitmap = null,
                        pdfRenderFailed = false,
                        isRunningOcr = false,
                        bannerMessage = null,
                        onBack = {},
                        onTogglePlayPause = onPlay,
                        onPreviousSentence = {},
                        onNextSentence = {},
                        onPreviousSection = {},
                        onNextSection = {},
                        onSentenceClick = {},
                        onToggleBookmark = {},
                        onOpenToc = onOpenContents,
                        onOpenSearch = {},
                        onOpenAppearance = {},
                        onOpenSpeed = onSpeed,
                        onOpenServerSettings = {},
                        onSetPdfViewMode = {},
                        onRunOcr = {},
                        onDismissBanner = {},
                        onSelectSection = onSelectSection,
                        onSelectBookmark = onSelectBookmark,
                        onRemoveBookmark = onRemoveBookmark
                    )
                }
            }
        }
    }
}
