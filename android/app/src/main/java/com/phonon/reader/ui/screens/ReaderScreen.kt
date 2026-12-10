package com.phonon.reader.ui.screens

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.BookmarkBorder
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.DocumentScanner
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.FastRewind
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.PdfViewMode
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.theme.LocalReaderPalette
import java.util.Locale

@Composable
fun ReaderScreen(
    document: ParsedDocument,
    preferences: ReaderPreferences,
    playbackState: PlaybackState,
    bookmarks: List<BookmarkEntry>,
    pdfBitmap: Bitmap?,
    isRunningOcr: Boolean,
    bannerMessage: String?,
    onBack: () -> Unit,
    onTogglePlayPause: () -> Unit,
    onPreviousSentence: () -> Unit,
    onNextSentence: () -> Unit,
    onPreviousSection: () -> Unit,
    onNextSection: () -> Unit,
    onSentenceClick: (Int) -> Unit,
    onToggleBookmark: () -> Unit,
    onOpenToc: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenSpeed: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onSetPdfViewMode: (PdfViewMode) -> Unit,
    onRunOcr: () -> Unit,
    onDismissBanner: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val section = document.sections.getOrNull(playbackState.sectionIndex) ?: document.sections.first()
    val isBookmarked = remember(bookmarks, playbackState.sectionIndex, playbackState.chunkIndex) {
        bookmarks.any {
            it.sectionIndex == playbackState.sectionIndex && it.chunkIndex == playbackState.chunkIndex
        }
    }

    val errorOrBanner = playbackState.errorMessage ?: bannerMessage

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.readerBg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // Top App Bar
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(palette.surface)
                .padding(horizontal = 6.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "Back", tint = palette.text)
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = document.metadata.title,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = "${section.title} · ${playbackState.sectionIndex + 1}/${document.totalSections}",
                    fontSize = 11.sp,
                    color = palette.textMuted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            IconButton(onClick = onOpenSearch) {
                Icon(Icons.Rounded.Search, contentDescription = "Search", tint = palette.text)
            }
            IconButton(onClick = onToggleBookmark) {
                Icon(
                    imageVector = if (isBookmarked) Icons.Rounded.Bookmark else Icons.Rounded.BookmarkBorder,
                    contentDescription = "Bookmark",
                    tint = if (isBookmarked) palette.playbackAccent else palette.text
                )
            }
            IconButton(onClick = onOpenToc) {
                Icon(Icons.AutoMirrored.Rounded.List, contentDescription = "Contents", tint = palette.text)
            }
            IconButton(onClick = onOpenAppearance) {
                Icon(Icons.Rounded.Tune, contentDescription = "Appearance & Tools", tint = palette.text)
            }
        }

        // PDF View Mode Toggle (Text / Split / Page) when reading PDFs
        if (document.metadata.format == DocumentFormat.PDF) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(palette.surface)
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                PdfViewMode.entries.forEach { mode ->
                    val selected = preferences.pdfViewMode == mode
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (selected) palette.accent else palette.surfaceAlt)
                            .clickable { onSetPdfViewMode(mode) }
                            .padding(vertical = 6.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = when (mode) {
                                PdfViewMode.TEXT -> "Reflowed Text"
                                PdfViewMode.SPLIT -> "Split View"
                                PdfViewMode.PAGE -> "PDF Page"
                            },
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (selected) palette.accentFg else palette.text
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = palette.border)

        // Banner / Error strip
        if (!errorOrBanner.isNullOrBlank()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(palette.badgeWarnBg)
                    .clickable(onClick = onDismissBanner)
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = errorOrBanner,
                    fontSize = 12.sp,
                    color = palette.badgeWarnFg,
                    modifier = Modifier.weight(1f)
                )
                if (preferences.speechBackendUrl.isBlank()) {
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "Configure",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.accent,
                        modifier = Modifier.clickable(onClick = onOpenServerSettings)
                    )
                }
            }
        }

        // Main Content Region
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            val effectiveMode = if (document.metadata.format == DocumentFormat.PDF) {
                preferences.pdfViewMode
            } else {
                PdfViewMode.TEXT
            }

            when (effectiveMode) {
                PdfViewMode.TEXT -> {
                    ReaderTextContent(
                        section = section,
                        activeChunkIndex = playbackState.chunkIndex,
                        preferences = preferences,
                        isPdf = document.metadata.format == DocumentFormat.PDF,
                        isRunningOcr = isRunningOcr,
                        onSentenceClick = onSentenceClick,
                        onRunOcr = onRunOcr,
                        modifier = Modifier.fillMaxSize()
                    )
                }
                PdfViewMode.PAGE -> {
                    PdfPageCanvas(
                        bitmap = pdfBitmap,
                        section = section,
                        isRunningOcr = isRunningOcr,
                        onRunOcr = onRunOcr,
                        modifier = Modifier.fillMaxSize()
                    )
                }
                PdfViewMode.SPLIT -> {
                    Column(modifier = Modifier.fillMaxSize()) {
                        PdfPageCanvas(
                            bitmap = pdfBitmap,
                            section = section,
                            isRunningOcr = isRunningOcr,
                            onRunOcr = onRunOcr,
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(0.45f)
                        )
                        HorizontalDivider(color = palette.border)
                        ReaderTextContent(
                            section = section,
                            activeChunkIndex = playbackState.chunkIndex,
                            preferences = preferences,
                            isPdf = true,
                            isRunningOcr = isRunningOcr,
                            onSentenceClick = onSentenceClick,
                            onRunOcr = onRunOcr,
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(0.55f)
                        )
                    }
                }
            }
        }

        // Ergonomic Bottom Playback Dock (S26 Ultra one-handed layout)
        PlaybackDock(
            section = section,
            preferences = preferences,
            playbackState = playbackState,
            onTogglePlayPause = onTogglePlayPause,
            onPreviousSentence = onPreviousSentence,
            onNextSentence = onNextSentence,
            onPreviousSection = onPreviousSection,
            onNextSection = onNextSection,
            onOpenSpeed = onOpenSpeed,
            onOpenServerSettings = onOpenServerSettings
        )
    }
}

