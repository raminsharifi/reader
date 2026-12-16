package com.phonon.reader.ui.components

import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.R
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.model.SearchHit
import com.phonon.reader.model.TocEntry
import com.phonon.reader.ui.ExportUiState
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.motion.SpatialParallaxState
import com.phonon.reader.ui.motion.rememberSpatialParallaxState
import com.phonon.reader.ui.motion.spatialStaggeredEntrance
import com.phonon.reader.ui.motion.tactile3DPress
import com.phonon.reader.ui.screens.TactileRotarySpeedArcDial
import com.phonon.reader.ui.shaders.AcousticOrbMode
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderClockMode
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.acousticNebulaBackdrop
import com.phonon.reader.ui.shaders.floatingConstellationParticles
import com.phonon.reader.ui.shaders.harmonicAcousticOrb
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.theme.LocalReaderPalette
import com.phonon.reader.ui.theme.ReaderPalette
import com.phonon.reader.ui.theme.ReaderPalettes
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Unified 30dp Fresnel-Crowned Spatial Glass Sheet Shell wrapping all 5 modal bottom sheets.
 * Features a `30.dp` rounded top crown, `opticalGlassBevel` dual-edge Fresnel rim highlight,
 * and a luminous glass pill drag handle with ambient under-glow.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SpatialGlassSheetShell(
    onDismiss: () -> Unit,
    sheetState: SheetState = rememberSpatialGlassSheetState(),
    content: @Composable ColumnScope.() -> Unit
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val parallax = rememberSpatialParallaxState(enabled = !reducedMotion)
    val crownShape = RoundedCornerShape(topStart = 30.dp, topEnd = 30.dp)
    // A dialog installs its own context. Retain preview-only language overrides
    // across that boundary without replacing the real window's themed context.
    val previewContext = if (LocalInspectionMode.current) LocalContext.current else null

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        modifier = Modifier.statusBarsPadding(),
        sheetState = sheetState,
        shape = crownShape,
        containerColor = Color.Transparent,
        contentColor = palette.text,
        dragHandle = null
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(crownShape)
                .background(palette.surface)
                .border(1.dp, palette.glassBorder, crownShape)
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 30.dp,
                    tiltXProvider = parallax::tiltX,
                    tiltYProvider = parallax::tiltY
                )
        ) {
            // Luminous Glass Pill Drag Handle with Ambient Under-Glow (ZERO allocations in onDrawBehind!)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 12.dp, bottom = 10.dp)
                    .drawWithCache {
                        val cx = size.width * 0.5f
                        val cy = size.height * 0.5f
                        val glowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            shader = RadialGradient(
                                cx,
                                cy + 3.dp.toPx(),
                                36.dp.toPx(),
                                intArrayOf(
                                    palette.playbackAccent.copy(alpha = if (palette.isDark) 0.34f else 0.20f).toArgb(),
                                    Color.Transparent.toArgb()
                                ),
                                null,
                                Shader.TileMode.CLAMP
                            )
                        }
                        onDrawBehind {
                            drawContext.canvas.nativeCanvas.drawRect(0f, 0f, size.width, size.height, glowPaint)
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                Box(
                    modifier = Modifier
                        .width(44.dp)
                        .height(5.dp)
                        .clip(CircleShape)
                        .background(palette.playbackAccent.copy(alpha = if (palette.isDark) 0.55f else 0.42f))
                        .border(0.8.dp, Color.White.copy(alpha = if (palette.isDark) 0.45f else 0.75f), CircleShape)
                )
            }

            if (previewContext == null) {
                content()
            } else {
                CompositionLocalProvider(LocalContext provides previewContext) { content() }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun rememberSpatialGlassSheetState(): SheetState {
    if (LocalInspectionMode.current) {
        // Layoutlib captures the initial layout before the sheet's entrance animation.
        val density = LocalDensity.current
        return remember(density) {
            SheetState(skipPartiallyExpanded = true, density = density, initialValue = SheetValue.Expanded)
        }
    }
    return rememberModalBottomSheetState(skipPartiallyExpanded = true)
}

private fun flattenToc(entries: List<TocEntry>): List<TocEntry> {
    val flat = mutableListOf<TocEntry>()
    fun walk(list: List<TocEntry>) {
        for (entry in list) {
            flat.add(entry)
            walk(entry.children)
        }
    }
    walk(entries)
    return flat
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TocAndBookmarksSheet(
    toc: List<TocEntry>,
    bookmarks: List<BookmarkEntry>,
    currentSectionIndex: Int,
    onSelectSection: (Int) -> Unit,
    onSelectBookmark: (BookmarkEntry) -> Unit,
    onRemoveBookmark: (BookmarkEntry) -> Unit,
    onDismiss: () -> Unit,
    initialTab: Int = 0
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    var selectedTab by remember(initialTab) { mutableIntStateOf(initialTab.coerceIn(0, 1)) }
    val flatToc = remember(toc) { flattenToc(toc) }

    SpatialGlassSheetShell(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // 3D Spring-Sliding Glass Segmented Capsule (replacing stock Material TabRow)
            Spatial3DSegmentedCapsule(
                labels = listOf(
                    stringResource(R.string.tab_contents, flatToc.size),
                    stringResource(R.string.tab_bookmarks, bookmarks.size)
                ),
                selectedIndex = selectedTab,
                reducedMotion = reducedMotion,
                onSelect = { selectedTab = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp)
            )

            if (selectedTab == 0) {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 460.dp)
                        .padding(horizontal = 16.dp, vertical = 4.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp)
                ) {
                    itemsIndexed(
                        items = flatToc,
                        key = { idx, entry -> "toc_${idx}_${entry.sectionIndex}_${entry.title}" },
                        contentType = { _, _ -> "toc_item" }
                    ) { index, entry ->
                        val isCurrent = entry.sectionIndex == currentSectionIndex
                        val itemShape = RoundedCornerShape(14.dp)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion)
                                .tactile3DPress(
                                    pressedScale = 0.97f,
                                    onClick = {
                                        onSelectSection(entry.sectionIndex)
                                        onDismiss()
                                    }
                                )
                                .clip(itemShape)
                                .background(if (isCurrent) palette.highlightBg else palette.surfaceAlt.copy(alpha = 0.58f))
                                .border(
                                    width = if (isCurrent) 1.4.dp else 1.dp,
                                    color = if (isCurrent) palette.playbackAccent else palette.border.copy(alpha = 0.6f),
                                    shape = itemShape
                                )
                                .padding(
                                    start = (12 + entry.level * 16).dp,
                                    end = 12.dp,
                                    top = 11.dp,
                                    bottom = 11.dp
                                ),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            if (isCurrent) {
                                // Active-Chapter Acoustic Pulse Dot
                                Box(
                                    modifier = Modifier
                                        .size(12.dp)
                                        .drawWithCache {
                                            val cx = size.width * 0.5f
                                            val cy = size.height * 0.5f
                                            val haloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                                color = palette.playbackAccent.copy(alpha = 0.36f).toArgb()
                                            }
                                            val corePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                                color = palette.playbackAccent.toArgb()
                                            }
                                            onDrawBehind {
                                                val native = drawContext.canvas.nativeCanvas
                                                native.drawCircle(cx, cy, size.width * 0.5f, haloPaint)
                                                native.drawCircle(cx, cy, size.width * 0.28f, corePaint)
                                            }
                                        }
                                )
                            }
                            Text(
                                text = entry.title,
                                fontSize = 14.sp,
                                fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Medium,
                                color = if (isCurrent) palette.highlightFg else palette.text,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            Text(
                                text = stringResource(R.string.section_number, entry.sectionIndex + 1),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (isCurrent) palette.playbackAccent else palette.textMuted
                            )
                        }
                    }
                }
            } else {
                if (bookmarks.isEmpty()) {
                    Floating3DRibbonBookmarkEmptyCard(
                        reducedMotion = reducedMotion,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 20.dp, vertical = 14.dp)
                    )
                } else {
                    LazyColumn(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 460.dp)
                            .padding(horizontal = 16.dp, vertical = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        itemsIndexed(
                            items = bookmarks,
                            key = { idx, bm -> "bm_${bm.sectionIndex}_${bm.chunkIndex}_$idx" },
                            contentType = { _, _ -> "bookmark_item" }
                        ) { index, bm ->
                            val bmShape = RoundedCornerShape(14.dp)
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion)
                                    .tactile3DPress(
                                        pressedScale = 0.97f,
                                        onClick = {
                                            onSelectBookmark(bm)
                                            onDismiss()
                                        }
                                    )
                                    .clip(bmShape)
                                    .background(palette.surfaceAlt)
                                    .border(1.dp, palette.glassBorder, bmShape)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Icon(
                                    Icons.Rounded.Bookmark,
                                    contentDescription = null,
                                    tint = palette.playbackAccent,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = bm.label,
                                    fontSize = 13.sp,
                                    color = palette.text,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Box(
                                    modifier = Modifier
                                        .size(34.dp)
                                        .tactile3DPress(
                                            directionalTiltYDeg = 10f,
                                            pressedScale = 0.90f,
                                            onClick = { onRemoveBookmark(bm) }
                                        )
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(palette.surface.copy(alpha = 0.75f))
                                        .border(1.dp, palette.border, RoundedCornerShape(10.dp)),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(
                                        Icons.Rounded.DeleteOutline,
                                        contentDescription = stringResource(R.string.delete_bookmark),
                                        tint = palette.textMuted,
                                        modifier = Modifier.size(17.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/**
 * 3D Spring-Sliding Glass Segmented Capsule replacing stock Material `TabRow`.
 */
@Composable
private fun Spatial3DSegmentedCapsule(
    labels: List<String>,
    selectedIndex: Int,
    reducedMotion: Boolean,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val slidePos = remember { Animatable(selectedIndex.toFloat()) }
    LaunchedEffect(selectedIndex, reducedMotion) {
        val target = selectedIndex.toFloat()
        if (reducedMotion) {
            slidePos.snapTo(target)
        } else {
            slidePos.animateTo(
                targetValue = target,
                animationSpec = spring(dampingRatio = 0.76f, stiffness = 320f)
            )
        }
    }

    val trackShape = RoundedCornerShape(18.dp)
    val pillShape = RoundedCornerShape(14.dp)

    BoxWithConstraints(
        modifier = modifier
            .heightIn(min = 46.dp)
            .clip(trackShape)
            .background(palette.bg.copy(alpha = if (palette.isDark) 0.58f else 0.72f))
            .border(1.dp, palette.border, trackShape)
            .padding(4.dp)
    ) {
        val count = labels.size.coerceAtLeast(1)
        val slotW = maxWidth / count
        val slotWPx = with(LocalDensity.current) { slotW.toPx() }

        // Sliding 3D Glass Capsule Pill
        Box(
            modifier = Modifier
                .matchParentSize()
                .wrapContentWidth(Alignment.Start)
                .width(slotW)
                .graphicsLayer {
                    translationX = slotWPx * slidePos.value
                }
                .clip(pillShape)
                .background(palette.accent)
                .border(1.dp, Color.White.copy(alpha = 0.32f), pillShape)
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 14.dp
                )
        )

        Row(modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
            labels.forEachIndexed { idx, label ->
                val selected = idx == selectedIndex
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight().heightIn(min = 38.dp)
                        .tactile3DPress(
                            directionalTiltYDeg = if (idx == 0) -8f else 8f,
                            pressedScale = 0.95f,
                            onClick = { onSelect(idx) }
                        ),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = label,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (selected) palette.accentFg else palette.textMuted,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 5.dp)
                    )
                }
            }
        }
    }
}

/**
 * Sculpted 3D Floating Silk Ribbon-Bookmark Empty-State Card.
 */
@Composable
private fun Floating3DRibbonBookmarkEmptyCard(
    reducedMotion: Boolean,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(22.dp)

    Column(
        modifier = modifier
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 14f * density
                    rotationX = 4f
                    rotationY = -3f
                }
            }
            .clip(shape)
            .background(palette.surfaceAlt.copy(alpha = 0.72f))
            .border(1.dp, palette.glassBorder, shape)
            .opticalGlassBevel(palette = palette, cornerRadius = 22.dp)
            .padding(horizontal = 24.dp, vertical = 22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        // Custom 3D Folded Silk Ribbon Emblem (ZERO allocations in onDrawBehind!)
        Box(
            modifier = Modifier
                .size(54.dp)
                .drawWithCache {
                    val ribbonPath = Path().apply {
                        val l = size.width * 0.28f
                        val r = size.width * 0.72f
                        val top = size.height * 0.12f
                        val bot = size.height * 0.88f
                        moveTo(l, top)
                        lineTo(r, top)
                        lineTo(r, bot)
                        lineTo(size.width * 0.5f, bot - size.height * 0.18f)
                        lineTo(l, bot)
                        close()
                    }
                    val foldPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            0f,
                            0f,
                            size.width,
                            size.height,
                            intArrayOf(
                                palette.playbackAccent.toArgb(),
                                palette.auroraSecondary.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    val glowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            size.width * 0.5f,
                            size.height * 0.5f,
                            size.width * 0.5f,
                            intArrayOf(
                                palette.playbackAccent.copy(alpha = 0.28f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        native.drawCircle(size.width * 0.5f, size.height * 0.5f, size.width * 0.48f, glowPaint)
                        native.drawPath(ribbonPath, foldPaint)
                    }
                }
        )
        Text(
            text = stringResource(R.string.no_ribbon_bookmarks_yet),
            fontFamily = FontFamily.Serif,
            fontSize = 16.5.sp,
            fontWeight = FontWeight.Bold,
            color = palette.text
        )
        Text(
            text = stringResource(R.string.bookmarks_empty_hint),
            fontSize = 12.5.sp,
            lineHeight = 18.sp,
            color = palette.textMuted,
            textAlign = TextAlign.Center
        )
    }
}

private fun buildHighlightedSearchSnippet(
    snippet: String,
    rawQuery: String,
    highlightBg: Color,
    highlightFg: Color,
    normalFg: Color
): AnnotatedString {
    val needle = rawQuery.trim()
    if (needle.isEmpty()) {
        return AnnotatedString(snippet, SpanStyle(color = normalFg))
    }
    return buildAnnotatedString {
        pushStyle(SpanStyle(color = normalFg))
        var cursor = 0
        while (cursor < snippet.length) {
            val matchIdx = snippet.indexOf(needle, startIndex = cursor, ignoreCase = true)
            if (matchIdx < 0) {
                append(snippet.substring(cursor))
                break
            }
            if (matchIdx > cursor) {
                append(snippet.substring(cursor, matchIdx))
            }
            val endIdx = (matchIdx + needle.length).coerceAtMost(snippet.length)
            pushStyle(
                SpanStyle(
                    background = highlightBg,
                    color = highlightFg,
                    fontWeight = FontWeight.Bold
                )
            )
            append(snippet.substring(matchIdx, endIdx))
            pop()
            cursor = endIdx.coerceAtLeast(cursor + 1)
        }
        pop()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SearchSheet(
    isSearching: Boolean,
    query: String,
    hits: List<SearchHit>,
    onQueryChange: (String) -> Unit,
    onSelectHit: (SearchHit) -> Unit,
    onDismiss: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val trimmedQuery = query.trim()

    SpatialGlassSheetShell(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = stringResource(R.string.search_edition),
                fontFamily = FontFamily.Serif,
                fontSize = 21.sp,
                fontWeight = FontWeight.Bold,
                color = palette.text
            )
            OutlinedTextField(
                value = query,
                onValueChange = onQueryChange,
                modifier = Modifier.fillMaxWidth(),
                placeholder = { Text(stringResource(R.string.search_hint)) },
                leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null, tint = palette.accent) },
                trailingIcon = if (query.isNotEmpty()) {
                    {
                        Box(
                            modifier = Modifier
                                .size(30.dp)
                                .clip(CircleShape)
                                .tactile3DPress(onClick = { onQueryChange("") }),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(Icons.Rounded.Clear, contentDescription = stringResource(R.string.clear_search), tint = palette.textMuted, modifier = Modifier.size(17.dp))
                        }
                    }
                } else {
                    null
                },
                singleLine = true,
                shape = RoundedCornerShape(16.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = palette.accent,
                    unfocusedBorderColor = palette.border,
                    focusedContainerColor = palette.bg.copy(alpha = 0.45f),
                    unfocusedContainerColor = palette.bg.copy(alpha = 0.35f),
                    focusedTextColor = palette.text,
                    unfocusedTextColor = palette.text
                )
            )

            when {
                trimmedQuery.length < 2 -> {
                    Spatial3DOpticalLensStateCard(
                        title = stringResource(R.string.optical_edition_concordance),
                        subtitle = stringResource(R.string.search_prompt),
                        reducedMotion = reducedMotion
                    )
                }
                !isSearching && hits.isEmpty() -> {
                    Spatial3DOpticalLensStateCard(
                        title = stringResource(R.string.search_empty, trimmedQuery),
                        subtitle = stringResource(R.string.search_empty_hint),
                        reducedMotion = reducedMotion
                    )
                }
                else -> {
                    Text(
                        text = if (isSearching) stringResource(R.string.scanning_chapters) else pluralStringResource(R.plurals.search_matches, hits.size, hits.size),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textMuted
                    )
                    LazyColumn(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 380.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        itemsIndexed(
                            items = hits,
                            key = { idx, hit -> "hit_${hit.sectionIndex}_${hit.chunkIndex}_$idx" },
                            contentType = { _, _ -> "search_hit" }
                        ) { index, hit ->
                            val cardShape = RoundedCornerShape(15.dp)
                            val annotatedSnippet = remember(hit.snippet, trimmedQuery, palette) {
                                buildHighlightedSearchSnippet(
                                    snippet = hit.snippet,
                                    rawQuery = trimmedQuery,
                                    highlightBg = palette.highlightBg,
                                    highlightFg = palette.highlightFg,
                                    normalFg = palette.text
                                )
                            }
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion)
                                    .tactile3DPress(
                                        pressedScale = 0.97f,
                                        onClick = {
                                            onSelectHit(hit)
                                            onDismiss()
                                        }
                                    )
                                    .clip(cardShape)
                                    .background(palette.surfaceAlt)
                                    .border(1.dp, palette.glassBorder, cardShape)
                                    .padding(12.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = hit.sectionTitle,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.accent
                                )
                                Text(
                                    text = annotatedSnippet,
                                    fontSize = 13.sp,
                                    lineHeight = 18.sp,
                                    maxLines = 3,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/**
 * Sculpted 3D Optical-Lens Empty / No-Match State Card for `SearchSheet`.
 */
@Composable
private fun Spatial3DOpticalLensStateCard(
    title: String,
    subtitle: String,
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(22.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp)
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 14f * density
                    rotationX = 3.5f
                }
            }
            .clip(shape)
            .background(palette.surfaceAlt.copy(alpha = 0.68f))
            .border(1.dp, palette.glassBorder, shape)
            .opticalGlassBevel(palette = palette, cornerRadius = 22.dp)
            .padding(horizontal = 22.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        // Custom 3D Refractive Magnifying Lens Emblem (ZERO allocations in onDrawBehind!)
        Box(
            modifier = Modifier
                .size(52.dp)
                .drawWithCache {
                    val cx = size.width * 0.44f
                    val cy = size.height * 0.44f
                    val r = size.width * 0.27f
                    val lensFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            cx - r * 0.3f,
                            cy - r * 0.3f,
                            r * 1.4f,
                            intArrayOf(
                                Color.White.copy(alpha = 0.55f).toArgb(),
                                palette.playbackAccent.copy(alpha = 0.26f).toArgb(),
                                palette.auroraSecondary.copy(alpha = 0.16f).toArgb()
                            ),
                            floatArrayOf(0f, 0.55f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    val rimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 2.4.dp.toPx()
                        color = palette.playbackAccent.toArgb()
                    }
                    val handlePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        strokeWidth = 3.4.dp.toPx()
                        strokeCap = android.graphics.Paint.Cap.ROUND
                        color = palette.auroraSecondary.toArgb()
                    }
                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        native.drawCircle(cx, cy, r, lensFillPaint)
                        native.drawCircle(cx, cy, r, rimPaint)
                        native.drawLine(
                            cx + r * 0.72f,
                            cy + r * 0.72f,
                            size.width * 0.84f,
                            size.height * 0.84f,
                            handlePaint
                        )
                    }
                }
        )
        Text(
            text = title,
            fontFamily = FontFamily.Serif,
            fontSize = 16.sp,
            fontWeight = FontWeight.Bold,
            color = palette.text,
            textAlign = TextAlign.Center
        )
        Text(
            text = subtitle,
            fontSize = 12.5.sp,
            lineHeight = 18.sp,
            color = palette.textMuted,
            textAlign = TextAlign.Center
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppearanceAndExportSheet(
    preferences: ReaderPreferences,
    exportState: ExportUiState,
    onSelectTheme: (ReaderThemeId) -> Unit,
    onFontSizeChange: (Float) -> Unit,
    onLineHeightChange: (Float) -> Unit,
    onUseSerifChange: (Boolean) -> Unit,
    onKeepScreenOnChange: (Boolean) -> Unit,
    onRequestExportWav: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onDismiss: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    val orbClock = rememberPhononShaderClock(
        mode = when {
            reducedMotion -> ShaderClockMode.SUSPENDED
            exportState.isExporting -> ShaderClockMode.FULL_RATE
            else -> ShaderClockMode.AMBIENT_30FPS
        }
    )

    SpatialGlassSheetShell(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(15.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.spatial_studio_typography),
                        fontFamily = FontFamily.Serif,
                        fontSize = 21.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.text
                    )
                    Text(
                        text = stringResource(R.string.palette_summary, stringResource(palette.label), stringResource(palette.tagline)),
                        fontSize = 11.5.sp,
                        color = palette.playbackAccent
                    )
                }
                IridescentPaletteGemButton(
                    palette = palette,
                    showLabel = false,
                    modifier = Modifier.size(48.dp),
                    gemSize = 34.dp,
                    shaderClock = orbClock,
                    onClick = { onSelectTheme(ReaderPalettes.nextPaletteId(preferences.theme)) }
                )
            }

            SettingsPaletteGrid(
                selectedTheme = preferences.theme,
                reducedMotion = reducedMotion,
                onSelectTheme = onSelectTheme,
                maxColumns = 5
            )

            // Sculpted Optical Detent Slider: Font Size (14sp .. 30sp, 1sp detents)
            Column(
                modifier = Modifier.spatialStaggeredEntrance(index = 1, reducedMotion = reducedMotion),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(stringResource(R.string.font_size), fontSize = 13.sp, color = palette.textMuted)
                    Text(
                        stringResource(R.string.font_size_value, preferences.fontSizeSp.roundToInt()),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.playbackAccent
                    )
                }
                SculptedOpticalDetentSlider(
                    label = stringResource(R.string.font_size),
                    value = preferences.fontSizeSp,
                    minValue = 14f,
                    maxValue = 30f,
                    step = 1f,
                    detentTicks = 17,
                    reducedMotion = reducedMotion,
                    onValueChange = onFontSizeChange
                )
            }

            // Sculpted Optical Detent Slider: Line Spacing (1.25x .. 2.00x, 0.05x detents)
            Column(
                modifier = Modifier.spatialStaggeredEntrance(index = 2, reducedMotion = reducedMotion),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(stringResource(R.string.line_spacing), fontSize = 13.sp, color = palette.textMuted)
                    Text(
                        stringResource(R.string.speed_multiplier, preferences.lineHeightMultiplier),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.playbackAccent
                    )
                }
                SculptedOpticalDetentSlider(
                    label = stringResource(R.string.line_spacing),
                    value = preferences.lineHeightMultiplier,
                    minValue = 1.25f,
                    maxValue = 2.00f,
                    step = 0.05f,
                    detentTicks = 16,
                    reducedMotion = reducedMotion,
                    onValueChange = onLineHeightChange
                )
            }

            // Tactile 3D Magnetic Rocker Toggle: Serif Editorial Font
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .spatialStaggeredEntrance(index = 3, reducedMotion = reducedMotion),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(stringResource(R.string.serif_editorial_font), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = palette.text)
                    Text(stringResource(R.string.serif_description), fontSize = 11.5.sp, color = palette.textMuted)
                }
                Tactile3DMagneticRockerToggle(
                    label = stringResource(R.string.serif_editorial_font),
                    checked = preferences.useSerifFont,
                    reducedMotion = reducedMotion,
                    onCheckedChange = onUseSerifChange
                )
            }

            // Tactile 3D Magnetic Rocker Toggle: Keep Screen On While Reading
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .spatialStaggeredEntrance(index = 4, reducedMotion = reducedMotion),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(stringResource(R.string.keep_screen_on_while_reading), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = palette.text)
                    Text(stringResource(R.string.keep_screen_on_description), fontSize = 11.5.sp, color = palette.textMuted)
                }
                Tactile3DMagneticRockerToggle(
                    label = stringResource(R.string.keep_screen_on_while_reading),
                    checked = preferences.keepScreenOn,
                    reducedMotion = reducedMotion,
                    onCheckedChange = onKeepScreenOnChange
                )
            }

            HorizontalDivider(color = palette.border)

            // Liquid Wave-Fill 3D Orb for Chapter WAV Export Progress OR 3D Tactile Studio Action Capsules
            if (exportState.isExporting) {
                val wavFraction = if (exportState.total > 0) {
                    (exportState.done.toFloat() / exportState.total.toFloat()).coerceIn(0f, 1f)
                } else {
                    0f
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(palette.surfaceAlt)
                        .border(1.dp, palette.glassBorder, RoundedCornerShape(20.dp))
                        .opticalGlassBevel(palette = palette, cornerRadius = 20.dp)
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(68.dp)
                            .harmonicAcousticOrb(
                                primaryColor = palette.playbackAccent,
                                secondaryColor = palette.auroraSecondary,
                                timeProvider = orbClock::timeSeconds,
                                speakingEnergyProvider = { 0.85f },
                                modeProvider = { AcousticOrbMode.WAV_EXPORT },
                                progressProvider = { wavFraction }
                            ),
                        contentAlignment = Alignment.Center
                    ) {
                        Box(
                            modifier = Modifier
                                .background(
                                    color = palette.surface.copy(alpha = 0.86f),
                                    shape = RoundedCornerShape(50)
                                )
                                .border(
                                    width = 1.dp,
                                    color = palette.glassBorder,
                                    shape = RoundedCornerShape(50)
                                )
                                .padding(horizontal = 7.dp, vertical = 2.5.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = stringResource(R.string.percent, (wavFraction * 100f).roundToInt()),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                color = palette.text,
                                maxLines = 1
                            )
                        }
                    }
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            text = stringResource(R.string.synthesizing_chapter_wav),
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.text
                        )
                        Text(
                            text = stringResource(
                                if (exportState.usingFallback) R.string.export_sentence_fallback else R.string.export_sentence,
                                exportState.done, exportState.total
                            ),
                            fontSize = 12.sp,
                            color = palette.textMuted
                        )
                    }
                }
            } else {
                AdaptiveSettingsActions(
                    minInlineWidth = 270.dp,
                    modifier = Modifier.spatialStaggeredEntrance(index = 5, reducedMotion = reducedMotion)
                ) {
                    val capsuleShape = RoundedCornerShape(16.dp)
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .settingsPress(
                                directionalTiltYDeg = -8f,
                                pressedScale = 0.94f,
                                onClick = {
                                    onDismiss()
                                    onOpenServerSettings()
                                }
                            )
                            .clip(capsuleShape)
                            .background(palette.surfaceAlt)
                            .border(1.dp, palette.glassBorder, capsuleShape)
                            .opticalGlassBevel(palette = palette, cornerRadius = 16.dp)
                            .padding(horizontal = 12.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center
                    ) {
                        Icon(Icons.Rounded.Dns, contentDescription = null, tint = palette.accent, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.voice_settings), color = palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .settingsPress(
                                directionalTiltYDeg = 8f,
                                pressedScale = 0.94f,
                                onClick = {
                                    onDismiss()
                                    onRequestExportWav()
                                }
                            )
                            .clip(capsuleShape)
                            .background(palette.accent)
                            .border(1.dp, Color.White.copy(alpha = 0.28f), capsuleShape)
                            .opticalGlassBevel(palette = palette, cornerRadius = 16.dp)
                            .padding(horizontal = 12.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center
                    ) {
                        Icon(Icons.Rounded.Download, contentDescription = null, tint = palette.accentFg, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.export_wav), color = palette.accentFg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }
    }
}

/**
 * Sculpted Optical Detent Slider replacing stock Material `Slider`.
 * Features a recessed glass channel, micro-detent ticks, haptic detent feedback,
 * and a spring-inflating 3D refractive glass lens thumb (zero allocations in `onDrawBehind`!).
 */
@Composable
private fun SculptedOpticalDetentSlider(
    label: String,
    value: Float,
    minValue: Float,
    maxValue: Float,
    step: Float,
    detentTicks: Int,
    reducedMotion: Boolean,
    onValueChange: (Float) -> Unit
) {
    val palette = LocalReaderPalette.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val latestOnChange by rememberUpdatedState(onValueChange)
    var trackWidthPx by remember { mutableFloatStateOf(1f) }
    var lastQuantized by remember { mutableFloatStateOf(value) }
    val thumbInflate = remember { Animatable(0f) }

    val span = (maxValue - minValue).coerceAtLeast(0.001f)
    val fraction = ((value - minValue) / span).coerceIn(0f, 1f)

    fun updateValue(rawVal: Float): Boolean {
        val safeStep = step.coerceAtLeast(0.001f)
        val quantized = (minValue + ((rawVal - minValue) / safeStep).roundToInt() * safeStep)
            .coerceIn(minValue, maxValue)
        if (abs(quantized - lastQuantized) >= safeStep * 0.45f) {
            lastQuantized = quantized
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            latestOnChange(quantized)
            return true
        }
        return false
    }

    fun updateFromX(xPx: Float) {
        val pad = 14f
        val usable = (trackWidthPx - pad * 2f).coerceAtLeast(1f)
        val rawFrac = ((xPx - pad) / usable).coerceIn(0f, 1f)
        updateValue(minValue + rawFrac * span)
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(48.dp)
            .semantics {
                contentDescription = label
                progressBarRangeInfo = ProgressBarRangeInfo(value, minValue..maxValue, detentTicks - 2)
                setProgress(action = ::updateValue)
            }
            .onKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onKeyEvent false
                when (event.key) {
                    Key.DirectionLeft -> updateValue(value - step)
                    Key.DirectionRight -> updateValue(value + step)
                    else -> false
                }
            }
            .focusable()
            .onSizeChanged { trackWidthPx = it.width.toFloat().coerceAtLeast(1f) }
            .pointerInput(minValue, maxValue, step) {
                detectTapGestures { pos ->
                    updateFromX(pos.x)
                    if (!reducedMotion) {
                        scope.launch {
                            thumbInflate.snapTo(0.8f)
                            thumbInflate.animateTo(0f, spring(Spring.DampingRatioLowBouncy, Spring.StiffnessMedium))
                        }
                    }
                }
            }
            .pointerInput(minValue, maxValue, step) {
                detectHorizontalDragGestures(
                    onDragStart = { pos ->
                        updateFromX(pos.x)
                        scope.launch {
                            if (reducedMotion) thumbInflate.snapTo(1f)
                            else thumbInflate.animateTo(1f, spring(0.75f, 340f))
                        }
                    },
                    onHorizontalDrag = { change, _ ->
                        change.consume()
                        updateFromX(change.position.x)
                    },
                    onDragEnd = {
                        scope.launch {
                            if (reducedMotion) thumbInflate.snapTo(0f)
                            else thumbInflate.animateTo(0f, spring(Spring.DampingRatioLowBouncy, Spring.StiffnessMedium))
                        }
                    },
                    onDragCancel = {
                        scope.launch { thumbInflate.animateTo(0f, spring()) }
                    }
                )
            }
            .drawWithCache {
                val channelH = 8.dp.toPx()
                val cy = size.height * 0.5f
                val thumbBaseR = 9.dp.toPx()
                val channelRect = RectF()
                val fillRect = RectF()
                val thumbMatrix = Matrix()

                val channelPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.bg.copy(alpha = if (palette.isDark) 0.65f else 0.75f).toArgb()
                }
                val channelRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.dp.toPx()
                    color = palette.border.toArgb()
                }
                val activeFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = LinearGradient(
                        0f,
                        0f,
                        size.width.coerceAtLeast(1f),
                        0f,
                        intArrayOf(palette.accent.toArgb(), palette.playbackAccent.toArgb(), palette.auroraSecondary.toArgb()),
                        floatArrayOf(0f, 0.65f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val tickActivePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.accentFg.copy(alpha = 0.70f).toArgb()
                }
                val tickIdlePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.textMuted.copy(alpha = 0.45f).toArgb()
                }
                val thumbLensGrad = RadialGradient(
                    -2.5.dp.toPx(),
                    -2.5.dp.toPx(),
                    thumbBaseR * 2.0f,
                    intArrayOf(
                        Color.White.copy(alpha = 0.88f).toArgb(),
                        palette.playbackAccent.toArgb(),
                        palette.accent.toArgb()
                    ),
                    floatArrayOf(0f, 0.55f, 1f),
                    Shader.TileMode.CLAMP
                )
                val thumbLensPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = thumbLensGrad
                }
                val thumbRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.4.dp.toPx()
                    color = Color.White.copy(alpha = 0.85f).toArgb()
                }
                val thumbHaloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.copy(alpha = 0.28f).toArgb()
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    val inf = thumbInflate.value.coerceIn(0f, 1.25f)
                    val pad = thumbBaseR + 4.dp.toPx()
                    val usableW = (size.width - pad * 2f).coerceAtLeast(1f)
                    val thumbX = pad + usableW * fraction
                    val r = channelH * 0.5f

                    // Recessed optical glass track well
                    channelRect.set(pad, cy - r, pad + usableW, cy + r)
                    native.drawRoundRect(channelRect, r, r, channelPaint)
                    native.drawRoundRect(channelRect, r, r, channelRimPaint)

                    // Luminous active progress fill
                    fillRect.set(pad, cy - r, thumbX.coerceAtLeast(pad + channelH), cy + r)
                    native.drawRoundRect(fillRect, r, r, activeFillPaint)

                    // Precision optical detent micro-dots
                    val ticks = min(detentTicks.coerceAtLeast(2), 24)
                    for (i in 0 until ticks) {
                        val tf = i.toFloat() / (ticks - 1)
                        val tx = pad + usableW * tf
                        native.drawCircle(
                            tx,
                            cy,
                            1.2.dp.toPx(),
                            if (tx <= thumbX + 0.5f) tickActivePaint else tickIdlePaint
                        )
                    }

                    // 3D Refractive Glass Thumb Jewel
                    val liveR = thumbBaseR * (1f + 0.22f * inf)
                    native.drawCircle(thumbX, cy, liveR * 1.45f, thumbHaloPaint)
                    thumbMatrix.reset()
                    thumbMatrix.setTranslate(thumbX, cy)
                    thumbLensGrad.setLocalMatrix(thumbMatrix)
                    native.drawCircle(thumbX, cy, liveR, thumbLensPaint)
                    native.drawCircle(thumbX, cy, liveR, thumbRimPaint)
                }
            }
    )
}

