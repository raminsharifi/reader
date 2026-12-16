package com.phonon.reader.ui.screens

import android.graphics.Bitmap
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListItemInfo
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.BookmarkBorder
import androidx.compose.material.icons.rounded.Bookmarks
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.DocumentScanner
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.FastRewind
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.R
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.PdfViewMode
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.playback.PlaybackState
import com.phonon.reader.ui.ExportUiState
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.components.IridescentPaletteGemButton
import com.phonon.reader.ui.components.displayName
import com.phonon.reader.ui.motion.PageTurnTransform
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.motion.SpatialParallaxState
import com.phonon.reader.ui.motion.rememberSpatialParallaxState
import com.phonon.reader.ui.motion.tactile3DPress
import com.phonon.reader.ui.shaders.AcousticOrbMode
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.SpeechProsodyEnvelope
import com.phonon.reader.ui.shaders.harmonicAcousticOrb
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.shaders.rememberSpeechProsodyEnvelope
import com.phonon.reader.ui.theme.LocalReaderPalette
import com.phonon.reader.ui.theme.ReaderPalette
import androidx.window.core.layout.WindowHeightSizeClass
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

@Composable
fun ReaderScreen(
    document: ParsedDocument,
    preferences: ReaderPreferences,
    playbackState: PlaybackState,
    bookmarks: List<BookmarkEntry>,
    pdfBitmap: Bitmap?,
    pdfRenderFailed: Boolean,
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
    onDismissBanner: () -> Unit,
    exportState: ExportUiState = ExportUiState(),
    onSpeedChange: (Float) -> Unit = {},
    onScrubChunk: (Int) -> Unit = onSentenceClick,
    onOpenBookmarks: () -> Unit = onOpenToc,
    onRequestExportWav: () -> Unit = onOpenAppearance,
    onOpenPaletteStudio: () -> Unit = onOpenAppearance,
    shaderClock: ShaderTimeSource? = null,
    parallaxState: SpatialParallaxState? = null,
    prosodyEnvelope: SpeechProsodyEnvelope? = null,
    onSelectSection: (Int) -> Unit = {},
    onSelectBookmark: (BookmarkEntry) -> Unit = {},
    onRemoveBookmark: (BookmarkEntry) -> Unit = {},
    onPanelMinimizedChange: (Boolean) -> Unit = {}
) {
    val palette = LocalReaderPalette.current
    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    // Standalone post-pause ring-down gate when hosted without an external clock
    var localRingDown by remember { mutableStateOf(false) }
    var wasPlayingLocal by remember { mutableStateOf(playbackState.isPlaying) }
    LaunchedEffect(playbackState.isPlaying, reducedMotion) {
        if (playbackState.isPlaying) {
            wasPlayingLocal = true
            localRingDown = false
        } else if (wasPlayingLocal) {
            wasPlayingLocal = false
            if (!reducedMotion) {
                localRingDown = true
                delay(620L)
                localRingDown = false
            }
        }
    }

    val clockActive = !reducedMotion && (
        playbackState.isPlaying ||
            playbackState.isBuffering ||
            localRingDown ||
            isRunningOcr ||
            exportState.isExporting
        )
    val clock = shaderClock ?: rememberPhononShaderClock(active = clockActive)
    val parallax = parallaxState ?: rememberSpatialParallaxState(enabled = !reducedMotion)
    val prosody = prosodyEnvelope ?: rememberSpeechProsodyEnvelope(
        shaderClock = clock,
        isSpeaking = playbackState.isPlaying,
        isBuffering = playbackState.isBuffering,
        speed = preferences.speed,
        reducedMotion = reducedMotion
    )

    val windowSize = LocalReaderWindowSize.current
    val compactHeight = windowSize.height == WindowHeightSizeClass.COMPACT
    val fontScale = LocalDensity.current.fontScale
    val windowHeight = with(LocalDensity.current) { LocalWindowInfo.current.containerSize.height.toDp() }
    // Reserve enough reading space when the labels would otherwise need several rows.
    val requiresCompactDock = compactHeight || (windowHeight > 0.dp && windowHeight < 680.dp) ||
        windowSize.width == ReaderWindowWidth.CompactSmall || fontScale >= 1.5f ||
        (windowSize.width < ReaderWindowWidth.Medium && fontScale >= 1.3f)
    val compactDock = requiresCompactDock || preferences.playbackPanelMinimized
    val expanded = windowSize.width == ReaderWindowWidth.Expanded
    var navigationTab by rememberSaveable(document.metadata.uriString) {
        mutableStateOf<ReaderNavigationTab?>(ReaderNavigationTab.Contents)
    }
    val openContents: () -> Unit = {
        if (expanded) navigationTab = ReaderNavigationTab.Contents else onOpenToc()
    }
    val openBookmarks: () -> Unit = {
        if (expanded) navigationTab = ReaderNavigationTab.Bookmarks else onOpenBookmarks()
    }

    val section = document.sections.getOrNull(playbackState.sectionIndex) ?: document.sections.first()
    val isBookmarked = remember(bookmarks, playbackState.sectionIndex, playbackState.chunkIndex) {
        bookmarks.any {
            it.sectionIndex == playbackState.sectionIndex && it.chunkIndex == playbackState.chunkIndex
        }
    }

    val errorOrBanner = playbackState.errorMessage ?: bannerMessage

    // Interactive Dual-Leaf 3D Page-Turn Physics State (read strictly inside graphicsLayer / drawWithCache!)
    val pageTurnProgress = remember { Animatable(0f) }
    var isPdfZoomed by remember { mutableStateOf(false) }
    var showInlineRotaryDial by remember { mutableStateOf(false) }

    // Derived discrete turn direction (-1 = backward return, 0 = idle, +1 = forward curl) — zero per-frame recomps!
    val turnDirection by remember {
        derivedStateOf {
            val p = pageTurnProgress.value
            when {
                p < -0.002f -> 1
                p > 0.002f -> -1
                else -> 0
            }
        }
    }

    val canGoPrevSection = playbackState.sectionIndex > 0
    val canGoNextSection = playbackState.sectionIndex < document.totalSections - 1
    val nextSection = document.sections.getOrNull(playbackState.sectionIndex + 1)
    val prevSection = document.sections.getOrNull(playbackState.sectionIndex - 1)

    val triggerAnimatedSectionTurn: (Int) -> Unit = { direction ->
        // direction: +1 = next section (forward curl left), -1 = previous section (backward return right)
        val allowed = (direction > 0 && canGoNextSection) || (direction < 0 && canGoPrevSection)
        if (allowed) {
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            if (reducedMotion) {
                if (direction > 0) onNextSection() else onPreviousSection()
            } else {
                scope.launch {
                    val targetCurl = if (direction > 0) -0.94f else 0.94f
                    pageTurnProgress.animateTo(
                        targetValue = targetCurl,
                        animationSpec = spring(dampingRatio = 0.86f, stiffness = 340f)
                    )
                    if (direction > 0) onNextSection() else onPreviousSection()
                    pageTurnProgress.snapTo(0f)
                }
            }
        }
    }

    // 3D Flip Animation + Spring-Sliding Glass Indicator Pill for PDF view modes
    val isPdf = document.metadata.format == DocumentFormat.PDF
    val effectiveMode = if (isPdf) preferences.pdfViewMode else PdfViewMode.TEXT
    val modeFlipAngle = remember { Animatable(0f) }
    val pdfModePillSlot = remember { Animatable(effectiveMode.ordinal.toFloat()) }
    var previousPdfMode by remember { mutableStateOf(effectiveMode) }
    LaunchedEffect(effectiveMode, reducedMotion) {
        if (reducedMotion) {
            pdfModePillSlot.snapTo(effectiveMode.ordinal.toFloat())
            modeFlipAngle.snapTo(0f)
            previousPdfMode = effectiveMode
        } else {
            launch {
                pdfModePillSlot.animateTo(
                    targetValue = effectiveMode.ordinal.toFloat(),
                    animationSpec = spring(dampingRatio = 0.76f, stiffness = 320f)
                )
            }
            if (previousPdfMode != effectiveMode) {
                previousPdfMode = effectiveMode
                modeFlipAngle.snapTo(-76f)
                modeFlipAngle.animateTo(
                    targetValue = 0f,
                    animationSpec = spring(dampingRatio = 0.76f, stiffness = 290f)
                )
            }
        }
    }

    val sentenceBounds = remember(section, playbackState.chunkIndex) { mutableStateOf<SentenceBounds?>(null) }
    val listState = key(document.metadata.uriString) {
        rememberReaderTextListState(
            sentenceBounds = sentenceBounds,
            section = section,
            activeChunkIndex = playbackState.chunkIndex,
            isPdf = isPdf,
            showText = effectiveMode != PdfViewMode.PAGE,
            reducedMotion = reducedMotion
        )
    }

    val bookmarkPop = remember { Animatable(1f) }

    val latestCanPrev by rememberUpdatedState(canGoPrevSection)
    val latestCanNext by rememberUpdatedState(canGoNextSection)
    val latestNextSection by rememberUpdatedState(onNextSection)
    val latestPrevSection by rememberUpdatedState(onPreviousSection)

    val header: @Composable () -> Unit = {
        // Z-Plane 2: Levitating Spatial Top Header Capsule + Spring-Sliding 3D PDF Mode Bar + Warning Banner
        Column(
            modifier = Modifier
                .widthIn(max = 820.dp)
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            val headerShape = RoundedCornerShape(22.dp)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .drawLevitatingCapsuleShadow(
                        accent = palette.playbackAccent,
                        isDark = palette.isDark,
                        cornerRadius = 22.dp
                    )
                    .graphicsLayer {
                        if (!reducedMotion) {
                            cameraDistance = 16f * density
                            rotationX = -parallax.tiltY() * 1.8f
                            rotationY = parallax.tiltX() * 1.8f
                        }
                    }
                    .clip(headerShape)
                    .background(palette.readerBg)
                    .background(palette.glassSurface)
                    .border(1.dp, palette.glassBorder, headerShape)
                    .opticalGlassBevel(
                        palette = palette,
                        cornerRadius = 22.dp,
                        timeProvider = clock::timeSeconds,
                        tiltXProvider = parallax::tiltX,
                        tiltYProvider = parallax::tiltY
                    )
            ) {
                // Pointer-consuming surface barrier behind header buttons so taps/drags on title readout never bleed through
                Box(
                    modifier = Modifier
                        .matchParentSize()
                        .glassCapsulePointerBarrier()
                )
                val headerActions: @Composable () -> Unit = {
                    Spatial3DHeaderIconButton(
                        icon = Icons.Rounded.Search,
                        contentDescription = stringResource(R.string.action_search),
                        tint = palette.text,
                        tiltYDeg = -4f,
                        onClick = onOpenSearch
                    )
                    Box(
                        modifier = Modifier.graphicsLayer {
                            val s = bookmarkPop.value
                            scaleX = s
                            scaleY = s
                        }
                    ) {
                        Spatial3DHeaderIconButton(
                            icon = if (isBookmarked) Icons.Rounded.Bookmark else Icons.Rounded.BookmarkBorder,
                            contentDescription = if (isBookmarked) stringResource(R.string.remove_bookmark) else stringResource(R.string.add_bookmark),
                            tint = if (isBookmarked) palette.playbackAccent else palette.text,
                            tiltYDeg = 0f,
                            onClick = {
                                if (!reducedMotion) {
                                    scope.launch {
                                        bookmarkPop.snapTo(1.32f)
                                        bookmarkPop.animateTo(
                                            1f,
                                            spring(
                                                dampingRatio = Spring.DampingRatioLowBouncy,
                                                stiffness = Spring.StiffnessMedium
                                            )
                                        )
                                    }
                                }
                                onToggleBookmark()
                            }
                        )
                    }
                    Spatial3DHeaderIconButton(
                        icon = Icons.AutoMirrored.Rounded.List,
                        contentDescription = stringResource(R.string.contents),
                        tint = palette.text,
                        tiltYDeg = 6f,
                        onClick = openContents
                    )
                    if (!requiresCompactDock) {
                        IridescentPaletteGemButton(
                            modifier = Modifier.size(48.dp),
                            palette = palette,
                            onClick = onOpenPaletteStudio,
                            showLabel = false,
                            gemSize = 30.dp,
                            shaderClock = clock,
                            parallaxState = parallax
                        )
                        Spatial3DHeaderIconButton(
                            icon = Icons.Rounded.Tune,
                            contentDescription = stringResource(R.string.appearance_tools),
                            tint = palette.text,
                            tiltYDeg = 12f,
                            onClick = onOpenAppearance
                        )
                    }
                }
                Column(Modifier.padding(horizontal = 6.dp, vertical = 4.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Spatial3DHeaderIconButton(
                            icon = Icons.AutoMirrored.Rounded.ArrowBack,
                            contentDescription = stringResource(R.string.back_to_library),
                            tint = palette.text,
                            tiltYDeg = -12f,
                            onClick = onBack
                        )
                        Text(
                            text = document.metadata.title,
                            modifier = Modifier.weight(1f).padding(horizontal = 6.dp),
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.text,
                            maxLines = if (compactHeight) 1 else 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (compactHeight) headerActions()
                    }
                    if (!compactHeight) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Row(
                                modifier = Modifier.weight(1f).padding(start = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                if (section.title != document.metadata.title &&
                                    (windowSize.width >= ReaderWindowWidth.CompactLarge || requiresCompactDock && fontScale < 1.5f)
                                ) {
                                    Text(
                                        text = section.title,
                                        modifier = Modifier.weight(1f, fill = false),
                                        fontSize = 11.sp,
                                        color = palette.textMuted,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                Text(
                                    text = stringResource(R.string.section_position, playbackState.sectionIndex + 1, document.totalSections),
                                    fontSize = 11.sp,
                                    color = palette.textMuted,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            headerActions()
                        }
                    }
                }
            }

            // Spring-Sliding 3D Glass Indicator Pill behind PDF View Mode Switcher
            if (isPdf) {
                BoxWithConstraints(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 4.dp)
                        .heightIn(min = 40.dp)
                        .clip(RoundedCornerShape(15.dp))
                        .background(palette.readerBg)
                        .background(palette.glassSurface)
                        .border(1.dp, palette.glassBorder, RoundedCornerShape(15.dp))
                        .padding(3.dp)
                ) {
                    val slotWidth = maxWidth / PdfViewMode.entries.size
                    val slotWidthPx = with(LocalDensity.current) { slotWidth.toPx() }
                    val pillShape = RoundedCornerShape(12.dp)

                    Box(
                        modifier = Modifier
                            .matchParentSize()
                            .glassCapsulePointerBarrier()
                    )

                    // Sliding 3D Glass Pill
                    Box(
                        modifier = Modifier
                            .matchParentSize()
                            .wrapContentWidth(Alignment.Start)
                            .width(slotWidth)
                            .graphicsLayer {
                                translationX = slotWidthPx * pdfModePillSlot.value
                            }
                            .clip(pillShape)
                            .background(palette.accent)
                            .border(1.dp, Color.White.copy(alpha = 0.30f), pillShape)
                            .opticalGlassBevel(
                                palette = palette,
                                cornerRadius = 12.dp,
                                timeProvider = clock::timeSeconds,
                                tiltXProvider = parallax::tiltX,
                                tiltYProvider = parallax::tiltY
                            )
                    )

                    Row(modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
                        PdfViewMode.entries.forEach { mode ->
                            val selected = preferences.pdfViewMode == mode
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight().heightIn(min = 34.dp)
                                    .tactile3DPress(
                                        directionalTiltYDeg = when (mode) {
                                            PdfViewMode.TEXT -> -10f
                                            PdfViewMode.SPLIT -> 0f
                                            PdfViewMode.PAGE -> 10f
                                        },
                                        onClick = { onSetPdfViewMode(mode) }
                                    ),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = when (mode) {
                                        PdfViewMode.TEXT -> stringResource(R.string.action_text)
                                        PdfViewMode.SPLIT -> stringResource(R.string.split_3d)
                                        PdfViewMode.PAGE -> stringResource(R.string.visual_page)
                                    },
                                    textAlign = TextAlign.Center,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = if (selected) palette.accentFg else palette.text
                                )
                            }
                        }
                    }
                }
            }

            // Levitating Banner / Error Strip with pointer barrier & sculpted 3D Configure capsule
            if (!errorOrBanner.isNullOrBlank()) {
                val bannerShape = RoundedCornerShape(16.dp)
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 2.dp)
                        .clip(bannerShape)
                        .background(palette.badgeWarnBg.copy(alpha = 0.94f))
                        .border(1.dp, palette.badgeWarnFg.copy(alpha = 0.36f), bannerShape)
                ) {
                    Box(
                        modifier = Modifier
                            .matchParentSize()
                            .glassCapsulePointerBarrier()
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .tactile3DPress(onClick = onDismissBanner)
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = errorOrBanner,
                            fontSize = 12.sp,
                            color = palette.badgeWarnFg,
                            modifier = Modifier.weight(1f)
                        )
                        if (!preferences.canNarrate) {
                            Spacer(Modifier.width(10.dp))
                            val configShape = CircleShape
                            Box(
                                modifier = Modifier
                                    .tactile3DPress(
                                        directionalTiltYDeg = 8f,
                                        pressedScale = 0.92f,
                                        onClick = onOpenServerSettings
                                    )
                                    .clip(configShape)
                                    .background(palette.accent)
                                    .border(1.dp, Color.White.copy(alpha = 0.30f), configShape)
                                    .opticalGlassBevel(
                                        palette = palette,
                                        cornerRadius = 16.dp,
                                        timeProvider = clock::timeSeconds,
                                        tiltXProvider = parallax::tiltX,
                                        tiltYProvider = parallax::tiltY
                                    )
                                    .padding(horizontal = 12.dp, vertical = 6.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = stringResource(R.string.configure),
                                    fontSize = 11.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.accentFg
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    val dock: @Composable () -> Unit = {
        // Z-Plane 3: Levitating Bottom 3D Spatial Glass Transport Dock
        Box(
            modifier = Modifier
                .widthIn(max = 820.dp)
                .fillMaxWidth()
        ) {
            if (compactDock) {
                CompactTransportDock(
                    onExpand = if (requiresCompactDock) null else ({ onPanelMinimizedChange(false) }),
                    section = section,
                    preferences = preferences,
                    playbackState = playbackState,
                    exportState = exportState,
                    shaderClock = clock,
                    parallaxState = parallax,
                    prosodyEnvelope = prosody,
                    reducedMotion = reducedMotion,
                    onTogglePlayPause = onTogglePlayPause,
                    onPreviousSentence = onPreviousSentence,
                    onNextSentence = onNextSentence,
                    onPreviousSection = { triggerAnimatedSectionTurn(-1) },
                    onNextSection = { triggerAnimatedSectionTurn(1) },
                    onScrubChunk = onScrubChunk,
                    onOpenToc = openContents,
                    onOpenBookmarks = openBookmarks,
                    onOpenSearch = onOpenSearch,
                    onOpenAppearance = onOpenAppearance,
                    onOpenPaletteStudio = onOpenPaletteStudio,
                    onOpenSpeed = onOpenSpeed,
                    onOpenServerSettings = onOpenServerSettings,
                    onRequestExportWav = onRequestExportWav
                )
            } else {
                SpatialGlassTransportDock(
                    onMinimize = {
                        showInlineRotaryDial = false
                        onPanelMinimizedChange(true)
                    },
                    section = section,
                    preferences = preferences,
                    playbackState = playbackState,
                    exportState = exportState,
                    showInlineRotaryDial = showInlineRotaryDial,
                    onToggleInlineRotaryDial = { showInlineRotaryDial = !showInlineRotaryDial },
                    shaderClock = clock,
                    parallaxState = parallax,
                    prosodyEnvelope = prosody,
                    reducedMotion = reducedMotion,
                    onTogglePlayPause = onTogglePlayPause,
                    onPreviousSentence = onPreviousSentence,
                    onNextSentence = onNextSentence,
                    onPreviousSection = { triggerAnimatedSectionTurn(-1) },
                    onNextSection = { triggerAnimatedSectionTurn(1) },
                    onSpeedChange = onSpeedChange,
                    onScrubChunk = onScrubChunk,
                    onOpenToc = openContents,
                    onOpenBookmarks = openBookmarks,
                    onOpenSearch = onOpenSearch,
                    onOpenAppearance = onOpenAppearance,
                    onOpenSpeedSheet = onOpenSpeed,
                    onOpenServerSettings = onOpenServerSettings,
                    onRequestExportWav = onRequestExportWav
                )
            }
        }
    }

    ReaderPaneLayout(
        header = header,
        dock = dock,
        navigationPane = {
            val tab = navigationTab
            if (expanded && tab != null) {
                ReaderNavigationPane(
                    document = document,
                    bookmarks = bookmarks,
                    sectionIndex = playbackState.sectionIndex,
                    chunkIndex = playbackState.chunkIndex,
                    selectedTab = tab,
                    onSelectTab = { navigationTab = it },
                    onCollapse = { navigationTab = null },
                    onSelectSection = onSelectSection,
                    onSelectBookmark = onSelectBookmark,
                    onRemoveBookmark = onRemoveBookmark
                )
            }
        }
    ) { topOverlayClearance, bottomOverlayClearance ->
        // Z-Plane 0: Full-Height Interactive Dual-Leaf 3D Page-Turn Reading Stage
        Box(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .pointerInput(isPdfZoomed, document.totalSections) {
                    if (isPdfZoomed || document.totalSections <= 1) return@pointerInput
                    val velocityTracker = VelocityTracker()
                    detectHorizontalDragGestures(
                        onDragStart = {
                            velocityTracker.resetTracking()
                        },
                        onHorizontalDrag = { change, dragAmount ->
                            change.consume()
                            velocityTracker.addPosition(change.uptimeMillis, change.position)
                            val deltaNorm = dragAmount / (size.width.coerceAtLeast(1) * 0.78f)
                            val proposed = pageTurnProgress.value + deltaNorm
                            val resisted = when {
                                proposed < 0f && !latestCanNext -> proposed * 0.16f
                                proposed > 0f && !latestCanPrev -> proposed * 0.16f
                                else -> proposed.coerceIn(-1f, 1f)
                            }
                            scope.launch { pageTurnProgress.snapTo(resisted) }
                        },
                        onDragCancel = {
                            scope.launch {
                                pageTurnProgress.animateTo(
                                    0f,
                                    spring(dampingRatio = 0.80f, stiffness = 300f)
                                )
                            }
                        },
                        onDragEnd = {
                            val velX = velocityTracker.calculateVelocity().x
                            val decision = Spatial3DMath.shouldCompletePageTurn(
                                dragProgress = pageTurnProgress.value,
                                velocityPxPerSec = velX,
                                containerWidthPx = size.width.toFloat()
                            )
                            scope.launch {
                                if (decision > 0 && latestCanNext) {
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    if (!reducedMotion) {
                                        pageTurnProgress.animateTo(
                                            -0.96f,
                                            spring(dampingRatio = 0.86f, stiffness = 360f)
                                        )
                                    }
                                    latestNextSection()
                                    pageTurnProgress.snapTo(0f)
                                } else if (decision < 0 && latestCanPrev) {
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    if (!reducedMotion) {
                                        pageTurnProgress.animateTo(
                                            0.96f,
                                            spring(dampingRatio = 0.86f, stiffness = 360f)
                                        )
                                    }
                                    latestPrevSection()
                                    pageTurnProgress.snapTo(0f)
                                } else {
                                    pageTurnProgress.animateTo(
                                        0f,
                                        spring(
                                            dampingRatio = Spring.DampingRatioLowBouncy,
                                            stiffness = Spring.StiffnessMedium
                                        )
                                    )
                                }
                            }
                        }
                    )
                }
        ) {
            // Sub-Plane 0A: Underneath Waiting Next-Chapter Typography Plane (revealed during forward-curl left)
            if (turnDirection > 0) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .graphicsLayer {
                            val p = pageTurnProgress.value
                            if (p >= -0.002f) {
                                alpha = 0f
                            } else {
                                val tf = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
                                scaleX = tf.underPageScale
                                scaleY = tf.underPageScale
                                alpha = tf.underPageAlpha
                            }
                        }
                        .drawUnderneathPageShadowAndForeEdge(
                            palette = palette,
                            progressProvider = { pageTurnProgress.value },
                            reducedMotion = reducedMotion
                        )
                ) {
                    AdjacentSectionTypographyPreview(
                        targetSection = nextSection,
                        sectionIndexLabel = if (nextSection != null) {
                            stringResource(R.string.counter, playbackState.sectionIndex + 2, document.totalSections)
                        } else {
                            stringResource(R.string.end_of_edition)
                        },
                        preferences = preferences,
                        topPadding = topOverlayClearance,
                        bottomPadding = bottomOverlayClearance
                    )
                }
            }

            // Sub-Plane 0B: Live Active Reading Stage
            // - On forward-curl (`p < 0`): hinges around left spine (`0° -> -84°`) with Dual-Leaf Cylindrical Fold Optics!
            // - On backward-return (`p > 0`): stays flat underneath receiving cast shadow while previous leaf returns on top!
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val p = pageTurnProgress.value
                        val flipDeg = modeFlipAngle.value
                        cameraDistance = 18f * density
                        if (abs(flipDeg) > 0.2f) {
                            transformOrigin = TransformOrigin(0.5f, 0.5f)
                            rotationY = flipDeg
                            scaleX = 1f
                            scaleY = 1f
                        } else if (p < -0.002f) {
                            val turnTf = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
                            transformOrigin = TransformOrigin(0f, 0.5f)
                            rotationY = turnTf.rotationYDeg
                            scaleX = turnTf.activeStageScale
                            scaleY = turnTf.activeStageScale
                        } else if (p > 0.002f) {
                            val turnTf = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
                            transformOrigin = TransformOrigin(0.5f, 0.5f)
                            scaleX = turnTf.activeStageScale
                            scaleY = turnTf.activeStageScale
                            rotationY = 0f
                        } else {
                            scaleX = 1f
                            scaleY = 1f
                            rotationY = 0f
                        }
                    }
                    .drawDualLeafCylindricalOptics(
                        palette = palette,
                        progressProvider = { pageTurnProgress.value },
                        isTopCurlingLeafProvider = { pageTurnProgress.value < -0.002f },
                        isUnderReceivingBackwardLeafProvider = { pageTurnProgress.value > 0.002f },
                        reducedMotion = reducedMotion
                    )
            ) {
                when (effectiveMode) {
                    PdfViewMode.TEXT -> {
                        LaunchedEffect(Unit) { isPdfZoomed = false }
                        ReaderTextContent(
                            sentenceBounds = sentenceBounds,
                            section = section,
                            listState = listState,
                            totalSections = document.totalSections,
                            activeChunkIndex = playbackState.chunkIndex,
                            isPlaying = playbackState.isPlaying,
                            preferences = preferences,
                            isPdf = isPdf,
                            isRunningOcr = isRunningOcr,
                            shaderClock = clock,
                            parallaxState = parallax,
                            prosodyEnvelope = prosody,
                            reducedMotion = reducedMotion,
                            topOverlayPadding = topOverlayClearance,
                            bottomOverlayPadding = bottomOverlayClearance,
                            onSentenceClick = onSentenceClick,
                            onRunOcr = onRunOcr,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                    PdfViewMode.PAGE -> {
                        PdfPageCanvas(
                            bitmap = pdfBitmap,
                            renderFailed = pdfRenderFailed,
                            section = section,
                            isRunningOcr = isRunningOcr,
                            shaderClock = clock,
                            reducedMotion = reducedMotion,
                            topOverlayPadding = topOverlayClearance,
                            bottomOverlayPadding = bottomOverlayClearance,
                            onZoomStateChanged = { zoomed -> isPdfZoomed = zoomed },
                            onRunOcr = onRunOcr,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                    PdfViewMode.SPLIT -> {
                        val pagePane: @Composable (Modifier) -> Unit = { modifier ->
                            PdfPageCanvas(
                                bitmap = pdfBitmap,
                                renderFailed = pdfRenderFailed,
                                section = section,
                                isRunningOcr = isRunningOcr,
                                shaderClock = clock,
                                reducedMotion = reducedMotion,
                                topOverlayPadding = if (compactHeight) 0.dp else topOverlayClearance,
                                bottomOverlayPadding = if (compactHeight) 0.dp else 10.dp,
                                onZoomStateChanged = { zoomed -> isPdfZoomed = zoomed },
                                onRunOcr = onRunOcr,
                                modifier = modifier
                            )
                        }
                        val textPane: @Composable (Modifier) -> Unit = { modifier ->
                            ReaderTextContent(
                                sentenceBounds = sentenceBounds,
                                section = section,
                                listState = listState,
                                totalSections = document.totalSections,
                                activeChunkIndex = playbackState.chunkIndex,
                                isPlaying = playbackState.isPlaying,
                                preferences = preferences,
                                isPdf = true,
                                isRunningOcr = isRunningOcr,
                                shaderClock = clock,
                                parallaxState = parallax,
                                prosodyEnvelope = prosody,
                                reducedMotion = reducedMotion,
                                topOverlayPadding = 12.dp,
                                bottomOverlayPadding = if (compactHeight) 0.dp else bottomOverlayClearance,
                                onSentenceClick = onSentenceClick,
                                onRunOcr = onRunOcr,
                                modifier = modifier
                            )
                        }
                        val splitModifier = Modifier.fillMaxSize().then(
                            if (compactHeight) {
                                Modifier.padding(top = topOverlayClearance, bottom = bottomOverlayClearance)
                            } else {
                                Modifier
                            }
                        )
                        if (compactHeight && windowSize.width >= ReaderWindowWidth.Medium) {
                            Row(modifier = splitModifier) {
                                pagePane(Modifier.weight(0.46f).fillMaxHeight())
                                VerticalDivider(color = palette.border)
                                textPane(Modifier.weight(0.54f).fillMaxHeight())
                            }
                        } else {
                            Column(modifier = splitModifier) {
                                pagePane(Modifier.weight(0.46f).fillMaxWidth())
                                HorizontalDivider(color = palette.border)
                                textPane(Modifier.weight(0.54f).fillMaxWidth())
                            }
                        }
                    }
                }
            }

            // Sub-Plane 0C: Backward-Returning Previous-Chapter 3D Leaf (pulled from left spine across current page)
            if (turnDirection < 0) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .graphicsLayer {
                            val p = pageTurnProgress.value
                            if (p <= 0.002f) {
                                alpha = 0f
                            } else {
                                val tf = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
                                cameraDistance = 18f * density
                                transformOrigin = TransformOrigin(0f, 0.5f)
                                rotationY = tf.rotationYDeg
                                alpha = tf.returningLeafAlpha
                            }
                        }
                        .drawDualLeafCylindricalOptics(
                            palette = palette,
                            progressProvider = { pageTurnProgress.value },
                            isTopCurlingLeafProvider = { pageTurnProgress.value > 0.002f },
                            isUnderReceivingBackwardLeafProvider = { false },
                            reducedMotion = reducedMotion
                        )
                ) {
                    AdjacentSectionTypographyPreview(
                        targetSection = prevSection,
                        sectionIndexLabel = if (prevSection != null) {
                            stringResource(R.string.counter, playbackState.sectionIndex, document.totalSections)
                        } else {
                            stringResource(R.string.start_of_edition)
                        },
                        preferences = preferences,
                        topPadding = topOverlayClearance,
                        bottomPadding = bottomOverlayClearance
                    )
                }
            }
        }

        // Z-Plane 1: Soft Top & Bottom Atmospheric Edge-Fade Vignettes (pointer-transparent, ZERO allocations)
        Box(
            modifier = Modifier
                .fillMaxSize()
                .drawWithCache {
                    val topH = if (compactHeight) 56.dp.toPx() else 98.dp.toPx()
                    val botH = if (compactDock) 60.dp.toPx() else 148.dp.toPx()
                    val topPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            0f,
                            0f,
                            0f,
                            topH,
                            intArrayOf(
                                palette.readerBg.copy(alpha = 0.90f).toArgb(),
                                palette.readerBg.copy(alpha = 0.42f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            floatArrayOf(0f, 0.55f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    val botPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            0f,
                            size.height - botH,
                            0f,
                            size.height,
                            intArrayOf(
                                Color.Transparent.toArgb(),
                                palette.readerBg.copy(alpha = 0.52f).toArgb(),
                                palette.readerBg.copy(alpha = 0.94f).toArgb()
                            ),
                            floatArrayOf(0f, 0.48f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        native.drawRect(0f, 0f, size.width, topH, topPaint)
                        native.drawRect(0f, (size.height - botH).coerceAtLeast(0f), size.width, size.height, botPaint)
                    }
                }
        )
    }
}

/**
 * Absorbs any unconsumed tap or drag landing on non-button glass padding/readouts of a levitating
 * Z-stack capsule when attached to a behind-content `Box(Modifier.matchParentSize())`.
 * Child controls receive pointer events normally while zero touches or horizontal drags bleed
 * through into occluded sentences or the horizontal page-curl stage underneath!
 */
private fun Modifier.glassCapsulePointerBarrier(): Modifier =
    this.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = true)
            down.consume()
            var anyPressed: Boolean
            do {
                val event = awaitPointerEvent()
                val changes = event.changes
                anyPressed = false
                for (i in 0 until changes.size) {
                    val change = changes[i]
                    change.consume()
                    if (change.pressed) anyPressed = true
                }
            } while (anyPressed)
        }
    }

@Composable
private fun Spatial3DHeaderIconButton(
    icon: ImageVector,
    contentDescription: String,
    tint: Color,
    tiltYDeg: Float,
    onClick: () -> Unit
) {
    Box(
        modifier = Modifier
            .size(48.dp)
            .clip(CircleShape)
            .readerControlPress(
                directionalTiltYDeg = tiltYDeg,
                pressPitchXDeg = 8f,
                pressedScale = 0.89f,
                onClick = onClick
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = tint,
            modifier = Modifier.size(21.dp)
        )
    }
}

/**
 * Zero-allocation elevation drop-shadow + subtle accent under-glow for levitating Z-stack capsules.
 */
private fun Modifier.drawLevitatingCapsuleShadow(
    accent: Color,
    isDark: Boolean,
    cornerRadius: Dp
): Modifier = this.drawWithCache {
    val rPx = cornerRadius.toPx()
    val spread = 8.dp.toPx()
    val shadowRect = RectF(-2.dp.toPx(), 4.dp.toPx(), size.width + 2.dp.toPx(), size.height + spread)
    val shadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.Black.copy(alpha = if (isDark) 0.42f else 0.12f).toArgb()
    }
    val underGlowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            size.width * 0.5f,
            size.height * 0.85f,
            maxOf(size.width * 0.55f, 40f),
            intArrayOf(
                accent.copy(alpha = if (isDark) 0.20f else 0.11f).toArgb(),
                Color.Transparent.toArgb()
            ),
            null,
            Shader.TileMode.CLAMP
        )
    }
    onDrawBehind {
        val native = drawContext.canvas.nativeCanvas
        native.drawRoundRect(shadowRect, rPx + 4.dp.toPx(), rPx + 4.dp.toPx(), shadowPaint)
        native.drawRoundRect(shadowRect, rPx + 4.dp.toPx(), rPx + 4.dp.toPx(), underGlowPaint)
    }
}

