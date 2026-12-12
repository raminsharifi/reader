package com.phonon.reader

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.phonon.reader.ui.ReaderViewModel
import com.phonon.reader.ui.components.AppearanceAndExportSheet
import com.phonon.reader.ui.components.QuickReadDialog
import com.phonon.reader.ui.components.SearchSheet
import com.phonon.reader.ui.components.ServerSettingsSheet
import com.phonon.reader.ui.components.SpeedSheet
import com.phonon.reader.ui.components.TocAndBookmarksSheet
import com.phonon.reader.ui.screens.LibraryScreen
import com.phonon.reader.ui.screens.ReaderScreen
import com.phonon.reader.ui.theme.PhononReaderTheme
import com.phonon.reader.ui.theme.ReaderPalettes

class MainActivity : ComponentActivity() {

    private val viewModel: ReaderViewModel by viewModels()

    private val requestNotificationPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* optional for MediaSession notification */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                requestNotificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        handleIncomingIntent(intent)

        setContent {
            val preferences by viewModel.preferences.collectAsStateWithLifecycle()
            val uiState by viewModel.uiState.collectAsStateWithLifecycle()

            val palette = ReaderPalettes.forId(preferences.theme)
            LaunchedEffect(palette.isDark) {
                val style = if (palette.isDark) {
                    SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                } else {
                    SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT)
                }
                enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
            }

            // Keep screen on during active reading if enabled
            LaunchedEffect(preferences.keepScreenOn, uiState.document != null) {
                if (preferences.keepScreenOn && uiState.document != null) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }

            PhononReaderTheme(themeId = preferences.theme) {
                PhononReaderRoot(
                    viewModel = viewModel,
                    onPersistReadPermission = { uri ->
                        runCatching {
                            contentResolver.takePersistableUriPermission(
                                uri,
                                Intent.FLAG_GRANT_READ_URI_PERMISSION
                            )
                        }
                    }
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                intent.data?.let { uri ->
                    viewModel.openDocumentUri(uri)
                }
            }
            Intent.ACTION_SEND -> {
                if (intent.type?.startsWith("text/") == true) {
                    val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT).orEmpty()
                    val sharedTitle = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty()
                    if (sharedText.isNotBlank()) {
                        viewModel.openQuickReadText(sharedTitle, sharedText, autoPlay = false)
                    }
                }
            }
        }
    }
}

@Composable
private fun PhononReaderRoot(
    viewModel: ReaderViewModel,
    onPersistReadPermission: (Uri) -> Unit
) {
    val preferences by viewModel.preferences.collectAsStateWithLifecycle()
    val playbackState by viewModel.playbackState.collectAsStateWithLifecycle()
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()

    var showServerSheet by remember { mutableStateOf(false) }
    var showTocSheet by remember { mutableStateOf(false) }
    var showSearchSheet by remember { mutableStateOf(false) }
    var showAppearanceSheet by remember { mutableStateOf(false) }
    var showSpeedSheet by remember { mutableStateOf(false) }
    var showQuickReadDialog by remember { mutableStateOf(false) }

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

    val activeDoc = uiState.document
    if (activeDoc == null) {
        LibraryScreen(
            preferences = preferences,
            recentEntries = viewModel.recentLibrary.collectAsStateWithLifecycle().value,
            serverState = uiState.serverState,
            isLoadingDocument = uiState.isLoadingDocument,
            bannerMessage = uiState.bannerMessage,
            coverFileProvider = viewModel::getCoverFile,
            onOpenFilePicker = {
                openDocumentLauncher.launch(
                    arrayOf("application/epub+zip", "application/pdf", "text/plain", "application/octet-stream")
                )
            },
            onOpenQuickRead = { showQuickReadDialog = true },
            onOpenServerSettings = { showServerSheet = true },
            onOpenEntry = viewModel::openLibraryEntry,
            onDeleteEntry = viewModel::removeLibraryEntry,
            onDismissBanner = viewModel::dismissBanner
        )
    } else {
        BackHandler {
            viewModel.closeDocument()
        }

        ReaderScreen(
            document = activeDoc,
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
            onOpenToc = { showTocSheet = true },
            onOpenSearch = { showSearchSheet = true },
            onOpenAppearance = { showAppearanceSheet = true },
            onOpenSpeed = { showSpeedSheet = true },
            onOpenServerSettings = { showServerSheet = true },
            onSetPdfViewMode = viewModel::setPdfViewMode,
            onRunOcr = viewModel::runOcrOnCurrentPage,
            onDismissBanner = viewModel::dismissBanner
        )
    }

    if (showServerSheet) {
        ServerSettingsSheet(
            preferences = preferences,
            serverState = uiState.serverState,
            onDismiss = { showServerSheet = false },
            onRefreshVpn = viewModel::refreshVpnStatus,
            onTestAndListModels = viewModel::testAndLoadServerModels,
            onSelectModel = viewModel::selectAndConfigureModel,
            onSelectVoice = viewModel::setVoice
        )
    }

    if (showTocSheet && activeDoc != null) {
        TocAndBookmarksSheet(
            toc = activeDoc.toc,
            bookmarks = uiState.bookmarks,
            currentSectionIndex = playbackState.sectionIndex,
            onSelectSection = { sectionIdx ->
                viewModel.playbackController.setPosition(sectionIdx, 0, autoPlay = playbackState.isPlaying)
            },
            onSelectBookmark = { bm ->
                viewModel.playbackController.setPosition(bm.sectionIndex, bm.chunkIndex, autoPlay = playbackState.isPlaying)
            },
            onRemoveBookmark = viewModel::removeBookmark,
            onDismiss = { showTocSheet = false }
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
            onRequestExportWav = {
                val secTitle = activeDoc.sections.getOrNull(playbackState.sectionIndex)?.title ?: "chapter"
                val safeName = secTitle.replace(Regex("[^A-Za-z0-9._-]+"), "_").take(40)
                exportWavLauncher.launch("${safeName}.wav")
            },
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
}