/**
 * Tactile 3D Magnetic Rocker Toggle replacing stock Material `Switch`.
 * Rocks physically in 3D (`rotationY`) as the luminous glass jewel snaps magnetically across the well.
 */
@Composable
private fun Tactile3DMagneticRockerToggle(
    label: String,
    checked: Boolean,
    reducedMotion: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    val palette = LocalReaderPalette.current
    val progress = remember { Animatable(if (checked) 1f else 0f) }

    LaunchedEffect(checked, reducedMotion) {
        val target = if (checked) 1f else 0f
        if (reducedMotion) {
            progress.snapTo(target)
        } else {
            progress.animateTo(
                targetValue = target,
                animationSpec = spring(
                    dampingRatio = Spring.DampingRatioLowBouncy,
                    stiffness = Spring.StiffnessMedium
                )
            )
        }
    }

    val trackW = 54.dp
    val trackH = 30.dp
    val travelPx = with(LocalDensity.current) { (trackW - trackH).toPx() }

    Box(
        modifier = Modifier
            .size(width = trackW, height = 48.dp)
            .semantics {
                contentDescription = label
                toggleableState = ToggleableState(checked)
            }
            .settingsPress(
                directionalTiltYDeg = if (checked) -12f else 12f,
                pressedScale = 0.92f,
                controlRole = Role.Switch,
                onClick = { onCheckedChange(!checked) }
            ),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(width = trackW, height = trackH)
                .graphicsLayer {
                    if (!reducedMotion) {
                        val p = progress.value
                        cameraDistance = 12f * density
                        // Subtle 3D magnetic rocker tilt toward active pole
                        rotationY = (p - 0.5f) * 16f
                    }
                }
                .clip(CircleShape)
                .background(if (checked) palette.playbackAccent.copy(alpha = 0.28f) else palette.bg.copy(alpha = 0.55f))
                .border(
                    width = 1.2.dp,
                    color = if (checked) palette.playbackAccent else palette.border,
                    shape = CircleShape
                )
                .padding(3.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            Box(
                modifier = Modifier
                    .size(24.dp)
                    .graphicsLayer {
                        translationX = travelPx * progress.value.coerceIn(-0.08f, 1.08f)
                    }
                    .clip(CircleShape)
                    .background(if (checked) palette.playbackAccent else palette.surfaceAlt)
                    .border(
                        width = 1.dp,
                        color = Color.White.copy(alpha = if (checked) 0.72f else 0.30f),
                        shape = CircleShape
                    )
            )
        }
    }
}

