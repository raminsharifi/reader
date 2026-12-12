import Foundation

/// Visual block classification matching `desktop_reader.models.BlockKind`.
public enum ParagraphKind: String, Hashable, Codable, Sendable, CaseIterable {
    case heading = "heading"
    case paragraph = "paragraph"
    case quote = "quote"
    case listItem = "list_item"
    case caption = "caption"
    case ocr = "ocr"

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let value = ParagraphKind(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported paragraph kind '\(raw)'."
            )
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A single sentence-bounded speech chunk inside a ``DocumentSection``.
public struct SpeechChunk: Hashable, Codable, Sendable, Identifiable {
    public let index: Int
    public let text: String
    public let isOCR: Bool

    public var id: Int { index }

    public init(index: Int = 0, text: String, isOCR: Bool = false) {
        self.index = max(0, index)
        self.text = text
        self.isOCR = isOCR
    }

    enum CodingKeys: String, CodingKey {
        case text
        case isOCR = "is_ocr"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.index = 0
        self.text = try container.decode(String.self, forKey: .text)
        self.isOCR = try container.decodeIfPresent(Bool.self, forKey: .isOCR) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(isOCR, forKey: .isOCR)
    }

    func indexed(at position: Int) -> SpeechChunk {
        SpeechChunk(index: position, text: text, isOCR: isOCR)
    }
}

/// Compact paragraph block referencing section chunks by index, storing literal text only when unchunked.
///
/// Mirrors `worker.section_payload()` and `ReaderView::setSection()`:
/// - When ``chunkIndices`` is non-empty, ``unchunkedText`` is stored as `""` and full display text is
///   reconstructed on demand by joining referenced chunks with a single ASCII space (`" "`).
/// - When ``chunkIndices`` is empty (e.g., non-spoken figure captions), ``unchunkedText`` preserves the literal text.
public struct ParagraphBlock: Hashable, Codable, Sendable, Identifiable {
    public let index: Int
    public let kind: ParagraphKind
    public let headingLevel: Int
    public let chunkIndices: [Int]
    public let unchunkedText: String

    public var id: Int { index }

    public init(
        index: Int = 0,
        kind: ParagraphKind = .paragraph,
        headingLevel: Int = 0,
        chunkIndices: [Int] = [],
        unchunkedText: String = ""
    ) {
        self.index = max(0, index)
        self.kind = kind
        self.headingLevel = max(0, headingLevel)
        self.chunkIndices = chunkIndices
        self.unchunkedText = chunkIndices.isEmpty ? unchunkedText : ""
    }

    public var isChunked: Bool {
        !chunkIndices.isEmpty
    }

    /// Clamped heading level (`1...6`, defaulting to `2` if unspecified) for `.heading` blocks, else `nil`.
    public var effectiveHeadingLevel: Int? {
        guard kind == .heading else { return nil }
        let raw = headingLevel > 0 ? headingLevel : 2
        return min(max(raw, 1), 6)
    }

    /// Reconstructs display text from referenced chunks, or returns ``unchunkedText`` for unchunked blocks.
    public func text(using chunks: [SpeechChunk]) -> String {
        guard !chunkIndices.isEmpty else {
            return unchunkedText
        }
        return chunkIndices
            .compactMap { idx in chunks.indices.contains(idx) ? chunks[idx].text : nil }
            .joined(separator: " ")
    }

    /// Returns the referenced ``SpeechChunk`` values in display order.
    public func referencedChunks(from chunks: [SpeechChunk]) -> [SpeechChunk] {
        chunkIndices.compactMap { idx in
            chunks.indices.contains(idx) ? chunks[idx] : nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case headingLevel = "heading_level"
        case chunkIndices = "chunk_indices"
        case unchunkedText = "text"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(ParagraphKind.self, forKey: .kind) ?? .paragraph
        let headingLevel = try container.decodeIfPresent(Int.self, forKey: .headingLevel) ?? 0
        guard headingLevel >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .headingLevel,
                in: container,
                debugDescription: "ParagraphBlock 'heading_level' must be non-negative."
            )
        }
        let chunkIndices = try container.decodeIfPresent([Int].self, forKey: .chunkIndices) ?? []
        let rawText = try container.decodeIfPresent(String.self, forKey: .unchunkedText) ?? ""
        self.init(
            index: 0,
            kind: kind,
            headingLevel: headingLevel,
            chunkIndices: chunkIndices,
            unchunkedText: rawText
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(headingLevel, forKey: .headingLevel)
        try container.encode(chunkIndices, forKey: .chunkIndices)
        try container.encode(chunkIndices.isEmpty ? unchunkedText : "", forKey: .unchunkedText)
    }

