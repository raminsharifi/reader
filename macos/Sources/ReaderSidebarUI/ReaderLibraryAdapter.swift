import Foundation
import ReaderCore
import ReaderLibraryUI
import ReaderState

/// Focused presentation and action adapter bridging ``AppModel`` to approved `ReaderLibraryUI`
/// surfaces (``LibraryWelcomeView`` and ``LibrarySidebarContentView``).
///
/// Keeps SwiftUI view bodies free of domain logic, limits `@Observable` reads to library-relevant
/// properties, wires recents/open/remove/resume/retry/error flows, and rejects stale callbacks
/// before and after async dispatch.
@MainActor
public enum ReaderLibraryAdapter {
    /// Classifies whether a ``ReaderError`` belongs strictly to bookmark mutations rather than
    /// the recent-documents library list.
    public static func isBookmarkError(_ error: ReaderError) -> Bool {
        switch error {
        case let .workerFailure(operation, _):
            return operation == .bookmark || operation == .removeBookmark
        case .invalidPosition, .documentChanged:
            return true
        case let .malformedPayload(detail):
            return malformedDetailMatchesOperation(detail, operations: [.bookmark, .removeBookmark])
        default:
            return false
        }
    }

    /// Classifies whether a ``ReaderError`` belongs strictly to recent-document removal.
    public static func isRecentRemovalError(_ error: ReaderError) -> Bool {
        switch error {
        case let .workerFailure(operation, _):
            return operation == .removeRecent
        case .invalidDocumentPath:
            return true
        case let .malformedPayload(detail):
            return malformedDetailMatchesOperation(detail, operations: [.removeRecent])
        default:
            return false
        }
    }

    /// Projects ``AppModel`` session lifecycle into ``LibraryAvailabilityState``.
    ///
    /// Reads `statusMessage` only while bootstrapping so playback or navigation status updates
    /// never trigger unnecessary library re-renders once the worker is ready.
    public static func availability(for model: AppModel) -> LibraryAvailabilityState {
        if model.isShutDown {
            return .unavailable(
                title: "Reader Session Closed",
                message: "The reader session has been shut down.",
                canRetry: false
            )
        }

        switch model.bootstrapState {
        case .idle, .bootstrapping:
            let message = model.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            return .loading(message: message.isEmpty ? nil : message)

        case let .failed(error):
            return .unavailable(
                title: "Reader Engine Unavailable",
                message: error.errorDescription ?? "The reader backend could not be started.",
                canRetry: true
            )

        case .ready:
            guard model.isWorkerReady else {
                let message = model.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                return .loading(message: message.isEmpty ? nil : message)
            }
            return .ready
        }
    }

    /// Resolves the inline non-blocking error banner shown on ready library surfaces, or `nil`
    /// when unavailable/loading (where the full-surface unavailable card owns the error) or dismissed.
    public static func bannerError(
        for model: AppModel,
        controller: ReaderLibraryController? = nil
    ) -> LibraryBannerError? {
        guard availability(for: model).isReady,
              let source = activeBannerSourceError(for: model, controller: controller) else {
            return nil
        }

        let canDismiss = controller != nil

        switch source {
        case let .open(error):
            let canRetry = retryableOpenPath(for: model, controller: controller) != nil
            return LibraryBannerError(
                error: error,
                title: "Unable to Open Document",
                canRetry: canRetry,
                canDismiss: canDismiss
            )

        case let .library(error):
            let canRetry = retryableRemovalPath(for: model, controller: controller) != nil
            return LibraryBannerError(
                error: error,
                title: "Unable to Update Library",
                canRetry: canRetry,
                canDismiss: canDismiss
            )
        }
    }

    /// Projects ``AppModel`` and optional ``ReaderLibraryController`` into an immutable ``LibraryViewState``.
    public static func makeState(
        from model: AppModel,
        controller: ReaderLibraryController? = nil
    ) -> LibraryViewState {
        let currentAvailability = availability(for: model)
        let recentEntries = model.library.recent
        let activeDoc = model.document.activeDocument
        let openingPath = model.document.openingPath
        let openingTitle: String? = openingPath.flatMap { path in
            recentEntries.first(where: { $0.filePath == path })
                .map { LibraryEntryPresentation.resolvedTitle(for: $0) }
        }

        var covers = controller?.coverImagesByPath ?? [:]
        if let activeDoc,
           let coverData = activeDoc.coverImageData,
           !coverData.isEmpty {
            covers[activeDoc.path] = coverData
        }

        return LibraryViewState(
            entries: recentEntries,
            availability: currentAvailability,
            activeDocumentPath: activeDoc?.path,
            openingDocumentPath: openingPath,
            openingDocumentTitle: openingTitle,
            removingDocumentPaths: controller?.removingDocumentPaths ?? [],
            unavailableDocumentPaths: controller?.unavailableDocumentPaths ?? [],
            coverImagesByPath: covers,
            error: bannerError(for: model, controller: controller)
        )
    }

