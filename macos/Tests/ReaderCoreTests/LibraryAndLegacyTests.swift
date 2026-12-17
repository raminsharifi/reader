import Foundation
import ReaderCore
import Testing

@Suite("Library Persistence & Legacy Speech-Index Compatibility")
struct LibraryAndLegacyTests {
    @Test("Decodes legacy library.json with missing fields, negative indices, duplicate bookmarks, and recent ordering")
    func legacyLibraryRecoveryAndCompatibility() throws {
        let snapshot = try FixtureLoader.decode(LibrarySnapshot.self, named: "legacy_library")

        #expect(snapshot.version == 1)
        // Partial preferences merged with defaults
        #expect(snapshot.preferences.theme == .light)
        #expect(snapshot.preferences.fontSize == 16)
        #expect(snapshot.preferences.volume == 0.0)
        #expect(!snapshot.preferences.autoAdvanceSections)
        #expect(snapshot.preferences.pdfViewMode == .split)

        // Duplicate file_path ignored (keeping first occurrence), sorted descending by last_opened_iso
        #expect(snapshot.entries.count == 2)
        #expect(snapshot.entries[0].filePath == "/Users/reader/Legacy/newer_book.epub")
        #expect(snapshot.entries[0].format == .epub)
        #expect(snapshot.entries[0].voice == "Emma")
        #expect(snapshot.entries[0].speed == 1.15)
        #expect(snapshot.entries[0].speechIndexVersion == 0)
        #expect(!snapshot.entries[0].requiresSpeechIndexMigration)
        #expect(snapshot.entries[0].lastOpenedDate != nil)

        let legacyPDF = snapshot.entries[1]
        #expect(legacyPDF.filePath == "/Users/reader/Legacy/old_paper.pdf")
        // Fallbacks inferred from path and defaults
        #expect(legacyPDF.title == "old_paper")
        #expect(legacyPDF.author == "Unknown Author")
        #expect(legacyPDF.format == .pdf)
        // Negative section clamped to 0
        #expect(legacyPDF.lastSectionIndex == 0)
        #expect(legacyPDF.lastChunkIndex == 4)
        #expect(legacyPDF.voice == "Easton")
        #expect(legacyPDF.speed == 1.0)
        // Legacy entry omits speech_index_version -> defaults to 0 and requires migration for PDF
        #expect(legacyPDF.speechIndexVersion == 0)
        #expect(legacyPDF.expectedSpeechIndexVersion == 1)
        #expect(legacyPDF.requiresSpeechIndexMigration)
        // Naive ISO timestamp parsed as UTC
        #expect(legacyPDF.lastOpenedDate != nil)

        // Duplicate bookmark coordinate deduplicated preserving first label; blank label gets fallback
        #expect(legacyPDF.bookmarks.count == 2)
        #expect(legacyPDF.bookmarks[0].label == "First occurrence")
        #expect(legacyPDF.bookmarks[0].createdDate != nil)
        #expect(legacyPDF.bookmarks[1].sectionIndex == 2)
        #expect(legacyPDF.bookmarks[1].label == "Section 3")
    }

    @Test("Legacy PDF speech-index migration remaps last position and bookmarks and becomes idempotent")
    func legacySpeechIndexMigration() throws {
        let snapshot = try FixtureLoader.decode(LibrarySnapshot.self, named: "legacy_library")
        let legacyPDF = try #require(snapshot.entries.first { $0.format == .pdf })

        let mapping = LegacySpeechIndexMap(sectionChunkMap: [
            0: [4: 2],
            2: [1: 0],
        ])

        let migrated = legacyPDF.migratedSpeechIndices(using: mapping, preservePosition: true)
        #expect(migrated.speechIndexVersion == 1)
        #expect(!migrated.requiresSpeechIndexMigration)
        #expect(migrated.lastPosition == ReadingPosition(sectionIndex: 0, chunkIndex: 2))
        #expect(migrated.bookmarks[0].position == ReadingPosition(sectionIndex: 0, chunkIndex: 2))
        #expect(migrated.bookmarks[1].position == ReadingPosition(sectionIndex: 2, chunkIndex: 0))

        // Running migration again must not double-remap indices
        let secondPass = migrated.migratedSpeechIndices(
            using: LegacySpeechIndexMap(sectionChunkMap: [0: [2: 99]]),
            preservePosition: true
        )
        #expect(secondPass == migrated)

        // When preservePosition is false, only bookmarks are remapped
        let resetPositionMigration = legacyPDF.migratedSpeechIndices(using: mapping, preservePosition: false)
        #expect(resetPositionMigration.lastChunkIndex == 4)
        #expect(resetPositionMigration.bookmarks[0].chunkIndex == 2)
    }

    @Test("LibrarySnapshot caps recent entries at 30 sorted by last_opened_iso descending")
    func librarySnapshotMaxRecentEntries() {
        let entries = (0..<35).map { idx in
            LibraryEntry(
                filePath: "/books/doc_\(String(format: "%02d", idx)).pdf",
                title: String(format: "Paper %02d", idx),
                format: .pdf,
                lastOpenedISO: String(format: "2026-12-12T10:%02d:00+00:00", idx)
            )
        }
        let snapshot = LibrarySnapshot(entries: entries)
        #expect(snapshot.entries.count == LibraryEntry.maxRecentEntries)
        #expect(snapshot.entries.first?.title == "Paper 34")
        #expect(snapshot.entries.last?.title == "Paper 05")
    }

