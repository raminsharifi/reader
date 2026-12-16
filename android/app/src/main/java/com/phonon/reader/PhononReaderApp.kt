package com.phonon.reader

import android.app.Application
import android.graphics.LinearGradient
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.phonon.reader.data.DocumentLoader
import com.phonon.reader.data.LibraryRepository
import com.phonon.reader.data.TailscaleSpeechClient
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.playback.AudioPrefetcher
import com.phonon.reader.playback.PlaybackController
import com.phonon.reader.playback.LocalAudioCppEngine
import com.phonon.reader.data.LocalVoices
import com.phonon.reader.ui.ReaderViewModel
import com.phonon.reader.ui.adaptive.LocalReaderWindowSize
import com.phonon.reader.ui.adaptive.ReaderWindowWidth
import com.phonon.reader.ui.components.AppearanceAndExportSheet
import com.phonon.reader.ui.components.QuickReadDialog
import com.phonon.reader.ui.components.SearchSheet
import com.phonon.reader.ui.components.ServerSettingsSheet
import com.phonon.reader.ui.components.Spatial3DPaletteStudioModal
import com.phonon.reader.ui.components.SpeedSheet
import com.phonon.reader.ui.components.TocAndBookmarksSheet
import com.phonon.reader.ui.motion.CoverVisualAsset
import com.phonon.reader.ui.motion.ProceduralHardcoverJacket
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.motion.SpatialParallaxState
import com.phonon.reader.ui.motion.rememberCoverVisualAsset
import com.phonon.reader.ui.motion.rememberSpatialParallaxState
import com.phonon.reader.ui.screens.LibraryScreen
import com.phonon.reader.ui.screens.ReaderScreen
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderClockMode
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.holographicFoilSheen
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.shaders.rememberSpeechProsodyEnvelope
import com.phonon.reader.ui.theme.LocalReaderPalette
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import kotlinx.coroutines.delay
import java.io.File
import kotlin.math.abs

class PhononReaderApp : Application() {

    lateinit var libraryRepository: LibraryRepository
        private set
    lateinit var documentLoader: DocumentLoader
        private set
    lateinit var speechClient: TailscaleSpeechClient
        private set
    lateinit var audioPrefetcher: AudioPrefetcher
        private set
    val localVoices by lazy { LocalVoices(filesDir) }
    lateinit var playbackController: PlaybackController
        private set

    override fun onCreate() {
        super.onCreate()
        PDFBoxResourceLoader.init(applicationContext)

        libraryRepository = LibraryRepository(applicationContext)
        documentLoader = DocumentLoader(applicationContext)
        speechClient = TailscaleSpeechClient.fromContext(applicationContext)
        audioPrefetcher = AudioPrefetcher(applicationContext, speechClient)
        playbackController = PlaybackController(applicationContext, libraryRepository, audioPrefetcher, LocalAudioCppEngine(localVoices))
    }
}

/**
 * Spatial 3D Root Coordinator with Seamless 3D Swinging Hardcover Front-Board & Ivory Flyleaf Portal.
 *
 * - Opening/resuming a book swings open a true two-sided 3D hardcover front board across the left
 *   spine hinge from `0°` through `-115°`, switching cleanly at the `-90°` silhouette crossing
 *   from exterior cover art + metallic foil dispersion to a theme-tinted ivory paper flyleaf while
 *   fanning a multi-page cream paper-stack edge over the live reading stage underneath.
 * - Closing back to the library folds the flyleaf & front cover smoothly shut in reverse.
 * - Keeps `rememberPhononShaderClock` active across portal transitions (`0.001..0.999`), OCR,
 *   WAV export, active/buffering speech, AND the `600ms` post-pause acoustic ring-down decay,
 *   then suspends cleanly when idle.
 */