@Composable
private fun ReaderTextContent(
    section: DocumentSection,
    activeChunkIndex: Int,
    preferences: ReaderPreferences,
    isPdf: Boolean,
    isRunningOcr: Boolean,
    onSentenceClick: (Int) -> Unit,
    onRunOcr: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val listState = rememberLazyListState()
    val fontFamily = if (preferences.useSerifFont) FontFamily.Serif else FontFamily.SansSerif

    // Auto-scroll smoothly to the paragraph containing the currently spoken sentence
    val activeParagraphIndex = remember(section, activeChunkIndex) {
        section.chunks.getOrNull(activeChunkIndex)?.paragraphIndex ?: 0
    }
    LaunchedEffect(section.index, activeParagraphIndex) {
        if (section.paragraphs.isNotEmpty() && activeParagraphIndex in section.paragraphs.indices) {
            val targetItem = activeParagraphIndex + (if (isPdf && (section.needsOcr || section.chunks.isEmpty())) 1 else 0)
            listState.animateScrollToItem(index = targetItem, scrollOffset = -140)
        }
    }

    LazyColumn(
        state = listState,
        modifier = modifier.background(palette.readerBg),
        contentPadding = PaddingValues(horizontal = 22.dp, vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        // On-device OCR Banner for scanned PDF pages
        if (isPdf && (section.needsOcr || section.chunks.isEmpty())) {
            item(key = "ocr-banner") {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(palette.surface)
                        .border(1.dp, palette.border, RoundedCornerShape(14.dp))
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        text = if (section.ocrApplied) {
                            "OCR ran on this page."
                        } else {
                            "This PDF page looks scanned or image-only."
                        },
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.text
                    )
                    Text(
                        text = "Run offline on-device OCR right on your phone so your homelab TTS model can read it aloud.",
                        fontSize = 12.sp,
                        color = palette.textMuted
                    )
                    Button(
                        onClick = onRunOcr,
                        enabled = !isRunningOcr,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = palette.accent,
                            contentColor = palette.accentFg
                        ),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        if (isRunningOcr) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = palette.accentFg
                            )
                            Spacer(Modifier.width(8.dp))
                            Text("Running On-Device OCR…")
                        } else {
                            Icon(Icons.Rounded.DocumentScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("Run On-Device OCR")
                        }
                    }
                }
            }
        }

        items(section.paragraphs, key = { "${section.index}_${it.index}" }) { paragraph ->
            ParagraphItem(
                paragraph = paragraph,
                section = section,
                activeChunkIndex = activeChunkIndex,
                fontSizeSp = preferences.fontSizeSp,
                lineHeightMultiplier = preferences.lineHeightMultiplier,
                fontFamily = fontFamily,
                onSentenceClick = onSentenceClick
            )
        }

        item { Spacer(Modifier.height(24.dp)) }
    }
}

