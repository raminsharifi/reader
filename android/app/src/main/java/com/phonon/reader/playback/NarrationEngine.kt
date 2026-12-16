package com.phonon.reader.playback

import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

data class NarrationRequest(
    val settings: ReaderPreferences,
    val text: String,
    val language: String,
    val speed: Float
)

// PCM is little-endian signed 16-bit mono. A sentence may yield many chunks.
fun interface NarrationEngine {
    suspend fun synthesize(request: NarrationRequest, emit: suspend (ByteArray, Int) -> Unit)
}

// Never retry cancellation, a sink error, or a sentence that already reached the output.
internal suspend fun <T> routeNarration(
    prefs: ReaderPreferences,
    local: suspend (commit: () -> Unit) -> T,
    server: suspend (fallback: Boolean) -> T
): T {
    if (!prefs.local) return server(false)
    var started = false
    try {
        return local { started = true }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (failure: Exception) {
        currentCoroutineContext().ensureActive()
        if (started || !prefs.allowFallback) throw failure
        return server(true)
    }
}
