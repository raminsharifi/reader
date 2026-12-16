package com.phonon.reader.ui

import android.Manifest
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.os.Build
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.DpRect
import androidx.compose.ui.unit.dp
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import com.phonon.reader.MainActivity
import com.phonon.reader.PhononReaderApp
import com.phonon.reader.R
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.ui.adaptive.ProvideReaderWindowSize
import com.phonon.reader.ui.components.QuickReadDialog
import com.phonon.reader.ui.components.ServerSettingsSheet
import com.phonon.reader.ui.screens.LibraryScreen
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.theme.PhononReaderTheme
import com.phonon.reader.ui.theme.ReaderPalettes
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.NumberFormat

class AdaptiveDeviceTest {
    @get:Rule
    val compose = createComposeRule()

    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val app get() = instrumentation.targetContext.applicationContext as PhononReaderApp

    @Before
    fun requireIsolatedLibrary() {
        // The regular debug test APK is also used for standalone voice smoke tests.
        assumeTrue("Run adaptive tests with -PisolatedDeviceTests=true", app.packageName == "com.phonon.reader.uitest")
    }

    @Test
    fun quickReadFieldsRemainUsableAboveRealKeyboard() {
        var submitted: Pair<String, String>? = null
        showSettings {
            QuickReadDialog(onConfirm = { title, body -> submitted = title to body }, onDismiss = {})
        }

        val title = compose.onNode(hasSetTextAction() and hasText(string(R.string.edition_title_optional)))
        assertFalse("IME should start hidden", title.isImeVisible())
        title.performScrollTo().performTouchInput { click() }
        title.waitForIme()
        title.assertIsFocused().assertAboveIme()
        title.performTextInput("Field Notes")
        title.performImeAction()

        val body = compose.onNode(hasSetTextAction() and hasText(string(R.string.composer_body_hint)))
        body.assertIsFocused().performTextInput("A short passage for the reader.")
        body.performScrollTo().assertAboveIme()

        val action = compose.onNode(hasClickAction() and hasText(string(R.string.open_in_spatial_reader)))
        action.performScrollTo().assertIsEnabled().assertTouchTarget().assertAboveIme()
        assertActionsDoNotOverlap(R.string.open_in_spatial_reader, R.string.cancel)
        body.assertIsFocused()
        action.performTouchInput { click() }
        compose.runOnIdle { assertEquals("Field Notes" to "A short passage for the reader.", submitted) }
    }

    @Test
    fun serverUrlAndModelActionRemainUsableAboveRealKeyboard() {
        var testedUrl: String? = null
        showSettings {
            ServerSettingsSheet(
                preferences = ReaderPreferences(),
                serverState = ServerUiState(),
                onDismiss = {},
                onRefreshVpn = {},
                onTestAndListModels = { testedUrl = it },
                onSelectModel = { _, _ -> },
                onSelectProfile = { _, _ -> },
                onFallback = {},
                onSelectVoice = {}
            )
        }

        val urlMatcher = hasSetTextAction() and hasText(string(R.string.tailscale_homelab_url))
        val actionMatcher = hasClickAction() and hasText(string(R.string.list_models))
        val settings = compose.onNode(hasScrollToIndexAction())
        settings.performScrollToNode(urlMatcher)
        val url = compose.onNode(urlMatcher)
        url.performTouchInput { click() }
        url.waitForIme()
        compose.waitUntil(5_000) { url.isDisplayed() }
        url.assertIsFocused().assertAboveIme().performTextInput("https://speech.example")

        settings.performScrollToNode(actionMatcher)
        val action = compose.onNode(actionMatcher).assertIsEnabled().assertTouchTarget().assertAboveIme()
        assertActionsDoNotOverlap(R.string.list_models, R.string.use_default)
        url.assertIsFocused()
        action.performTouchInput { click() }
        compose.runOnIdle { assertEquals("https://speech.example", testedUrl) }
    }

