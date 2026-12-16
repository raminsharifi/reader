package com.phonon.reader.data

import android.content.Context
import android.net.Uri
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.playback.LocalAudioCppEngine
import com.phonon.reader.playback.NarrationEngine
import com.phonon.reader.playback.NarrationRequest
import com.phonon.reader.playback.routeNarration
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/**
 * Exports an entire chapter or PDF page to a single concatenated 16-bit PCM WAV file
 * without retaining a whole chapter in RAM or mixing voices on failure.
 */
object WavExporter {

    internal data class PcmWav(
        val sampleRate: Int,
        val channels: Int,
        val pcm16Mono: ByteArray
    )

    suspend fun exportToUri(
        context: Context,
        outputUri: Uri,
        texts: List<String>,
        speechClient: NarrationEngine,
        voices: LocalVoices,
        prefs: ReaderPreferences,
        lang: String,
        onProgress: (done: Int, total: Int) -> Unit
    ) = withContext(Dispatchers.IO) {
        require(texts.isNotEmpty()) { "There is no text to export." }
        val file = File.createTempFile("narration", ".wav", context.cacheDir)
        try {
            RandomAccessFile(file, "rw").use { out ->
                out.seek(44)
                routeNarration(prefs, local = { commit ->
                    val engine = LocalAudioCppEngine.forExport(voices)
                    try {
                        writeSection(out, texts, prefs, lang, engine, commit, onProgress)
                    } finally {
                        withContext(NonCancellable) { engine.release() }
                    }
                }, server = {
                    writeSection(out, texts, prefs, lang, speechClient, {}, onProgress)
                })
            }
            currentCoroutineContext().ensureActive()
            context.contentResolver.openOutputStream(outputUri, "wt")?.use { dest ->
                file.inputStream().use { input ->
                    val bytes = ByteArray(65536)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val size = input.read(bytes)
                        if (size < 0) break
                        dest.write(bytes, 0, size)
                    }
                }
            } ?: error("Could not open destination file for WAV export.")
        } finally {
            file.delete()
        }
    }

    internal suspend fun writeSection(
        out: RandomAccessFile, texts: List<String>, prefs: ReaderPreferences, lang: String,
        engine: NarrationEngine, commit: () -> Unit, onProgress: (Int, Int) -> Unit
    ) {
        var rate = 0
        texts.forEachIndexed { index, text ->
            currentCoroutineContext().ensureActive()
            var first = true
            engine.synthesize(NarrationRequest(prefs, text, lang, prefs.speed)) { pcm, hz ->
                currentCoroutineContext().ensureActive()
                require(hz in 8000..192000 && pcm.isNotEmpty() && pcm.size % 2 == 0)
                if (rate == 0) {
                    commit()
                    rate = hz
                }
                if (first && index > 0) out.write(ByteArray((rate * 0.22).roundToInt() * 2))
                first = false
                out.write(if (hz == rate) pcm else resamplePcm16Mono(pcm, hz, rate))
                check(out.filePointer <= Int.MAX_VALUE) { "Section too large for WAV export." }
            }
            check(!first) { "Sentence produced no audio." }
            onProgress(index + 1, texts.size)
        }
        val size = out.filePointer - 44
        out.seek(0)
        out.write(buildWavHeader(size.toInt(), rate, 1))
    }

    internal fun parsePcm16Mono(wav: ByteArray): PcmWav {
        val buf = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN)
        var offset = 12
        var sampleRate = 24_000
        var channels = 1
        var bitsPerSample = 16
        var dataOffset = -1
        var dataSize = 0

        while (offset + 8 <= wav.size) {
            val chunkId = String(wav, offset, 4, Charsets.US_ASCII)
            val chunkSize = buf.getInt(offset + 4)
            val payloadStart = offset + 8
            if (chunkSize < 0 || (chunkId != "data" && chunkSize > wav.size - payloadStart)) {
                throw SpeechClientException("Malformed WAV chunk.")
            }
            if (chunkId == "fmt " && payloadStart + 16 <= wav.size) {
                channels = buf.getShort(payloadStart + 2).toInt()
                sampleRate = buf.getInt(payloadStart + 4)
                bitsPerSample = buf.getShort(payloadStart + 14).toInt()
            } else if (chunkId == "data") {
                dataOffset = payloadStart
                dataSize = chunkSize.coerceAtMost(wav.size - payloadStart)
                break
            }
            offset = payloadStart + chunkSize + (chunkSize and 1)
        }

        if (dataOffset < 0 || dataSize <= 0 || bitsPerSample != 16 || channels < 1 || sampleRate !in 8000..192000) {
            throw SpeechClientException("Unsupported WAV format received from server.")
        }

        if (channels == 1) {
            return PcmWav(sampleRate, 1, wav.copyOfRange(dataOffset, dataOffset + dataSize))
        }

        // Downmix multi-channel PCM16 to mono
        val frameCount = dataSize / (2 * channels)
        val mono = ByteArray(frameCount * 2)
        val monoBuf = ByteBuffer.wrap(mono).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until frameCount) {
            var sum = 0
            for (ch in 0 until channels) {
                sum += buf.getShort(dataOffset + (i * channels + ch) * 2).toInt()
            }
            monoBuf.putShort(i * 2, (sum / channels).coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort())
        }
        return PcmWav(sampleRate, 1, mono)
    }

    private fun resamplePcm16Mono(pcm: ByteArray, fromRate: Int, toRate: Int): ByteArray {
        val inCount = pcm.size / 2
        if (inCount <= 1) return pcm
        val outCount = ((inCount.toLong() * toRate) / fromRate).toInt().coerceAtLeast(1)
        val inBuf = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN)
        val out = ByteArray(outCount * 2)
        val outBuf = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
        val ratio = (inCount - 1).toDouble() / (outCount - 1).coerceAtLeast(1).toDouble()
        for (i in 0 until outCount) {
            val pos = i * ratio
            val idx = pos.toInt().coerceIn(0, inCount - 2)
            val frac = pos - idx
            val s0 = inBuf.getShort(idx * 2).toInt()
            val s1 = inBuf.getShort((idx + 1) * 2).toInt()
            val sample = (s0 + (s1 - s0) * frac).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            outBuf.putShort(i * 2, sample.toShort())
        }
        return out
    }

    private fun buildWavHeader(pcmDataSize: Int, sampleRate: Int, channels: Int): ByteArray {
        val byteRate = sampleRate * channels * 2
        val blockAlign = (channels * 2).toShort()
        val buf = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(36 + pcmDataSize)
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        buf.put("fmt ".toByteArray(Charsets.US_ASCII))
        buf.putInt(16) // PCM chunk size
        buf.putShort(1) // PCM audio format
        buf.putShort(channels.toShort())
        buf.putInt(sampleRate)
        buf.putInt(byteRate)
        buf.putShort(blockAlign)
        buf.putShort(16) // bits per sample
        buf.put("data".toByteArray(Charsets.US_ASCII))
        buf.putInt(pcmDataSize)
        return buf.array()
    }
}
