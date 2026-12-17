package com.phonon.reader.visual

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.tooling.preview.Preview
import androidx.window.core.layout.WindowSizeClass
import com.android.tools.screenshot.PreviewTest
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.resolveReaderWindowSize
import com.phonon.reader.ui.components.ServerSettingsSheet
import com.phonon.reader.ui.screens.LibraryScreen
import com.phonon.reader.ui.screens.ReaderScreen
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.ui.theme.LocalReaderPalette
import com.phonon.reader.ui.theme.PhononReaderTheme

@PreviewTest
@PhononAdaptivePreviews
@Composable
fun LibraryPreview() = LibraryFixture(PhononVisualFixtures.preferences.theme)

@PreviewTest
@Preview(name = "Warm Editorial", widthDp = 412, heightDp = 850)
@Composable
fun EditorialLibraryPreview() = LibraryFixture(ReaderThemeId.LIGHT)

@Composable
private fun LibraryFixture(theme: ReaderThemeId) = VisualFixture(theme) {
    LibraryScreen(
        preferences = PhononVisualFixtures.preferences.copy(theme = theme),
        recentEntries = PhononVisualFixtures.edition().library,
        serverState = PhononVisualFixtures.server,
        isLoadingDocument = false,
        bannerMessage = null,
        coverFileProvider = { null },
        onOpenFilePicker = {},
        onOpenQuickRead = {},
        onOpenServerSettings = {},
        onOpenEntry = {},
        onDeleteEntry = {},
        onDismissBanner = {}
    )
}

@PreviewTest
@PhononAdaptivePreviews
@Composable
fun ReaderPreview() = ReaderFixture(minimized = false)

@PreviewTest
@Preview(name = "412dp playing", widthDp = 412, heightDp = 800)
@Composable
fun MinimizedReaderPreview() = ReaderFixture(minimized = true)

@PreviewTest
@Preview(name = "Warm Editorial", widthDp = 412, heightDp = 850)
@Composable
fun EditorialReaderPreview() = ReaderFixture(minimized = true, theme = ReaderThemeId.LIGHT)

@Composable
private fun ReaderFixture(
    minimized: Boolean,
    theme: ReaderThemeId = PhononVisualFixtures.preferences.theme
) = VisualFixture(theme) {
    val edition = PhononVisualFixtures.edition()
    ReaderScreen(
        document = edition.document,
        preferences = PhononVisualFixtures.preferences.copy(playbackPanelMinimized = minimized, theme = theme),
        playbackState = PhononVisualFixtures.playback.copy(isPlaying = minimized),
        bookmarks = edition.bookmarks,
        pdfBitmap = null,
        pdfRenderFailed = false,
        isRunningOcr = false,
        bannerMessage = null,
        onBack = {},
        onTogglePlayPause = {},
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

@PreviewTest
@PhononAdaptivePreviews
@Composable
fun SettingsPreview() = SettingsFixture(PhononVisualFixtures.preferences.theme)

@PreviewTest
@Preview(name = "Warm Editorial", widthDp = 412, heightDp = 850)
@Composable
fun EditorialSettingsPreview() = SettingsFixture(ReaderThemeId.LIGHT)

@Composable
private fun SettingsFixture(theme: ReaderThemeId) = VisualFixture(theme) {
    ServerSettingsSheet(
        preferences = PhononVisualFixtures.preferences.copy(theme = theme),
        serverState = PhononVisualFixtures.server,
        onDismiss = {},
        onRefreshVpn = {},
        onTestAndListModels = {},
        onSelectModel = { _, _ -> },
        onSelectProfile = { _, _ -> },
        onFallback = {},
        onSelectVoice = {}
    )
}

@Composable
private fun VisualFixture(theme: ReaderThemeId = PhononVisualFixtures.preferences.theme, content: @Composable () -> Unit) {
    PhononReaderTheme(theme) {
        BoxWithConstraints(Modifier.fillMaxSize().background(LocalReaderPalette.current.bg)) {
            val width = maxWidth.value
            val height = maxHeight.value
            val windowSize = resolveReaderWindowSize(WindowSizeClass.compute(width, height), width)
            val context = LocalContext.current
            val language = LocalConfiguration.current.locales[0].language
            val previewContext = remember(context, language) {
                if (language == "de") GermanPreviewContext(context) else context
            }
            // Suspends the shader clocks and parallax and skips entrance motion.
            CompositionLocalProvider(
                LocalContext provides previewContext,
                LocalReaderWindowSize provides windowSize,
                LocalSystemMotionScale provides 0f,
                content = content
            )
        }
    }
}
