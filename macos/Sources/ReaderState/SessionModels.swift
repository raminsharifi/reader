import Foundation
import Observation
import ReaderCore

/// Session bootstrap lifecycle state for the background worker connection.
public enum BootstrapState: Hashable, Sendable {
    case idle
    case bootstrapping
    case ready
    case failed(ReaderError)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isBootstrapping: Bool {
        if case .bootstrapping = self { return true }
        return false
    }

    public var failureError: ReaderError? {
        if case let .failed(error) = self { return error }
        return nil
    }
}

/// Observable user preferences state synchronized with `LibraryServicing`.
@MainActor
@Observable
public final class PreferencesModel {
    public private(set) var current: ReaderPreferences
    public private(set) var isSaving: Bool = false
    public private(set) var lastSaveError: ReaderError?

    public init(initial: ReaderPreferences = .default) {
        self.current = initial
    }

    public var theme: ReaderTheme { current.theme }
    public var fontSize: Int { current.clampedFontSize }
    public var activeVoice: String { current.activeVoice }
    public var speed: Double { current.clampedSpeed }
    public var volume: Double { current.clampedVolume }
    public var autoAdvanceSections: Bool { current.autoAdvanceSections }
    public var autoOCRScannedPDF: Bool { current.autoOCRScannedPDF }
    public var pdfViewMode: PDFViewMode { current.pdfViewMode }
    public var speechTarget: SpeechTarget { current.speechTarget }

    func replace(_ preferences: ReaderPreferences) {
        current = preferences
        lastSaveError = nil
    }

    func apply(_ patch: PreferencesPatch) {
        current = current.applying(patch)
    }

    func apply(_ speechUpdate: SpeechPreferencesUpdate) {
        current = current.applying(speechUpdate)
    }

    func setSaving(_ saving: Bool) {
        isSaving = saving
    }

    func setSaveError(_ error: ReaderError?) {
        lastSaveError = error
    }
}

/// Observable library state owning recent documents and active document bookmarks.
@MainActor
@Observable
public final class LibraryModel {
    public private(set) var recent: [LibraryEntry] = []
    public private(set) var bookmarks: [BookmarkEntry] = []
    public private(set) var isMutatingRecent: Bool = false
    public private(set) var isMutatingBookmarks: Bool = false
    public private(set) var error: ReaderError?

    public init() {}

    public var featuredRecent: LibraryEntry? {
        recent.first
    }

    public var secondaryRecent: [LibraryEntry] {
        Array(recent.dropFirst())
    }

    public var hasRecentDocuments: Bool {
        !recent.isEmpty
    }

    func setRecent(_ entries: [LibraryEntry]) {
        recent = entries
    }

    func removeRecentLocally(path: String) {
        recent.removeAll { $0.filePath == path }
    }

    func updateRecentPosition(path: String, position: ReadingPosition) {
        guard let index = recent.firstIndex(where: { $0.filePath == path }) else {
            return
        }
        recent[index] = recent[index].updatingPosition(position)
    }

    func updateRecentBookmarks(path: String, bookmarks updatedBookmarks: [BookmarkEntry]) {
        guard let index = recent.firstIndex(where: { $0.filePath == path }) else {
            return
        }
        recent[index] = recent[index].updatingBookmarks(updatedBookmarks)
    }

    func setBookmarks(_ entries: [BookmarkEntry]) {
        bookmarks = entries
    }

    func setMutatingRecent(_ mutating: Bool) {
        isMutatingRecent = mutating
    }

    func setMutatingBookmarks(_ mutating: Bool) {
        isMutatingBookmarks = mutating
    }

    func setError(_ error: ReaderError?) {
        self.error = error
    }
}

/// Observable state for the single active document, its section/chunk cursor, TOC, and speech queue.
@MainActor
@Observable
public final class DocumentModel {
    public private(set) var activeDocument: OpenedDocument?
    public private(set) var position: ReadingPosition = .start
    public private(set) var highlightedChunkIndex: Int?
    public private(set) var isOpening: Bool = false
    public private(set) var openingPath: String?
    public private(set) var queuedOpenPath: String?
    public private(set) var openError: ReaderError?
    public private(set) var positionSaveError: ReaderError?

    public init() {}

    public var hasDocument: Bool {
        activeDocument != nil
    }

    public var hasSections: Bool {
        !(activeDocument?.sections.isEmpty ?? true)
    }

