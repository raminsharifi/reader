package com.phonon.reader.ui.screens

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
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
import com.phonon.reader.ui.theme.PhononReaderTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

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

    @Composable
    private fun TestReader(
        window: ReaderWindowSize,
        modifier: Modifier,
        onPlay: () -> Unit = {},
        onSpeed: () -> Unit = {},
        onOpenContents: () -> Unit = {},
        onSelectSection: (Int) -> Unit = {},
        onSelectBookmark: (BookmarkEntry) -> Unit = {},
        onRemoveBookmark: (BookmarkEntry) -> Unit = {}
    ) {
        PhononReaderTheme(preferences.theme) {
            CompositionLocalProvider(LocalReaderWindowSize provides window, LocalSystemMotionScale provides 0f) {
                Box(modifier) {
                    ReaderScreen(
                        document = document,
                        preferences = preferences,
                        playbackState = PlaybackState(),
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
