package com.phonon.reader.ui.adaptive

import androidx.compose.material3.adaptive.ExperimentalMaterial3AdaptiveApi
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.material3.adaptive.currentWindowDpSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.compositionLocalOf
import androidx.window.core.layout.WindowHeightSizeClass
import androidx.window.core.layout.WindowSizeClass
import androidx.window.core.layout.WindowWidthSizeClass

enum class ReaderWindowWidth {
    CompactSmall,  // Below 360 dp
    CompactMedium, // 360 to below 412 dp
    CompactLarge,  // 412 to below 600 dp
    Medium,        // 600 to below 840 dp
    Expanded       // 840 dp and above
}

@Immutable
data class ReaderWindowSize(
    val width: ReaderWindowWidth,
    val height: WindowHeightSizeClass
)

val LocalReaderWindowSize = compositionLocalOf<ReaderWindowSize> {
    error("ReaderWindowSize has no provider")
}

@OptIn(ExperimentalMaterial3AdaptiveApi::class)
@Composable
fun ProvideReaderWindowSize(content: @Composable () -> Unit) {
    val windowSizeClass = currentWindowAdaptiveInfo().windowSizeClass
    // Material groups all widths below 600 dp into one class. Use its dp measurement
    // to distinguish the three Reader compact widths.
    val widthDp = currentWindowDpSize().width.value
    val windowSize = resolveReaderWindowSize(windowSizeClass, widthDp)
    CompositionLocalProvider(LocalReaderWindowSize provides windowSize, content = content)
}

internal fun resolveReaderWindowSize(windowSizeClass: WindowSizeClass, widthDp: Float): ReaderWindowSize {
    val width = when (windowSizeClass.windowWidthSizeClass) {
        WindowWidthSizeClass.EXPANDED -> ReaderWindowWidth.Expanded
        WindowWidthSizeClass.MEDIUM -> ReaderWindowWidth.Medium
        else -> when {
            widthDp < 360f -> ReaderWindowWidth.CompactSmall
            widthDp < 412f -> ReaderWindowWidth.CompactMedium
            else -> ReaderWindowWidth.CompactLarge
        }
    }
    return ReaderWindowSize(width, windowSizeClass.windowHeightSizeClass)
}
