import Foundation
import os
import ReaderCore
import UniformTypeIdentifiers

/// Supported Uniform Type Identifiers for macOS file importer and SwiftUI drag-and-drop intake.
public enum ReaderDocumentTypes: Sendable {
    /// EPUB book container type (`org.idpf.epub-container`).
    public static let epub: UTType = UTType.epub

    /// PDF document type (`com.adobe.pdf`).
    public static let pdf: UTType = UTType.pdf

    /// Content types accepted by SwiftUI `.fileImporter(isPresented:allowedContentTypes:...)`.
    public static let supportedContentTypes: [UTType] = [epub, pdf]

    /// Content types accepted by SwiftUI `.onDrop(of:isTargeted:perform:)` when handling `NSItemProvider`s.
    public static let dropContentTypes: [UTType] = [.fileURL, epub, pdf]
}

/// Origin of a document open request entering ``ReaderAppSession``.
public enum DocumentIntakeSource: String, Hashable, Sendable {
    case commandLine
    case finderOpen
    case fileImporter
    case dragAndDrop
    case direct
}

/// Typed validation and intake errors reported for invalid URLs, files, importer failures, or drops.
public enum DocumentIntakeError: Error, Hashable, Sendable, LocalizedError {
    case emptyPath
    case unsupportedURL(String)
    case unsupportedFileType(path: String, fileExtension: String)
    case fileNotFound(path: String)
    case directoryNotSupported(path: String)
    case fileNotReadable(path: String)
    case importerFailed(message: String)
    case dropFailed(message: String)
    case sessionShutDown

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "Select an EPUB or PDF file to open."
        case let .unsupportedURL(raw):
            return "Only local EPUB and PDF files can be opened (received '\(raw)')."
        case let .unsupportedFileType(path, fileExtension):
            let name = Self.displayFileName(forPath: path)
            if fileExtension.isEmpty {
                return "'\(name)' is not a supported file. Choose an EPUB or PDF document."
            }
            return "'\(name)' (.\(fileExtension)) is not supported. Choose an EPUB or PDF document."
        case let .fileNotFound(path):
            return "The file '\(Self.displayFileName(forPath: path))' could not be found."
        case let .directoryNotSupported(path):
            return "'\(Self.displayFileName(forPath: path))' is a folder. Choose an EPUB or PDF file."
        case let .fileNotReadable(path):
            return "The file '\(Self.displayFileName(forPath: path))' could not be read."
        case let .importerFailed(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Could not open the selected file." : trimmed
        case let .dropFailed(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Drop a local EPUB or PDF file to open it." : trimmed
        case .sessionShutDown:
            return "Cannot open a document after the reader session has shut down."
        }
    }

    private static func displayFileName(forPath path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }
}

/// Outcome of validating and dispatching one or more document URLs through ``ReaderAppSession``.
public enum DocumentIntakeResult: Equatable, Sendable {
    /// A supported document was accepted and forwarded to ``AppModel``.
    ///
    /// Because `desktop_reader.worker` hosts a single active document, any additional URLs in the
    /// same batch are recorded in `skippedURLs` (with any validation failures in `skippedErrors`).
    case accepted(url: URL, skippedURLs: [URL], skippedErrors: [DocumentIntakeError])

    /// The user dismissed a file picker or no URLs were supplied; no error was recorded.
    case cancelled

    /// No supplied URL could be opened; the primary validation or intake error is reported.
    case rejected(DocumentIntakeError)

    public var acceptedURL: URL? {
        if case let .accepted(url, _, _) = self {
            return url
        }
        return nil
    }

    public var error: DocumentIntakeError? {
        if case let .rejected(error) = self {
            return error
        }
        return nil
    }

    public var isAccepted: Bool {
        acceptedURL != nil
    }
}

/// Result of validating a batch of candidate URLs before forwarding the winning document to ``AppModel``.
public struct DocumentBatchValidation: Equatable, Sendable {
    public let acceptedURL: URL?
    public let skippedURLs: [URL]
    public let errors: [DocumentIntakeError]

    public init(
        acceptedURL: URL?,
        skippedURLs: [URL] = [],
        errors: [DocumentIntakeError] = []
    ) {
        self.acceptedURL = acceptedURL
        self.skippedURLs = skippedURLs
        self.errors = errors
    }
}

/// Validates local EPUB/PDF file URLs before queuing or opening them in the reader session.
public protocol DocumentIntakeValidating: Sendable {
    /// Validates a single URL and returns a standardized local file URL when supported.
    func validate(_ url: URL) -> Result<URL, DocumentIntakeError>
}