/**
 * Dual-Leaf Cylindrical Paper Fold Optics:
 * - Anisotropic specular fold crest along the rolling cylindrical bend
 * - Curved back-of-leaf reverse paper strip (warm paper-back tint + ghost-ink lines + curled rim)
 * - Spine hinge crease & curved cast shadow onto the underneath sheet
 * Zero allocations inside `onDrawWithContent`!
 */
private fun Modifier.drawDualLeafCylindricalOptics(
    palette: ReaderPalette,
    progressProvider: () -> Float,
    isTopCurlingLeafProvider: () -> Boolean,
    isUnderReceivingBackwardLeafProvider: () -> Boolean,
    reducedMotion: Boolean
): Modifier = this.drawWithCache {
    val spineW = 42.dp.toPx()
    val castW = 104.dp.toPx()
    val crestW = 58.dp.toPx()
    val maxReverseW = size.width * 0.18f

    val castMatrix = Matrix()
    val crestMatrix = Matrix()
    val reverseMatrix = Matrix()

    val reversePaperLight = lerp(Color(0xFFF4ECDC), palette.surfaceAlt, if (palette.isDark) 0.58f else 0.22f)
    val reversePaperShade = lerp(Color(0xFFD9CBB3), palette.bg, if (palette.isDark) 0.68f else 0.28f)

    val spineGrad = LinearGradient(
        0f,
        0f,
        spineW,
        0f,
        intArrayOf(
            Color(0xB4000000).toArgb(),
            Color(0x42000000).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.45f, 1f),
        Shader.TileMode.CLAMP
    )
    val castGrad = LinearGradient(
        0f,
        0f,
        castW,
        0f,
        intArrayOf(
            Color.Transparent.toArgb(),
            Color(0x7A000000).toArgb(),
            Color(0x2E000000).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.36f, 0.68f, 1f),
        Shader.TileMode.CLAMP
    )
    val foldCrestGrad = LinearGradient(
        0f,
        0f,
        crestW,
        0f,
        intArrayOf(
            Color.Transparent.toArgb(),
            Color.White.copy(alpha = if (palette.isDark) 0.22f else 0.58f).toArgb(),
            palette.auroraSecondary.copy(alpha = if (palette.isDark) 0.14f else 0.10f).toArgb(),
            Color(0x36000000).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.42f, 0.56f, 0.82f, 1f),
        Shader.TileMode.CLAMP
    )
    val reversePaperGrad = LinearGradient(
        0f,
        0f,
        maxReverseW.coerceAtLeast(12f),
        0f,
        intArrayOf(
            reversePaperShade.toArgb(),
            reversePaperLight.toArgb(),
            Color.White.copy(alpha = if (palette.isDark) 0.30f else 0.72f).toArgb(),
            reversePaperShade.toArgb()
        ),
        floatArrayOf(0f, 0.45f, 0.78f, 1f),
        Shader.TileMode.CLAMP
    )

    val spinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = spineGrad }
    val castPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = castGrad }
    val crestPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = foldCrestGrad }
    val reversePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = reversePaperGrad }
    val ghostInkPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.readerFg.copy(alpha = 0.085f).toArgb()
        strokeWidth = 2.2.dp.toPx()
        strokeCap = android.graphics.Paint.Cap.ROUND
    }
    val reverseEdgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.White.copy(alpha = if (palette.isDark) 0.35f else 0.65f).toArgb()
        strokeWidth = 1.1.dp.toPx()
    }
    val foreEdgeStackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.border.copy(alpha = 0.75f).toArgb()
        strokeWidth = 1.dp.toPx()
    }

    onDrawWithContent {
        drawContent()
        val p = progressProvider()
        if (abs(p) <= 0.002f) return@onDrawWithContent

        val tf: PageTurnTransform = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
        val native = drawContext.canvas.nativeCanvas

        if (isUnderReceivingBackwardLeafProvider()) {
            // Current page underneath while previous page returns from left spine across it
            val incomingEdgeX = size.width * tf.foldCrestNormalizedX
            castMatrix.reset()
            castMatrix.setTranslate(incomingEdgeX - castW * 0.28f, 0f)
            castGrad.setLocalMatrix(castMatrix)
            castPaint.alpha = (tf.castShadowAlpha * 255f).toInt().coerceIn(0, 220)
            native.drawRect(0f, 0f, size.width, size.height, castPaint)

            // Outer right multi-sheet fore-edge stack lines faded smoothly by foreEdgeStackReveal
            val stackAlpha = (0.75f * tf.foreEdgeStackReveal * 255f).toInt().coerceIn(0, 220)
            if (stackAlpha > 1) {
                foreEdgeStackPaint.alpha = stackAlpha
                for (i in 1..4) {
                    val x = size.width - i * 2.4.dp.toPx()
                    native.drawLine(x, 16.dp.toPx(), x, size.height - 16.dp.toPx(), foreEdgeStackPaint)
                }
            }
            return@onDrawWithContent
        }

        if (isTopCurlingLeafProvider()) {
            // 1. Left spine hinge crease shadow
            if (tf.spineCreaseAlpha > 0.01f) {
                spinePaint.alpha = (tf.spineCreaseAlpha * 255f).toInt().coerceIn(0, 235)
                native.drawRect(0f, 0f, spineW, size.height, spinePaint)
            }

            if (!reducedMotion) {
                // 2. Anisotropic specular fold crest along cylindrical rolling bend
                val crestX = size.width * (1f - tf.reversePaperStripWidthFactor * 1.45f)
                crestMatrix.reset()
                crestMatrix.setTranslate(crestX - crestW * 0.5f, 0f)
                foldCrestGrad.setLocalMatrix(crestMatrix)
                crestPaint.alpha = (tf.foldSpecularAlpha * 255f).toInt().coerceIn(0, 240)
                native.drawRect(
                    (crestX - crestW * 0.5f).coerceAtLeast(0f),
                    0f,
                    size.width,
                    size.height,
                    crestPaint
                )

                // 3. Curved Back-of-Leaf Reverse Paper Strip with subtle ghost-ink lines
                val stripW = (size.width * tf.reversePaperStripWidthFactor).coerceIn(0f, maxReverseW)
                if (stripW > 2f) {
                    val stripLeft = (size.width - stripW).coerceAtLeast(0f)
                    reverseMatrix.reset()
                    reverseMatrix.setScale((stripW / maxReverseW.coerceAtLeast(1f)).coerceAtLeast(0.1f), 1f)
                    reverseMatrix.postTranslate(stripLeft, 0f)
                    reversePaperGrad.setLocalMatrix(reverseMatrix)
                    reversePaint.alpha = 242
                    native.drawRect(stripLeft, 0f, size.width, size.height, reversePaint)

                    // Subtle bleed-through ghost-ink lines across the reverse paper strip
                    var gy = 96.dp.toPx()
                    val gStep = 15.dp.toPx()
                    var rowIdx = 0
                    while (gy < size.height - 140.dp.toPx()) {
                        val insetR = if (rowIdx % 4 == 3) stripW * 0.36f else stripW * 0.14f
                        val l = stripLeft + stripW * 0.14f
                        val r = (size.width - insetR).coerceAtLeast(l + 2f)
                        native.drawLine(l, gy, r, gy, ghostInkPaint)
                        gy += gStep
                        rowIdx++
                    }
                    native.drawLine(stripLeft, 0f, stripLeft, size.height, reverseEdgePaint)
                }
            }
        }
    }
}

