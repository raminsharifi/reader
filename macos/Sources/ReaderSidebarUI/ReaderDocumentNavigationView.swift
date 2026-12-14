import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import ReaderState
import SwiftUI

/// Reusable open-book navigation sidebar binding approved ``DocumentNavigationSidebarView``
/// (active metadata/cover card, TOC, bookmarks, and full-document search) to ``AppModel``.
///
/// Captures a render-time ``DocumentNavigationSnapshot`` so stale TOC, section, bookmark, and
/// search callbacks are rejected before dispatching into ``AppModel``.
public struct ReaderDocumentNavigationView: View {
    private let model: AppModel
    @Binding private var selectedTab: ReaderSidebarTab
    private let libraryController: ReaderLibraryController?
    private let showsMetadataCard: Bool
    private let applyPreferredColorScheme: Bool

    @ResolvedSidebarThemeStyle private var style: ReaderThemeStyle

    public init(
        model: AppModel,
        selectedTab: Binding<ReaderSidebarTab>,
        libraryController: ReaderLibraryController? = nil,
        showsMetadataCard: Bool = true,
        applyPreferredColorScheme: Bool = false
    ) {
        self.model = model
        self._selectedTab = selectedTab
        self.libraryController = libraryController
        self.showsMetadataCard = showsMetadataCard
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self._style = ResolvedSidebarThemeStyle(preferences: model.preferences)
    }

    public var body: some View {
        let (presentation, snapshot) = ReaderDocumentNavigationAdapter.makePresentationAndSnapshot(
            from: model,
            libraryController: libraryController
        )
        let actions = ReaderDocumentNavigationAdapter.makeActions(for: model, snapshot: snapshot)
        let searchQueryBinding = ReaderDocumentNavigationAdapter.makeSearchQueryBinding(
            for: model,
            snapshot: snapshot
        )
        let isTOCPlaying = selectedTab == .contents
            && ReaderDocumentNavigationAdapter.isAudioPlaying(in: model)

        DocumentNavigationSidebarView(
            presentation: presentation,
            selectedTab: $selectedTab,
            searchQuery: searchQueryBinding,
            actions: actions,
            showsMetadataCard: showsMetadataCard,
            isPlaying: isTOCPlaying
        )
        .applySidebarTheme(style, applyPreferredColorScheme: applyPreferredColorScheme)
    }
}