    @Test("ISO8601TimestampParser handles Python microseconds, whole seconds, Z, naive UTC, and invalid strings")
    func iso8601TimestampParsing() {
        #expect(ISO8601TimestampParser.parse("2026-12-12T16:18:53.953983+00:00") != nil)
        #expect(ISO8601TimestampParser.parse("2025-05-01T10:00:00+00:00") != nil)
        #expect(ISO8601TimestampParser.parse("2025-05-01T10:00:00Z") != nil)
        #expect(ISO8601TimestampParser.parse("2025-05-01T10:00:00") != nil)
        #expect(ISO8601TimestampParser.parse("") == nil)
        #expect(ISO8601TimestampParser.parse("not-a-date") == nil)
    }

    @Test("Mixed legacy recent lists normalize nonpositive speeds and isolate incompatible formats across all response types")
    func mixedLegacyRecentIsolationAndNormalization() throws {
        // 1. init response
        let initResult = try FixtureLoader.decode(InitResult.self, named: "init_mixed_legacy_recent")
        #expect(initResult.recent.count == 2)
        #expect(initResult.recent[0].filePath == "/Users/reader/Books/valid_zero_speed.epub")
        #expect(initResult.recent[0].format == .epub)
        #expect(initResult.recent[0].speed == 1.0)
        #expect(initResult.recent[0].bookmarks.count == 1)
        #expect(initResult.recent[0].bookmarks[0].label == "Saved Note")
        #expect(initResult.recent[1].filePath == "/Users/reader/Papers/negative_speed.pdf")
        #expect(initResult.recent[1].format == .pdf)
        #expect(initResult.recent[1].speed == 1.0)

        // 2. open response (opening an unrelated valid book when recent contains legacy/nonpositive records)
        let opened = try FixtureLoader.decode(OpenedDocument.self, named: "open_epub_mixed_recent")
        #expect(opened.id == 21)
        #expect(opened.title == "Unrelated Valid Book")
        #expect(opened.recent.count == 2)
        #expect(opened.recent.map(\.filePath) == [
            "/Users/reader/Books/unrelated_valid.epub",
            "/Users/reader/Papers/legacy_zero_speed.pdf",
        ])
        #expect(opened.recent[1].speed == 1.0)

        // 3. remove_recent response
        let recentResult = try FixtureLoader.decode(RecentDocumentsResult.self, named: "remove_recent_mixed")
        #expect(recentResult.recent.count == 2)
        #expect(recentResult.recent[0].filePath == "/Users/reader/Books/remaining_book.epub")
        #expect(recentResult.recent[0].speed == 1.0)
        #expect(recentResult.recent[1].filePath == "/Users/reader/Papers/remaining_paper.pdf")
        #expect(recentResult.recent[1].speed == 1.5)

        // 4. library.json snapshot
        let snapshot = try FixtureLoader.decode(LibrarySnapshot.self, named: "legacy_library_mixed")
        #expect(snapshot.entries.count == 2)
        #expect(snapshot.entries[0].filePath == "/Users/reader/Papers/scanned.pdf")
        #expect(snapshot.entries[0].format == .pdf)
        #expect(snapshot.entries[0].speed == 1.0)
        #expect(snapshot.entries[1].filePath == "/Users/reader/Legacy/no_extension_legacy_book")
        #expect(snapshot.entries[1].format == .epub)
        #expect(snapshot.entries[1].speed == 1.0)

        // Direct LibraryEntry construction also normalizes nonpositive / non-finite speeds
        let directZero = LibraryEntry(filePath: "/books/a.epub", title: "A", format: .epub, speed: 0)
        let directNeg = LibraryEntry(filePath: "/books/b.epub", title: "B", format: .epub, speed: -0.5)
        let directNaN = LibraryEntry(filePath: "/books/c.epub", title: "C", format: .epub, speed: .nan)
        #expect(directZero.speed == 1.0)
        #expect(directNeg.speed == 1.0)
        #expect(directNaN.speed == 1.0)
    }

    @Test("BookmarkEntry fallback label does not overflow at Int.max")
    func bookmarkFallbackLabelAtIntMax() throws {
        let direct = BookmarkEntry(sectionIndex: Int.max, chunkIndex: 0, label: "   ")
        #expect(direct.sectionIndex == Int.max)
        #expect(direct.label == "Section \(UInt(Int.max) + 1)")

        let json = Data(#"{"section_index": \#(Int.max), "chunk_index": 0, "label": ""}"#.utf8)
        let decoded = try ReaderJSON.makeDecoder().decode(BookmarkEntry.self, from: json)
        #expect(decoded.sectionIndex == Int.max)
        #expect(decoded.label == "Section \(UInt(Int.max) + 1)")
    }
}