/**
 * Draws the curved cast shadow and multi-sheet outer fore-edge stack lines on the waiting
 * next-chapter page underneath a forward-curling sheet. Zero allocations in `onDrawWithContent`!
 */
private fun Modifier.drawUnderneathPageShadowAndForeEdge(
    palette: ReaderPalette,
    progressProvider: () -> Float,
    reducedMotion: Boolean
): Modifier = this.drawWithCache {
    val castW = 112.dp.toPx()
    val castMatrix = Matrix()
    val castGrad = LinearGradient(
        0f,
        0f,
        castW,
        0f,
        intArrayOf(
            Color(0x88000000).toArgb(),
            Color(0x36000000).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.48f, 1f),
        Shader.TileMode.CLAMP
    )
    val castPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = castGrad }
    val stackLinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.border.copy(alpha = 0.85f).toArgb()
        strokeWidth = 1.dp.toPx()
    }
    val stackPaperPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = lerp(Color(0xFFF3ECE0), palette.surface, if (palette.isDark) 0.72f else 0.35f).toArgb()
    }

    onDrawWithContent {
        drawContent()
        val p = progressProvider()
        if (p >= -0.004f) return@onDrawWithContent
        val tf = Spatial3DMath.computePageTurnTransform(p, reducedMotion)
        val native = drawContext.canvas.nativeCanvas

        // Multi-sheet outer fore-edge stack lines along right edge
        val stackW = 9.dp.toPx() * tf.foreEdgeStackReveal
        if (stackW > 1f) {
            native.drawRect(size.width - stackW, 8.dp.toPx(), size.width, size.height - 8.dp.toPx(), stackPaperPaint)
            for (i in 1..4) {
                val x = size.width - (stackW * i / 4.2f)
                native.drawLine(x, 12.dp.toPx(), x, size.height - 12.dp.toPx(), stackLinePaint)
            }
        }

        // Cast shadow falling from the peeling top sheet's fold crest onto this waiting underneath page
        val foldX = size.width * tf.foldCrestNormalizedX
        castMatrix.reset()
        castMatrix.setTranslate(foldX - castW * 0.18f, 0f)
        castGrad.setLocalMatrix(castMatrix)
        castPaint.alpha = (tf.castShadowAlpha * 255f).toInt().coerceIn(0, 225)
        native.drawRect(0f, 0f, size.width, size.height, castPaint)
    }
}

/**
 * Live Adjacent-Section Typography Preview rendered on the waiting underneath sheet (forward-curl)
 * or incoming left-hinged sheet (backward-return) so turning pages reveals real waiting text!
 */
@Composable
private fun AdjacentSectionTypographyPreview(
    targetSection: DocumentSection?,
    sectionIndexLabel: String,
    preferences: ReaderPreferences,
    topPadding: Dp,
    bottomPadding: Dp
) {
    val palette = LocalReaderPalette.current
    val fontFamily = if (preferences.useSerifFont) FontFamily.Serif else FontFamily.SansSerif

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.readerBg)
            .padding(
                start = 24.dp,
                end = 26.dp,
                top = topPadding + 14.dp,
                bottom = bottomPadding
            ),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = sectionIndexLabel.uppercase(Locale.US),
            fontSize = 10.5.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.5.sp,
            color = palette.accent
        )
        Text(
            text = targetSection?.title ?: stringResource(R.string.edition_boundary),
            fontFamily = FontFamily.Serif,
            fontSize = (preferences.fontSizeSp + 4f).sp,
            lineHeight = ((preferences.fontSizeSp + 4f) * 1.28f).sp,
            fontWeight = FontWeight.Bold,
            color = palette.readerFg,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
        HorizontalDivider(color = palette.border.copy(alpha = 0.6f))

        val previewParagraphs = remember(targetSection) {
            targetSection?.paragraphs
                ?.filter { it.text.isNotBlank() }
                ?.take(5)
                .orEmpty()
        }
        if (previewParagraphs.isEmpty()) {
            Text(
                text = if (targetSection?.needsOcr == true) {
                    stringResource(R.string.page_turn_ocr_hint)
                } else {
                    stringResource(R.string.page_turn_hint)
                },
                fontSize = preferences.fontSizeSp.sp,
                lineHeight = (preferences.fontSizeSp * preferences.lineHeightMultiplier).sp,
                fontFamily = fontFamily,
                color = palette.textMuted
            )
        } else {
            previewParagraphs.forEach { para ->
                val isHeading = para.kind == BlockKind.HEADING
                Text(
                    text = para.text,
                    fontSize = (if (isHeading) preferences.fontSizeSp + 2f else preferences.fontSizeSp).sp,
                    lineHeight = (preferences.fontSizeSp * preferences.lineHeightMultiplier).sp,
                    fontWeight = if (isHeading) FontWeight.Bold else FontWeight.Normal,
                    fontStyle = if (para.kind == BlockKind.QUOTE) FontStyle.Italic else FontStyle.Normal,
                    fontFamily = fontFamily,
                    color = palette.readerFg.copy(alpha = 0.90f),
                    maxLines = 4,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Stable
private class MarginAcousticRailState {
    var currentY: Float = Float.NaN
    var velocityY: Float = 0f
    var currentSpan: Float = 44f
    var velocitySpan: Float = 0f
    var lastFrameNano: Long = 0L
}

/** Zero-allocation indexed lookup on `visibleItemsInfo` for 120fps draw blocks. */
private fun findVisibleParagraphByKey(items: List<LazyListItemInfo>, targetKey: Any): LazyListItemInfo? {
    for (i in 0 until items.size) {
        val candidate = items[i]
        if (candidate.key == targetKey) return candidate
    }
    return null
}

@Composable
private fun ReaderTextContent(
    sentenceBounds: MutableState<SentenceBounds?>,
    section: DocumentSection,
    listState: LazyListState,
    totalSections: Int = 1,
    activeChunkIndex: Int,
    isPlaying: Boolean,
    preferences: ReaderPreferences,
    isPdf: Boolean,
    isRunningOcr: Boolean,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    topOverlayPadding: Dp,
    bottomOverlayPadding: Dp,
    onSentenceClick: (Int) -> Unit,
    onRunOcr: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val fontFamily = if (preferences.useSerifFont) FontFamily.Serif else FontFamily.SansSerif

    val activeParagraphIndex = remember(section, activeChunkIndex) {
        section.chunks.getOrNull(activeChunkIndex)?.paragraphIndex ?: 0
    }
    val activeParagraphKey = "${section.index}_$activeParagraphIndex"

    val railState = remember { MarginAcousticRailState() }
    val railGlidePulse = remember { Animatable(0f) }

    LaunchedEffect(section.index, activeChunkIndex, reducedMotion) {
        if (!reducedMotion && !isPlaying) {
            railGlidePulse.snapTo(0f)
            railGlidePulse.animateTo(
                targetValue = 1f,
                animationSpec = spring(dampingRatio = 0.82f, stiffness = 260f)
            )
        }
    }

    Box(
        modifier = modifier
            .background(palette.readerBg)
            // 120fps Vertical Acoustic Resonance Rail & Margin Halo (ZERO allocations in onDrawWithContent!)
            .drawWithCache {
                val railX = 8.5.dp.toPx()
                val railW = 3.4.dp.toPx()
                val haloRadius = 64.dp.toPx()
                val pillRect = RectF()
                val haloMatrix = Matrix()
                val pillMatrix = Matrix()

                val guidePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.border.copy(alpha = if (palette.isDark) 0.42f else 0.55f).toArgb()
                    strokeWidth = 1.2.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                }
                val haloGrad = RadialGradient(
                    0f,
                    0f,
                    haloRadius,
                    intArrayOf(
                        palette.playbackAccent.copy(alpha = if (palette.isDark) 0.34f else 0.22f).toArgb(),
                        palette.auroraSecondary.copy(alpha = if (palette.isDark) 0.14f else 0.08f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.52f, 1f),
                    Shader.TileMode.CLAMP
                )
                val haloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = haloGrad
                }
                val pillGrad = LinearGradient(
                    0f,
                    -40.dp.toPx(),
                    0f,
                    40.dp.toPx(),
                    intArrayOf(
                        palette.auroraSecondary.toArgb(),
                        palette.playbackAccent.toArgb(),
                        Color.White.copy(alpha = 0.90f).toArgb(),
                        palette.playbackAccent.toArgb()
                    ),
                    floatArrayOf(0f, 0.38f, 0.52f, 1f),
                    Shader.TileMode.CLAMP
                )
                val pillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = pillGrad
                }
                val nodeCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.White.toArgb()
                }

                onDrawWithContent {
                    drawContent()
                    if (section.chunks.isEmpty()) return@onDrawWithContent

                    // Read shader clock, prosody ring-down & pause-glide pulse strictly inside draw phase
                    val clockTick = shaderClock.timeSeconds()
                    if (railGlidePulse.value < -1f) return@onDrawWithContent
                    val energy = prosodyEnvelope.sampleEnergy(clockTick)

                    val layoutInfo = listState.layoutInfo
                    val activeItem = findVisibleParagraphByKey(layoutInfo.visibleItemsInfo, activeParagraphKey)
                    val topGuard = topOverlayPadding.toPx() + 8.dp.toPx()
                    val botGuard = (size.height - bottomOverlayPadding.toPx() - 8.dp.toPx()).coerceAtLeast(topGuard + 24f)

                    val targetY: Float
                    val targetSpan: Float
                    if (activeItem != null) {
                        val bounds = sentenceBounds.value
                        val rawY = activeItem.offset + (bounds?.center ?: activeItem.size * 0.45f)
                        targetY = (rawY + topOverlayPadding.toPx() + layoutInfo.beforeContentPadding).coerceIn(topGuard, botGuard)
                        targetSpan = (bounds?.height ?: 36f).coerceIn(22.dp.toPx(), 78.dp.toPx())
                    } else {
                        val firstVis = listState.firstVisibleItemIndex
                        targetY = if (activeParagraphIndex < firstVis) topGuard else botGuard
                        targetSpan = 26.dp.toPx()
                    }

                    val nowNano = System.nanoTime()
                    val dt = if (railState.lastFrameNano == 0L) {
                        0.016f
                    } else {
                        ((nowNano - railState.lastFrameNano) * 1e-9f).coerceIn(0.002f, 0.033f)
                    }
                    railState.lastFrameNano = nowNano

                    if (reducedMotion || railState.currentY.isNaN()) {
                        railState.currentY = targetY
                        railState.velocityY = 0f
                        railState.currentSpan = targetSpan
                        railState.velocitySpan = 0f
                    } else {
                        val stepY = Spatial3DMath.stepSpring(
                            position = railState.currentY,
                            velocity = railState.velocityY,
                            target = targetY,
                            stiffness = 340f,
                            dampingRatio = 0.84f,
                            dtSeconds = dt
                        )
                        railState.currentY = stepY.position
                        railState.velocityY = stepY.velocity

                        val stepSpan = Spatial3DMath.stepSpring(
                            position = railState.currentSpan,
                            velocity = railState.velocitySpan,
                            target = targetSpan,
                            stiffness = 280f,
                            dampingRatio = 0.82f,
                            dtSeconds = dt
                        )
                        railState.currentSpan = stepSpan.position
                        railState.velocitySpan = stepSpan.velocity
                    }

                    val native = drawContext.canvas.nativeCanvas
                    // Full-height subtle margin guide hairline
                    native.drawLine(railX, topGuard, railX, botGuard, guidePaint)

                    // Soft Margin Acoustic Halo breathing with vocal prosody
                    val cy = railState.currentY
                    val haloScale = 0.72f + 0.45f * energy
                    haloMatrix.reset()
                    haloMatrix.setScale(0.65f * haloScale, 1.15f * haloScale)
                    haloMatrix.postTranslate(railX + 6.dp.toPx(), cy)
                    haloGrad.setLocalMatrix(haloMatrix)
                    haloPaint.alpha = ((0.50f + 0.50f * energy) * 255f).toInt().coerceIn(0, 255)
                    native.drawRect(0f, (cy - haloRadius * 1.4f).coerceAtLeast(0f), haloRadius * 1.5f, (cy + haloRadius * 1.4f).coerceAtMost(size.height), haloPaint)

                    // Glowing Vertical Resonance Capsule Pill
                    val halfSpan = (railState.currentSpan * (0.48f + 0.14f * energy)).coerceAtLeast(11.dp.toPx())
                    pillMatrix.reset()
                    pillMatrix.setTranslate(railX, cy)
                    pillGrad.setLocalMatrix(pillMatrix)
                    pillRect.set(railX - railW * 0.5f, cy - halfSpan, railX + railW * 0.5f, cy + halfSpan)
                    native.drawRoundRect(pillRect, railW, railW, pillPaint)
                    native.drawCircle(railX, cy, (1.4.dp.toPx() + 0.8.dp.toPx() * energy), nodeCorePaint)
                }
            }
    ) {
        val firstBodyParagraphIndex = remember(section) {
            findOpeningDropCapParagraphIndex(section)
        }

        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxSize()
                .padding(top = topOverlayPadding, bottom = bottomOverlayPadding),
            contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 10.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // 1. Editorial Chapter Astrolabe Crest & Ornamental Filigree Rule
            item(key = "chapter-crest-${section.index}", contentType = "chapter_crest") {
                EditorialChapterAstrolabeCrest(
                    section = section,
                    totalSections = totalSections,
                    isPdf = isPdf,
                    shaderClock = shaderClock,
                    prosodyEnvelope = prosodyEnvelope,
                    reducedMotion = reducedMotion
                )
            }

            if (section.hasOcrHeader(isPdf)) {
                item(key = "ocr-banner-${section.index}", contentType = "ocr_banner") {
                    OcrActionBanner(
                        section = section,
                        isRunningOcr = isRunningOcr,
                        shaderClock = shaderClock,
                        parallaxState = parallaxState,
                        onRunOcr = onRunOcr
                    )
                }
            }

            items(
                items = section.paragraphs,
                key = { "${section.index}_${it.index}" },
                contentType = { it.kind }
            ) { paragraph ->
                val isParagraphActive = paragraph.index == activeParagraphIndex && paragraph.chunkIndices.isNotEmpty()
                val dropCapChar = if (paragraph.index == firstBodyParagraphIndex) {
                    resolveParagraphDropCapLetter(paragraph, section)
                } else {
                    null
                }
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    ParagraphSpotlightItem(
                        paragraph = paragraph,
                        section = section,
                        activeChunkIndex = if (isParagraphActive) activeChunkIndex else -1,
                        isParagraphActive = isParagraphActive,
                        fontSizeSp = preferences.fontSizeSp,
                        lineHeightMultiplier = preferences.lineHeightMultiplier,
                        fontFamily = fontFamily,
                        dropCapLetter = dropCapChar,
                        shaderClock = shaderClock,
                        prosodyEnvelope = prosodyEnvelope,
                        reducedMotion = reducedMotion,
                        onActiveSentenceBounds = { sentenceBounds.value = it },
                        onSentenceClick = onSentenceClick
                    )
                    if (paragraph.kind == BlockKind.HEADING && paragraph.headingLevel in 1..2) {
                        OrnamentalFiligreeDivider(
                            palette = palette,
                            compact = true
                        )
                    }
                }
            }

            // 3. End-of-Chapter Ornamental Filigree Colophon Tailpiece
            if (section.paragraphs.isNotEmpty()) {
                item(key = "chapter-tailpiece-${section.index}", contentType = "chapter_tailpiece") {
                    OrnamentalFiligreeDivider(
                        palette = palette,
                        compact = false,
                        modifier = Modifier.padding(top = 12.dp, bottom = 8.dp)
                    )
                }
            }
        }
    }
}