    /// Validates synchronously whether opening `entry` is currently permitted (rejecting stale,
    /// missing, or currently-removing entries before dispatch).
    public static func canOpenRecent(
        _ entry: LibraryEntry,
        in model: AppModel,
        controller: ReaderLibraryController? = nil
    ) -> Bool {
        guard !model.isShutDown,
              model.isWorkerReady,
              !model.document.isOpening else {
            return false
        }
        guard model.library.recent.contains(where: { $0.filePath == entry.filePath }) else {
            return false
        }
        if let controller {
            guard !controller.unavailableDocumentPaths.contains(entry.filePath),
                  !controller.removingDocumentPaths.contains(entry.filePath) else {
                return false
            }
        }
        return true
    }

    /// Validates synchronously whether removing `entry` from recents is currently permitted
    /// (rejecting stale or already-removing entries before dispatch).
    public static func canRemoveRecent(
        _ entry: LibraryEntry,
        in model: AppModel,
        controller: ReaderLibraryController? = nil
    ) -> Bool {
        guard !model.isShutDown, model.isWorkerReady else {
            return false
        }
        guard model.library.recent.contains(where: { $0.filePath == entry.filePath }) else {
            return false
        }
        if let controller, controller.removingDocumentPaths.contains(entry.filePath) {
            return false
        }
        return true
    }

