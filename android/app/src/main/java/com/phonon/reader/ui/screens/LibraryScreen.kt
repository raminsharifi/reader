package com.phonon.reader.ui.screens

import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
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
import androidx.compose.foundation.lazy.LazyListItemInfo
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridItemInfo
import androidx.compose.foundation.lazy.grid.LazyGridLayoutInfo
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.AutoStories
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.DocumentScanner
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.PictureAsPdf
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.phonon.reader.R
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.components.IridescentPaletteGemButton
import com.phonon.reader.ui.components.displayName
import com.phonon.reader.ui.motion.Book3DCard
import com.phonon.reader.ui.motion.CoverVisualAsset
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.motion.SpatialParallaxState
import com.phonon.reader.ui.motion.drawGenerativeCollectorCover
import com.phonon.reader.ui.motion.rememberCoverVisualAsset
import com.phonon.reader.ui.motion.rememberSpatialParallaxState
import com.phonon.reader.ui.motion.resolveGenerativeEditionColors
import com.phonon.reader.ui.motion.tactile3DPress
import com.phonon.reader.ui.shaders.AcousticOrbMode
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderClockMode
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.SpeechProsodyEnvelope
import com.phonon.reader.ui.shaders.acousticNebulaBackdrop
import com.phonon.reader.ui.shaders.floatingConstellationParticles
import com.phonon.reader.ui.shaders.harmonicAcousticOrb
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.shaders.rememberSpeechProsodyEnvelope
import com.phonon.reader.ui.theme.LocalReaderPalette
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import java.io.File
import java.text.NumberFormat
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

private const val LibraryCoverAspectRatio = 2f / 3f

private fun libraryCoverWidth(availableWidth: Dp, fraction: Float): Dp =
    (availableWidth * fraction).coerceIn(64.dp, 96.dp)

private fun Modifier.libraryButton(action: () -> Unit): Modifier = semantics(mergeDescendants = true) {
    role = Role.Button
    onClick {
        action()
        true
    }
}