/**
 * Editorial Chapter Astrolabe Crest & Rubric Header.
 * Renders a bespoke vector armillary astrolabe medallion flanked by symmetrical cubic-Bezier
 * filigree scrollwork wings, chapter/page rubric, serif display title, and ornamental divider.
 * Pre-allocates all `Path` and `Paint` handles inside `drawWithCache` (ZERO `onDraw` allocations!).
 */
@Composable
private fun EditorialChapterAstrolabeCrest(
    section: DocumentSection,
    totalSections: Int,
    isPdf: Boolean,
    shaderClock: ShaderTimeSource,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
    val unitLabel = if (isPdf) {
        stringResource(R.string.page_position, section.pageNumber ?: (section.index + 1), totalSections.coerceAtLeast(1))
    } else {
        stringResource(R.string.chapter_position, section.index + 1, totalSections.coerceAtLeast(1))
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 4.dp, bottom = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        // Bespoke Celestial Astrolabe & Filigree Wings Vector Canvas (ZERO onDraw allocations!)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(44.dp)
                .drawWithCache {
                    val cx = size.width * 0.5f
                    val cy = size.height * 0.5f
                    val rOuter = (size.height * 0.42f).coerceAtLeast(12f)
                    val rInner = rOuter * 0.58f

                    val wingPath = Path().apply {
                        val wingSpan = (size.width * 0.34f).coerceAtMost(132.dp.toPx())
                        val gap = rOuter + 8.dp.toPx()
                        // Left S-curve filigree wing + curl volute
                        moveTo(cx - gap, cy)
                        cubicTo(
                            cx - gap - wingSpan * 0.30f,
                            cy - rOuter * 0.72f,
                            cx - gap - wingSpan * 0.65f,
                            cy + rOuter * 0.55f,
                            cx - gap - wingSpan,
                            cy
                        )
                        moveTo(cx - gap - 4.dp.toPx(), cy + 3.dp.toPx())
                        quadTo(
                            cx - gap - wingSpan * 0.42f,
                            cy + rOuter * 0.45f,
                            cx - gap - wingSpan * 0.72f,
                            cy + 1.dp.toPx()
                        )

                        // Right S-curve filigree wing + curl volute
                        moveTo(cx + gap, cy)
                        cubicTo(
                            cx + gap + wingSpan * 0.30f,
                            cy - rOuter * 0.72f,
                            cx + gap + wingSpan * 0.65f,
                            cy + rOuter * 0.55f,
                            cx + gap + wingSpan,
                            cy
                        )
                        moveTo(cx + gap + 4.dp.toPx(), cy + 3.dp.toPx())
                        quadTo(
                            cx + gap + wingSpan * 0.42f,
                            cy + rOuter * 0.45f,
                            cx + gap + wingSpan * 0.72f,
                            cy + 1.dp.toPx()
                        )
                    }

                    val ringPath = Path().apply {
                        addCircle(cx, cy, rOuter, Path.Direction.CW)
                        addCircle(cx, cy, rInner, Path.Direction.CW)
                        addOval(
                            RectF(cx - rOuter * 1.28f, cy - rInner * 0.65f, cx + rOuter * 1.28f, cy + rInner * 0.65f),
                            Path.Direction.CW
                        )
                    }

                    val starRosePath = Path()
                    val diamondNodesPath = Path().apply {
                        val d = 2.4.dp.toPx()
                        val lx = cx - rOuter - 12.dp.toPx()
                        val rx = cx + rOuter + 12.dp.toPx()
                        moveTo(lx, cy - d); lineTo(lx + d, cy); lineTo(lx, cy + d); lineTo(lx - d, cy); close()
                        moveTo(rx, cy - d); lineTo(rx + d, cy); lineTo(rx, cy + d); lineTo(rx - d, cy); close()
                    }

                    val haloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            cx,
                            cy,
                            rOuter * 1.8f,
                            intArrayOf(
                                palette.foilAccent.copy(alpha = if (palette.isDark) 0.24f else 0.16f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    val wingPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.05.dp.toPx()
                        strokeCap = android.graphics.Paint.Cap.ROUND
                        color = palette.accentSecondary.copy(alpha = if (palette.isDark) 0.58f else 0.48f).toArgb()
                    }
                    val foilStrokePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.15.dp.toPx()
                        color = palette.foilAccent.copy(alpha = if (palette.isDark) 0.85f else 0.78f).toArgb()
                    }
                    val foilFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.FILL
                        color = palette.accent.copy(alpha = 0.85f).toArgb()
                    }

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        val t = if (reducedMotion) 0f else shaderClock.timeSeconds()
                        val energy = if (reducedMotion) 0.1f else prosodyEnvelope.sampleEnergy(t)
                        val spin = if (reducedMotion) 0f else t * 0.28f

                        native.drawCircle(cx, cy, rOuter * (1.5f + 0.35f * energy), haloPaint)
                        native.drawPath(wingPath, wingPaint)
                        native.drawPath(ringPath, foilStrokePaint)
                        native.drawPath(diamondNodesPath, foilFillPaint)

                        // 8-point compass star rose
                        starRosePath.rewind()
                        val points = 8
                        for (i in 0 until points * 2) {
                            val a = spin + i * (PI.toFloat() / points)
                            val rad = if (i % 2 == 0) rOuter * 0.90f else rInner * 0.36f
                            val px = cx + cos(a) * rad
                            val py = cy + sin(a) * rad
                            if (i == 0) starRosePath.moveTo(px, py) else starRosePath.lineTo(px, py)
                        }
                        starRosePath.close()
                        native.drawPath(starRosePath, foilStrokePaint)
                        native.drawCircle(cx, cy, 2.2.dp.toPx(), foilFillPaint)
                    }
                }
        )

        Text(
            text = pluralStringResource(R.plurals.section_sentences, section.totalChunks, unitLabel, section.totalChunks),
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.8.sp,
            color = palette.accent,
            textAlign = TextAlign.Center
        )

        if (section.title.isNotBlank()) {
            Text(
                text = section.title,
                fontFamily = FontFamily.Serif,
                fontSize = 21.sp,
                lineHeight = 27.sp,
                fontWeight = FontWeight.Bold,
                color = palette.readerFg,
                textAlign = TextAlign.Center,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 12.dp)
            )
        }

        OrnamentalFiligreeDivider(
            palette = palette,
            compact = false
        )
    }
}

/**
 * Symmetrical Ornamental Filigree Rule & Colophon Tailpiece.
 * Pre-allocates Bezier scroll paths and diamond finials inside `drawWithCache` (ZERO `onDraw` allocations!).
 */
@Composable
private fun OrnamentalFiligreeDivider(
    palette: ReaderPalette,
    compact: Boolean,
    modifier: Modifier = Modifier
) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(if (compact) 14.dp else 20.dp)
            .drawWithCache {
                val cx = size.width * 0.5f
                val cy = size.height * 0.5f
                val halfSpan = (size.width * (if (compact) 0.28f else 0.38f)).coerceAtLeast(36f)
                val diamondR = if (compact) 2.8.dp.toPx() else 4.0.dp.toPx()

                val rulePath = Path().apply {
                    // Left & right tapered filigree rules + S-scroll curls
                    moveTo(cx - diamondR * 2.4f, cy)
                    lineTo(cx - halfSpan, cy)
                    moveTo(cx + diamondR * 2.4f, cy)
                    lineTo(cx + halfSpan, cy)

                    if (!compact) {
                        val curlW = 16.dp.toPx()
                        val curlH = 4.2.dp.toPx()
                        moveTo(cx - diamondR * 2.2f, cy)
                        cubicTo(cx - diamondR * 2.2f - curlW * 0.4f, cy - curlH, cx - diamondR * 2.2f - curlW * 0.7f, cy + curlH, cx - diamondR * 2.2f - curlW, cy)
                        moveTo(cx + diamondR * 2.2f, cy)
                        cubicTo(cx + diamondR * 2.2f + curlW * 0.4f, cy - curlH, cx + diamondR * 2.2f + curlW * 0.7f, cy + curlH, cx + diamondR * 2.2f + curlW, cy)
                    }
                }
                val gemPath = Path().apply {
                    moveTo(cx, cy - diamondR)
                    lineTo(cx + diamondR * 1.25f, cy)
                    lineTo(cx, cy + diamondR)
                    lineTo(cx - diamondR * 1.25f, cy)
                    close()

                    val pip = diamondR * 0.52f
                    val pxL = cx - diamondR * 2.1f
                    val pxR = cx + diamondR * 2.1f
                    addCircle(pxL, cy, pip, Path.Direction.CW)
                    addCircle(pxR, cy, pip, Path.Direction.CW)
                }

                val rulePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 0.95.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    color = palette.foilAccent.copy(alpha = if (palette.isDark) 0.52f else 0.62f).toArgb()
                }
                val gemPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.FILL
                    color = palette.accentSecondary.copy(alpha = if (palette.isDark) 0.78f else 0.72f).toArgb()
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    native.drawPath(rulePath, rulePaint)
                    native.drawPath(gemPath, gemPaint)
                }
            }
    )
}

internal fun findOpeningDropCapParagraphIndex(section: DocumentSection): Int {
    val openingBody = section.paragraphs.firstOrNull { para ->
        para.kind == BlockKind.PARAGRAPH && para.text.trim().length >= 24
    } ?: return -1
    return if (resolveParagraphDropCapLetter(openingBody, section) != null) {
        openingBody.index
    } else {
        -1
    }
}

internal fun resolveParagraphDropCapLetter(
    paragraph: ParagraphBlock,
    section: DocumentSection
): Char? {
    if (paragraph.kind != BlockKind.PARAGRAPH || paragraph.text.trim().length < 24) return null
    val firstChunkIdx = paragraph.chunkIndices.firstOrNull() ?: return null
    val firstChunkText = section.chunks.getOrNull(firstChunkIdx)?.text ?: return null
    if (firstChunkText.length < 2) return null
    val leading = firstChunkText[0]
    return if (leading.isLetter()) leading.uppercaseChar() else null
}

internal fun renderDropCapAwareChunkText(
    chunkText: String,
    chunkPositionInParagraph: Int,
    dropCapLetter: Char?
): String {
    return if (
        chunkPositionInParagraph == 0 &&
        dropCapLetter != null &&
        chunkText.length >= 2 &&
        chunkText[0].isLetter()
    ) {
        chunkText.drop(1)
    } else {
        chunkText
    }
}

internal fun isDropCapMedallionActive(
    isParagraphActive: Boolean,
    paragraph: ParagraphBlock,
    activeChunkIndex: Int
): Boolean {
    val openingChunkIndex = paragraph.chunkIndices.firstOrNull() ?: return false
    return isParagraphActive && openingChunkIndex == activeChunkIndex
}

/**
 * Illuminated Manuscript Drop-Cap Medallion Tile framing the opening narrative paragraph of a chapter.
 * Pre-allocates gilded double-border cartouche, corner diamond fleurons, and radial filigree rosette
 * inside `drawWithCache` (ZERO `onDraw` allocations!).
 */
@Composable
private fun IlluminatedDropCapFrame(
    letter: Char,
    isHighlighted: Boolean,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    Box(
        modifier = modifier
            .padding(end = 10.dp, top = 2.dp)
            .size(width = 44.dp, height = 48.dp)
            .drawWithCache {
                val w = size.width
                val h = size.height
                val cx = w * 0.5f
                val cy = h * 0.5f
                val r = 9.dp.toPx()
                val inset = 3.2.dp.toPx()

                val rosettePath = Path().apply {
                    val rad = minOf(w, h) * 0.36f
                    addCircle(cx, cy, rad, Path.Direction.CW)
                    for (i in 0 until 8) {
                        val a = i * (PI.toFloat() * 0.25f)
                        moveTo(cx + cos(a) * rad * 0.45f, cy + sin(a) * rad * 0.45f)
                        lineTo(cx + cos(a) * rad, cy + sin(a) * rad)
                    }
                    // Corner diamond fleurons
                    val d = 2.2.dp.toPx()
                    val corners = floatArrayOf(inset, inset, w - inset, inset, inset, h - inset, w - inset, h - inset)
                    var c = 0
                    while (c < corners.size) {
                        val x = corners[c]
                        val y = corners[c + 1]
                        addCircle(x, y, d * 0.6f, Path.Direction.CW)
                        c += 2
                    }
                }

                val topHighlightAlpha = if (isHighlighted) {
                    if (palette.isDark) 0.88f else 0.72f
                } else {
                    if (palette.isDark) 0.56f else 0.40f
                }
                val fillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = LinearGradient(
                        0f,
                        0f,
                        w,
                        h,
                        intArrayOf(
                            palette.highlightBg.copy(alpha = topHighlightAlpha).toArgb(),
                            palette.surfaceAlt.copy(alpha = 0.90f).toArgb()
                        ),
                        null,
                        Shader.TileMode.CLAMP
                    )
                }
                val outerBorderPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = (if (isHighlighted) 1.6.dp else 1.2.dp).toPx()
                    color = (if (isHighlighted) palette.playbackAccent else palette.foilAccent.copy(alpha = 0.80f)).toArgb()
                }
                val filigreePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 0.75.dp.toPx()
                    color = (if (isHighlighted) palette.playbackAccent.copy(alpha = 0.58f) else palette.accentSecondary.copy(alpha = 0.44f)).toArgb()
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    native.drawRoundRect(0.6f, 0.6f, w - 0.6f, h - 0.6f, r, r, fillPaint)
                    native.drawRoundRect(0.6f, 0.6f, w - 0.6f, h - 0.6f, r, r, outerBorderPaint)
                    native.drawRoundRect(inset, inset, w - inset, h - inset, r * 0.65f, r * 0.65f, filigreePaint)
                    native.drawPath(rosettePath, filigreePaint)
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = letter.toString(),
            fontFamily = FontFamily.Serif,
            fontSize = 24.sp,
            fontWeight = FontWeight.Bold,
            color = if (isHighlighted) palette.playbackAccent else palette.accent
        )
    }
}

@Composable
private fun OcrActionBanner(
    section: DocumentSection,
    isRunningOcr: Boolean,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    onRunOcr: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(16.dp)
    val actionCapsuleShape = RoundedCornerShape(14.dp)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(palette.surface)
            .border(1.dp, palette.glassBorder, shape)
            .drawWithCache {
                val laserMatrix = Matrix()
                val laserGrad = LinearGradient(
                    0f,
                    0f,
                    size.width * 0.45f,
                    0f,
                    intArrayOf(
                        Color.Transparent.toArgb(),
                        palette.accent.copy(alpha = 0.24f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.5f, 1f),
                    Shader.TileMode.CLAMP
                )
                val laserPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = laserGrad
                }
                onDrawBehind {
                    if (isRunningOcr) {
                        val phase = (shaderClock.timeSeconds() * 0.85f) % 1f
                        val x = -size.width * 0.35f + phase * size.width * 1.35f
                        laserMatrix.reset()
                        laserMatrix.setTranslate(x, 0f)
                        laserGrad.setLocalMatrix(laserMatrix)
                        drawContext.canvas.nativeCanvas.drawRect(0f, 0f, size.width, size.height, laserPaint)
                    }
                }
            }
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = if (section.ocrApplied) {
                stringResource(R.string.ocr_complete)
            } else {
                stringResource(R.string.ocr_scanned_page)
            },
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.text
        )
        Text(
            text = stringResource(R.string.ocr_description),
            fontSize = 12.sp,
            lineHeight = 17.sp,
            color = palette.textMuted
        )
        Row(
            modifier = Modifier
                .heightIn(min = 44.dp)
                .tactile3DPress(
                    enabled = !isRunningOcr,
                    directionalTiltYDeg = 6f,
                    pressPitchXDeg = 8f,
                    pressedScale = 0.94f,
                    onClick = { if (!isRunningOcr) onRunOcr() }
                )
                .clip(actionCapsuleShape)
                .background(if (!isRunningOcr) palette.accent else palette.surfaceAlt.copy(alpha = 0.72f))
                .border(
                    width = 1.dp,
                    color = if (!isRunningOcr) Color.White.copy(alpha = 0.30f) else palette.glassBorder,
                    shape = actionCapsuleShape
                )
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 14.dp,
                    timeProvider = shaderClock::timeSeconds,
                    tiltXProvider = parallaxState::tiltX,
                    tiltYProvider = parallaxState::tiltY
                )
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center
        ) {
            val contentTint = if (!isRunningOcr) palette.accentFg else palette.text
            if (isRunningOcr) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = palette.playbackAccent
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = stringResource(R.string.scanning_page_on_device),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = contentTint
                )
            } else {
                Icon(
                    imageVector = Icons.Rounded.DocumentScanner,
                    contentDescription = null,
                    tint = contentTint,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(7.dp))
                Text(
                    text = stringResource(R.string.run_on_device_ocr),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = contentTint
                )
            }
        }
    }
}

