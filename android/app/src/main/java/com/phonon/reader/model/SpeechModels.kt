package com.phonon.reader.model

import androidx.compose.runtime.Immutable
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder

/**
 * Resilient JSON serializer for [ReaderThemeId] that preserves backward/forward compatibility
 * across saved `library.json` files by falling back to [ReaderThemeId.DARK] on unknown names.
 */
object SafeReaderThemeIdSerializer : KSerializer<ReaderThemeId> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("com.phonon.reader.model.ReaderThemeId", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: ReaderThemeId) {
        encoder.encodeString(value.name)
    }

    override fun deserialize(decoder: Decoder): ReaderThemeId {
        val raw = runCatching { decoder.decodeString() }.getOrDefault("")
        return ReaderThemeId.fromWireName(raw)
    }
}

@Serializable(with = SafeReaderThemeIdSerializer::class)
enum class ReaderThemeId {
    DARK,
    AMOLED,
    ABYSS,
    SOLARIS,
    SAKURA,
    MATCHA,
    NORDIC,
    SEPIA,
    LIGHT;

    companion object {
        fun fromWireName(raw: String?): ReaderThemeId {
            if (raw.isNullOrBlank()) return LIGHT
            val normalized = raw.trim().uppercase()
            return runCatching { valueOf(normalized) }.getOrDefault(DARK)
        }
    }
}

@Serializable
enum class PdfViewMode {
    TEXT,
    SPLIT,
    PAGE
}

@Serializable
enum class SpeechEngineKind {
    AUDIO_CPP,
    FASTAPI
}

@Immutable
@Serializable
data class SpeechModelConfig(
    val repo: String = "",
    val engine: SpeechEngineKind = SpeechEngineKind.AUDIO_CPP,
    val device: String = "",
    val revision: String = "",
    val voices: List<String> = listOf("default"),
    val managed: Boolean = false
)

@Immutable
@Serializable
data class CatalogModel(
    val id: String,
    val name: String,
    val installed: Boolean,
    val runScore: Int = 90,
    val runFitLabel: String = "Fast",
    val releaseDate: String = "Dec 2025",
    val sizeMb: Int = 120
)

@Immutable
data class ServerHealth(
    val backend: String,
    val version: String,
    val uiManagement: Boolean
)

@Immutable
data class ModelInstallProgress(
    val phase: String, // "downloading", "loading", "testing"
    val percent: Int   // -1 when indeterminate, 0..100 when downloading
)

@Serializable
enum class NarrationProfile(val label: String) {
    STUDIO("Local Studio"),
    BATTERY("Local Battery Saver"),
    HOMELAB("Homelab Server")
}

@Immutable
@Serializable
data class ReaderPreferences(
    val speechBackendUrl: String = "",
    val speechModel: SpeechModelConfig = SpeechModelConfig(),
    val voice: String = "default",
    val speed: Float = 1.0f,
    val theme: ReaderThemeId = ReaderThemeId.LIGHT,
    val fontSizeSp: Float = 19f,
    val lineHeightMultiplier: Float = 1.55f,
    val useSerifFont: Boolean = false,
    val keepScreenOn: Boolean = true,
    val pdfViewMode: PdfViewMode = PdfViewMode.TEXT,
    val narrationProfile: NarrationProfile = NarrationProfile.HOMELAB,
    val studioVoice: String = "alba",
    val fallbackServer: String = "",
    val playbackPanelMinimized: Boolean = false
) {
    val local get() = narrationProfile != NarrationProfile.HOMELAB
    val canNarrate get() = local || speechBackendUrl.isNotBlank()
    val allowFallback get() = local && fallbackServer.isNotBlank() && fallbackServer == speechBackendUrl
    val localVoice get() = if (narrationProfile == NarrationProfile.STUDIO) studioVoice else "default"
}

@Immutable
@Serializable
data class LibraryStorePayload(
    val preferences: ReaderPreferences = ReaderPreferences(),
    val recent: List<LibraryEntry> = emptyList()
)