@Composable
private fun SettingsPaletteGrid(
    selectedTheme: ReaderThemeId,
    reducedMotion: Boolean,
    onSelectTheme: (ReaderThemeId) -> Unit,
    maxColumns: Int = 3
) {
    val palette = LocalReaderPalette.current
    val gap = 8.dp
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val minCardWidth = 98.dp * LocalDensity.current.fontScale.coerceAtLeast(1f)
        val columns = ((maxWidth + gap) / (minCardWidth + gap)).toInt().coerceIn(1, maxColumns)
        Column(verticalArrangement = Arrangement.spacedBy(gap)) {
            ReaderPalettes.all.chunked(columns).forEachIndexed { index, options ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion),
                    horizontalArrangement = Arrangement.spacedBy(gap)
                ) {
                    options.forEach { option ->
                        Theme3DSelectorCard(
                            option = option,
                            selected = selectedTheme == option.id,
                            activeAccent = palette.accent,
                            reducedMotion = reducedMotion,
                            onClick = { onSelectTheme(option.id) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                    repeat(columns - options.size) {
                        Spacer(Modifier.weight(1f))
                    }
                }
            }
        }
    }
}

/**
 * Multi-Plane 3D Theme Selector Card with 3 internal parallax-elevated miniature preview layers:
 * Plane 1: Recessed `option.bg` backdrop well
 * Plane 2: Floating `option.readerBg` miniature page sheet with `"Aa"` serif glyph & text micro-lines
 * Plane 3: Elevated `option.highlightBg` luminous sentence highlight pill + check jewel
 */