    @Test
    fun libraryProgressTracksSentenceSeekingAndNaturalCompletion() {
        val repository = app.libraryRepository
        val player = app.playbackController
        val originalPreferences = repository.getPreferences()
        val uri = "content://fixture/seven-chapters"
        val book = ParsedDocument(
            DocumentMetadata(uri, "Seven chapters", DocumentFormat.EPUB),
            List(7) { chapter ->
                DocumentSection(chapter, "Chapter ${chapter + 1}", chunks = List(if (chapter == 0) 4 else 1) {
                    SpeechChunk(it, "Chapter $chapter sentence $it.", it)
                })
            }
        )
        val percent = NumberFormat.getPercentInstance(app.resources.configuration.locales[0])
        fun checkDial(expected: Double) {
            val label = percent.format(expected)
            compose.onNodeWithTag("library-grid").performScrollToNode(hasText(label))
            compose.onNodeWithText(label).assertIsDisplayed()
            assertEquals(expected, repository.getEntry(uri)!!.readingProgress, 0.000001)
        }
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setHeader("Content-Type", "audio/wav").setBody(Buffer().write(silentWav(1))))
            server.start(InetAddress.getByName("127.0.0.1"), 0)
            try {
                val preferences = repository.updatePreferences {
                    ReaderPreferences(
                        speechBackendUrl = "http://127.0.0.1:${server.port}",
                        narrationProfile = NarrationProfile.HOMELAB
                    )
                }
                repository.upsertDocument(book)
                compose.runOnIdle { player.bindDocument(book, 0, 0) }
                compose.setContent {
                    ProvideReaderWindowSize {
                        CompositionLocalProvider(LocalSystemMotionScale provides 0f) {
                            PhononReaderTheme(preferences.theme) {
                                LibraryScreen(
                                    preferences, repository.recent.collectAsState().value, ServerUiState(),
                                    isLoadingDocument = false, bannerMessage = null, coverFileProvider = { null },
                                    onOpenFilePicker = {}, onOpenQuickRead = {}, onOpenServerSettings = {},
                                    onOpenEntry = {}, onDeleteEntry = {}, onDismissBanner = {}
                                )
                            }
                        }
                    }
                }
                checkDial(0.0)
                compose.runOnIdle { player.nextSentence() }
                checkDial(0.1)
                compose.runOnIdle { player.nextSection() }
                checkDial(0.4)
                compose.runOnIdle { player.previousSentence() }
                checkDial(0.3)
                assertEquals(0.3, repository.upsertDocument(book).readingProgress, 0.000001)
                compose.runOnIdle { player.setPosition(6, 0) }
                checkDial(0.9)
                compose.runOnIdle { player.playFrom(6, 0) }
                compose.waitUntil(10_000) { repository.getEntry(uri)?.readingProgress == 1.0 }
                checkDial(1.0)
                assertEquals(1.0, repository.upsertDocument(book).readingProgress, 0.0)
                compose.runOnIdle { player.setPosition(0, 0) }
                checkDial(0.0)
            } finally {
                compose.runOnIdle { player.unbindDocument() }
                repository.removeEntry(uri)
                repository.updatePreferences { originalPreferences }
            }
        }
    }

    @Test
    fun activityRecreationAndRotationRetainSelectedSentenceAndPlayback() {
        if (Build.VERSION.SDK_INT >= 33) {
            instrumentation.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.POST_NOTIFICATIONS)
        }
        val first = "The sun rose over a quiet lake."
        val selected = "A small boat crossed the water."
        val passage = "$first $selected"
        val paragraphs = List(22) { "Field note ${it + 1} records the plants along the shore." }
        val intent = Intent(app, MainActivity::class.java).apply {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "Lakeside field notes")
            putExtra(Intent.EXTRA_TEXT, (listOf(passage) + paragraphs).joinToString("\n\n"))
        }
        val repository = app.libraryRepository
        val originalPreferences = repository.getPreferences()
        val introWav = silentWav(2)
        val silentWav = silentWav()
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse =
                    if (request.path == "/v1/audio/speech") {
                        // Prefetch can arrive before the current sentence.
                        val audio = if (request.body.clone().readUtf8().contains(first)) introWav else silentWav
                        MockResponse().setHeader("Content-Type", "audio/wav").setBody(Buffer().write(audio))
                    } else {
                        MockResponse().setResponseCode(404)
                    }
            }
            server.start(InetAddress.getByName("127.0.0.1"), 0)
            repository.updatePreferences {
                ReaderPreferences(
                    speechBackendUrl = "http://127.0.0.1:${server.port}",
                    narrationProfile = NarrationProfile.HOMELAB
                )
            }
            try {
                ActivityScenario.launch<MainActivity>(intent).use { scenario ->
                    try {
                        verifyReadingStateAcrossConfiguration(scenario, selected, paragraphs[6])
                    } finally {
                        compose.mainClock.autoAdvance = true
                        scenario.onActivity {
                            it.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                            app.playbackController.unbindDocument()
                        }
                    }
                }
            } finally {
                repository.updatePreferences { originalPreferences }
            }
        }
    }

    private fun verifyReadingStateAcrossConfiguration(
        scenario: ActivityScenario<MainActivity>,
        selected: String,
        scrolledText: String
    ) {
        val nextLabel = string(R.string.next_sentence)
        val next = compose.onNodeWithContentDescription(nextLabel)
        val play = compose.onNodeWithContentDescription(string(R.string.action_play))
        next.assertTouchTarget()
        play.assertTouchTarget()
        val previous = compose.onNodeWithContentDescription(string(R.string.previous_sentence))
        previous.assertTouchTarget()
        val transport = listOf(previous, play, next).map { it.getUnclippedBoundsInRoot() }
        assertTrue("Transport targets must not overlap", transport.zipWithNext().all { (left, right) ->
            left.right <= right.left || left.bottom <= right.top
        })
        next.performTouchInput { click() }

        val pause = compose.onNodeWithContentDescription(string(R.string.action_pause))
        fun assertReadingState(playing: Boolean) {
            (if (playing) pause else play).assertIsDisplayed()
            val current = app.playbackController.state.value
            assertEquals(0, current.sectionIndex)
            assertEquals(1, current.chunkIndex)
            assertEquals(playing, current.isPlaying)
            assertFalse(current.isBuffering)
            assertEquals(null, current.errorMessage)
        }

        fun assertHighlight() {
            val textNode = compose.onNode(hasText(selected, substring = true), useUnmergedTree = true)
            val text = textNode.assertIsDisplayed().fetchSemanticsNode().config[SemanticsProperties.Text].single()
            val highlight = ReaderPalettes.forId(app.libraryRepository.getPreferences().theme).highlightFg
            assertTrue("Expected active styling for $selected in ${text.text}", text.getLinkAnnotations(0, text.length).any { link ->
                val color = (link.item as? LinkAnnotation.Clickable)?.styles?.style?.color
                color == highlight && text.text.substring(link.start, link.end).trim() == selected
            })
        }

        assertReadingState(playing = false)
        assertHighlight()
        previous.performTouchInput { click() }
        compose.runOnIdle { assertEquals(0, app.playbackController.state.value.chunkIndex) }
        // Speaking intentionally runs the shader clock continuously. Step it at each assertion.
        compose.mainClock.autoAdvance = false
        play.performTouchInput { click() }
        compose.waitUntil(6_000) {
            app.playbackController.state.value.let { it.chunkIndex == 0 && it.isPlaying && !it.isBuffering }
        }
        compose.mainClock.advanceTimeBy(500)
        // Let the first WAV finish naturally. No seek or button press moves the highlight.
        compose.waitUntil(10_000) {
            app.playbackController.state.value.let { it.chunkIndex == 1 && it.isPlaying && !it.isBuffering }
        }
        compose.mainClock.advanceTimeBy(500)
        assertReadingState(playing = true)
        assertHighlight()
        val minimize = compose.onNodeWithContentDescription(string(R.string.reader_minimize_playback))
        val expand = compose.onNodeWithContentDescription(string(R.string.reader_expand_playback))
        val canMinimize = minimize.isDisplayed()
        if (canMinimize) {
            minimize.assertTouchTarget().performTouchInput { click() }
            compose.mainClock.advanceTimeBy(500)
            expand.assertTouchTarget()
            assertReadingState(playing = true)
            assertHighlight()
        }
        scenario.recreate()
        compose.mainClock.advanceTimeBy(500)
        assertReadingState(playing = true)
        assertHighlight()
        if (canMinimize) {
            expand.assertTouchTarget().performTouchInput { click() }
            compose.mainClock.advanceTimeBy(500)
            minimize.assertTouchTarget()
            assertReadingState(playing = true)
            assertHighlight()
        }
        var originalOrientation = Configuration.ORIENTATION_UNDEFINED
        scenario.onActivity { activity ->
            originalOrientation = activity.resources.configuration.orientation
            activity.requestedOrientation = if (originalOrientation == Configuration.ORIENTATION_PORTRAIT) {
                ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            } else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
        compose.waitUntil(10_000) {
            var changed = false
            scenario.onActivity { changed = it.resources.configuration.orientation != originalOrientation }
            changed
        }
        compose.mainClock.advanceTimeBy(500)
        assertReadingState(playing = true)
        assertHighlight()
        pause.performTouchInput { click() }
        compose.mainClock.autoAdvance = true
        assertReadingState(playing = false)
        // Expanded windows also have a scrollable chapter list.
        compose.onNode(
            hasScrollAction() and hasScrollToIndexAction() and hasAnyDescendant(hasText(selected, substring = true))
        ).performScrollToIndex(8)
        val scrolledParagraph = compose.onNodeWithText(scrolledText, substring = true)
        val scrolledTop = scrolledParagraph.assertIsDisplayed().getUnclippedBoundsInRoot().top
        scenario.recreate()
        assertReadingState(playing = false)
        assertEquals(scrolledTop, scrolledParagraph.assertIsDisplayed().getUnclippedBoundsInRoot().top)
    }

    private fun silentWav(seconds: Int = 45): ByteArray {
        val sampleRate = 24_000
        val pcmBytes = seconds * sampleRate * 2
        return ByteBuffer.allocate(44 + pcmBytes).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray(Charsets.US_ASCII))
            putInt(36 + pcmBytes)
            put("WAVEfmt ".toByteArray(Charsets.US_ASCII))
            putInt(16)
            putShort(1) // PCM
            putShort(1) // mono
            putInt(sampleRate)
            putInt(sampleRate * 2)
            putShort(2)
            putShort(16)
            put("data".toByteArray(Charsets.US_ASCII))
            putInt(pcmBytes)
        }.array()
    }

    private fun assertActionsDoNotOverlap(primary: Int, secondary: Int) {
        val primaryBounds = actionLabelBounds(primary, requireVisible = true)
        val secondaryBounds = actionLabelBounds(secondary, requireVisible = false)
        assertTrue(
            "Action labels intersect: $primaryBounds and $secondaryBounds",
            primaryBounds.right <= secondaryBounds.left || secondaryBounds.right <= primaryBounds.left ||
                primaryBounds.bottom <= secondaryBounds.top || secondaryBounds.bottom <= primaryBounds.top
        )
    }

    private fun actionLabelBounds(label: Int, requireVisible: Boolean): DpRect {
        val layouts = mutableListOf<TextLayoutResult>()
        val node = compose.onNode(hasText(string(label)), useUnmergedTree = true)
        if (requireVisible) node.assertEntirelyVisible()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertTrue("Missing text layout for ${string(label)}", layouts.isNotEmpty())
        for (layout in layouts) {
            // Android 17 can report the full paragraph constraint as width even when the label uses less.
            // Check the measured lines and visible text against the actual node instead.
            val lastLine = layout.lineCount - 1
            assertFalse("Clipped height for ${string(label)}", layout.didOverflowHeight)
            assertEquals(layout.layoutInput.text.text.trimEnd().length, layout.getLineEnd(lastLine, visibleEnd = true))
            for (line in 0..lastLine) {
                assertFalse("Ellipsized label ${string(label)}", layout.isLineEllipsized(line))
                val width = layout.getLineRight(line) - layout.getLineLeft(line)
                assertTrue("Line $line for ${string(label)} draws $width px within ${layout.size.width} px",
                    width <= layout.size.width + 1f)
            }
        }
        return node.getUnclippedBoundsInRoot()
    }

    private fun SemanticsNodeInteraction.assertTouchTarget() =
        assertEntirelyVisible().assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp)

    private fun SemanticsNodeInteraction.assertEntirelyVisible(): SemanticsNodeInteraction {
        assertIsDisplayed()
        val unclipped = getUnclippedBoundsInRoot()
        val clipped = fetchSemanticsNode().boundsInRoot
        // The API for unclipped bounds returns dp, while the semantics node reports actual px.
        with(compose.density) {
            assertEquals("Clipped width for $unclipped", (unclipped.right - unclipped.left).toPx(), clipped.width, 2f)
            assertEquals("Clipped height for $unclipped", (unclipped.bottom - unclipped.top).toPx(), clipped.height, 2f)
        }
        return this
    }

    private fun SemanticsNodeInteraction.waitForIme() = compose.waitUntil(8_000) { isImeVisible() }

    private fun SemanticsNodeInteraction.isImeVisible(): Boolean {
        val view = (fetchSemanticsNode().root as ViewRootForTest).view
        return compose.runOnIdle {
            ViewCompat.getRootWindowInsets(view)?.isVisible(WindowInsetsCompat.Type.ime()) == true
        }
    }

    private fun SemanticsNodeInteraction.assertAboveIme(): SemanticsNodeInteraction {
        assertEntirelyVisible()
        val node = fetchSemanticsNode()
        val view = (node.root as ViewRootForTest).view
        val bounds = node.boundsInWindow
        compose.runOnIdle {
            val insets = checkNotNull(ViewCompat.getRootWindowInsets(view))
            val ime = WindowInsetsCompat.Type.ime()
            assertTrue("The focused window must have a visible system IME", insets.isVisible(ime))
            val imeTop = view.rootView.height - insets.getInsets(ime).bottom
            assertTrue("Node bottom ${bounds.bottom} crosses IME top $imeTop", bounds.bottom <= imeTop + 2)
        }
        return this
    }

    private fun showSettings(content: @Composable () -> Unit) {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(
                LocalDensity provides Density(density.density, 1.5f),
                LocalSystemMotionScale provides 0f
            ) {
                PhononReaderTheme(ReaderThemeId.DARK, content = content)
            }
        }
    }

    private fun string(id: Int) = app.getString(id)
}
