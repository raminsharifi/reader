import Foundation
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderState
import SwiftUI

/// Reusable sidebar library view binding approved ``LibrarySidebarContentView`` to ``AppModel``.
///
/// Displays recent documents, active document status, inline open/remove actions, error and
/// unavailable recovery states, cached covers, and asynchronous missing-file detection without
/// blocking the UI thread.
public struct ReaderLibrarySidebarView: View {
    private let model: AppModel
    private let injectedController: ReaderLibraryController?
    private let fileExistenceProbe: LibraryFileExistenceProbe
    private let managesControllerLifecycle: Bool
    private let showsHeader: Bool
    private let showsOpenAction: Bool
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
        showsHeader: Bool = true,
        showsOpenAction: Bool = true,
        referenceDate: Date? = nil,
        applyPreferredColorScheme: Bool = false,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.init(
            model: model,
            controller: controller,
            fileExistenceProbe: fileExistenceProbe,
            managesControllerLifecycle: true,
            showsHeader: showsHeader,
            showsOpenAction: showsOpenAction,
            referenceDate: referenceDate,
            applyPreferredColorScheme: applyPreferredColorScheme,
            onOpenDocumentPicker: onOpenDocumentPicker,
            onDocumentOpened: onDocumentOpened
        )
    }

    init(
        model: AppModel,
        controller: ReaderLibraryController?,
        fileExistenceProbe: @escaping LibraryFileExistenceProbe,
        managesControllerLifecycle: Bool,
        showsHeader: Bool,
        showsOpenAction: Bool,
        referenceDate: Date?,
        applyPreferredColorScheme: Bool,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)?
    ) {
        self.model = model
        self.injectedController = controller
        self.fileExistenceProbe = fileExistenceProbe
        self.managesControllerLifecycle = managesControllerLifecycle
        self.showsHeader = showsHeader
        self.showsOpenAction = showsOpenAction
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

        let baseView = LibrarySidebarContentView(
            state: state,
            actions: actions,
            showsHeader: showsHeader,
            showsOpenAction: showsOpenAction,
            referenceDate: referenceDate
        )
        .applySidebarTheme(style, applyPreferredColorScheme: applyPreferredColorScheme)

        if managesControllerLifecycle {
            let recentPaths = state.entries.map(\.filePath)
            let activeCoverKey = ActiveDocumentCoverSyncKey(document: model.document.activeDocument)
            let modelID = ObjectIdentifier(model)

            baseView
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
        } else {
            baseView
        }
    }
}