@Composable
private fun Theme3DSelectorCard(
    option: ReaderPalette,
    selected: Boolean,
    activeAccent: Color,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val tiltProgress = remember { Animatable(if (selected) 1f else 0f) }
    LaunchedEffect(selected, reducedMotion) {
        val target = if (selected) 1f else 0f
        if (reducedMotion) {
            tiltProgress.snapTo(target)
        } else {
            tiltProgress.animateTo(
                targetValue = target,
                animationSpec = spring(dampingRatio = 0.70f, stiffness = 280f)
            )
        }
    }

    val outerShape = RoundedCornerShape(17.dp)
    val sheetShape = RoundedCornerShape(11.dp)

    Column(
        modifier = modifier
            .heightIn(min = 108.dp)
            .semantics { this.selected = selected }
            .graphicsLayer {
                val p = tiltProgress.value
                if (!reducedMotion && p != 0f) {
                    cameraDistance = 12f * density
                    rotationX = -10f * p
                    rotationY = 7f * p
                    val s = 1f + 0.045f * p
                    scaleX = s
                    scaleY = s
                    translationY = -3.dp.toPx() * p
                }
            }
            .settingsPress(
                pressPitchXDeg = 8f,
                pressedScale = 0.93f,
                onClick = onClick
            )
            // Plane 1: Recessed outer theme backdrop well
            .clip(outerShape)
            .background(option.bg)
            .border(
                width = if (selected) 2.dp else 1.dp,
                color = if (selected) activeAccent else option.border,
                shape = outerShape
            )
            .padding(horizontal = 5.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceBetween
    ) {
        // Plane 2: Floating miniature reader page sheet
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .graphicsLayer {
                    val p = tiltProgress.value
                    if (!reducedMotion) {
                        translationX = p * 1.5.dp.toPx()
                        translationY = -p * 1.8.dp.toPx()
                    }
                }
                .clip(sheetShape)
                .background(option.readerBg)
                .border(0.8.dp, option.border, sheetShape)
                .padding(horizontal = 6.dp, vertical = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Text(
                    text = stringResource(R.string.type_sample),
                    fontFamily = FontFamily.Serif,
                    fontSize = 15.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = option.readerFg
                )
                if (selected) {
                    Icon(
                        imageVector = Icons.Rounded.CheckCircle,
                        contentDescription = null,
                        tint = option.accent,
                        modifier = Modifier.size(12.dp)
                    )
                }
            }
            // Tri-tone chromatic aurora & foil gems
            Row(
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(option.accent)
                )
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(option.accentSecondary)
                )
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(option.foilAccent)
                )
            }
            // Plane 3: Elevated miniature spoken sentence lens pill
            Box(
                modifier = Modifier
                    .graphicsLayer {
                        val p = tiltProgress.value
                        if (!reducedMotion) {
                            val s = 1f + 0.08f * p
                            scaleX = s
                            scaleY = s
                            translationX = p * 2.2.dp.toPx()
                        }
                    }
                    .width(34.dp)
                    .height(4.5.dp)
                    .clip(CircleShape)
                    .background(option.highlightBg)
                    .border(0.6.dp, option.playbackAccent.copy(alpha = 0.7f), CircleShape)
            )
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 26.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = stringResource(option.label),
                fontSize = 10.sp,
                lineHeight = 13.sp,
                letterSpacing = (-0.1).sp,
                fontWeight = if (selected) FontWeight.Bold else FontWeight.SemiBold,
                color = if (selected) option.text else option.textMuted,
                textAlign = TextAlign.Center
            )
        }
    }
}

