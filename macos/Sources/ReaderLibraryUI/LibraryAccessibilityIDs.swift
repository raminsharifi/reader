import Foundation

/// Stable, deterministic accessibility identifiers for welcome and sidebar library surfaces.
public enum LibraryAccessibilityID {
    public static let welcomeRoot = "reader.library.welcome"
    public static let welcomeTitle = "reader.library.welcome.title"
    public static let welcomeHeroCard = "reader.library.welcome.hero"
    public static let welcomePrimaryAction = "reader.library.welcome.primaryAction"
    public static let welcomeSecondaryOpenAction = "reader.library.welcome.openAnotherAction"
    public static let welcomeFeaturedRemoveAction = "reader.library.welcome.featuredRemoveAction"
    public static let welcomeRecentSection = "reader.library.welcome.recentSection"
    public static let welcomeRecentList = "reader.library.welcome.recentList"
    public static let welcomeOpeningStatus = "reader.library.welcome.openingStatus"
    public static let welcomeErrorBanner = "reader.library.welcome.errorBanner"
    public static let welcomeErrorRetryButton = "reader.library.welcome.errorRetry"
    public static let welcomeErrorDismissButton = "reader.library.welcome.errorDismiss"
    public static let welcomeUnavailableRetryButton = "reader.library.welcome.unavailableRetry"

    public static let sidebarRoot = "reader.library.sidebar"
    public static let sidebarHeader = "reader.library.sidebar.header"
    public static let sidebarOpenButton = "reader.library.sidebar.openAction"
    public static let sidebarList = "reader.library.sidebar.list"
    public static let sidebarEmptyState = "reader.library.sidebar.empty"
    public static let sidebarEmptyOpenButton = "reader.library.sidebar.emptyOpenAction"
    public static let sidebarLoadingState = "reader.library.sidebar.loading"
    public static let sidebarUnavailableState = "reader.library.sidebar.unavailable"
    public static let sidebarUnavailableRetryButton = "reader.library.sidebar.unavailableRetry"
    public static let sidebarErrorBanner = "reader.library.sidebar.errorBanner"
    public static let sidebarErrorRetryButton = "reader.library.sidebar.errorRetry"
    public static let sidebarErrorDismissButton = "reader.library.sidebar.errorDismiss"
    public static let sidebarOpeningStatus = "reader.library.sidebar.openingStatus"

    /// Deterministic stable hex token for a document `filePath` (FNV-1a 64-bit).
    public static func entryToken(for filePath: String) -> String {
        String(format: "%016llx", stableHash64(filePath))
    }

    public static func welcomeRecentRow(for filePath: String) -> String {
        "reader.library.welcome.recent.\(entryToken(for: filePath))"
    }

    public static func welcomeRecentOpenButton(for filePath: String) -> String {
        "reader.library.welcome.recent.open.\(entryToken(for: filePath))"
    }

    public static func welcomeRecentRemoveButton(for filePath: String) -> String {
        "reader.library.welcome.recent.remove.\(entryToken(for: filePath))"
    }

    public static func sidebarRow(for filePath: String) -> String {
        "reader.library.sidebar.entry.\(entryToken(for: filePath))"
    }

    public static func sidebarOpenButton(for filePath: String) -> String {
        "reader.library.sidebar.entry.open.\(entryToken(for: filePath))"
    }

    public static func sidebarRemoveButton(for filePath: String) -> String {
        "reader.library.sidebar.entry.remove.\(entryToken(for: filePath))"
    }

    public static func cover(for filePath: String) -> String {
        "reader.library.cover.\(entryToken(for: filePath))"
    }

    static func stableHash64(_ input: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }
}
