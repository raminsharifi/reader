package com.phonon.reader.ui

import android.app.Application
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.window.core.layout.WindowHeightSizeClass
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.components.ServerSettingsSheet
import com.phonon.reader.ui.screens.LibraryScreen
import com.phonon.reader.ui.screens.ReaderScreen
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.theme.PhononReaderTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32], application = Application::class, qualifiers = "en-rUS-w384dp-h800dp-port")
class ScreenInteractionTest {
    @get:Rule
    val compose = createComposeRule()

    private val preferences = ReaderPreferences(narrationProfile = NarrationProfile.STUDIO)

    @Test
    fun libraryOpenBookDispatchesFilePicker() {
        var filePickerRequests = 0
        showScreen {
            LibraryScreen(
                preferences = preferences,
                recentEntries = emptyList(),
                serverState = ServerUiState(),
                isLoadingDocument = false,
                bannerMessage = null,
                coverFileProvider = { null },
                onOpenFilePicker = { filePickerRequests++ },
                onOpenQuickRead = {},
                onOpenServerSettings = {},
                onOpenEntry = {},
                onDeleteEntry = {},
                onDismissBanner = {}
            )
        }

        compose.onNodeWithText("Open Book")
            .assertIsDisplayed()
            .performTouchInput { click() }

        compose.runOnIdle { assertEquals(1, filePickerRequests) }
    }

    @Test
    fun readerPlayButtonDispatchesPlaybackToggle() {
        val passage = "The lights of the harbour appeared at dusk."
        val document = ParsedDocument(
            metadata = DocumentMetadata("content://fixture/book", "Night Sky", DocumentFormat.EPUB),
            sections = listOf(
                DocumentSection(
                    index = 0,
                    title = "The Horizon",
                    paragraphs = listOf(ParagraphBlock(0, passage, chunkIndices = listOf(0))),
                    chunks = listOf(SpeechChunk(0, passage, paragraphIndex = 0))
                )
            )
        )
        var playbackToggles = 0
        showScreen {
            ReaderScreen(
                document = document,
                preferences = preferences,
                playbackState = PlaybackState(),
                bookmarks = emptyList(),
                pdfBitmap = null,
                pdfRenderFailed = false,
                isRunningOcr = false,
                bannerMessage = null,
                onBack = {},
                onTogglePlayPause = { playbackToggles++ },
                onPreviousSentence = {},
                onNextSentence = {},
                onPreviousSection = {},
                onNextSection = {},
                onSentenceClick = {},
                onToggleBookmark = {},
                onOpenToc = {},
                onOpenSearch = {},
                onOpenAppearance = {},
                onOpenSpeed = {},
                onOpenServerSettings = {},
                onSetPdfViewMode = {},
                onRunOcr = {},
                onDismissBanner = {}
            )
        }

        compose.onNodeWithContentDescription("Play")
            .assertIsDisplayed()
            .performTouchInput { click() }

        compose.runOnIdle { assertEquals(1, playbackToggles) }
    }

    @Test
    fun settingsSelectsInstalledBatteryVoice() {
        val selections = mutableListOf<Pair<NarrationProfile, String>>()
        showScreen {
            ServerSettingsSheet(
                preferences = preferences,
                serverState = ServerUiState(installedVoices = setOf("alba", "default")),
                onDismiss = {},
                onRefreshVpn = {},
                onTestAndListModels = {},
                onSelectModel = { _, _ -> },
                onSelectProfile = { profile, voice -> selections.add(profile to voice) },
                onFallback = {},
                onSelectVoice = {}
            )
        }

        compose.onNodeWithText("Local Battery Saver")
            .assertIsDisplayed()
            .performClick()

        compose.runOnIdle { assertEquals(listOf(NarrationProfile.BATTERY to "default"), selections) }
    }

    private fun showScreen(content: @Composable () -> Unit) {
        compose.setContent {
            PhononReaderTheme(preferences.theme) {
                CompositionLocalProvider(
                    LocalReaderWindowSize provides ReaderWindowSize(
                        ReaderWindowWidth.CompactMedium,
                        WindowHeightSizeClass.MEDIUM
                    ),
                    LocalSystemMotionScale provides 0f,
                    content = content
                )
            }
        }
    }
}