@Composable
fun PhononSpatialAppRoot(
    viewModel: ReaderViewModel,
    onPersistReadPermission: (Uri) -> Unit
) {
    val palette = LocalReaderPalette.current
    val preferences by viewModel.preferences.collectAsStateWithLifecycle()
    val playbackState by viewModel.playbackState.collectAsStateWithLifecycle()
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val recentEntries by viewModel.recentLibrary.collectAsStateWithLifecycle()

    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    val parallaxState = rememberSpatialParallaxState(enabled = !reducedMotion)

    // 3D Portal State Machine + Retained Book Cover Asset (zero per-frame recompositions)
    val activeDoc = uiState.document
    var retainedDoc by remember { mutableStateOf<ParsedDocument?>(activeDoc) }
    if (activeDoc != null && retainedDoc !== activeDoc) {
        retainedDoc = activeDoc
    }
    var isPortalAnimating by remember { mutableStateOf(false) }
    val portalProgress = remember { Animatable(if (activeDoc != null) 1f else 0f) }

    val displayDoc = activeDoc ?: retainedDoc
    val matchingEntry = remember(displayDoc, recentEntries) {
        val targetUri = displayDoc?.metadata?.uriString
        if (targetUri == null) null else recentEntries.firstOrNull { it.uriString == targetUri }
    }
    var retainedCoverFile by remember { mutableStateOf<File?>(null) }
    val liveCoverFile = matchingEntry?.let(viewModel::getCoverFile)
    if (liveCoverFile != null && retainedCoverFile?.absolutePath != liveCoverFile.absolutePath) {
        retainedCoverFile = liveCoverFile
    }
    val portalCoverAsset = rememberCoverVisualAsset(retainedCoverFile, palette.accent)

    // 600ms post-pause acoustic decay window gate so prosody rings down gracefully before clock suspends
    var isPostPauseRingingDown by remember { mutableStateOf(false) }
    var wasPlaying by remember { mutableStateOf(playbackState.isPlaying) }
    LaunchedEffect(playbackState.isPlaying, reducedMotion) {
        if (playbackState.isPlaying) {
            wasPlaying = true
            isPostPauseRingingDown = false
        } else if (wasPlaying) {
            wasPlaying = false
            if (!reducedMotion) {
                isPostPauseRingingDown = true
                delay(620L)
                isPostPauseRingingDown = false
            } else {
                isPostPauseRingingDown = false
            }
        }
    }

    var showServerSheet by remember { mutableStateOf(false) }
    var showTocSheet by rememberSaveable(activeDoc?.metadata?.uriString) { mutableStateOf(false) }
    var tocInitialTab by rememberSaveable { mutableIntStateOf(0) }
    val hasNavigationPane = LocalReaderWindowSize.current.width == ReaderWindowWidth.Expanded
    LaunchedEffect(hasNavigationPane) {
        if (hasNavigationPane) showTocSheet = false
    }
    var showSearchSheet by remember { mutableStateOf(false) }
    var showAppearanceSheet by remember { mutableStateOf(false) }
    var showSpeedSheet by remember { mutableStateOf(false) }
    var showQuickReadDialog by remember { mutableStateOf(false) }
    var showPaletteStudioModal by remember { mutableStateOf(false) }

    var isLibraryVisualAwake by remember { mutableStateOf(false) }
    var isLibraryEntranceAwake by remember { mutableStateOf(activeDoc == null && !reducedMotion) }
    LaunchedEffect(activeDoc == null, reducedMotion) {
        if (activeDoc == null && !reducedMotion) {
            isLibraryEntranceAwake = true
            delay(2500L)
            isLibraryEntranceAwake = false
        } else {
            isLibraryEntranceAwake = false
        }
    }

    // Two-Tier Adaptive Frame Clock:
    // - FULL_RATE (60/120fps) during active transitions, gestures, speech, 620ms ring-down, OCR, model/WAV work.
    // - AMBIENT_30FPS (~30fps) while LibraryScreen or ambient studio modals/sheets are visible.
    // - SUSPENDED (0 fps) when backgrounded, Reduce Motion, or calmly reading static text in ReaderScreen.
    val fullRateRequested = !reducedMotion && (
        (activeDoc == null && (isLibraryEntranceAwake || isLibraryVisualAwake || uiState.isLoadingDocument)) ||
            isPortalAnimating ||
            playbackState.isPlaying ||
            playbackState.isBuffering ||
            isPostPauseRingingDown ||
            uiState.isRunningOcr ||
            uiState.exportState.isExporting ||
            uiState.serverState.isTesting ||
            uiState.serverState.downloadingVoice != null ||
            uiState.serverState.isConfiguringModel ||
            uiState.serverState.installProgress != null
        )
    val ambientArtVisible = !reducedMotion && (
        activeDoc == null ||
            showPaletteStudioModal ||
            showServerSheet ||
            showAppearanceSheet
        )
    val targetClockMode = when {
        reducedMotion -> ShaderClockMode.SUSPENDED
        fullRateRequested -> ShaderClockMode.FULL_RATE
        ambientArtVisible -> ShaderClockMode.AMBIENT_30FPS
        else -> ShaderClockMode.SUSPENDED
    }
    val shaderClock = rememberPhononShaderClock(mode = targetClockMode)
    val prosodyEnvelope = rememberSpeechProsodyEnvelope(
        shaderClock = shaderClock,
        isSpeaking = playbackState.isPlaying,
        isBuffering = playbackState.isBuffering,
        speed = preferences.speed,
        reducedMotion = reducedMotion
    )

    val openDocumentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            onPersistReadPermission(uri)
            viewModel.openDocumentUri(uri)
        }
    }

    val exportWavLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("audio/wav")
    ) { uri ->
        if (uri != null) {
            viewModel.exportCurrentSectionWav(uri)
        }
    }

    LaunchedEffect(activeDoc != null, reducedMotion) {
        val target = if (activeDoc != null) 1f else 0f
        if (reducedMotion) {
            isPortalAnimating = false
            portalProgress.snapTo(target)
            if (activeDoc == null) {
                retainedDoc = null
                retainedCoverFile = null
            }
        } else if (abs(portalProgress.value - target) > 0.001f) {
            isPortalAnimating = true
            try {
                portalProgress.animateTo(
                    targetValue = target,
                    animationSpec = spring(
                        dampingRatio = 0.78f,
                        stiffness = 240f
                    )
                )
            } finally {
                isPortalAnimating = false
                if (viewModel.uiState.value.document == null) {
                    retainedDoc = null
                    retainedCoverFile = null
                }
            }
        } else if (activeDoc == null) {
            retainedDoc = null
            retainedCoverFile = null
        }
    }

    if (activeDoc != null) {
        BackHandler {
            viewModel.closeDocument()
        }
    }

    val showLibraryLayer = (activeDoc == null) || isPortalAnimating
    val shouldRenderReader = (activeDoc != null) || isPortalAnimating

    val selectReaderPosition: (Int, Int) -> Unit = { sectionIndex, chunkIndex ->
        viewModel.playbackController.setPosition(sectionIndex, chunkIndex, autoPlay = playbackState.isPlaying)
    }

    val launchWavExport: () -> Unit = {
        val doc = activeDoc ?: displayDoc
        if (doc != null) {
            val secTitle = doc.sections.getOrNull(playbackState.sectionIndex)?.title ?: "chapter"
            val safeName = secTitle.replace(Regex("[^A-Za-z0-9._-]+"), "_").take(40)
            exportWavLauncher.launch("${safeName}.wav")
        }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        // Plane 1: Spatial 3D Library Studio
        if (showLibraryLayer) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .blockPointerWhen(blocked = activeDoc != null)
                    .graphicsLayer {
                        val tf = Spatial3DMath.computePortalTransitionTransform(
                            progress = portalProgress.value,
                            reducedMotion = reducedMotion
                        )
                        cameraDistance = 16f * density
                        transformOrigin = TransformOrigin(0.85f, 0.5f)
                        scaleX = tf.libraryScale
                        scaleY = tf.libraryScale
                        rotationY = tf.libraryRotationYDeg
                        rotationX = tf.libraryRotationXDeg
                        alpha = tf.libraryAlpha
                    }
            ) {
                LibraryScreen(
                    preferences = preferences,
                    recentEntries = recentEntries,
                    serverState = uiState.serverState,
                    isLoadingDocument = uiState.isLoadingDocument,
                    bannerMessage = uiState.bannerMessage,
                    coverFileProvider = viewModel::getCoverFile,
                    onOpenFilePicker = {
                        openDocumentLauncher.launch(
                            arrayOf(
                                "application/epub+zip",
                                "application/pdf",
                                "text/plain",
                                "application/octet-stream"
                            )
                        )
                    },
                    onOpenQuickRead = { showQuickReadDialog = true },
                    onOpenServerSettings = { showServerSheet = true },
                    onOpenEntry = viewModel::openLibraryEntry,
                    onDeleteEntry = viewModel::removeLibraryEntry,
                    onDismissBanner = viewModel::dismissBanner,
                    onOpenPaletteStudio = { showPaletteStudioModal = true },
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    isSpeaking = playbackState.isPlaying,
                    prosodyEnvelope = prosodyEnvelope,
                    onVisualActivityChanged = { isLibraryVisualAwake = it }
                )
            }
        }

        // Spatial Velvet Depth Scrim during 3D Portal Transition
        if (isPortalAnimating) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .drawWithCache {
                        val scrimBase = palette.bg
                        onDrawBehind {
                            val tf = Spatial3DMath.computePortalTransitionTransform(
                                progress = portalProgress.value,
                                reducedMotion = reducedMotion
                            )
                            if (tf.scrimAlpha > 0.005f) {
                                drawRect(scrimBase.copy(alpha = tf.scrimAlpha))
                            }
                        }
                    }
            )
        }

        // Plane 2: Unfolding 3D Book Reading Stage
        if (shouldRenderReader && displayDoc != null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .blockPointerWhen(blocked = activeDoc == null)
                    .graphicsLayer {
                        val tf = Spatial3DMath.computePortalTransitionTransform(
                            progress = portalProgress.value,
                            reducedMotion = reducedMotion
                        )
                        cameraDistance = 16f * density
                        transformOrigin = TransformOrigin(0.05f, 0.5f)
                        scaleX = tf.readerScale
                        scaleY = tf.readerScale
                        rotationY = tf.readerRotationYDeg
                        alpha = tf.readerAlpha
                    }
                    .drawWithCache {
                        val hingeWidth = 36f * density
                        val spinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            shader = LinearGradient(
                                0f,
                                0f,
                                hingeWidth,
                                0f,
                                intArrayOf(
                                    Color.Black.toArgb(),
                                    Color(0x55000000).toArgb(),
                                    Color.Transparent.toArgb()
                                ),
                                floatArrayOf(0f, 0.45f, 1f),
                                Shader.TileMode.CLAMP
                            )
                        }
                        onDrawWithContent {
                            drawContent()
                            val tf = Spatial3DMath.computePortalTransitionTransform(
                                progress = portalProgress.value,
                                reducedMotion = reducedMotion
                            )
                            if (tf.spineShadowAlpha > 0.01f) {
                                spinePaint.alpha = (tf.spineShadowAlpha * 255f).toInt().coerceIn(0, 220)
                                drawContext.canvas.nativeCanvas.drawRect(
                                    0f,
                                    0f,
                                    hingeWidth,
                                    size.height,
                                    spinePaint
                                )
                            }
                        }
                    }
            ) {
                ReaderScreen(
                    document = displayDoc,
                    onPanelMinimizedChange = viewModel::setPlaybackPanelMinimized,
                    preferences = preferences,
                    playbackState = playbackState,
                    bookmarks = uiState.bookmarks,
                    pdfRenderFailed = uiState.pdfBitmapSectionIndex == playbackState.sectionIndex && uiState.pdfBitmap == null,
                    pdfBitmap = uiState.pdfBitmap.takeIf { uiState.pdfBitmapSectionIndex == playbackState.sectionIndex },
                    isRunningOcr = uiState.isRunningOcr,
                    bannerMessage = uiState.bannerMessage,
                    onBack = viewModel::closeDocument,
                    onTogglePlayPause = { viewModel.playbackController.togglePlayPause() },
                    onPreviousSentence = { viewModel.playbackController.previousSentence() },
                    onNextSentence = { viewModel.playbackController.nextSentence() },
                    onPreviousSection = { viewModel.playbackController.previousSection() },
                    onNextSection = { viewModel.playbackController.nextSection() },
                    onSentenceClick = { chunkIdx ->
                        viewModel.playbackController.playFrom(playbackState.sectionIndex, chunkIdx)
                    },
                    onToggleBookmark = viewModel::toggleBookmarkCurrent,
                    onOpenToc = {
                        tocInitialTab = 0
                        showTocSheet = true
                    },
                    onOpenSearch = { showSearchSheet = true },
                    onOpenAppearance = { showAppearanceSheet = true },
                    onOpenSpeed = { showSpeedSheet = true },
                    onOpenServerSettings = { showServerSheet = true },
                    onSetPdfViewMode = viewModel::setPdfViewMode,
                    onRunOcr = viewModel::runOcrOnCurrentPage,
                    onDismissBanner = viewModel::dismissBanner,
                    exportState = uiState.exportState,
                    onSpeedChange = viewModel::setSpeed,
                    onScrubChunk = { chunkIdx ->
                        viewModel.playbackController.setPosition(
                            sectionIndex = playbackState.sectionIndex,
                            chunkIndex = chunkIdx,
                            autoPlay = playbackState.isPlaying
                        )
                    },
                    onOpenBookmarks = {
                        tocInitialTab = 1
                        showTocSheet = true
                    },
                    onRequestExportWav = launchWavExport,
                    onOpenPaletteStudio = { showPaletteStudioModal = true },
                    shaderClock = shaderClock,
                    parallaxState = parallaxState,
                    prosodyEnvelope = prosodyEnvelope,
                    onSelectSection = { sectionIndex -> selectReaderPosition(sectionIndex, 0) },
                    onSelectBookmark = { bookmark -> selectReaderPosition(bookmark.sectionIndex, bookmark.chunkIndex) },
                    onRemoveBookmark = viewModel::removeBookmark
                )
            }
        }

        // Plane 3: 3D Swinging Hardcover Front-Board, Fanned Cream Paper Stack & Ivory Flyleaf Portal Layer
        if (isPortalAnimating && !reducedMotion && displayDoc != null) {
            PortalSwingingHardcoverOverlay(
                title = displayDoc.metadata.title,
                author = displayDoc.metadata.author,
                format = displayDoc.metadata.format,
                coverAsset = portalCoverAsset,
                progressProvider = { portalProgress.value },
                shaderClock = shaderClock,
                parallaxState = parallaxState
            )
        }
    }

    if (showServerSheet) {
        ServerSettingsSheet(
            preferences = preferences,
            serverState = uiState.serverState,
            onDismiss = { showServerSheet = false },
            onRefreshVpn = viewModel::refreshVpnStatus,
            onTestAndListModels = viewModel::testAndLoadServerModels,
            onSelectModel = viewModel::selectAndConfigureModel,
            onSelectProfile = viewModel::selectProfile,
            onFallback = viewModel::setFallback,
            onSelectVoice = viewModel::setVoice
        )
    }

    if (showTocSheet && !hasNavigationPane && activeDoc != null) {
        TocAndBookmarksSheet(
            toc = activeDoc.toc,
            bookmarks = uiState.bookmarks,
            currentSectionIndex = playbackState.sectionIndex,
            onSelectSection = { sectionIndex -> selectReaderPosition(sectionIndex, 0) },
            onSelectBookmark = { bookmark -> selectReaderPosition(bookmark.sectionIndex, bookmark.chunkIndex) },
            onRemoveBookmark = viewModel::removeBookmark,
            onDismiss = { showTocSheet = false },
            initialTab = tocInitialTab
        )
    }

    if (showSearchSheet && activeDoc != null) {
        SearchSheet(
            isSearching = uiState.isSearching,
            query = uiState.searchQuery,
            hits = uiState.searchHits,
            onQueryChange = viewModel::updateSearchQuery,
            onSelectHit = { hit ->
                viewModel.playbackController.setPosition(hit.sectionIndex, hit.chunkIndex, autoPlay = playbackState.isPlaying)
            },
            onDismiss = { showSearchSheet = false }
        )
    }

    if (showAppearanceSheet && activeDoc != null) {
        AppearanceAndExportSheet(
            preferences = preferences,
            exportState = uiState.exportState,
            onSelectTheme = viewModel::setTheme,
            onFontSizeChange = viewModel::setFontSize,
            onLineHeightChange = viewModel::setLineHeight,
            onUseSerifChange = viewModel::setUseSerif,
            onKeepScreenOnChange = viewModel::setKeepScreenOn,
            onRequestExportWav = launchWavExport,
            onOpenServerSettings = { showServerSheet = true },
            onDismiss = { showAppearanceSheet = false }
        )
    }

    if (showSpeedSheet) {
        SpeedSheet(
            currentSpeed = preferences.speed,
            onSpeedChange = viewModel::setSpeed,
            onDismiss = { showSpeedSheet = false }
        )
    }

    if (showQuickReadDialog) {
        QuickReadDialog(
            onConfirm = { title, text ->
                showQuickReadDialog = false
                viewModel.openQuickReadText(title, text)
            },
            onDismiss = { showQuickReadDialog = false }
        )
    }

    if (showPaletteStudioModal) {
        Spatial3DPaletteStudioModal(
            selectedTheme = preferences.theme,
            onSelectTheme = viewModel::setTheme,
            onDismiss = { showPaletteStudioModal = false },
            shaderClock = shaderClock,
            parallaxState = parallaxState
        )
    }
}

