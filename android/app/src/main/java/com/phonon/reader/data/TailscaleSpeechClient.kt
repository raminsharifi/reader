package com.phonon.reader.data

import com.phonon.reader.playback.NarrationEngine
import com.phonon.reader.playback.NarrationRequest
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.ModelInstallProgress
import com.phonon.reader.model.ServerHealth
import com.phonon.reader.model.SpeechEngineKind
import com.phonon.reader.model.SpeechModelConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit

class SpeechClientException(message: String, cause: Throwable? = null) : Exception(message, cause)

/**
 * HTTP client for the homelab speech server over Tailscale.
 *
 * Supports both:
 * 1. Native `audio.cpp` v0.9.8 server (`./start-speech-server.sh` + `tailscale serve`)
 *    including on-demand GGUF model downloads, dynamic re-registration after restarts, and voice discovery.
 * 2. FastAPI Python speech server (`backend/app/speech_server.py`) fallback.
 */
class TailscaleSpeechClient(
    private val catalogProvider: () -> Map<String, String>,
    baseClient: OkHttpClient? = null
) : NarrationEngine {
    override suspend fun synthesize(request: NarrationRequest, emit: suspend (ByteArray, Int) -> Unit) {
        val prefs = request.settings
        val wav = synthesizeWav(prefs.speechBackendUrl, prefs.speechModel, request.text,
            prefs.voice, request.language, request.speed)
        val pcm = WavExporter.parsePcm16Mono(wav)
        emit(pcm.pcm16Mono, pcm.sampleRate)
    }

    companion object {
        const val DEFAULT_PACKAGE = "gradium_phonon_31m_en_q8_0"
        private val ACTIVE_INSTALL_STATES = setOf("queued", "running", "cancelling")
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        fun fromContext(context: Context): TailscaleSpeechClient {
            val lazyCatalog = lazy {
                val raw = context.assets.open("audio_cpp_catalog.json").bufferedReader().use { it.readText() }
                Json.decodeFromString<Map<String, String>>(raw)
            }
            return TailscaleSpeechClient(catalogProvider = { lazyCatalog.value })
        }

        /**
         * Normalizes and validates a Tailscale or LAN speech backend URL.
         * Accepts e.g. `https://homelab.tailnet.ts.net` or `http://100.64.0.10:8765`.
         */
        fun normalizeBackend(rawValue: String): String {
            val value = rawValue.trim()
            if (value.isEmpty()) return ""
            if (value.any { it.isWhitespace() }) {
                throw IllegalArgumentException("Enter a backend URL such as https://homelab.tailnet.ts.net.")
            }
            val parsed = try {
                URI(value)
            } catch (exc: Exception) {
                throw IllegalArgumentException("Enter an HTTP or HTTPS speech backend URL.", exc)
            }
            val scheme = parsed.scheme?.lowercase()
            if (scheme !in setOf("http", "https") ||
                parsed.host.isNullOrBlank() ||
                parsed.userInfo != null ||
                parsed.query != null ||
                parsed.fragment != null
            ) {
                throw IllegalArgumentException("Enter a backend URL such as https://homelab.tailnet.ts.net.")
            }
            val httpUrl = value.toHttpUrlOrNull()
                ?: throw IllegalArgumentException("Enter a valid HTTP or HTTPS speech backend URL.")
            return httpUrl.toString().trimEnd('/')
        }

        /**
         * Convenience helper for mobile keyboards: adds `https://` for `.ts.net` domains
         * or `http://` for raw Tailscale `100.x.y.z` / IPv4 addresses if scheme was omitted.
         */
        fun normalizeUserInput(rawValue: String): String {
            val trimmed = rawValue.trim()
            if (trimmed.isEmpty()) return ""
            val withScheme = if ("://" in trimmed) {
                trimmed
            } else if (trimmed.startsWith("100.") || trimmed.first().isDigit() || trimmed.startsWith("localhost")) {
                "http://$trimmed"
            } else {
                "https://$trimmed"
            }
            return normalizeBackend(withScheme)
        }

        @Suppress("DEPRECATION")
        fun isVpnActive(context: Context): Boolean {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
            val activeCaps = cm.activeNetwork?.let { cm.getNetworkCapabilities(it) }
            if (activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) return true
            // Split-tunnel VPNs like Tailscale (routing only 100.64.0.0/10) are not the default activeNetwork
            return cm.allNetworks.any { network ->
                cm.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            }
        }
    }

    private val json = Json { ignoreUnknownKeys = true }

    private val shortClient: OkHttpClient = (baseClient ?: OkHttpClient.Builder().build())
        .newBuilder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(25, TimeUnit.SECONDS)
        .followRedirects(false)
        .build()

    private val synthesisClient: OkHttpClient = shortClient.newBuilder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(180, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .build()

    private val longModelClient: OkHttpClient = shortClient.newBuilder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(1800, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .build()

    suspend fun checkHealth(backendUrl: String): ServerHealth = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        if (backend.isEmpty()) throw SpeechClientException("Enter your Tailscale speech server URL first.")

        val healthResp = executeGet(backend, "/health")
        if (healthResp.isSuccessful) {
            val obj = parseJsonObject(healthResp)
            val computeBackend = obj["backend"].asStringOrNull().orEmpty()
            if (computeBackend.isNotEmpty()) {
                return@withContext ServerHealth(
                    backend = computeBackend,
                    version = obj["version"].asStringOrNull().orEmpty(),
                    uiManagement = obj["ui_management"].asBooleanOrNull() == true
                )
            }
        } else {
            healthResp.close()
        }

        // Fallback check for FastAPI speech_server.py
        val statusResp = executeGet(backend, "/api/speech/status")
        val statusObj = parseJsonObject(statusResp)
        val device = statusObj["requested_device"].asStringOrNull().orEmpty().ifEmpty { "python" }
        ServerHealth(
            backend = device,
            version = "fastapi",
            uiManagement = false
        )
    }

    suspend fun listSpeechModels(backendUrl: String): List<String> = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        if (backend.isEmpty()) throw SpeechClientException("Enter the speech server URL first.")
        executeGet(backend, "/v1/models").use { response ->
            if (response.code == 404) {
                throw SpeechClientException("This server does not provide an audio.cpp model list.")
            }
            val body = parseJsonObject(response)
            val entries = body["data"] as? JsonArray
                ?: throw SpeechClientException("The speech backend returned an invalid model list.")
            entries.mapNotNull { element ->
                val obj = element as? JsonObject ?: return@mapNotNull null
                val task = obj["task"].asStringOrNull()
                val mode = obj["mode"].asStringOrNull()
                val id = obj["id"].asStringOrNull()
                if (task == "tts" && mode == "offline" && !id.isNullOrBlank()) id else null
            }
        }
    }

    suspend fun listSpeechCatalog(backendUrl: String): List<CatalogModel> = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        val rawRegisteredIds = listSpeechModels(backend)
        val catalogNames = catalogProvider()

        var deviceKind = "cuda"
        var usableMemoryMb = 12288
        runCatching {
            executeGet(backend, "/health").use { healthResp ->
                if (healthResp.isSuccessful) {
                    val hObj = parseJsonObject(healthResp)
                    deviceKind = hObj["backend"].asStringOrNull()?.trim()?.lowercase()?.ifEmpty { "cuda" } ?: "cuda"
                    usableMemoryMb = when (deviceKind) {
                        "metal", "mps" -> 16384
                        "cuda", "rocm" -> 12288
                        else -> 8192
                    }
                    for (memKey in listOf("vram_mb", "total_vram_mb", "memory_mb")) {
                        val reported = (hObj[memKey] as? JsonPrimitive)?.intOrNull
                        if (reported != null && reported >= 512) {
                            usableMemoryMb = reported
                            break
                        }
                    }
                }
            }
        }

        val registered = linkedMapOf<String, CatalogModel>()
        for (modelId in rawRegisteredIds) {
            val displayName = when (modelId) {
                "naklecha/caramel-2" -> "Caramel 2 · English (MLX)"
                else -> catalogNames[modelId] ?: modelId
            }
            registered[modelId] = buildScoredCatalogModel(
                id = modelId,
                name = displayName,
                installed = true,
                deviceKind = deviceKind,
                usableMemoryMb = usableMemoryMb,
                reportedBytes = null
            )
        }

        val allEntries = mutableListOf<CatalogModel>()

        executeGet(backend, "/v1/ui/models/package-sizes").use { response ->
            if (response.code == 403 || response.code == 404) {
                return@withContext sortCatalogModelsDownloadedFirst(registered.values.toList())
            }
            val body = parseJsonObject(response)
            val entries = body["data"] as? JsonArray
                ?: throw SpeechClientException("The speech server returned an invalid package catalog.")
            for (element in entries) {
                val obj = element as? JsonObject ?: continue
                val pkgId = obj["id"].asStringOrNull() ?: continue
                val displayName = catalogNames[pkgId] ?: continue
                // In audio.cpp v0.9.8, load_target is a JSON object e.g. {"family":"kitten_tts"}
                if (!isJsonTruthy(obj["load_target"])) continue
                val wasRegistered = registered.remove(pkgId) != null
                val installed = wasRegistered || obj["installed"].asBooleanOrNull() == true
                val reportedBytes = listOf("total_bytes", "size_bytes", "download_bytes")
                    .firstNotNullOfOrNull { k -> (obj[k] as? JsonPrimitive)?.longOrNull?.takeIf { it > 0L } }
                allEntries.add(
                    buildScoredCatalogModel(
                        id = pkgId,
                        name = displayName,
                        installed = installed,
                        deviceKind = deviceKind,
                        usableMemoryMb = usableMemoryMb,
                        reportedBytes = reportedBytes
                    )
                )
            }
        }

        allEntries.addAll(registered.values)
        sortCatalogModelsDownloadedFirst(allEntries)
    }

    private fun sortCatalogModelsDownloadedFirst(models: List<CatalogModel>): List<CatalogModel> =
        models.sortedWith(
            compareByDescending<CatalogModel> { it.installed }
                .thenByDescending { it.runScore }
                .thenBy { it.name.lowercase() }
        )

    private fun buildScoredCatalogModel(
        id: String,
        name: String,
        installed: Boolean,
        deviceKind: String,
        usableMemoryMb: Int,
        reportedBytes: Long?
    ): CatalogModel {
        val lowerId = id.trim().lowercase()
        val lowerName = name.trim().lowercase()
        val releaseDate = resolveCatalogModelReleaseDate(lowerId, lowerName)
        val sizeMb = if (reportedBytes != null && reportedBytes >= 512L * 1024L) {
            ((reportedBytes + 524_288L) / 1_048_576L).toInt().coerceAtLeast(1)
        } else {
            estimateCatalogModelSizeMb(lowerId, lowerName)
        }

        if ((lowerId.contains("rk3588") || lowerName.contains("rk3588") || lowerName.contains("rknn")) &&
            !deviceKind.contains("rk3588") && !deviceKind.contains("rknn")
        ) {
            return CatalogModel(id, name, installed, 15, "NPU Only", releaseDate, sizeMb)
        }
        if (lowerId == "vocos_mel_24khz" || lowerId == "auk_vae_f32") {
            return CatalogModel(id, name, installed, 58, "Vocoder", releaseDate, sizeMb)
        }

        val runtimeMb = sizeMb * 1.28f + 180f
        val memRatio = runtimeMb / usableMemoryMb.coerceAtLeast(1024).toFloat()
        if (memRatio > 1.05f) {
            val lowScore = (34f - (memRatio - 1.05f) * 22f).toInt().coerceIn(12, 34)
            return CatalogModel(id, name, installed, lowScore, "Low VRAM", releaseDate, sizeMb)
        }

        val isGpu = deviceKind in setOf("cuda", "metal", "mps", "rocm", "vulkan")
        var raw = if (isGpu) {
            when {
                sizeMb <= 95 -> 98f
                sizeMb <= 220 -> 95f
                sizeMb <= 550 -> 91f
                sizeMb <= 950 -> 88f
                sizeMb <= 1650 -> 83f
                sizeMb <= 2600 -> 79f
                sizeMb <= 4600 -> 73f
                sizeMb <= 7200 -> 63f
                else -> 54f
            }
        } else {
            when {
                sizeMb <= 95 -> 92f
                sizeMb <= 220 -> 87f
                sizeMb <= 550 -> 78f
                sizeMb <= 950 -> 71f
                sizeMb <= 1650 -> 61f
                sizeMb <= 2600 -> 52f
                else -> 39f
            }
        }

        val isQuant = listOf("q8", "q4", "q3", "q2", "iq3", "ptq").any { lowerId.contains(it) }
        if (lowerId.contains("phonon_31m") || lowerId == "gradium/phonon-31m-en" ||
            lowerId.contains("turbo") || lowerId.contains("flash") || lowerId.contains("nano")
        ) {
            raw += 1.5f
        }
        if (isQuant) {
            raw += if (isGpu) 1.5f else 2.5f
        }
        if (memRatio > 0.78f) {
            raw -= (memRatio - 0.78f) * 65f + 8f
        } else if (memRatio > 0.55f) {
            raw -= (memRatio - 0.55f) * 32f
        }

        val score = kotlin.math.round(raw).toInt().coerceIn(18, 99)
        val fit = when {
            score >= 93 -> "Instant"
            score >= 84 -> "Fast"
            score >= 75 -> "Smooth"
            score >= 62 -> "Good"
            score >= 42 -> "Heavy"
            else -> "Low VRAM"
        }
        return CatalogModel(id, name, installed, score, fit, releaseDate, sizeMb)
    }

    private fun estimateCatalogModelSizeMb(lowerId: String, lowerName: String): Int {
        if (lowerId == "naklecha/caramel-2") return 2280
        val combined = "$lowerId $lowerName"
        val paramsM = when {
            combined.contains("294k") -> 0.3f
            lowerId.startsWith("sanotts_") || listOf("1.40m", "1.46m", "1.50m", "1.56m", "1.57m", "1.83m", "2.27m").any { combined.contains(it) } -> 2f
            combined.contains("_2m_") || combined.contains(" 2m ") -> 2.5f
            combined.contains("_7m_") || combined.contains(" 7m ") -> 7.5f
            combined.contains("18m") -> 18f
            combined.contains("31m") || lowerId == "gradium/phonon-31m-en" -> 31f
            combined.contains("40m") -> 40f
            combined.contains("50m") -> 50f
            combined.contains("80m") || combined.contains("82m") || lowerId.contains("kokoro") -> 82f
            combined.contains("100m") -> 100f
            combined.contains("150m") -> 150f
            combined.contains("357m") || lowerId.contains("magpie") -> 357f
            combined.contains("7b") -> 7000f
            combined.contains("4b") -> 4000f
            combined.contains("2b") -> 2000f
            combined.contains("1.7b") || combined.contains("1_7b") -> 1700f
            combined.contains("1.5b") || combined.contains("1_5b") -> 1500f
            combined.contains(" 1b ") || combined.contains("_1b_") -> 1000f
            listOf("600m", "0.6b", "0_6b", "06b").any { combined.contains(it) } -> 600f
            listOf("500m", "0.5b", "0_5b").any { combined.contains(it) } -> 500f
            lowerId.startsWith("kitten_tts") -> 42f
            lowerId.startsWith("pocket_tts") -> 75f
            lowerId.startsWith("piper_") || lowerId.contains("mms-tts") -> 36f
            lowerId == "vocos_mel_24khz" || listOf("tiny_voca", "inflect_micro", "kale_tts").any { lowerId.contains(it) } -> 28f
            lowerId.startsWith("fish_drama3_small") -> 900f
            lowerId.startsWith("fish_drama3") || lowerId.startsWith("minimax_h3") -> 2800f
            listOf("fish_audio_s2", "voxcpm2", "moss_tts", "firered", "zonos2").any { lowerId.startsWith(it) } -> 1100f
            lowerId.startsWith("xtts_v2") -> 470f
            else -> 550f
        }
        val bpp = when {
            listOf("iq3", "q2_", "q3_").any { combined.contains(it) } -> 0.48f
            combined.contains("q4") || combined.contains("ptq") -> 0.65f
            combined.contains("q8") -> 1.12f
            combined.contains("f16") || combined.contains("bf16") -> 2.05f
            combined.contains("f32") || combined.contains("fp32") -> 3.95f
            else -> 2.15f
        }
        val overhead = if (paramsM < 120f) 28f else 95f
        return kotlin.math.round(paramsM * bpp + overhead).toInt().coerceIn(12, 28_000)
    }

    private fun resolveCatalogModelReleaseDate(lowerId: String, lowerName: String): String {
        if (lowerId == "naklecha/caramel-2") return "Dec 2026"
        val monthNames = arrayOf("", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
        val ymRegex = Regex("""\b(202\d)-?(0[1-9]|1[0-2])""")
        val embedded = ymRegex.find(lowerId) ?: ymRegex.find(lowerName)
        if (embedded != null) {
            val y = embedded.groupValues[1].toInt()
            val m = embedded.groupValues[2].toInt().coerceIn(1, 12)
            return "${monthNames[m]} $y"
        }
        val rules = listOf(
            listOf("vietneu_tts_v3", "vieneu_v3") to (2026 to 7),
            listOf("lfm3_audio") to (2026 to 5),
            listOf("fish_drama3", "irodori_tts_v4", "kitten_tts2", "kitten_tts_2", "minimax_h3") to (2026 to 4),
            listOf("voxtral_", "voxcpm2", "ming3_", "ming_3_0", "dots_tts") to (2026 to 3),
            listOf("audio8_tts", "confucius4_tts", "firered", "index_tts2_5", "kugelaudio", "miotts", "omnivoice", "pocket_tts_small", "supertonic_3", "voxmel_tts", "zonos3") to (2026 to 2),
            listOf("auk_", "fish_audio_s2", "inflect_micro", "kale_tts", "libra_tts", "moss_tts", "plapre_3", "qwen3_tts", "soprano_1_1", "sopro_v2") to (2026 to 1),
            listOf("cosyvoice3", "gigaedge_tts", "irodori_tts_500m", "irodori_tts_600m", "m5_tts", "pocket_tts") to (2025 to 12),
            listOf("phonon_31m", "phonon_40m", "gradium/phonon", "dramabox", "echo_tts", "habibi_", "lfm2_audio", "neutts_2e", "voicetut_tts") to (2025 to 11),
            listOf("maya1", "reverb_tts", "sanotts_", "vevo2") to (2025 to 10),
            listOf("chatterbox_turbo", "index_tts2", "tiny_voca", "vibevoice", "voxcpm1") to (2025 to 9),
            listOf("kitten_tts_mini", "zipvoice", "zonos2") to (2025 to 8),
            listOf("breeze_tts_2", "higgs_audio") to (2025 to 7),
            listOf("magpie_tts") to (2025 to 6),
            listOf("chatterbox", "glm_tts") to (2025 to 5),
            listOf("outetts") to (2025 to 4),
            listOf("orpheus") to (2025 to 3),
            listOf("kokoro") to (2025 to 1),
            listOf("xtts") to (2023 to 11),
            listOf("piper_") to (2023 to 9),
            listOf("vocos_mel_24khz") to (2023 to 6),
            listOf("mms-tts") to (2023 to 5)
        )
        for ((prefixes, ym) in rules) {
            if (prefixes.any { lowerId.startsWith(it) || lowerId.contains(it) }) {
                return "${monthNames[ym.second]} ${ym.first}"
            }
        }
        return "Dec 2025"
    }

    suspend fun configureSpeech(
        backendUrl: String,
        requestedRepo: String = "",
        onProgress: ((ModelInstallProgress) -> Unit)? = null
    ): SpeechModelConfig = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        if (backend.isEmpty()) throw SpeechClientException("Enter your Tailscale speech server URL first.")
        val repo = requestedRepo.trim()

        val probePayload = buildJsonObject { put("repo", repo) }
        executePost(backend, "/api/speech/model", probePayload, client = longModelClient).use { probeResp ->
            if (probeResp.code != 404) {
                val obj = parseJsonObject(probeResp)
                val resolvedRepo = obj["repo"].asStringOrNull().orEmpty()
                val device = obj["device"].asStringOrNull().orEmpty()
                if (resolvedRepo.isEmpty() || device.isEmpty()) {
                    throw SpeechClientException("The speech backend returned an invalid model description.")
                }
                val voices = (obj["voices"] as? JsonArray)
                    ?.mapNotNull { it.asStringOrNull() }
                    ?.ifEmpty { listOf("default") }
                    ?: listOf("default")
                return@withContext SpeechModelConfig(
                    repo = resolvedRepo,
                    engine = SpeechEngineKind.FASTAPI,
                    device = device,
                    revision = obj["revision"].asStringOrNull().orEmpty(),
                    voices = voices,
                    managed = false
                )
            }
        }

        configureAudioCpp(backend, repo, onProgress)
    }

    private suspend fun configureAudioCpp(
        backend: String,
        requestedRepo: String,
        onProgress: ((ModelInstallProgress) -> Unit)?
    ): SpeechModelConfig {
        val models = listSpeechModels(backend)
        val health = executeGet(backend, "/health").use { parseJsonObject(it) }
        val computeBackend = health["backend"].asStringOrNull().orEmpty()
        if (computeBackend.isEmpty()) {
            throw SpeechClientException("The audio.cpp server did not report its compute backend.")
        }

        val repo = requestedRepo.ifEmpty { models.firstOrNull() ?: DEFAULT_PACKAGE }
        val uiManagement = health["ui_management"].asBooleanOrNull() == true
        val managed = uiManagement && catalogProvider().containsKey(repo)

        if (repo !in models) {
            if (!managed) {
                throw SpeechClientException(
                    "$repo is unavailable on this server. Refresh server models to see available TTS packages."
                )
            }
            preparePackage(backend, repo, onProgress)
        } else {
            onProgress?.invoke(ModelInstallProgress("loading", -1))
        }

        onProgress?.invoke(ModelInstallProgress("testing", -1))
        synthesizeAudioCppInternal(
            backend = backend,
            model = repo,
            text = "Ready to read.",
            voice = "default",
            managed = false
        )

        val voices = fetchVoices(backend, repo)
        return SpeechModelConfig(
            repo = repo,
            engine = SpeechEngineKind.AUDIO_CPP,
            device = computeBackend,
            revision = health["version"].asStringOrNull().orEmpty(),
            voices = listOf("default") + voices.filter { it != "default" },
            managed = managed
        )
    }

    suspend fun fetchVoices(backendUrl: String, model: String): List<String> = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        executeGet(backend, "/v1/audio/voices", queryParams = mapOf("model" to model)).use { response ->
            val obj = parseJsonObject(response)
            val voicesArray = obj["voices"] as? JsonArray
                ?: throw SpeechClientException("The audio.cpp server returned an invalid voice list.")
            voicesArray.mapNotNull { it.asStringOrNull()?.takeIf { v -> v.isNotBlank() } }
        }
    }

    private suspend fun preparePackage(
        backend: String,
        packageId: String,
        onProgress: ((ModelInstallProgress) -> Unit)?
    ) {
        onProgress?.invoke(ModelInstallProgress("downloading", -1))
        var job = executeGet(backend, "/v1/ui/models/install-status", mapOf("id" to packageId)).use {
            parseJsonObject(it)
        }

        if (job["state"].asStringOrNull() !in ACTIVE_INSTALL_STATES) {
            val payload = buildJsonObject { put("id", packageId) }
            executePost(backend, "/v1/ui/models/install", payload).use { response ->
                if (response.code == 400 || response.code == 409) {
                    job = executeGet(backend, "/v1/ui/models/install-status", mapOf("id" to packageId)).use {
                        parseJsonObject(it)
                    }
                    val state = job["state"].asStringOrNull()
                    if (state !in ACTIVE_INSTALL_STATES && state != "complete") {
                        checkResponse(response)
                    }
                } else {
                    job = parseJsonObject(response)
                }
            }
        }

        val deadlineMs = System.currentTimeMillis() + 7_200_000L
        while (job["state"].asStringOrNull() in ACTIVE_INSTALL_STATES) {
            if (System.currentTimeMillis() >= deadlineMs) {
                throw SpeechClientException("The model download is still running on the homelab. Select it again to reconnect.")
            }
            val pct = job["progress_percent"].asIntOrNull() ?: -1
            onProgress?.invoke(ModelInstallProgress("downloading", if (pct in 0..100) pct else -1))
            delay(750)
            job = executeGet(backend, "/v1/ui/models/install-status", mapOf("id" to packageId)).use {
                parseJsonObject(it)
            }
        }

        if (job["state"].asStringOrNull() != "complete") {
            val message = job["message"].asStringOrNull()
            throw SpeechClientException(message ?: "The model download did not complete on the homelab server.")
        }

        onProgress?.invoke(ModelInstallProgress("loading", -1))
        registerPackage(backend, packageId)
    }

    private fun registerPackage(backend: String, packageId: String) {
        val payload = buildJsonObject {
            put("id", packageId)
            put("package_id", packageId)
            put("task", "tts")
            put("mode", "offline")
        }
        executePost(backend, "/v1/models/load", payload, client = synthesisClient).use { response ->
            checkResponse(response)
        }
    }

    suspend fun synthesizeWav(
        backendUrl: String,
        model: SpeechModelConfig,
        text: String,
        voice: String = "default",
        lang: String = "en",
        speed: Float = 1.0f
    ): ByteArray = withContext(Dispatchers.IO) {
        val backend = normalizeBackend(backendUrl)
        if (backend.isEmpty()) {
            throw SpeechClientException("Configure your Tailscale homelab server URL before playing.")
        }
        val cleaned = text.trim()
        if (cleaned.isEmpty()) {
            throw SpeechClientException("Cannot synthesize empty text.")
        }

        when (model.engine) {
            SpeechEngineKind.AUDIO_CPP -> {
                val repo = model.repo.ifBlank { DEFAULT_PACKAGE }
                synthesizeAudioCppInternal(
                    backend = backend,
                    model = repo,
                    text = cleaned,
                    voice = voice,
                    managed = model.managed
                )
            }
            SpeechEngineKind.FASTAPI -> {
                val payload = buildJsonObject {
                    put("repo", model.repo)
                    put("text", cleaned)
                    put("voice", voice.ifBlank { "default" })
                    put("lang", lang.ifBlank { "en" })
                    put("speed", speed.toDouble())
                }
                executePost(backend, "/api/speech/tts", payload, client = synthesisClient).use { response ->
                    if (response.code == 404) {
                        throw SpeechClientException("The speech API has changed. Reapply your model in Server Settings.")
                    }
                    checkResponse(response)
                    val bytes = response.body?.bytes()
                        ?: throw SpeechClientException("The speech backend returned an empty audio response.")
                    validateWavBytes(bytes)
                    bytes
                }
            }
        }
    }

    private suspend fun synthesizeAudioCppInternal(
        backend: String,
        model: String,
        text: String,
        voice: String,
        managed: Boolean
    ): ByteArray {
        val payload = buildJsonObject {
            put("model", model)
            put("input", text)
            put("response_format", "wav")
            if (voice.isNotBlank() && voice != "default") {
                put("voice", voice)
            }
        }

        var response = executePost(backend, "/v1/audio/speech", payload, client = synthesisClient)
        try {
            if (managed && (response.code == 400 || response.code == 404)) {
                val registeredModels = runCatching { listSpeechModels(backend) }.getOrDefault(emptyList())
                currentCoroutineContext().ensureActive()
                if (model !in registeredModels) {
                    response.close()
                    // Dynamic registrations clear on homelab server restart; re-register cached package.
                    registerPackage(backend, model)
                    currentCoroutineContext().ensureActive()
                    response = executePost(backend, "/v1/audio/speech", payload, client = synthesisClient)
                }
            }
            checkResponse(response)
            val bytes = response.body?.bytes()
                ?: throw SpeechClientException("The speech backend returned an empty WAV payload.")
            validateWavBytes(bytes)
            return bytes
        } finally {
            response.close()
        }
    }

    private fun validateWavBytes(bytes: ByteArray) {
        if (bytes.size < 44 ||
            bytes[0] != 'R'.code.toByte() || bytes[1] != 'I'.code.toByte() ||
            bytes[2] != 'F'.code.toByte() || bytes[3] != 'F'.code.toByte() ||
            bytes[8] != 'W'.code.toByte() || bytes[9] != 'A'.code.toByte() ||
            bytes[10] != 'V'.code.toByte() || bytes[11] != 'E'.code.toByte()
        ) {
            throw SpeechClientException("The speech backend returned an invalid WAV file.")
        }
    }

    private fun executeGet(
        backend: String,
        route: String,
        queryParams: Map<String, String> = emptyMap(),
        client: OkHttpClient = shortClient
    ): Response {
        val baseUrl = (backend + route).toHttpUrlOrNull()
            ?: throw SpeechClientException("Invalid backend route: $backend$route")
        val urlBuilder = baseUrl.newBuilder()
        for ((k, v) in queryParams) {
            urlBuilder.addQueryParameter(k, v)
        }
        val request = Request.Builder().url(urlBuilder.build()).get().build()
        return executeRequest(client, request, backend)
    }

    private fun executePost(
        backend: String,
        route: String,
        payload: JsonObject,
        client: OkHttpClient = shortClient
    ): Response {
        val url = (backend + route).toHttpUrlOrNull()
            ?: throw SpeechClientException("Invalid backend route: $backend$route")
        val body = payload.toString().toRequestBody(JSON_MEDIA_TYPE)
        val request = Request.Builder().url(url).post(body).build()
        return executeRequest(client, request, backend)
    }

    private fun executeRequest(client: OkHttpClient, request: Request, backend: String): Response {
        return try {
            client.newCall(request).execute()
        } catch (exc: IOException) {
            throw SpeechClientException(
                "Could not reach the homelab speech server at $backend (${exc.message ?: exc.javaClass.simpleName}). Check Tailscale connection.",
                exc
            )
        }
    }

    private fun checkResponse(response: Response) {
        if (response.isSuccessful) return
        val rawBody = runCatching { response.body?.string() }.getOrNull().orEmpty()
        val detail = extractErrorMessage(rawBody)
        throw SpeechClientException(detail ?: "The speech backend returned HTTP ${response.code}.")
    }

    private fun parseJsonObject(response: Response): JsonObject {
        checkResponse(response)
        val rawBody = response.body?.string().orEmpty()
        return try {
            json.parseToJsonElement(rawBody).jsonObject
        } catch (exc: Exception) {
            throw SpeechClientException("The speech backend returned an invalid JSON response.", exc)
        }
    }

    private fun extractErrorMessage(rawBody: String): String? {
        if (rawBody.isBlank()) return null
        return runCatching {
            val obj = json.parseToJsonElement(rawBody).jsonObject
            val errObj = obj["error"]
            when (errObj) {
                is JsonObject -> errObj["message"].asStringOrNull()
                is JsonPrimitive -> errObj.asStringOrNull()
                else -> obj["detail"].asStringOrNull()
            }
        }.getOrNull()
    }

    private fun JsonElement?.asStringOrNull(): String? =
        (this as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull

    private fun JsonElement?.asBooleanOrNull(): Boolean? =
        (this as? JsonPrimitive)?.booleanOrNull

    private fun JsonElement?.asIntOrNull(): Int? =
        (this as? JsonPrimitive)?.intOrNull

    private fun isJsonTruthy(element: JsonElement?): Boolean = when (element) {
        null, is JsonNull -> false
        is JsonObject -> element.isNotEmpty()
        is JsonArray -> element.isNotEmpty()
        is JsonPrimitive -> {
            val bool = element.booleanOrNull
            if (bool != null) bool else element.content.isNotBlank() && element.content != "0"
        }
    }
}
