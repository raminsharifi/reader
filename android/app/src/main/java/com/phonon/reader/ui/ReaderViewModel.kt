package com.phonon.reader.ui

import android.app.Application
import android.graphics.Bitmap
import android.net.Uri
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.phonon.reader.PhononReaderApp
import com.phonon.reader.data.OnDeviceOcr
import com.phonon.reader.data.PdfDocumentParser
import com.phonon.reader.data.TailscaleSpeechClient
import com.phonon.reader.data.WavExporter
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.ModelInstallProgress
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.PdfViewMode
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.model.SearchHit
import com.phonon.reader.model.ServerHealth
import com.phonon.reader.playback.PlaybackState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

@Immutable
data class ServerUiState(
    val isTesting: Boolean = false,
    val isConfiguringModel: Boolean = false,
    val installProgress: ModelInstallProgress? = null,
    val serverHealth: ServerHealth? = null,
    val catalog: List<CatalogModel> = emptyList(),
    val vpnActive: Boolean = false,
    val statusMessage: String? = null,
    val errorMessage: String? = null
)

@Immutable
data class ExportUiState(
    val isExporting: Boolean = false,
    val done: Int = 0,
    val total: Int = 0
)

@Stable
data class ReaderUiState(
    val document: ParsedDocument? = null,
    val isLoadingDocument: Boolean = false,
    val isRunningOcr: Boolean = false,
    val pdfBitmap: Bitmap? = null,
    val pdfBitmapSectionIndex: Int = -1,
    val bookmarks: List<BookmarkEntry> = emptyList(),
    val isSearching: Boolean = false,
    val searchQuery: String = "",
    val searchHits: List<SearchHit> = emptyList(),
    val bannerMessage: String? = null,
    val serverState: ServerUiState = ServerUiState(),
    val exportState: ExportUiState = ExportUiState()
)

class ReaderViewModel(application: Application) : AndroidViewModel(application) {

    private val app = application as PhononReaderApp
    val libraryRepository = app.libraryRepository
    private val documentLoader = app.documentLoader
    private val speechClient = app.speechClient
    private val prefetcher = app.audioPrefetcher
    val playbackController = app.playbackController

    val preferences: StateFlow<ReaderPreferences> = libraryRepository.preferences
    val recentLibrary: StateFlow<List<LibraryEntry>> = libraryRepository.recent
    val playbackState: StateFlow<PlaybackState> = playbackController.state

    private val _uiState = MutableStateFlow(ReaderUiState())
    val uiState: StateFlow<ReaderUiState> = _uiState.asStateFlow()

    private var cachedDocumentFile: File? = null

    init {
        refreshVpnStatus()
        viewModelScope.launch {
            combine(_uiState, playbackState, preferences) { ui, playback, prefs ->
                if (ui.document?.metadata?.format == DocumentFormat.PDF &&
                    prefs.pdfViewMode != PdfViewMode.TEXT
                ) cachedDocumentFile?.let { it to playback.sectionIndex } else null
            }.distinctUntilChanged().collectLatest { request ->
                _uiState.update { it.copy(pdfBitmap = null, pdfBitmapSectionIndex = -1) }
                val (file, index) = request ?: return@collectLatest
                val bitmap = withContext(Dispatchers.IO) {
                    runCatching { PdfDocumentParser.renderPageBitmap(file, index, 1440) }.getOrNull()
                }
                _uiState.update { it.copy(pdfBitmap = bitmap, pdfBitmapSectionIndex = index) }
            }
        }
    }

    private var searchJob: Job? = null

    fun refreshVpnStatus() {
        val active = TailscaleSpeechClient.isVpnActive(app)
        _uiState.update { it.copy(serverState = it.serverState.copy(vpnActive = active)) }
    }

