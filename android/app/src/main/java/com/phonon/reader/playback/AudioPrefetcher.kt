package com.phonon.reader.playback

import android.content.Context
import com.phonon.reader.data.TailscaleSpeechClient
import com.phonon.reader.model.SpeechModelConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * Lookahead TTS prefetcher & rolling WAV disk cache.
 * Synthesizes the current and upcoming sentences on the homelab server over Tailscale
 * so sentence transitions are gapless on the phone.
 */
class AudioPrefetcher(
    context: Context,
    private val speechClient: TailscaleSpeechClient
) {
    private val cacheDir = File(context.cacheDir, "tts_chunks").apply { mkdirs() }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // Keep at most 2 concurrent synthesis requests so we don't overload a single GPU worker
    private val concurrencyGate = Semaphore(permits = 2)
    private val inflight = ConcurrentHashMap<String, Deferred<File>>()
    private var epoch = 0L
    private val maxCachedFiles = 48

    data class SynthesisKey(
        val backendUrl: String,
        val model: SpeechModelConfig,
        val voice: String,
        val lang: String,
        val text: String
    ) {
        fun cacheId(): String {
            val raw = "$backendUrl|${model.engine}|${model.repo}|${model.revision}|$voice|$lang|$text"
            val digest = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
            return digest.take(16).joinToString("") { "%02x".format(it) }
        }
    }

    suspend fun getOrSynthesize(key: SynthesisKey): File = withContext(Dispatchers.IO) {
        val id = key.cacheId()
        val cached = File(cacheDir, "$id.wav")
        if (cached.exists() && cached.length() >= 44L) {
            runCatching { cached.setLastModified(System.currentTimeMillis()) }
            return@withContext cached
        }
        val deferred = synchronized(this@AudioPrefetcher) {
            ensureActive()
            getOrStartJob(id, key, cached)
        }
        deferred.await()
    }

    @Synchronized
    fun prefetch(key: SynthesisKey) {
        val scheduled = epoch
        scope.launch {
            val id = key.cacheId()
            val cached = File(cacheDir, "$id.wav")
            if (cached.exists() && cached.length() >= 44L) return@launch
            synchronized(this@AudioPrefetcher) {
                if (scheduled == epoch) getOrStartJob(id, key, cached)
            }
        }
    }

    @Synchronized
    fun cancelInflight() {
        epoch++
        val jobs = inflight.values.toList()
        inflight.clear()
        for (job in jobs) {
            job.cancel()
        }
    }

    fun clearDiskCache() {
        cancelInflight()
        scope.launch {
            cacheDir.listFiles()?.forEach { runCatching { it.delete() } }
        }
    }

    @Synchronized
    private fun getOrStartJob(id: String, key: SynthesisKey, targetFile: File): Deferred<File> {
        inflight[id]?.let { existing ->
            if (!existing.isCancelled) return existing
        }
        val created = scope.async(start = CoroutineStart.LAZY) {
            concurrencyGate.withPermit {
                if (targetFile.exists() && targetFile.length() >= 44) {
                    return@withPermit targetFile
                }
                // Speed is applied natively on Android with pitch-preserving Media3 PlaybackParameters
                ensureActive()
                val wavBytes = speechClient.synthesizeWav(
                    backendUrl = key.backendUrl,
                    model = key.model,
                    text = key.text,
                    voice = key.voice,
                    lang = key.lang,
                    speed = 1.0f
                )
                val tmp = File.createTempFile("tts_", ".part", cacheDir)
                try {
                    tmp.writeBytes(wavBytes)
                    check(tmp.renameTo(targetFile)) { "Could not save audio" }
                } finally {
                    tmp.delete()
                }
                trimCacheIfNeeded()
                targetFile
            }
        }
        inflight[id] = created
        created.invokeOnCompletion { inflight.remove(id, created) }
        created.start()
        return created
    }

    private fun trimCacheIfNeeded() {
        val files = cacheDir.listFiles { f -> f.isFile && f.name.endsWith(".wav") } ?: return
        if (files.size <= maxCachedFiles) return
        files.sortedBy { it.lastModified() }
            .take(files.size - maxCachedFiles)
            .forEach { it.delete() }
    }
}
