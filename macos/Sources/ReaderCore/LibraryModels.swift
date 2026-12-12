import Foundation

/// A saved bookmark coordinate and label inside a document (`desktop_reader.models.BookmarkEntry`).
public struct BookmarkEntry: Hashable, Codable, Sendable {
    public let sectionIndex: Int
    public let chunkIndex: Int
    public let label: String
    public let createdISO: String

    public init(
        sectionIndex: Int,
        chunkIndex: Int,
        label: String,
        createdISO: String = ""
    ) {
        let clampedSection = max(0, sectionIndex)
        let clampedChunk = max(0, chunkIndex)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sectionIndex = clampedSection
        self.chunkIndex = clampedChunk
        self.label = trimmedLabel.isEmpty ? "Section \(UInt(clampedSection) + 1)" : trimmedLabel
        self.createdISO = createdISO
    }

    public var position: ReadingPosition {
        ReadingPosition(sectionIndex: sectionIndex, chunkIndex: chunkIndex)
    }

    public var createdDate: Date? {
        ISO8601TimestampParser.parse(createdISO)
    }

    public func withChunkIndex(_ newChunkIndex: Int) -> BookmarkEntry {
        BookmarkEntry(
            sectionIndex: sectionIndex,
            chunkIndex: newChunkIndex,
            label: label,
            createdISO: createdISO
        )
    }

    enum CodingKeys: String, CodingKey {
        case sectionIndex = "section_index"
        case chunkIndex = "chunk_index"
        case label
        case createdISO = "created_iso"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let section = max(0, try container.decodeIfPresent(Int.self, forKey: .sectionIndex) ?? 0)
        let chunk = max(0, try container.decodeIfPresent(Int.self, forKey: .chunkIndex) ?? 0)
        let rawLabel = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        let createdISO = try container.decodeIfPresent(String.self, forKey: .createdISO) ?? ""
        self.init(sectionIndex: section, chunkIndex: chunk, label: rawLabel, createdISO: createdISO)
    }
}

/// Legacy chunk-index remapping per section (`ParsedDocument.previous_speech_indices`).
public struct LegacySpeechIndexMap: Hashable, Codable, Sendable {
    public let sectionChunkMap: [Int: [Int: Int]]

    public static let empty = LegacySpeechIndexMap(sectionChunkMap: [:])

    public init(sectionChunkMap: [Int: [Int: Int]]) {
        self.sectionChunkMap = sectionChunkMap
    }

    public func remappedChunkIndex(sectionIndex: Int, legacyChunkIndex: Int) -> Int {
        sectionChunkMap[sectionIndex]?[legacyChunkIndex] ?? legacyChunkIndex
    }
}

/// Persistent recent-document record and reading resume position (`desktop_reader.models.LibraryEntry`).
public struct LibraryEntry: Hashable, Codable, Sendable, Identifiable {
    public static let maxRecentEntries = 30

    public let filePath: String
    public let title: String
    public let author: String
    public let format: DocumentFormat
    public let lastSectionIndex: Int
    public let lastChunkIndex: Int
    public let totalSections: Int
    public let voice: String
    public let speed: Double
    public let lastOpenedISO: String
    public let bookmarks: [BookmarkEntry]
    public let speechIndexVersion: Int

    public var id: String { filePath }

    public init(
        filePath: String,
        title: String,
        author: String = "Unknown Author",
        format: DocumentFormat,
        lastSectionIndex: Int = 0,
        lastChunkIndex: Int = 0,
        totalSections: Int = 0,
        voice: String = ReaderPreferences.defaultVoice,
        speed: Double = 1.0,
        lastOpenedISO: String = "",
        bookmarks: [BookmarkEntry] = [],
        speechIndexVersion: Int = 0
    ) {
        self.filePath = filePath
        self.title = title
        self.author = author
        self.format = format
        self.lastSectionIndex = max(0, lastSectionIndex)
        self.lastChunkIndex = max(0, lastChunkIndex)
        self.totalSections = max(0, totalSections)
        self.voice = voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ReaderPreferences.defaultVoice
            : voice
        self.speed = (speed.isFinite && speed > 0) ? speed : 1.0
        self.lastOpenedISO = lastOpenedISO
        self.bookmarks = Self.deduplicatedBookmarks(bookmarks)
        self.speechIndexVersion = max(0, speechIndexVersion)
    }