    fun openDocumentUri(uri: Uri) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingDocument = true, bannerMessage = null) }
            try {
                val loaded = documentLoader.loadUri(uri)
                activateLoadedDocument(loaded.document, loaded.cachedFile)
            } catch (exc: Exception) {
                _uiState.update {
                    it.copy(
                        isLoadingDocument = false,
                        bannerMessage = exc.message ?: "Failed to open document."
                    )
                }
            }
        }
    }

    fun openLibraryEntry(entry: LibraryEntry) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingDocument = true, bannerMessage = null) }
            try {
                val loaded = documentLoader.loadCachedOrUri(entry.uriString)
                activateLoadedDocument(loaded.document, loaded.cachedFile)
            } catch (exc: Exception) {
                _uiState.update {
                    it.copy(
                        isLoadingDocument = false,
                        bannerMessage = exc.message ?: "Failed to reopen document."
                    )
                }
            }
        }
    }

    fun openQuickReadText(title: String, rawText: String, autoPlay: Boolean = false) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingDocument = true, bannerMessage = null) }
            try {
                val loaded = documentLoader.createQuickReadDocument(title, rawText)
                activateLoadedDocument(loaded.document, loaded.cachedFile)
                if (autoPlay && preferences.value.speechBackendUrl.isNotBlank()) {
                    playbackController.playFrom(0, 0)
                }
            } catch (exc: Exception) {
                _uiState.update {
                    it.copy(
                        isLoadingDocument = false,
                        bannerMessage = exc.message ?: "Could not open text."
                    )
                }
            }
        }
    }

    fun closeDocument() {
        searchJob?.cancel()
        playbackController.unbindDocument()
        cachedDocumentFile = null
        _uiState.update {
            it.copy(
                document = null,
                isRunningOcr = false,
                pdfBitmap = null,
                pdfBitmapSectionIndex = -1,
                bookmarks = emptyList(),
                isSearching = false,
                searchQuery = "",
                searchHits = emptyList()
            )
        }
    }

    fun removeLibraryEntry(entry: LibraryEntry) {
        if (_uiState.value.document?.metadata?.uriString == entry.uriString) {
            closeDocument()
        }
        libraryRepository.removeEntry(entry.uriString)
        viewModelScope.launch(Dispatchers.IO) {
            documentLoader.deleteCachedCopy(entry.uriString)
        }
    }

    fun getCoverFile(entry: LibraryEntry): File? = libraryRepository.getCoverFile(entry.coverCacheFileName)

    fun runOcrOnCurrentPage() {
        val doc = _uiState.value.document ?: return
        if (doc.metadata.format != DocumentFormat.PDF) return
        val file = cachedDocumentFile ?: return
        val sectionIdx = playbackState.value.sectionIndex
        val section = doc.sections.getOrNull(sectionIdx) ?: return
        if (_uiState.value.isRunningOcr) return

        viewModelScope.launch {
            _uiState.update { it.copy(isRunningOcr = true, bannerMessage = null) }
            try {
                val updatedSection = withContext(Dispatchers.IO) {
                    val bitmap = PdfDocumentParser.renderPageBitmap(file, sectionIdx, targetWidthPx = 2160)
                        ?: throw IllegalStateException("Could not render PDF page for OCR.")
                    try {
                        OnDeviceOcr.recognizePdfSection(bitmap, section)
                    } finally {
                        bitmap.recycle()
                    }
                }
                if (_uiState.value.document !== doc) return@launch
                val newSections = doc.sections.toMutableList().apply { this[sectionIdx] = updatedSection }
                val updatedDoc = doc.copy(sections = newSections)
                playbackController.updateDocument(updatedDoc)
                _uiState.update {
                    it.copy(
                        document = updatedDoc,
                        isRunningOcr = false,
                        bannerMessage = if (updatedSection.chunks.isNotEmpty()) {
                            "OCR extracted ${updatedSection.chunks.size} sentences on-device."
                        } else {
                            "No readable text was detected on this page."
                        }
                    )
                }
            } catch (exc: Exception) {
                if (_uiState.value.document !== doc) return@launch
                _uiState.update {
                    it.copy(
                        isRunningOcr = false,
                        bannerMessage = "OCR failed: ${exc.message ?: exc.javaClass.simpleName}"
                    )
                }
            }
        }
    }

    fun toggleBookmarkCurrent() {
        val doc = _uiState.value.document ?: return
        val pb = playbackState.value
        val existing = _uiState.value.bookmarks.any {
            it.sectionIndex == pb.sectionIndex && it.chunkIndex == pb.chunkIndex
        }
        val updated = if (existing) {
            libraryRepository.removeBookmark(doc.metadata.uriString, pb.sectionIndex, pb.chunkIndex)
        } else {
            val section = doc.sections.getOrNull(pb.sectionIndex)
            val snippet = section?.chunks?.getOrNull(pb.chunkIndex)?.text?.take(72)
                ?: section?.title ?: "Bookmark"
            val label = "${section?.title ?: "Section"} — $snippet"
            libraryRepository.addBookmark(doc.metadata.uriString, pb.sectionIndex, pb.chunkIndex, label)
        }
        _uiState.update {
            it.copy(
                bookmarks = updated,
                bannerMessage = if (existing) "Bookmark removed." else "Passage bookmarked."
            )
        }
    }

    fun removeBookmark(entry: BookmarkEntry) {
        val doc = _uiState.value.document ?: return
        val updated = libraryRepository.removeBookmark(doc.metadata.uriString, entry.sectionIndex, entry.chunkIndex)
        _uiState.update { it.copy(bookmarks = updated) }
    }

    fun updateSearchQuery(query: String) {
        searchJob?.cancel()
        _uiState.update { it.copy(searchQuery = query, searchHits = emptyList(), isSearching = query.trim().length >= 2) }
        if (query.trim().length < 2) return
        searchJob = viewModelScope.launch {
            delay(150)
            val doc = _uiState.value.document ?: return@launch
            val hits = withContext(Dispatchers.Default) { doc.search(query) }
            _uiState.update { it.copy(searchHits = hits, isSearching = false) }
        }
    }

    // ---- Preferences & Appearance ----

    fun setTheme(theme: ReaderThemeId) {
        libraryRepository.updatePreferences { it.copy(theme = theme) }
    }

    fun setFontSize(sizeSp: Float) {
        libraryRepository.updatePreferences { it.copy(fontSizeSp = sizeSp.coerceIn(14f, 30f)) }
    }

    fun setLineHeight(multiplier: Float) {
        libraryRepository.updatePreferences { it.copy(lineHeightMultiplier = multiplier.coerceIn(1.2f, 2.1f)) }
    }

    fun setUseSerif(useSerif: Boolean) {
        libraryRepository.updatePreferences { it.copy(useSerifFont = useSerif) }
    }

    fun setKeepScreenOn(keepOn: Boolean) {
        libraryRepository.updatePreferences { it.copy(keepScreenOn = keepOn) }
    }

    fun setPdfViewMode(mode: PdfViewMode) {
        libraryRepository.updatePreferences { it.copy(pdfViewMode = mode) }
    }

    fun setSpeed(speed: Float) {
        val clamped = ((speed * 20f).toInt() / 20f).coerceIn(0.5f, 2.0f)
        libraryRepository.updatePreferences { it.copy(speed = clamped) }
        playbackController.applyCurrentSpeed()
    }

    fun setVoice(voice: String) {
        libraryRepository.updatePreferences { it.copy(voice = voice) }
        prefetcher.cancelInflight()
    }

    // ---- Tailscale Homelab Server & Model Manager ----

    fun testAndLoadServerModels(rawUrl: String) {
        refreshVpnStatus()
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    serverState = it.serverState.copy(
                        isTesting = true,
                        errorMessage = null,
                        statusMessage = "Connecting over Tailscale…"
                    )
                )
            }
            try {
                val normalized = TailscaleSpeechClient.normalizeUserInput(rawUrl)
                if (normalized.isEmpty()) {
                    throw IllegalArgumentException("Enter your Tailscale speech server URL.")
                }
                val health = speechClient.checkHealth(normalized)
                val catalog = if (health.version == "fastapi") {
                    emptyList()
                } else {
                    speechClient.listSpeechCatalog(normalized)
                }

                libraryRepository.updatePreferences { it.copy(speechBackendUrl = normalized) }

                _uiState.update {
                    it.copy(
                        serverState = it.serverState.copy(
                            isTesting = false,
                            serverHealth = health,
                            catalog = catalog,
                            statusMessage = "Connected (${health.backend.uppercase()}${if (health.version.isNotBlank()) " · ${health.version}" else ""}) — ${catalog.size} TTS model${if (catalog.size == 1) "" else "s"} found.",
                            errorMessage = null
                        )
                    )
                }
            } catch (exc: Exception) {
                val vpnHint = if (!TailscaleSpeechClient.isVpnActive(app)) {
                    "\nTip: Make sure the Tailscale app is connected on your S26 Ultra."
                } else ""
                _uiState.update {
                    it.copy(
                        serverState = it.serverState.copy(
                            isTesting = false,
                            statusMessage = null,
                            errorMessage = (exc.message ?: "Connection failed.") + vpnHint
                        )
                    )
                }
            }
        }
    }

    fun selectAndConfigureModel(rawUrl: String, requestedRepo: String) {
        refreshVpnStatus()
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    serverState = it.serverState.copy(
                        isConfiguringModel = true,
                        installProgress = ModelInstallProgress("loading", -1),
                        errorMessage = null,
                        statusMessage = "Configuring model on homelab…"
                    )
                )
            }
            try {
                val normalized = TailscaleSpeechClient.normalizeUserInput(rawUrl)
                val config = speechClient.configureSpeech(
                    backendUrl = normalized,
                    requestedRepo = requestedRepo,
                    onProgress = { progress ->
                        _uiState.update {
                            it.copy(serverState = it.serverState.copy(installProgress = progress))
                        }
                    }
                )

                val catalog = runCatching { speechClient.listSpeechCatalog(normalized) }.getOrNull()
                val health = runCatching { speechClient.checkHealth(normalized) }.getOrNull()

                libraryRepository.updatePreferences { prefs ->
                    prefs.copy(
                        speechBackendUrl = normalized,
                        speechModel = config,
                        voice = if (prefs.voice in config.voices) prefs.voice else "default"
                    )
                }
                prefetcher.cancelInflight()
                playbackController.clearError()

                _uiState.update {
                    it.copy(
                        serverState = it.serverState.copy(
                            isConfiguringModel = false,
                            installProgress = null,
                            serverHealth = health ?: it.serverState.serverHealth,
                            catalog = catalog ?: it.serverState.catalog,
                            statusMessage = "Ready: ${config.repo} on ${config.device.uppercase()} (${config.voices.size} voice${if (config.voices.size == 1) "" else "s"})",
                            errorMessage = null
                        ),
                        bannerMessage = "Switched homelab model to ${config.repo} (${config.device})."
                    )
                }
            } catch (exc: Exception) {
                val vpnHint = if (!TailscaleSpeechClient.isVpnActive(app)) {
                    "\nTip: Make sure Tailscale VPN is connected on your phone."
                } else ""
                _uiState.update {
                    it.copy(
                        serverState = it.serverState.copy(
                            isConfiguringModel = false,
                            installProgress = null,
                            statusMessage = null,
                            errorMessage = (exc.message ?: "Model configuration failed.") + vpnHint
                        )
                    )
                }
            }
        }
    }

    // ---- WAV Export ----

    fun exportCurrentSectionWav(destinationUri: Uri) {
        val doc = _uiState.value.document ?: return
        val prefs = preferences.value
        val section = doc.sections.getOrNull(playbackState.value.sectionIndex) ?: return
        val texts = section.chunks.map { it.text }
        if (texts.isEmpty()) {
            _uiState.update { it.copy(bannerMessage = "No text in this section to export.") }
            return
        }
        if (prefs.speechBackendUrl.isBlank()) {
            _uiState.update { it.copy(bannerMessage = "Configure your Tailscale homelab server first.") }
            return
        }

        viewModelScope.launch {
            _uiState.update {
                it.copy(exportState = ExportUiState(isExporting = true, done = 0, total = texts.size))
            }
            try {
                WavExporter.exportToUri(
                    context = app,
                    outputUri = destinationUri,
                    texts = texts,
                    speechClient = speechClient,
                    backendUrl = prefs.speechBackendUrl,
                    model = prefs.speechModel,
                    voice = prefs.voice,
                    lang = doc.metadata.language,
                    speed = prefs.speed,
                    onProgress = { done, total ->
                        _uiState.update {
                            it.copy(exportState = ExportUiState(isExporting = true, done = done, total = total))
                        }
                    }
                )
                _uiState.update {
                    it.copy(
                        exportState = ExportUiState(isExporting = false),
                        bannerMessage = "Exported \"${section.title}\" WAV audio."
                    )
                }
            } catch (exc: Exception) {
                _uiState.update {
                    it.copy(
                        exportState = ExportUiState(isExporting = false),
                        bannerMessage = "WAV export failed: ${exc.message ?: exc.javaClass.simpleName}"
                    )
                }
            }
        }
    }

    fun dismissBanner() {
        _uiState.update { it.copy(bannerMessage = null) }
        playbackController.clearError()
    }

    private suspend fun activateLoadedDocument(rawDoc: ParsedDocument, file: File?) {
        require(rawDoc.sections.isNotEmpty()) { "This document has no readable sections." }
        val (doc, entry) = withContext(Dispatchers.IO) {
            val savedCoverName = libraryRepository.saveCoverBytes(
                rawDoc.metadata.uriString,
                rawDoc.metadata.coverImageBytes
            )
            // Drop multi-megabyte compressed cover bytes once persisted on Dispatchers.IO
            val strippedDoc = if (rawDoc.metadata.coverImageBytes != null) {
                rawDoc.copy(metadata = rawDoc.metadata.copy(coverImageBytes = null))
            } else {
                rawDoc
            }
            val upserted = libraryRepository.upsertDocument(
                document = strippedDoc,
                preSavedCoverFileName = savedCoverName
            )
            strippedDoc to upserted
        }
        searchJob?.cancel()
        cachedDocumentFile = file
        playbackController.bindDocument(doc, entry.lastSectionIndex, entry.lastChunkIndex)
        _uiState.update {
            it.copy(
                document = doc,
                isRunningOcr = false,
                isLoadingDocument = false,
                pdfBitmap = null,
                pdfBitmapSectionIndex = -1,
                bookmarks = entry.bookmarks,
                isSearching = false,
                searchQuery = "",
                searchHits = emptyList(),
                bannerMessage = null
            )
        }
    }
}