@Composable
fun LibraryScreen(
    preferences: ReaderPreferences,
    recentEntries: List<LibraryEntry>,
    serverState: ServerUiState,
    isLoadingDocument: Boolean,
    bannerMessage: String?,
    coverFileProvider: (LibraryEntry) -> File?,
    onOpenFilePicker: () -> Unit,
    onOpenQuickRead: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onOpenEntry: (LibraryEntry) -> Unit,
    onDeleteEntry: (LibraryEntry) -> Unit,
    onDismissBanner: () -> Unit,
    onOpenPaletteStudio: () -> Unit = {},
    shaderClock: ShaderTimeSource? = null,
    parallaxState: SpatialParallaxState? = null,
    isSpeaking: Boolean = false,
    prosodyEnvelope: SpeechProsodyEnvelope? = null,
    onVisualActivityChanged: (Boolean) -> Unit = {}
) {
    val palette = LocalReaderPalette.current
    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    val haptic = LocalHapticFeedback.current
    val windowWidth = LocalReaderWindowSize.current.width
    val useAdaptiveGrid = windowWidth == ReaderWindowWidth.Medium || windowWidth == ReaderWindowWidth.Expanded
    // Keep a single lazy container and stable keys through window changes.
    val vaultGridState = rememberLazyGridState()
    val coverFlowListState = rememberLazyListState()
    val coverFlowSnapFling = rememberSnapFlingBehavior(lazyListState = coverFlowListState)
    var removal by remember { mutableStateOf<LibraryEntry?>(null) }
    var isHeroOrbiting by remember { mutableStateOf(false) }

    // Bounded initial entrance wake (2.5s) + 1.2s post-interaction settle wake -> 0 fps at rest!
    var isEntranceAwake by remember { mutableStateOf(!reducedMotion) }
    LaunchedEffect(reducedMotion) {
        if (!reducedMotion) {
            isEntranceAwake = true
            delay(2500L)
            isEntranceAwake = false
        } else {
            isEntranceAwake = false
        }
    }

    val isActivelyInteracting = vaultGridState.isScrollInProgress ||
        coverFlowListState.isScrollInProgress ||
        isHeroOrbiting
    var isInteractionSettleAwake by remember { mutableStateOf(false) }
    var wasInteracting by remember { mutableStateOf(false) }
    LaunchedEffect(isActivelyInteracting, reducedMotion) {
        if (reducedMotion) {
            wasInteracting = false
            isInteractionSettleAwake = false
        } else if (isActivelyInteracting) {
            wasInteracting = true
            isInteractionSettleAwake = true
        } else if (wasInteracting) {
            wasInteracting = false
            isInteractionSettleAwake = true
            delay(1200L)
            isInteractionSettleAwake = false
        }
    }

    var isModalSettleAwake by remember { mutableStateOf(false) }
    LaunchedEffect(removal != null, reducedMotion) {
        if (!reducedMotion && removal != null) {
            isModalSettleAwake = true
            delay(1200L)
            isModalSettleAwake = false
        } else {
            isModalSettleAwake = false
        }
    }

    val libraryFullRateActive = !reducedMotion && (
        isEntranceAwake ||
            isActivelyInteracting ||
            isInteractionSettleAwake ||
            isModalSettleAwake ||
            isLoadingDocument ||
            isSpeaking
        )
    val latestOnVisualActivity by rememberUpdatedState(onVisualActivityChanged)
    LaunchedEffect(libraryFullRateActive) {
        latestOnVisualActivity(libraryFullRateActive)
    }
    DisposableEffect(Unit) {
        onDispose { latestOnVisualActivity(false) }
    }

    val standaloneClockMode = when {
        reducedMotion -> ShaderClockMode.SUSPENDED
        libraryFullRateActive -> ShaderClockMode.FULL_RATE
        else -> ShaderClockMode.AMBIENT_30FPS
    }
    val clock = shaderClock ?: rememberPhononShaderClock(mode = standaloneClockMode)
    val parallax = parallaxState ?: rememberSpatialParallaxState(enabled = !reducedMotion)
    val prosody = prosodyEnvelope ?: rememberSpeechProsodyEnvelope(
        shaderClock = clock,
        isSpeaking = isSpeaking,
        speed = preferences.speed,
        reducedMotion = reducedMotion
    )

    val serverConfigured = preferences.speechBackendUrl.isNotBlank()
    val homelabConnected = preferences.local || (serverConfigured && serverState.vpnActive)

    removal?.let { entry ->
        Spatial3DConfirmRemovalModal(
            entry = entry,
            coverFile = coverFileProvider(entry),
            shaderClock = clock,
            parallaxState = parallax,
            reducedMotion = reducedMotion,
            onConfirmRemove = {
                removal = null
                onDeleteEntry(entry)
            },
            onDismiss = { removal = null }
        )
    }

    // Magnetic center-crossing detent haptics without per-frame recompositions or Iterator allocations!
    LaunchedEffect(coverFlowListState) {
        var lastCenteredIndex = -1
        snapshotFlow {
            val info = coverFlowListState.layoutInfo
            val visible = info.visibleItemsInfo
            if (visible.isEmpty()) {
                -1 to false
            } else {
                val center = (info.viewportStartOffset + info.viewportEndOffset) * 0.5f
                var closestIdx = -1
                var minDist = Float.MAX_VALUE
                for (i in 0 until visible.size) {
                    val item = visible[i]
                    val dist = abs((item.offset + item.size * 0.5f) - center)
                    if (dist < minDist) {
                        minDist = dist
                        closestIdx = item.index
                    }
                }
                closestIdx to coverFlowListState.isScrollInProgress
            }
        }
            .distinctUntilChanged()
            .collect { (idx, isScrolling) ->
                if (idx >= 0 && lastCenteredIndex >= 0 && idx != lastCenteredIndex && isScrolling) {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                }
                if (idx >= 0) {
                    lastCenteredIndex = idx
                }
            }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .acousticNebulaBackdrop(
                palette = palette,
                timeProvider = clock::timeSeconds,
                speakingEnergyProvider = prosody::energy,
                tiltXProvider = parallax::tiltX,
                tiltYProvider = parallax::tiltY
            )
            .floatingConstellationParticles(
                palette = palette,
                timeProvider = clock::timeSeconds,
                speakingEnergyProvider = prosody::energy,
                tiltXProvider = parallax::tiltX,
                tiltYProvider = parallax::tiltY,
                reducedMotion = reducedMotion
            )
            .statusBarsPadding()
            .navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter
    ) {
        LazyVerticalGrid(
            columns = if (useAdaptiveGrid) GridCells.Adaptive(minSize = 300.dp) else GridCells.Fixed(1),
            state = vaultGridState,
            modifier = Modifier
                .widthIn(max = 1200.dp)
                .fillMaxSize()
                .testTag("library-grid"),
            contentPadding = PaddingValues(vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            // 1. Floating Glassmorphic Top Studio Bar with Optical Glass Fresnel Rim & Iridescent Palette Gem
            librarySection(key = "studio-top-bar", contentType = "studio_header") {
                FloatingGlassStudioBar(
                    preferences = preferences,
                    homelabConnected = homelabConnected,
                    serverConfigured = serverConfigured,
                    vpnActive = serverState.vpnActive,
                    shaderClock = clock,
                    parallaxState = parallax,
                    reducedMotion = reducedMotion,
                    onOpenFilePicker = onOpenFilePicker,
                    onOpenQuickRead = onOpenQuickRead,
                    onOpenServerSettings = onOpenServerSettings,
                    onOpenPaletteStudio = onOpenPaletteStudio
                )
            }

            // Optional Banner / Error Strip
            if (!bannerMessage.isNullOrBlank()) {
                librarySection(key = "library-banner", contentType = "banner") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(palette.badgeWarnBg)
                            .border(1.dp, palette.badgeWarnFg.copy(alpha = 0.35f), RoundedCornerShape(16.dp))
                            .libraryButton(onDismissBanner)
                            .tactile3DPress(onClick = onDismissBanner)
                            .padding(horizontal = 16.dp, vertical = 12.dp)
                    ) {
                        Text(
                            text = bannerMessage,
                            color = palette.badgeWarnFg,
                            fontSize = 13.sp,
                            lineHeight = 18.sp
                        )
                    }
                }
            }

            // 2. 3D Levitating Hero Resume Stage over Foreshortened Glass Turntable Plinth
            librarySection(key = "hero-resume-stage", contentType = "hero_stage") {
                val featured = recentEntries.firstOrNull()
                HeroLevitatingResumeStage(
                    featured = featured,
                    coverFile = featured?.let(coverFileProvider),
                    shaderClock = clock,
                    parallaxState = parallax,
                    reducedMotion = reducedMotion,
                    onOrbitActiveChange = { isHeroOrbiting = it },
                    onResumeOrStart = {
                        if (featured != null) onOpenEntry(featured) else onOpenFilePicker()
                    }
                )
            }

            // 3. Empty-Library 3D Spatial Capabilities Triptych OR Magnetic Cover-Flow + Reading Vault
            if (recentEntries.isEmpty()) {
                librarySection(key = "empty-capabilities-triptych", contentType = "capabilities_triptych") {
                    SpatialCapabilities3DTriptych(
                        shaderClock = clock,
                        parallaxState = parallax,
                        reducedMotion = reducedMotion,
                        onOpenFilePicker = onOpenFilePicker,
                        onOpenQuickRead = onOpenQuickRead,
                        onOpenServerSettings = onOpenServerSettings
                    )
                }
            } else {
                librarySection(key = "coverflow-header", contentType = "section_header") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column {
                            Text(
                                text = stringResource(R.string.spatial_shelf),
                                fontFamily = FontFamily.Serif,
                                fontSize = 23.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.text
                            )
                            Text(
                                text = pluralStringResource(R.plurals.shelf_editions, recentEntries.size, recentEntries.size),
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                        }
                    }
                }

                librarySection(key = "coverflow-carousel", contentType = "coverflow_row") {
                    val featuredCoverAsset = rememberCoverVisualAsset(
                        recentEntries.firstOrNull()?.let(coverFileProvider),
                        palette.playbackAccent
                    )
                    val reflectionTint = featuredCoverAsset?.dominantColor ?: palette.playbackAccent

                    BoxWithConstraints(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(bottom = 6.dp)
                            // Perspective-Foreshortened Frosted Glass Bookshelf Ledge (ZERO allocations in onDrawBehind!)
                            .drawWithCache {
                                val w = size.width
                                val h = size.height
                                val ledgeTopY = (h - 54.dp.toPx()).coerceAtLeast(h * 0.68f)
                                val ledgeFrontTopY = h - 13.dp.toPx()
                                val ledgeFrontBotY = h - 4.dp.toPx()
                                val backInset = 24.dp.toPx()
                                val frontInset = 4.dp.toPx()

                                val deckPath = Path().apply {
                                    moveTo(backInset, ledgeTopY)
                                    lineTo(w - backInset, ledgeTopY)
                                    lineTo(w - frontInset, ledgeFrontTopY)
                                    lineTo(frontInset, ledgeFrontTopY)
                                    close()
                                }
                                val deckPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                    shader = LinearGradient(
                                        0f,
                                        ledgeTopY,
                                        0f,
                                        ledgeFrontTopY,
                                        intArrayOf(
                                            palette.glassSurface.copy(alpha = if (palette.isDark) 0.24f else 0.44f).toArgb(),
                                            palette.glassSurface.copy(alpha = if (palette.isDark) 0.58f else 0.78f).toArgb()
                                        ),
                                        null,
                                        Shader.TileMode.CLAMP
                                    )
                                }
                                val reflectionMatrix = Matrix()
                                val reflectionGrad = RadialGradient(
                                    0f,
                                    0f,
                                    w * 0.42f,
                                    intArrayOf(
                                        reflectionTint.copy(alpha = if (palette.isDark) 0.34f else 0.22f).toArgb(),
                                        palette.auroraSecondary.copy(alpha = if (palette.isDark) 0.18f else 0.12f).toArgb(),
                                        Color.Transparent.toArgb()
                                    ),
                                    floatArrayOf(0f, 0.55f, 1f),
                                    Shader.TileMode.CLAMP
                                )
                                val reflectionPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                    shader = reflectionGrad
                                }
                                val frontEdgeRect = RectF(frontInset, ledgeFrontTopY, w - frontInset, ledgeFrontBotY)
                                val frontEdgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                    shader = LinearGradient(
                                        frontInset,
                                        ledgeFrontTopY,
                                        w - frontInset,
                                        ledgeFrontBotY,
                                        intArrayOf(
                                            palette.surfaceAlt.copy(alpha = 0.92f).toArgb(),
                                            reflectionTint.copy(alpha = 0.36f).toArgb(),
                                            palette.surface.copy(alpha = 0.94f).toArgb()
                                        ),
                                        floatArrayOf(0f, 0.5f, 1f),
                                        Shader.TileMode.CLAMP
                                    )
                                }
                                val fresnelCrestPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                    color = Color.White.copy(alpha = if (palette.isDark) 0.45f else 0.72f).toArgb()
                                    strokeWidth = 1.3.dp.toPx()
                                }
                                val underShadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                    shader = LinearGradient(
                                        0f,
                                        ledgeFrontBotY,
                                        0f,
                                        h,
                                        intArrayOf(
                                            Color.Black.copy(alpha = if (palette.isDark) 0.42f else 0.14f).toArgb(),
                                            Color.Transparent.toArgb()
                                        ),
                                        null,
                                        Shader.TileMode.CLAMP
                                    )
                                }

                                onDrawBehind {
                                    val native = drawContext.canvas.nativeCanvas
                                    val tx = parallax.tiltX()
                                    // Under-ledge grounding shadow
                                    native.drawRect(frontInset + 8.dp.toPx(), ledgeFrontBotY, w - frontInset - 8.dp.toPx(), h, underShadowPaint)

                                    // Perspective trapezoidal frosted glass deck
                                    native.drawPath(deckPath, deckPaint)

                                    // Chromatic downward reflections across the glass shelf deck
                                    val save = native.save()
                                    native.clipPath(deckPath)
                                    reflectionMatrix.reset()
                                    reflectionMatrix.setScale(1.1f, 0.36f)
                                    reflectionMatrix.postTranslate(w * 0.5f - tx * 18.dp.toPx(), (ledgeTopY + ledgeFrontTopY) * 0.52f)
                                    reflectionGrad.setLocalMatrix(reflectionMatrix)
                                    native.drawRect(0f, ledgeTopY, w, ledgeFrontTopY, reflectionPaint)
                                    native.restoreToCount(save)

                                    // Machined front glass bevel lip + Fresnel crest line
                                    val r = 4.5.dp.toPx()
                                    native.drawRoundRect(frontEdgeRect, r, r, frontEdgePaint)
                                    native.drawLine(
                                        frontInset + r,
                                        ledgeFrontTopY + 0.6.dp.toPx(),
                                        w - frontInset - r,
                                        ledgeFrontTopY + 0.6.dp.toPx(),
                                        fresnelCrestPaint
                                    )
                                }
                            }
                    ) {
                        val coverWidth = libraryCoverWidth(maxWidth, 0.28f)
                        LazyRow(
                            state = coverFlowListState,
                            flingBehavior = coverFlowSnapFling,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(bottom = 16.dp),
                            contentPadding = PaddingValues(horizontal = 48.dp, vertical = 20.dp),
                            horizontalArrangement = Arrangement.spacedBy(22.dp)
                        ) {
                            itemsIndexed(
                                items = recentEntries,
                                key = { _, entry -> "cf_${entry.uriString}" },
                                contentType = { _, _ -> "coverflow_book_3d" }
                            ) { _, entry ->
                                val itemKey = "cf_${entry.uriString}"
                                CoverFlow3DShelfItem(
                                    itemKey = itemKey,
                                    entry = entry,
                                    coverWidth = coverWidth,
                                    coverFile = coverFileProvider(entry),
                                    listState = coverFlowListState,
                                    shaderClock = clock,
                                    parallaxState = parallax,
                                    reducedMotion = reducedMotion,
                                    onClick = { onOpenEntry(entry) }
                                )
                            }
                        }
                    }
                }

                // 4. Spatial Vault Cards (scroll-reactive 3D vertical perspective list with miniature 3D hardcovers)
                librarySection(key = "vault-header", contentType = "section_header") {
                    Text(
                        text = stringResource(R.string.reading_vault),
                        fontFamily = FontFamily.Serif,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.text,
                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp)
                    )
                }

                items(
                    items = recentEntries,
                    key = { it.uriString },
                    contentType = { "library_vault_card" }
                ) { entry ->
                    SpatialVaultBookCard(
                        entry = entry,
                        modifier = Modifier.padding(horizontal = if (useAdaptiveGrid) 8.dp else 18.dp),
                        coverFile = coverFileProvider(entry),
                        layoutInfo = { vaultGridState.layoutInfo },
                        reducedMotion = reducedMotion,
                        onClick = { onOpenEntry(entry) },
                        onDelete = { removal = entry }
                    )
                }
            }
        }

        if (isLoadingDocument) {
            Spatial3DUnfoldingLoadingModal(
                shaderClock = clock,
                parallaxState = parallax,
                reducedMotion = reducedMotion
            )
        }
    }
}

