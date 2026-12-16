package com.phonon.reader.benchmark

import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.os.Trace
import android.util.Log
import android.view.MotionEvent
import android.view.WindowManager
import androidx.lifecycle.lifecycleScope
import com.phonon.reader.MainActivity
import com.phonon.reader.PhononReaderApp
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.playback.LocalAudioCppEngine
import com.phonon.reader.playback.NarrationRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicLong

/** Runs the release reader UI and the local engine, with PCM discarded before it reaches output. */
class ReaderBenchmarkActivity : MainActivity() {
    private var runId: String? = null
    private val audioFrames = AtomicLong()
    private var lastDrawnChunk: Int? = null
    private var touch: Touch? = null
    private var scrolling = false

    private data class Touch(val uptimeMs: Long, val chunk: Int, val audioFrames: Long)

    override fun onCreate(savedInstanceState: Bundle?) {
        runId = intent.getStringExtra("benchmarkRun")
        if (runId != null) {
            // Enter through the same intent handling path as text shared to the reader.
            intent.action = Intent.ACTION_SEND
            intent.type = "text/plain"
            intent.putExtra(Intent.EXTRA_SUBJECT, "Offline benchmark")
            intent.putExtra(Intent.EXTRA_TEXT, passages)
        }
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        runId?.let { id -> lifecycleScope.launch { runSynthesis(id) } }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (runId != null) {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    touch = lastDrawnChunk?.let { Touch(event.eventTime, it, audioFrames.get()) }
                }
                MotionEvent.ACTION_MOVE -> if (!scrolling) {
                    scrolling = true
                    touch = null
                    Trace.beginAsyncSection("Phonon scroll gesture", 0)
                    Trace.setCounter("Phonon synthesized PCM samples", audioFrames.get())
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (scrolling) {
                    Trace.setCounter("Phonon synthesized PCM samples", audioFrames.get())
                    Trace.endAsyncSection("Phonon scroll gesture", 0)
                    scrolling = false
                }
            }
        }
        return super.dispatchTouchEvent(event)
    }

    override val sentenceDrawObserver: ((Int) -> Unit) = observer@{ chunk ->
        lastDrawnChunk = chunk
        val input = touch ?: return@observer
        if (input.chunk == chunk) return@observer
        touch = null

        val id = checkNotNull(runId)
        // The annotated sentence has drawn. Wait for RenderThread to submit this frame.
        window.decorView.viewTreeObserver.registerFrameCommitCallback {
            val delayMs = SystemClock.uptimeMillis() - input.uptimeMs
            Log.i(TAG, "$id response $chunk $delayMs ${input.audioFrames} ${audioFrames.get()}")
        }
    }

    private suspend fun runSynthesis(id: String) {
        val prefs = ReaderPreferences(narrationProfile = NarrationProfile.BATTERY)
        val voices = (application as PhononReaderApp).localVoices
        val engine = LocalAudioCppEngine(voices)
        try {
            withContext(Dispatchers.IO) {
                if (!voices.installed(prefs.narrationProfile, prefs.localVoice)) {
                    val path = "models/gradium_phonon"
                    val directory = File(filesDir, path).apply { mkdirs() }
                    for (name in listOf("phonon-31m-en-q8_0.gguf", "default-voice.safetensors")) {
                        val temporary = File(directory, "$name.part")
                        assets.open("$path/$name").use { input ->
                            temporary.outputStream().use { input.copyTo(it) }
                        }
                        check(temporary.renameTo(File(directory, name))) { "Could not install benchmark asset $name" }
                    }
                }
            }
            engine.warm(prefs)
            val request = NarrationRequest(prefs, synthesisText, "en", 1f)
            var producingSpeech = false
            while (lifecycleScope.isActive) {
                engine.synthesize(request) { pcm, rate ->
                    check(rate == 24_000 && pcm.isNotEmpty() && pcm.size % 2 == 0)
                    audioFrames.addAndGet(pcm.size / 2L)
                    if (!producingSpeech && pcm.any { it != 0.toByte() }) {
                        producingSpeech = true
                        Log.i(TAG, "$id ready")
                    }
                }
                check(producingSpeech) { "The local engine emitted only silence" }
                Trace.setCounter("Phonon synthesized PCM samples", audioFrames.get())
                Log.i(TAG, "$id pcm ${SystemClock.uptimeMillis()} ${audioFrames.get()}")
            }
        } catch (error: Exception) {
            if (lifecycleScope.isActive) Log.e(TAG, "$id synthesis failed", error)
            throw error
        } finally {
            withContext(NonCancellable) { engine.release() }
        }
    }

    companion object {
        private const val TAG = "PhononBenchmark"
        private const val synthesisText =
            "Morning sunlight reached the old stone bridge. The first train crossed the river, " +
                "and the town slowly came to life. From the far bank, a cyclist watched the light " +
                "move across the windows of the houses, then continued along the path."

        private val passages = List(96) { index ->
            "On day ${index + 1}, the bell rang at sunrise. Travelers walked along the river. " +
                "They could see the stone bridges between the trees. The town was just waking up."
        }.joinToString("\n\n")
    }
}