    func indexed(at position: Int) -> ParagraphBlock {
        ParagraphBlock(
            index: position,
            kind: kind,
            headingLevel: headingLevel,
            chunkIndices: chunkIndices,
            unchunkedText: unchunkedText
        )
    }
}

/// Recursive table-of-contents / PDF outline node (`desktop_reader.models.TocEntry`).
public struct TOCEntry: Hashable, Codable, Sendable {
    public let title: String
    public let sectionIndex: Int
    public let level: Int
    public let children: [TOCEntry]

    public init(
        title: String,
        sectionIndex: Int,
        level: Int = 0,
        children: [TOCEntry] = []
    ) {
        self.title = title
        self.sectionIndex = max(0, sectionIndex)
        self.level = max(0, level)
        self.children = children
    }

    /// Pre-order flattened list including this node and all descendants.
    public func flattened() -> [TOCEntry] {
        var result: [TOCEntry] = [self]
        for child in children {
            result.append(contentsOf: child.flattened())
        }
        return result
    }

    /// Returns the first entry in pre-order matching `sectionIndex`.
    public func firstEntry(forSection targetSectionIndex: Int) -> TOCEntry? {
        if sectionIndex == targetSectionIndex {
            return self
        }
        for child in children {
            if let match = child.firstEntry(forSection: targetSectionIndex) {
                return match
            }
        }
        return nil
    }

    /// Total number of nodes in this subtree including `self`.
    public var nodeCount: Int {
        1 + children.reduce(0) { $0 + $1.nodeCount }
    }

    /// Maximum depth of this subtree (`1` for a leaf node).
    public var maxDepth: Int {
        guard !children.isEmpty else { return 1 }
        return 1 + (children.map(\.maxDepth).max() ?? 0)
    }

    enum CodingKeys: String, CodingKey {
        case title
        case sectionIndex = "section_index"
        case level
        case children
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let title = try container.decode(String.self, forKey: .title)
        let sectionIndex = try container.decode(Int.self, forKey: .sectionIndex)
        guard sectionIndex >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .sectionIndex,
                in: container,
                debugDescription: "TOCEntry 'section_index' must be non-negative."
            )
        }
        let level = try container.decodeIfPresent(Int.self, forKey: .level) ?? 0
        guard level >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .level,
                in: container,
                debugDescription: "TOCEntry 'level' must be non-negative."
            )
        }
        let children = try container.decodeIfPresent([TOCEntry].self, forKey: .children) ?? []
        self.title = title
        self.sectionIndex = sectionIndex
        self.level = level
        self.children = children
    }
}

public extension Array where Element == TOCEntry {
    func flattenedTOC() -> [TOCEntry] {
        flatMap { $0.flattened() }
    }

    func firstTOCEntry(forSection sectionIndex: Int) -> TOCEntry? {
        for entry in self {
            if let match = entry.firstEntry(forSection: sectionIndex) {
                return match
            }
        }
        return nil
    }
}

/// One logical unit of a document: an EPUB chapter or a PDF page (`worker.section_payload`).
public struct DocumentSection: Hashable, Codable, Sendable, Identifiable {
    public let index: Int
    public let title: String
    public let pageNumber: Int?
    public let paragraphs: [ParagraphBlock]
    public let chunks: [SpeechChunk]
    public let needsOCR: Bool
    public let ocrApplied: Bool

    public var id: Int { index }