@Immutable
private data class SentenceLineBox(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float
)

private fun extractSentenceLineBoxes(
    layout: TextLayoutResult,
    range: IntRange
): List<SentenceLineBox> {
    val textLen = layout.layoutInput.text.length
    if (textLen == 0 || range.isEmpty()) return emptyList()
    val start = range.first.coerceIn(0, textLen - 1)
    val endExclusive = (range.last + 1).coerceIn(start + 1, textLen)
    val lastInclusive = (endExclusive - 1).coerceAtLeast(start)

    val firstLine = layout.getLineForOffset(start)
    val lastLine = layout.getLineForOffset(lastInclusive)
    if (lastLine < firstLine) return emptyList()

    val boxes = ArrayList<SentenceLineBox>((lastLine - firstLine + 1).coerceAtMost(24))
    for (line in firstLine..lastLine) {
        val lineStart = max(start, layout.getLineStart(line))
        val lineEnd = min(endExclusive, layout.getLineEnd(line, visibleEnd = true))
        val top = layout.getLineTop(line)
        val bottom = layout.getLineBottom(line)
        if (lineEnd <= lineStart) {
            val l = layout.getLineLeft(line)
            val r = layout.getLineRight(line)
            if (r > l + 1f) {
                boxes.add(SentenceLineBox(l, top, r, bottom))
            }
        } else {
            val firstBox = layout.getBoundingBox(lineStart)
            val lastBox = layout.getBoundingBox((lineEnd - 1).coerceAtLeast(lineStart))
            val minL = if (line == firstLine) {
                min(firstBox.left, lastBox.left)
            } else {
                min(layout.getLineLeft(line), min(firstBox.left, lastBox.left))
            }
            val maxR = if (line == lastLine) {
                max(firstBox.right, lastBox.right)
            } else {
                max(layout.getLineRight(line), max(firstBox.right, lastBox.right))
            }
            if (maxR > minL + 1f) {
                boxes.add(SentenceLineBox(minL, top, maxR, bottom))
            }
        }
    }
    return boxes
}

/**
 * Fluid Spring-Gliding Luminous Sentence Lens + Acoustic Underline Glow:
 * - Uses `TextLayoutResult` (`onTextLayout`) to compute merged per-line bounding boxes for the
 *   active spoken sentence's character range.
 * - Spring-interpolates a soft rounded Luminous Sentence Lens + glowing Acoustic Underline
 *   smoothly from sentence to sentence inside `drawWithCache` (zero per-frame allocations!),
 *   breathing live with `SpeechProsodyEnvelope`.
 */
internal val LocalSentenceDrawObserver = staticCompositionLocalOf<((Int) -> Unit)?> { null }

@Composable
private fun ParagraphSpotlightItem(
    paragraph: ParagraphBlock,
    section: DocumentSection,
    activeChunkIndex: Int,
    isParagraphActive: Boolean,
    fontSizeSp: Float,
    lineHeightMultiplier: Float,
    fontFamily: FontFamily,
    dropCapLetter: Char? = null,
    shaderClock: ShaderTimeSource,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    onActiveSentenceBounds: (SentenceBounds) -> Unit,
    onSentenceClick: (Int) -> Unit
) {
    val palette = LocalReaderPalette.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val topPadPx = with(LocalDensity.current) { 9.dp.toPx() }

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

    val spotlightElevation = remember { Animatable(if (isParagraphActive) 1f else 0f) }
    val tapMicroPop = remember { Animatable(1f) }

    LaunchedEffect(isParagraphActive, reducedMotion) {
        val target = if (isParagraphActive) 1f else 0f
        if (reducedMotion) {
            spotlightElevation.snapTo(target)
        } else {
            spotlightElevation.animateTo(
                targetValue = target,
                animationSpec = spring(dampingRatio = 0.78f, stiffness = 280f)
            )
        }
    }

    val latestSentenceClick by rememberUpdatedState(onSentenceClick)
    val latestReportBounds by rememberUpdatedState(onActiveSentenceBounds)
    val drawObserver = LocalSentenceDrawObserver.current
    val observeSentence = if (drawObserver != null && isParagraphActive) {
        Modifier.drawWithContent {
            drawContent()
            drawObserver(activeChunkIndex)
        }
    } else Modifier

    val (annotated, chunkCharRanges) = remember(
        section,
        paragraph,
        activeChunkIndex,
        palette,
        baseWeight,
        baseStyle,
        dropCapLetter
    ) {
        val ranges = HashMap<Int, IntRange>(paragraph.chunkIndices.size)
        val built = buildAnnotatedString {
            paragraph.chunkIndices.forEachIndexed { idx, chunkIdx ->
                val chunk = section.chunks.getOrNull(chunkIdx) ?: return@forEachIndexed
                val renderedChunkText = renderDropCapAwareChunkText(
                    chunkText = chunk.text,
                    chunkPositionInParagraph = idx,
                    dropCapLetter = dropCapLetter
                )
                if (renderedChunkText.isEmpty()) return@forEachIndexed
                if (this.length > 0) append(" ")
                val startOffset = this.length
                val isActive = chunkIdx == activeChunkIndex
                val spanStyle = if (isActive) {
                    // Foreground adopts WCAG-verified highlightFg while the rounded Luminous Sentence Lens
                    // glides smoothly behind the text lines in drawWithCache!
                    SpanStyle(
                        color = palette.highlightFg,
                        fontWeight = if (baseWeight == FontWeight.Bold) FontWeight.Bold else FontWeight.Medium,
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
                        linkInteractionListener = {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            if (!reducedMotion) {
                                scope.launch {
                                    tapMicroPop.snapTo(0.975f)
                                    tapMicroPop.animateTo(
                                        targetValue = 1f,
                                        animationSpec = spring(
                                            dampingRatio = Spring.DampingRatioLowBouncy,
                                            stiffness = Spring.StiffnessMedium
                                        )
                                    )
                                }
                            }
                            latestSentenceClick(chunkIdx)
                        }
                    )
                )
                append(renderedChunkText)
                pop()
                val endOffset = (this.length - 1).coerceAtLeast(startOffset)
                ranges[chunkIdx] = startOffset..endOffset
            }
        }
        built to ranges
    }

    var textLayoutResult by remember { mutableStateOf<TextLayoutResult?>(null) }
    var previousLensBoxes by remember { mutableStateOf<List<SentenceLineBox>>(emptyList()) }
    var currentLensBoxes by remember { mutableStateOf<List<SentenceLineBox>>(emptyList()) }
    val lensGlideProgress = remember { Animatable(1f) }

    val range = chunkCharRanges[activeChunkIndex]
    val targetBoxes by remember(range) {
        derivedStateOf {
            val layout = textLayoutResult
            if (layout == null || range == null) emptyList() else extractSentenceLineBoxes(layout, range)
        }
    }
    LaunchedEffect(activeChunkIndex, topPadPx, targetBoxes) {
        if (targetBoxes.isNotEmpty()) {
            latestReportBounds(SentenceBounds(topPadPx + targetBoxes.first().top, topPadPx + targetBoxes.last().bottom))
        }
    }

    // Styling the new link causes another text layout. Restarting the glide on that
    // callback can cancel it at frame zero even though the destination hasn't changed.
    LaunchedEffect(targetBoxes, reducedMotion) {
        if (targetBoxes.isEmpty()) {
            previousLensBoxes = emptyList()
            currentLensBoxes = emptyList()
            return@LaunchedEffect
        }
        if (reducedMotion || currentLensBoxes.isEmpty()) {
            previousLensBoxes = targetBoxes
            currentLensBoxes = targetBoxes
            lensGlideProgress.snapTo(1f)
        } else {
            previousLensBoxes = currentLensBoxes
            currentLensBoxes = targetBoxes
            lensGlideProgress.snapTo(0f)
            lensGlideProgress.animateTo(
                targetValue = 1f,
                animationSpec = spring(dampingRatio = 0.80f, stiffness = 360f)
            )
        }
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .graphicsLayer {
                val elev = spotlightElevation.value
                val pop = tapMicroPop.value
                if (!reducedMotion && (elev > 0.005f || pop != 1f)) {
                    cameraDistance = 16f * density
                    val s = (1f + elev * 0.011f) * pop
                    scaleX = s
                    scaleY = s
                    translationY = -elev * 1.5.dp.toPx()
                }
            }
            // Animated Luminous Paragraph Aura Card drawn with zero allocations!
            .drawWithCache {
                val corner = 14.dp.toPx()
                val auraRect = RectF(1f, 1f, size.width - 1f, size.height - 1f)
                val cardFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.surface.toArgb()
                }
                val quoteFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.surface.copy(alpha = 0.62f).toArgb()
                }
                val auraMatrix = Matrix()
                val auraGrad = LinearGradient(
                    0f,
                    0f,
                    size.width.coerceAtLeast(1f),
                    size.height.coerceAtLeast(1f),
                    intArrayOf(
                        palette.playbackAccent.toArgb(),
                        palette.auroraSecondary.toArgb(),
                        palette.playbackAccent.copy(alpha = 0.35f).toArgb()
                    ),
                    floatArrayOf(0f, 0.5f, 1f),
                    Shader.TileMode.MIRROR
                )
                val auraBorderPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.5.dp.toPx()
                    shader = auraGrad
                }

                onDrawBehind {
                    val elev = spotlightElevation.value
                    val native = drawContext.canvas.nativeCanvas
                    if (paragraph.kind == BlockKind.QUOTE && elev <= 0.02f) {
                        native.drawRoundRect(auraRect, corner, corner, quoteFillPaint)
                    }
                    if (elev > 0.01f) {
                        cardFillPaint.alpha = (elev * (if (palette.isDark) 0.72f else 0.88f) * 255f)
                            .toInt()
                            .coerceIn(0, 235)
                        native.drawRoundRect(auraRect, corner, corner, cardFillPaint)

                        val t = shaderClock.timeSeconds()
                        val energy = if (isParagraphActive) prosodyEnvelope.sampleEnergy(t) else 0.08f
                        auraMatrix.reset()
                        auraMatrix.setTranslate(t * 85f, t * 42f)
                        auraGrad.setLocalMatrix(auraMatrix)
                        val pulse = 0.45f + 0.55f * energy
                        auraBorderPaint.alpha = (elev * pulse * 255f).toInt().coerceIn(0, 255)
                        native.drawRoundRect(auraRect, corner, corner, auraBorderPaint)
                    }
                }
            }
            .padding(
                start = if (paragraph.kind == BlockKind.LIST_ITEM) 18.dp else 12.dp,
                end = 12.dp,
                top = 9.dp,
                bottom = 9.dp
            )
    ) {
        if (dropCapLetter != null) {
            val isDropCapActive = isDropCapMedallionActive(
                isParagraphActive = isParagraphActive,
                paragraph = paragraph,
                activeChunkIndex = activeChunkIndex
            )
            IlluminatedDropCapFrame(
                letter = dropCapLetter,
                isHighlighted = isDropCapActive
            )
        }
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
            fontFamily = fontFamily,
            onTextLayout = { textLayoutResult = it },
            modifier = Modifier
                .weight(1f)
                .then(observeSentence)
                // Spring-Gliding Luminous Sentence Lens + Acoustic Underline Glow (ZERO onDraw allocations!)
                .drawWithCache {
                    val padX = 5.dp.toPx()
                    val padY = 1.8.dp.toPx()
                    val pillRadius = 7.dp.toPx()
                    val lensRect = RectF()
                    val underlineRect = RectF()

                    val lensFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.highlightBg.toArgb()
                    }
                    val lensRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.dp.toPx()
                        color = palette.playbackAccent.copy(alpha = 0.55f).toArgb()
                    }
                    val underlineMatrix = Matrix()
                    val underlineGrad = LinearGradient(
                        0f,
                        0f,
                        size.width.coerceAtLeast(1f),
                        0f,
                        intArrayOf(
                            palette.playbackAccent.toArgb(),
                            palette.auroraSecondary.toArgb(),
                            palette.playbackAccent.toArgb()
                        ),
                        floatArrayOf(0f, 0.5f, 1f),
                        Shader.TileMode.MIRROR
                    )
                    val underlinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = underlineGrad
                    }

                    onDrawBehind {
                        // First layout and reduced motion can paint immediately, before effects run.
                        val direct = reducedMotion || currentLensBoxes.isEmpty()
                        val targetList = if (direct) targetBoxes else currentLensBoxes
                        if (!isParagraphActive || targetList.isEmpty()) return@onDrawBehind

                        val prevList = if (direct) targetList else previousLensBoxes.ifEmpty { targetList }
                        val g = if (direct) 1f else lensGlideProgress.value.coerceIn(0f, 1f)
                        val t = shaderClock.timeSeconds()
                        val energy = prosodyEnvelope.sampleEnergy(t)
                        val native = drawContext.canvas.nativeCanvas

                        val count = max(targetList.size, prevList.size)
                        lensFillPaint.alpha = ((0.88f + 0.12f * energy) * 255f).toInt().coerceIn(0, 255)
                        lensRimPaint.alpha = ((0.30f + 0.55f * energy) * 255f).toInt().coerceIn(0, 235)

                        underlineMatrix.reset()
                        underlineMatrix.setTranslate(t * 72f, 0f)
                        underlineGrad.setLocalMatrix(underlineMatrix)
                        underlinePaint.alpha = ((0.42f + 0.58f * energy) * 255f).toInt().coerceIn(0, 255)

                        for (i in 0 until count) {
                            val src = prevList[min(i, prevList.lastIndex)]
                            val dst = targetList[min(i, targetList.lastIndex)]
                            val l = (src.left + (dst.left - src.left) * g - padX).coerceAtLeast(-padX)
                            val top = src.top + (dst.top - src.top) * g - padY
                            val r = (src.right + (dst.right - src.right) * g + padX).coerceAtMost(size.width + padX)
                            val bot = src.bottom + (dst.bottom - src.bottom) * g + padY

                            // Fade out excess trailing lines smoothly during multi-line -> single-line glide
                            val lineWeight = when {
                                i >= targetList.size -> (1f - g)
                                i >= prevList.size -> g
                                else -> 1f
                            }
                            if (lineWeight > 0.02f && r > l + 2f) {
                                val savedFillAlpha = lensFillPaint.alpha
                                val savedRimAlpha = lensRimPaint.alpha
                                lensFillPaint.alpha = (savedFillAlpha * lineWeight).toInt().coerceIn(0, 255)
                                lensRimPaint.alpha = (savedRimAlpha * lineWeight).toInt().coerceIn(0, 255)

                                lensRect.set(l, top, r, bot)
                                native.drawRoundRect(lensRect, pillRadius, pillRadius, lensFillPaint)
                                native.drawRoundRect(lensRect, pillRadius, pillRadius, lensRimPaint)

                                // Acoustic Underline Glow beneath each active line
                                val ulHeight = (1.8.dp.toPx() + 1.0.dp.toPx() * energy) * lineWeight
                                underlineRect.set(
                                    l + 4.dp.toPx(),
                                    bot - ulHeight,
                                    (r - 4.dp.toPx()).coerceAtLeast(l + 6.dp.toPx()),
                                    bot
                                )
                                native.drawRoundRect(underlineRect, ulHeight, ulHeight, underlinePaint)

                                lensFillPaint.alpha = savedFillAlpha
                                lensRimPaint.alpha = savedRimAlpha
                            }
                        }
                    }
                }
        )
    }
}

/**
 * Visual PDF Page Canvas with:
 * - Spring-animated double-tap & `+` / `-` / `100%` zoom + direct 2-finger pinch/pan (`0.5x–3.0x`)
 * - Floating 3D elevated paper-sheet framing
 * - Perspective-horizon ML Kit OCR laser sweep with recognized-line shimmer pulses!
 */
