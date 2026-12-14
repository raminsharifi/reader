import Foundation
import Observation
import ReaderCore
import ReaderNavigationUI
import ReaderState
import SwiftUI

/// Optional shell-owned observable navigation state coordinating sidebar section selection
/// (`Book` vs `Library`), open-book tab (`Contents`, `Bookmarks`, `Search`), and shared
/// ``ReaderLibraryController`` across ``ReaderWelcomeView`` and ``ReaderSidebarView``.
///
/// Later `NavigationSplitView` shells may either adopt this model or pass plain SwiftUI bindings
/// directly into ``ReaderSidebarView``.
@MainActor
@Observable
public final class ReaderSidebarNavigationModel {
    public var selectedSection: ReaderSidebarSection
    public var selectedDocumentTab: ReaderSidebarTab
    public let libraryController: ReaderLibraryController

    public init(
        selectedSection: ReaderSidebarSection = .library,
        selectedDocumentTab: ReaderSidebarTab = .contents,
        libraryController: ReaderLibraryController = ReaderLibraryController()
    ) {
        self.selectedSection = selectedSection
        self.selectedDocumentTab = selectedDocumentTab
        self.libraryController = libraryController
    }

    public func showLibrary() {
        selectedSection = .library
    }

    public func showContents() {
        selectedSection = .document
        selectedDocumentTab = .contents
    }

    public func showBookmarks() {
        selectedSection = .document
        selectedDocumentTab = .bookmarks
    }

    public func showSearch() {
        selectedSection = .document
        selectedDocumentTab = .search
    }

    /// Transitions the sidebar to the active book navigation surface after a document opens.
    public func focusOpenedDocument(preservingTab: Bool = true) {
        selectedSection = .document
        if !preservingTab {
            selectedDocumentTab = .contents
        }
    }
}

/// Read-only capability and command helper for a future `NavigationSplitView` shell's menu bar
/// and toolbar commands (e.g., Open…, Bookmark Passage ⌘D, Previous/Next Section ⌥←/⌥→,
/// Search, Library, and Speech Queue visibility).
@MainActor
public struct ReaderSidebarShellCapabilities {
    public let appModel: AppModel
    public let libraryController: ReaderLibraryController?

    public init(
        appModel: AppModel,
        libraryController: ReaderLibraryController? = nil
    ) {
        self.appModel = appModel
        self.libraryController = libraryController
    }

    /// Whether the shell should present ``ReaderWelcomeView`` instead of the active reading workspace
    /// (matching `desktop/main_window.cpp`'s `center_` welcome stack index).
    public var shouldShowWelcome: Bool {
        !appModel.document.hasDocument
    }

    /// Whether the shell's Open Document command (`⌘O`) should be enabled.
    public var canOpenDocument: Bool {
        appModel.canOpenDocument && !appModel.document.isOpening
    }

    /// Whether resuming the featured recent document is currently actionable.
    public var canResumeFeaturedDocument: Bool {
        guard canOpenDocument, let featured = appModel.library.featuredRecent else {
            return false
        }
        return ReaderLibraryAdapter.canOpenRecent(
            featured,
            in: appModel,
            controller: libraryController
        )
    }

    /// Whether the shell's Bookmark Passage command (`⌘D`) should be enabled.
    public var canBookmarkCurrentPassage: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && !appModel.document.isOpening
            && appModel.document.hasSections
            && !appModel.library.isMutatingBookmarks
    }

    /// Whether Previous Chapter/Page (`⌥←`) should be enabled.
    public var canNavigatePreviousSection: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && appModel.document.canNavigatePreviousSection
    }

    /// Whether Next Chapter/Page (`⌥→`) should be enabled.
    public var canNavigateNextSection: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && appModel.document.canNavigateNextSection
    }

    /// Whether full-document search is currently available.
    public var canSearchDocument: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && !appModel.document.isOpening
            && appModel.document.hasSections
    }

    /// Whether speech playback is actively narrating audio (driving live wave indicators).
    public var isPlaying: Bool {
        appModel.isWorkerReady
            && !appModel.isShutDown
            && !appModel.document.isOpening
            && appModel.playback.state == .playing
    }

    /// Whether the Speech Queue panel toggle should be enabled (active document open).
    public var canToggleQueuePanel: Bool {
        appModel.document.hasDocument
    }

    /// Current Speech Queue panel visibility mirrored from ``AppModel/isQueuePanelVisible``.
    public var isQueuePanelVisible: Bool {
        appModel.isQueuePanelVisible
    }

    /// Two-way binding to ``AppModel/isQueuePanelVisible`` for shell inspector/panel toggles.
    public var queuePanelVisibleBinding: Binding<Bool> {
        Binding(
            get: { appModel.isQueuePanelVisible },
            set: { appModel.setQueuePanelVisible($0) }
        )
    }

    /// Toggles Speech Queue panel visibility when a document is open.
    public func toggleQueuePanel() {
        guard canToggleQueuePanel else { return }
        appModel.setQueuePanelVisible(!appModel.isQueuePanelVisible)
    }
}