    public init(
        index: Int,
        title: String,
        pageNumber: Int? = nil,
        paragraphs: [ParagraphBlock] = [],
        chunks: [SpeechChunk] = [],
        needsOCR: Bool = false,
        ocrApplied: Bool = false
    ) {
        self.index = max(0, index)
        self.title = title
        self.pageNumber = pageNumber
        self.paragraphs = paragraphs.enumerated().map { offset, block in block.indexed(at: offset) }
        self.chunks = chunks.enumerated().map { offset, chunk in chunk.indexed(at: offset) }
        self.needsOCR = needsOCR
        self.ocrApplied = ocrApplied
    }

    public func text(for paragraph: ParagraphBlock) -> String {
        paragraph.text(using: chunks)
    }

    public func paragraphText(at paragraphIndex: Int) -> String? {
        guard paragraphs.indices.contains(paragraphIndex) else {
            return nil
        }
        return paragraphs[paragraphIndex].text(using: chunks)
    }

    /// Plain-text projection matching `DocumentSection.plain_text` in `models.py`.
    public var plainText: String {
        paragraphs
            .map { $0.text(using: chunks) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    public var totalChunks: Int {
        chunks.count
    }

    /// Total Unicode code point count across all speech chunks, matching Python's `DocumentSection.char_count`.
    public var characterCount: Int {
        chunks.reduce(0) { $0 + $1.text.unicodeScalars.count }
    }

    public var recognizedOCRChunkCount: Int {
        chunks.reduce(0) { $0 + ($1.isOCR ? 1 : 0) }
    }

    public var hasReadableText: Bool {
        !chunks.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case index
        case title
        case pageNumber = "page_number"
        case paragraphs
        case chunks
        case needsOCR = "needs_ocr"
        case ocrApplied = "ocr_applied"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let index = try container.decode(Int.self, forKey: .index)
        guard index >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .index,
                in: container,
                debugDescription: "DocumentSection 'index' must be non-negative."
            )
        }
        let title = try container.decode(String.self, forKey: .title)
        let pageNumber = try container.decodeIfPresent(Int.self, forKey: .pageNumber)
        if let pageNumber, pageNumber < 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .pageNumber,
                in: container,
                debugDescription: "DocumentSection 'page_number' must be non-negative when present."
            )
        }
        let rawParagraphs = try container.decodeIfPresent([ParagraphBlock].self, forKey: .paragraphs) ?? []
        let rawChunks = try container.decodeIfPresent([SpeechChunk].self, forKey: .chunks) ?? []
        let needsOCR = try container.decodeIfPresent(Bool.self, forKey: .needsOCR) ?? false
        let ocrApplied = try container.decodeIfPresent(Bool.self, forKey: .ocrApplied) ?? false

        for (paragraphOffset, block) in rawParagraphs.enumerated() {
            for chunkIndex in block.chunkIndices {
                guard rawChunks.indices.contains(chunkIndex) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .paragraphs,
                        in: container,
                        debugDescription: "Paragraph \(paragraphOffset) references out-of-bounds chunk index \(chunkIndex) (chunks count: \(rawChunks.count))."
                    )
                }
            }
        }

        self.init(
            index: index,
            title: title,
            pageNumber: pageNumber,
            paragraphs: rawParagraphs,
            chunks: rawChunks,
            needsOCR: needsOCR,
            ocrApplied: ocrApplied
        )
    }
}

/// Full-text search hit pointing to a section and chunk (`desktop_reader.models.SearchHit`).
public struct SearchHit: Hashable, Codable, Sendable {
    public let sectionIndex: Int
    public let sectionTitle: String
    public let chunkIndex: Int
    public let snippet: String

    public init(
        sectionIndex: Int,
        sectionTitle: String,
        chunkIndex: Int,
        snippet: String
    ) {
        self.sectionIndex = max(0, sectionIndex)
        self.sectionTitle = sectionTitle
        self.chunkIndex = max(0, chunkIndex)
        self.snippet = snippet
    }

    public var position: ReadingPosition {
        ReadingPosition(sectionIndex: sectionIndex, chunkIndex: chunkIndex)
    }