private fun LazyGridScope.librarySection(
    key: String,
    contentType: String,
    content: @Composable () -> Unit
) {
    item(key = key, contentType = contentType, span = { GridItemSpan(maxLineSpan) }) {
        Box(Modifier.padding(horizontal = 18.dp)) {
            content()
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FloatingGlassStudioBar(
    preferences: ReaderPreferences,
    homelabConnected: Boolean,
    serverConfigured: Boolean,
    vpnActive: Boolean,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onOpenFilePicker: () -> Unit,
    onOpenQuickRead: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onOpenPaletteStudio: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(26.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 16f * density
                    rotationX = -parallaxState.tiltY() * 2.5f
                    rotationY = parallaxState.tiltX() * 2.5f
                }
            }
            .clip(shape)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, shape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 26.dp,
                timeProvider = shaderClock::timeSeconds,
                tiltXProvider = parallaxState::tiltX,
                tiltYProvider = parallaxState::tiltY
            )
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Icon(
                imageVector = Icons.Rounded.GraphicEq,
                contentDescription = null,
                tint = palette.accent,
                modifier = Modifier.size(16.dp)
            )
            Text(
                text = stringResource(R.string.phonon_spatial_studio),
                color = palette.accent,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.8.sp
            )
        }
        Text(
            text = stringResource(R.string.library_title),
            fontFamily = FontFamily.Serif,
            fontSize = 32.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.text
        )

        // Quick-Access 3D Iridescent Palette Gem + Live Tailscale Homelab 3D Status Beacon Orb
        val beaconPrimary = if (homelabConnected) Color(0xFF10B981) else Color(0xFFF59E0B)
        val beaconSecondary = if (homelabConnected) Color(0xFF38BDF8) else Color(0xFFFDE68A)
        val statusLabel = when {
            preferences.local -> stringResource(preferences.narrationProfile.displayName)
            !serverConfigured -> stringResource(R.string.setup_tts)
            !vpnActive -> stringResource(R.string.vpn_idle)
            else -> preferences.speechModel.repo.substringAfterLast('/').ifBlank { stringResource(R.string.homelab_live) }
        }

        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            IridescentPaletteGemButton(
                palette = palette,
                onClick = onOpenPaletteStudio,
                modifier = Modifier.heightIn(min = 48.dp).libraryButton(onOpenPaletteStudio),
                showLabel = true,
                gemSize = 31.dp,
                shaderClock = shaderClock,
                parallaxState = parallaxState
            )

            Row(
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .libraryButton(onOpenServerSettings)
                    .clip(CircleShape)
                    .background(palette.surfaceAlt.copy(alpha = 0.85f))
                    .border(1.dp, beaconPrimary.copy(alpha = 0.45f), CircleShape)
                    .tactile3DPress(onClick = onOpenServerSettings)
                    .padding(start = 8.dp, end = 11.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(19.dp)
                        .harmonicAcousticOrb(
                            primaryColor = beaconPrimary,
                            secondaryColor = beaconSecondary,
                            timeProvider = shaderClock::timeSeconds,
                            speakingEnergyProvider = { if (homelabConnected) 0.72f else 0.25f },
                            modeProvider = {
                                if (homelabConnected) AcousticOrbMode.SPEAKING else AcousticOrbMode.PAUSED
                            }
                        )
                )
                Text(
                    text = statusLabel,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.text
                )
            }
        }

        // Tactile 3D Studio Pill Buttons: Open Book, Paste Text, Homelab Server
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val stackActions = maxWidth < 260.dp * LocalDensity.current.fontScale
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                maxItemsInEachRow = if (stackActions) 1 else 3,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Studio3DPillButton(
                    label = stringResource(R.string.open_book),
                    icon = Icons.Rounded.FolderOpen,
                    primary = true,
                    tiltDirectionY = -8f,
                    onClick = onOpenFilePicker,
                    modifier = Modifier.weight(1.08f).fillMaxRowHeight()
                )
                Studio3DPillButton(
                    label = stringResource(R.string.paste_text),
                    icon = Icons.AutoMirrored.Rounded.Notes,
                    primary = false,
                    tiltDirectionY = 0f,
                    onClick = onOpenQuickRead,
                    modifier = Modifier.weight(1.18f).fillMaxRowHeight()
                )
                Studio3DPillButton(
                    label = stringResource(R.string.voice_settings),
                    icon = Icons.Rounded.Dns,
                    primary = false,
                    tiltDirectionY = 8f,
                    onClick = onOpenServerSettings,
                    modifier = Modifier.weight(1.18f).fillMaxRowHeight()
                )
            }
        }
    }
}

@Composable
private fun Studio3DPillButton(
    label: String,
    icon: ImageVector,
    primary: Boolean,
    tiltDirectionY: Float,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val pillShape = RoundedCornerShape(16.dp)
    Column(
        modifier = modifier
            .heightIn(min = 48.dp)
            .libraryButton(onClick)
            .tactile3DPress(
                directionalTiltYDeg = tiltDirectionY,
                pressPitchXDeg = 8f,
                pressedScale = 0.93f,
                onClick = onClick
            )
            .clip(pillShape)
            .background(if (primary) palette.primary else palette.surfaceAlt.copy(alpha = 0.9f))
            .border(
                width = 1.dp,
                color = if (primary) Color.White.copy(alpha = 0.25f) else palette.glassBorder,
                shape = pillShape
            )
            .padding(horizontal = 5.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (primary) palette.accentFg else palette.accent,
            modifier = Modifier.size(16.dp)
        )
        Text(
            text = label,
            modifier = Modifier.fillMaxWidth(),
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (primary) palette.accentFg else palette.text,
            textAlign = TextAlign.Center
        )
    }
}

/**
 * 3D Levitating Hero Resume Stage:
 * - Perspective-tilted elliptical optical glass turntable plinth + illuminated Fresnel rim bevel
 * - Upward volumetric cover-tinted spotlight cone
 * - Grounding shadow whose scale and opacity breathe inversely with the book's levitation sine wave
 * - Drag-to-orbit 3D hardcover inspection + frosted glass progress dial with glowing 3D jewel tip cap
 */
