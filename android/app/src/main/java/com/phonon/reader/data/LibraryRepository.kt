package com.phonon.reader.data

import android.content.Context
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import com.phonon.reader.model.BookmarkEntry
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.LibraryStorePayload
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.ReaderPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.security.MessageDigest
import java.time.Instant

/**
 * Atomic JSON-backed library & preferences store mirroring `desktop_reader/library_store.py`.
 */
class LibraryRepository(context: Context) {

    private val storeFile = File(context.filesDir, "library.json")
    private val coversDir = File(context.filesDir, "covers").apply { mkdirs() }
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        coerceInputValues = true
    }

    private val lock = Any()
    private var payload: LibraryStorePayload = loadFromDisk()

    private val _preferences = MutableStateFlow(payload.preferences)
    val preferences: StateFlow<ReaderPreferences> = _preferences.asStateFlow()

    private val _recent = MutableStateFlow(payload.recent)
    val recent: StateFlow<List<LibraryEntry>> = _recent.asStateFlow()

    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // One app-scoped writer preserves ordering. During slider drags only the newest
    // pending snapshot matters, since every snapshot includes all earlier edits.
    private val pendingWrites = Channel<LibraryStorePayload>(Channel.CONFLATED)

    init {
        ioScope.launch {
            val temp = File(storeFile.parentFile, ".library.json.tmp")
            for (snapshot in pendingWrites) {
                try {
                    temp.writeText(json.encodeToString(snapshot), Charsets.UTF_8)
                    check(temp.renameTo(storeFile)) { "Could not replace library" }
                } catch (error: Exception) {
                    Log.e("LibraryRepository", "Could not save library", error)
                }
            }
        }
    }

    fun getPreferences(): ReaderPreferences = synchronized(lock) { payload.preferences }

    fun getEntry(uriString: String): LibraryEntry? = synchronized(lock) {
        payload.recent.firstOrNull { it.uriString == uriString }
    }

    fun getCoverFile(coverFileName: String?): File? {
        if (coverFileName.isNullOrBlank()) return null
        return File(coversDir, coverFileName)
    }

    fun updatePreferences(transform: (ReaderPreferences) -> ReaderPreferences): ReaderPreferences = synchronized(lock) {
        val updated = transform(payload.preferences)
        if (updated == payload.preferences) return updated
        payload = payload.copy(preferences = updated)
        persistLocked()
        _preferences.value = updated
        updated
    }

    /**
     * Writes cover bytes synchronously on the caller's `Dispatchers.IO` worker thread
     * outside `lock` so main-thread transitions perform zero synchronous disk writes.
     */
    fun saveCoverBytes(uriString: String, bytes: ByteArray?): String? {
        if (bytes == null || bytes.isEmpty()) return null
        val name = computeCoverFileName(uriString)
        val file = File(coversDir, name)
        runCatching { file.writeBytes(bytes) }
        return name
    }

    fun upsertDocument(
        document: ParsedDocument,
        preSavedCoverFileName: String? = null
    ): LibraryEntry {
        var asyncCoverWrite: Pair<File, ByteArray>? = null
        val entry = synchronized(lock) {
            val meta = document.metadata
            val existing = payload.recent.firstOrNull { it.uriString == meta.uriString }
            val coverBytes = meta.coverImageBytes
            val coverName = when {
                !preSavedCoverFileName.isNullOrBlank() -> preSavedCoverFileName
                coverBytes != null && coverBytes.isNotEmpty() -> {
                    val computed = computeCoverFileName(meta.uriString)
                    asyncCoverWrite = File(coversDir, computed) to coverBytes
                    computed
                }
                else -> existing?.coverCacheFileName
            }

            val maxSection = (document.totalSections - 1).coerceAtLeast(0)
            val preservedSection = (existing?.lastSectionIndex ?: 0).coerceIn(0, maxSection)
            val maxChunk = (document.sections.getOrNull(preservedSection)?.totalChunks?.minus(1) ?: 0).coerceAtLeast(0)
            val preservedChunk = (existing?.lastChunkIndex ?: 0).coerceIn(0, maxChunk)
            val stillFinished = existing?.savedProgress == 1.0 &&
                existing.lastSectionIndex == preservedSection && existing.lastChunkIndex == preservedChunk &&
                document.progressAt(preservedSection, preservedChunk, sentenceFinished = true) == 1.0

            val created = LibraryEntry(
                uriString = meta.uriString,
                title = meta.title,
                author = meta.author,
                format = meta.format,
                lastSectionIndex = preservedSection,
                lastChunkIndex = preservedChunk,
                totalSections = document.totalSections,
                voice = existing?.voice ?: payload.preferences.voice,
                speed = existing?.speed ?: payload.preferences.speed,
                lastOpenedEpochMs = System.currentTimeMillis(),
                bookmarks = existing?.bookmarks ?: emptyList(),
                coverCacheFileName = coverName,
                savedProgress = if (stillFinished) 1.0 else document.progressAt(preservedSection, preservedChunk)
            )

            val nextRecent = buildList {
                add(created)
                addAll(payload.recent.filterNot { it.uriString == meta.uriString }.take(49))
            }
            payload = payload.copy(recent = nextRecent)
            persistLocked()
            _recent.value = nextRecent
            created
        }

        asyncCoverWrite?.let { (targetFile, bytes) ->
            ioScope.launch {
                runCatching { targetFile.writeBytes(bytes) }
            }
        }
        return entry
    }

    fun updatePosition(
        document: ParsedDocument,
        sectionIndex: Int,
        chunkIndex: Int,
        sentenceFinished: Boolean = false
    ) = synchronized(lock) {
        val idx = payload.recent.indexOfFirst { it.uriString == document.metadata.uriString }
        if (idx < 0) return
        val existing = payload.recent[idx]
        val progress = document.progressAt(sectionIndex, chunkIndex, sentenceFinished)
        if (existing.lastSectionIndex == sectionIndex && existing.lastChunkIndex == chunkIndex &&
            existing.savedProgress == progress
        ) return
        val updated = existing.copy(
            lastSectionIndex = sectionIndex,
            lastChunkIndex = chunkIndex,
            savedProgress = progress,
            lastOpenedEpochMs = System.currentTimeMillis()
        )
        val nextRecent = payload.recent.toMutableList().apply { this[idx] = updated }
        payload = payload.copy(recent = nextRecent)
        persistLocked()
        _recent.value = nextRecent
    }

    fun addBookmark(uriString: String, sectionIndex: Int, chunkIndex: Int, label: String): List<BookmarkEntry> =
        synchronized(lock) {
            val idx = payload.recent.indexOfFirst { it.uriString == uriString }
            if (idx < 0) return emptyList()
            val existing = payload.recent[idx]
            val deduped = existing.bookmarks.filterNot {
                it.sectionIndex == sectionIndex && it.chunkIndex == chunkIndex
            }
            val newBookmark = BookmarkEntry(
                sectionIndex = sectionIndex,
                chunkIndex = chunkIndex,
                label = label.take(120),
                createdIso = Instant.now().toString()
            )
            val updatedBookmarks = listOf(newBookmark) + deduped
            val nextRecent = payload.recent.toMutableList().apply {
                this[idx] = existing.copy(bookmarks = updatedBookmarks)
            }
            payload = payload.copy(recent = nextRecent)
            persistLocked()
            _recent.value = nextRecent
            updatedBookmarks
        }

    fun removeBookmark(uriString: String, sectionIndex: Int, chunkIndex: Int): List<BookmarkEntry> =
        synchronized(lock) {
            val idx = payload.recent.indexOfFirst { it.uriString == uriString }
            if (idx < 0) return emptyList()
            val existing = payload.recent[idx]
            val updatedBookmarks = existing.bookmarks.filterNot {
                it.sectionIndex == sectionIndex && it.chunkIndex == chunkIndex
            }
            val nextRecent = payload.recent.toMutableList().apply {
                this[idx] = existing.copy(bookmarks = updatedBookmarks)
            }
            payload = payload.copy(recent = nextRecent)
            persistLocked()
            _recent.value = nextRecent
            updatedBookmarks
        }

    fun removeEntry(uriString: String) {
        val coverFileToDelete = synchronized(lock) {
            val removed = payload.recent.firstOrNull { it.uriString == uriString }
            val nextRecent = payload.recent.filterNot { it.uriString == uriString }
            payload = payload.copy(recent = nextRecent)
            persistLocked()
            _recent.value = nextRecent
            removed?.coverCacheFileName?.let { File(coversDir, it) }
        }
        if (coverFileToDelete != null) {
            ioScope.launch {
                runCatching { coverFileToDelete.delete() }
            }
        }
    }

    private fun computeCoverFileName(uriString: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(uriString.toByteArray(Charsets.UTF_8))
        return digest.take(12).joinToString("") { "%02x".format(it) } + ".img"
    }

    private fun loadFromDisk(): LibraryStorePayload {
        if (!storeFile.exists()) return LibraryStorePayload()
        return runCatching {
            json.decodeFromString<LibraryStorePayload>(storeFile.readText(Charsets.UTF_8))
        }.getOrDefault(LibraryStorePayload())
    }

    private fun persistLocked() {
        pendingWrites.trySend(payload)
    }
}
