package com.phonon.reader.playback

import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.phonon.reader.data.LocalVoices
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test

/** No network, user text, library edits or audible samples. */
class LocalDeviceTest {
    @Test fun studioAlba() = verify(NarrationProfile.STUDIO, "alba")
    @Test fun studioAnna() = verify(NarrationProfile.STUDIO, "anna")
    @Test fun batterySaver() = verify(NarrationProfile.BATTERY, "default")

    @Test fun silentOutputStopsConsumingWhileGated() = runBlocking {
        withContext(LocalAudioCppEngine.worker) {
            NativeSpeech.openOutput()
            try {
                val silence = ByteArray(3840)
                NativeSpeech.gate(false)
                assertEquals(silence.size, NativeSpeech.write(silence, 0))
                delay(120)
                assertEquals(-1, NativeSpeech.drainCounter())
                NativeSpeech.gate(true)
                withTimeout(3000) { while (NativeSpeech.drainCounter() == -1) delay(2) }
                NativeSpeech.gate(false)
                NativeSpeech.pauseOutput(true)
                assertEquals(silence.size, NativeSpeech.write(silence, 0))
                assertEquals(-1, NativeSpeech.drainCounter())
                NativeSpeech.pauseOutput(false)
                NativeSpeech.gate(true)
                withTimeout(3000) { while (NativeSpeech.drainCounter() == -1) delay(2) }
            } finally {
                NativeSpeech.gate(false)
                NativeSpeech.closeOutput()
            }
        }
    }

    private fun verify(profile: NarrationProfile, voice: String) = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val voices = LocalVoices(context.filesDir)
        assumeTrue("Install $voice in Voice settings first", voices.installed(profile, voice))
        val engine = LocalAudioCppEngine(voices)
        val prefs = ReaderPreferences(narrationProfile = profile, studioVoice = voice)
        val request = NarrationRequest(prefs, "A new chapter begins.", "en", 1f)
        try {
            engine.warm(prefs)
            // Interrupt the first pull, then reuse the same native session.
            val interrupted = IllegalStateException("stop at first frame")
            val error = runCatching { engine.synthesize(request) { _, _ -> throw interrupted } }.exceptionOrNull()
            assertEquals(interrupted.message, error?.message)
            for (speed in listOf(1f, 1.5f, 0.75f)) {
                var chunks = 0
                var nonSilent = false
                val start = System.nanoTime()
                engine.synthesize(request.copy(speed = speed)) { pcm, rate ->
                    if (++chunks == 1) {
                        val ms = (System.nanoTime() - start) / 1_000_000.0
                        Log.i("PhononTest", "$voice at $speed first PCM in $ms ms")
                    }
                    assertEquals(24000, rate)
                    assertTrue(pcm.isNotEmpty() && pcm.size % 2 == 0)
                    nonSilent = nonSilent || pcm.any { it.toInt() != 0 }
                }
                assertTrue(chunks > 1 && nonSilent)
            }
        } finally {
            engine.release()
        }
    }
}