@Composable
private fun HeroLevitatingResumeStage(
    featured: LibraryEntry?,
    coverFile: File?,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onOrbitActiveChange: (Boolean) -> Unit = {},
    onResumeOrStart: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val coverAsset = rememberCoverVisualAsset(coverFile, palette.playbackAccent)
    val pedestalColor = coverAsset?.dominantColor ?: palette.playbackAccent

    val progress = featured?.readingProgress ?: 0.0
    val targetProgress = progress.toFloat()
    val locale = LocalConfiguration.current.locales[0]
    val progressLabel = remember(progress, locale) {
        val percent = NumberFormat.getPercentInstance(locale).apply { maximumFractionDigits = 1 }
        when {
            progress > 0.0 && progress < 0.001 -> "<" + percent.format(0.001)
            progress < 1.0 -> percent.format(progress.coerceAtMost(0.999))
            else -> percent.format(1.0)
        }
    }
    val animatedArc = remember { Animatable(if (reducedMotion) targetProgress else 0f) }
    LaunchedEffect(targetProgress, reducedMotion) {
        if (reducedMotion) {
            animatedArc.snapTo(targetProgress)
        } else {
            animatedArc.animateTo(
                targetValue = targetProgress,
                animationSpec = spring(dampingRatio = 0.78f, stiffness = 180f)
            )
        }
    }

    val cardShape = RoundedCornerShape(28.dp)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, cardShape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 28.dp,
                timeProvider = shaderClock::timeSeconds,
                tiltXProvider = parallaxState::tiltX,
                tiltYProvider = parallaxState::tiltY,
                accentOverride = pedestalColor
            )
            .drawWithCache {
                val stageGlow = RadialGradient(
                    size.width * if (layoutDirection == LayoutDirection.Rtl) 0.72f else 0.28f,
                    size.height * 0.56f,
                    maxOf(size.width, size.height) * 0.65f,
                    intArrayOf(
                        pedestalColor.copy(alpha = if (palette.isDark) 0.30f else 0.18f).toArgb(),
                        palette.highlightBg.copy(alpha = if (palette.isDark) 0.20f else 0.14f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.52f, 1f),
                    Shader.TileMode.CLAMP
                )
                val stagePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = stageGlow
                }

                onDrawBehind {
                    drawContext.canvas.nativeCanvas.drawRect(0f, 0f, size.width, size.height, stagePaint)
                }
            }
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = if (featured == null) stringResource(R.string.spatial_reading_stage) else stringResource(R.string.continue_reading_drag_to_orbit),
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.4.sp,
                color = palette.accent,
                modifier = Modifier.weight(1f)
            )
            if (featured != null) {
                Text(
                    text = featured.format.name,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 1.2.sp,
                    color = palette.highlightFg,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(palette.highlightBg)
                        .padding(horizontal = 10.dp, vertical = 4.dp)
                )
            }
        }

        if (featured != null) {
            Text(
                text = featured.title,
                fontFamily = FontFamily.Serif,
                fontSize = 21.sp,
                lineHeight = 26.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.text
            )
        }

        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val fontScale = LocalDensity.current.fontScale
            val stackStage = maxWidth < 264.dp * fontScale
            val coverWidth = libraryCoverWidth(maxWidth, if (stackStage) 0.4f else 0.31f)

            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                maxItemsInEachRow = if (stackStage) 1 else 2,
                horizontalArrangement = if (stackStage) Arrangement.Center else Arrangement.spacedBy(18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                HeroStageCover(
                    featured = featured,
                    coverFile = coverFile,
                    coverWidth = coverWidth,
                    stageColor = pedestalColor,
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    reducedMotion = reducedMotion,
                    modifier = Modifier.align(Alignment.CenterVertically),
                    onOrbitActiveChange = onOrbitActiveChange,
                    onResumeOrStart = onResumeOrStart
                )

                // Metadata + Frosted Optical Glass Progress Dial + Magnetic Resume Capsule
                Column(
                    modifier = Modifier.weight(1f).align(Alignment.CenterVertically),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (featured == null) {
                        Text(
                            text = stringResource(R.string.welcome_title),
                            fontFamily = FontFamily.Serif,
                            fontSize = 23.sp,
                            lineHeight = 29.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.text
                        )
                        Text(
                            text = stringResource(R.string.welcome_hint),
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                            color = palette.textMuted
                        )
                    } else {
                        if (featured.author.isNotBlank() && featured.author != "Unknown Author") {
                            Text(
                                text = featured.author,
                                fontSize = 13.sp,
                                color = palette.textMuted
                            )
                        }

                        // Frosted Glass Progress Arc Dial with Glowing 3D Jewel Tip Cap
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(58.dp + 18.dp * (fontScale - 1f).coerceIn(0f, 1f))
                                    .drawWithCache {
                                        val cx = size.width * 0.5f
                                        val cy = size.height * 0.5f
                                        val stroke = 4.5.dp.toPx()
                                        val inset = stroke * 0.5f + 4.dp.toPx()
                                        val arcRadius = (minOf(size.width, size.height) * 0.5f) - inset
                                        val arcBounds = RectF(cx - arcRadius, cy - arcRadius, cx + arcRadius, cy + arcRadius)
                                        val innerDialRadius = (arcRadius - stroke * 0.85f).coerceAtLeast(6f)

                                        val dialFacePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            shader = RadialGradient(
                                                cx - innerDialRadius * 0.3f,
                                                cy - innerDialRadius * 0.3f,
                                                innerDialRadius * 1.4f,
                                                intArrayOf(
                                                    Color.White.copy(alpha = if (palette.isDark) 0.14f else 0.65f).toArgb(),
                                                    palette.surfaceAlt.copy(alpha = 0.82f).toArgb(),
                                                    palette.surface.copy(alpha = 0.94f).toArgb()
                                                ),
                                                floatArrayOf(0f, 0.6f, 1f),
                                                Shader.TileMode.CLAMP
                                            )
                                        }
                                        val dialRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            style = android.graphics.Paint.Style.STROKE
                                            strokeWidth = 0.9.dp.toPx()
                                            color = palette.glassBorder.toArgb()
                                        }
                                        val trackPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            style = android.graphics.Paint.Style.STROKE
                                            strokeWidth = stroke
                                            strokeCap = android.graphics.Paint.Cap.ROUND
                                            color = palette.border.toArgb()
                                        }
                                        val progressPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            style = android.graphics.Paint.Style.STROKE
                                            strokeWidth = stroke
                                            strokeCap = android.graphics.Paint.Cap.ROUND
                                            color = palette.coverProgressColor(pedestalColor).toArgb()
                                        }
                                        val jewelHaloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            color = pedestalColor.copy(alpha = 0.38f).toArgb()
                                        }
                                        val jewelCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            color = palette.coverProgressColor(pedestalColor).toArgb()
                                        }
                                        val jewelSpecPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                                            color = Color.White.toArgb()
                                        }

                                        onDrawBehind {
                                            val native = drawContext.canvas.nativeCanvas
                                            // Inner frosted optical glass dial face
                                            native.drawCircle(cx, cy, innerDialRadius, dialFacePaint)
                                            native.drawCircle(cx, cy, innerDialRadius, dialRimPaint)

                                            native.drawArc(arcBounds, 135f, 270f, false, trackPaint)
                                            val frac = animatedArc.value.coerceIn(0f, 1f)
                                            val sweep = 270f * frac
                                            native.drawArc(arcBounds, 135f, sweep, false, progressPaint)

                                            // Glowing 3D Jewel Tip Cap riding the active arc tip
                                            val tipRad = (135f + sweep) * (PI.toFloat() / 180f)
                                            val jx = cx + cos(tipRad) * arcRadius
                                            val jy = cy + sin(tipRad) * arcRadius
                                            native.drawCircle(jx, jy, 6.2.dp.toPx(), jewelHaloPaint)
                                            native.drawCircle(jx, jy, 3.6.dp.toPx(), jewelCorePaint)
                                            native.drawCircle(jx - 0.8.dp.toPx(), jy - 0.8.dp.toPx(), 1.3.dp.toPx(), jewelSpecPaint)
                                        }
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = progressLabel,
                                    fontSize = if (progressLabel.length > 4) 9.sp else 11.sp,
                                    maxLines = 1,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.text
                                )
                            }

                            val unit = if (featured.format == DocumentFormat.PDF) stringResource(R.string.page) else stringResource(R.string.chapter)
                            Column(Modifier.weight(1f)) {
                                Text(
                                    text = stringResource(R.string.reading_position, unit, featured.lastSectionIndex + 1, featured.totalSections.coerceAtLeast(1)),
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = palette.text
                                )
                                val position = stringResource(R.string.sentence_number, featured.lastChunkIndex + 1)
                                Text(
                                    text = if (featured.bookmarks.isNotEmpty()) {
                                        pluralStringResource(R.plurals.position_with_saved, featured.bookmarks.size, position, featured.bookmarks.size)
                                    } else position,
                                    fontSize = 11.5.sp,
                                    color = palette.textMuted
                                )
                            }
                        }
                    }

                    // Tactile Magnetic Resume Reading Capsule Button
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .libraryButton(onResumeOrStart)
                            .tactile3DPress(
                                directionalTiltYDeg = 6f,
                                pressPitchXDeg = 8f,
                                pressedScale = 0.94f,
                                onClick = onResumeOrStart
                            )
                            .clip(CircleShape)
                            .background(palette.playbackFill)
                            .border(1.dp, Color.White.copy(alpha = 0.30f), CircleShape)
                            .padding(horizontal = 16.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.PlayArrow,
                            contentDescription = null,
                            tint = palette.accentFg,
                            modifier = Modifier.size(20.dp)
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            modifier = Modifier.weight(1f, fill = false),
                            textAlign = TextAlign.Center,
                            text = if (featured == null) stringResource(R.string.open_first_book) else stringResource(R.string.resume_reading),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.accentFg
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun HeroStageCover(
    featured: LibraryEntry?,
    coverFile: File?,
    coverWidth: Dp,
    stageColor: Color,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    modifier: Modifier,
    onOrbitActiveChange: (Boolean) -> Unit,
    onResumeOrStart: () -> Unit
) {
    val palette = LocalReaderPalette.current
    Box(
        modifier = modifier
            .drawWithCache {
                val conePath = Path()
                val coneMatrix = Matrix()
                val coneGrad = LinearGradient(
                    0f,
                    0f,
                    0f,
                    -165.dp.toPx(),
                    intArrayOf(
                        stageColor.copy(alpha = if (palette.isDark) 0.30f else 0.18f).toArgb(),
                        palette.auroraSecondary.copy(alpha = if (palette.isDark) 0.11f else 0.06f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.45f, 1f),
                    Shader.TileMode.CLAMP
                )
                val conePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = coneGrad
                }

                val discRx = size.width * 0.48f
                val discRy = 16.5.dp.toPx()
                val discThickness = 6.dp.toPx()
                val bottomOval = RectF()
                val topOval = RectF()
                val grooveOval = RectF()

                val discWallPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = stageColor.copy(alpha = if (palette.isDark) 0.32f else 0.24f).toArgb()
                }
                val discFaceMatrix = Matrix()
                val discFaceGrad = RadialGradient(
                    0f,
                    0f,
                    discRx,
                    intArrayOf(
                        palette.surface.copy(alpha = if (palette.isDark) 0.78f else 0.90f).toArgb(),
                        stageColor.copy(alpha = if (palette.isDark) 0.34f else 0.22f).toArgb(),
                        palette.surfaceAlt.copy(alpha = if (palette.isDark) 0.88f else 0.94f).toArgb()
                    ),
                    floatArrayOf(0f, 0.65f, 1f),
                    Shader.TileMode.CLAMP
                )
                val discFacePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = discFaceGrad
                }

                val rimMatrix = Matrix()
                val rimGrad = LinearGradient(
                    -discRx,
                    -discRy,
                    discRx,
                    discRy,
                    intArrayOf(
                        Color.White.copy(alpha = 0.86f).toArgb(),
                        stageColor.copy(alpha = 0.75f).toArgb(),
                        palette.auroraSecondary.copy(alpha = 0.65f).toArgb(),
                        Color.White.copy(alpha = 0.45f).toArgb()
                    ),
                    floatArrayOf(0f, 0.4f, 0.75f, 1f),
                    Shader.TileMode.CLAMP
                )
                val discRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.6.dp.toPx()
                    shader = rimGrad
                }
                val groovePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.dp.toPx()
                    color = stageColor.copy(alpha = 0.38f).toArgb()
                }

                val shadowMatrix = Matrix()
                val shadowGrad = RadialGradient(
                    0f,
                    0f,
                    discRx * 0.78f,
                    intArrayOf(
                        Color.Black.copy(alpha = if (palette.isDark) 0.74f else 0.36f).toArgb(),
                        stageColor.copy(alpha = if (palette.isDark) 0.28f else 0.14f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.55f, 1f),
                    Shader.TileMode.CLAMP
                )
                val shadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = shadowGrad
                }

                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    val t = shaderClock.timeSeconds()
                    val tx = parallaxState.tiltX()
                    val ty = parallaxState.tiltY()
                    val pedCx = size.width * 0.5f + tx * 8.dp.toPx()
                    val pedCy = size.height - 16.dp.toPx()
                    val tiltRy = (discRy * (1f - ty * 0.16f)).coerceAtLeast(9.dp.toPx())

                    // 1. Upward Volumetric Cover-Tinted Spotlight Cone rising from turntable plinth
                    conePath.rewind()
                    conePath.moveTo(pedCx - discRx * 0.78f, pedCy)
                    conePath.lineTo(pedCx + discRx * 0.78f, pedCy)
                    conePath.lineTo(pedCx + discRx * 1.16f - tx * 10.dp.toPx(), (pedCy - 165.dp.toPx()).coerceAtLeast(18.dp.toPx()))
                    conePath.lineTo(pedCx - discRx * 1.16f - tx * 10.dp.toPx(), (pedCy - 165.dp.toPx()).coerceAtLeast(18.dp.toPx()))
                    conePath.close()
                    coneMatrix.reset()
                    coneMatrix.setTranslate(pedCx, pedCy)
                    coneGrad.setLocalMatrix(coneMatrix)
                    native.drawPath(conePath, conePaint)

                    // 2. 3D Foreshortened Optical Glass Turntable Disc (machined wall + top glass face + Fresnel rim)
                    bottomOval.set(
                        pedCx - discRx,
                        pedCy - tiltRy + discThickness,
                        pedCx + discRx,
                        pedCy + tiltRy + discThickness
                    )
                    topOval.set(
                        pedCx - discRx,
                        pedCy - tiltRy,
                        pedCx + discRx,
                        pedCy + tiltRy
                    )
                    native.drawOval(bottomOval, discWallPaint)

                    discFaceMatrix.reset()
                    discFaceMatrix.setScale(1f, tiltRy / discRx)
                    discFaceMatrix.postTranslate(pedCx, pedCy)
                    discFaceGrad.setLocalMatrix(discFaceMatrix)
                    native.drawOval(topOval, discFacePaint)

                    // Inner concentric turntable groove ring
                    grooveOval.set(
                        pedCx - discRx * 0.68f,
                        pedCy - tiltRy * 0.68f,
                        pedCx + discRx * 0.68f,
                        pedCy + tiltRy * 0.68f
                    )
                    native.drawOval(grooveOval, groovePaint)

                    // Illuminated rotating/tilt-reactive Fresnel rim bevel
                    rimMatrix.reset()
                    rimMatrix.setRotate(tx * 40f + t * 22f)
                    rimMatrix.postTranslate(pedCx, pedCy)
                    rimGrad.setLocalMatrix(rimMatrix)
                    native.drawOval(topOval, discRimPaint)

                    // 3. Inverse-Breathing Levitation Grounding Shadow on the glass disc
                    val levShadow = Spatial3DMath.computePlinthLevitationShadow(t, reducedMotion)
                    shadowMatrix.reset()
                    shadowMatrix.setScale(
                        levShadow.shadowScaleFactor,
                        (tiltRy / discRx) * levShadow.shadowScaleFactor * 0.92f
                    )
                    shadowMatrix.postTranslate(pedCx - tx * 4.dp.toPx(), pedCy - 1.dp.toPx())
                    shadowGrad.setLocalMatrix(shadowMatrix)
                    shadowPaint.alpha = (levShadow.shadowAlphaFactor * 255f).toInt().coerceIn(0, 255)
                    native.drawOval(topOval, shadowPaint)
                }
            }
            .padding(bottom = 18.dp)
    ) {
        LibraryHardcover(
            title = featured?.title ?: stringResource(R.string.phonon_spatial_reader),
            author = featured?.author ?: stringResource(R.string.neural_tts),
            format = featured?.format ?: DocumentFormat.EPUB,
            coverFile = coverFile,
            coverWidth = coverWidth,
            shaderClock = shaderClock,
            parallaxState = parallaxState,
            modifier = Modifier.graphicsLayer {
                if (!reducedMotion) {
                    translationY = sin(shaderClock.timeSeconds() * 1.65f) * 5.dp.toPx()
                }
            },
            onClick = onResumeOrStart,
            enableDragOrbit = true,
            onOrbitActiveChange = onOrbitActiveChange
        )
    }
}