@Composable
private fun PdfPageCanvas(
    bitmap: Bitmap?,
    renderFailed: Boolean,
    section: DocumentSection,
    isRunningOcr: Boolean,
    shaderClock: ShaderTimeSource,
    reducedMotion: Boolean,
    topOverlayPadding: Dp,
    bottomOverlayPadding: Dp,
    onZoomStateChanged: (Boolean) -> Unit,
    onRunOcr: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    val zoomScale = remember(section.index) { Animatable(1f) }
    val panX = remember(section.index) { Animatable(0f) }
    val panY = remember(section.index) { Animatable(0f) }

    var canvasWidth by remember { mutableFloatStateOf(1f) }
    var canvasHeight by remember { mutableFloatStateOf(1f) }

    val isCurrentlyZoomed by remember(zoomScale) {
        derivedStateOf { zoomScale.value > 1.05f }
    }
    LaunchedEffect(isCurrentlyZoomed) {
        onZoomStateChanged(isCurrentlyZoomed)
    }

    fun clampOffsetForScale(targetScale: Float, rawOffset: Offset): Offset {
        if (targetScale <= 1.0f) return Offset.Zero
        val limitX = (canvasWidth * 0.5f) * (targetScale - 1f)
        val limitY = (canvasHeight * 0.5f) * (targetScale - 1f)
        return Offset(
            rawOffset.x.coerceIn(-limitX, limitX),
            rawOffset.y.coerceIn(-limitY, limitY)
        )
    }

    fun animateZoomTo(nextScaleRaw: Float, nextOffsetRaw: Offset = Offset(panX.value, panY.value)) {
        val targetScale = nextScaleRaw.coerceIn(0.5f, 3.0f)
        val targetOffset = clampOffsetForScale(targetScale, nextOffsetRaw)
        scope.launch {
            if (reducedMotion) {
                zoomScale.snapTo(targetScale)
                panX.snapTo(targetOffset.x)
                panY.snapTo(targetOffset.y)
            } else {
                val spec = spring<Float>(dampingRatio = 0.80f, stiffness = 320f)
                launch { zoomScale.animateTo(targetScale, spec) }
                launch { panX.animateTo(targetOffset.x, spec) }
                launch { panY.animateTo(targetOffset.y, spec) }
            }
        }
    }

    Box(
        modifier = modifier
            .background(palette.bg)
            .clipToBounds()
            .onSizeChanged {
                canvasWidth = it.width.toFloat().coerceAtLeast(1f)
                canvasHeight = it.height.toFloat().coerceAtLeast(1f)
            }
            .pointerInput(section.index) {
                detectTapGestures(
                    onDoubleTap = { tapPos ->
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        if (zoomScale.value > 1.15f) {
                            animateZoomTo(1.0f, Offset.Zero)
                        } else {
                            val center = Offset(size.width * 0.5f, size.height * 0.5f)
                            val focus = (center - tapPos) * 0.85f
                            animateZoomTo(2.0f, focus)
                        }
                    }
                )
            }
            .pointerInput(section.index) {
                detectTransformGestures { centroid, pan, zoom, _ ->
                    val currScale = zoomScale.value
                    val nextScale = (currScale * zoom).coerceIn(0.5f, 3.0f)
                    val nextOffset = if (nextScale <= 1.0f) {
                        Offset.Zero
                    } else {
                        val center = Offset(size.width / 2f, size.height / 2f)
                        val focus = centroid - center
                        val currOff = Offset(panX.value, panY.value)
                        val proposed = focus + (currOff - focus) * (nextScale / currScale.coerceAtLeast(0.5f)) + pan
                        clampOffsetForScale(nextScale, proposed)
                    }
                    scope.launch {
                        zoomScale.snapTo(nextScale)
                        panX.snapTo(nextOffset.x)
                        panY.snapTo(nextOffset.y)
                    }
                }
            }
            // Perspective-Horizon ML Kit OCR Laser Sweep + Recognized-Line Shimmer Pulses (ZERO allocations!)
            .drawWithCache {
                val beamHeight = 84.dp.toPx()
                val beamMatrix = Matrix()
                val lineRect = RectF()
                val beamGrad = LinearGradient(
                    0f,
                    -beamHeight,
                    0f,
                    14.dp.toPx(),
                    intArrayOf(
                        Color.Transparent.toArgb(),
                        palette.auroraSecondary.copy(alpha = 0.18f).toArgb(),
                        palette.playbackAccent.copy(alpha = 0.48f).toArgb(),
                        Color.White.copy(alpha = 0.92f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.52f, 0.86f, 0.96f, 1f),
                    Shader.TileMode.CLAMP
                )
                val beamPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = beamGrad
                }
                val perspectiveGridPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.copy(alpha = 0.16f).toArgb()
                    strokeWidth = 1.dp.toPx()
                }
                val linePulsePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.toArgb()
                }
                val reticlePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.toArgb()
                    strokeWidth = 2.4.dp.toPx()
                    style = android.graphics.Paint.Style.STROKE
                    strokeCap = android.graphics.Paint.Cap.ROUND
                }

                onDrawWithContent {
                    drawContent()
                    if (isRunningOcr) {
                        val native = drawContext.canvas.nativeCanvas
                        val t = if (reducedMotion) 0.5f else shaderClock.timeSeconds()
                        val sweepNorm = 0.5f - 0.5f * cos(t * 2.25f)
                        val topScan = topOverlayPadding.toPx() + 12.dp.toPx()
                        val botScan = (size.height - bottomOverlayPadding.toPx() - 12.dp.toPx()).coerceAtLeast(topScan + 60f)
                        val laserY = topScan + (botScan - topScan) * sweepNorm

                        // Perspective-horizon converging scan rays from vanishing apex above top center
                        val vanishX = size.width * 0.5f
                        val vanishY = topScan - 130.dp.toPx()
                        val rayCount = 9
                        for (i in 0..rayCount) {
                            val frac = i.toFloat() / rayCount
                            val bottomX = -size.width * 0.12f + frac * size.width * 1.24f
                            native.drawLine(vanishX, vanishY, bottomX, botScan, perspectiveGridPaint)
                        }

                        // Recognized-line shimmer pulses glowing in the wake behind the laser horizon
                        val totalSimLines = 11
                        val marginX = size.width * 0.15f
                        for (row in 0 until totalSimLines) {
                            val rowFrac = (row + 0.5f) / totalSimLines
                            val rowY = topScan + (botScan - topScan) * rowFrac
                            val distBehind = laserY - rowY
                            if (distBehind in 0f..110.dp.toPx()) {
                                val pulse = (1f - distBehind / 110.dp.toPx()).let { it * it }
                                val lineSpan = if (row % 4 == 3) 0.46f else 0.70f
                                linePulsePaint.alpha = (pulse * 115f).toInt().coerceIn(0, 140)
                                lineRect.set(
                                    marginX,
                                    rowY - 2.5.dp.toPx(),
                                    marginX + size.width * lineSpan,
                                    rowY + 2.5.dp.toPx()
                                )
                                native.drawRoundRect(lineRect, 4.dp.toPx(), 4.dp.toPx(), linePulsePaint)
                            }
                        }

                        // Sweeping horizon laser beam
                        beamMatrix.reset()
                        beamMatrix.setTranslate(0f, laserY)
                        beamGrad.setLocalMatrix(beamMatrix)
                        native.drawRect(0f, topScan, size.width, botScan, beamPaint)

                        // Corner holographic targeting reticles
                        val pad = 18.dp.toPx()
                        val arm = 22.dp.toPx()
                        val right = size.width - pad
                        native.drawLine(pad, topScan, pad + arm, topScan, reticlePaint)
                        native.drawLine(pad, topScan, pad, topScan + arm, reticlePaint)
                        native.drawLine(right - arm, topScan, right, topScan, reticlePaint)
                        native.drawLine(right, topScan, right, topScan + arm, reticlePaint)
                        native.drawLine(pad, botScan - arm, pad, botScan, reticlePaint)
                        native.drawLine(pad, botScan, pad + arm, botScan, reticlePaint)
                        native.drawLine(right - arm, botScan, right, botScan, reticlePaint)
                        native.drawLine(right, botScan - arm, right, botScan, reticlePaint)
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        if (bitmap != null) {
            val imageBitmap = remember(bitmap) { bitmap.asImageBitmap() }
            // Floating 3D Paper-Sheet Framing around the PDF page
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(
                        start = 14.dp,
                        end = 14.dp,
                        top = topOverlayPadding + 8.dp,
                        bottom = bottomOverlayPadding + 8.dp
                    )
                    .graphicsLayer {
                        val s = zoomScale.value
                        scaleX = s
                        scaleY = s
                        translationX = panX.value
                        translationY = panY.value
                    }
                    .drawWithCache {
                        val r = 10.dp.toPx()
                        val shadowRect = RectF(2.dp.toPx(), 6.dp.toPx(), size.width - 2.dp.toPx(), size.height + 4.dp.toPx())
                        val shadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color.Black.copy(alpha = if (palette.isDark) 0.52f else 0.18f).toArgb()
                        }
                        onDrawBehind {
                            drawContext.canvas.nativeCanvas.drawRoundRect(shadowRect, r, r, shadowPaint)
                        }
                    }
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.White)
                    .border(1.dp, palette.border, RoundedCornerShape(10.dp)),
                contentAlignment = Alignment.Center
            ) {
                Image(
                    bitmap = imageBitmap,
                    contentDescription = section.title,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize()
                )
            }
        } else if (renderFailed) {
            Text(
                text = stringResource(R.string.pdf_render_failure),
                modifier = Modifier.padding(20.dp),
                color = palette.text
            )
        } else {
            CircularProgressIndicator(color = palette.accent)
        }

        // Floating Spring-Zoom Capsule (0.5x - 3.0x)
        Row(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(start = 14.dp, bottom = bottomOverlayPadding + 10.dp)
                .clip(CircleShape)
                .background(palette.readerBg)
                .background(palette.glassSurface)
                .border(1.dp, palette.glassBorder, CircleShape)
                .padding(horizontal = 6.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(30.dp)
                    .clip(CircleShape)
                    .tactile3DPress(
                        directionalTiltYDeg = -10f,
                        onClick = { animateZoomTo(zoomScale.value - 0.25f) }
                    ),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.Remove, stringResource(R.string.zoom_out), tint = palette.text, modifier = Modifier.size(16.dp))
            }
            PdfZoomPercentReadout(
                zoomScaleProvider = { zoomScale.value },
                accent = palette.accent,
                onResetZoom = { animateZoomTo(1.0f, Offset.Zero) }
            )
            Box(
                modifier = Modifier
                    .size(30.dp)
                    .clip(CircleShape)
                    .tactile3DPress(
                        directionalTiltYDeg = 10f,
                        onClick = { animateZoomTo(zoomScale.value + 0.25f) }
                    ),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.Add, stringResource(R.string.zoom_in), tint = palette.text, modifier = Modifier.size(16.dp))
            }
        }

        if (isRunningOcr) {
            Row(
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = topOverlayPadding + 12.dp)
                    .clip(CircleShape)
                    .background(palette.readerBg)
                    .background(palette.glassSurface)
                    .border(1.dp, palette.playbackAccent, CircleShape)
                    .padding(horizontal = 14.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(14.dp),
                    strokeWidth = 2.dp,
                    color = palette.playbackAccent
                )
                Text(
                    text = stringResource(R.string.ml_kit_horizon_laser_ocr),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.text
                )
            }
        } else if (section.needsOcr || section.chunks.isEmpty()) {
            Row(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 14.dp, bottom = bottomOverlayPadding + 10.dp)
                    .tactile3DPress(onClick = onRunOcr)
                    .clip(CircleShape)
                    .background(palette.accent)
                    .border(1.dp, Color.White.copy(alpha = 0.28f), CircleShape)
                    .padding(horizontal = 14.dp, vertical = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Icon(Icons.Rounded.DocumentScanner, contentDescription = null, tint = palette.accentFg, modifier = Modifier.size(16.dp))
                Text(stringResource(R.string.ocr_page), fontSize = 12.sp, fontWeight = FontWeight.Bold, color = palette.accentFg)
            }
        }
    }
}

@Composable
private fun PdfZoomPercentReadout(
    zoomScaleProvider: () -> Float,
    accent: Color,
    onResetZoom: () -> Unit
) {
    val zoomPercent by remember(zoomScaleProvider) {
        derivedStateOf { (zoomScaleProvider() * 100f).roundToInt() }
    }
    Text(
        text = stringResource(R.string.percent, zoomPercent),
        fontSize = 11.sp,
        fontWeight = FontWeight.Bold,
        color = accent,
        modifier = Modifier
            .clip(CircleShape)
            .tactile3DPress(onClick = onResetZoom)
            .padding(horizontal = 6.dp, vertical = 4.dp)
    )
}

/**
 * Levitating Z-Stack 3D Spatial Glass Transport Dock:
 * - Elevation shadow + accent under-glow + `opticalGlassBevel` dual-edge Fresnel rim
 * - 3D Hinged Spring Unfold for the Machined Anodized & Glass Flywheel Speed Rotor
 * - Refractive Glass Lens Chapter Scrubber with sentence micro-ticks & floating 3D callout badge
 * - Recessed 3D Optical Glass Rocker Keycaps + Prosody-driven Acoustic Play/Pause Core
 */
@Composable
private fun SpatialGlassTransportDock(
    onMinimize: () -> Unit,
    section: DocumentSection,
    preferences: ReaderPreferences,
    playbackState: PlaybackState,
    exportState: ExportUiState,
    showInlineRotaryDial: Boolean,
    onToggleInlineRotaryDial: () -> Unit,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    onTogglePlayPause: () -> Unit,
    onPreviousSentence: () -> Unit,
    onNextSentence: () -> Unit,
    onPreviousSection: () -> Unit,
    onNextSection: () -> Unit,
    onSpeedChange: (Float) -> Unit,
    onScrubChunk: (Int) -> Unit,
    onOpenToc: () -> Unit,
    onOpenBookmarks: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenSpeedSheet: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onRequestExportWav: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val haptic = LocalHapticFeedback.current
    val total = section.chunks.size
    val current = (playbackState.chunkIndex + 1).coerceIn(0, total)

    // 3D Hinged Spring Unfold state for inline speed flywheel dial
    val dialUnfold = remember { Animatable(if (showInlineRotaryDial) 1f else 0f) }
    val shouldComposeDial by remember {
        derivedStateOf { showInlineRotaryDial || dialUnfold.value > 0.01f }
    }
    LaunchedEffect(showInlineRotaryDial, reducedMotion) {
        val target = if (showInlineRotaryDial) 1f else 0f
        if (reducedMotion) {
            dialUnfold.snapTo(target)
        } else {
            dialUnfold.animateTo(
                targetValue = target,
                animationSpec = spring(dampingRatio = 0.76f, stiffness = 280f)
            )
        }
    }

    val dockShape = RoundedCornerShape(28.dp)

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 10.dp, vertical = 6.dp)
            .drawLevitatingCapsuleShadow(
                accent = palette.playbackAccent,
                isDark = palette.isDark,
                cornerRadius = 28.dp
            )
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 16f * density
                    rotationX = -parallaxState.tiltY() * 2.2f
                    rotationY = parallaxState.tiltX() * 2.2f
                }
            }
            .clip(dockShape)
            .background(palette.readerBg)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, dockShape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 28.dp,
                timeProvider = shaderClock::timeSeconds,
                tiltXProvider = parallaxState::tiltX,
                tiltYProvider = parallaxState::tiltY
            )
    ) {
        // Pointer-consuming surface barrier behind dock controls so taps/drags on glass padding/readouts never bleed through
        Box(
            modifier = Modifier
                .matchParentSize()
                .glassCapsulePointerBarrier()
        )
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp, end = 14.dp, top = 4.dp, bottom = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
        // 3D Hinged Spring Unfold for Inline Machined Flywheel Speed Rotor (layout & layer phase ONLY!)
        if (shouldComposeDial) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .layout { measurable, constraints ->
                        val placeable = measurable.measure(constraints)
                        val frac = dialUnfold.value.coerceIn(0f, 1f)
                        val liveH = (placeable.height * frac).roundToInt()
                        layout(placeable.width, liveH) {
                            placeable.placeRelative(0, liveH - placeable.height)
                        }
                    }
                    .graphicsLayer {
                        val p = dialUnfold.value
                        alpha = p.coerceIn(0f, 1f)
                        if (!reducedMotion) {
                            cameraDistance = 14f * density
                            transformOrigin = TransformOrigin(0.5f, 1f)
                            rotationX = (1f - p) * -66f
                            val s = 0.88f + 0.12f * p
                            scaleX = s
                            scaleY = s
                        }
                    }
            ) {
                TactileRotarySpeedArcDial(
                    currentSpeed = preferences.speed,
                    onSpeedChange = onSpeedChange,
                    dialHeight = 122.dp,
                    onOpenFullSheet = onOpenSpeedSheet
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(Modifier.weight(1f)) {
                WideBandHarmonicOscilloscope(
                    palette = palette,
                    speed = preferences.speed,
                    isPlaying = playbackState.isPlaying,
                    isBuffering = playbackState.isBuffering,
                    shaderClock = shaderClock,
                    prosodyEnvelope = prosodyEnvelope,
                    reducedMotion = reducedMotion
                )
            }
            PlaybackPanelToggle(minimized = false, onClick = onMinimize)
        }

        // Refractive Glass Lens Chapter Scrubber with Sentence Micro-Markers & Floating 3D Callout Badge
        SpatialChapterScrubber(
            chunks = section.chunks,
            currentChunkIndex = playbackState.chunkIndex,
            totalChunks = total,
            shaderClock = shaderClock,
            parallaxState = parallaxState,
            reducedMotion = reducedMotion,
            onScrubToChunk = { targetChunk ->
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onScrubChunk(targetChunk)
            }
        )

        // Keep the speed and count at their natural widths, independent of the five transport keys.
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 48.dp)
                    .clip(CircleShape)
                    .readerControlPress(directionalTiltYDeg = -10f, onClick = onOpenServerSettings)
                    .padding(horizontal = 6.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Icon(
                    Icons.Rounded.Dns,
                    contentDescription = stringResource(R.string.narration_settings),
                    tint = palette.accent,
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = if (playbackState.usingFallback) {
                        stringResource(R.string.homelab_fallback)
                    } else if (preferences.local) {
                        stringResource(preferences.narrationProfile.displayName)
                    } else if (!preferences.canNarrate) {
                        stringResource(R.string.setup_tts)
                    } else {
                        preferences.speechModel.repo.substringAfterLast('/').ifBlank { preferences.voice }
                    },
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = palette.text,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Text(
                text = if (total == 0) stringResource(R.string.no_text) else stringResource(R.string.counter, current, total),
                fontSize = 10.5.sp,
                color = palette.textMuted,
                modifier = Modifier.padding(top = 2.dp, end = 4.dp)
            )
            Box(
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .readerControlPress(
                        directionalTiltYDeg = 10f,
                        onClick = onToggleInlineRotaryDial
                    )
                    .clip(CircleShape)
                    .background(
                        if (showInlineRotaryDial) palette.playbackAccent else palette.surfaceAlt
                    )
                    .border(1.dp, palette.glassBorder, CircleShape)
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = stringResource(R.string.speed_multiplier, preferences.speed),
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (showInlineRotaryDial) palette.accentFg else palette.accent
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly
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
                onNextSection = onNextSection
            )
        }

        // The speed wheel needs the extra vertical space. Otherwise wrap whole actions.
        FlowRow(
            modifier = Modifier.fillMaxWidth().then(
                if (showInlineRotaryDial) Modifier.horizontalScroll(rememberScrollState()) else Modifier
            ),
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            DockQuickPill(stringResource(R.string.toc), Icons.AutoMirrored.Rounded.List, onClick = onOpenToc)
            DockQuickPill(stringResource(R.string.bookmarks), Icons.Rounded.Bookmarks, onClick = onOpenBookmarks)
            DockQuickPill(stringResource(R.string.action_search), Icons.Rounded.Search, onClick = onOpenSearch)
            DockQuickPill(stringResource(R.string.theme), Icons.Rounded.Tune, onClick = onOpenAppearance)
            DockQuickPill(stringResource(R.string.speed_dial), Icons.Rounded.Speed, active = showInlineRotaryDial, onClick = onOpenSpeedSheet)
            DockQuickPill(stringResource(R.string.voice), Icons.Rounded.Dns, onClick = onOpenServerSettings)
            val wavLabel = if (exportState.isExporting && exportState.total > 0) {
                stringResource(R.string.wav_progress, exportState.done * 100 / exportState.total)
            } else {
                stringResource(R.string.wav_export)
            }
            DockQuickPill(
                label = wavLabel,
                icon = Icons.Rounded.Download,
                active = exportState.isExporting,
                onClick = onRequestExportWav
            )
        }
        }
    }
}