    enum CodingKeys: String, CodingKey {
        case sectionIndex = "section_index"
        case sectionTitle = "section_title"
        case chunkIndex = "chunk_index"
        case snippet
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sectionIndex = try container.decode(Int.self, forKey: .sectionIndex)
        let chunkIndex = try container.decode(Int.self, forKey: .chunkIndex)
        guard sectionIndex >= 0, chunkIndex >= 0 else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "SearchHit indices must be non-negative."
                )
            )
        }
        self.sectionIndex = sectionIndex
        self.sectionTitle = try container.decode(String.self, forKey: .sectionTitle)
        self.chunkIndex = chunkIndex
        self.snippet = try container.decode(String.self, forKey: .snippet)
    }
}

/// Active opened document returned by the `open` worker operation, preserving active ``DocumentID``.
public struct OpenedDocument: Hashable, Codable, Sendable, Identifiable {
    public let id: DocumentID
    public let path: String
    public let title: String
    public let author: String
    public let publisher: String
    public let format: DocumentFormat
    public let language: String
    public let coverImageData: Data?
    public let sections: [DocumentSection]
    public let toc: [TOCEntry]
    public let entry: LibraryEntry
    public let recent: [LibraryEntry]

    public init(
        id: DocumentID,
        path: String,
        title: String,
        author: String = "Unknown Author",
        publisher: String = "",
        format: DocumentFormat,
        language: String = "en",
        coverImageData: Data? = nil,
        sections: [DocumentSection],
        toc: [TOCEntry] = [],
        entry: LibraryEntry,
        recent: [LibraryEntry] = []
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.author = author
        self.publisher = publisher
        self.format = format
        self.language = language
        self.coverImageData = (coverImageData?.isEmpty == true) ? nil : coverImageData
        self.sections = sections
        self.toc = toc
        self.entry = entry
        self.recent = recent
    }

    public var isPDF: Bool {
        format == .pdf
    }

    public var totalSections: Int {
        sections.count
    }

    public var totalChunks: Int {
        sections.reduce(0) { $0 + $1.totalChunks }
    }

    public var normalizedSpeechLanguage: String {
        SpeechTarget.normalizeSpeechLanguage(language)
    }

    public func section(at index: Int) -> DocumentSection? {
        guard sections.indices.contains(index) else { return nil }
        return sections[index]
    }

    public func chunk(at position: ReadingPosition) -> SpeechChunk? {
        guard let section = section(at: position.sectionIndex),
              section.chunks.indices.contains(position.chunkIndex) else {
            return nil
        }
        return section.chunks[position.chunkIndex]
    }

    /// Clamps a position into valid section and chunk bounds matching `MainWindow::showSection`.
    public func clampedPosition(_ position: ReadingPosition) -> ReadingPosition {
        guard !sections.isEmpty else {
            return .start
        }
        let clampedSection = min(max(position.sectionIndex, 0), sections.count - 1)
        let chunkCount = sections[clampedSection].chunks.count
        let clampedChunk = chunkCount > 0
            ? min(max(position.chunkIndex, 0), chunkCount - 1)
            : 0
        return ReadingPosition(sectionIndex: clampedSection, chunkIndex: clampedChunk)
    }

    /// Computes the next or previous readable sentence position matching `MainWindow::nextSentence`.
    public func nextSentence(
        from position: ReadingPosition,
        delta: Int,
        crossSection: Bool
    ) -> ReadingPosition? {
        guard delta != 0, !sections.isEmpty else {
            return nil
        }
        guard sections.indices.contains(position.sectionIndex) else {
            return nil
        }
        let currentCount = sections[position.sectionIndex].chunks.count
        let (candidateChunk, overflow) = position.chunkIndex.addingReportingOverflow(delta)
        if !overflow && candidateChunk >= 0 && candidateChunk < currentCount {
            return ReadingPosition(sectionIndex: position.sectionIndex, chunkIndex: candidateChunk)
        }
        guard crossSection else {
            return nil
        }
        let step = delta > 0 ? 1 : -1
        var cursor = position.sectionIndex + step
        while cursor >= 0 && cursor < sections.count {
            let count = sections[cursor].chunks.count
            if count > 0 {
                return ReadingPosition(
                    sectionIndex: cursor,
                    chunkIndex: step > 0 ? 0 : count - 1
                )
            }
            cursor += step
        }
        return nil
    }