@Composable
private fun LibraryHardcover(
    title: String,
    author: String,
    format: DocumentFormat,
    coverFile: File?,
    coverWidth: Dp,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enableDragOrbit: Boolean = false,
    onOrbitActiveChange: (Boolean) -> Unit = {},
    foilIntensityBoostProvider: () -> Float = { 0f }
) {
    // The hardcover renderer draws fixed artwork coordinates, including the spine and paper edge.
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Book3DCard(
            title = title,
            author = author,
            format = format,
            coverFile = coverFile,
            shaderClock = shaderClock,
            parallaxState = parallaxState,
            onClick = onClick,
            modifier = modifier,
            width = coverWidth,
            height = coverWidth / LibraryCoverAspectRatio,
            enableDragOrbit = enableDragOrbit,
            onOrbitActiveChange = onOrbitActiveChange,
            foilIntensityBoostProvider = foilIntensityBoostProvider
        )
    }
}

/**
 * Empty-Library 3D Spatial Capabilities Triptych:
 * Three subtly angled, tilt-reactive optical glass cards for:
 * 1) 3D EPUB & PDF Editions
 * 2) Offline ML Kit Laser OCR
 * 3) Tailscale Homelab Neural Voice
 */
@Composable
private fun SpatialCapabilities3DTriptych(
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onOpenFilePicker: () -> Unit,
    onOpenQuickRead: () -> Unit,
    onOpenServerSettings: () -> Unit
) {
    val palette = LocalReaderPalette.current
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = stringResource(R.string.spatial_studio_capabilities),
            fontFamily = FontFamily.Serif,
            fontSize = 20.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.text,
            modifier = Modifier.padding(horizontal = 4.dp)
        )

        BoxWithConstraints(Modifier.fillMaxWidth()) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                maxItemsInEachRow = if (maxWidth < 290.dp * LocalDensity.current.fontScale) 1 else 3,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                TriptychCapability3DCard(
                    title = stringResource(R.string.capability_editions),
                    subtitle = stringResource(R.string.capability_editions_description),
                    actionLabel = stringResource(R.string.import_book),
                    icon = Icons.Rounded.AutoStories,
                    baseYawDeg = 7.5f,
                    elevatedCenter = false,
                    accent = palette.playbackAccent,
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    reducedMotion = reducedMotion,
                    onClick = onOpenFilePicker,
                    modifier = Modifier.weight(1f)
                )
                TriptychCapability3DCard(
                    title = stringResource(R.string.offline_ml_kit_laser_ocr),
                    subtitle = stringResource(R.string.capability_ocr_description),
                    actionLabel = stringResource(R.string.compose_text),
                    icon = Icons.Rounded.DocumentScanner,
                    baseYawDeg = 0f,
                    elevatedCenter = true,
                    accent = palette.accentSecondary,
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    reducedMotion = reducedMotion,
                    onClick = onOpenQuickRead,
                    modifier = Modifier.weight(1f)
                )
                TriptychCapability3DCard(
                    title = stringResource(R.string.narration),
                    subtitle = stringResource(R.string.capability_voice_description),
                    actionLabel = stringResource(R.string.choose_voice),
                    icon = Icons.Rounded.Dns,
                    baseYawDeg = -7.5f,
                    elevatedCenter = false,
                    accent = palette.accent,
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    reducedMotion = reducedMotion,
                    onClick = onOpenServerSettings,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun TriptychCapability3DCard(
    title: String,
    subtitle: String,
    actionLabel: String,
    icon: ImageVector,
    baseYawDeg: Float,
    elevatedCenter: Boolean,
    accent: Color,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(22.dp)

    Column(
        modifier = modifier
            .graphicsLayer {
                if (!reducedMotion) {
                    cameraDistance = 14f * density
                    rotationY = baseYawDeg + parallaxState.tiltX() * 4.5f
                    rotationX = -parallaxState.tiltY() * 3.8f + (if (elevatedCenter) -1.5f else 1.5f)
                    val s = if (elevatedCenter) 1.025f else 0.985f
                    scaleX = s
                    scaleY = s
                    translationY = if (elevatedCenter) -3.dp.toPx() else 2.dp.toPx()
                }
            }
            .libraryButton(onClick)
            .tactile3DPress(
                directionalTiltYDeg = -baseYawDeg,
                pressPitchXDeg = 8f,
                pressedScale = 0.94f,
                onClick = onClick
            )
            .clip(shape)
            .background(palette.glassSurface)
            .border(1.dp, accent.copy(alpha = 0.36f), shape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 22.dp,
                timeProvider = shaderClock::timeSeconds,
                tiltXProvider = parallaxState::tiltX,
                tiltYProvider = parallaxState::tiltY,
                accentOverride = accent
            )
            .padding(horizontal = 11.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp)
    ) {
        Box(
            modifier = Modifier
                .size(34.dp)
                .clip(RoundedCornerShape(11.dp))
                .background(accent.copy(alpha = 0.16f))
                .border(1.dp, accent.copy(alpha = 0.42f), RoundedCornerShape(11.dp)),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = accent,
                modifier = Modifier.size(18.dp)
            )
        }
        Text(
            text = title,
            fontFamily = FontFamily.Serif,
            fontSize = 13.sp,
            lineHeight = 16.5.sp,
            fontWeight = FontWeight.Bold,
            color = palette.text,
            textAlign = TextAlign.Center
        )
        Text(
            text = subtitle,
            fontSize = 11.sp,
            lineHeight = 14.5.sp,
            color = palette.textMuted,
            textAlign = TextAlign.Center
        )
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .clip(CircleShape)
                .background(palette.surfaceAlt.copy(alpha = 0.9f))
                .border(0.9.dp, accent.copy(alpha = 0.45f), CircleShape)
                .padding(horizontal = 6.dp, vertical = 6.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = actionLabel,
                fontSize = 10.5.sp,
                fontWeight = FontWeight.Bold,
                color = accent,
                textAlign = TextAlign.Center
            )
        }
    }
}

