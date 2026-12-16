package com.phonon.reader.ui.screens

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.phonon.reader.model.DocumentSection

internal fun DocumentSection.hasOcrHeader(isPdf: Boolean): Boolean =
    isPdf && (needsOcr || chunks.isEmpty())

@Composable
internal fun rememberReaderTextListState(
    section: DocumentSection,
    activeChunkIndex: Int,
    isPdf: Boolean,
    showText: Boolean,
    reducedMotion: Boolean
): LazyListState {
    val paragraphIndex = section.chunks.getOrNull(activeChunkIndex)?.paragraphIndex ?: 0
    val itemIndex = paragraphIndex + if (section.hasOcrHeader(isPdf)) 2 else 1
    // Resume directly at the active paragraph before the first frame; the saver's
    // exact scroll offset still takes precedence after activity recreation.
    val listState = rememberLazyListState(
        initialFirstVisibleItemIndex = if (activeChunkIndex > 0 && paragraphIndex in section.paragraphs.indices) itemIndex else 0
    )
    val followTarget = "${section.index}:$itemIndex"
    var lastFollowedTarget by rememberSaveable { mutableStateOf<String?>(null) }

    LaunchedEffect(showText, followTarget, paragraphIndex in section.paragraphs.indices) {
        // The LazyListState saver restores the reader's own scroll position. Follow playback
        // again only after its target changes, including changes while the PDF text is hidden.
        if (showText && paragraphIndex in section.paragraphs.indices && lastFollowedTarget != followTarget) {
            lastFollowedTarget = followTarget
            if (reducedMotion) {
                listState.scrollToItem(itemIndex)
            } else {
                listState.animateScrollToItem(itemIndex)
            }
        }
    }
    return listState
}
