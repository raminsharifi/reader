import ReaderCore
import ReaderDesign
import SwiftUI

/// Composite native macOS SwiftUI sidebar content uniting open book metadata/cover,
/// hierarchical table of contents, bookmark management, and full-document search.
public struct DocumentNavigationSidebarView: View {
    private let presentation: DocumentNavigationPresentation
    @Binding private var selectedTab: ReaderSidebarTab
    @Binding private var searchQuery: String
    private let actions: DocumentNavigationActions
    private let showsMetadataCard: Bool
    private let isPlayingOverride: Bool?

    @ResolvedNavigationThemeStyle private var style

    public init(
        presentation: DocumentNavigationPresentation,
        selectedTab: Binding<ReaderSidebarTab>,
        searchQuery: Binding<String>,
        actions: DocumentNavigationActions = .none,
        showsMetadataCard: Bool = true,
        isPlaying: Bool? = nil
    ) {
        self.presentation = presentation
        self._selectedTab = selectedTab
        self._searchQuery = searchQuery
        self.actions = actions
        self.showsMetadataCard = showsMetadataCard
        self.isPlayingOverride = isPlaying
    }

    public var body: some View {
        let palette = style.palette

        VStack(spacing: 10) {
            if showsMetadataCard {
                BookMetadataCardView(metadata: presentation.metadata)
            }

            tabBar

            Group {
                switch selectedTab {
                case .contents:
                    DocumentTOCView(
                        documentID: presentation.documentID,
                        entries: presentation.toc,
                        activeSectionIndex: presentation.currentPosition?.sectionIndex,
                        format: presentation.format,
                        isPlaying: isPlayingOverride ?? presentation.isPlaying,
                        canNavigatePrevious: presentation.canNavigatePreviousSection,
                        canNavigateNext: presentation.canNavigateNextSection,
                        onSelectSection: actions.onSelectSection,
                        onStepSection: actions.onStepSection
                    )

                case .bookmarks:
                    DocumentBookmarksView(
                        documentID: presentation.documentID,
                        bookmarks: presentation.bookmarks,
                        format: presentation.format,
                        currentPosition: presentation.currentPosition,
                        canAddBookmark: presentation.canAddBookmark,
                        isMutating: presentation.isMutatingBookmarks,
                        errorMessage: presentation.bookmarkErrorMessage,
                        onJump: actions.onJumpToBookmark,
                        onAdd: actions.onAddBookmark,
                        onRemove: actions.onRemoveBookmark
                    )

                case .search:
                    DocumentSearchView(
                        documentID: presentation.documentID,
                        query: $searchQuery,
                        state: presentation.search,
                        format: presentation.format,
                        isEnabled: presentation.isSearchEnabled,
                        onSubmit: actions.onSubmitSearch,
                        onClear: actions.onClearSearch,
                        onSelectHit: actions.onSelectSearchHit
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .frame(minWidth: 254, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            ZStack {
                palette.background.color
                AmbientAuroraBackdropView(variant: .sidebar)
                    .readerThemeStyle(style)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.sidebar)
    }

    private var tabBar: some View {
        let palette = style.palette
        return HStack(spacing: 4) {
            ForEach(ReaderSidebarTab.allCases) { tab in
                let isSelected = selectedTab == tab
                let badgeCount = badgeCount(for: tab)

                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                                .accessibilityHidden(true)

                            Text(tab.title)
                                .font(style.typography.uiBadgeFont.weight(isSelected ? .bold : .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            if let badgeCount, badgeCount > 0 {
                                Text("\(badgeCount)")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(isSelected ? palette.accentForeground.color : palette.textMuted.color)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? palette.primary.color : palette.surface.color)
                                    )
                            }
                        }

                        Color.clear
                            .frame(height: 2)
                            .anchorPreference(key: TabUnderlineBounds.self, value: .bounds) { [tab: $0] }
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(isSelected ? palette.text.color : palette.textMuted.color)
                    .padding(.horizontal, 6)
                    .padding(.top, 7)
                    .padding(.bottom, 3)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? palette.surface.color : .clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isSelected ? palette.border.color : .clear,
                                lineWidth: isSelected ? style.borderWidth : 0
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tabAccessibilityLabel(for: tab, count: badgeCount))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(ReaderNavigationAccessibilityID.tabButton(tab))
            }
        }
        // Follow the actual label bounds, including unequal widths from counts and Dynamic Type.
        // Animation stays within this overlay, away from the tab binding and panel switch.
        .overlayPreferenceValue(TabUnderlineBounds.self) { anchors in
            GeometryReader { geometry in
                if let anchor = anchors[selectedTab] {
                    let bounds = geometry[anchor]
                    Capsule()
                        .fill(palette.progressAccent.color)
                        .frame(width: bounds.width, height: bounds.height)
                        .position(x: bounds.midX, y: bounds.midY)
                        .animation($style.glide, value: selectedTab)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(palette.surfaceAlt.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.tabPicker)
    }

    private func badgeCount(for tab: ReaderSidebarTab) -> Int? {
        switch tab {
        case .contents:
            return nil
        case .bookmarks:
            return presentation.bookmarks.isEmpty ? nil : presentation.bookmarks.count
        case .search:
            let count = presentation.search.hits.count
            return count > 0 ? count : nil
        }
    }

    private func tabAccessibilityLabel(for tab: ReaderSidebarTab, count: Int?) -> String {
        guard let count, count > 0 else {
            return tab.title
        }
        switch tab {
        case .contents:
            return tab.title
        case .bookmarks:
            return "\(tab.title), \(count) saved"
        case .search:
            return "\(tab.title), \(count) \(count == 1 ? "match" : "matches")"
        }
    }
}

private struct TabUnderlineBounds: SwiftUI.PreferenceKey {
    static var defaultValue: [ReaderSidebarTab: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [ReaderSidebarTab: Anchor<CGRect>],
        nextValue: () -> [ReaderSidebarTab: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
