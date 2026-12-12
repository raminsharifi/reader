import Foundation
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderState
import SwiftUI

/// Reusable welcome and library landing view binding approved ``LibraryWelcomeView`` to ``AppModel``.
///
/// Wires featured resume, recent document opening/removal, retry/error banners, active cover
/// propagation, and non-blocking asynchronous missing-file detection while keeping file picking
/// owned by the enclosing app shell via `onOpenDocumentPicker`.
public struct ReaderWelcomeView: View {
    private let model: AppModel
    private let injectedController: ReaderLibraryController?
    private let fileExistenceProbe: LibraryFileExistenceProbe
    private let referenceDate: Date?
    private let applyPreferredColorScheme: Bool
    private let onOpenDocumentPicker: @MainActor @Sendable () -> Void
    private let onDocumentOpened: (@MainActor @Sendable (String) -> Void)?

    @ResolvedSidebarThemeStyle private var style: ReaderThemeStyle
    @State private var ownedController: ReaderLibraryController?

    public init(
        model: AppModel,
        controller: ReaderLibraryController? = nil,
        fileExistenceProbe: @escaping LibraryFileExistenceProbe = LibraryFileAvailabilityMonitor.defaultFileExistenceProbe,
        referenceDate: Date? = nil,
        applyPreferredColorScheme: Bool = false,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.model = model
        self.injectedController = controller
        self.fileExistenceProbe = fileExistenceProbe
        self.referenceDate = referenceDate
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self.onOpenDocumentPicker = onOpenDocumentPicker
        self.onDocumentOpened = onDocumentOpened
        self._style = ResolvedSidebarThemeStyle(preferences: model.preferences)
    }

    private var activeController: ReaderLibraryController? {
        injectedController ?? ownedController
    }

    private func ensureController() -> ReaderLibraryController {
        if let injectedController {
            return injectedController
        }
        if let ownedController {
            return ownedController
        }
        let created = ReaderLibraryController(fileExistenceProbe: fileExistenceProbe)
        ownedController = created
        return created
    }

    public var body: some View {
        let controller = activeController
        let state = ReaderLibraryAdapter.makeState(from: model, controller: controller)
        let actions = ReaderLibraryAdapter.makeActions(
            for: model,
            controller: controller,
            onOpenDocumentPicker: onOpenDocumentPicker,
            onDocumentOpened: onDocumentOpened
        )
        let recentPaths = state.entries.map(\.filePath)
        let activeCoverKey = ActiveDocumentCoverSyncKey(document: model.document.activeDocument)
        let modelID = ObjectIdentifier(model)

        LibraryWelcomeView(
            state: state,
            actions: actions,
            referenceDate: referenceDate
        )
        .applySidebarTheme(style, applyPreferredColorScheme: applyPreferredColorScheme)
        .onChange(of: modelID, initial: true) { _, _ in
            let resolved = ensureController()
            resolved.attach(to: model)
            resolved.syncRecentPaths(
                recentPaths,
                activeDocumentPath: model.document.activeDocument?.path
            )
            resolved.syncActiveDocumentCover(from: model.document.activeDocument)
        }
        .onChange(of: recentPaths, initial: true) { _, newPaths in
            let resolved = ensureController()
            resolved.attach(to: model)
            resolved.syncRecentPaths(
                newPaths,
                activeDocumentPath: model.document.activeDocument?.path
            )
        }
        .onChange(of: activeCoverKey, initial: true) { _, _ in
            let resolved = ensureController()
            resolved.syncActiveDocumentCover(from: model.document.activeDocument)
            resolved.syncRecentPaths(
                model.library.recent.map(\.filePath),
                activeDocumentPath: model.document.activeDocument?.path
            )
        }
    }
}

struct ActiveDocumentCoverSyncKey: Equatable {
    let documentID: DocumentID?
    let path: String?
    let coverByteCount: Int

    init(document: OpenedDocument?) {
        self.documentID = document?.id
        self.path = document?.path
        self.coverByteCount = document?.coverImageData?.count ?? 0
    }
}
