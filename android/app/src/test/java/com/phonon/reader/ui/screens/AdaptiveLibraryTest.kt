package com.phonon.reader.ui.screens

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import androidx.window.core.layout.WindowHeightSizeClass
import com.phonon.reader.R
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.theme.PhononReaderTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29], application = Application::class, qualifiers = "en-rUS-w840dp-h640dp-land")
class AdaptiveLibraryTest {
    @get:Rule
    val compose = createComposeRule()

    private val width = mutableStateOf(320.dp to ReaderWindowWidth.CompactSmall)
    private val entries = List(20) { index ->
        LibraryEntry(
            uriString = "content://library/book/$index",
            title = "Edition ${index + 1} — A long title about the evening sky",
            author = "Author ${index + 1} of the North Atlantic",
            totalSections = 123,
            lastSectionIndex = 42 + index,
            bookmarks = listOf(BookmarkEntry(42, 0, "Evening"))
        )
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun largeTextAndActionsRemainReadableInCompactLibrary() {
        var opened: LibraryEntry? = null
        showLibrary(fontScale = 2f, onOpenEntry = { opened = it })
        val grid = compose.onNodeWithTag("library-grid")
        val voiceSettings = string(R.string.voice_settings)
        grid.performScrollToNode(hasText(voiceSettings) and hasClickAction())
        compose.onNode(hasText(voiceSettings) and hasClickAction())
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .assertWidthIsAtLeast(160.dp)
        assertTextFits(voiceSettings)

        val resumeReading = string(R.string.resume_reading)
        grid.performScrollToNode(hasText(resumeReading) and hasClickAction())
        assertTextFits(resumeReading)
        compose.onNode(hasText(resumeReading) and hasClickAction())
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()
        compose.runOnIdle { assertEquals(entries.first(), opened) }

        val edition = entries[5]
        grid.performScrollToKey(edition.uriString)
        assertTextFits(edition.title)
        assertTextFits(edition.author)
        val chapter = string(R.string.chapter_abbr)
        val position = string(
            R.string.vault_position, edition.format.name, chapter, edition.lastSectionIndex + 1, edition.totalSections
        )
        assertTextFits(
            ApplicationProvider.getApplicationContext<Application>().resources
                .getQuantityString(R.plurals.position_with_saved, 1, position, 1)
        )
        deleteButtonFor(edition).assertIsDisplayed().assertHeightIsAtLeast(48.dp)
    }

    @Test
    fun gridKeepsTheVisibleBookAcrossResizeAndMirrorsColumnsInRtl() {
        var opened: LibraryEntry? = null
        showLibrary(direction = LayoutDirection.Rtl, onOpenEntry = { opened = it })
        val anchor = entries[4]
        val next = entries[5]
        compose.onNodeWithTag("library-grid").performScrollToKey(anchor.uriString)

        val anchorCard = compose.onNode(hasText(anchor.title) and hasClickAction())
        val nextCard = compose.onNode(hasText(next.title) and hasClickAction())
        val phoneTop = anchorCard.assertIsDisplayed().getUnclippedBoundsInRoot().top
        assertTrue(nextCard.getUnclippedBoundsInRoot().top > phoneTop)

        compose.runOnIdle { width.value = 600.dp to ReaderWindowWidth.Medium }
        val firstBounds = anchorCard.assertIsDisplayed().getUnclippedBoundsInRoot()
        val nextBounds = nextCard.assertIsDisplayed().getUnclippedBoundsInRoot()
        assertEquals(phoneTop, firstBounds.top)
        assertEquals(firstBounds.top, nextBounds.top)
        assertTrue(firstBounds.left > nextBounds.left)
        nextCard.performClick()
        compose.runOnIdle { assertEquals(next, opened) }

        compose.runOnIdle { width.value = 320.dp to ReaderWindowWidth.CompactSmall }
        assertEquals(phoneTop, anchorCard.assertIsDisplayed().getUnclippedBoundsInRoot().top)
    }

    @Test
    @Config(qualifiers = "en-rUS-w320dp-h320dp-port")
    fun removalActionsCanBeReachedAtDoubleFontSizeInAShortWindow() {
        var removed: LibraryEntry? = null
        showLibrary(fontScale = 2f, onDeleteEntry = { removed = it })
        val edition = entries[4]
        val grid = compose.onNodeWithTag("library-grid")
        grid.performScrollToKey(edition.uriString)

        val removeBook = deleteButtonFor(edition)
        removeBook.performScrollTo().assertHeightIsAtLeast(48.dp).performTouchInput { click() }

        compose.onNode(hasText(string(R.string.keep_book)) and hasClickAction())
            .performScrollTo()
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()
        compose.runOnIdle { assertEquals(null, removed) }

        removeBook.performScrollTo().performClick()
        compose.onNode(hasText(string(R.string.remove_edition)) and hasClickAction())
            .performScrollTo()
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()
        compose.runOnIdle { assertEquals(edition, removed) }
    }

    private fun deleteButtonFor(edition: LibraryEntry) = compose.onNode(
        hasContentDescription(string(R.string.remove_from_library)) and
            hasAnyAncestor(hasText(edition.title) and hasClickAction())
    )

    private fun assertTextFits(text: String) {
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNode(hasText(text), useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertTrue(layouts.isNotEmpty())
        for (layout in layouts) {
            assertFalse(
                "'$text' exceeds ${layout.layoutInput.constraints} with text size ${layout.size}, " +
                    "paragraph ${layout.multiParagraph.width}×${layout.multiParagraph.height} " +
                    "and ${layout.lineCount} lines",
                layout.hasVisualOverflow
            )
        }
    }

    private fun showLibrary(
        fontScale: Float = 1f,
        direction: LayoutDirection = LayoutDirection.Ltr,
        onOpenEntry: (LibraryEntry) -> Unit = {},
        onDeleteEntry: (LibraryEntry) -> Unit = {}
    ) {
        val preferences = ReaderPreferences()
        compose.setContent {
            PhononReaderTheme(preferences.theme) {
                val (widthDp, widthClass) = width.value
                CompositionLocalProvider(
                    LocalDensity provides Density(LocalDensity.current.density, fontScale),
                    LocalLayoutDirection provides direction,
                    LocalReaderWindowSize provides ReaderWindowSize(widthClass, WindowHeightSizeClass.COMPACT),
                    LocalSystemMotionScale provides 0f
                ) {
                    Box(Modifier.width(widthDp).fillMaxHeight()) {
                        LibraryScreen(
                            preferences = preferences,
                            recentEntries = entries,
                            serverState = ServerUiState(),
                            isLoadingDocument = false,
                            bannerMessage = null,
                            coverFileProvider = { null },
                            onOpenFilePicker = {},
                            onOpenQuickRead = {},
                            onOpenServerSettings = {},
                            onOpenEntry = onOpenEntry,
                            onDeleteEntry = onDeleteEntry,
                            onDismissBanner = {}
                        )
                    }
                }
            }
        }
    }

    private fun string(id: Int, vararg args: Any): String =
        ApplicationProvider.getApplicationContext<Application>().getString(id, *args)
}