/**
 * Dedicated 3D Swinging Hardcover Front-Board & Ivory Flyleaf Portal Overlay (`0 < progress < 1`).
 *
 * - Swings the front cover board across the left spine hinge from `0°` through `-115°`.
 * - Switches cleanly at the `-90°` silhouette crossing from exterior cover art/foil sheen to a
 *   theme-tinted ivory paper flyleaf with spine shadow (un-mirrored via `scaleX = -1f`).
 * - Simultaneously fans a 5-sheet cream paper-stack edge while revealing the live reading stage.
 * - Zero `onDraw` allocations and zero Compose recompositions across all intermediate frames.
 */
@Composable
private fun PortalSwingingHardcoverOverlay(
    title: String,
    author: String,
    format: DocumentFormat,
    coverAsset: CoverVisualAsset?,
    progressProvider: () -> Float,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState
) {
    val palette = LocalReaderPalette.current
    val coverGlow = coverAsset?.dominantColor ?: palette.playbackAccent
    val coverSpine = coverAsset?.spineColor ?: palette.highlightBg
    val flyleafBase = lerp(
        Color(0xFFF6EFE0),
        palette.readerBg,
        if (palette.isDark) 0.44f else 0.18f
    )
    val boardShape = RoundedCornerShape(topStart = 8.dp, bottomStart = 8.dp, topEnd = 24.dp, bottomEnd = 24.dp)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 12.dp, vertical = 22.dp)
    ) {
        // Sub-layer A: Fanned Multi-Page Cream Paper-Stack Sheets fanning open from the spine hinge
        Box(
            modifier = Modifier
                .fillMaxSize()
                .drawWithCache {
                    val corner = 20.dp.toPx()
                    val sheetRect = RectF()
                    val sheetColors = intArrayOf(
                        Color(0xFFFBF7EE).toArgb(),
                        Color(0xFFF3ECE0).toArgb(),
                        Color(0xFFE9DFCE).toArgb(),
                        Color(0xFFDED2BE).toArgb()
                    )
                    val sheetPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
                    val sheetEdgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.dp.toPx()
                        color = Color(0x447C6E5B).toArgb()
                    }

                    onDrawBehind {
                        val swing = Spatial3DMath.computePortalCoverSwing(
                            progress = progressProvider(),
                            reducedMotion = false
                        )
                        if (swing.fannedPagesAlpha > 0.01f) {
                            val native = drawContext.canvas.nativeCanvas
                            val spread = swing.fannedPagesSpread
                            val hingeX = size.width * 0.04f
                            for (i in 0 until 4) {
                                val sheetFrac = (i + 1) / 4f
                                // Fan sheets progressively between reader right edge and swinging board edge
                                val rightSpan = size.width * (0.96f - spread * (0.14f + 0.14f * sheetFrac))
                                val vInset = (4 - i) * 3.5.dp.toPx() * spread
                                sheetRect.set(
                                    hingeX,
                                    vInset,
                                    rightSpan.coerceAtLeast(hingeX + 16.dp.toPx()),
                                    size.height - vInset
                                )
                                sheetPaint.color = sheetColors[i]
                                sheetPaint.alpha = (swing.fannedPagesAlpha * (0.48f + 0.12f * i) * 255f)
                                    .toInt()
                                    .coerceIn(0, 230)
                                sheetEdgePaint.alpha = (swing.fannedPagesAlpha * 140f).toInt().coerceIn(0, 160)
                                native.drawRoundRect(sheetRect, corner, corner, sheetPaint)
                                native.drawRoundRect(sheetRect, corner, corner, sheetEdgePaint)
                            }
                        }
                    }
                }
        )

        // Sub-layer B: Two-Sided 3D Swinging Hardcover Front Board (`0°` through `-115°`)
        Box(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    val swing = Spatial3DMath.computePortalCoverSwing(
                        progress = progressProvider(),
                        reducedMotion = false
                    )
                    cameraDistance = 18f * density
                    transformOrigin = TransformOrigin(0.04f, 0.5f)
                    rotationY = swing.coverRotationYDeg
                    scaleX = swing.boardScale
                    scaleY = swing.boardScale
                    alpha = swing.boardAlpha
                }
                .clip(boardShape)
        ) {
            // Side 1: Exterior Hardcover Jacket + French-Joint Spine Bevel + Metallic Foil Dispersion (0° .. -90°)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val swing = Spatial3DMath.computePortalCoverSwing(
                            progress = progressProvider(),
                            reducedMotion = false
                        )
                        alpha = if (swing.isShowingFlyleaf) 0f else 1f
                    }
                    .background(palette.surfaceAlt)
                    .holographicFoilSheen(
                        tint = coverGlow,
                        timeProvider = shaderClock::timeSeconds,
                        tiltXProvider = {
                            val p = progressProvider()
                            (parallaxState.tiltX() * 0.4f - (p * 1.4f - 0.45f)).coerceIn(-1f, 1f)
                        },
                        tiltYProvider = parallaxState::tiltY,
                        intensityProvider = { 0.96f }
                    )
                    .drawWithCache {
                        val spineW = (size.width * 0.11f).coerceAtLeast(24.dp.toPx())
                        val ridgeX = size.width * 0.108f
                        val spinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            shader = LinearGradient(
                                0f,
                                0f,
                                spineW,
                                0f,
                                intArrayOf(
                                    Color(0x88000000).toArgb(),
                                    Color(0x40FFFFFF).toArgb(),
                                    Color(0x99000000).toArgb(),
                                    Color.Transparent.toArgb()
                                ),
                                floatArrayOf(0f, 0.30f, 0.80f, 1f),
                                Shader.TileMode.CLAMP
                            )
                        }
                        val ridgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color(0xBBFFF6E4).toArgb()
                            strokeWidth = 1.3.dp.toPx()
                        }
                        val rimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 1.5.dp.toPx()
                            color = Color.White.copy(alpha = 0.28f).toArgb()
                        }
                        onDrawWithContent {
                            drawContent()
                            val native = drawContext.canvas.nativeCanvas
                            native.drawRect(0f, 0f, spineW, size.height, spinePaint)
                            native.drawLine(ridgeX, 0f, ridgeX, size.height, ridgePaint)
                            native.drawRoundRect(
                                1f,
                                1f,
                                size.width - 1f,
                                size.height - 1f,
                                22.dp.toPx(),
                                22.dp.toPx(),
                                rimPaint
                            )
                        }
                    }
            ) {
                if (coverAsset != null) {
                    Image(
                        bitmap = coverAsset.bitmap,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                } else {
                    ProceduralHardcoverJacket(
                        title = title,
                        author = author,
                        format = format,
                        accent = coverGlow,
                        spineColor = coverSpine
                    )
                }
            }

            // Side 2: Interior Theme-Tinted Ivory Paper Flyleaf + Ex-Libris Frame + Spine Crease Shadow (-90° .. -115°)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val swing = Spatial3DMath.computePortalCoverSwing(
                            progress = progressProvider(),
                            reducedMotion = false
                        )
                        // Un-mirror horizontal coordinates when rotated past -90 degrees
                        scaleX = -1f
                        alpha = if (swing.isShowingFlyleaf) 1f else 0f
                    }
                    .background(flyleafBase)
                    .drawWithCache {
                        val spineShadowW = size.width * 0.26f
                        // Because scaleX = -1f flips the quad horizontally past -90 deg,
                        // local right edge (`size.width`) sits on the left spine hinge!
                        val hingeShadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            shader = LinearGradient(
                                size.width - spineShadowW,
                                0f,
                                size.width,
                                0f,
                                intArrayOf(
                                    Color.Transparent.toArgb(),
                                    Color(0x44000000).toArgb(),
                                    Color(0xAA000000).toArgb()
                                ),
                                floatArrayOf(0f, 0.58f, 1f),
                                Shader.TileMode.CLAMP
                            )
                        }
                        val exLibrisPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 1.1.dp.toPx()
                            color = coverGlow.copy(alpha = 0.28f).toArgb()
                        }
                        val paperFiberPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            color = Color(0x166A5A46).toArgb()
                            strokeWidth = 1.dp.toPx()
                        }

                        onDrawBehind {
                            val swing = Spatial3DMath.computePortalCoverSwing(
                                progress = progressProvider(),
                                reducedMotion = false
                            )
                            val native = drawContext.canvas.nativeCanvas
                            val inset = 20.dp.toPx()
                            native.drawRoundRect(
                                inset,
                                inset,
                                size.width - inset,
                                size.height - inset,
                                12.dp.toPx(),
                                12.dp.toPx(),
                                exLibrisPaint
                            )
                            var y = inset + 24.dp.toPx()
                            val step = 18.dp.toPx()
                            while (y < size.height - inset - 16.dp.toPx()) {
                                native.drawLine(inset + 14.dp.toPx(), y, size.width - inset - 14.dp.toPx(), y, paperFiberPaint)
                                y += step
                            }

                            hingeShadowPaint.alpha = (swing.flyleafSpineShadowAlpha * 255f).toInt().coerceIn(0, 235)
                            native.drawRect(size.width - spineShadowW, 0f, size.width, size.height, hingeShadowPaint)
                        }
                    }
            )
        }
    }
}

private fun Modifier.blockPointerWhen(blocked: Boolean): Modifier =
    if (!blocked) {
        this
    } else {
        this.pointerInput(Unit) {
            awaitPointerEventScope {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    event.changes.forEach { it.consume() }
                }
            }
        }
    }
