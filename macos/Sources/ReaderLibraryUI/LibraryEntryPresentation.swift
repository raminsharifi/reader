import Foundation
import ReaderCore
import ReaderDesign

/// Deterministic theme-harmonized color tone for typographic book cover fallbacks.
public enum LibraryCoverTone: Int, Hashable, Sendable, CaseIterable {
    case slate = 0
    case emerald = 1
    case botanical = 2
    case amber = 3

    public struct ResolvedColors: Hashable, Sendable {
        public let background: ThemeColor
        public let spine: ThemeColor
        public let ink: ThemeColor
        public let mutedInk: ThemeColor
        public let border: ThemeColor

        public init(
            background: ThemeColor,
            spine: ThemeColor,
            ink: ThemeColor,
            mutedInk: ThemeColor,
            border: ThemeColor
        ) {
            self.background = background
            self.spine = spine
            self.ink = ink
            self.mutedInk = mutedInk
            self.border = border
        }
    }

    /// Resolves high-contrast cover colors adapted to the active ``ReaderColorPalette``.
    public func resolvedColors(in palette: ReaderColorPalette) -> ResolvedColors {
        switch self {
        case .slate:
            return ResolvedColors(
                background: palette.surfaceAlt,
                spine: palette.accent,
                ink: palette.text,
                mutedInk: palette.text,
                border: palette.border
            )
        case .emerald:
            return ResolvedColors(
                background: palette.highlightBackground,
                spine: palette.accent,
                ink: palette.highlightForeground,
                mutedInk: palette.highlightForeground,
                border: palette.border
            )
        case .botanical:
            return ResolvedColors(
                background: palette.badgeOKBackground,
                spine: palette.badgeOKForeground,
                ink: palette.badgeOKForeground,
                mutedInk: palette.badgeOKForeground,
                border: palette.border
            )
        case .amber:
            return ResolvedColors(
                background: palette.badgeWarningBackground,
                spine: palette.badgeWarningForeground,
                ink: palette.badgeWarningForeground,
                mutedInk: palette.badgeWarningForeground,
                border: palette.border
            )
        }
    }
}

/// Pure, immutable presentation model for a single ``LibraryEntry``.
public struct LibraryEntryPresentation: Hashable, Sendable, Identifiable {
    public let entry: LibraryEntry
    public let id: String
    public let displayTitle: String
    public let displayAuthor: String?
    public let formatDisplayName: String
    public let progressLabel: String
    public let compactProgressLabel: String
    public let progressFraction: Double?
    public let featuredMetadataLine: String
    public let rowMetadataLine: String
    public let bookmarkCountText: String?
    public let fileName: String
    public let monogram: String
    public let coverSeed: UInt64
    public let coverTone: LibraryCoverTone
    public let lastOpenedDescription: String?
    public let coverImageData: Data?
    public let isActive: Bool
    public let isOpening: Bool
    public let isRemoving: Bool
    public let isUnavailable: Bool
    public let canOpen: Bool
    public let canRemove: Bool
    public let accessibilityLabel: String
    public let accessibilityHint: String
    public let removeAccessibilityLabel: String