/** Zero-allocation indexed lookup on `visibleItemsInfo` for 120fps `graphicsLayer` / `onDraw` blocks. */
private fun findVisibleItemByKey(items: List<LazyListItemInfo>, targetKey: Any): LazyListItemInfo? {
    for (i in 0 until items.size) {
        val candidate = items[i]
        if (candidate.key == targetKey) return candidate
    }
    return null
}

/**
 * Scroll-reactive 3D Cover-Flow book card inside `LazyRow` with boosted focal Z-scale & foil sheen.
 * Computes 3D rotationY, rotationX, Z-scale, and vertical arch strictly inside
 * `Modifier.graphicsLayer` from `LazyListState.layoutInfo` — ZERO recompositions during 120fps flings!
 */
@Composable
private fun CoverFlow3DShelfItem(
    itemKey: String,
    entry: LibraryEntry,
    coverWidth: Dp,
    coverFile: File?,
    listState: LazyListState,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f

    val currentCoverFlowTransform: () -> com.phonon.reader.ui.motion.CoverFlowTransform? = {
        val layoutInfo = listState.layoutInfo
        val itemInfo = findVisibleItemByKey(layoutInfo.visibleItemsInfo, itemKey)
        if (itemInfo == null) {
            null
        } else {
            val viewportSpan = (layoutInfo.viewportEndOffset - layoutInfo.viewportStartOffset)
                .toFloat()
                .coerceAtLeast(1f)
            val viewportCenter = layoutInfo.viewportStartOffset + viewportSpan * 0.5f
            val itemCenter = itemInfo.offset + itemInfo.size * 0.5f
            Spatial3DMath.computeCoverFlowTransform(
                itemCenterPx = itemCenter,
                viewportCenterPx = viewportCenter,
                viewportSpanPx = viewportSpan,
                reducedMotion = reducedMotion
            )
        }
    }

    Column(
        modifier = Modifier
            .width(coverWidth + 30.dp)
            .libraryButton(onClick)
            .graphicsLayer {
                val tf = currentCoverFlowTransform()
                if (tf != null) {
                    cameraDistance = 14f * density
                    transformOrigin = TransformOrigin(0.5f, 0.55f)
                    rotationY = direction * tf.rotationYDeg
                    rotationX = tf.rotationXDeg
                    val focalScale = tf.scale * (1f + if (reducedMotion) 0f else 0.055f * tf.focalElevation)
                    scaleX = focalScale
                    scaleY = focalScale
                    translationY = tf.verticalArchPx - (if (reducedMotion) 0f else tf.focalElevation * 4.dp.toPx())
                    translationX = direction * tf.parallaxShiftPx
                    alpha = tf.alpha
                }
            },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        LibraryHardcover(
            title = entry.title,
            author = entry.author,
            format = entry.format,
            coverFile = coverFile,
            shaderClock = shaderClock,
            parallaxState = parallaxState,
            onClick = onClick,
            coverWidth = coverWidth,
            enableDragOrbit = false,
            foilIntensityBoostProvider = { currentCoverFlowTransform()?.focalSheenBoost ?: 0f }
        )
        Text(
            text = entry.title,
            fontSize = 12.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.text,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth()
        )
    }
}

/**
 * Scroll-reactive Spatial Vault row card inside the library grid featuring a genuine
 * Miniature 3D Hardcover (spine groove, 3.5dp cream paper fore-edge, cover-tinted rim glow)
 * and a Tactile 3D Recessed Glass Delete Pill.
 */