    /// Builds ``LibraryActions`` bound to ``AppModel``, external file picker callback, and optional
    /// ``ReaderLibraryController`` with pre-hop and post-hop stale-callback rejection.
    public static func makeActions(
        for model: AppModel,
        controller: ReaderLibraryController? = nil,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)? = nil
    ) -> LibraryActions {
        let retryAction = makeRetryAction(
            for: model,
            controller: controller,
            onDocumentOpened: onDocumentOpened
        )
        let dismissAction: (@MainActor @Sendable () -> Void)? = if let controller,
            availability(for: model).isReady,
            let source = activeBannerSourceError(for: model, controller: controller)
        {
            {
                controller.dismissBannerError(source.error, in: source.domain)
                if case .open = source {
                    model.dismissOpenError()
                }
                if model.lastError == source.error {
                    model.dismissError()
                }
            }
        } else {
            nil
        }

        return LibraryActions(
            onOpenDocumentPicker: {
                guard model.canOpenDocument, !model.document.isOpening else {
                    return
                }
                onOpenDocumentPicker()
            },
            onOpenRecent: { entry in
                guard canOpenRecent(entry, in: model, controller: controller) else {
                    return
                }
                let path = entry.filePath
                Task { @MainActor in
                    guard canOpenRecent(entry, in: model, controller: controller) else {
                        return
                    }
                    let previousDocumentID = model.document.activeDocument?.id
                    controller?.recordOpeningPath(path, activeDocumentID: previousDocumentID)
                    await model.openDocument(path: path)
                    if let activeDoc = model.document.activeDocument,
                       model.document.openError == nil,
                       !model.document.isOpening,
                       activeDoc.id != previousDocumentID,
                       pathsEquivalent(activeDoc.path, path) {
                        controller?.recordOpenSucceeded(activeDocument: activeDoc)
                        onDocumentOpened?(activeDoc.path)
                    }
                }
            },
            onRemoveRecent: { entry in
                guard canRemoveRecent(entry, in: model, controller: controller) else {
                    return
                }
                let path = entry.filePath
                Task { @MainActor in
                    guard canRemoveRecent(entry, in: model, controller: controller) else {
                        return
                    }
                    controller?.beginRemoving(path: path)
                    await model.removeRecent(entry)
                    let stillPresent = model.library.recent.contains(where: { $0.filePath == path })
                    let hasLibraryFailure = model.library.error.map { error in
                        !isBookmarkError(error) && !isWorkerTerminated(error)
                    } ?? false
                    controller?.finishRemoving(path: path, failed: stillPresent && hasLibraryFailure)
                }
            },
            onRetry: retryAction,
            onDismissError: dismissAction
        )
    }

    // MARK: - Private Error & Retry Helpers

    private enum BannerSourceError {
        case open(ReaderError)
        case library(ReaderError)

        var error: ReaderError {
            switch self {
            case let .open(error), let .library(error):
                error
            }
        }

        var domain: LibraryErrorDomain {
            switch self {
            case .open: .open
            case .library: .library
            }
        }
    }

    private static func isWorkerTerminated(_ error: ReaderError) -> Bool {
        if case .workerTerminated = error {
            return true
        }
        return false
    }

    private static func malformedDetailMatchesOperation(
        _ detail: String,
        operations: [WorkerOperation]
    ) -> Bool {
        let lowered = detail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return false }
        return operations.contains { operation in
            let name = operation.rawValue.lowercased()
            return lowered.hasPrefix("\(name):")
                || lowered.hasPrefix("\(name) ")
                || lowered.contains("'\(name)'")
                || lowered.contains("\"\(name)\"")
        }
    }

    private static func activeBannerSourceError(
        for model: AppModel,
        controller: ReaderLibraryController?
    ) -> BannerSourceError? {
        let openCandidate: BannerSourceError? = {
            guard let openError = model.document.openError,
                  !isWorkerTerminated(openError),
                  !(controller?.isErrorDismissed(openError, in: .open) ?? false) else {
                return nil
            }
            return .open(openError)
        }()

        let libraryCandidate: BannerSourceError? = {
            guard let libraryError = model.library.error,
                  !isWorkerTerminated(libraryError),
                  !isBookmarkError(libraryError) else {
                return nil
            }
            if controller?.libraryErrorOriginatedFromBookmark == true,
               !isRecentRemovalError(libraryError) {
                return nil
            }
            guard !(controller?.isErrorDismissed(libraryError, in: .library) ?? false) else {
                return nil
            }
            return .library(libraryError)
        }()

        if controller?.latestBannerErrorDomain == .library {
            return libraryCandidate ?? openCandidate
        }
        return openCandidate ?? libraryCandidate
    }

    private static func retryableOpenPath(
        for model: AppModel,
        controller: ReaderLibraryController?
    ) -> String? {
        guard model.isWorkerReady,
              !model.isShutDown,
              !model.document.isOpening,
              let openError = model.document.openError,
              !(controller?.isErrorDismissed(openError, in: .open) ?? false) else {
            return nil
        }
        switch openError {
        case .invalidDocumentPath, .workerTerminated, .cancelled:
            return nil
        default:
            break
        }
        return controller?.retryableAttemptedOpenPath(for: model)
    }

    private static func retryableRemovalPath(
        for model: AppModel,
        controller: ReaderLibraryController?
    ) -> String? {
        guard model.isWorkerReady,
              !model.isShutDown,
              let libraryError = model.library.error,
              !isWorkerTerminated(libraryError),
              !isBookmarkError(libraryError),
              !(controller?.isErrorDismissed(libraryError, in: .library) ?? false),
              let path = controller?.lastFailedRemovalPath,
              model.library.recent.contains(where: { $0.filePath == path }),
              !(controller?.removingDocumentPaths.contains(path) ?? false) else {
            return nil
        }
        if controller?.libraryErrorOriginatedFromBookmark == true,
           !isRecentRemovalError(libraryError) {
            return nil
        }
        return path
    }

    private static func makeRetryAction(
        for model: AppModel,
        controller: ReaderLibraryController?,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)?
    ) -> (@MainActor @Sendable () -> Void)? {
        if !model.isShutDown, model.bootstrapState.failureError != nil {
            return {
                guard !model.isShutDown, model.bootstrapState.failureError != nil else {
                    return
                }
                Task { @MainActor in
                    guard !model.isShutDown, model.bootstrapState.failureError != nil else {
                        return
                    }
                    controller?.clearErrorDismissal(for: .bootstrap)
                    await model.retryBootstrap()
                }
            }
        }

        guard availability(for: model).isReady,
              let visibleSource = activeBannerSourceError(for: model, controller: controller) else {
            return nil
        }

        switch visibleSource {
        case .open:
            guard let openPath = retryableOpenPath(for: model, controller: controller) else {
                return nil
            }
            let canRetryOpen: @MainActor () -> Bool = {
                retryableOpenPath(for: model, controller: controller) == openPath
            }
            return {
                guard canRetryOpen() else {
                    return
                }
                Task { @MainActor in
                    guard canRetryOpen() else {
                        return
                    }
                    let previousDocumentID = model.document.activeDocument?.id
                    controller?.recordOpeningPath(openPath, activeDocumentID: previousDocumentID)
                    await model.openDocument(path: openPath)
                    if let activeDoc = model.document.activeDocument,
                       model.document.openError == nil,
                       !model.document.isOpening,
                       activeDoc.id != previousDocumentID,
                       pathsEquivalent(activeDoc.path, openPath) {
                        controller?.recordOpenSucceeded(activeDocument: activeDoc)
                        onDocumentOpened?(activeDoc.path)
                    }
                }
            }

        case .library:
            guard let removalPath = retryableRemovalPath(for: model, controller: controller) else {
                return nil
            }
            let canRetryRemoval: @MainActor () -> Bool = {
                retryableRemovalPath(for: model, controller: controller) == removalPath
            }
            return {
                guard canRetryRemoval() else {
                    return
                }
                Task { @MainActor in
                    guard canRetryRemoval() else {
                        return
                    }
                    controller?.beginRemoving(path: removalPath)
                    await model.removeRecent(path: removalPath)
                    let stillPresent = model.library.recent.contains(where: { $0.filePath == removalPath })
                    let hasLibraryFailure = model.library.error.map { error in
                        !isBookmarkError(error) && !isWorkerTerminated(error)
                    } ?? false
                    controller?.finishRemoving(path: removalPath, failed: stillPresent && hasLibraryFailure)
                }
            }
        }
    }

    private static func pathsEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs {
            return true
        }
        let lhsCanonical = URL(fileURLWithPath: lhs).standardizedFileURL.resolvingSymlinksInPath().path
        let rhsCanonical = URL(fileURLWithPath: rhs).standardizedFileURL.resolvingSymlinksInPath().path
        return lhsCanonical == rhsCanonical
    }
}
