package com.phonon.reader.data

import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

internal data class VoiceFile(val path: String, val bytes: Long, val sha256: String)

class LocalVoices(private val filesDir: File) {
    private val client by lazy { OkHttpClient.Builder().readTimeout(60, TimeUnit.SECONDS).build() }

    companion object {
        private const val STUDIO = "audio-cpp/audio.cpp-gguf/resolve/d10b30545a7488e023baf7e34833c26a431734d7/PocketTTS-GGUF/english"
        private const val BATTERY = "gradium/phonon-31m-en-audiocpp/resolve/2431a0781d54814ea1ddb067849a8c6f24f4aaae"
        private val pocket = VoiceFile("pocket-tts-english-q8_0.gguf", 127867968, "3f71cf6a51f93c2f2e554e98970a3f49fb9a98d0c64bed5a815e65be3d2ff588")
        private val phonon = VoiceFile("phonon-31m-en-q8_0.gguf", 85204768, "0545ad0c500015477b4fbef004810d8d1ba6aca5ccc7cbcde1dc9c7ba9556b05")
        private val voices = mapOf(
            "alba" to VoiceFile("embeddings/alba.safetensors", 6194424, "69c32db63ca56843d994f81f343f62e0bf2d73f7e4c9bc73e44bb1110b1d8845"),
            "anna" to VoiceFile("embeddings/anna.safetensors", 7816440, "5ea82f78db006c9fd34e32ddd5aae82674b5b32646097977436458d00af80dfa"),
            "default" to VoiceFile("default-voice.safetensors", 256136, "f739e8c4c76ee7f92e7c94a82002748c8cd22e99582ac49f7b9b94cd63786e18")
        )
    }

    private fun folder(profile: NarrationProfile) = File(filesDir, "models/" + when (profile) {
        NarrationProfile.STUDIO -> "pocket_tts"
        NarrationProfile.BATTERY -> "gradium_phonon"
        else -> error("Choose a local model")
    })

    private fun assets(profile: NarrationProfile, voice: String): List<VoiceFile> {
        val studio = profile == NarrationProfile.STUDIO
        require(studio == (voice != "default") && voice in voices) { "Unknown local voice" }
        return listOf(if (studio) pocket else phonon, voices.getValue(voice))
    }

    fun installed(profile: NarrationProfile, voice: String): Boolean =
        assets(profile, voice).all { File(folder(profile), it.path).length() == it.bytes }

    fun resolve(prefs: ReaderPreferences): String {
        val dir = folder(prefs.narrationProfile)
        check(installed(prefs.narrationProfile, prefs.localVoice)) {
            "Download ${prefs.narrationProfile.label} in Voice settings first."
        }
        return (if (prefs.narrationProfile == NarrationProfile.STUDIO) File(dir, pocket.path) else dir).absolutePath
    }

    suspend fun install(profile: NarrationProfile, voice: String, progress: (Int) -> Unit) =
        withContext(Dispatchers.IO) {
            val files = assets(profile, voice)
            val total = files.sumOf { it.bytes }
            var done = 0L
            val base = if (profile == NarrationProfile.STUDIO) STUDIO else BATTERY
            for (asset in files) {
                val target = File(folder(profile), asset.path)
                if (target.length() != asset.bytes) {
                    val request = Request.Builder().url("https://huggingface.co/$base/${asset.path}").build()
                    client.newCall(request).execute().use { response ->
                        check(response.isSuccessful) { "Voice download failed (HTTP ${response.code})." }
                        saveVerified(asset, target, checkNotNull(response.body).byteStream()) {
                            progress(((done + it) * 100 / total).toInt())
                        }
                    }
                }
                done += asset.bytes
            }
            progress(100)
        }
}

internal suspend fun saveVerified(asset: VoiceFile, target: File, input: InputStream, progress: (Long) -> Unit) {
    val dir = checkNotNull(target.parentFile)
    dir.mkdirs()
    val part = File.createTempFile("model", ".part", dir)
    try {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(65536)
        var total = 0L
        part.outputStream().use { out ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buffer)
                if (n < 0) break
                total += n
                check(total <= asset.bytes) { "Unexpected model size" }
                digest.update(buffer, 0, n)
                out.write(buffer, 0, n)
                progress(total)
            }
        }
        val hash = digest.digest().joinToString("") { "%02x".format(it) }
        check(total == asset.bytes && hash == asset.sha256) { "Voice package verification failed." }
        currentCoroutineContext().ensureActive()
        check(part.renameTo(target)) { "Could not install voice package" }
    } finally {
        part.delete()
    }
}