/**
 * Wide-Band Live Dual-Ribbon Cubic-Bezier Harmonic Oscilloscope Canvas embedded across
 * the floating 3D glass transport dock.
 *
 * Synthesizes two counter-phased cubic-Bezier harmonic ribbons dancing smoothly with
 * [SpeechProsodyEnvelope] and narration speed (`Path.rewind()` + pre-allocated `Paint`s —
 * ZERO per-frame object allocations!).
 */
@Composable
private fun WideBandHarmonicOscilloscope(
    palette: ReaderPalette,
    speed: Float,
    isPlaying: Boolean,
    isBuffering: Boolean,
    shaderClock: ShaderTimeSource,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean
) {
    val wellShape = RoundedCornerShape(13.dp)
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(34.dp)
            .clip(wellShape)
            .background(palette.bg.copy(alpha = if (palette.isDark) 0.48f else 0.62f))
            .border(0.85.dp, palette.glassBorder, wellShape)
            .drawWithCache {
                val w = size.width.coerceAtLeast(2f)
                val h = size.height.coerceAtLeast(2f)
                val midY = h * 0.5f
                val padX = 8.dp.toPx()
                val usableW = (w - padX * 2f).coerceAtLeast(4f)

                val ribbonPathA = Path()
                val ribbonFillPathA = Path()
                val ribbonPathB = Path()

                val baselinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.border.copy(alpha = 0.65f).toArgb()
                    strokeWidth = 0.85.dp.toPx()
                }
                val tickPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.textMuted.copy(alpha = 0.30f).toArgb()
                    strokeWidth = 0.85.dp.toPx()
                }
                val fillPaintA = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.FILL
                    shader = LinearGradient(
                        0f,
                        0f,
                        w,
                        0f,
                        intArrayOf(
                            palette.playbackAccent.copy(alpha = 0.04f).toArgb(),
                            palette.playbackAccent.copy(alpha = if (palette.isDark) 0.24f else 0.18f).toArgb(),
                            palette.accentSecondary.copy(alpha = if (palette.isDark) 0.22f else 0.16f).toArgb(),
                            palette.playbackAccent.copy(alpha = 0.04f).toArgb()
                        ),
                        floatArrayOf(0f, 0.35f, 0.68f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val strokePaintA = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.8.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    shader = LinearGradient(
                        padX,
                        0f,
                        w - padX,
                        0f,
                        intArrayOf(
                            palette.accent.toArgb(),
                            palette.foilAccent.toArgb(),
                            palette.playbackAccent.toArgb()
                        ),
                        floatArrayOf(0f, 0.5f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val strokePaintB = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.25.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    shader = LinearGradient(
                        padX,
                        0f,
                        w - padX,
                        0f,
                        intArrayOf(
                            palette.accentSecondary.copy(alpha = 0.72f).toArgb(),
                            palette.auroraTertiary.copy(alpha = 0.85f).toArgb(),
                            palette.accentSecondary.copy(alpha = 0.72f).toArgb()
                        ),
                        floatArrayOf(0f, 0.5f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val pearlPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.FILL
                    color = palette.foilAccent.toArgb()
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    val t = if (reducedMotion) 0.35f else shaderClock.timeSeconds()
                    val energy = prosodyEnvelope.sampleEnergy(t).coerceIn(0f, 1f)
                    val safeSpeed = speed.coerceIn(0.5f, 2.0f)

                    // Studio horizon baseline & precision dB micro-ticks
                    native.drawLine(padX, midY, w - padX, midY, baselinePaint)
                    val tickCount = 16
                    val tickHalf = 2.2.dp.toPx()
                    for (i in 0..tickCount) {
                        val tx = padX + usableW * (i.toFloat() / tickCount)
                        native.drawLine(tx, midY - tickHalf, tx, midY + tickHalf, tickPaint)
                    }

                    val activeMotion = isPlaying || isBuffering || prosodyEnvelope.isRingingDown
                    val maxAmp = (h * 0.40f) * (if (activeMotion) (0.18f + 0.82f * energy) else 0.11f)
                    val freqA = 2.6f + 0.85f * safeSpeed
                    val freqB = 3.9f + 1.10f * safeSpeed
                    val phaseA = t * (3.6f + 1.8f * safeSpeed)
                    val phaseB = -t * (2.9f + 1.5f * safeSpeed)

                    val segments = 16
                    val stepU = 1f / segments

                    ribbonPathA.rewind()
                    ribbonFillPathA.rewind()
                    ribbonPathB.rewind()

                    val startX = padX
                    val startYA = sampleOscilloscopeWaveA(0f, midY, maxAmp, freqA, phaseA)
                    val startYB = sampleOscilloscopeWaveB(0f, midY, maxAmp, freqB, phaseB)
                    ribbonPathA.moveTo(startX, startYA)
                    ribbonFillPathA.moveTo(startX, midY)
                    ribbonFillPathA.lineTo(startX, startYA)
                    ribbonPathB.moveTo(startX, startYB)

                    for (s in 0 until segments) {
                        val u0 = s * stepU
                        val u1 = (s + 1) * stepU
                        val uMidA = u0 + stepU * 0.34f
                        val uMidB = u0 + stepU * 0.66f

                        val x1 = padX + usableW * u1
                        val cx1 = padX + usableW * uMidA
                        val cx2 = padX + usableW * uMidB

                        val yA1 = sampleOscilloscopeWaveA(u1, midY, maxAmp, freqA, phaseA)
                        val cyA1 = sampleOscilloscopeWaveA(uMidA, midY, maxAmp, freqA, phaseA)
                        val cyA2 = sampleOscilloscopeWaveA(uMidB, midY, maxAmp, freqA, phaseA)
                        ribbonPathA.cubicTo(cx1, cyA1, cx2, cyA2, x1, yA1)
                        ribbonFillPathA.cubicTo(cx1, cyA1, cx2, cyA2, x1, yA1)

                        val yB1 = sampleOscilloscopeWaveB(u1, midY, maxAmp, freqB, phaseB)
                        val cyB1 = sampleOscilloscopeWaveB(uMidA, midY, maxAmp, freqB, phaseB)
                        val cyB2 = sampleOscilloscopeWaveB(uMidB, midY, maxAmp, freqB, phaseB)
                        ribbonPathB.cubicTo(cx1, cyB1, cx2, cyB2, x1, yB1)
                    }

                    ribbonFillPathA.lineTo(padX + usableW, midY)
                    ribbonFillPathA.close()

                    native.drawPath(ribbonFillPathA, fillPaintA)
                    native.drawPath(ribbonPathB, strokePaintB)
                    native.drawPath(ribbonPathA, strokePaintA)

                    // Luminous harmonic crest pearls at quarter, center & three-quarter nodes
                    if (energy > 0.14f) {
                        pearlPaint.alpha = ((0.40f + 0.60f * energy) * 255f).toInt().coerceIn(0, 235)
                        val r = (1.5.dp.toPx() + 0.9.dp.toPx() * energy)
                        for (n in 1..3) {
                            val nu = n * 0.25f
                            native.drawCircle(
                                padX + usableW * nu,
                                sampleOscilloscopeWaveA(nu, midY, maxAmp, freqA, phaseA),
                                r,
                                pearlPaint
                            )
                        }
                    }
                }
            }
    )
}

private fun sampleOscilloscopeWaveA(
    u: Float,
    midY: Float,
    maxAmp: Float,
    freqA: Float,
    phaseA: Float
): Float {
    val env = sin(u * PI.toFloat())
    val carrier = sin(u * freqA * 2f * PI.toFloat() - phaseA)
    val mod = 0.68f + 0.32f * cos(u * 5.2f + phaseA * 0.45f)
    return midY - env * maxAmp * carrier * mod
}

private fun sampleOscilloscopeWaveB(
    u: Float,
    midY: Float,
    maxAmp: Float,
    freqB: Float,
    phaseB: Float
): Float {
    val env = sin(u * PI.toFloat())
    val carrier = cos(u * freqB * 2f * PI.toFloat() + phaseB)
    return midY + env * (maxAmp * 0.72f) * carrier
}

@Composable
internal fun DockTransportButtons(
    playbackState: PlaybackState,
    shaderClock: ShaderTimeSource,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    onTogglePlayPause: () -> Unit,
    onPreviousSentence: () -> Unit,
    onNextSentence: () -> Unit,
    onPreviousSection: () -> Unit,
    onNextSection: () -> Unit,
    compact: Boolean = false,
    showChapterButtons: Boolean = true
) {
    val palette = LocalReaderPalette.current
    if (showChapterButtons) {
        Recessed3DRockerKeycap(
            icon = Icons.Rounded.FastRewind,
            contentDescription = stringResource(R.string.previous_chapter),
            tiltYDeg = -18f,
            tint = palette.textMuted,
            keySize = 48.dp,
            iconSize = 20.dp,
            onClick = onPreviousSection
        )
    }
    Recessed3DRockerKeycap(
        icon = Icons.Rounded.SkipPrevious,
        contentDescription = stringResource(R.string.previous_sentence),
        tiltYDeg = -16f,
        tint = palette.text,
        keySize = 48.dp,
        iconSize = 25.dp,
        onClick = onPreviousSentence
    )

    AcousticPlayPauseCore(
        isPlaying = playbackState.isPlaying,
        isBuffering = playbackState.isBuffering,
        shaderClock = shaderClock,
        prosodyEnvelope = prosodyEnvelope,
        reducedMotion = reducedMotion,
        diameter = if (compact) 48.dp else 72.dp,
        onClick = onTogglePlayPause
    )

    Recessed3DRockerKeycap(
        icon = Icons.Rounded.SkipNext,
        contentDescription = stringResource(R.string.next_sentence),
        tiltYDeg = 16f,
        tint = palette.text,
        keySize = 48.dp,
        iconSize = 25.dp,
        onClick = onNextSentence
    )
    if (showChapterButtons) {
        Recessed3DRockerKeycap(
            icon = Icons.Rounded.FastForward,
            contentDescription = stringResource(R.string.next_chapter),
            tiltYDeg = 18f,
            tint = palette.textMuted,
            keySize = 48.dp,
            iconSize = 20.dp,
            onClick = onNextSection
        )
    }
}

@Composable
private fun AcousticPlayPauseCore(
    isPlaying: Boolean,
    isBuffering: Boolean,
    shaderClock: ShaderTimeSource,
    prosodyEnvelope: SpeechProsodyEnvelope,
    reducedMotion: Boolean,
    diameter: Dp,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val label = stringResource(if (isPlaying || isBuffering) R.string.action_pause else R.string.action_play)
    Box(
        modifier = Modifier
            .size(diameter)
            .readerControlPress(
                pressPitchXDeg = 9f,
                pressedScale = 0.91f,
                onClick = onClick
            )
            .semantics { contentDescription = label }
            // Outer Concentric Harmonic Wave Rings driven by living prosody + 600ms ring-down (ZERO allocs!)
            .drawWithCache {
                val cx = size.width * 0.5f
                val cy = size.height * 0.5f
                val maxR = minOf(size.width, size.height) * 0.5f
                val ringPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.6.dp.toPx()
                }
                val arcRect = RectF(4.dp.toPx(), 4.dp.toPx(), size.width - 4.dp.toPx(), size.height - 4.dp.toPx())

                onDrawBehind {
                    if (!reducedMotion) {
                        val native = drawContext.canvas.nativeCanvas
                        val t = shaderClock.timeSeconds()
                        val energy = prosodyEnvelope.energy()
                        if (isBuffering) {
                            ringPaint.color = palette.auroraSecondary.toArgb()
                            ringPaint.alpha = 205
                            val startDeg = (t * 210f) % 360f
                            native.drawArc(arcRect, startDeg, 120f, false, ringPaint)
                            native.drawArc(arcRect, startDeg + 180f, 120f, false, ringPaint)
                        } else if (energy > 0.11f) {
                            val intensity = ((energy - 0.10f) / 0.85f).coerceIn(0f, 1f)
                            for (i in 0..1) {
                                val phase = ((t * 0.78f) + i * 0.5f) % 1f
                                val r = maxR * (0.72f + 0.28f * phase)
                                ringPaint.color = palette.playbackAccent.toArgb()
                                ringPaint.alpha = (((1f - phase) * 0.72f * intensity) * 255f)
                                    .toInt()
                                    .coerceIn(0, 200)
                                native.drawCircle(cx, cy, r, ringPaint)
                            }
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(diameter - 16.dp)
                .harmonicAcousticOrb(
                    primaryColor = palette.playbackAccent,
                    secondaryColor = palette.auroraSecondary,
                    timeProvider = shaderClock::timeSeconds,
                    speakingEnergyProvider = prosodyEnvelope::energy,
                    modeProvider = {
                        when {
                            isBuffering -> AcousticOrbMode.BUFFERING
                            isPlaying || prosodyEnvelope.isRingingDown -> AcousticOrbMode.SPEAKING
                            else -> AcousticOrbMode.PAUSED
                        }
                    }
                ),
            contentAlignment = Alignment.Center
        ) {
            if (isBuffering) {
                CircularProgressIndicator(
                    modifier = Modifier.size(24.dp),
                    strokeWidth = 2.5.dp,
                    color = palette.accentFg
                )
            } else {
                Icon(
                    imageVector = if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                    contentDescription = null,
                    tint = palette.accentFg,
                    modifier = Modifier.size(if (diameter < 60.dp) 24.dp else 30.dp)
                )
            }
        }
    }
}

/**
 * Recessed 3D Optical Glass Rocker Keycap for transport skip controls.
 */
@Composable
private fun Recessed3DRockerKeycap(
    icon: ImageVector,
    contentDescription: String,
    tiltYDeg: Float,
    tint: Color,
    keySize: Dp,
    iconSize: Dp,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(14.dp)

    Box(
        modifier = Modifier
            .size(keySize)
            .readerControlPress(
                directionalTiltYDeg = tiltYDeg,
                pressPitchXDeg = 8f,
                pressedScale = 0.89f,
                onClick = onClick
            )
            .clip(shape)
            .drawWithCache {
                val r = 14.dp.toPx()
                val dishRect = RectF(0.5f, 0.5f, size.width - 0.5f, size.height - 0.5f)
                // Recessed concave glass dish gradient + directional rim catch-light
                val dishPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = LinearGradient(
                        0f,
                        0f,
                        0f,
                        size.height,
                        intArrayOf(
                            Color.Black.copy(alpha = if (palette.isDark) 0.28f else 0.08f).toArgb(),
                            palette.surfaceAlt.copy(alpha = 0.72f).toArgb(),
                            Color.White.copy(alpha = if (palette.isDark) 0.08f else 0.45f).toArgb()
                        ),
                        floatArrayOf(0f, 0.55f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val startColor = if (tiltYDeg < 0f) {
                    palette.playbackAccent.copy(alpha = 0.48f)
                } else {
                    palette.glassBorder
                }
                val endColor = if (tiltYDeg > 0f) {
                    palette.playbackAccent.copy(alpha = 0.48f)
                } else {
                    palette.glassBorder
                }
                val rimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.1.dp.toPx()
                    shader = LinearGradient(
                        0f,
                        0f,
                        size.width,
                        size.height,
                        intArrayOf(startColor.toArgb(), endColor.toArgb()),
                        null,
                        Shader.TileMode.CLAMP
                    )
                }
                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    native.drawRoundRect(dishRect, r, r, dishPaint)
                    native.drawRoundRect(dishRect, r, r, rimPaint)
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = tint,
            modifier = Modifier.size(iconSize)
        )
    }
}

@Composable
private fun DockQuickPill(
    label: String,
    icon: ImageVector,
    active: Boolean = false,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    Row(
        modifier = Modifier
            .heightIn(min = 48.dp)
            .readerControlPress(pressedScale = 0.93f, onClick = onClick)
            .clip(CircleShape)
            .background(if (active) palette.highlightBg else palette.surfaceAlt.copy(alpha = 0.85f))
            .border(
                width = 1.dp,
                color = if (active) palette.playbackAccent else palette.border,
                shape = CircleShape
            )
            .padding(horizontal = 7.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (active) palette.playbackAccent else palette.accent,
            modifier = Modifier.size(13.5.dp)
        )
        Text(
            text = label,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (active) palette.highlightFg else palette.text
        )
    }
}

/**
 * Spatial Chapter Sentence Scrubber with:
 * - Sentence tick micro-markers along the recessed channel
 * - Spring-inflating Refractive Optical Glass Lens Thumb
 * - Floating 3D Sentence Callout Badge while scrubbing
 */
@Composable
private fun SpatialChapterScrubber(
    chunks: List<SpeechChunk>,
    currentChunkIndex: Int,
    totalChunks: Int,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onScrubToChunk: (Int) -> Unit
) {
    val palette = LocalReaderPalette.current
    val scope = rememberCoroutineScope()
    var trackWidthPx by remember { mutableFloatStateOf(1f) }
    var scrubPreviewChunk by remember { mutableIntStateOf(-1) }
    var retainedPreviewChunk by remember { mutableIntStateOf(0) }
    val thumbInflate = remember { Animatable(0f) }
    val latestOnScrub by rememberUpdatedState(onScrubToChunk)
    val haptic = LocalHapticFeedback.current

    val isScrubbing = scrubPreviewChunk >= 0
    if (isScrubbing) {
        retainedPreviewChunk = scrubPreviewChunk
    }

    LaunchedEffect(isScrubbing, reducedMotion) {
        val target = if (isScrubbing) 1f else 0f
        if (reducedMotion) {
            thumbInflate.snapTo(target)
        } else {
            thumbInflate.animateTo(
                targetValue = target,
                animationSpec = spring(
                    dampingRatio = Spring.DampingRatioLowBouncy,
                    stiffness = Spring.StiffnessMedium
                )
            )
        }
    }

    val showCallout by remember {
        derivedStateOf { isScrubbing || thumbInflate.value > 0.03f }
    }

    val effectiveChunk = if (isScrubbing) scrubPreviewChunk else currentChunkIndex
    val progress = if (totalChunks > 1) {
        (effectiveChunk.toFloat() / (totalChunks - 1).toFloat()).coerceIn(0f, 1f)
    } else if (totalChunks == 1) {
        1f
    } else {
        0f
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        // Floating 3D Sentence Callout Badge while scrubbing
        if (showCallout && totalChunks > 0) {
            val previewIdx = retainedPreviewChunk.coerceIn(0, totalChunks - 1)
            val snippet = chunks.getOrNull(previewIdx)?.text.orEmpty()
            val calloutShape = RoundedCornerShape(14.dp)

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .graphicsLayer {
                        val inf = thumbInflate.value.coerceIn(0f, 1.15f)
                        alpha = inf.coerceIn(0f, 1f)
                        if (!reducedMotion) {
                            cameraDistance = 12f * density
                            rotationX = (1f - inf) * 16f
                            val s = 0.92f + 0.08f * inf
                            scaleX = s
                            scaleY = s
                        }
                    }
                    .clip(calloutShape)
                    .background(palette.surface.copy(alpha = 0.94f))
                    .border(1.dp, palette.playbackAccent.copy(alpha = 0.55f), calloutShape)
                    .opticalGlassBevel(
                        palette = palette,
                        cornerRadius = 14.dp,
                        timeProvider = shaderClock::timeSeconds,
                        tiltXProvider = parallaxState::tiltX,
                        tiltYProvider = parallaxState::tiltY
                    )
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = stringResource(R.string.scrub_sentence, previewIdx + 1, totalChunks),
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 1.2.sp,
                    color = palette.playbackAccent
                )
                if (snippet.isNotBlank()) {
                    Text(
                        text = snippet,
                        fontSize = 12.sp,
                        color = palette.text,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        val scrubberLabel = stringResource(R.string.reader_go_to_sentence)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(48.dp)
                .semantics {
                    if (totalChunks > 1) {
                        contentDescription = scrubberLabel
                        val lastChunk = totalChunks - 1
                        progressBarRangeInfo = ProgressBarRangeInfo(effectiveChunk.toFloat(), 0f..lastChunk.toFloat())
                        setProgress { target ->
                            latestOnScrub(target.roundToInt().coerceIn(0, lastChunk))
                            true
                        }
                    }
                }
                .focusable(enabled = totalChunks > 1)
                .onSizeChanged { trackWidthPx = it.width.toFloat().coerceAtLeast(1f) }
                .pointerInput(totalChunks) {
                    if (totalChunks <= 1) return@pointerInput
                    detectTapGestures { pos ->
                        val frac = (pos.x / trackWidthPx).coerceIn(0f, 1f)
                        val target = (frac * (totalChunks - 1)).roundToInt().coerceIn(0, totalChunks - 1)
                        scope.launch {
                            if (!reducedMotion) {
                                thumbInflate.snapTo(0.85f)
                                thumbInflate.animateTo(0f, spring(Spring.DampingRatioLowBouncy, Spring.StiffnessMedium))
                            }
                        }
                        latestOnScrub(target)
                    }
                }
                .pointerInput(totalChunks) {
                    if (totalChunks <= 1) return@pointerInput
                    detectHorizontalDragGestures(
                        onDragStart = { pos ->
                            val frac = (pos.x / trackWidthPx).coerceIn(0f, 1f)
                            scrubPreviewChunk = (frac * (totalChunks - 1)).roundToInt().coerceIn(0, totalChunks - 1)
                        },
                        onHorizontalDrag = { change, _ ->
                            change.consume()
                            val frac = (change.position.x / trackWidthPx).coerceIn(0f, 1f)
                            val candidate = (frac * (totalChunks - 1)).roundToInt().coerceIn(0, totalChunks - 1)
                            if (candidate != scrubPreviewChunk) {
                                scrubPreviewChunk = candidate
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                        },
                        onDragCancel = { scrubPreviewChunk = -1 },
                        onDragEnd = {
                            val finalChunk = scrubPreviewChunk
                            scrubPreviewChunk = -1
                            if (finalChunk in 0 until totalChunks) {
                                latestOnScrub(finalChunk)
                            }
                        }
                    )
                }
                .drawWithCache {
                    val trackH = 5.5.dp.toPx()
                    val cy = size.height * 0.5f
                    val baseThumbR = 6.5.dp.toPx()
                    val lensMatrix = Matrix()

                    val trackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.border.toArgb()
                        strokeWidth = trackH
                        strokeCap = android.graphics.Paint.Cap.ROUND
                    }
                    val activePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.playbackAccent.toArgb()
                        strokeWidth = trackH
                        strokeCap = android.graphics.Paint.Cap.ROUND
                    }
                    val tickActivePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.accentFg.copy(alpha = 0.65f).toArgb()
                        strokeWidth = 1.1.dp.toPx()
                        strokeCap = android.graphics.Paint.Cap.ROUND
                    }
                    val tickIdlePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.textMuted.copy(alpha = 0.48f).toArgb()
                        strokeWidth = 1.1.dp.toPx()
                        strokeCap = android.graphics.Paint.Cap.ROUND
                    }
                    val lensSphereGrad = RadialGradient(
                        -2.dp.toPx(),
                        -2.dp.toPx(),
                        baseThumbR * 2.2f,
                        intArrayOf(
                            Color.White.copy(alpha = 0.75f).toArgb(),
                            palette.playbackAccent.copy(alpha = 0.35f).toArgb(),
                            palette.auroraSecondary.copy(alpha = 0.45f).toArgb()
                        ),
                        floatArrayOf(0f, 0.55f, 1f),
                        Shader.TileMode.CLAMP
                    )
                    val lensSpherePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = lensSphereGrad
                    }
                    val lensFresnelPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.3.dp.toPx()
                        color = Color.White.copy(alpha = 0.80f).toArgb()
                    }
                    val thumbCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.playbackAccent.toArgb()
                    }

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        val inflate = thumbInflate.value.coerceIn(0f, 1.25f)
                        val pad = baseThumbR * 1.7f + 2.dp.toPx()
                        val usableW = (size.width - pad * 2f).coerceAtLeast(1f)
                        val thumbX = pad + usableW * progress

                        native.drawLine(pad, cy, pad + usableW, cy, trackPaint)
                        native.drawLine(pad, cy, thumbX, cy, activePaint)

                        // Sentence tick micro-markers (subsampled cleanly up to 42 ticks)
                        if (totalChunks > 1) {
                            val markerCount = min(totalChunks, 42)
                            val halfTick = 1.6.dp.toPx()
                            for (i in 0 until markerCount) {
                                val f = i.toFloat() / (markerCount - 1).coerceAtLeast(1)
                                val mx = pad + usableW * f
                                val pPaint = if (mx <= thumbX + 0.5f) tickActivePaint else tickIdlePaint
                                native.drawLine(mx, cy - halfTick, mx, cy + halfTick, pPaint)
                            }
                        }

                        // Spring-Inflating Refractive Optical Glass Lens Thumb
                        if (totalChunks > 0) {
                            val outerLensR = baseThumbR * (1.35f + 0.62f * inflate)
                            lensMatrix.reset()
                            lensMatrix.setTranslate(thumbX, cy)
                            lensSphereGrad.setLocalMatrix(lensMatrix)
                            native.drawCircle(thumbX, cy, outerLensR, lensSpherePaint)
                            native.drawCircle(thumbX, cy, outerLensR, lensFresnelPaint)
                            native.drawCircle(thumbX, cy, baseThumbR * (0.72f + 0.14f * inflate), thumbCorePaint)
                        }
                    }
                }
        )
    }
}