    public init(
        entry: LibraryEntry,
        isActive: Bool = false,
        isOpening: Bool = false,
        isRemoving: Bool = false,
        isUnavailable: Bool = false,
        canOpen: Bool = true,
        canRemove: Bool = true,
        coverImageData: Data? = nil,
        referenceDate: Date? = nil
    ) {
        self.entry = entry
        self.id = entry.filePath
        self.isActive = isActive
        self.isOpening = isOpening
        self.isRemoving = isRemoving
        self.isUnavailable = isUnavailable
        self.canOpen = canOpen
        self.canRemove = canRemove
        self.coverImageData = (coverImageData?.isEmpty == true) ? nil : coverImageData

        let resolvedTitle = Self.resolvedTitle(for: entry)
        let resolvedAuthor = Self.resolvedAuthor(for: entry)
        let formatName = entry.format.displayName
        let (progressText, compactProgress, fraction) = Self.resolvedProgress(for: entry)
        let bookmarksText: String? = switch entry.bookmarks.count {
        case 0: nil
        case 1: "1 bookmark"
        case let count: "\(count) bookmarks"
        }
        let dateText = Self.resolvedLastOpenedDescription(for: entry, referenceDate: referenceDate)

        self.displayTitle = resolvedTitle
        self.displayAuthor = resolvedAuthor
        self.formatDisplayName = formatName
        self.progressLabel = progressText
        self.compactProgressLabel = compactProgress
        self.progressFraction = fraction
        self.bookmarkCountText = bookmarksText
        self.lastOpenedDescription = dateText

        let fileURL = URL(fileURLWithPath: entry.filePath)
        let rawFileName = fileURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fileName = rawFileName.isEmpty ? entry.filePath : rawFileName

        var featuredParts: [String] = [formatName, progressText]
        if let bookmarksText {
            featuredParts.append(bookmarksText)
        }
        if let dateText {
            featuredParts.append(dateText)
        }
        self.featuredMetadataLine = featuredParts.joined(separator: "  ·  ")

        var rowParts: [String] = []
        if let resolvedAuthor {
            rowParts.append(resolvedAuthor)
        }
        rowParts.append(progressText)
        if let bookmarksText {
            rowParts.append(bookmarksText)
        }
        self.rowMetadataLine = rowParts.joined(separator: " · ")

        self.monogram = Self.resolvedMonogram(from: resolvedTitle, fallbackFormat: formatName)

        let seed = LibraryAccessibilityID.stableHash64(entry.filePath)
        self.coverSeed = seed
        let allTones = LibraryCoverTone.allCases
        let formatOffset: UInt64 = entry.format == .pdf ? 2 : 0
        self.coverTone = allTones[Int((seed &+ formatOffset) % UInt64(allTones.count))]

        var a11yParts: [String] = [resolvedTitle]
        if let resolvedAuthor {
            a11yParts.append("by \(resolvedAuthor)")
        }
        a11yParts.append(formatName)
        a11yParts.append(progressText)
        if let bookmarksText {
            a11yParts.append(bookmarksText)
        }
        if isActive {
            a11yParts.append("Currently open")
        }
        if isOpening {
            a11yParts.append("Opening")
        } else if isRemoving {
            a11yParts.append("Removing")
        } else if isUnavailable {
            a11yParts.append("File unavailable")
        }
        self.accessibilityLabel = a11yParts.joined(separator: ", ")

        if isOpening {
            self.accessibilityHint = "Opening this document."
        } else if isRemoving {
            self.accessibilityHint = "Removing this document from recent items."
        } else if isUnavailable {
            self.accessibilityHint = "This file is unavailable and cannot be opened."
        } else if !canOpen {
            self.accessibilityHint = "Opening documents is currently unavailable."
        } else {
            self.accessibilityHint = "Opens and resumes reading."
        }

        self.removeAccessibilityLabel = "Remove \(resolvedTitle) from Recent Documents"
    }

    public static func resolvedTitle(for entry: LibraryEntry) -> String {
        let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let stem = URL(fileURLWithPath: entry.filePath)
            .deletingPathExtension()
            .lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "Untitled Document" : stem
    }

