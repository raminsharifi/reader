package com.phonon.reader.data

import android.content.Context
import android.net.Uri
import com.phonon.reader.model.SpeechModelConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/**
 * Exports an entire chapter or PDF page to a single concatenated 16-bit PCM WAV file
 * synthesized by the homelab speech server over Tailscale.
 */
object WavExporter {

    private data class PcmWav(
        val sampleRate: Int,
        val channels: Int,
        val pcm16Mono: ByteArray
    )

    suspend fun exportToUri(
        context: Context,
        outputUri: Uri,
        texts: List<String>,
        speechClient: TailscaleSpeechClient,
        backendUrl: String,
        model: SpeechModelConfig,
        voice: String,
        lang: String,
        speed: Float,
        onProgress: (done: Int, total: Int) -> Unit
    ) = withContext(Dispatchers.IO) {
        require(texts.isNotEmpty()) { "There is no text to export." }

        val pcmBuffer = ByteArrayOutputStream()
        var targetSampleRate = 24_000

        texts.forEachIndexed { index, text ->
            val wavBytes = speechClient.synthesizeWav(
                backendUrl = backendUrl,
                model = model,
                text = text,
                voice = voice,
                lang = lang,
                speed = speed
            )
            val decoded = parsePcm16Mono(wavBytes)
            if (index == 0) {
                targetSampleRate = decoded.sampleRate
            } else {
                // 220ms pause between sentences (matching desktop worker.py)
                val silenceSamples = (targetSampleRate * 0.22).roundToInt()
                pcmBuffer.write(ByteArray(silenceSamples * 2))
            }
            val normalizedPcm = if (decoded.sampleRate == targetSampleRate) {
                decoded.pcm16Mono
            } else {
                resamplePcm16Mono(decoded.pcm16Mono, decoded.sampleRate, targetSampleRate)
            }
            pcmBuffer.write(normalizedPcm)
            onProgress(index + 1, texts.size)
        }

        val allPcm = pcmBuffer.toByteArray()
        val header = buildWavHeader(pcmDataSize = allPcm.size, sampleRate = targetSampleRate, channels = 1)
        context.contentResolver.openOutputStream(outputUri)?.use { out ->
            out.write(header)
            out.write(allPcm)
            out.flush()
        } ?: throw IllegalStateException("Could not open destination file for WAV export.")
    }

    private fun parsePcm16Mono(wav: ByteArray): PcmWav {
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

        if (dataOffset < 0 || dataSize <= 0 || bitsPerSample != 16 || channels < 1) {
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
