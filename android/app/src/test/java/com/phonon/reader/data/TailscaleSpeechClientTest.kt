package com.phonon.reader.data

import com.phonon.reader.model.SpeechEngineKind
import com.phonon.reader.model.SpeechModelConfig
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class TailscaleSpeechClientTest {

    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
    }

    @After
    fun tearDown() {
        server.shutdown()
    }

    private fun validWavBytes(): ByteArray {
        val pcmSize = 480
        val buf = ByteBuffer.allocate(44 + pcmSize).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray())
        buf.putInt(36 + pcmSize)
        buf.put("WAVE".toByteArray())
        buf.put("fmt ".toByteArray())
        buf.putInt(16)
        buf.putShort(1)
        buf.putShort(1)
        buf.putInt(24000)
        buf.putInt(48000)
        buf.putShort(2)
        buf.putShort(16)
        buf.put("data".toByteArray())
        buf.putInt(pcmSize)
        return buf.array()
    }

    @Test
    fun normalizesTailscaleUrlsAndMobileShorthand() {
        assertEquals(
            "https://homelab.tail1234.ts.net",
            TailscaleSpeechClient.normalizeBackend("https://homelab.tail1234.ts.net/")
        )
        assertEquals(
            "https://homelab.tail1234.ts.net",
            TailscaleSpeechClient.normalizeUserInput("homelab.tail1234.ts.net")
        )
        assertEquals(
            "http://100.64.1.5:8765",
            TailscaleSpeechClient.normalizeUserInput("100.64.1.5:8765/")
        )
    }

    @Test
    fun caramelServerListsInstalledModelAndUsesNativeRateWav() = runTest {
        val client = TailscaleSpeechClient(catalogProvider = { emptyMap() })
        val repo = "naklecha/caramel-2"
        val wav = validWavBytes()
        ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN).putInt(24, 48000).putInt(28, 96000)
        server.enqueue(MockResponse().setBody("""{"data":[{"id":"$repo","task":"tts","mode":"offline"}]}"""))
        server.enqueue(MockResponse().setBody("""{"backend":"metal","version":"caramel-2","ui_management":false}"""))
        server.enqueue(MockResponse().setResponseCode(404))
        server.enqueue(MockResponse().setBody(
            """{"repo":"$repo","engine":"mlx","device":"metal","voices":["caramel-2-female","caramel-2-male"]}"""
        ))
        server.enqueue(MockResponse().setBody(Buffer().write(wav)))
        val url = server.url("").toString().trimEnd('/')
        val item = client.listSpeechCatalog(url).single()
        assertTrue(item.installed)
        assertEquals("Caramel 2 · English (MLX)", item.name)
        assertEquals("Dec 2026", item.releaseDate)
        assertEquals(2280, item.sizeMb)
        val model = client.configureSpeech(url, item.id)
        assertEquals(SpeechEngineKind.FASTAPI, model.engine)
        assertEquals(listOf("caramel-2-female", "caramel-2-male"), model.voices)
        assertTrue(client.synthesizeWav(url, model, "Hello.", model.voices.last()).contentEquals(wav))
        repeat(4) { server.takeRequest() }
        val request = server.takeRequest()
        assertEquals("/api/speech/tts", request.path)
        assertTrue(request.body.readUtf8().contains("caramel-2-male"))
    }

    @Test
    fun configuresNativeAudioCppServerAndListsCatalog() = runTest {
        val wav = validWavBytes()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                return when {
                    path == "/api/speech/model" -> MockResponse().setResponseCode(404)
                    path == "/health" -> MockResponse().setBody(
                        """{"backend":"cuda","version":"0.9.8","ui_management":true}"""
                    )
                    path == "/v1/models" -> MockResponse().setBody(
                        """{"data":[{"id":"gradium_phonon_31m_en_q8_0","task":"tts","mode":"offline"}]}"""
                    )
                    path == "/v1/ui/models/package-sizes" -> MockResponse().setBody(
                        """{"data":[
                            {"id":"gradium_phonon_31m_en_q8_0","installed":true,"load_target":{"family":"gradium_phonon"}},
                            {"id":"chatterbox_q8_0","installed":false,"load_target":{"family":"chatterbox"}},
                            {"id":"whisper","installed":false,"load_target":{"family":"asr"}},
                            {"id":"empty_target","installed":false,"load_target":{}}
                        ]}"""
                    )
                    path == "/v1/audio/speech" -> MockResponse()
                        .setHeader("Content-Type", "audio/wav")
                        .setBody(Buffer().write(wav))
                    path.startsWith("/v1/audio/voices") -> MockResponse().setBody(
                        """{"voices":["Easton","Maya"]}"""
                    )
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }

        val client = TailscaleSpeechClient(
            catalogProvider = {
                mapOf(
                    "gradium_phonon_31m_en_q8_0" to "Gradium Phonon 31M EN Q8_0 GGUF",
                    "chatterbox_q8_0" to "Chatterbox Q8_0 GGUF",
                    "empty_target" to "Empty Target Should Not Appear"
                )
            }
        )
        val baseUrl = server.url("").toString().trimEnd('/')

        val catalog = client.listSpeechCatalog(baseUrl)
        assertEquals(2, catalog.size)
        // Downloaded (`installed == true`) models must appear FIRST, with pre-download run score & release date!
        assertEquals("Gradium Phonon 31M EN Q8_0 GGUF", catalog[0].name)
        assertEquals(true, catalog[0].installed)
        assertTrue(catalog[0].runScore >= 95)
        assertEquals("Nov 2025", catalog[0].releaseDate)
        assertEquals("Chatterbox Q8_0 GGUF", catalog[1].name)
        assertEquals(false, catalog[1].installed)
        assertTrue(catalog[1].runScore in 80..95)
        assertEquals("May 2025", catalog[1].releaseDate)

        val config = client.configureSpeech(baseUrl, "")
        assertEquals(SpeechEngineKind.AUDIO_CPP, config.engine)
        assertEquals("gradium_phonon_31m_en_q8_0", config.repo)
        assertEquals("cuda", config.device)
        assertEquals(listOf("default", "Easton", "Maya"), config.voices)
        assertTrue(config.managed)

        val audio = client.synthesizeWav(baseUrl, config, "Hello Galaxy S26 Ultra.", "Easton")
        assertEquals(wav.size, audio.size)
    }

    @Test
    fun reRegistersManagedModelAfterHomelabRestart() = runTest {
        val wav = validWavBytes()
        var registered = false

        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                return when {
                    path == "/v1/models" -> {
                        val data = if (registered) {
                            """[{"id":"gradium_phonon_31m_en_q8_0","task":"tts","mode":"offline"}]"""
                        } else "[]"
                        MockResponse().setBody("""{"data":$data}""")
                    }
                    path == "/v1/models/load" -> {
                        registered = true
                        MockResponse().setBody("""{"status":"loaded"}""")
                    }
                    path == "/v1/audio/speech" -> {
                        if (!registered) {
                            MockResponse().setResponseCode(404).setBody("""{"error":{"message":"model not loaded"}}""")
                        } else {
                            MockResponse().setBody(Buffer().write(wav))
                        }
                    }
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }

        val client = TailscaleSpeechClient(catalogProvider = { emptyMap() })
        val baseUrl = server.url("").toString().trimEnd('/')
        val config = SpeechModelConfig(
            repo = "gradium_phonon_31m_en_q8_0",
            engine = SpeechEngineKind.AUDIO_CPP,
            device = "cuda",
            managed = true
        )

        val result = client.synthesizeWav(baseUrl, config, "Recovered after restart.")
        assertTrue(registered)
        assertEquals(wav.size, result.size)
    }
}
