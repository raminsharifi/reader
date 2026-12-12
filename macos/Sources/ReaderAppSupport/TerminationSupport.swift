import AppKit
import Foundation
import ReaderCore
import ReaderState

/// Snapshot of an in-progress WAV export inspected when termination or shutdown is requested.
public struct ActiveExportTerminationContext: Equatable, Sendable {
    public let destinationPath: String?
    public let progress: ExportProgress?
    public let progressText: String?

    public init(
        destinationPath: String?,
        progress: ExportProgress?,
        progressText: String?
    ) {
        self.destinationPath = destinationPath
        self.progress = progress
        self.progressText = progressText
    }

    public var destinationFileName: String? {
        guard let destinationPath else { return nil }
        let trimmed = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let name = URL(fileURLWithPath: trimmed).lastPathComponent
        return name.isEmpty ? trimmed : name
    }
}

/// Decision returned when quitting while a WAV export is still running.
public enum ActiveExportTerminationDecision: Equatable, Sendable {
    /// Keep the app open so the in-progress WAV export can complete without data loss.
    case cancelTermination

    /// Proceed with shutdown, explicitly aborting the in-progress WAV export.
    case terminateAndAbortExport
}

/// Async `@MainActor` policy handler consulted before quitting while a WAV export is active.
public typealias ActiveExportTerminationHandler =
    @MainActor @Sendable (ActiveExportTerminationContext) async -> ActiveExportTerminationDecision

/// Result of executing ``ReaderAppSession/shutdown(forceAbortActiveExport:)``.
public enum ShutdownOutcome: Equatable, Sendable {
    /// Audio stopped, pending persistence flushed, and worker stopped within the shutdown budget.
    case completed(abortedActiveExport: Bool)

    /// Shutdown was deferred without stopping audio or the worker because an export is active.
    case deferredForActiveExport(ActiveExportTerminationContext)

    /// Shutdown exceeded its bounded timeout; fallback playback/worker stop was triggered to allow exit.
    case timedOut(abortedActiveExport: Bool)

    /// Session had already shut down before this request arrived.
    case alreadyShutDown
}

/// Decision returned by ``ReaderAppSession/requestTermination()``.
public enum TerminationDecision: Equatable, Sendable {
    /// Termination was cancelled (for example, to preserve an in-progress WAV export).
    case cancel

    /// Session shut down and is ready to terminate.
    case terminate(ShutdownOutcome)

    /// Session was already shut down; termination can proceed immediately.
    case terminateNow

    public var shouldTerminate: Bool {
        switch self {
        case .cancel:
            false
        case .terminate, .terminateNow:
            true
        }
    }
}

/// AppKit-independent mirror of `NSApplication.TerminateReply` for deterministic coordinator testing.
public enum TerminationReply: Equatable, Sendable {
    case terminateNow
    case terminateCancel
    case terminateLater
}

/// Narrowly scoped macOS confirmation prompt helper for active WAV exports during app quit.
public enum ReaderActiveExportAlert: Sendable {
    public struct Copy: Equatable, Sendable {
        public let title: String
        public let message: String
        public let keepButtonTitle: String
        public let quitButtonTitle: String

        public init(
            title: String,
            message: String,
            keepButtonTitle: String,
            quitButtonTitle: String
        ) {
            self.title = title
            self.message = message
            self.keepButtonTitle = keepButtonTitle
            self.quitButtonTitle = quitButtonTitle
        }
    }

    /// Builds honest user-facing copy warning that quitting aborts the unfinished WAV export.
    public static func makeCopy(for context: ActiveExportTerminationContext) -> Copy {
        let targetDescription: String
        if let fileName = context.destinationFileName {
            targetDescription = "Exporting \"\(fileName)\""
        } else {
            targetDescription = "A WAV export"
        }

        let detailClause: String
        if let progress = context.progress, progress.total > 0, progress.completed > 0 {
            detailClause = " (\(progress.completed) of \(progress.total) segments completed)"
        } else {
            detailClause = ""
        }

        let message = "\(targetDescription)\(detailClause) is still in progress. Quitting now will stop the export and the WAV file will not be saved."
        return Copy(
            title: "WAV Export in Progress",
            message: message,
            keepButtonTitle: "Keep Exporting",
            quitButtonTitle: "Quit and Abort Export"
        )
    }