/**
 * Jewel-Like 3D Iridescent Faceted Palette Gem Button for quick access to the 9-Palette Studio
 * directly from `LibraryScreen`'s top studio bar and `ReaderScreen`'s floating header bar.
 *
 * Pre-allocates all 8 octagonal prism facet `Path`s and `Paint`s inside `drawWithCache`
 * so `onDrawBehind` executes with ZERO object allocations!
 */
@Composable
fun IridescentPaletteGemButton(
    palette: ReaderPalette,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    showLabel: Boolean = false,
    gemSize: Dp = 32.dp,
    shaderClock: ShaderTimeSource? = null,
    parallaxState: SpatialParallaxState? = null
) {
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val pillShape = CircleShape
    val paletteAction = stringResource(R.string.theme)

    Row(
        modifier = modifier
            .semantics { contentDescription = paletteAction }
            .settingsPress(
                directionalTiltYDeg = 10f,
                pressPitchXDeg = 9f,
                pressedScale = 0.90f,
                onClick = onClick
            )
            .clip(pillShape)
            .background(palette.surfaceAlt.copy(alpha = 0.88f))
            .border(1.dp, palette.foilAccent.copy(alpha = 0.52f), pillShape)
            .then(
                if (shaderClock != null && parallaxState != null) {
                    Modifier.opticalGlassBevel(
                        palette = palette,
                        cornerRadius = 20.dp,
                        timeProvider = shaderClock::timeSeconds,
                        tiltXProvider = parallaxState::tiltX,
                        tiltYProvider = parallaxState::tiltY,
                        accentOverride = palette.foilAccent
                    )
                } else {
                    Modifier
                }
            )
            .padding(
                start = if (showLabel) 6.dp else 4.dp,
                end = if (showLabel) 11.dp else 4.dp,
                top = 4.dp,
                bottom = 4.dp
            ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)
    ) {
        Box(
            modifier = Modifier
                .size(gemSize - 8.dp)
                .drawWithCache {
                    val cx = size.width * 0.5f
                    val cy = size.height * 0.5f
                    val outerR = minOf(size.width, size.height) * 0.48f
                    val tableR = outerR * 0.48f
                    val sides = 8

                    val facetPaths = Array(sides) { Path() }
                    val tablePath = Path()
                    for (i in 0 until sides) {
                        val a0 = (i.toFloat() / sides) * 2f * PI.toFloat() - PI.toFloat() * 0.5f
                        val a1 = ((i + 1).toFloat() / sides) * 2f * PI.toFloat() - PI.toFloat() * 0.5f
                        val ox0 = cx + cos(a0) * outerR
                        val oy0 = cy + sin(a0) * outerR
                        val ox1 = cx + cos(a1) * outerR
                        val oy1 = cy + sin(a1) * outerR
                        val ix0 = cx + cos(a0) * tableR
                        val iy0 = cy + sin(a0) * tableR
                        val ix1 = cx + cos(a1) * tableR
                        val iy1 = cy + sin(a1) * tableR

                        facetPaths[i].apply {
                            moveTo(ix0, iy0)
                            lineTo(ox0, oy0)
                            lineTo(ox1, oy1)
                            lineTo(ix1, iy1)
                            close()
                        }
                        if (i == 0) tablePath.moveTo(ix0, iy0) else tablePath.lineTo(ix0, iy0)
                    }
                    tablePath.close()

                    val facetColors = intArrayOf(
                        palette.accent.toArgb(),
                        palette.accentSecondary.toArgb(),
                        palette.foilAccent.toArgb(),
                        palette.auroraTertiary.toArgb(),
                        palette.playbackAccent.toArgb(),
                        palette.auroraSecondary.toArgb(),
                        palette.foilAccent.toArgb(),
                        palette.accentSecondary.toArgb()
                    )
                    val facetPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.FILL
                    }
                    val tablePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            cx - tableR,
                            cy - tableR,
                            cx + tableR,
                            cy + tableR,
                            intArrayOf(
                                Color.White.copy(alpha = 0.92f).toArgb(),
                                palette.foilAccent.toArgb(),
                                palette.accent.toArgb()
                            ),
                            floatArrayOf(0f, 0.45f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    val strutPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 0.8.dp.toPx()
                        color = Color.White.copy(alpha = 0.62f).toArgb()
                    }

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        val t = if (reducedMotion || shaderClock == null) 0f else shaderClock.timeSeconds()
                        val save = native.save()
                        if (!reducedMotion && shaderClock != null) {
                            native.rotate(sin(t * 0.9f) * 14f, cx, cy)
                        }
                        for (i in 0 until sides) {
                            facetPaint.color = facetColors[i]
                            val shimmer = if (reducedMotion || shaderClock == null) {
                                0.88f
                            } else {
                                0.68f + 0.32f * (0.5f + 0.5f * sin(t * 2.4f + i * 0.78f))
                            }
                            facetPaint.alpha = (shimmer * 255f).toInt().coerceIn(120, 255)
                            native.drawPath(facetPaths[i], facetPaint)
                            native.drawPath(facetPaths[i], strutPaint)
                        }
                        native.drawPath(tablePath, tablePaint)
                        native.drawPath(tablePath, strutPaint)
                        native.restoreToCount(save)
                    }
                }
        )

        if (showLabel) {
            Text(
                text = stringResource(palette.label).substringBefore(" "),
                fontSize = 11.5.sp,
                fontWeight = FontWeight.Bold,
                color = palette.text,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/**
 * Floating 3D Spatial Palette Studio Modal accessible from both `LibraryScreen` and `ReaderScreen`.
 * Showcases the art-directed creative palettes in an adaptive 3D gallery beneath a live
 * morphing Tri-Aurora & Constellation preview banner.
 */
@Composable
fun Spatial3DPaletteStudioModal(
    selectedTheme: ReaderThemeId,
    onSelectTheme: (ReaderThemeId) -> Unit,
    onDismiss: () -> Unit,
    shaderClock: ShaderTimeSource? = null,
    parallaxState: SpatialParallaxState? = null
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val localClock = shaderClock ?: rememberPhononShaderClock(
        mode = if (reducedMotion) ShaderClockMode.SUSPENDED else ShaderClockMode.AMBIENT_30FPS
    )
    val parallax = parallaxState ?: rememberSpatialParallaxState(enabled = !reducedMotion)

    val entrance = remember { Animatable(if (reducedMotion) 1f else 0f) }
    LaunchedEffect(reducedMotion) {
        if (reducedMotion) {
            entrance.snapTo(1f)
        } else {
            entrance.animateTo(
                targetValue = 1f,
                animationSpec = spring(dampingRatio = 0.74f, stiffness = 300f)
            )
        }
    }

    val modalShape = RoundedCornerShape(28.dp)
    val previewShape = RoundedCornerShape(20.dp)

    AdaptiveSettingsDialog(
        onDismiss = onDismiss,
        surface = Modifier
            .graphicsLayer {
                val p = entrance.value
                alpha = p.coerceIn(0f, 1f)
                if (!reducedMotion) {
                    cameraDistance = 15f * density
                    val inv = 1f - p
                    rotationX = inv * 14f - parallax.tiltY() * 2.2f
                    rotationY = parallax.tiltX() * 2.2f
                    val s = 0.91f + 0.09f * p
                    scaleX = s
                    scaleY = s
                    translationY = inv * 22.dp.toPx()
                }
            }
            .clip(modalShape)
            .background(palette.surface)
            .border(1.dp, palette.glassBorder, modalShape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 28.dp,
                timeProvider = localClock::timeSeconds,
                tiltXProvider = parallax::tiltX,
                tiltYProvider = parallax::tiltY,
                accentOverride = palette.foilAccent
            ),
        bodyPadding = 16.dp
    ) {
        // Live Morphing Tri-Aurora & Constellation Showcase Header Stage
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .clip(previewShape)
                .acousticNebulaBackdrop(
                    palette = palette,
                    timeProvider = localClock::timeSeconds,
                    speakingEnergyProvider = { 0.42f },
                    tiltXProvider = parallax::tiltX,
                    tiltYProvider = parallax::tiltY
                )
                .floatingConstellationParticles(
                    palette = palette,
                    timeProvider = localClock::timeSeconds,
                    speakingEnergyProvider = { 0.42f },
                    tiltXProvider = parallax::tiltX,
                    tiltYProvider = parallax::tiltY,
                    reducedMotion = reducedMotion
                )
                .border(1.dp, palette.foilAccent.copy(alpha = 0.45f), previewShape)
                .padding(horizontal = 16.dp, vertical = 14.dp)
        ) {
            AdaptiveSettingsActions(minInlineWidth = 265.dp) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(3.dp)
                ) {
                    Text(
                        text = stringResource(R.string.palette_heading),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 1.6.sp,
                        color = palette.foilAccent
                    )
                    Text(
                        text = stringResource(palette.label),
                        fontFamily = FontFamily.Serif,
                        fontSize = 21.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.text
                    )
                    Text(
                        text = stringResource(palette.tagline),
                        fontSize = 12.sp,
                        color = palette.textMuted
                    )
                }

                // Quick Cycle Next Gem Action
                Row(
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .settingsPress(
                            directionalTiltYDeg = 10f,
                            pressedScale = 0.92f,
                            onClick = { onSelectTheme(ReaderPalettes.nextPaletteId(selectedTheme)) }
                        )
                        .clip(CircleShape)
                        .background(palette.accent)
                        .border(1.dp, Color.White.copy(alpha = 0.34f), CircleShape)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Text(
                        text = stringResource(R.string.next_gem),
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.accentFg
                    )
                }
            }
        }

        SettingsPaletteGrid(
            selectedTheme = selectedTheme,
            reducedMotion = reducedMotion,
            onSelectTheme = onSelectTheme
        )

        // Done Capsule
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .settingsPress(
                    pressedScale = 0.95f,
                    onClick = onDismiss
                )
                .clip(CircleShape)
                .background(palette.surfaceAlt)
                .border(1.dp, palette.glassBorder, CircleShape),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = stringResource(R.string.keep_palette, stringResource(palette.label)),
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                textAlign = TextAlign.Center,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                color = palette.text
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpeedSheet(
    currentSpeed: Float,
    onSpeedChange: (Float) -> Unit,
    onDismiss: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val presets = listOf(0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f)

    SpatialGlassSheetShell(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(Modifier.weight(1f).padding(end = 8.dp)) {
                    Text(
                        text = stringResource(R.string.narration_speed),
                        fontFamily = FontFamily.Serif,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.text
                    )
                    Text(
                        text = stringResource(R.string.speed_description),
                        fontSize = 12.sp,
                        color = palette.textMuted
                    )
                }
                Text(
                    text = stringResource(R.string.speed_multiplier, currentSpeed),
                    fontSize = 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.playbackAccent
                )
            }

            TactileRotarySpeedArcDial(
                currentSpeed = currentSpeed,
                onSpeedChange = onSpeedChange,
                dialHeight = 148.dp
            )

            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                presets.forEach { speed ->
                    val selected = abs(currentSpeed - speed) < 0.03f
                    val pillShape = RoundedCornerShape(13.dp)
                    Box(
                        modifier = Modifier
                            .widthIn(min = 48.dp)
                            .heightIn(min = 48.dp)
                            .settingsPress(
                                pressedScale = 0.92f,
                                onClick = { onSpeedChange(speed) }
                            )
                            .clip(pillShape)
                            .background(if (selected) palette.playbackAccent else palette.surfaceAlt)
                            .border(
                                width = 1.dp,
                                color = if (selected) Color.White.copy(alpha = 0.35f) else palette.border,
                                shape = pillShape
                            )
                            .padding(horizontal = 6.dp, vertical = 10.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = stringResource(R.string.speed_preset, speed),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (selected) palette.accentFg else palette.text
                        )
                    }
                }
            }
        }
    }
}

