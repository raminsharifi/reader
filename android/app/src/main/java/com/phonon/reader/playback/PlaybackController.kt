package com.phonon.reader.playback

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import androidx.compose.runtime.Immutable
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.MoreExecutors
import com.phonon.reader.data.LibraryRepository
import com.phonon.reader.model.ParsedDocument
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

@Immutable
data class PlaybackState(
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    val sectionIndex: Int = 0,
    val chunkIndex: Int = 0,
    val usingFallback: Boolean = false,
    val errorMessage: String? = null
)

/**
 * Coordinates sentence-by-sentence narration with Media3 foreground service,
 * lookahead homelab prefetching, pitch-preserving speed control, and auto-advance.
 */
class PlaybackController(
    private val context: Context,
    private val libraryRepository: LibraryRepository,
    private val prefetcher: AudioPrefetcher,
    private val localEngine: LocalAudioCppEngine
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _state = MutableStateFlow(PlaybackState())
    val state: StateFlow<PlaybackState> = _state.asStateFlow()

    private val localPlayback = LocalPlayback(localEngine)
    private var transport: LocalTransport? = null
    private var warmJob: Job? = null
    private var document: ParsedDocument? = null
    private var attachedPlayer: Player? = null
    private var mediaController: MediaController? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var playJob: Job? = null
    private var playGeneration: Long = 0L

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            if (transport?.active != true && playbackState == Player.STATE_ENDED && _state.value.isPlaying) {
                advanceToNextChunk()
            }
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            // Keep UI synchronized if paused by audio focus loss or Bluetooth disconnect
            if (transport?.active != true && !isPlaying && !_state.value.isBuffering && attachedPlayer?.playbackState == Player.STATE_READY) {
                _state.update { it.copy(isPlaying = false) }
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            if (transport?.active == true) return
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    errorMessage = "Audio playback error: ${error.localizedMessage ?: error.errorCodeName}"
                )
            }
        }
    }

    internal fun attachPlayer(player: Player, local: LocalTransport) {
        transport = local
        attachedPlayer?.removeListener(playerListener)
        attachedPlayer = player
        player.addListener(playerListener)
        val speed = libraryRepository.getPreferences().speed.coerceIn(0.5f, 2.0f)
        player.playbackParameters = PlaybackParameters(speed, 1.0f)
    }

    fun detachPlayer() {
        stop()
        transport = null
        attachedPlayer?.removeListener(playerListener)
        attachedPlayer = null
    }

    fun bindDocument(doc: ParsedDocument, initialSectionIndex: Int, initialChunkIndex: Int) {
        stop()
        document = doc
        prepareVoice()
        val clampedSection = initialSectionIndex.coerceIn(0, (doc.totalSections - 1).coerceAtLeast(0))
        val maxChunk = (doc.sections.getOrNull(clampedSection)?.totalChunks?.minus(1) ?: 0).coerceAtLeast(0)
        val clampedChunk = initialChunkIndex.coerceIn(0, maxChunk)
        _state.value = PlaybackState(
            isPlaying = false,
            isBuffering = false,
            sectionIndex = clampedSection,
            chunkIndex = clampedChunk,
            errorMessage = null
        )
    }

    private fun prepareVoice() {
        warmJob?.cancel()
        val prefs = libraryRepository.getPreferences()
        warmJob = scope.launch {
            if (document == null || !prefs.local) {
                localEngine.release()
            } else {
                try {
                    localPlayback.warm(prefs)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    // Retry on Play. Warm-up must never initiate network fallback.
                }
            }
        }
    }

    fun narrationChanged() {
        val previous = state.value
        stop()
        prepareVoice()
        if (previous.isPlaying) playFrom(previous.sectionIndex, previous.chunkIndex)
    }

    fun updateDocument(doc: ParsedDocument) {
        document = doc
    }

    fun setPosition(sectionIndex: Int, chunkIndex: Int, autoPlay: Boolean = false) {
        val doc = document ?: return
        val sIdx = sectionIndex.coerceIn(0, (doc.totalSections - 1).coerceAtLeast(0))
        val maxChunk = (doc.sections.getOrNull(sIdx)?.totalChunks?.minus(1) ?: 0).coerceAtLeast(0)
        val cIdx = chunkIndex.coerceIn(0, maxChunk)
        libraryRepository.updatePosition(doc, sIdx, cIdx)

        if (autoPlay || _state.value.isPlaying) {
            playFrom(sIdx, cIdx)
        } else {
            stop()
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    sectionIndex = sIdx,
                    chunkIndex = cIdx,
                    errorMessage = null
                )
            }
        }
    }

    fun togglePlayPause() {
        if (_state.value.isPlaying || _state.value.isBuffering) {
            pause()
        } else {
            resumeOrPlay()
        }
    }

    fun resumeOrPlay() {
        if (state.value.isPlaying) return
        val local = transport
        if (local != null && local.active) {
            try {
                local.resumeSpeech()
                localPlayback.setPaused(false)
                _state.update { it.copy(isPlaying = true, isBuffering = local.buffering) }
            } catch (failure: Exception) {
                stop()
                _state.update { it.copy(errorMessage = failure.message) }
            }
            return
        }
        val player = attachedPlayer
        if (player != null && player.playbackState == Player.STATE_READY && !player.isPlaying && !_state.value.isBuffering) {
            applyCurrentSpeed()
            player.play()
            _state.update { it.copy(isPlaying = true, errorMessage = null) }
            prefetchUpcoming(_state.value.sectionIndex, _state.value.chunkIndex)
            return
        }
        playFrom(_state.value.sectionIndex, _state.value.chunkIndex)
    }

    fun pause() {
        if (transport?.active == true) {
            localPlayback.setPaused(true)
            transport?.pauseSpeech()
            _state.update { it.copy(isPlaying = false, isBuffering = false) }
            return
        }
        playGeneration++
        playJob?.cancel()
        attachedPlayer?.pause()
        _state.update { it.copy(isPlaying = false, isBuffering = false) }
    }

    fun unbindDocument() {
        stop()
        document = null
        prepareVoice()
    }

    fun stop() {
        warmJob?.cancel()
        playGeneration++
        playJob?.cancel()
        endLocal()
        prefetcher.cancelInflight()
        attachedPlayer?.stop()
        attachedPlayer?.clearMediaItems()
        _state.update { it.copy(isPlaying = false, isBuffering = false, usingFallback = false, errorMessage = null) }
    }

    fun release() {
        unbindDocument()
        detachPlayer()
        releaseControllerConnection()
    }

    private fun releaseControllerConnection() {
        val existingFuture = controllerFuture
        controllerFuture = null
        val existingController = mediaController
        mediaController = null

        if (existingFuture != null) {
            runCatching { MediaController.releaseFuture(existingFuture) }
        }
        if (existingController != null) {
            runCatching { existingController.release() }
        }
    }

    fun nextSentence() {
        val doc = document ?: return
        val cur = _state.value
        val next = findNextPosition(doc, cur.sectionIndex, cur.chunkIndex) ?: return
        setPosition(next.first, next.second, autoPlay = cur.isPlaying)
    }

    fun previousSentence() {
        val doc = document ?: return
        val cur = _state.value
        val prev = findPreviousPosition(doc, cur.sectionIndex, cur.chunkIndex) ?: return
        setPosition(prev.first, prev.second, autoPlay = cur.isPlaying)
    }

    fun nextSection() {
        val doc = document ?: return
        val nextIdx = (_state.value.sectionIndex + 1).coerceAtMost((doc.totalSections - 1).coerceAtLeast(0))
        if (nextIdx != _state.value.sectionIndex) {
            setPosition(nextIdx, 0, autoPlay = _state.value.isPlaying)
        }
    }

    fun previousSection() {
        val prevIdx = (_state.value.sectionIndex - 1).coerceAtLeast(0)
        if (prevIdx != _state.value.sectionIndex) {
            setPosition(prevIdx, 0, autoPlay = _state.value.isPlaying)
        }
    }

    fun applyCurrentSpeed() {
        val speed = libraryRepository.getPreferences().speed.coerceIn(0.5f, 2.0f)
        localPlayback.speed = speed
        attachedPlayer?.playbackParameters = PlaybackParameters(speed, 1.0f)
    }

    fun clearError() {
        _state.update { it.copy(errorMessage = null) }
    }

    private fun endLocal() {
        localPlayback.stop()
        transport?.end()
    }

    fun playFrom(sectionIndex: Int, chunkIndex: Int) =
        startSentence(sectionIndex, chunkIndex, continuing = false)

    private fun startSentence(sectionIndex: Int, chunkIndex: Int, continuing: Boolean) {
        val doc = document ?: return
        val prefs = libraryRepository.getPreferences()
        val stayOnServer = continuing && state.value.usingFallback && prefs.allowFallback
        val generation = ++playGeneration
        playJob?.cancel()
        if (!continuing && transport?.active == true) {
            if (prefs.local) localPlayback.stop(reuseStream = true) else endLocal()
        }
        attachedPlayer?.pause()
        if (!prefs.canNarrate) {
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    errorMessage = "Choose a local voice or configure your homelab server."
                )
            }
            return
        }

        val resolved = resolveFirstPlayable(doc, sectionIndex, chunkIndex)
        if (resolved == null) {
            endLocal()
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    errorMessage = "This section has no readable text. Run on-device OCR if this is a scanned PDF page."
                )
            }
            return
        }

        val (targetSection, targetChunk) = resolved
        val section = doc.sections[targetSection]
        val chunk = section.chunks[targetChunk]

        libraryRepository.updatePosition(doc, targetSection, targetChunk)
        _state.update {
            it.copy(
                isPlaying = true,
                isBuffering = true,
                usingFallback = stayOnServer,
                sectionIndex = targetSection,
                chunkIndex = targetChunk,
                errorMessage = null
            )
        }

        playJob = scope.launch {
            try {
                ensureServiceConnected()
                val player = attachedPlayer ?: throw IllegalStateException("Audio service failed to initialize.")
                val metadata = MediaMetadata.Builder()
                    .setTitle(doc.metadata.title)
                    .setSubtitle(section.title)
                    .setArtist(doc.metadata.author)
                    .build()

                suspend fun playServer(fallback: Boolean) {
                    if (fallback) state.first { it.isPlaying }
                    endLocal()
                    _state.update { it.copy(usingFallback = fallback) }
                    val key = AudioPrefetcher.SynthesisKey(
                        backendUrl = prefs.speechBackendUrl,
                        model = prefs.speechModel,
                        voice = prefs.voice,
                        lang = doc.metadata.language,
                        text = chunk.text
                    )
                    if (!fallback) prefetchUpcoming(targetSection, targetChunk)
                    val wavFile = prefetcher.getOrSynthesize(key)
                    if (generation != playGeneration) return
                    val mediaItem = MediaItem.Builder()
                        .setUri(Uri.fromFile(wavFile))
                        .setMediaMetadata(metadata)
                        .build()
                    applyCurrentSpeed()
                    player.setMediaItem(mediaItem)
                    player.prepare()
                    player.play()
                    _state.update { it.copy(isPlaying = true, isBuffering = false, errorMessage = null) }
                }

                if (stayOnServer) {
                    playServer(true)
                    return@launch
                }
                if (prefs.local) {
                    player.stop()
                    player.clearMediaItems()
                    // Focus failure must not cause a network request.
                    checkNotNull(transport).begin("$targetSection/$targetChunk", metadata)
                    applyCurrentSpeed()
                }
                routeNarration(prefs, local = { commit ->
                    val request = NarrationRequest(prefs, chunk.text, doc.metadata.language, prefs.speed)
                    localPlayback.play(request) {
                        commit()
                        transport?.markReady()
                        _state.update { it.copy(isBuffering = false) }
                    }
                    state.first { it.isPlaying }
                    if (generation == playGeneration) advanceToNextChunk()
                }, server = { fallback -> playServer(fallback) })
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (exc: Exception) {
                if (generation != playGeneration) return@launch
                endLocal()
                _state.update {
                    it.copy(
                        isPlaying = false,
                        isBuffering = false,
                        errorMessage = exc.message ?: "Speech synthesis failed."
                    )
                }
            }
        }
    }

    private fun advanceToNextChunk() {
        val doc = document ?: return
        val cur = _state.value
        val next = findNextPosition(doc, cur.sectionIndex, cur.chunkIndex)
        if (next == null) {
            libraryRepository.updatePosition(doc, cur.sectionIndex, cur.chunkIndex, sentenceFinished = true)
            stop()
            return
        }
        startSentence(next.first, next.second, continuing = true)
    }

    private fun prefetchUpcoming(sectionIndex: Int, chunkIndex: Int) {
        val doc = document ?: return
        val prefs = libraryRepository.getPreferences()
        if (prefs.local || prefs.speechBackendUrl.isBlank()) return

        var cursor = sectionIndex to chunkIndex
        repeat(2) {
            val next = findNextPosition(doc, cursor.first, cursor.second) ?: return
            val chunkText = doc.sections[next.first].chunks[next.second].text
            prefetcher.prefetch(
                AudioPrefetcher.SynthesisKey(
                    backendUrl = prefs.speechBackendUrl,
                    model = prefs.speechModel,
                    voice = prefs.voice,
                    lang = doc.metadata.language,
                    text = chunkText
                )
            )
            cursor = next
        }
    }

    private fun resolveFirstPlayable(doc: ParsedDocument, sectionIndex: Int, chunkIndex: Int): Pair<Int, Int>? {
        val startSection = sectionIndex.coerceIn(0, (doc.totalSections - 1).coerceAtLeast(0))
        val sec = doc.sections.getOrNull(startSection) ?: return null
        if (sec.chunks.isNotEmpty()) {
            return startSection to chunkIndex.coerceIn(0, sec.chunks.lastIndex)
        }
        return null
    }

    private fun findNextPosition(doc: ParsedDocument, sectionIndex: Int, chunkIndex: Int): Pair<Int, Int>? {
        val currentSec = doc.sections.getOrNull(sectionIndex) ?: return null
        if (chunkIndex + 1 < currentSec.chunks.size) {
            return sectionIndex to (chunkIndex + 1)
        }
        for (nextSecIdx in (sectionIndex + 1) until doc.totalSections) {
            if (doc.sections[nextSecIdx].chunks.isNotEmpty()) {
                return nextSecIdx to 0
            }
        }
        return null
    }

    private fun findPreviousPosition(doc: ParsedDocument, sectionIndex: Int, chunkIndex: Int): Pair<Int, Int>? {
        if (chunkIndex > 0) {
            return sectionIndex to (chunkIndex - 1)
        }
        for (prevSecIdx in (sectionIndex - 1) downTo 0) {
            val sec = doc.sections[prevSecIdx]
            if (sec.chunks.isNotEmpty()) {
                return prevSecIdx to sec.chunks.lastIndex
            }
        }
        return null
    }

    private suspend fun ensureServiceConnected() {
        if (attachedPlayer != null && mediaController != null) return
        if (mediaController != null || controllerFuture != null) {
            releaseControllerConnection()
        }

        val token = SessionToken(context, ComponentName(context, PlaybackService::class.java))
        val future = MediaController.Builder(context, token).buildAsync()
        controllerFuture = future

        val controller = suspendCancellableCoroutine<MediaController> { cont ->
            cont.invokeOnCancellation {
                if (controllerFuture === future) {
                    controllerFuture = null
                }
                runCatching { MediaController.releaseFuture(future) }
            }
            future.addListener(
                {
                    runCatching { future.get() }
                        .onSuccess { resolved ->
                            if (cont.isActive) {
                                cont.resume(resolved)
                            } else {
                                if (controllerFuture === future) {
                                    controllerFuture = null
                                }
                                runCatching { resolved.release() }
                            }
                        }
                        .onFailure { err ->
                            if (controllerFuture === future) {
                                controllerFuture = null
                            }
                            if (cont.isActive) {
                                cont.resumeWithException(err)
                            }
                        }
                },
                MoreExecutors.directExecutor()
            )
        }
        mediaController = controller
    }
}