    public static func resolvedAuthor(for entry: LibraryEntry) -> String? {
        let trimmed = entry.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }
        if trimmed.caseInsensitiveCompare("Unknown Author") == .orderedSame {
            return nil
        }
        return trimmed
    }

    public static func resolvedProgress(
        for entry: LibraryEntry
    ) -> (label: String, compactLabel: String, fraction: Double?) {
        let unit = entry.format == .pdf ? "Page" : "Chapter"
        let shortUnit = entry.format == .pdf ? "p." : "Ch."
        let clampedSectionIndex = max(0, entry.lastSectionIndex)
        let total = max(0, entry.totalSections)
        if total > 0 {
            let current: Int = if clampedSectionIndex >= total - 1 {
                total
            } else {
                clampedSectionIndex + 1
            }
            let fraction = min(max(Double(current) / Double(total), 0.0), 1.0)
            return ("\(unit) \(current) of \(total)", "\(shortUnit) \(current)/\(total)", fraction)
        }
        // Convert 0-based index to 1-based using unsigned arithmetic so Int.max never overflows.
        let current = UInt(clampedSectionIndex) + 1
        return ("\(unit) \(current)", "\(shortUnit) \(current)", nil)
    }

    public static func resolvedMonogram(from title: String, fallbackFormat: String) -> String {
        let words = title
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }

        guard !words.isEmpty else {
            return String(fallbackFormat.prefix(2)).uppercased()
        }

        let leadingArticles: Set<String> = ["the", "a", "an"]
        let significantWords: [String]
        if words.count > 1, let first = words.first, leadingArticles.contains(first.lowercased()) {
            significantWords = Array(words.dropFirst())
        } else {
            significantWords = words
        }

        if significantWords.count >= 2 {
            let firstChar = significantWords[0].first.map { String($0).uppercased() } ?? ""
            let secondChar = significantWords[1].first.map { String($0).uppercased() } ?? ""
            let combined = firstChar + secondChar
            if !combined.isEmpty {
                return combined
            }
        }

        if let word = significantWords.first {
            let prefix = String(word.prefix(2)).uppercased()
            if !prefix.isEmpty {
                return prefix
            }
        }

        return String(fallbackFormat.prefix(2)).uppercased()
    }

    public static func resolvedLastOpenedDescription(
        for entry: LibraryEntry,
        referenceDate: Date?
    ) -> String? {
        guard let openedDate = entry.lastOpenedDate else {
            return nil
        }
        guard let referenceDate else {
            return openedDate.formatted(date: .abbreviated, time: .omitted)
        }
        let delta = referenceDate.timeIntervalSince(openedDate)
        if delta >= 0 && delta < 60 {
            return "Just now"
        }
        if delta >= 60 && delta < 3600 {
            let minutes = Int(delta / 60)
            return minutes == 1 ? "1 min ago" : "\(minutes) min ago"
        }
        if delta >= 3600 && delta < 86_400 {
            let hours = Int(delta / 3600)
            return hours == 1 ? "1 hr ago" : "\(hours) hr ago"
        }
        if delta >= 86_400 && delta < 7 * 86_400 {
            let days = Int(delta / 86_400)
            return days == 1 ? "Yesterday" : "\(days) days ago"
        }
        return openedDate.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Pure presentation model for the welcome screen's featured hero card.
public struct WelcomeHeroPresentation: Hashable, Sendable {
    public enum Mode: Hashable, Sendable {
        case loading
        case unavailable(canRetry: Bool)
        case empty
        case featured(LibraryEntryPresentation)
    }

    public let mode: Mode
    public let eyebrow: String
    public let title: String
    public let subtitle: String?
    public let detail: String
    public let primaryButtonTitle: String
    public let isPrimaryButtonEnabled: Bool
    public let showsSecondaryOpenButton: Bool
    public let isSecondaryOpenButtonEnabled: Bool
    public let showsProgressSpinner: Bool

    public var featuredEntry: LibraryEntryPresentation? {
        if case let .featured(entry) = mode {
            return entry
        }
        return nil
    }
}

/// Pure builder converting ``LibraryViewState`` into deterministic view presentation models.
public enum LibraryPresentationBuilder {
    public static func entryPresentation(
        for entry: LibraryEntry,
        in state: LibraryViewState,
        referenceDate: Date? = nil
    ) -> LibraryEntryPresentation {
        LibraryEntryPresentation(
            entry: entry,
            isActive: state.isActive(entry),
            isOpening: state.isOpening(entry),
            isRemoving: state.isRemoving(entry),
            isUnavailable: state.isUnavailable(entry),
            canOpen: state.canOpen(entry),
            canRemove: state.canRemove(entry),
            coverImageData: state.coverImageData(for: entry),
            referenceDate: referenceDate
        )
    }

    public static func allEntryPresentations(
        for state: LibraryViewState,
        referenceDate: Date? = nil
    ) -> [LibraryEntryPresentation] {
        state.uniqueEntries.map { entryPresentation(for: $0, in: state, referenceDate: referenceDate) }
    }

    public static func remainingRecentPresentations(
        for state: LibraryViewState,
        referenceDate: Date? = nil
    ) -> [LibraryEntryPresentation] {
        state.remainingRecentEntries.map { entryPresentation(for: $0, in: state, referenceDate: referenceDate) }
    }

    public static func welcomeHero(
        for state: LibraryViewState,
        hasRetryAction: Bool,
        referenceDate: Date? = nil
    ) -> WelcomeHeroPresentation {
        switch state.availability {
        case let .loading(message):
            let resolvedDetail = message?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty ?? "Starting the reader engine and loading your recent documents…"
            return WelcomeHeroPresentation(
                mode: .loading,
                eyebrow: "STARTING UP",
                title: "Preparing your library",
                subtitle: nil,
                detail: resolvedDetail,
                primaryButtonTitle: "Loading…",
                isPrimaryButtonEnabled: false,
                showsSecondaryOpenButton: false,
                isSecondaryOpenButtonEnabled: false,
                showsProgressSpinner: true
            )

        case let .unavailable(title, message, canRetry):
            let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? "Library Unavailable"
            let resolvedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? "The reader backend is currently unavailable."
            let actionableRetry = canRetry && hasRetryAction
            return WelcomeHeroPresentation(
                mode: .unavailable(canRetry: actionableRetry),
                eyebrow: "LIBRARY UNAVAILABLE",
                title: resolvedTitle,
                subtitle: nil,
                detail: resolvedMessage,
                primaryButtonTitle: actionableRetry ? "Retry" : "Open a document…",
                isPrimaryButtonEnabled: actionableRetry,
                showsSecondaryOpenButton: false,
                isSecondaryOpenButtonEnabled: false,
                showsProgressSpinner: false
            )

        case .ready:
            if let featured = state.featuredEntry {
                let presentation = entryPresentation(
                    for: featured,
                    in: state,
                    referenceDate: referenceDate
                )
                let primaryTitle: String
                if presentation.isOpening {
                    primaryTitle = "Opening…"
                } else if presentation.isRemoving {
                    primaryTitle = "Removing…"
                } else if presentation.isUnavailable {
                    primaryTitle = "File unavailable"
                } else {
                    primaryTitle = "Resume reading"
                }
                return WelcomeHeroPresentation(
                    mode: .featured(presentation),
                    eyebrow: "CONTINUE READING",
                    title: presentation.displayTitle,
                    subtitle: presentation.displayAuthor,
                    detail: presentation.featuredMetadataLine,
                    primaryButtonTitle: primaryTitle,
                    isPrimaryButtonEnabled: presentation.canOpen,
                    showsSecondaryOpenButton: true,
                    isSecondaryOpenButtonEnabled: state.canOpenDocuments,
                    showsProgressSpinner: presentation.isOpening || presentation.isRemoving
                )
            }

            let primaryTitle = state.isOpeningDocument ? "Opening…" : "Open a document…"
            let detail = state.openingStatusDescription
                ?? "Drop an EPUB or PDF here to start reading."
            return WelcomeHeroPresentation(
                mode: .empty,
                eyebrow: "GET STARTED",
                title: "What would you like to hear?",
                subtitle: nil,
                detail: detail,
                primaryButtonTitle: primaryTitle,
                isPrimaryButtonEnabled: state.canOpenDocuments,
                showsSecondaryOpenButton: false,
                isSecondaryOpenButtonEnabled: false,
                showsProgressSpinner: state.isOpeningDocument
            )
        }
    }

    public static func recentCountLabel(count: Int) -> String {
        count == 1 ? "1 document" : "\(count) documents"
    }

    public static func sidebarLoadingMessage(from message: String?) -> String {
        message?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Loading recent documents…"
    }

    public static func sidebarUnavailableCopy(
        title: String,
        message: String
    ) -> (title: String, message: String) {
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Library Unavailable"
        let resolvedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "The reader backend is unavailable."
        return (resolvedTitle, resolvedMessage)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
