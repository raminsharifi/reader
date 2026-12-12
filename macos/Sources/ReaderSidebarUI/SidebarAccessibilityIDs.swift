import Foundation

/// Stable, deterministic accessibility identifiers for `ReaderSidebarUI` shell chrome.
///
/// Approved child views from `ReaderLibraryUI` and `ReaderNavigationUI` retain their own
/// `LibraryAccessibilityID` and `ReaderNavigationAccessibilityID` identifiers untouched.
public enum ReaderSidebarAccessibilityID: Sendable {
    public static let sidebarRoot = "reader.sidebar.root"
    public static let sectionPicker = "reader.sidebar.sectionPicker"

    public static func sectionButton(_ section: ReaderSidebarSection) -> String {
        "reader.sidebar.section.\(section.rawValue)"
    }
}

/// Top-level sections hosted by ``ReaderSidebarView`` inside a `NavigationSplitView` sidebar.
public enum ReaderSidebarSection: String, Hashable, Sendable, CaseIterable, Identifiable {
    case document
    case library

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .document: "Book"
        case .library: "Library"
        }
    }

    public var symbolName: String {
        switch self {
        case .document: "book.closed"
        case .library: "books.vertical"
        }
    }
}