    /// Presents a native macOS warning alert asking the user whether to keep exporting or quit.
    @MainActor
    public static func confirmTermination(
        for context: ActiveExportTerminationContext
    ) async -> ActiveExportTerminationDecision {
        let copy = makeCopy(for: context)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: copy.keepButtonTitle)
        let quitButton = alert.addButton(withTitle: copy.quitButtonTitle)
        quitButton.hasDestructiveAction = true

        let response = alert.runModal()
        return response == .alertSecondButtonReturn
            ? .terminateAndAbortExport
            : .cancelTermination
    }
}

/// Coordinates macOS app termination requests against ``ReaderAppSession`` with coalescing,
/// honest active-export checks, and bounded async shutdown.
@MainActor
public final class ReaderTerminationCoordinator {
    private weak var session: ReaderAppSession?
    private var activeTerminationTask: Task<Void, Never>?
    private var pendingReplies: [@MainActor (Bool) -> Void] = []

    public private(set) var isTerminating: Bool = false
    public private(set) var lastDecision: TerminationDecision?

    public init(session: ReaderAppSession? = nil) {
        self.session = session
    }

    public func attach(session: ReaderAppSession) {
        self.session = session
    }

    /// Begins handling a macOS termination request.
    ///
    /// Returns `.terminateNow` immediately when no live session requires async teardown.
    /// Otherwise returns `.terminateLater`, runs ``ReaderAppSession/requestTermination()``,
    /// and invokes `reply(shouldTerminate)` on `@MainActor` once complete.
    public func beginTermination(
        reply: @escaping @MainActor (Bool) -> Void
    ) -> TerminationReply {
        if isTerminating || activeTerminationTask != nil {
            pendingReplies.append(reply)
            return .terminateLater
        }

        guard let session else {
            lastDecision = .terminateNow
            return .terminateNow
        }

        if !session.hasInFlightTerminationOrShutdown && session.appModel.isShutDown {
            lastDecision = .terminateNow
            return .terminateNow
        }

        isTerminating = true
        pendingReplies.append(reply)

        let task = Task { @MainActor [weak self, weak session] in
            guard let self else { return }
            let decision: TerminationDecision
            if let session {
                decision = await session.requestTermination()
            } else {
                decision = .terminateNow
            }
            self.lastDecision = decision
            self.isTerminating = false
            self.activeTerminationTask = nil

            let callbacks = self.pendingReplies
            self.pendingReplies.removeAll(keepingCapacity: false)
            for callback in callbacks {
                callback(decision.shouldTerminate)
            }
        }
        activeTerminationTask = task
        return .terminateLater
    }

    /// Awaits completion of any in-flight termination task (useful in deterministic tests).
    public func waitForActiveTermination() async {
        await activeTerminationTask?.value
    }
}

/// Thread-safe weak delegate storage allowing ``ReaderWindowCloseGuard`` to forward nonisolated
/// Objective-C `NSWindowDelegate` runtime queries (`responds(to:)`, `forwardingTarget(for:)`)
/// cleanly under Swift 6 strict concurrency without mutating actor-isolated state.
private final class WeakWindowDelegateStorage: @unchecked Sendable {
    private let lock = NSLock()
    private weak var delegate: (any NSWindowDelegate)?

    func get() -> (any NSWindowDelegate)? {
        lock.lock()
        let current = delegate
        lock.unlock()
        return current
    }

    func set(_ newValue: (any NSWindowDelegate)?) {
        lock.lock()
        delegate = newValue
        lock.unlock()
    }

    func take() -> (any NSWindowDelegate)? {
        lock.lock()
        let current = delegate
        delegate = nil
        lock.unlock()
        return current
    }
}

/// Forwarding `NSWindowDelegate` guard that intercepts window close (`Cmd+W` or red close button)
/// when single-window quit-on-close is enabled, running bounded termination via
/// ``ReaderTerminationCoordinator`` *before* closing the `NSWindow`.
///
/// If a WAV export is active and the user cancels quit ("Keep Exporting"), the window remains open
/// and visible rather than closing first and stranding the running export windowless.
@MainActor
public final class ReaderWindowCloseGuard: NSObject, NSWindowDelegate {
    private let originalDelegateStorage = WeakWindowDelegateStorage()
    private weak var attachedWindow: NSWindow?
    private weak var terminationCoordinator: ReaderTerminationCoordinator?
    private var isEnabled: Bool
    private var onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?
    private var isAllowingWindowClose: Bool = false
    private var didConfirmTermination: Bool = false

