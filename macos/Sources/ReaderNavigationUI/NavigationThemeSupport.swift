import ReaderCore
import ReaderDesign
import SwiftUI

/// Stable accessibility identifiers exposed by `ReaderNavigationUI` surfaces for VoiceOver and UI testing.
public enum ReaderNavigationAccessibilityID: Sendable {
    public static let sidebar = "ReaderNavigation.Sidebar"
    public static let tabPicker = "ReaderNavigation.TabPicker"
    public static let metadataCard = "ReaderNavigation.MetadataCard"
    public static let metadataCoverImage = "ReaderNavigation.MetadataCoverImage"
    public static let metadataCoverFallback = "ReaderNavigation.MetadataCoverFallback"

    public static let tocContainer = "ReaderNavigation.TOC"
    public static let tocEmptyState = "ReaderNavigation.TOCEmptyState"
    public static let tocPreviousButton = "ReaderNavigation.TOCPreviousButton"
    public static let tocNextButton = "ReaderNavigation.TOCNextButton"

    public static let bookmarksContainer = "ReaderNavigation.Bookmarks"
    public static let bookmarksAddButton = "ReaderNavigation.BookmarksAddButton"
    public static let bookmarksEmptyState = "ReaderNavigation.BookmarksEmptyState"
    public static let bookmarksErrorBanner = "ReaderNavigation.BookmarksErrorBanner"

    public static let searchContainer = "ReaderNavigation.Search"
    public static let searchField = "ReaderNavigation.SearchField"
    public static let searchSubmitButton = "ReaderNavigation.SearchSubmitButton"
    public static let searchClearButton = "ReaderNavigation.SearchClearButton"
    public static let searchStatusLabel = "ReaderNavigation.SearchStatusLabel"
    public static let searchIdleState = "ReaderNavigation.SearchIdleState"
    public static let searchLoadingState = "ReaderNavigation.SearchLoadingState"
    public static let searchEmptyState = "ReaderNavigation.SearchEmptyState"
    public static let searchErrorState = "ReaderNavigation.SearchErrorState"
    public static let searchRetryButton = "ReaderNavigation.SearchRetryButton"

    public static let queuePanel = "ReaderNavigation.SentenceQueuePanel"
    public static let queueHeaderCount = "ReaderNavigation.SentenceQueueCount"
    public static let queueSelectionBadge = "ReaderNavigation.SentenceQueueSelectionBadge"
    public static let queueClearSelectionButton = "ReaderNavigation.SentenceQueueClearSelectionButton"
    public static let queueEmptyState = "ReaderNavigation.SentenceQueueEmptyState"
    public static let queueLoadingState = "ReaderNavigation.SentenceQueueLoadingState"

    public static func tabButton(_ tab: ReaderSidebarTab) -> String {
        "ReaderNavigation.Tab.\(tab.rawValue)"
    }

    public static func tocRow(_ id: TOCNodeID) -> String {
        "ReaderNavigation.TOCRow.\(id.description)"
    }

    public static func tocDisclosure(_ id: TOCNodeID) -> String {
        "ReaderNavigation.TOCDisclosure.\(id.description)"
    }

    public static func bookmarkRow(_ id: BookmarkItemID) -> String {
        "ReaderNavigation.BookmarkRow.\(id.description)"
    }

    public static func bookmarkRemoveButton(_ id: BookmarkItemID) -> String {
        "ReaderNavigation.BookmarkRemove.\(id.description)"
    }

    public static func searchHitRow(_ id: SearchHitID) -> String {
        "ReaderNavigation.SearchHitRow.\(id.description)"
    }

    public static func queueRow(_ id: SentenceQueueItemID) -> String {
        "ReaderNavigation.SentenceQueueRow.\(id.description)"
    }
}

/// Resolves the effective ``ReaderThemeStyle`` for `ReaderNavigationUI` views, preserving explicitly
/// injected styles while adapting standalone views to live macOS accessibility preferences.
@propertyWrapper
struct ResolvedNavigationThemeStyle: DynamicProperty {
    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    /// Motion is disabled when either the live system setting or the injected theme requests it.
    var projectedValue: NavigationMotion {
        NavigationMotion(preferences: injectedStyle?.accessibility ?? .standard, systemReduceMotion: reduceMotion)
    }

    var wrappedValue: ReaderThemeStyle {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return ReaderThemeStyle.resolved(
            injected: injectedStyle,
            liveAccessibility: liveAccessibility
        )
    }
}

struct NavigationMotion {
    let reduced: Bool
    let scroll: Animation?

    init(preferences: ReaderAccessibilityPreferences, systemReduceMotion: Bool) {
        reduced = systemReduceMotion || preferences.reduceMotion
        scroll = systemReduceMotion ? nil : preferences.transitionAnimation
    }

    var glide: Animation? { reduced ? nil : .spring(duration: 0.32, bounce: 0.06) }
    var response: Animation? { reduced ? nil : .spring(duration: 0.24, bounce: 0.14) }
}

/// Keep a fixed gutter even while the accent grows or recedes. Lazy rows can appear
/// out of order during scrolling, so each indicator settles within its own bounds.
struct NavigationLocationIndicator: View {
    let isActive: Bool
    @ResolvedNavigationThemeStyle private var style

    var body: some View {
        Capsule()
            .fill(style.palette.playbackAccent.color)
            .frame(width: style.metrics.highlightGutterIndicatorWidth)
            .scaleEffect(x: 1, y: isActive ? 1 : 0.24)
            .opacity(isActive ? 1 : 0)
            .animation($style.response, value: isActive)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Shared themed empty/placeholder state matching `ReaderDesign` palette, bespoke vector scenes, and typography.
struct NavigationEmptyStateView: View {
    let symbolName: String
    let illustratedScene: IllustratedEmptySceneKind?
    let title: String
    let message: String
    let badgeText: String?
    let badgeVariant: ReaderBadgeVariant
    let accessibilityIdentifier: String

    @ResolvedNavigationThemeStyle private var style

    init(
        symbolName: String,
        illustratedScene: IllustratedEmptySceneKind? = nil,
        title: String,
        message: String,
        badgeText: String? = nil,
        badgeVariant: ReaderBadgeVariant = .neutral,
        accessibilityIdentifier: String
    ) {
        self.symbolName = symbolName
        self.illustratedScene = illustratedScene
        self.title = title
        self.message = message
        self.badgeText = badgeText
        self.badgeVariant = badgeVariant
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    var body: some View {
        let palette = style.palette
        VStack(spacing: 10) {
            if let illustratedScene {
                IllustratedEmptySceneView(kind: illustratedScene)
                    .readerThemeStyle(style)
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: (22.0 * min(style.typography.dynamicTypeScale, 1.4)).rounded(), weight: .medium))
                    .foregroundStyle(palette.textMuted.color)
                    .accessibilityHidden(true)
            }

            if let badgeText {
                ReaderStatusBadge(badgeText, variant: badgeVariant)
            }

            Text(title)
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)
                .multilineTextAlignment(.center)

            Text(message)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Shared themed list container surface matching `QListWidget` / `QTreeWidget` in `desktop/reader.qss`.
struct NavigationListContainer<Content: View>: View {
    let isFocused: Bool
    @ViewBuilder let content: () -> Content

    @ResolvedNavigationThemeStyle private var style

    var body: some View {
        let palette = style.palette
        let radius = style.metrics.controlCornerRadius
        content()
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(palette.surface.color)
            )
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isFocused ? palette.focusRing.color : palette.border.color,
                        lineWidth: isFocused ? style.metrics.emphasizedBorderWidth : style.borderWidth
                    )
            )
    }
}
