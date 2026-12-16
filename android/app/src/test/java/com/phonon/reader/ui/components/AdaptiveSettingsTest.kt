package com.phonon.reader.ui.components

import android.app.Application
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import com.phonon.reader.R
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.theme.PhononReaderTheme
import com.phonon.reader.ui.theme.ReaderPalettes
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29], application = Application::class, qualifiers = "en-rUS-w320dp-h320dp-port")
class AdaptiveSettingsTest {
    @get:Rule
    val compose = createComposeRule()

    @Test
    fun quickReadFieldsAndLaunchAreReachableAtDoubleFontSize() {
        var submitted: Pair<String, String>? = null
        showSettings {
            QuickReadDialog(
                onConfirm = { title, text -> submitted = title to text },
                onDismiss = {}
            )
        }

        val titleField = compose.onNode(hasSetTextAction() and hasText(string(R.string.edition_title_optional)))
        titleField
            .performScrollTo()
            .assertIsDisplayed()
            .performTextInput("Test title")
        titleField.performImeAction()
        compose.onNode(hasSetTextAction() and hasText(string(R.string.composer_body_hint)))
            .performScrollTo()
            .assertIsDisplayed()
            .assertIsFocused()
            .performTextInput("A short passage.")

        compose.onNodeWithText(string(R.string.open_in_spatial_reader))
            .performScrollTo()
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()
        compose.runOnIdle { assertEquals("Test title" to "A short passage.", submitted) }
    }

    @Test
    fun paletteSelectionAndDoneAreReachableAtDoubleFontSize() {
        var selected: ReaderThemeId? = null
        var dismissals = 0
        showSettings {
            Spatial3DPaletteStudioModal(
                selectedTheme = ReaderThemeId.DARK,
                onSelectTheme = { selected = it },
                onDismiss = { dismissals++ }
            )
        }

        val lastPalette = ReaderPalettes.all.last()
        compose.onNode(hasText(string(lastPalette.label)) and hasClickAction())
            .performScrollTo()
            .assertIsDisplayed()
            .performClick()
        compose.onNodeWithText(string(R.string.keep_palette, string(ReaderPalettes.Dark.label)))
            .performScrollTo()
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()

        compose.runOnIdle {
            assertEquals(lastPalette.id, selected)
            assertEquals(1, dismissals)
        }
    }

    @Test
    fun serverUrlAndModelActionAreReachableAtDoubleFontSize() {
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

        val urlField = hasSetTextAction() and hasText(string(R.string.tailscale_homelab_url))
        val listModels = string(R.string.list_models)
        val serverSettings = compose.onNode(hasScrollToIndexAction())
        serverSettings.performScrollToNode(urlField)
        compose.onNode(urlField).assertIsDisplayed().performTextInput("https://speech.example")

        serverSettings.performScrollToNode(hasText(listModels))
        compose.onNodeWithText(listModels)
            .assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)
            .performClick()

        compose.runOnIdle { assertEquals("https://speech.example", testedUrl) }
    }

    private fun showSettings(content: @Composable () -> Unit) {
        RuntimeEnvironment.setFontScale(2f)
        compose.setContent {
            PhononReaderTheme(ReaderThemeId.DARK) {
                CompositionLocalProvider(
                    LocalSystemMotionScale provides 0f,
                    content = content
                )
            }
        }
    }

    private fun string(id: Int, vararg args: Any): String =
        ApplicationProvider.getApplicationContext<Application>().getString(id, *args)
}
