package com.phonon.reader.playback

import androidx.annotation.Keep
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import com.phonon.reader.data.LocalVoices
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

@Keep
internal object NativeSpeech {
    init { System.loadLibrary("phonon_audio") }
    external fun create(path: ByteArray, studio: Boolean, voice: ByteArray): Long
    external fun destroy(session: Long)
    external fun start(session: Long, utf8: ByteArray)
    external fun next(session: Long): ByteArray?
    external fun reset(session: Long)
    external fun prepareOutput()
    external fun discardOutput()
    external fun openOutput()
    external fun closeOutput()
    external fun pauseOutput(paused: Boolean)
    external fun gate(enabled: Boolean)
    external fun write(pcm: ByteArray, offset: Int): Int
    external fun consumedFrames(): Int
    external fun drainCounter(): Int
}

private const val RATE = 24000

// The engine owns one model at a time. Playback and file export have independent
// sessions, so a paused book cannot strand an export or reset its voice state.
class LocalAudioCppEngine private constructor(
    private val voices: LocalVoices,
    private val dispatcher: CoroutineDispatcher
) : NarrationEngine {
    constructor(voices: LocalVoices) : this(voices, worker)

    companion object {
        internal val worker = Executors.newSingleThreadExecutor { task ->
            Thread(task, "Phonon inference")
        }.asCoroutineDispatcher()

        // Loading an export model or writing a chapter must not block the
        // playback worker while its 171 ms ring drains.
        private val exportWorker = Executors.newSingleThreadExecutor { task ->
            Thread(task, "Phonon WAV").apply { priority = Thread.MIN_PRIORITY }
        }.asCoroutineDispatcher()

        internal fun forExport(voices: LocalVoices) = LocalAudioCppEngine(voices, exportWorker)
    }

    private val lock = Mutex()
    private var handle = 0L
    private var active: Pair<String, String>? = null

    private fun releaseSession() {
        if (handle != 0L) NativeSpeech.destroy(handle)
        handle = 0
        active = null
    }

    suspend fun release() = withContext(dispatcher) { lock.withLock { releaseSession() } }

    private fun load(prefs: ReaderPreferences): Boolean {
        val key = voices.resolve(prefs) to prefs.localVoice
        if (key == active) return false
        releaseSession()
        try {
            handle = NativeSpeech.create(key.first.encodeToByteArray(),
                prefs.narrationProfile == NarrationProfile.STUDIO, key.second.encodeToByteArray())
        } catch (error: LinkageError) {
            throw IllegalStateException("Local narration is unavailable on this device.", error)
        }
        active = key
        return true
    }

    suspend fun warm(prefs: ReaderPreferences) = withContext(dispatcher) {
        lock.withLock {
            if (!load(prefs)) return@withLock
            try {
                ensureActive()
                NativeSpeech.start(handle, "Ready.".encodeToByteArray())
                checkNotNull(NativeSpeech.next(handle)) { "Voice warm-up returned no audio" }
                NativeSpeech.reset(handle)
            } catch (e: Exception) {
                releaseSession()
                throw e
            }
        }
    }

    override suspend fun synthesize(request: NarrationRequest, emit: suspend (ByteArray, Int) -> Unit) =
        generate(request, { request.speed }, emit)

    internal suspend fun generate(
        request: NarrationRequest,
        speed: () -> Float,
        emit: suspend (ByteArray, Int) -> Unit
    ) = withContext(dispatcher) {
        lock.withLock {
            load(request.settings)
            ensureActive()
            val stretch = SpeechSpeed { emit(it, RATE) }
            var produced = false
            try {
                NativeSpeech.start(handle, request.text.encodeToByteArray())
                while (true) {
                    ensureActive()
                    val pcm = NativeSpeech.next(handle) ?: break
                    ensureActive()
                    produced = true
                    stretch.push(pcm, speed())
                    yield()
                }
                check(produced) { "Local voice produced no audio." }
                stretch.finish()
            } finally {
                // Cancellation is observed between native frames. Never destroy a
                // handle on the UI thread while audio.cpp is executing a graph.
                try { NativeSpeech.reset(handle) } catch (_: Exception) { releaseSession() }
            }
        }
    }
}