public extension DocumentIntakeValidating {
    /// Validates a batch of candidate URLs for the single-document reader.
    ///
    /// Selects the first valid supported EPUB or PDF URL, preserving any extra or unsupported URLs
    /// in `skippedURLs` and any per-item validation failures in `errors`.
    func validateBatch(_ urls: [URL]) -> DocumentBatchValidation {
        var accepted: URL?
        var skippedURLs: [URL] = []
        var errors: [DocumentIntakeError] = []

        for url in urls {
            switch validate(url) {
            case let .success(validURL):
                if accepted == nil {
                    accepted = validURL
                } else {
                    skippedURLs.append(validURL)
                }
            case let .failure(error):
                skippedURLs.append(url)
                errors.append(error)
            }
        }

        return DocumentBatchValidation(
            acceptedURL: accepted,
            skippedURLs: skippedURLs,
            errors: errors
        )
    }
}

/// Lightweight URL-only validator checking `file://` scheme and `.epub`/`.pdf` extension without
/// touching the filesystem. Useful for unit tests using synthetic document paths with mocked services.
public struct SyntacticDocumentIntakeValidator: DocumentIntakeValidating {
    public init() {}

    public func validate(_ url: URL) -> Result<URL, DocumentIntakeError> {
        guard url.isFileURL else {
            return .failure(.unsupportedURL(url.absoluteString))
        }
        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPath)
        }
        let ext = standardized.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ext == DocumentFormat.epub.rawValue || ext == DocumentFormat.pdf.rawValue else {
            return .failure(.unsupportedFileType(path: path, fileExtension: ext))
        }
        let accepted = (url.path == standardized.path && url.absoluteString == standardized.absoluteString)
            ? url
            : standardized
        return .success(accepted)
    }
}

/// Production validator verifying `file://` scheme, `.epub`/`.pdf` extension (following symlinks
/// when the link itself lacks an extension), existence, regular-file status, and readability.
public struct FileSystemDocumentIntakeValidator: DocumentIntakeValidating {
    public init() {}

    public func validate(_ url: URL) -> Result<URL, DocumentIntakeError> {
        guard url.isFileURL else {
            return .failure(.unsupportedURL(url.absoluteString))
        }

        let standardized = url.standardizedFileURL
        let path = standardized.path
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyPath)
        }

        // Start security-scoped access on the original incoming URL BEFORE resolving symlinks
        // or probing the filesystem on its target.
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let fileManager = FileManager.default
        let resolvedURL = standardized.resolvingSymlinksInPath()
        let rawExtension = standardized.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedExtension = resolvedURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let hasSupportedExtension = Self.isSupportedExtension(rawExtension)
            || Self.isSupportedExtension(resolvedExtension)

        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
        if exists && isDirectory.boolValue {
            return .failure(.directoryNotSupported(path: path))
        }
        guard hasSupportedExtension else {
            let reportedExt = rawExtension.isEmpty ? resolvedExtension : rawExtension
            return .failure(.unsupportedFileType(path: path, fileExtension: reportedExt))
        }
        guard exists else {
            return .failure(.fileNotFound(path: path))
        }
        guard fileManager.isReadableFile(atPath: path) else {
            return .failure(.fileNotReadable(path: path))
        }

        let accepted = (url.path == standardized.path && url.absoluteString == standardized.absoluteString)
            ? url
            : standardized
        return .success(accepted)
    }

    private static func isSupportedExtension(_ ext: String) -> Bool {
        ext == DocumentFormat.epub.rawValue || ext == DocumentFormat.pdf.rawValue
    }
}

/// Swift 6 concurrency-safe extractor for macOS `NSItemProvider` file-URL drops.
enum DropItemProviderLoader {
    private static let supportedTypeIdentifiers: [String] = [
        UTType.fileURL.identifier,
        ReaderDocumentTypes.epub.identifier,
        ReaderDocumentTypes.pdf.identifier,
    ]

    static func canAccept(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { provider in
            supportedTypeIdentifiers.contains { provider.hasItemConformingToTypeIdentifier($0) }
        }
    }

    @MainActor
    static func extractURLs(from providers: [NSItemProvider]) async -> [URL] {
        var extracted: [URL] = []
        for provider in providers {
            if let url = await loadFileURL(from: provider) {
                extracted.append(url)
            }
        }
        return extracted
    }

