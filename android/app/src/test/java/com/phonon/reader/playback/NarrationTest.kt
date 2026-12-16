package com.phonon.reader.playback

import com.phonon.reader.data.LocalVoices
import com.phonon.reader.data.VoiceFile
import com.phonon.reader.data.WavExporter
import com.phonon.reader.data.saveVerified
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.RandomAccessFile

class NarrationTest {
    @get:Rule val tmp = TemporaryFolder()
    private val url = "https://studio.example.ts.net"
    private val local = ReaderPreferences(speechBackendUrl = url, narrationProfile = NarrationProfile.STUDIO)
    private val allowed = local.copy(fallbackServer = url)

    @Test fun oldLibraryDefaultsToRemoteAndLocalSettingsRoundTrip() {
        val legacy = Json.decodeFromString<ReaderPreferences>("""{"speechBackendUrl":"$url","voice":"v1"}""")
        assertFalse(legacy.local)
        assertTrue(legacy.canNarrate)
        val studio = legacy.copy(narrationProfile = NarrationProfile.STUDIO, studioVoice = "anna")
        val saved = Json.decodeFromString<ReaderPreferences>(Json.encodeToString(studio))
        assertEquals("anna", saved.localVoice)
        assertEquals("v1", saved.voice)
        assertTrue(saved.copy(speechBackendUrl = "").canNarrate)
        assertEquals("default", saved.copy(narrationProfile = NarrationProfile.BATTERY).localVoice)
    }

    @Test fun routingUsesOnlySelectedBackendUnlessExplicitlyAllowed() = runTest {
        val server = local.copy(narrationProfile = NarrationProfile.HOMELAB)
        assertEquals("remote", routeNarration(server, { error("local") }, { if (it) "fallback" else "remote" }))
        assertEquals("offline", routeNarration(allowed, { "offline" }, { error("network") }))
        assertEquals("fallback", routeNarration(allowed, { error("missing") }, { if (it) "fallback" else "remote" }))
        for (prefs in listOf(local, allowed.copy(speechBackendUrl = "https://other.example"))) {
            val failure = runCatching {
                routeNarration(prefs, { error("missing") }, { error("sent text") })
            }.exceptionOrNull()
            assertEquals("missing", failure?.message)
        }
    }

    @Test fun cancellationAndPartialSpeechNeverReplayOnServer() = runTest {
        val cancelled = CancellationException("Stop")
        val failure = runCatching {
            routeNarration(allowed, { throw cancelled }, { error("network") })
        }.exceptionOrNull()
        assertSame(cancelled, failure)
        val started = runCatching {
            routeNarration(allowed, { commit -> commit(); error("interrupted") }, { error("replayed") })
        }.exceptionOrNull()
        assertEquals("interrupted", started?.message)
    }

    @Test fun speakerAssetInstallRejectsCorruptionAndKeepsPreviousFile() = runTest {
        val target = File(tmp.root, "voice")
        val asset = VoiceFile("voice", 3, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        saveVerified(asset, target, "abc".byteInputStream()) {}
        for (bad in listOf("ab", "abd", "abcd")) {
            assertTrue(runCatching { saveVerified(asset, target, bad.byteInputStream()) {} }.isFailure)
            assertEquals("abc", target.readText())
            assertEquals(1, tmp.root.listFiles()!!.size)
        }
    }

    @Test fun resolvesOnlyCompletePackagesInsideFilesDir() {
        val library = LocalVoices(tmp.root)
        fun stub(path: String, size: Long): File {
            val file = File(tmp.root, "models/$path")
            file.parentFile!!.mkdirs()
            RandomAccessFile(file, "rw").use { it.setLength(size) }
            return file
        }
        val pocket = stub("pocket_tts/pocket-tts-english-q8_0.gguf", 127867968)
        assertThrows(IllegalStateException::class.java) { library.resolve(local) }
        stub("pocket_tts/embeddings/alba.safetensors", 6194424)
        assertEquals(pocket.absolutePath, library.resolve(local))
        assertThrows(IllegalArgumentException::class.java) { library.resolve(local.copy(studioVoice = "../anna")) }
        stub("gradium_phonon/phonon-31m-en-q8_0.gguf", 85204768)
        val voice = stub("gradium_phonon/default-voice.safetensors", 256136)
        assertEquals(voice.parent, library.resolve(local.copy(narrationProfile = NarrationProfile.BATTERY)))
    }

    @Test fun wavIsStreamedWithSinglePauseBetweenSentences() = runTest {
        val wav = tmp.newFile()
        val progress = mutableListOf<Int>()
        var commits = 0
        val engine = NarrationEngine { request, emit ->
            assertEquals(1.5f, request.speed)
            emit(byteArrayOf(1, 0), 24000)
            emit(byteArrayOf(2, 0), 24000)
        }
        RandomAccessFile(wav, "rw").use { file ->
            file.seek(44)
            WavExporter.writeSection(file, listOf("one", "two"), local.copy(speed = 1.5f),
                "en", engine, { commits++ }) { done, _ -> progress += done }
        }
        val parsed = WavExporter.parsePcm16Mono(wav.readBytes())
        assertEquals(24000, parsed.sampleRate)
        assertEquals(1, commits)
        assertEquals(listOf(1, 2), progress)
        assertArrayEquals(byteArrayOf(1, 0, 2, 0) + ByteArray(10560) + byteArrayOf(1, 0, 2, 0), parsed.pcm16Mono)
        assertEquals(44L + parsed.pcm16Mono.size, wav.length())
    }
}
