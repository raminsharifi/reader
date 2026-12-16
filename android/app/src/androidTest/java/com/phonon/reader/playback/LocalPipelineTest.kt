package com.phonon.reader.playback

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.util.Log
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.test.platform.app.InstrumentationRegistry
import com.phonon.reader.MainActivity
import com.phonon.reader.PhononReaderApp
import com.phonon.reader.data.WavExporter
import com.phonon.reader.model.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.concurrent.TimeUnit

class LocalPipelineTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as PhononReaderApp
    private val sentences = listOf("The sun rises over a quiet lake.", "A new day begins.", "The end.")

    @Test fun studioExport() = export(NarrationProfile.STUDIO)
    @Test fun batteryExport() = export(NarrationProfile.BATTERY)

    private fun export(profile: NarrationProfile) = runBlocking<Unit> {
        val prefs = ReaderPreferences(narrationProfile = profile, speed = 1.5f)
        assumeTrue(app.localVoices.installed(profile, prefs.localVoice))
        val file = File.createTempFile("offline", ".wav", app.cacheDir)
        try {
            val progress = mutableListOf<Int>()
            WavExporter.exportToUri(app, Uri.fromFile(file), sentences,
                NarrationEngine { _, _ -> error("Unexpected network fallback") },
                app.localVoices, prefs, "en") { done, _ -> progress.add(done) }
            assertEquals(listOf(1, 2, 3), progress)
            val pcm = WavExporter.parsePcm16Mono(file.readBytes())
            assertEquals(24000, pcm.sampleRate)
            assertEquals(file.length(), 44L + pcm.pcm16Mono.size)
            assertTrue(pcm.pcm16Mono.size > 48000 && pcm.pcm16Mono.any { it.toInt() != 0 })
            Log.i("PhononTest", "$profile WAV bytes ${file.length()}")
        } finally {
            file.delete()
        }
    }

    /** Generate at least one minute per model in memory, with no audio output. */
    @Test fun sustainedSynthesis() = runBlocking {
        assumeTrue(InstrumentationRegistry.getArguments().getString("sustained") == "true")
        val power = app.getSystemService(PowerManager::class.java)
        for (profile in listOf(NarrationProfile.STUDIO, NarrationProfile.BATTERY)) {
            val prefs = ReaderPreferences(narrationProfile = profile)
            assumeTrue(app.localVoices.installed(profile, prefs.localVoice))
            val engine = LocalAudioCppEngine(app.localVoices)
            try {
                engine.warm(prefs)
                val text = "Morning sunlight reached the old stone bridge. " +
                    "The first train crossed the river, and the town slowly came to life."
                val request = NarrationRequest(prefs, text, "en", 1f)
                var frames = 0L
                var count = 0
                var peakThermal = power.currentThermalStatus
                val start = System.nanoTime()
                withTimeout(90000) {
                    while (frames < 60 * 24000) {
                        check(peakThermal < PowerManager.THERMAL_STATUS_SEVERE)
                        engine.synthesize(request) { pcm, rate ->
                            assertEquals(24000, rate)
                            frames += pcm.size / 2
                        }
                        peakThermal = maxOf(peakThermal, power.currentThermalStatus)
                        count++
                    }
                }
                val seconds = (System.nanoTime() - start) / 1e9
                val audio = frames / 24000.0
                Log.i("PhononTest", "$profile $count runs: $audio s audio in $seconds s, " +
                    "RTF ${seconds / audio}, max observed thermal status $peakThermal")
                assertTrue("Speech must keep up with playback", seconds < audio)
            } finally {
                engine.release()
            }
        }
    }

    /** Explicit opt-in. This plays synthetic text at the device's existing media volume. */
    @Test fun mediaSessionAndSentenceProgress() = runBlocking {
        assumeTrue(InstrumentationRegistry.getArguments().getString("audible") == "true")
        val prefs = app.libraryRepository.getPreferences()
        assumeTrue(prefs.local && !prefs.allowFallback)
        assumeTrue(app.localVoices.installed(prefs.narrationProfile, prefs.localVoice))
        val controller = app.playbackController
        val doc = ParsedDocument(
            DocumentMetadata("test://offline/smoke", "Speech test", DocumentFormat.TEXT),
            listOf(DocumentSection(0, "Preview", chunks = sentences.mapIndexed { i, s -> SpeechChunk(i, s, 0) }))
        )
        val activity = instrumentation.startActivitySync(
            Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        suspend fun expect(label: String, predicate: (PlaybackState) -> Boolean) {
            val result = withTimeoutOrNull(6000) {
                controller.state.first { it.errorMessage != null || predicate(it) }
            }
            check(result != null && result.errorMessage == null && !result.usingFallback) {
                "$label failed: ${controller.state.value}"
            }
        }
        var remote: MediaController? = null
        try {
            withContext(Dispatchers.Main) { controller.bindDocument(doc, 0, 0) }
            // Wait for the queued warm-up to leave the serial worker.
            withContext(LocalAudioCppEngine.worker) { NativeSpeech.consumedFrames() }
            val start = System.nanoTime()
            withContext(Dispatchers.Main) { controller.playFrom(0, 0) }
            expect("play") { it.isPlaying && !it.isBuffering }
            withTimeout(2000) { while (NativeSpeech.consumedFrames() == 0) delay(1) }
            Log.i("PhononTest", "Play to first Oboe consumption ${(System.nanoTime() - start) / 1e6} ms")
            val future = withContext(Dispatchers.Main) {
                MediaController.Builder(app, SessionToken(app, ComponentName(app, PlaybackService::class.java))).buildAsync()
            }
            val media = future.get(5, TimeUnit.SECONDS)
            remote = media
            withContext(Dispatchers.Main) { media.pause() }
            expect("pause") { !it.isPlaying && it.chunkIndex == 0 }
            delay(100)
            val paused = NativeSpeech.consumedFrames()
            delay(160)
            assertEquals(paused, NativeSpeech.consumedFrames())
            withContext(Dispatchers.Main) { media.play() }
            expect("resume") { it.isPlaying && !it.isBuffering }
            withContext(Dispatchers.Main) { media.seekToNext() }
            expect("next") { it.chunkIndex == 1 && it.isPlaying && !it.isBuffering }
            withContext(Dispatchers.Main) { media.seekToPrevious() }
            expect("previous") { it.chunkIndex == 0 && it.isPlaying && !it.isBuffering }
            withContext(Dispatchers.Main) { activity.moveTaskToBack(true) }
            expect("advance in background") { it.chunkIndex == 1 && it.isPlaying && !it.isBuffering }
            withContext(Dispatchers.Main) { media.stop() }
            expect("stop") { !it.isPlaying && !it.isBuffering }
            delay(250)
            assertEquals(0, NativeSpeech.consumedFrames())
        } finally {
            withContext(Dispatchers.Main) {
                remote?.release()
                controller.unbindDocument()
                activity.finish()
            }
        }
    }
}