/**
 * 3D Machined Anodized & Optical Glass Flywheel Speed Rotor (0.50x–2.00x):
 * - Weighted spring `rotorFrac` chasing the quantized target speed
 * - Rotating anisotropic metallic sheen beneath the arc
 * - Recessed major detent dimples (`0.50×`, `0.75×`, `1.00×`, `1.25×`, `1.50×`, `1.75×`, `2.00×`)
 * - 3D specular jewel indicator + subtle angular 3D drag tilt
 */
@Composable
fun TactileRotarySpeedArcDial(
    currentSpeed: Float,
    onSpeedChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    dialHeight: Dp = 122.dp,
    onOpenFullSheet: (() -> Unit)? = null
) {
    val palette = LocalReaderPalette.current
    val reducedMotion = LocalSystemMotionScale.current == 0f
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val latestOnSpeedChange by rememberUpdatedState(onSpeedChange)
    var lastDetentSpeed by remember { mutableFloatStateOf(Spatial3DMath.quantizeSpeedDetent(currentSpeed)) }

    val targetFraction = Spatial3DMath.speedToNormalizedFraction(currentSpeed)
    val rotorFrac = remember { Animatable(targetFraction) }
    val dragTiltY = remember { Animatable(0f) }

    LaunchedEffect(targetFraction, reducedMotion) {
        if (reducedMotion) {
            rotorFrac.snapTo(targetFraction)
        } else {
            rotorFrac.animateTo(
                targetValue = targetFraction,
                animationSpec = spring(dampingRatio = 0.72f, stiffness = 310f)
            )
        }
    }

    fun updateFromTouch(touch: Offset, width: Float, height: Float) {
        val cx = width * 0.5f
        val cy = height * 0.92f
        val dx = touch.x - cx
        val dy = touch.y - cy
        if (!reducedMotion && width > 1f) {
            val normTilt = ((dx / (width * 0.45f)).coerceIn(-1f, 1f)) * 6.5f
            scope.launch { dragTiltY.snapTo(normTilt) }
        }

        var deg = Math.toDegrees(atan2(dy.toDouble(), dx.toDouble())).toFloat()
        if (deg < 0f) deg += 360f
        val clampedDeg = when {
            deg in 90f..195f -> 195f
            deg < 90f || deg > 345f -> if (dx < 0f) 195f else 345f
            else -> deg
        }
        val norm = ((clampedDeg - 195f) / 150f).coerceIn(0f, 1f)
        val rawSpeed = 0.50f + norm * 1.50f
        val quantized = Spatial3DMath.quantizeSpeedDetent(rawSpeed, step = 0.05f)
        if (abs(quantized - lastDetentSpeed) >= 0.045f) {
            lastDetentSpeed = quantized
            val isMajorDetent = abs((quantized * 4f) - (quantized * 4f).roundToInt()) < 0.02f
            haptic.performHapticFeedback(
                if (isMajorDetent) HapticFeedbackType.LongPress else HapticFeedbackType.TextHandleMove
            )
            latestOnSpeedChange(quantized)
        }
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(dialHeight)
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 14f * density
                    rotationY = dragTiltY.value
                }
            }
            .clip(RoundedCornerShape(20.dp))
            .background(palette.surfaceAlt.copy(alpha = 0.78f))
            .border(1.dp, palette.glassBorder, RoundedCornerShape(20.dp))
            .pointerInput(Unit) {
                detectTapGestures { pos ->
                    updateFromTouch(pos, size.width.toFloat(), size.height.toFloat())
                    if (!reducedMotion) {
                        scope.launch { dragTiltY.animateTo(0f, spring(0.75f, 260f)) }
                    }
                }
            }
            .pointerInput(Unit) {
                detectDragGestures(
                    onDragEnd = {
                        scope.launch { dragTiltY.animateTo(0f, spring(0.75f, 260f)) }
                    },
                    onDragCancel = {
                        scope.launch { dragTiltY.animateTo(0f, spring(0.75f, 260f)) }
                    },
                    onDrag = { change, _ ->
                        change.consume()
                        updateFromTouch(change.position, size.width.toFloat(), size.height.toFloat())
                    }
                )
            }
            .drawWithCache {
                val cx = size.width * 0.5f
                val cy = size.height * 0.92f
                val arcRadius = minOf(size.width * 0.40f, size.height * 0.74f)
                val wheelOuterR = arcRadius + 8.dp.toPx()
                val wheelInnerR = (arcRadius * 0.48f).coerceAtLeast(20.dp.toPx())
                val arcBounds = RectF(cx - arcRadius, cy - arcRadius, cx + arcRadius, cy + arcRadius)
                val wheelMatrix = Matrix()

                // Machined anodized rotor wheel body + rotating anisotropic metallic sheen
                val wheelBasePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = RadialGradient(
                        cx,
                        cy,
                        wheelOuterR,
                        intArrayOf(
                            palette.surface.copy(alpha = 0.95f).toArgb(),
                            palette.surfaceAlt.toArgb(),
                            palette.bg.copy(alpha = 0.85f).toArgb()
                        ),
                        floatArrayOf(0.25f, 0.78f, 1f),
                        Shader.TileMode.CLAMP
                    )
                }
                val anisoGrad = LinearGradient(
                    -wheelOuterR,
                    -wheelOuterR,
                    wheelOuterR,
                    wheelOuterR,
                    intArrayOf(
                        Color.Transparent.toArgb(),
                        Color.White.copy(alpha = if (palette.isDark) 0.16f else 0.45f).toArgb(),
                        palette.auroraSecondary.copy(alpha = 0.14f).toArgb(),
                        Color.Transparent.toArgb(),
                        Color.White.copy(alpha = if (palette.isDark) 0.12f else 0.35f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.25f, 0.42f, 0.60f, 0.82f, 1f),
                    Shader.TileMode.CLAMP
                )
                val anisoPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = anisoGrad
                }
                val wheelRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.2.dp.toPx()
                    color = palette.glassBorder.toArgb()
                }
                val hubPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.surface.copy(alpha = 0.92f).toArgb()
                }

                val dimpleShadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.Black.copy(alpha = if (palette.isDark) 0.55f else 0.22f).toArgb()
                }
                val dimpleActivePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.copy(alpha = 0.65f).toArgb()
                }
                val dimpleIdlePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.border.toArgb()
                }

                val trackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 6.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    color = palette.border.toArgb()
                }
                val activeArcPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 6.dp.toPx()
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    color = palette.playbackAccent.toArgb()
                }
                val tickPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    strokeCap = android.graphics.Paint.Cap.ROUND
                }
                val knobGlowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.copy(alpha = 0.36f).toArgb()
                }
                val knobPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = palette.playbackAccent.toArgb()
                }
                val knobSpecPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.White.toArgb()
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    val frac = rotorFrac.value.coerceIn(-0.04f, 1.04f)
                    val clampedFrac = frac.coerceIn(0f, 1f)

                    // 1. 3D Machined Anodized & Optical Glass Rotor Wheel with rotating anisotropic sheen
                    native.drawCircle(cx, cy, wheelOuterR, wheelBasePaint)
                    wheelMatrix.reset()
                    wheelMatrix.setRotate(frac * 150f - 45f)
                    wheelMatrix.postTranslate(cx, cy)
                    anisoGrad.setLocalMatrix(wheelMatrix)
                    native.drawCircle(cx, cy, wheelOuterR, anisoPaint)
                    native.drawCircle(cx, cy, wheelOuterR, wheelRimPaint)

                    // 2. Recessed Major Detent Dimples (0.50x, 0.75x, 1.00x, 1.25x, 1.50x, 1.75x, 2.00x)
                    val dimpleR = (arcRadius * 0.78f).coerceAtLeast(wheelInnerR + 6.dp.toPx())
                    for (major in 0..6) {
                        val mFrac = major / 6f
                        val mRad = (195f + 150f * mFrac) * (PI.toFloat() / 180f)
                        val dx = cx + cos(mRad) * dimpleR
                        val dy = cy + sin(mRad) * dimpleR
                        native.drawCircle(dx, dy - 0.6.dp.toPx(), 3.4.dp.toPx(), dimpleShadowPaint)
                        native.drawCircle(
                            dx,
                            dy,
                            2.6.dp.toPx(),
                            if (mFrac <= clampedFrac + 0.015f) dimpleActivePaint else dimpleIdlePaint
                        )
                    }

                    // Inner frosted glass rotor hub
                    native.drawCircle(cx, cy, wheelInnerR, hubPaint)
                    native.drawCircle(cx, cy, wheelInnerR, wheelRimPaint)

                    // 3. Speed Arc & 31 Precision Rotary Ticks
                    native.drawArc(arcBounds, 195f, 150f, false, trackPaint)
                    native.drawArc(arcBounds, 195f, 150f * clampedFrac, false, activeArcPaint)

                    val totalTicks = 30
                    for (i in 0..totalTicks) {
                        val tickFrac = i.toFloat() / totalTicks
                        val angleRad = (195f + 150f * tickFrac) * (PI.toFloat() / 180f)
                        val isMajor = i % 5 == 0
                        val innerR = arcRadius + (if (isMajor) 9.dp.toPx() else 11.dp.toPx())
                        val outerR = arcRadius + (if (isMajor) 17.dp.toPx() else 14.5.dp.toPx())
                        tickPaint.strokeWidth = if (isMajor) 2.2.dp.toPx() else 1.2.dp.toPx()
                        tickPaint.color = if (tickFrac <= clampedFrac + 0.005f) {
                            palette.playbackAccent.toArgb()
                        } else {
                            palette.textMuted.copy(alpha = 0.45f).toArgb()
                        }
                        native.drawLine(
                            cx + cos(angleRad) * innerR,
                            cy + sin(angleRad) * innerR,
                            cx + cos(angleRad) * outerR,
                            cy + sin(angleRad) * outerR,
                            tickPaint
                        )
                    }

                    // 4. 3D Specular Jewel Indicator riding the flywheel rim
                    val activeRad = (195f + 150f * frac) * (PI.toFloat() / 180f)
                    val kx = cx + cos(activeRad) * arcRadius
                    val ky = cy + sin(activeRad) * arcRadius
                    native.drawCircle(kx, ky, 12.dp.toPx(), knobGlowPaint)
                    native.drawCircle(kx, ky, 7.2.dp.toPx(), knobPaint)
                    native.drawCircle(kx - 1.8.dp.toPx(), ky - 1.8.dp.toPx(), 2.3.dp.toPx(), knobSpecPaint)
                }
            }
            .padding(horizontal = 14.dp, vertical = 8.dp)
    ) {
        Text(
            text = stringResource(R.string.speed_min),
            fontSize = 10.5.sp,
            color = palette.textMuted,
            modifier = Modifier.align(Alignment.BottomStart)
        )
        Column(
            modifier = Modifier.align(Alignment.BottomCenter),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text(
                text = stringResource(R.string.speed_multiplier, currentSpeed),
                fontSize = 19.sp,
                fontWeight = FontWeight.Bold,
                color = palette.text
            )
            Text(
                text = stringResource(R.string.flywheel_rotor),
                fontSize = 9.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.2.sp,
                color = palette.playbackAccent
            )
        }
        Row(
            modifier = Modifier.align(Alignment.BottomEnd),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (onOpenFullSheet != null) {
                Text(
                    text = stringResource(R.string.presets),
                    fontSize = 10.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.accent,
                    modifier = Modifier
                        .clip(CircleShape)
                        .tactile3DPress(onClick = onOpenFullSheet)
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
            }
            Text(
                text = stringResource(R.string.speed_max),
                fontSize = 10.5.sp,
                color = palette.textMuted
            )
        }
    }
}
