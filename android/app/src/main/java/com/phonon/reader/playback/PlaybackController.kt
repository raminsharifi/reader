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
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

@Immutable
data class PlaybackState(
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    val sectionIndex: Int = 0,
    val chunkIndex: Int = 0,
    val errorMessage: String? = null
)

/**
 * Coordinates sentence-by-sentence narration with Media3 foreground service,
 * lookahead homelab prefetching, pitch-preserving speed control, and auto-advance.
 */
class PlaybackController(
    private val context: Context,
    private val libraryRepository: LibraryRepository,
    private val prefetcher: AudioPrefetcher
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _state = MutableStateFlow(PlaybackState())
    val state: StateFlow<PlaybackState> = _state.asStateFlow()

    private var document: ParsedDocument? = null
    private var attachedPlayer: Player? = null
    private var mediaController: MediaController? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var playJob: Job? = null
    private var playGeneration: Long = 0L

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState == Player.STATE_ENDED && _state.value.isPlaying) {
                advanceToNextChunk()
            }
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            // Keep UI synchronized if paused by audio focus loss or Bluetooth disconnect
            if (!isPlaying && !_state.value.isBuffering && attachedPlayer?.playbackState == Player.STATE_READY) {
                _state.update { it.copy(isPlaying = false) }
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    errorMessage = "Audio playback error: ${error.localizedMessage ?: error.errorCodeName}"
                )
            }
        }
    }

    fun attachPlayer(player: Player) {
        attachedPlayer?.removeListener(playerListener)
        attachedPlayer = player
        player.addListener(playerListener)
        val speed = libraryRepository.getPreferences().speed.coerceIn(0.5f, 2.0f)
        player.playbackParameters = PlaybackParameters(speed, 1.0f)
    }

    fun detachPlayer() {
        attachedPlayer?.removeListener(playerListener)
        attachedPlayer = null
    }

    fun bindDocument(doc: ParsedDocument, initialSectionIndex: Int, initialChunkIndex: Int) {
        stop()
        document = doc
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

    fun updateDocument(doc: ParsedDocument) {
        document = doc
    }

    fun setPosition(sectionIndex: Int, chunkIndex: Int, autoPlay: Boolean = false) {
        val doc = document ?: return
        val sIdx = sectionIndex.coerceIn(0, (doc.totalSections - 1).coerceAtLeast(0))
        val maxChunk = (doc.sections.getOrNull(sIdx)?.totalChunks?.minus(1) ?: 0).coerceAtLeast(0)
        val cIdx = chunkIndex.coerceIn(0, maxChunk)
        libraryRepository.updatePosition(doc.metadata.uriString, sIdx, cIdx)

        if (autoPlay || _state.value.isPlaying) {
            playFrom(sIdx, cIdx)
        } else {
            attachedPlayer?.stop()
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
        playGeneration++
        playJob?.cancel()
        attachedPlayer?.pause()
        _state.update { it.copy(isPlaying = false, isBuffering = false) }
    }

    fun unbindDocument() {
        stop()
        document = null
    }

    fun stop() {
        playGeneration++
        playJob?.cancel()
        prefetcher.cancelInflight()
        attachedPlayer?.stop()
        attachedPlayer?.clearMediaItems()
        _state.update { it.copy(isPlaying = false, isBuffering = false, errorMessage = null) }
    }

    fun release() {
        stop()
        document = null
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
        attachedPlayer?.playbackParameters = PlaybackParameters(speed, 1.0f)
    }

    fun clearError() {
        _state.update { it.copy(errorMessage = null) }
    }

    fun playFrom(sectionIndex: Int, chunkIndex: Int) {
        val doc = document ?: return
        val prefs = libraryRepository.getPreferences()
        if (prefs.speechBackendUrl.isBlank()) {
            _state.update {
                it.copy(
                    isPlaying = false,
                    isBuffering = false,
                    errorMessage = "Configure your Tailscale homelab speech server first."
                )
            }
            return
        }

        val resolved = resolveFirstPlayable(doc, sectionIndex, chunkIndex)
        if (resolved == null) {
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

        val generation = ++playGeneration
        playJob?.cancel()
        attachedPlayer?.pause()

        libraryRepository.updatePosition(doc.metadata.uriString, targetSection, targetChunk)
        _state.update {
            it.copy(
                isPlaying = true,
                isBuffering = true,
                sectionIndex = targetSection,
                chunkIndex = targetChunk,
                errorMessage = null
            )
        }

        playJob = scope.launch {
            try {
                ensureServiceConnected()
                val player = attachedPlayer ?: throw IllegalStateException("Audio service failed to initialize.")
                val key = AudioPrefetcher.SynthesisKey(
                    backendUrl = prefs.speechBackendUrl,
                    model = prefs.speechModel,
                    voice = prefs.voice,
                    lang = doc.metadata.language,
                    text = chunk.text
                )
                // Kick off lookahead prefetching for the next 2 sentences immediately
                prefetchUpcoming(targetSection, targetChunk)

                val wavFile = prefetcher.getOrSynthesize(key)
                if (generation != playGeneration) return@launch

                val metadata = MediaMetadata.Builder()
                    .setTitle(doc.metadata.title)
                    .setSubtitle(section.title)
                    .setArtist(doc.metadata.author)
                    .build()

                val mediaItem = MediaItem.Builder()
                    .setUri(Uri.fromFile(wavFile))
                    .setMediaMetadata(metadata)
                    .build()

                player.playbackParameters = PlaybackParameters(prefs.speed.coerceIn(0.5f, 2.0f), 1.0f)
                player.setMediaItem(mediaItem)
                player.prepare()
                player.play()
                _state.update { it.copy(isPlaying = true, isBuffering = false, errorMessage = null) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (exc: Exception) {
                if (generation != playGeneration) return@launch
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
            _state.update { it.copy(isPlaying = false, isBuffering = false) }
            return
        }
        playFrom(next.first, next.second)
    }

    private fun prefetchUpcoming(sectionIndex: Int, chunkIndex: Int) {
        val doc = document ?: return
        val prefs = libraryRepository.getPreferences()
        if (prefs.speechBackendUrl.isBlank()) return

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
                                cont.cancel(err)
                            }
                        }
                },
                MoreExecutors.directExecutor()
            )
        }
        mediaController = controller
    }
}