/**
 * 3D Spatial Glass Manuscript Composer (`QuickReadDialog`):
 * - Custom 3D spatial modal with spring Z-pitch entrance & `opticalGlassBevel`
 * - One-tap 3D `Paste from Clipboard` chip (`LocalClipboardManager`)
 * - Live word count & estimated listening-minutes badge
 * - Recessed optical glass input wells & tactile 3D launch capsule
 */
@Suppress("DEPRECATION")
@Composable
fun QuickReadDialog(
    onConfirm: (title: String, text: String) -> Unit,
    onDismiss: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val parallax = rememberSpatialParallaxState(enabled = !reducedMotion)
    val clipboardManager = LocalClipboardManager.current
    val haptic = LocalHapticFeedback.current

    var title by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }

    val stats = remember(text) { Spatial3DMath.estimateManuscriptStats(text) }

    val entrance = remember { Animatable(if (reducedMotion) 1f else 0f) }
    LaunchedEffect(reducedMotion) {
        if (reducedMotion) {
            entrance.snapTo(1f)
        } else {
            entrance.animateTo(
                targetValue = 1f,
                animationSpec = spring(dampingRatio = 0.74f, stiffness = 300f)
            )
        }
    }

    val modalShape = RoundedCornerShape(28.dp)
    val wellColors = OutlinedTextFieldDefaults.colors(
        focusedBorderColor = palette.playbackAccent,
        unfocusedBorderColor = palette.border,
        focusedContainerColor = palette.bg.copy(alpha = if (palette.isDark) 0.56f else 0.70f),
        unfocusedContainerColor = palette.bg.copy(alpha = if (palette.isDark) 0.44f else 0.55f),
        focusedTextColor = palette.text,
        unfocusedTextColor = palette.text,
        focusedLabelColor = palette.playbackAccent,
        unfocusedLabelColor = palette.textMuted
    )

    AdaptiveSettingsDialog(
        onDismiss = onDismiss,
        surface = Modifier
            .graphicsLayer {
                val p = entrance.value
                alpha = p.coerceIn(0f, 1f)
                if (!reducedMotion) {
                    cameraDistance = 15f * density
                    val inv = 1f - p
                    rotationX = inv * 14f - parallax.tiltY() * 2.2f
                    rotationY = parallax.tiltX() * 2.2f
                    val s = 0.91f + 0.09f * p
                    scaleX = s
                    scaleY = s
                    translationY = inv * 22.dp.toPx()
                }
            }
            .clip(modalShape)
            .background(palette.bg)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, modalShape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 28.dp,
                tiltXProvider = parallax::tiltX,
                tiltYProvider = parallax::tiltY
            ),
        bodyPadding = 16.dp
    ) { availableHeight ->
        // Header + Live Word Count & Estimated Listening-Minutes Badge
        AdaptiveSettingsActions(minInlineWidth = 290.dp) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.weight(1f)
            ) {
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(palette.playbackAccent.copy(alpha = 0.16f))
                        .border(1.dp, palette.playbackAccent.copy(alpha = 0.45f), RoundedCornerShape(12.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.Notes,
                        contentDescription = null,
                        tint = palette.playbackAccent,
                        modifier = Modifier.size(19.dp)
                    )
                }
                Column {
                    Text(
                        text = stringResource(R.string.manuscript_composer),
                        fontFamily = FontFamily.Serif,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.text
                    )
                    Text(
                        text = stringResource(R.string.composer_subtitle),
                        fontSize = 11.5.sp,
                        color = palette.textMuted
                    )
                }
            }

            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(palette.highlightBg)
                    .border(1.dp, palette.playbackAccent.copy(alpha = 0.45f), CircleShape)
                    .padding(horizontal = 10.dp, vertical = 5.dp)
            ) {
                Text(
                    text = if (stats.wordCount == 0) {
                        stringResource(R.string.zero_words)
                    } else {
                        pluralStringResource(R.plurals.composer_stats, stats.wordCount, stats.wordCount, stats.estimatedMinutes)
                    },
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.highlightFg
                )
            }
        }

        // One-Tap 3D Paste from Clipboard Chip + Optional Clear Pill
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .settingsPress(
                        directionalTiltYDeg = -8f,
                        pressedScale = 0.93f,
                        onClick = {
                            val clipText = clipboardManager.getText()?.text?.trim().orEmpty()
                            if (clipText.isNotEmpty()) {
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                text = clipText
                                if (title.isBlank()) {
                                    val firstLine = clipText.lineSequence()
                                        .map { it.trim() }
                                        .firstOrNull { it.isNotEmpty() }
                                        .orEmpty()
                                    if (firstLine.length in 3..64) {
                                        title = firstLine
                                    }
                                }
                            }
                        }
                    )
                    .clip(CircleShape)
                    .background(palette.surfaceAlt)
                    .border(1.dp, palette.playbackAccent.copy(alpha = 0.50f), CircleShape)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.ContentPaste,
                    contentDescription = null,
                    tint = palette.playbackAccent,
                    modifier = Modifier.size(15.dp)
                )
                Text(
                    text = stringResource(R.string.paste_from_clipboard),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.text
                )
            }

            if (text.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .settingsPress(
                            pressedScale = 0.92f,
                            onClick = { text = "" }
                        )
                        .clip(CircleShape)
                        .background(palette.surfaceAlt.copy(alpha = 0.7f))
                        .border(1.dp, palette.border, CircleShape)
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Clear,
                        contentDescription = null,
                        tint = palette.textMuted,
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = stringResource(R.string.action_clear),
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textMuted
                    )
                }
            }
        }

        // Recessed Optical Glass Input Wells
        OutlinedTextField(
            value = title,
            onValueChange = { title = it },
            label = { Text(stringResource(R.string.edition_title_optional)) },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
            shape = RoundedCornerShape(16.dp),
            colors = wellColors,
            modifier = Modifier.fillMaxWidth()
        )
        val largeText = LocalDensity.current.fontScale >= 1.5f
        val shortViewport = availableHeight < 180.dp
        OutlinedTextField(
            value = text,
            onValueChange = { text = it },
            label = { Text(stringResource(R.string.composer_body_hint)) },
            minLines = if (shortViewport) 1 else if (largeText) 2 else 5,
            maxLines = if (shortViewport) 1 else if (largeText) 4 else 9,
            shape = RoundedCornerShape(16.dp),
            colors = wellColors,
            modifier = Modifier.fillMaxWidth()
        )

        // Bottom Tactile 3D Cancel & Launch Capsules
        val canLaunch = text.isNotBlank()
        AdaptiveSettingsActions(minInlineWidth = 290.dp) {
            Box(
                modifier = Modifier
                    .weight(0.70f)
                    .heightIn(min = 48.dp)
                    .settingsPress(
                        directionalTiltYDeg = -8f,
                        pressedScale = 0.94f,
                        onClick = onDismiss
                    )
                    .clip(CircleShape)
                    .background(palette.surfaceAlt)
                    .border(1.dp, palette.glassBorder, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = stringResource(R.string.cancel),
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
                    textAlign = TextAlign.Center,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.textMuted
                )
            }

            Row(
                modifier = Modifier
                    .weight(1.50f)
                    .heightIn(min = 48.dp)
                    .settingsPress(
                        enabled = canLaunch,
                        directionalTiltYDeg = 8f,
                        pressedScale = 0.94f,
                        onClick = { if (canLaunch) onConfirm(title, text) }
                    )
                    .clip(CircleShape)
                    .background(if (canLaunch) palette.accent else palette.surfaceAlt.copy(alpha = 0.55f))
                    .border(
                        width = 1.dp,
                        color = if (canLaunch) Color.White.copy(alpha = 0.30f) else palette.border,
                        shape = CircleShape
                    )
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.PlayArrow,
                    contentDescription = null,
                    tint = if (canLaunch) palette.accentFg else palette.textMuted,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(5.dp))
                Text(
                    text = stringResource(R.string.open_in_spatial_reader),
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (canLaunch) palette.accentFg else palette.textMuted,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f, fill = false)
                )
            }
        }
    }
}