@Composable
private fun ParagraphItem(
    paragraph: ParagraphBlock,
    section: DocumentSection,
    activeChunkIndex: Int,
    fontSizeSp: Float,
    lineHeightMultiplier: Float,
    fontFamily: FontFamily,
    onSentenceClick: (Int) -> Unit
) {
    val palette = LocalReaderPalette.current
    val baseSize = when (paragraph.kind) {
        BlockKind.HEADING -> when (paragraph.headingLevel) {
            1 -> (fontSizeSp + 7f).sp
            2 -> (fontSizeSp + 4f).sp
            else -> (fontSizeSp + 2f).sp
        }
        BlockKind.CAPTION -> (fontSizeSp - 2f).sp
        else -> fontSizeSp.sp
    }
    val baseWeight = if (paragraph.kind == BlockKind.HEADING) FontWeight.Bold else FontWeight.Normal
    val baseStyle = if (paragraph.kind == BlockKind.QUOTE || paragraph.kind == BlockKind.CAPTION) {
        FontStyle.Italic
    } else {
        FontStyle.Normal
    }

    val annotated = remember(paragraph, activeChunkIndex, palette, baseWeight, baseStyle) {
        buildAnnotatedString {
            paragraph.chunkIndices.forEachIndexed { idx, chunkIdx ->
                val chunk = section.chunks.getOrNull(chunkIdx) ?: return@forEachIndexed
                if (idx > 0) append(" ")
                val isActive = chunkIdx == activeChunkIndex
                val spanStyle = if (isActive) {
                    SpanStyle(
                        background = palette.highlightBg,
                        color = palette.highlightFg,
                        fontWeight = if (paragraph.kind == BlockKind.HEADING) FontWeight.ExtraBold else FontWeight.Medium,
                        fontStyle = baseStyle
                    )
                } else {
                    SpanStyle(
                        color = if (paragraph.kind == BlockKind.CAPTION) palette.textMuted else palette.readerFg,
                        fontWeight = baseWeight,
                        fontStyle = baseStyle
                    )
                }
                pushLink(
                    LinkAnnotation.Clickable(
                        tag = "chunk_$chunkIdx",
                        styles = TextLinkStyles(style = spanStyle),
                        linkInteractionListener = { onSentenceClick(chunkIdx) }
                    )
                )
                append(chunk.text)
                pop()
            }
        }
    }

    val modifier = when (paragraph.kind) {
        BlockKind.QUOTE -> Modifier
            .fillMaxWidth()
            .border(width = 0.dp, color = Color.Transparent)
            .background(palette.surface.copy(alpha = 0.6f), RoundedCornerShape(8.dp))
            .padding(horizontal = 14.dp, vertical = 10.dp)
        BlockKind.LIST_ITEM -> Modifier
            .fillMaxWidth()
            .padding(start = 12.dp)
        else -> Modifier.fillMaxWidth()
    }

    Row(modifier = modifier) {
        if (paragraph.kind == BlockKind.LIST_ITEM) {
            Text(
                text = "•  ",
                fontSize = baseSize,
                color = palette.accent,
                fontFamily = fontFamily
            )
        }
        Text(
            text = annotated,
            fontSize = baseSize,
            lineHeight = (baseSize.value * lineHeightMultiplier).sp,
            fontFamily = fontFamily
        )
    }
}

