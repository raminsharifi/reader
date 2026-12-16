package com.phonon.reader.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.R
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.TocEntry
import com.phonon.reader.ui.theme.LocalReaderPalette

internal enum class ReaderNavigationTab { Contents, Bookmarks }

@Composable
internal fun ReaderPaneLayout(
    navigationPane: @Composable () -> Unit,
    header: @Composable () -> Unit,
    dock: @Composable () -> Unit,
    content: @Composable (top: Dp, bottom: Dp) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxSize()
            .background(LocalReaderPalette.current.readerBg)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
    ) {
        // Measure the chrome in the same layout pass as the reading surface. A
        // one-frame delay here can hide the active line when the dock reflows.
        Scaffold(
            modifier = Modifier.weight(1f).fillMaxHeight().statusBarsPadding().navigationBarsPadding(),
            contentWindowInsets = WindowInsets(0, 0, 0, 0),
            containerColor = LocalReaderPalette.current.readerBg,
            topBar = { Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) { header() } },
            bottomBar = { Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.BottomCenter) { dock() } }
        ) { padding ->
            Box(Modifier.fillMaxSize()) {
                content(padding.calculateTopPadding(), padding.calculateBottomPadding())
            }
        }
        navigationPane()
    }
}

@Composable
internal fun ReaderNavigationPane(
    document: ParsedDocument,
    bookmarks: List<BookmarkEntry>,
    sectionIndex: Int,
    chunkIndex: Int,
    selectedTab: ReaderNavigationTab,
    onSelectTab: (ReaderNavigationTab) -> Unit,
    onCollapse: () -> Unit,
    onSelectSection: (Int) -> Unit,
    onSelectBookmark: (BookmarkEntry) -> Unit,
    onRemoveBookmark: (BookmarkEntry) -> Unit
) {
    val palette = LocalReaderPalette.current
    val chapters = remember(document.toc, document.sections) {
        buildList {
            fun append(entries: List<TocEntry>) {
                entries.forEach { entry ->
                    add(entry)
                    append(entry.children)
                }
            }
            append(document.toc)
            if (isEmpty()) document.sections.forEach { add(TocEntry(it.title, it.index)) }
        }
    }
    val shape = RoundedCornerShape(22.dp)

    Column(
        modifier = Modifier
            .width(296.dp)
            .fillMaxHeight()
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(top = 6.dp, end = 10.dp, bottom = 6.dp)
            .clip(shape)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, shape)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().selectableGroup().padding(start = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            ReaderNavigationTab.entries.forEach { tab ->
                val selected = tab == selectedTab
                Text(
                    text = stringResource(
                        if (tab == ReaderNavigationTab.Contents) R.string.contents else R.string.bookmarks
                    ),
                    color = if (selected) palette.highlightFg else palette.text,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                    fontSize = 13.sp,
                    textAlign = TextAlign.Center,
                    modifier = Modifier
                        .weight(1f)
                        .padding(2.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(if (selected) palette.highlightBg else palette.glassSurface)
                        .selectable(selected, role = Role.Tab, onClick = { onSelectTab(tab) })
                        .heightIn(min = 48.dp)
                        .padding(horizontal = 4.dp, vertical = 12.dp)
                )
            }
            IconButton(onClick = onCollapse) {
                Icon(
                    Icons.Rounded.Close,
                    contentDescription = stringResource(R.string.reader_collapse_navigation),
                    tint = palette.text
                )
            }
        }
        when (selectedTab) {
            ReaderNavigationTab.Contents -> LazyColumn(
                state = rememberLazyListState(chapters.indexOfFirst { it.sectionIndex == sectionIndex }.coerceAtLeast(0)),
                contentPadding = PaddingValues(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                itemsIndexed(chapters, key = { index, chapter -> "${chapter.sectionIndex}:$index" }) { _, chapter ->
                    NavigationPaneItem(
                        title = chapter.title,
                        detail = stringResource(R.string.section_number, chapter.sectionIndex + 1),
                        selected = chapter.sectionIndex == sectionIndex,
                        indent = chapter.level.coerceIn(0, 4),
                        onClick = { onSelectSection(chapter.sectionIndex) }
                    )
                }
            }
            ReaderNavigationTab.Bookmarks -> LazyColumn(
                contentPadding = PaddingValues(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                if (bookmarks.isEmpty()) {
                    item {
                        Text(
                            text = stringResource(R.string.no_ribbon_bookmarks_yet),
                            color = palette.textMuted,
                            modifier = Modifier.padding(8.dp)
                        )
                    }
                }
                itemsIndexed(bookmarks, key = { index, bookmark -> "${bookmark.sectionIndex}:${bookmark.chunkIndex}:$index" }) { _, bookmark ->
                    NavigationPaneItem(
                        title = bookmark.label,
                        detail = stringResource(R.string.sentence_number, bookmark.chunkIndex + 1),
                        selected = bookmark.sectionIndex == sectionIndex && bookmark.chunkIndex == chunkIndex,
                        onClick = { onSelectBookmark(bookmark) },
                        onRemove = { onRemoveBookmark(bookmark) }
                    )
                }
            }
        }
    }
}

@Composable
private fun NavigationPaneItem(
    title: String,
    detail: String,
    selected: Boolean,
    onClick: () -> Unit,
    indent: Int = 0,
    onRemove: (() -> Unit)? = null
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(14.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = (8 * indent).dp)
            .clip(shape)
            .background(if (selected) palette.highlightBg else palette.surfaceAlt)
            .border(1.dp, if (selected) palette.playbackAccent else palette.glassBorder, shape),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .heightIn(min = 48.dp)
                .selectable(selected = selected, onClick = onClick)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.Center
        ) {
            Text(title, color = if (selected) palette.highlightFg else palette.text, fontSize = 14.sp)
            Text(detail, color = if (selected) palette.highlightFg else palette.textMuted, fontSize = 11.sp)
        }
        if (onRemove != null) {
            IconButton(onClick = onRemove) {
                Icon(
                    Icons.Rounded.Delete,
                    contentDescription = stringResource(R.string.delete_bookmark),
                    tint = palette.textMuted
                )
            }
        }
    }
}