    public var isPDF: Bool {
        activeDocument?.isPDF ?? false
    }

    public var sectionCount: Int {
        activeDocument?.sections.count ?? 0
    }

    public var currentSection: DocumentSection? {
        activeDocument?.section(at: position.sectionIndex)
    }

    public var currentChunks: [SpeechChunk] {
        currentSection?.chunks ?? []
    }

    public var currentChunk: SpeechChunk? {
        activeDocument?.chunk(at: position)
    }

    public var toc: [TOCEntry] {
        activeDocument?.toc ?? []
    }

    public var flattenedTOC: [TOCEntry] {
        toc.flattenedTOC()
    }

    public var activeTOCEntry: TOCEntry? {
        guard hasSections else { return nil }
        return toc.firstTOCEntry(forSection: position.sectionIndex)
    }

    public var sectionProgressText: String {
        guard let doc = activeDocument, !doc.sections.isEmpty else {
            return ""
        }
        let label = doc.isPDF ? "Page" : "Chapter"
        return "\(label) \(position.sectionIndex + 1) of \(doc.sections.count)"
    }

    public var documentDetailsText: String {
        guard let doc = activeDocument else { return "" }
        let count = doc.sections.count
        let unit = count == 1 ? doc.format.sectionUnitSingular : doc.format.sectionUnitPlural
        return "\(doc.format.displayName) · \(count) \(unit)"
    }

    public var queueCountText: String {
        let total = currentChunks.count
        let current = total > 0 ? position.chunkIndex + 1 : 0
        return "\(current) / \(total)"
    }

    public var sectionProgressFraction: Double {
        let total = currentChunks.count
        guard total > 0 else { return 0.0 }
        return min(max(Double(position.chunkIndex + 1) / Double(total), 0.0), 1.0)
    }

    public var canNavigatePreviousSection: Bool {
        guard !isOpening, hasSections else { return false }
        return position.sectionIndex > 0
    }

    public var canNavigateNextSection: Bool {
        guard !isOpening, hasSections else { return false }
        return position.sectionIndex + 1 < sectionCount
    }

    public var suggestedExportFilename: String {
        let rawTitle = currentSection?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sanitized = (rawTitle.isEmpty ? "section" : rawTitle).replacingOccurrences(of: "/", with: "_")
        return "\(sanitized).wav"
    }

    func setOpening(path: String?) {
        isOpening = path != nil
        openingPath = path
    }

    func setQueuedOpenPath(_ path: String?) {
        queuedOpenPath = path
    }

    func setOpenError(_ error: ReaderError?) {
        openError = error
    }

    func setPositionSaveError(_ error: ReaderError?) {
        positionSaveError = error
    }

    func setActiveDocument(_ document: OpenedDocument) {
        activeDocument = document
        openError = nil
        positionSaveError = nil
    }

    func clearActiveDocument() {
        activeDocument = nil
        position = .start
        highlightedChunkIndex = nil
        isOpening = false
        openingPath = nil
        positionSaveError = nil
    }

    func updateBookmarks(_ bookmarks: [BookmarkEntry]) {
        guard let activeDocument else { return }
        self.activeDocument = activeDocument.updatingBookmarks(bookmarks)
    }

    func replaceSection(at index: Int, with section: DocumentSection) throws(ReaderError) {
        guard let activeDocument else {
            throw .documentChanged(expected: nil, message: "No active document is loaded.")
        }
        self.activeDocument = try activeDocument.replacingSection(at: index, with: section)
    }

    func setPosition(_ newPosition: ReadingPosition, highlight: Bool) {
        guard let activeDocument else {
            position = .start
            highlightedChunkIndex = nil
            return
        }
        let clamped = activeDocument.clampedPosition(newPosition)
        position = clamped
        let hasChunks = !(activeDocument.section(at: clamped.sectionIndex)?.chunks.isEmpty ?? true)
        highlightedChunkIndex = (highlight && hasChunks) ? clamped.chunkIndex : nil
    }

    func setHighlightedChunk(_ chunkIndex: Int?) {
        guard let chunkIndex, currentChunks.indices.contains(chunkIndex) else {
            highlightedChunkIndex = nil
            return
        }
        highlightedChunkIndex = chunkIndex
    }

    func clearHighlight() {
        highlightedChunkIndex = nil
    }
}
