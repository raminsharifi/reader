package com.phonon.reader.ui.screens

import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import com.phonon.reader.model.DocumentSection
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first

internal data class SentenceBounds(val top: Float, val bottom: Float) {
    val height get() = bottom - top
    val center get() = (top + bottom) / 2f
}

internal fun DocumentSection.hasOcrHeader(isPdf: Boolean): Boolean =
    isPdf && (needsOcr || chunks.isEmpty())

@Composable
internal fun rememberReaderTextListState(
    section: DocumentSection,
    activeChunkIndex: Int,
    isPdf: Boolean,
    showText: Boolean,
    reducedMotion: Boolean,
    sentenceBounds: State<SentenceBounds?>? = null
): LazyListState {
    val paragraphIndex = section.chunks.getOrNull(activeChunkIndex)?.paragraphIndex ?: 0
    val itemIndex = paragraphIndex + if (section.hasOcrHeader(isPdf)) 2 else 1
    // Resume directly at the active paragraph before the first frame; the saver's
    // exact scroll offset still takes precedence after activity recreation.
    val listState = rememberLazyListState(
        initialFirstVisibleItemIndex = if (activeChunkIndex > 0 && paragraphIndex in section.paragraphs.indices) itemIndex else 0
    )
    val paragraphTarget = "${section.index}:$itemIndex"
    val followTarget = "$paragraphTarget:$activeChunkIndex"
    var lastFollowedTarget by rememberSaveable { mutableStateOf<String?>(null) }

    LaunchedEffect(showText, followTarget, paragraphIndex in section.paragraphs.indices) {
        // Preserve the user's own scroll offset through recreation, resizing and dock changes.
        if (!showText || paragraphIndex !in section.paragraphs.indices || lastFollowedTarget == followTarget) {
            return@LaunchedEffect
        }
        val sameParagraph = lastFollowedTarget?.substringBeforeLast(':') == paragraphTarget
        lastFollowedTarget = followTarget
        if (!sameParagraph || listState.layoutInfo.visibleItemsInfo.none { it.index == itemIndex }) {
            if (reducedMotion) listState.scrollToItem(itemIndex) else listState.animateScrollToItem(itemIndex)
        }

        // A paragraph may span several screens. Follow only the new sentence, once,
        // and let a manual drag or a new playback target cancel this scroll.
        if (sentenceBounds == null) return@LaunchedEffect
        val bounds = snapshotFlow { sentenceBounds.value }.filterNotNull().first()
        val layout = listState.layoutInfo
        val item = layout.visibleItemsInfo.firstOrNull { it.index == itemIndex } ?: return@LaunchedEffect
        val top = item.offset + bounds.top
        val bottom = item.offset + bounds.bottom
        val visibleEnd = layout.viewportEndOffset - layout.afterContentPadding
        val delta = when {
            top < 0 || bounds.height > visibleEnd -> top
            bottom > visibleEnd -> bottom - visibleEnd
            else -> return@LaunchedEffect
        }
        if (reducedMotion) listState.scrollBy(delta) else listState.animateScrollBy(delta)
    }
    return listState
}