    public var lastPosition: ReadingPosition {
        ReadingPosition(sectionIndex: lastSectionIndex, chunkIndex: lastChunkIndex)
    }

    public var lastOpenedDate: Date? {
        ISO8601TimestampParser.parse(lastOpenedISO)
    }

    public var expectedSpeechIndexVersion: Int {
        format.expectedSpeechIndexVersion
    }

    public var requiresSpeechIndexMigration: Bool {
        speechIndexVersion < expectedSpeechIndexVersion
    }

    /// Applies the exact legacy speech-index migration performed by `LibraryStore.upsert_document`.
    public func migratedSpeechIndices(
        using mapping: LegacySpeechIndexMap,
        preservePosition: Bool = true
    ) -> LibraryEntry {
        guard requiresSpeechIndexMigration else {
            return self
        }
        let targetVersion = expectedSpeechIndexVersion
        let resolvedChunk = preservePosition
            ? mapping.remappedChunkIndex(sectionIndex: lastSectionIndex, legacyChunkIndex: lastChunkIndex)
            : lastChunkIndex
        let migratedBookmarks = bookmarks.map { bookmark in
            let remapped = mapping.remappedChunkIndex(
                sectionIndex: bookmark.sectionIndex,
                legacyChunkIndex: bookmark.chunkIndex
            )
            return bookmark.withChunkIndex(remapped)
        }
        return LibraryEntry(
            filePath: filePath,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: lastSectionIndex,
            lastChunkIndex: resolvedChunk,
            totalSections: totalSections,
            voice: voice,
            speed: speed,
            lastOpenedISO: lastOpenedISO,
            bookmarks: migratedBookmarks,
            speechIndexVersion: targetVersion
        )
    }

    public func updatingBookmarks(_ newBookmarks: [BookmarkEntry]) -> LibraryEntry {
        LibraryEntry(
            filePath: filePath,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: lastSectionIndex,
            lastChunkIndex: lastChunkIndex,
            totalSections: totalSections,
            voice: voice,
            speed: speed,
            lastOpenedISO: lastOpenedISO,
            bookmarks: newBookmarks,
            speechIndexVersion: speechIndexVersion
        )
    }

    public func updatingPosition(_ position: ReadingPosition) -> LibraryEntry {
        LibraryEntry(
            filePath: filePath,
            title: title,
            author: author,
            format: format,
            lastSectionIndex: position.sectionIndex,
            lastChunkIndex: position.chunkIndex,
            totalSections: totalSections,
            voice: voice,
            speed: speed,
            lastOpenedISO: lastOpenedISO,
            bookmarks: bookmarks,
            speechIndexVersion: speechIndexVersion
        )
    }

    enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
        case title
        case author
        case format
        case lastSectionIndex = "last_section_index"
        case lastChunkIndex = "last_chunk_index"
        case totalSections = "total_sections"
        case voice
        case speed
        case lastOpenedISO = "last_opened_iso"
        case bookmarks
        case speechIndexVersion = "speech_index_version"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPath = try container.decode(String.self, forKey: .filePath)
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .filePath,
                in: container,
                debugDescription: "LibraryEntry 'file_path' must not be empty."
            )
        }

        let fallbackTitle = URL(fileURLWithPath: rawPath).deletingPathExtension().lastPathComponent
        let rawTitle = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        let resolvedTitle = rawTitle.isEmpty ? fallbackTitle : rawTitle

        let rawAuthor = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        let resolvedAuthor = rawAuthor.isEmpty ? "Unknown Author" : rawAuthor

        let resolvedFormat: DocumentFormat
        if try container.contains(.format) && !container.decodeNil(forKey: .format) {
            let rawFormat = try container.decode(String.self, forKey: .format)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if rawFormat.isEmpty {
                guard let inferred = Self.resolveFormat(fromFilePath: rawPath) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .format,
                        in: container,
                        debugDescription: "Unsupported inferred library entry format for '\(rawPath)'."
                    )
                }
                resolvedFormat = inferred
            } else if let parsed = DocumentFormat(rawValue: rawFormat) {
                resolvedFormat = parsed
            } else {
                throw DecodingError.dataCorruptedError(
                    forKey: .format,
                    in: container,
                    debugDescription: "Unsupported library entry format '\(rawFormat)'."
                )
            }
        } else {
            guard let inferred = Self.resolveFormat(fromFilePath: rawPath) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .format,
                    in: container,
                    debugDescription: "Unsupported inferred library entry format for '\(rawPath)'."
                )
            }
            resolvedFormat = inferred
        }

        let lastSection = max(0, try container.decodeIfPresent(Int.self, forKey: .lastSectionIndex) ?? 0)
        let lastChunk = max(0, try container.decodeIfPresent(Int.self, forKey: .lastChunkIndex) ?? 0)
        let totalSections = max(0, try container.decodeIfPresent(Int.self, forKey: .totalSections) ?? 0)
        let rawVoice = try container.decodeIfPresent(String.self, forKey: .voice) ?? ReaderPreferences.defaultVoice
        let rawSpeed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1.0
        let speed = (rawSpeed.isFinite && rawSpeed > 0) ? rawSpeed : 1.0
        let lastOpenedISO = try container.decodeIfPresent(String.self, forKey: .lastOpenedISO) ?? ""
        let rawBookmarks = try LossyArrayCoding.decodeIfPresent(
            BookmarkEntry.self,
            from: container,
            forKey: .bookmarks
        ) ?? []
        let speechIndexVersion = max(0, try container.decodeIfPresent(Int.self, forKey: .speechIndexVersion) ?? 0)

        self.init(
            filePath: rawPath,
            title: resolvedTitle,
            author: resolvedAuthor,
            format: resolvedFormat,
            lastSectionIndex: lastSection,
            lastChunkIndex: lastChunk,
            totalSections: totalSections,
            voice: rawVoice,
            speed: speed,
            lastOpenedISO: lastOpenedISO,
            bookmarks: rawBookmarks,
            speechIndexVersion: speechIndexVersion
        )
    }

    private static func resolveFormat(fromFilePath path: String) -> DocumentFormat? {
        let ext = URL(fileURLWithPath: path).pathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if ext.isEmpty {
            return .epub
        }
        return DocumentFormat(rawValue: ext)
    }

    private static func deduplicatedBookmarks(_ bookmarks: [BookmarkEntry]) -> [BookmarkEntry] {
        var seen: Set<ReadingPosition> = []
        var unique: [BookmarkEntry] = []
        unique.reserveCapacity(bookmarks.count)
        for bookmark in bookmarks {
            if seen.insert(bookmark.position).inserted {
                unique.append(bookmark)
            }
        }
        return unique
    }
}

/// Complete on-disk `library.json` schema compatible with legacy and current `LibraryStore` files.
public struct LibrarySnapshot: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let preferences: ReaderPreferences
    public let entries: [LibraryEntry]

    public init(
        version: Int = LibrarySnapshot.currentVersion,
        preferences: ReaderPreferences = .default,
        entries: [LibraryEntry] = []
    ) {
        self.version = version
        self.preferences = preferences
        self.entries = Self.normalizedEntries(entries)
    }

    enum CodingKeys: String, CodingKey {
        case version
        case preferences
        case entries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        let preferences = try container.decodeIfPresent(StartupReaderPreferencesDecoder.self, forKey: .preferences)?.preferences ?? .default
        let rawEntries = try LossyArrayCoding.decodeIfPresent(
            LibraryEntry.self,
            from: container,
            forKey: .entries
        ) ?? []
        self.init(version: version, preferences: preferences, entries: rawEntries)
    }

    private static func normalizedEntries(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        var seenPaths: Set<String> = []
        var deduplicated: [LibraryEntry] = []
        for entry in entries {
            if seenPaths.insert(entry.filePath).inserted {
                deduplicated.append(entry)
            }
        }
        deduplicated.sort { lhs, rhs in
            lhs.lastOpenedISO > rhs.lastOpenedISO
        }
        return Array(deduplicated.prefix(LibraryEntry.maxRecentEntries))
    }
}