    /// Returns a copy with one section replaced (e.g., after an `ocr` operation).
    ///
    /// Rejects out-of-bounds indices and mismatched section indices (`updatedSection.index != index`)
    /// so stale or mismatched OCR responses cannot overwrite the wrong section.
    public func replacingSection(
        at index: Int,
        with updatedSection: DocumentSection
    ) throws(ReaderError) -> OpenedDocument {
        guard sections.indices.contains(index) else {
            throw .malformedPayload(
                detail: "Section index \(index) is out of bounds for document with \(sections.count) section(s)."
            )
        }
        guard updatedSection.index == index && sections[index].index == index else {
            throw .malformedPayload(
                detail: "OCR section index mismatch: expected \(index), received \(updatedSection.index)."
            )
        }
        var updatedSections = sections
        updatedSections[index] = updatedSection
        return OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: author,
            publisher: publisher,
            format: format,
            language: language,
            coverImageData: coverImageData,
            sections: updatedSections,
            toc: toc,
            entry: entry,
            recent: recent
        )
    }

    /// Returns a copy with updated bookmarks on ``entry``.
    public func updatingBookmarks(_ bookmarks: [BookmarkEntry]) -> OpenedDocument {
        OpenedDocument(
            id: id,
            path: path,
            title: title,
            author: author,
            publisher: publisher,
            format: format,
            language: language,
            coverImageData: coverImageData,
            sections: sections,
            toc: toc,
            entry: entry.updatingBookmarks(bookmarks),
            recent: recent
        )
    }

    enum CodingKeys: String, CodingKey {
        case id
        case path
        case title
        case author
        case publisher
        case format
        case language
        case cover
        case sections
        case toc
        case entry
        case recent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(DocumentID.self, forKey: .id)
        let path = try container.decode(String.self, forKey: .path)
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .path,
                in: container,
                debugDescription: "OpenedDocument 'path' must not be empty."
            )
        }
        let title = try container.decode(String.self, forKey: .title)
        let author = try container.decodeIfPresent(String.self, forKey: .author) ?? "Unknown Author"
        let publisher = try container.decodeIfPresent(String.self, forKey: .publisher) ?? ""
        let format = try container.decode(DocumentFormat.self, forKey: .format)
        let language = try container.decodeIfPresent(String.self, forKey: .language) ?? "en"

        let coverEncoded = try container.decodeIfPresent(String.self, forKey: .cover) ?? ""
        let coverData = try WireBase64Coding.decode(
            coverEncoded,
            field: CodingKeys.cover.rawValue,
            codingPath: container.codingPath + [CodingKeys.cover]
        )

        let sections = try container.decode([DocumentSection].self, forKey: .sections)
        let toc = try container.decodeIfPresent([TOCEntry].self, forKey: .toc) ?? []
        let entry = try container.decode(LibraryEntry.self, forKey: .entry)
        let recent = try LossyArrayCoding.decodeIfPresent(
            LibraryEntry.self,
            from: container,
            forKey: .recent
        ) ?? []

        self.init(
            id: id,
            path: path,
            title: title,
            author: author,
            publisher: publisher,
            format: format,
            language: language,
            coverImageData: coverData.isEmpty ? nil : coverData,
            sections: sections,
            toc: toc,
            entry: entry,
            recent: recent
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encode(title, forKey: .title)
        try container.encode(author, forKey: .author)
        try container.encode(publisher, forKey: .publisher)
        try container.encode(format, forKey: .format)
        try container.encode(language, forKey: .language)
        try container.encode(WireBase64Coding.encode(coverImageData), forKey: .cover)
        try container.encode(sections, forKey: .sections)
        try container.encode(toc, forKey: .toc)
        try container.encode(entry, forKey: .entry)
        try container.encode(recent, forKey: .recent)
    }
}
