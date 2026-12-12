import ReaderCore
import ReaderDesign
import ReaderNavigationUI
import ReaderState
import SwiftUI

/// Reusable sentence queue panel binding approved ``SentenceQueuePanelView`` to ``AppModel``
/// for both section narration and selection narration modes.
///
/// Captures the displayed `documentID`, `sectionIndex`, and `selectionRevision` at render time
/// via ``ReaderSentenceQueueAdapter`` so selection-chunk activations always pass the displayed
/// `selectionRevision` with absolute index to ``AppModel/readSelectionChunk(at:selectionRevision:)``
/// and stale callbacks are rejected before dispatch.
public struct ReaderSentenceQueueView: View {
    private let model: AppModel
    private let autoScrollToActive: Bool
    private let scrollRequestToken: Int
    private let respectsPanelVisibility: Bool
    private let applyPreferredColorScheme: Bool

    @ResolvedSidebarThemeStyle private var style: ReaderThemeStyle

    public init(
        model: AppModel,
        autoScrollToActive: Bool = true,
        scrollRequestToken: Int = 0,
        respectsPanelVisibility: Bool = false,
        applyPreferredColorScheme: Bool = false
    ) {
        self.model = model
        self.autoScrollToActive = autoScrollToActive
        self.scrollRequestToken = scrollRequestToken
        self.respectsPanelVisibility = respectsPanelVisibility
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self._style = ResolvedSidebarThemeStyle(preferences: model.preferences)
    }

    public var body: some View {
        if !respectsPanelVisibility || model.isQueuePanelVisible {
            let (presentation, snapshot) = ReaderSentenceQueueAdapter.makePresentationAndSnapshot(
                from: model,
                autoScrollToActive: autoScrollToActive,
                scrollRequestToken: scrollRequestToken
            )
            let actions = ReaderSentenceQueueAdapter.makeActions(
                for: model,
                snapshot: snapshot
            )

            SentenceQueuePanelView(
                presentation: presentation,
                actions: actions
            )
            .applySidebarTheme(style, applyPreferredColorScheme: applyPreferredColorScheme)
        }
    }
}