    public init(
        terminationCoordinator: ReaderTerminationCoordinator?,
        isEnabled: Bool = true,
        onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)? = nil
    ) {
        self.terminationCoordinator = terminationCoordinator
        self.isEnabled = isEnabled
        self.onTerminationConfirmed = onTerminationConfirmed
        super.init()
    }

    /// Updates live coordinator, enabled state, and confirmation hook without detaching.
    public func configure(
        terminationCoordinator: ReaderTerminationCoordinator?,
        isEnabled: Bool,
        onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?
    ) {
        self.terminationCoordinator = terminationCoordinator
        self.isEnabled = isEnabled
        self.onTerminationConfirmed = onTerminationConfirmed
    }

    /// Installs this close guard on `window`, preserving any pre-existing `NSWindowDelegate`.
    public func attach(to window: NSWindow) {
        if attachedWindow === window {
            if let currentDelegate = window.delegate, currentDelegate !== self {
                originalDelegateStorage.set(currentDelegate)
                window.delegate = self
            }
            return
        }
        if let previous = attachedWindow {
            detach(from: previous)
        }
        attachedWindow = window
        isAllowingWindowClose = false
        didConfirmTermination = false
        if let existing = window.delegate, existing !== self {
            originalDelegateStorage.set(existing)
        } else {
            originalDelegateStorage.set(nil)
        }
        window.delegate = self
    }

    /// Restores the original `NSWindowDelegate` if this guard is currently installed on `window`.
    public func detach(from window: NSWindow) {
        let original = originalDelegateStorage.take()
        if window.delegate === self {
            window.delegate = original
        }
        if attachedWindow === window {
            attachedWindow = nil
        }
    }

    private var originalDelegate: (any NSWindowDelegate)? {
        originalDelegateStorage.get()
    }

    // MARK: - Objective-C Delegate Forwarding

    public nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return true
        }
        if super.responds(to: aSelector) {
            return true
        }
        return originalDelegateStorage.get()?.responds(to: aSelector) ?? false
    }

    public nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return nil
        }
        if let forwarded = originalDelegateStorage.get(), forwarded.responds(to: aSelector) {
            return forwarded
        }
        return super.forwardingTarget(for: aSelector)
    }

    // MARK: - NSWindowDelegate

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isEnabled, !isAllowingWindowClose, let terminationCoordinator else {
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }

        let reply = terminationCoordinator.beginTermination { [weak self, weak sender] shouldTerminate in
            guard let self else { return }
            if shouldTerminate {
                guard !self.didConfirmTermination else { return }
                self.didConfirmTermination = true
                self.isAllowingWindowClose = true
                if let onTerminationConfirmed = self.onTerminationConfirmed {
                    onTerminationConfirmed(sender)
                } else {
                    sender?.close()
                }
            } else if let sender, sender.alphaValue > 0 {
                sender.makeKeyAndOrderFront(nil)
            }
        }

        switch reply {
        case .terminateNow:
            isAllowingWindowClose = true
            if !didConfirmTermination {
                didConfirmTermination = true
                if let onTerminationConfirmed {
                    onTerminationConfirmed(sender)
                    return false
                }
            }
            return originalDelegate?.windowShouldClose?(sender) ?? true

        case .terminateCancel, .terminateLater:
            return false
        }
    }
}

/// Narrowly scoped `NSApplicationDelegate` for the SwiftUI `@main` macOS shell.
///
/// Bridges Finder `application(_:open:)` URLs (including pre-attachment buffering), activation
/// policy promotion, Dock reopen / main-window presentation, and bounded async
/// `applicationShouldTerminate(_:)` shutdown via ``ReaderTerminationCoordinator``.
@MainActor
public final class ReaderApplicationDelegate: NSObject, NSApplicationDelegate {
    public let terminationCoordinator: ReaderTerminationCoordinator

