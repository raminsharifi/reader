package com.phonon.reader.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.phonon.reader.R
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.ExportUiState
import com.phonon.reader.ui.components.AdaptiveSettingsActions
import com.phonon.reader.ui.components.AdaptiveSettingsDialog
import com.phonon.reader.ui.motion.SpatialParallaxState
import com.phonon.reader.ui.motion.tactile3DPress
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.SpeechProsodyEnvelope
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.theme.LocalReaderPalette
import kotlin.math.roundToInt

@Composable
internal fun PlaybackPanelToggle(minimized: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = Modifier.size(48.dp)) {
        Icon(
            if (minimized) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
            contentDescription = stringResource(
                if (minimized) R.string.reader_expand_playback else R.string.reader_minimize_playback
            ),
            tint = LocalReaderPalette.current.playbackAccent,
            modifier = Modifier.size(28.dp)
        )
    }
}

@Composable
internal fun CompactTransportDock(
    onExpand: (() -> Unit)?,
    section: DocumentSection,
    preferences: ReaderPreferences,
    playbackState: PlaybackState,
    exportState: ExportUiState,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    onTogglePlayPause: () -> Unit,
    onPreviousSentence: () -> Unit,
    onNextSentence: () -> Unit,
    onPreviousSection: () -> Unit,
    onNextSection: () -> Unit,
    onScrubChunk: (Int) -> Unit,
    onOpenToc: () -> Unit,
    onOpenBookmarks: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenPaletteStudio: () -> Unit,
    onOpenSpeed: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onRequestExportWav: () -> Unit
) {
    val palette = LocalReaderPalette.current
    var showMenu by remember { mutableStateOf(false) }
    var showSentencePicker by remember(section.index) { mutableStateOf(false) }
    val wavLabel = if (exportState.isExporting && exportState.total > 0) {
        stringResource(R.string.wav_progress, exportState.done * 100 / exportState.total)
    } else {
        stringResource(R.string.wav_export)
    }

    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp),
        shape = RoundedCornerShape(24.dp),
        color = palette.readerBg,
        border = BorderStroke(1.dp, palette.glassBorder)
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .background(palette.glassSurface)
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 24.dp,
                    timeProvider = shaderClock::timeSeconds,
                    tiltXProvider = parallaxState::tiltX,
                    tiltYProvider = parallaxState::tiltY
                )
        ) {
            val showChapterButtons = maxWidth >= (if (onExpand == null) 288.dp else 336.dp)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically
            ) {
                DockTransportButtons(
                    playbackState = playbackState,
                    shaderClock = shaderClock,
                    prosodyEnvelope = prosodyEnvelope,
                    reducedMotion = reducedMotion,
                    onTogglePlayPause = onTogglePlayPause,
                    onPreviousSentence = onPreviousSentence,
                    onNextSentence = onNextSentence,
                    onPreviousSection = onPreviousSection,
                    onNextSection = onNextSection,
                    compact = true,
                    showChapterButtons = showChapterButtons
                )
                Box {
                    IconButton(onClick = { showMenu = true }, modifier = Modifier.size(48.dp)) {
                        Icon(
                            Icons.Rounded.MoreVert,
                            contentDescription = stringResource(R.string.reader_more_controls),
                            tint = palette.text
                        )
                    }
                    DropdownMenu(
                        expanded = showMenu,
                        onDismissRequest = { showMenu = false },
                        containerColor = palette.surface,
                    ) {
                        val actions = buildList {
                            if (!showChapterButtons) {
                                add(R.string.previous_chapter to onPreviousSection)
                                add(R.string.next_chapter to onNextSection)
                            }
                            if (section.chunks.size > 1) {
                                add(R.string.reader_go_to_sentence to { showSentencePicker = true })
                            }
                            add(R.string.toc to onOpenToc)
                            add(R.string.bookmarks to onOpenBookmarks)
                            add(R.string.action_search to onOpenSearch)
                            add(R.string.appearance_tools to onOpenAppearance)
                            add(R.string.reader_palette_studio to onOpenPaletteStudio)
                            add(R.string.voice to onOpenServerSettings)
                        }
                        actions.forEach { (label, action) ->
                            DropdownMenuItem(
                                text = { Text(stringResource(label), color = palette.text) },
                                onClick = {
                                    showMenu = false
                                    action()
                                }
                            )
                        }
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.speed_dial), color = palette.text) },
                            trailingIcon = {
                                Text(stringResource(R.string.speed_multiplier, preferences.speed), color = palette.textMuted)
                            },
                            onClick = {
                                showMenu = false
                                onOpenSpeed()
                            }
                        )
                        DropdownMenuItem(
                            text = { Text(wavLabel, color = palette.text) },
                            onClick = {
                                showMenu = false
                                onRequestExportWav()
                            }
                        )
                    }
                }
                if (onExpand != null) PlaybackPanelToggle(minimized = true, onClick = onExpand)
            }
        }
    }

    if (showSentencePicker && section.chunks.size > 1) {
        val lastIndex = section.chunks.lastIndex
        var target by remember(section.index, lastIndex) {
            mutableIntStateOf(playbackState.chunkIndex.coerceIn(0, lastIndex))
        }
        AdaptiveSettingsDialog(
            onDismiss = { showSentencePicker = false },
            surface = Modifier.background(palette.surface, RoundedCornerShape(24.dp)),
            bodyPadding = 20.dp
        ) {
            Text(stringResource(R.string.scrub_sentence, target + 1, section.chunks.size), color = palette.text)
            Slider(
                value = target.toFloat(),
                onValueChange = { target = it.roundToInt() },
                valueRange = 0f..lastIndex.toFloat()
            )
            AdaptiveSettingsActions(minInlineWidth = 280.dp) {
                TextButton(onClick = { showSentencePicker = false }) { Text(stringResource(R.string.cancel)) }
                TextButton(onClick = {
                    showSentencePicker = false
                    onScrubChunk(target)
                }) { Text(stringResource(R.string.reader_go_to_sentence)) }
            }
        }
    }
}

internal fun Modifier.readerControlPress(
    directionalTiltYDeg: Float = 0f,
    pressPitchXDeg: Float = 8f,
    pressedScale: Float = 0.94f,
    onClick: () -> Unit
): Modifier = this
    .onKeyEvent { event ->
        when (event.key) {
            Key.Enter, Key.NumPadEnter, Key.Spacebar, Key.DirectionCenter -> {
                if (event.type == KeyEventType.KeyUp) onClick()
                true
            }
            else -> false
        }
    }
    .focusable()
    .semantics(mergeDescendants = true) {
        role = Role.Button
        onClick {
            onClick()
            true
        }
    }
    .tactile3DPress(
        directionalTiltYDeg = directionalTiltYDeg,
        pressPitchXDeg = pressPitchXDeg,
        pressedScale = pressedScale,
        onClick = onClick
    )
