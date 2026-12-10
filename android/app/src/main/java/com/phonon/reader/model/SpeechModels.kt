package com.phonon.reader.model

import kotlinx.serialization.Serializable

@Serializable
enum class ReaderThemeId {
    DARK,
    AMOLED,
    LIGHT,
    SEPIA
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

@Serializable
data class SpeechModelConfig(
    val repo: String = "",
    val engine: SpeechEngineKind = SpeechEngineKind.AUDIO_CPP,
    val device: String = "",
    val revision: String = "",
    val voices: List<String> = listOf("default"),
    val managed: Boolean = false
)

@Serializable
data class CatalogModel(
    val id: String,
    val name: String,
    val installed: Boolean
)

data class ServerHealth(
    val backend: String,
    val version: String,
    val uiManagement: Boolean
)

data class ModelInstallProgress(
    val phase: String, // "downloading", "loading", "testing"
    val percent: Int   // -1 when indeterminate, 0..100 when downloading
)

@Serializable
data class ReaderPreferences(
    val speechBackendUrl: String = "",
    val speechModel: SpeechModelConfig = SpeechModelConfig(),
    val voice: String = "default",
    val speed: Float = 1.0f,
    val theme: ReaderThemeId = ReaderThemeId.DARK,
    val fontSizeSp: Float = 19f,
    val lineHeightMultiplier: Float = 1.55f,
    val useSerifFont: Boolean = false,
    val keepScreenOn: Boolean = true,
    val pdfViewMode: PdfViewMode = PdfViewMode.TEXT
)

@Serializable
data class LibraryStorePayload(
    val preferences: ReaderPreferences = ReaderPreferences(),
    val recent: List<LibraryEntry> = emptyList()
)