    /// Controls `applicationShouldTerminateAfterLastWindowClosed(_:)`.
    /// Defaults to `false` (standard macOS document-app lifecycle); single-window shells opt in.
    public var terminatesAfterLastWindowClosed: Bool = false

    /// Promotes `NSApp` to `.regular` activation policy during launch when installed as `NSApp.delegate`.
    /// Guarded by `app.delegate === self` so headless test runners are never affected.
    public var activatesAsRegularApplicationOnLaunch: Bool = true

    private weak var session: ReaderAppSession?
    private var bufferedExternalOpenBatches: [[URL]] = []
    private var mainWindowPresenter: (@MainActor () -> Void)?
    private var pendingMainWindowPresentation: Bool = false
    private let terminationReplySink: @MainActor (NSApplication, Bool) -> Void

    public convenience override init() {
        self.init { application, shouldTerminate in
            application.reply(toApplicationShouldTerminate: shouldTerminate)
        }
    }

    init(terminationReplySink: @escaping @MainActor (NSApplication, Bool) -> Void) {
        self.terminationCoordinator = ReaderTerminationCoordinator()
        self.terminationReplySink = terminationReplySink
        super.init()
    }

    /// Registers the SwiftUI main-window presenter (e.g., `openWindow(id: "reader")` + order front)
    /// and flushes any pending cold Finder/Dock window presentation request.
    public func registerMainWindowPresenter(_ presenter: @escaping @MainActor () -> Void) {
        mainWindowPresenter = presenter
        if pendingMainWindowPresentation {
            pendingMainWindowPresentation = false
            presenter()
        }
    }

    /// Requests presentation of the main reader window, buffering until a presenter is registered.
    public func presentMainWindow() {
        if let mainWindowPresenter {
            pendingMainWindowPresentation = false
            mainWindowPresenter()
        } else {
            pendingMainWindowPresentation = true
        }
    }

    /// Attaches the root ``ReaderAppSession`` and immediately flushes any Finder open URLs
    /// delivered by macOS before the SwiftUI shell finished initializing.
    public func attach(session: ReaderAppSession) {
        self.session = session
        terminationCoordinator.attach(session: session)

        guard !bufferedExternalOpenBatches.isEmpty else {
            return
        }
        let batches = bufferedExternalOpenBatches
        bufferedExternalOpenBatches.removeAll(keepingCapacity: false)
        for batch in batches {
            _ = session.handleExternalOpenURLs(batch)
        }
        presentMainWindow()
    }

    /// Receives Finder / LaunchServices external file-open batches before or after ``attach(session:)``.
    public func receiveExternalOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let session {
            _ = session.handleExternalOpenURLs(urls)
            presentMainWindow()
        } else {
            pendingMainWindowPresentation = true
            if bufferedExternalOpenBatches.last == urls {
                return
            }
            bufferedExternalOpenBatches.append(urls)
        }
    }

    private func promoteActivationPolicyIfActiveDelegate(for notification: Notification) {
        guard activatesAsRegularApplicationOnLaunch,
              let app = notification.object as? NSApplication,
              app.delegate === self else {
            return
        }
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }
    }

    // MARK: - NSApplicationDelegate

    public func applicationWillFinishLaunching(_ notification: Notification) {
        promoteActivationPolicyIfActiveDelegate(for: notification)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        promoteActivationPolicyIfActiveDelegate(for: notification)
        if activatesAsRegularApplicationOnLaunch,
           let app = notification.object as? NSApplication,
           app.delegate === self {
            presentMainWindow()
            app.activate()
        } else if pendingMainWindowPresentation {
            presentMainWindow()
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            presentMainWindow()
        } else if let frontWindow = sender.windows.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            frontWindow.makeKeyAndOrderFront(nil)
            if activatesAsRegularApplicationOnLaunch, sender.delegate === self {
                sender.activate()
            }
        } else {
            presentMainWindow()
        }
        return true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        receiveExternalOpenURLs(urls)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = terminationCoordinator.beginTermination { [terminationReplySink] shouldTerminate in
            terminationReplySink(sender, shouldTerminate)
        }
        switch reply {
        case .terminateNow:
            return .terminateNow
        case .terminateCancel:
            return .terminateCancel
        case .terminateLater:
            return .terminateLater
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        session?.handleApplicationWillTerminate()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        terminatesAfterLastWindowClosed
    }
}
