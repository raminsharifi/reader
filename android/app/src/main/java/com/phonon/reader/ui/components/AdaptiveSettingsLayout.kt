package com.phonon.reader.ui.components

import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.FlowRowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.phonon.reader.ui.motion.tactile3DPress

internal fun Modifier.settingsPress(
    enabled: Boolean = true,
    directionalTiltYDeg: Float = 0f,
    pressPitchXDeg: Float = 8f,
    pressedScale: Float = 0.94f,
    controlRole: Role = Role.Button,
    onClick: () -> Unit
): Modifier = this
    .semantics(mergeDescendants = true) {
        role = controlRole
        if (enabled) {
            onClick {
                onClick()
                true
            }
        } else {
            disabled()
        }
    }
    .onKeyEvent { event ->
        if (!enabled) return@onKeyEvent false
        when (event.key) {
            Key.Enter, Key.NumPadEnter, Key.DirectionCenter, Key.Spacebar -> {
                if (event.type == KeyEventType.KeyUp) onClick()
                true
            }
            else -> false
        }
    }
    .focusable(enabled)
    .tactile3DPress(
        enabled = enabled,
        directionalTiltYDeg = directionalTiltYDeg,
        pressPitchXDeg = pressPitchXDeg,
        pressedScale = pressedScale,
        onClick = onClick
    )

@Composable
internal fun AdaptiveSettingsActions(
    minInlineWidth: Dp,
    modifier: Modifier = Modifier,
    content: @Composable FlowRowScope.() -> Unit
) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            maxItemsInEachRow = if (maxWidth >= minInlineWidth * fontScale) 2 else 1,
            horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
            content = content
        )
    }
}

@Composable
internal fun AdaptiveSettingsDialog(
    onDismiss: () -> Unit,
    surface: Modifier,
    bodyPadding: Dp,
    content: @Composable ColumnScope.(Dp) -> Unit
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
    ) {
        BoxWithConstraints(
            modifier = Modifier.imePadding().safeDrawingPadding(),
            contentAlignment = Alignment.Center
        ) {
            val horizontalMargin = if (maxWidth < 360.dp) 12.dp else 20.dp
            val verticalMargin = if (maxHeight < 480.dp) 8.dp else 16.dp
            val availableBodyHeight = (maxHeight - (verticalMargin + bodyPadding) * 2).coerceAtLeast(0.dp)
            Column(
                modifier = Modifier
                    .padding(horizontal = horizontalMargin, vertical = verticalMargin)
                    .widthIn(max = 560.dp)
                    .fillMaxWidth()
                    .then(surface)
                    .verticalScroll(rememberScrollState())
                    .padding(bodyPadding),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                content(availableBodyHeight)
            }
        }
    }
}