@Composable
private fun SpatialVaultBookCard(
    entry: LibraryEntry,
    coverFile: File?,
    modifier: Modifier,
    layoutInfo: () -> LazyGridLayoutInfo,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    onDelete: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val coverAsset = rememberCoverVisualAsset(coverFile, palette.accent)
    val accentGlow = palette.coverProgressColor(coverAsset?.dominantColor)

    val progress = entry.readingProgress.toFloat()

    val cardShape = RoundedCornerShape(18.dp)
    BoxWithConstraints(
        modifier = modifier
            .fillMaxWidth()
            .graphicsLayer {
                val grid = layoutInfo()
                val visibleItems = grid.visibleItemsInfo
                var itemInfo: LazyGridItemInfo? = null
                for (index in visibleItems.indices) {
                    val item = visibleItems[index]
                    if (item.key == entry.uriString) {
                        itemInfo = item
                        break
                    }
                }
                if (itemInfo != null) {
                    val viewportH = (grid.viewportEndOffset - grid.viewportStartOffset)
                        .toFloat()
                        .coerceAtLeast(1f)
                    val itemCenter = (itemInfo.offset.y - grid.viewportStartOffset) + itemInfo.size.height * 0.5f
                    val tf = Spatial3DMath.computeVaultScrollTransform(
                        itemCenterPx = itemCenter,
                        viewportHeightPx = viewportH,
                        reducedMotion = reducedMotion
                    )
                    cameraDistance = 15f * density
                    rotationX = tf.rotationXDeg
                    scaleX = tf.scale
                    scaleY = tf.scale
                    alpha = tf.alpha
                }
            }
            .libraryButton(onClick)
            .tactile3DPress(
                pressPitchXDeg = 5f,
                pressedScale = 0.97f,
                onClick = onClick
            )
            .clip(cardShape)
            .background(palette.glassSurface)
            .border(1.dp, palette.glassBorder, cardShape)
            .padding(12.dp)
    ) {
        val coverWidth = libraryCoverWidth(maxWidth, 0.24f)
        val deleteBelowCover = maxWidth < 236.dp * LocalDensity.current.fontScale
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Miniature3DHardcoverThumbnail(
                    entry = entry,
                    coverAsset = coverAsset,
                    coverWidth = coverWidth,
                    reducedMotion = reducedMotion
                )
                if (deleteBelowCover) {
                    VaultDeleteButton(onDelete)
                }
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = entry.title,
                    fontSize = 15.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.text
                )
                if (entry.author.isNotBlank() && entry.author != "Unknown Author") {
                    Text(
                        text = entry.author,
                        fontSize = 12.sp,
                        color = palette.textMuted
                    )
                }
                val unit = if (entry.format == DocumentFormat.PDF) stringResource(R.string.page) else stringResource(R.string.chapter_abbr)
                val position = if (entry.totalSections > 1) {
                    stringResource(R.string.vault_position, entry.format.name, unit, entry.lastSectionIndex + 1, entry.totalSections)
                } else entry.format.name
                Text(
                    text = if (entry.bookmarks.isNotEmpty()) {
                        pluralStringResource(R.plurals.position_with_saved, entry.bookmarks.size, position, entry.bookmarks.size)
                    } else position,
                    fontSize = 11.5.sp,
                    color = palette.textMuted
                )

                if (entry.totalSections > 0) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(4.dp)
                            .clip(CircleShape)
                            .background(palette.border)
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth(progress)
                                .height(4.dp)
                                .clip(CircleShape)
                                .background(accentGlow)
                        )
                    }
                }
            }

            if (!deleteBelowCover) {
                VaultDeleteButton(onDelete)
            }
        }
    }
}

@Composable
private fun VaultDeleteButton(onDelete: () -> Unit) {
    val palette = LocalReaderPalette.current
    Box(
        modifier = Modifier
            .size(48.dp)
            .libraryButton(onDelete)
            .tactile3DPress(
                directionalTiltYDeg = 12f,
                pressPitchXDeg = 8f,
                pressedScale = 0.90f,
                onClick = onDelete
            )
            .clip(RoundedCornerShape(12.dp))
            .background(palette.surfaceAlt.copy(alpha = 0.86f))
            .border(1.dp, palette.glassBorder, RoundedCornerShape(12.dp)),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = Icons.Rounded.DeleteOutline,
            contentDescription = stringResource(R.string.remove_from_library),
            tint = palette.textMuted,
            modifier = Modifier.size(19.dp)
        )
    }
}

/**
 * Genuine Miniature 3D Hardcover Thumbnail with French-joint spine groove,
 * 3.5dp striated cream paper fore-edge, rear board overhang, and cover-tinted rim glow.
 */
@Composable
private fun Miniature3DHardcoverThumbnail(
    entry: LibraryEntry,
    coverAsset: CoverVisualAsset?,
    coverWidth: Dp,
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
    val genSpec = remember(entry.title, entry.author) {
        Spatial3DMath.computeGenerativeCoverSpec(entry.title, entry.author)
    }
    val editionColors = remember(genSpec, palette) {
        resolveGenerativeEditionColors(genSpec, palette)
    }
    val effectiveGlow = coverAsset?.dominantColor ?: editionColors.primaryTint
    val effectiveSpine = coverAsset?.spineColor ?: editionColors.spineTint
    val foreEdge = 3.5.dp
    val coverShape = RoundedCornerShape(topStart = 3.dp, bottomStart = 3.dp, topEnd = 7.dp, bottomEnd = 7.dp)

    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Box(
            modifier = Modifier
                .graphicsLayer {
                    if (!reducedMotion) {
                        cameraDistance = 12f * density
                        rotationY = -8f
                        rotationX = 2.5f
                    }
                }
                .drawWithCache {
                    val cw = size.width - (foreEdge + 2.dp).toPx()
                    val ch = size.height - 4.dp.toPx()
                    val fw = foreEdge.toPx()
                    val bh = 3.dp.toPx()
                    val r = 6.dp.toPx()

                    val glowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            cw * 0.52f,
                            ch * 0.56f,
                            ch * 0.72f,
                            intArrayOf(
                                effectiveGlow.copy(alpha = if (palette.isDark) 0.42f else 0.24f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    val rearBoardPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = effectiveSpine.copy(alpha = 0.92f).toArgb()
                    }
                    val paperPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            cw - 1.dp.toPx(),
                            0f,
                            cw + fw,
                            ch,
                            intArrayOf(
                                Color(0xFFF8F2E6).toArgb(),
                                Color(0xFFDDD2BF).toArgb(),
                                Color(0xFFC2B49C).toArgb()
                            ),
                            floatArrayOf(0f, 0.55f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    val striationPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0x55847664).toArgb()
                        strokeWidth = 0.85f
                    }

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        native.drawRect(0f, 0f, size.width, size.height, glowPaint)
                        // Rear hardcover board lip
                        native.drawRoundRect(2.dp.toPx(), 3.dp.toPx(), cw + fw + 1.dp.toPx(), ch + bh + 1.dp.toPx(), r, r, rearBoardPaint)
                        // 3.5dp cream paper fore-edge & bottom stack
                        native.drawRoundRect(2.dp.toPx(), 1.8.dp.toPx(), cw + fw, ch + bh, r * 0.8f, r * 0.8f, paperPaint)
                        var y = 6.dp.toPx()
                        val step = 4.dp.toPx()
                        while (y < ch - 3.dp.toPx()) {
                            native.drawLine(cw, y, cw + fw - 0.6.dp.toPx(), y + 1.dp.toPx(), striationPaint)
                            y += step
                        }
                    }
                }
                .padding(end = foreEdge + 2.dp, bottom = 4.dp),
            contentAlignment = Alignment.TopStart
        ) {
            Box(
                modifier = Modifier
                    .widthIn(min = 64.dp, max = 96.dp)
                    .width(coverWidth)
                    .aspectRatio(LibraryCoverAspectRatio)
                    .clip(coverShape)
                    .background(palette.surfaceAlt)
                    .then(
                        if (coverAsset == null) {
                            Modifier.drawGenerativeCollectorCover(
                                spec = genSpec,
                                palette = palette,
                                colors = editionColors,
                                compact = true
                            )
                        } else {
                            Modifier
                        }
                    )
                    .border(1.dp, effectiveGlow.copy(alpha = 0.52f), coverShape)
                    .drawWithCache {
                        val spineW = 6.5.dp.toPx()
                        val grooveX = 5.2.dp.toPx()
                        val ridgeX = 6.2.dp.toPx()
                        val spinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            shader = LinearGradient(
                                0f,
                                0f,
                                spineW,
                                0f,
                                intArrayOf(
                                    Color(0x66000000).toArgb(),
                                    Color(0x38FFFFFF).toArgb(),
                                    Color(0x8E000000).toArgb(),
                                    Color.Transparent.toArgb()
                                ),
                                floatArrayOf(0f, 0.35f, 0.80f, 1f),
                                Shader.TileMode.CLAMP
                            )
                        }
                        val groovePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color(0x77000000).toArgb()
                            strokeWidth = 1.dp.toPx()
                        }
                        val ridgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color(0x88FFF6E5).toArgb()
                            strokeWidth = 0.8.dp.toPx()
                        }
                        onDrawWithContent {
                            drawContent()
                            val native = drawContext.canvas.nativeCanvas
                            native.drawRect(0f, 0f, spineW, size.height, spinePaint)
                            native.drawLine(grooveX, 0f, grooveX, size.height, groovePaint)
                            native.drawLine(ridgeX, 1.dp.toPx(), ridgeX, size.height - 1.dp.toPx(), ridgePaint)
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                if (coverAsset != null) {
                    Image(
                        bitmap = coverAsset.bitmap,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                } else {
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .padding(end = 4.dp, bottom = 4.dp)
                            .clip(RoundedCornerShape(4.dp))
                            .background(palette.surface.copy(alpha = if (palette.isDark) 0.86f else 0.94f))
                            .border(
                                0.6.dp,
                                editionColors.foilTint.copy(alpha = if (palette.isDark) 0.58f else 0.70f),
                                RoundedCornerShape(4.dp)
                            )
                            .padding(horizontal = 3.5.dp, vertical = 1.5.dp)
                    ) {
                        Text(
                            text = genSpec.monogram,
                            fontFamily = FontFamily.Serif,
                            fontSize = 8.sp,
                            fontWeight = FontWeight.Bold,
                            color = editionColors.foilTint
                        )
                    }
                }
            }
        }
    }
}