    @MainActor
    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadItemURL(from: provider, typeIdentifier: UTType.fileURL.identifier) {
                return url
            }
        }
        for fallbackIdentifier in [ReaderDocumentTypes.epub.identifier, ReaderDocumentTypes.pdf.identifier] {
            if provider.hasItemConformingToTypeIdentifier(fallbackIdentifier) {
                if let url = await loadItemURL(from: provider, typeIdentifier: fallbackIdentifier) {
                    return url
                }
            }
        }
        return nil
    }

    @MainActor
    private static func loadItemURL(
        from provider: NSItemProvider,
        typeIdentifier: String
    ) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let resolved = Self.coerceURL(from: item)
                continuation.resume(returning: resolved)
            }
        }
    }

    private static func coerceURL(from item: (any NSSecureCoding)?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let nsURL = item as? NSURL {
            return nsURL as URL
        }
        if let data = item as? Data {
            if let url = URL(dataRepresentation: data, relativeTo: nil) {
                return url
            }
            if let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty,
               let url = URL(string: text)
            {
                return url
            }
        }
        if let text = item as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
                return url
            }
            if trimmed.hasPrefix("/") {
                return URL(fileURLWithPath: trimmed)
            }
        }
        return nil
    }
}

/// Tracks OS security-scoped file URLs acquired from `.fileImporter` or external drops so every
/// active scope is balanced on replacement, failed open, shutdown, or deallocation.
///
/// Tracks both each incoming standardized path and its symlink-resolved real path (resolved only
/// after `startAccessingSecurityScopedResource()` succeeds) so worker-returned canonical target
/// paths match accurately and release the original scoped `URL` exactly once when no longer retained.
final class SecurityScopedAccessTracker: Sendable {
    private struct ScopedEntry {
        let id: UUID
        let originalURL: URL
        let matchPaths: Set<String>
    }

    private let activeEntries = OSAllocatedUnfairLock<[UUID: ScopedEntry]>(initialState: [:])

    init() {}

    deinit {
        releaseAll()
    }

    /// Acquires security-scoped access on the original `url` if granted by macOS and not already held.
    func acquireScope(for url: URL) {
        guard url.isFileURL else { return }
        let standardizedPath = url.standardizedFileURL.path
        guard !standardizedPath.isEmpty else { return }

        let alreadyHeld = activeEntries.withLock { table in
            table.values.contains { $0.matchPaths.contains(standardizedPath) }
        }
        if alreadyHeld {
            return
        }

        guard url.startAccessingSecurityScopedResource() else {
            return
        }

        // Resolve symlinks only after security-scoped access has been started on the original URL.
        let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let matchPaths: Set<String> = resolvedPath.isEmpty
            ? [standardizedPath]
            : [standardizedPath, resolvedPath]

        let shouldStopDuplicate: Bool = activeEntries.withLock { table in
            if table.values.contains(where: { $0.matchPaths.contains(standardizedPath) }) {
                return true
            }
            let id = UUID()
            table[id] = ScopedEntry(id: id, originalURL: url, matchPaths: matchPaths)
            return false
        }
        if shouldStopDuplicate {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Releases every active security-scoped resource whose standardized and symlink-resolved paths
    /// do not intersect `retainedPaths`.
    func reconcile(keepingPaths retainedPaths: Set<String>) {
        let normalizedKeep = Self.expandRetentionPaths(retainedPaths)
        let toRelease: [URL] = activeEntries.withLock { table in
            var released: [URL] = []
            for (id, entry) in table where entry.matchPaths.isDisjoint(with: normalizedKeep) {
                table.removeValue(forKey: id)
                released.append(entry.originalURL)
            }
            return released
        }
        for staleURL in toRelease {
            staleURL.stopAccessingSecurityScopedResource()
        }
    }

    /// Acquires security-scoped access for `url` if granted by macOS and releases any stale scopes
    /// other than `url` and `retainedPaths`.
    func retainScope(for url: URL, keepingPaths retainedPaths: Set<String>) {
        acquireScope(for: url)
        var keep = retainedPaths
        keep.insert(url.standardizedFileURL.path)
        reconcile(keepingPaths: keep)
    }

    /// Returns all known canonical paths (standardized + symlink-resolved) associated with any
    /// currently held scope matching `path`.
    func knownMatchPaths(for path: String) -> Set<String> {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return activeEntries.withLock { table in
            var result: Set<String> = [standardized]
            for entry in table.values where entry.matchPaths.contains(standardized) {
                result.formUnion(entry.matchPaths)
            }
            return result
        }
    }

    /// Number of currently held security-scoped resources (for deterministic diagnostics/tests).
    var activeScopeCount: Int {
        activeEntries.withLock { $0.count }
    }

    func releaseAll() {
        let urls: [URL] = activeEntries.withLock { table in
            let all = table.values.map(\.originalURL)
            table.removeAll(keepingCapacity: false)
            return all
        }
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private static func expandRetentionPaths(_ paths: Set<String>) -> Set<String> {
        var expanded: Set<String> = []
        for raw in paths where !raw.isEmpty {
            let standardized = URL(fileURLWithPath: raw).standardizedFileURL
            expanded.insert(standardized.path)
            let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL.path
            if !resolved.isEmpty {
                expanded.insert(resolved)
            }
        }
        return expanded
    }
}