// Media3 Sonic preserves pitch. Drain before a speed change to retain buffered phonemes.
@OptIn(UnstableApi::class)
internal class SpeechSpeed(private val emit: suspend (ByteArray) -> Unit) {
    private var current = 1f
    private var sonic: SonicAudioProcessor? = null

    suspend fun push(bytes: ByteArray, value: Float) {
        val speed = value.coerceIn(0.5f, 2f)
        if (speed != current) {
            finish()
            current = speed
            if (speed != 1f) {
                sonic = SonicAudioProcessor().apply {
                    setSpeed(speed)
                    configure(AudioProcessor.AudioFormat(RATE, 1, C.ENCODING_PCM_16BIT))
                    flush()
                }
            }
        }
        val processor = sonic ?: return emit(bytes)
        val input = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder())
        input.put(bytes).flip()
        processor.queueInput(input)
        drain(processor)
    }

    private suspend fun drain(processor: SonicAudioProcessor) {
        val buffer = processor.output
        if (buffer.hasRemaining()) emit(ByteArray(buffer.remaining()).also { buffer.get(it) })
    }

    suspend fun finish() {
        val processor = sonic ?: return
        processor.queueEndOfStream()
        drain(processor)
        processor.reset()
        sonic = null
    }
}

// Main-thread transport controls only touch the gate and volatile flags.
// All stream lifecycle calls and writes run on the same worker as inference.
internal class LocalPlayback(private val engine: LocalAudioCppEngine) {
    @Volatile var speed = 1f
    private val paused = MutableStateFlow(false)
    private var audible = false
    private val outputScope = CoroutineScope(SupervisorJob() + LocalAudioCppEngine.worker)

    suspend fun warm(prefs: ReaderPreferences) = withContext(LocalAudioCppEngine.worker) {
        engine.warm(prefs)
        ensureActive()
        NativeSpeech.prepareOutput()
        opened = true
    }

    fun setPaused(value: Boolean) {
        if (paused.value == value) return
        if (audible) NativeSpeech.gate(!value)
        outputScope.launch { if (opened) NativeSpeech.pauseOutput(value) }
        paused.value = value
    }

    fun stop(reuseStream: Boolean = false) {
        if (audible) NativeSpeech.gate(false)
        audible = false
        paused.value = false
        outputScope.launch {
            // The server-only path never needs to load a JNI library.
            if (opened) {
                if (reuseStream) {
                    NativeSpeech.discardOutput()
                } else {
                    NativeSpeech.closeOutput()
                    opened = false
                }
            }
        }
    }

    private var opened = false // worker only

    suspend fun play(request: NarrationRequest, started: () -> Unit) =
        withContext(LocalAudioCppEngine.worker) {
            var first = true
            engine.generate(request, { speed }) { pcm, _ ->
                ensureActive()
                if (first) {
                    paused.first { !it }
                    NativeSpeech.openOutput()
                    opened = true
                }
                var offset = 0
                var stalled = 0
                while (offset < pcm.size) {
                    currentCoroutineContext().ensureActive()
                    if (paused.value) paused.first { !it }
                    val written = NativeSpeech.write(pcm, offset)
                    if (written == 0) {
                        check(++stalled < 500) { "Audio output stalled. Check your audio device." }
                        delay(2)
                        continue
                    }
                    offset += written
                    stalled = 0
                    if (first) {
                        withContext(Dispatchers.Main.immediate) {
                            ensureActive()
                            started()
                            audible = true
                            NativeSpeech.gate(!paused.value)
                        }
                        first = false
                    }
                }
            }
            check(!first) { "No playable speech frames." }
            // Wait until the callback consumes the last frame before advancing
            // the chapter cursor. Keep the stream open across sentence boundaries.
            var ticks = 0
            var drainedAt: Int? = null
            while (true) {
                if (paused.value) paused.first { !it }
                val count = NativeSpeech.drainCounter()
                if (count != -1) {
                    if (drainedAt == null) drainedAt = count
                    if (count - drainedAt >= 2) break
                }
                check(++ticks < 500) { "Audio device disconnected." }
                delay(2)
            }
            withContext(Dispatchers.Main.immediate) {
                ensureActive()
                NativeSpeech.gate(false)
                audible = false
            }
        }
}