/**
 * Custom 3D Spatial Glass Confirmation Modal replacing stock Material `AlertDialog`.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Spatial3DConfirmRemovalModal(
    entry: LibraryEntry,
    coverFile: File?,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean,
    onConfirmRemove: () -> Unit,
    onDismiss: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val coverAsset = rememberCoverVisualAsset(coverFile, palette.accent)
    val dangerColor = MaterialTheme.colorScheme.error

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

    val shape = RoundedCornerShape(28.dp)
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .graphicsLayer {
                    val p = entrance.value
                    alpha = p.coerceIn(0f, 1f)
                    if (!reducedMotion) {
                        cameraDistance = 15f * density
                        val inv = 1f - p
                        rotationX = inv * 14f - parallaxState.tiltY() * 2.5f
                        rotationY = parallaxState.tiltX() * 2.5f
                        val s = 0.91f + 0.09f * p
                        scaleX = s
                        scaleY = s
                        translationY = inv * 20.dp.toPx()
                    }
                }
                .clip(shape)
                .background(palette.glassSurface)
                .border(1.dp, palette.glassBorder, shape)
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 28.dp,
                    timeProvider = shaderClock::timeSeconds,
                    tiltXProvider = parallaxState::tiltX,
                    tiltYProvider = parallaxState::tiltY,
                    accentOverride = dangerColor
                )
                .verticalScroll(rememberScrollState())
                .padding(22.dp)
        ) {
            val stack = maxWidth < 244.dp * LocalDensity.current.fontScale
            val coverWidth = libraryCoverWidth(maxWidth, if (stack) 0.36f else 0.23f)
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    maxItemsInEachRow = if (stack) 1 else 2,
                    horizontalArrangement = if (stack) Arrangement.Center else Arrangement.spacedBy(14.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Box(Modifier.align(Alignment.CenterVertically)) {
                        Miniature3DHardcoverThumbnail(entry, coverAsset, coverWidth, reducedMotion)
                    }
                    Column(
                        modifier = Modifier.weight(1f).align(Alignment.CenterVertically),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            text = stringResource(R.string.remove_from_vault),
                            fontFamily = FontFamily.Serif,
                            fontSize = 20.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.text
                        )
                        Text(
                            text = pluralStringResource(
                                R.plurals.remove_book_message, entry.bookmarks.size, entry.title, entry.bookmarks.size
                            ),
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            color = palette.textMuted
                        )
                    }
                }

                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    maxItemsInEachRow = if (stack) 1 else 2,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    RemovalDialogButton(
                        label = stringResource(R.string.keep_book),
                        onClick = onDismiss,
                        modifier = Modifier.weight(1f).fillMaxRowHeight()
                    )
                    RemovalDialogButton(
                        label = stringResource(R.string.remove_edition),
                        onClick = onConfirmRemove,
                        modifier = Modifier.weight(1f).fillMaxRowHeight(),
                        destructive = true
                    )
                }
            }
        }
    }
}

@Composable
private fun RemovalDialogButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier,
    destructive: Boolean = false
) {
    val palette = LocalReaderPalette.current
    val dangerColor = MaterialTheme.colorScheme.error
    Box(
        modifier = modifier
            .heightIn(min = 48.dp)
            .libraryButton(onClick)
            .tactile3DPress(
                directionalTiltYDeg = if (destructive) 8f else -8f,
                pressedScale = 0.94f,
                onClick = onClick
            )
            .clip(CircleShape)
            .background(if (destructive) dangerColor.copy(alpha = 0.18f) else palette.surfaceAlt)
            .border(
                if (destructive) 1.2.dp else 1.dp,
                if (destructive) dangerColor.copy(alpha = 0.65f) else palette.glassBorder,
                CircleShape
            )
            .padding(horizontal = 12.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            fontSize = 13.5.sp,
            fontWeight = if (destructive) FontWeight.Bold else FontWeight.SemiBold,
            color = if (destructive) dangerColor else palette.text,
            textAlign = TextAlign.Center
        )
    }
}

/**
 * Custom 3D Spatial Glass Loading Modal with a 3D Fanning-Pages & Harmonic Acoustic Orb Emblem
 * while unfolding and chunking an edition.
 */
@Composable
private fun Spatial3DUnfoldingLoadingModal(
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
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

    val shape = RoundedCornerShape(28.dp)
    Dialog(
        onDismissRequest = {},
        properties = DialogProperties(
            dismissOnBackPress = false,
            dismissOnClickOutside = false,
            usePlatformDefaultWidth = false
        )
    ) {
        Row(
            modifier = Modifier
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .graphicsLayer {
                    val p = entrance.value
                    alpha = p.coerceIn(0f, 1f)
                    if (!reducedMotion) {
                        cameraDistance = 15f * density
                        val inv = 1f - p
                        rotationX = inv * 14f - parallaxState.tiltY() * 2.5f
                        rotationY = parallaxState.tiltX() * 2.5f
                        val s = 0.90f + 0.10f * p
                        scaleX = s
                        scaleY = s
                    }
                }
                .clip(shape)
                .background(palette.glassSurface)
                .border(1.dp, palette.glassBorder, shape)
                .opticalGlassBevel(
                    palette = palette,
                    cornerRadius = 28.dp,
                    timeProvider = shaderClock::timeSeconds,
                    tiltXProvider = parallaxState::tiltX,
                    tiltYProvider = parallaxState::tiltY
                )
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 20.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            // 3D Fanning-Pages + Harmonic Acoustic Orb Emblem (ZERO allocations in onDrawWithContent!)
            Box(
                modifier = Modifier
                    .size(56.dp)
                    .harmonicAcousticOrb(
                        primaryColor = palette.playbackAccent,
                        secondaryColor = palette.auroraSecondary,
                        timeProvider = shaderClock::timeSeconds,
                        speakingEnergyProvider = { 0.65f },
                        modeProvider = { AcousticOrbMode.BUFFERING }
                    )
                    .drawWithCache {
                        val pagePath = Path()
                        val pageFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color(0xFFF9F3E7).toArgb()
                        }
                        val pageStrokePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 1.dp.toPx()
                            color = palette.accentFg.copy(alpha = 0.45f).toArgb()
                        }
                        onDrawWithContent {
                            drawContent()
                            val native = drawContext.canvas.nativeCanvas
                            val t = if (reducedMotion) 0.4f else shaderClock.timeSeconds()
                            val spineX = size.width * 0.5f
                            val spineBotY = size.height * 0.72f
                            val pageLen = size.width * 0.30f
                            val pageH = size.height * 0.34f

                            // 4 animated 3D perspective fanning leaves oscillating from central spine
                            for (i in 0 until 4) {
                                val norm = (i / 3f) * 2f - 1f // -1 .. +1
                                val breathe = if (reducedMotion) 1f else (0.72f + 0.28f * sin(t * 3.2f + i * 0.7f))
                                val spreadAngle = norm * 0.92f * breathe
                                val tipX = spineX + sin(spreadAngle) * pageLen
                                val tipY = spineBotY - cos(spreadAngle) * (pageLen * 0.48f)

                                pagePath.rewind()
                                pagePath.moveTo(spineX, spineBotY)
                                pagePath.lineTo(spineX, spineBotY - pageH)
                                pagePath.lineTo(tipX, tipY - pageH * 0.92f)
                                pagePath.lineTo(tipX, tipY)
                                pagePath.close()

                                pageFillPaint.alpha = (165 + i * 20).coerceIn(0, 235)
                                native.drawPath(pagePath, pageFillPaint)
                                native.drawPath(pagePath, pageStrokePaint)
                            }
                        }
                    }
            )

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = stringResource(R.string.unfolding_3d_edition),
                    fontFamily = FontFamily.Serif,
                    color = palette.text,
                    fontWeight = FontWeight.Bold,
                    fontSize = 16.sp
                )
                Text(
                    text = stringResource(R.string.loading_edition_hint),
                    color = palette.textMuted,
                    fontSize = 12.sp
                )
            }
        }
    }
}
