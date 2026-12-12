import Foundation
import ReaderCore

/// High-level availability state of the library surface, driven by the app shell.
public enum LibraryAvailabilityState: Hashable, Sendable {
    /// Library metadata or the reader backend is initializing.
    case loading(message: String? = nil)
    /// Library is ready for opening, resuming, and managing recent documents.
    case ready
    /// Library or reader backend is temporarily unavailable.
    case unavailable(title: String, message: String, canRetry: Bool = false)

    public var isReady: Bool {
        if case .ready = self {
            return true
        }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self {
            return true
        }
        return false
    }

    public var isUnavailable: Bool {
        if case .unavailable = self {
            return true
        }
        return false
    }
}

/// Non-blocking recoverable error displayed inline in welcome or sidebar library surfaces.
public struct LibraryBannerError: Hashable, Sendable {
    public let title: String
    public let message: String
    public let canRetry: Bool
    public let canDismiss: Bool

    public init(
        title: String,
        message: String,
        canRetry: Bool = false,
        canDismiss: Bool = true
    ) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmedTitle.isEmpty ? "Unable to Complete Action" : trimmedTitle
        self.message = trimmedMessage.isEmpty ? "An unexpected library error occurred." : trimmedMessage
        self.canRetry = canRetry
        self.canDismiss = canDismiss
    }

    public init(
        error: ReaderError,
        title: String = "Unable to Complete Action",
        canRetry: Bool = false,
        canDismiss: Bool = true
    ) {
        self.init(
            title: title,
            message: error.errorDescription ?? "An unexpected library error occurred.",
            canRetry: canRetry,
            canDismiss: canDismiss
        )
    }
}

/// Immutable presentation input snapshot for ``LibraryWelcomeView`` and ``LibrarySidebarContentView``.
///
/// The app shell maps its session/model state into this value type without sharing mutable
/// session objects or business logic inside SwiftUI view bodies.
public struct LibraryViewState: Hashable, Sendable {
    public let entries: [LibraryEntry]
    public let availability: LibraryAvailabilityState
    public let activeDocumentPath: String?
    public let openingDocumentPath: String?
    public let openingDocumentTitle: String?
    public let removingDocumentPaths: Set<String>
    public let unavailableDocumentPaths: Set<String>
    public let coverImagesByPath: [String: Data]
    public let error: LibraryBannerError?

    public static let empty = LibraryViewState()

    public init(
        entries: [LibraryEntry] = [],
        availability: LibraryAvailabilityState = .ready,
        activeDocumentPath: String? = nil,
        openingDocumentPath: String? = nil,
        openingDocumentTitle: String? = nil,
        removingDocumentPaths: Set<String> = [],
        unavailableDocumentPaths: Set<String> = [],
        coverImagesByPath: [String: Data] = [:],
        error: LibraryBannerError? = nil
    ) {
        self.entries = Self.deduplicated(entries)
        self.availability = availability
        self.activeDocumentPath = Self.normalizedNonEmpty(activeDocumentPath)
        self.openingDocumentPath = Self.normalizedNonEmpty(openingDocumentPath)
        self.openingDocumentTitle = Self.normalizedNonEmpty(openingDocumentTitle)
        self.removingDocumentPaths = removingDocumentPaths
        self.unavailableDocumentPaths = unavailableDocumentPaths
        self.coverImagesByPath = coverImagesByPath.filter { !$0.value.isEmpty }
        self.error = error
    }

    /// Deduplicated entries preserving shell-provided order.
    public var uniqueEntries: [LibraryEntry] {
        entries
    }

    /// The top recent entry featured in the welcome hero card, or `nil` when the library is empty.
    public var featuredEntry: LibraryEntry? {
        entries.first
    }

    /// Remaining recent entries shown below the featured hero card on the welcome screen.
    public var remainingRecentEntries: [LibraryEntry] {
        guard entries.count > 1 else {
            return []
        }
        return Array(entries.dropFirst())
    }

    /// Whether a document open request is currently in flight.
    public var isOpeningDocument: Bool {
        openingDocumentPath != nil
    }

    /// Whether document opening actions are currently interactive (matching `workerReady_ && !opening_`).
    public var canOpenDocuments: Bool {
        availability.isReady && !isOpeningDocument
    }

    /// Human-readable status text while a document is opening, or `nil` when idle.
    public var openingStatusDescription: String? {
        guard let openingDocumentPath else {
            return nil
        }
        if let openingDocumentTitle {
            return "Opening \(openingDocumentTitle)…"
        }
        if let matching = entries.first(where: { $0.filePath == openingDocumentPath }) {
            return "Opening \(LibraryEntryPresentation.resolvedTitle(for: matching))…"
        }
        let fileName = URL(fileURLWithPath: openingDocumentPath).lastPathComponent
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Opening document…" : "Opening \(trimmed)…"
    }

    public func isActive(_ entry: LibraryEntry) -> Bool {
        activeDocumentPath == entry.filePath
    }

    public func isOpening(_ entry: LibraryEntry) -> Bool {
        openingDocumentPath == entry.filePath
    }

    public func isRemoving(_ entry: LibraryEntry) -> Bool {
        removingDocumentPaths.contains(entry.filePath)
    }

    public func isUnavailable(_ entry: LibraryEntry) -> Bool {
        unavailableDocumentPaths.contains(entry.filePath)
    }

    public func canOpen(_ entry: LibraryEntry) -> Bool {
        canOpenDocuments && !isUnavailable(entry) && !isRemoving(entry)
    }

    public func canRemove(_ entry: LibraryEntry) -> Bool {
        availability.isReady && !isRemoving(entry)
    }

    public func coverImageData(for entry: LibraryEntry) -> Data? {
        coverImagesByPath[entry.filePath]
    }

    private static func deduplicated(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        var seen: Set<String> = []
        var unique: [LibraryEntry] = []
        unique.reserveCapacity(entries.count)
        for entry in entries {
            if seen.insert(entry.filePath).inserted {
                unique.append(entry)
            }
        }
        return unique
    }

    private static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Injected action callbacks binding library presentation views to the app shell.
public struct LibraryActions: Sendable {
    public let onOpenDocumentPicker: @MainActor @Sendable () -> Void
    public let onOpenRecent: @MainActor @Sendable (LibraryEntry) -> Void
    public let onRemoveRecent: @MainActor @Sendable (LibraryEntry) -> Void
    public let onRetry: (@MainActor @Sendable () -> Void)?
    public let onDismissError: (@MainActor @Sendable () -> Void)?

    public static let none = LibraryActions()

    public init(
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void = {},
        onOpenRecent: @escaping @MainActor @Sendable (LibraryEntry) -> Void = { _ in },
        onRemoveRecent: @escaping @MainActor @Sendable (LibraryEntry) -> Void = { _ in },
        onRetry: (@MainActor @Sendable () -> Void)? = nil,
        onDismissError: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.onOpenDocumentPicker = onOpenDocumentPicker
        self.onOpenRecent = onOpenRecent
        self.onRemoveRecent = onRemoveRecent
        self.onRetry = onRetry
        self.onDismissError = onDismissError
    }
}