@Composable
private fun PdfPageCanvas(
    bitmap: Bitmap?,
    section: DocumentSection,
    isRunningOcr: Boolean,
    onRunOcr: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    var scale by remember(section.index) { mutableFloatStateOf(1f) }
    var offset by remember(section.index) { mutableStateOf(Offset.Zero) }

    Box(
        modifier = modifier
            .background(palette.bg)
            .clipToBounds()
            .pointerInput(section.index) {
                detectTransformGestures { _, pan, zoom, _ ->
                    val nextScale = (scale * zoom).coerceIn(1f, 4f)
                    scale = nextScale
                    offset = if (nextScale > 1f) {
                        Offset(offset.x + pan.x, offset.y + pan.y)
                    } else {
                        Offset.Zero
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        if (bitmap != null) {
            val imageBitmap = remember(bitmap) { bitmap.asImageBitmap() }
            Image(
                bitmap = imageBitmap,
                contentDescription = section.title,
                contentScale = ContentScale.Fit,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(8.dp)
                    .graphicsLayer(
                        scaleX = scale,
                        scaleY = scale,
                        translationX = offset.x,
                        translationY = offset.y
                    )
            )
        } else {
            CircularProgressIndicator(color = palette.accent)
        }

        if (section.needsOcr) {
            Button(
                onClick = onRunOcr,
                enabled = !isRunningOcr,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.accent,
                    contentColor = palette.accentFg
                )
            ) {
                Icon(Icons.Rounded.DocumentScanner, contentDescription = null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text(if (isRunningOcr) "OCR…" else "OCR Page", fontSize = 12.sp)
            }
        }
    }
}

@Composable
private fun PlaybackDock(
    section: DocumentSection,
    preferences: ReaderPreferences,
    playbackState: PlaybackState,
    onTogglePlayPause: () -> Unit,
    onPreviousSentence: () -> Unit,
    onNextSentence: () -> Unit,
    onPreviousSection: () -> Unit,
    onNextSection: () -> Unit,
    onOpenSpeed: () -> Unit,
    onOpenServerSettings: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val totalChunks = section.chunks.size.coerceAtLeast(1)
    val chunkProgress = ((playbackState.chunkIndex + 1).toFloat() / totalChunks.toFloat()).coerceIn(0f, 1f)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(palette.surface)
            .border(width = 1.dp, color = palette.border)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        LinearProgressIndicator(
            progress = { chunkProgress },
            modifier = Modifier
                .fillMaxWidth()
                .height(3.dp)
                .clip(RoundedCornerShape(2.dp)),
            color = palette.playbackAccent,
            trackColor = palette.border
        )

        // Status & Quick Chips Row
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "Sentence ${playbackState.chunkIndex + 1} / ${section.chunks.size}",
                fontSize = 11.sp,
                color = palette.textMuted
            )

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                // Homelab model pill
                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(50))
                        .background(palette.surfaceAlt)
                        .clickable(onClick = onOpenServerSettings)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(
                        Icons.Rounded.Dns,
                        contentDescription = null,
                        tint = if (preferences.speechBackendUrl.isNotBlank()) palette.accent else palette.badgeWarnFg,
                        modifier = Modifier.size(13.dp)
                    )
                    Text(
                        text = preferences.speechModel.repo.ifBlank {
                            if (preferences.speechBackendUrl.isNotBlank()) "Homelab" else "Set Server"
                        }.take(20),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        color = palette.text,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                // Speed pill
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(50))
                        .background(palette.surfaceAlt)
                        .clickable(onClick = onOpenSpeed)
                        .padding(horizontal = 10.dp, vertical = 4.dp)
                ) {
                    Text(
                        text = String.format(Locale.US, "%.2fx", preferences.speed),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.playbackAccent
                    )
                }
            }
        }

        // Main Transport Controls
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly
        ) {
            IconButton(onClick = onPreviousSection) {
                Icon(Icons.Rounded.FastRewind, contentDescription = "Previous chapter", tint = palette.textMuted)
            }
            IconButton(onClick = onPreviousSentence) {
                Icon(Icons.Rounded.SkipPrevious, contentDescription = "Previous sentence", tint = palette.text, modifier = Modifier.size(28.dp))
            }

            Box(
                modifier = Modifier
                    .size(58.dp)
                    .clip(CircleShape)
                    .background(palette.playbackAccent)
                    .clickable(onClick = onTogglePlayPause),
                contentAlignment = Alignment.Center
            ) {
                if (playbackState.isBuffering) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(26.dp),
                        strokeWidth = 2.8.dp,
                        color = Color.White
                    )
                } else {
                    Icon(
                        imageVector = if (playbackState.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                        contentDescription = if (playbackState.isPlaying) "Pause" else "Play",
                        tint = Color.White,
                        modifier = Modifier.size(32.dp)
                    )
                }
            }

            IconButton(onClick = onNextSentence) {
                Icon(Icons.Rounded.SkipNext, contentDescription = "Next sentence", tint = palette.text, modifier = Modifier.size(28.dp))
            }
            IconButton(onClick = onNextSection) {
                Icon(Icons.Rounded.FastForward, contentDescription = "Next chapter", tint = palette.textMuted)
            }
        }
    }
}
