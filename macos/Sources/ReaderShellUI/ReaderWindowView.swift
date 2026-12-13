import AppKit
import CoreGraphics
import ReaderAppSupport
import ReaderCore
import ReaderDesign
import ReaderSidebarUI
import ReaderSpeechUI
import ReaderState
import ReaderTransportUI
import ReaderWorkspaceUI
import SwiftUI

/// Unified native macOS SwiftUI reader window composing ``ReaderSidebarView``, ``ReaderWelcomeView``,
/// ``ReadingWorkspace``, ``ReaderSentenceQueueView``, ``ReaderTransportBarView``, ``SpeechSettingsSheet``,
/// WAV export sheets/banners, file importer, drag-and-drop, `.onOpenURL`, and focused keyboard shortcuts.
public struct ReaderWindowView: View {
    private let shellModel: ReaderShellModel
    private let autoStartSession: Bool
    private let autoScrollToHighlight: Bool
    private let applyPreferredColorScheme: Bool
    private let minimumContentSize: CGSize?
    private let pdfImagePreparer: PDFPageImagePreparer
    private let windowCloseTerminationCoordinator: ReaderTerminationCoordinator?
    private let terminatesOnWindowClose: Bool
    private let onWindowCloseTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?
    private let onAttachWindow: (@MainActor (NSWindow) -> Void)?
    private let onPrepareSession: (@MainActor () -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasPreparedSession: Bool = false

    public init(
        shellModel: ReaderShellModel,
        autoStartSession: Bool = true,
        autoScrollToHighlight: Bool = true,
        applyPreferredColorScheme: Bool = true,
        minimumContentSize: CGSize? = CGSize(width: 980, height: 600),
        pdfImagePreparer: PDFPageImagePreparer = .live,
        windowCloseTerminationCoordinator: ReaderTerminationCoordinator? = nil,
        terminatesOnWindowClose: Bool = false,
        onWindowCloseTerminationConfirmed: (@MainActor (NSWindow?) -> Void)? = nil,
        onAttachWindow: (@MainActor (NSWindow) -> Void)? = nil,
        onPrepareSession: (@MainActor () -> Void)? = nil
    ) {
        self.shellModel = shellModel
        self.autoStartSession = autoStartSession
        self.autoScrollToHighlight = autoScrollToHighlight
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self.minimumContentSize = minimumContentSize
        self.pdfImagePreparer = pdfImagePreparer
        self.windowCloseTerminationCoordinator = windowCloseTerminationCoordinator
        self.terminatesOnWindowClose = terminatesOnWindowClose
        self.onWindowCloseTerminationConfirmed = onWindowCloseTerminationConfirmed
        self.onAttachWindow = onAttachWindow
        self.onPrepareSession = onPrepareSession
    }

    public var body: some View {
        @Bindable var bindableShell = shellModel
        let preferences = shellModel.appModel.preferences
        let covered = shellModel.shouldShowLaunchIntro(reduceMotion: reduceMotion)

        shellSplitView(columnVisibility: $bindableShell.columnVisibility, isCovered: covered)
            .frame(
                minWidth: minimumContentSize?.width,
                minHeight: minimumContentSize?.height
            )
            .modifier(ReaderLaunchPresentation(shellModel: shellModel, reduceMotion: reduceMotion))
            .readerTheme(
                preferences.theme,
                fontSize: preferences.fontSize,
                applyPreferredColorScheme: applyPreferredColorScheme
            )
            .readerWindowKeyboardShortcuts(controller: shellModel.commandController)
            .fileImporter(
                isPresented: $bindableShell.isFileImporterPresented,
                allowedContentTypes: ReaderDocumentTypes.supportedContentTypes
            ) { result in
                shellModel.dispatchFileImporterResult(result)
            }
            .onDrop(
                of: ReaderDocumentTypes.dropContentTypes,
                isTargeted: $bindableShell.isDropTargeted
            ) { providers in
                shellModel.handleDroppedItemProviders(providers)
            }
            .onOpenURL { url in
                _ = shellModel.handleOpenURL(url)
            }
            .speechSettingsSheet(
                isPresented: $bindableShell.isSpeechSettingsPresented,
                appModel: shellModel.appModel
            )
            .sheet(
                isPresented: $bindableShell.isCudaComputeSheetPresented,
                onDismiss: {
                    shellModel.hasAnsweredCudaPrompt = true
                }
            ) {
                ReaderCudaComputeSheet(shellModel: shellModel)
                    .readerTheme(
                        preferences.theme,
                        fontSize: preferences.fontSize,
                        applyPreferredColorScheme: applyPreferredColorScheme
                    )
            }
            .wavExportPresentation(
                appModel: shellModel.appModel,
                controller: shellModel.exportController
            )
            .background(
                ReaderWindowHostBridge(
                    terminationCoordinator: windowCloseTerminationCoordinator,
                    terminatesOnWindowClose: terminatesOnWindowClose,
                    onTerminationConfirmed: onWindowCloseTerminationConfirmed,
                    onAttachWindow: onAttachWindow,
                    isCovered: covered
                )
            )
            .overlay {
                if shellModel.isDropTargeted {
                    ReaderWindowDropOverlay()
                }
            }
            .navigationTitle(shellModel.windowTitle)
            .task {
                if !hasPreparedSession {
                    hasPreparedSession = true
                    onPrepareSession?()
                }
                if autoStartSession {
                    await shellModel.startSessionIfNeeded()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ShellAccessibilityID.windowRoot)
    }

    private func shellSplitView(
        columnVisibility: Binding<NavigationSplitViewVisibility>,
        isCovered: Bool
    ) -> some View {
        // Each split column has its own AppKit hosting view and accessibility subtree.
        NavigationSplitView(columnVisibility: columnVisibility) {
            ReaderSidebarView(
                model: shellModel.appModel,
                navigation: shellModel.sidebarNavigation,
                applyPreferredColorScheme: false,
                onOpenDocumentPicker: {
                    shellModel.presentFileImporter()
                },
                onDocumentOpened: { path in
                    shellModel.handleDocumentOpened(path: path)
                }
            )
            .accessibilityHidden(isCovered)
            .navigationSplitViewColumnWidth(min: 254, ideal: 276, max: 360)
        } detail: {
            detailColumn
                .accessibilityHidden(isCovered)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(isCovered ? .hidden : .automatic, for: .windowToolbar)
    }

    private var detailColumn: some View {
        ReaderWindowDetailColumn(
            shellModel: shellModel,
            autoScrollToHighlight: autoScrollToHighlight,
            pdfImagePreparer: pdfImagePreparer
        )
    }
}

private struct ReaderWindowDetailColumn: View {
    let shellModel: ReaderShellModel
    let autoScrollToHighlight: Bool
    let pdfImagePreparer: PDFPageImagePreparer

    @Environment(\.readerThemeStyle) private var style

    var body: some View {
        let palette = style.palette

        VStack(spacing: 0) {
            ReaderShellHeaderView(shellModel: shellModel)

            ReaderShellBannersView(shellModel: shellModel)

            centerSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(palette.border.color)
                .frame(height: style.borderWidth)

            ReaderTransportBarView(controller: shellModel.transportController)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellAccessibilityID.detailColumn)
    }

    @ViewBuilder
    private var centerSurface: some View {
        if shellModel.shouldShowWelcome {
            ReaderWelcomeView(
                model: shellModel.appModel,
                controller: shellModel.sidebarNavigation.libraryController,
                applyPreferredColorScheme: false,
                onOpenDocumentPicker: {
                    shellModel.presentFileImporter()
                },
                onDocumentOpened: { path in
                    shellModel.handleDocumentOpened(path: path)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Keep ReadingWorkspace as the unconditional first child of HSplitView so
            // ReaderTextView / ReaderPlatformTextView identity persists across queue toggles.
            HSplitView {
                ReadingWorkspace(
                    model: shellModel.appModel,
                    autoScrollToHighlight: autoScrollToHighlight,
                    applyPreferredColorScheme: false,
                    imagePreparer: pdfImagePreparer,
                    onSelectionChange: { selectedText in
                        shellModel.handleWorkspaceSelectionChange(selectedText)
                    }
                )
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)

                if shellModel.isQueuePanelVisible {
                    ReaderSentenceQueueView(
                        model: shellModel.appModel,
                        autoScrollToActive: autoScrollToHighlight,
                        applyPreferredColorScheme: false
                    )
                    .frame(minWidth: 220, idealWidth: 270, maxWidth: 340, maxHeight: .infinity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(ShellAccessibilityID.queueInspector)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ReaderWindowDropOverlay: View {
    @Environment(\.readerThemeStyle) private var style

    var body: some View {
        let palette = style.palette

        ZStack {
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.background.color.opacity(0.72))

            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    palette.accent.color,
                    style: StrokeStyle(lineWidth: 2.5, dash: [8, 6])
                )
                .padding(12)

            VStack(spacing: 8) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(palette.accent.color)
                    .accessibilityHidden(true)

                Text("Drop EPUB or PDF to Open")
                    .font(style.typography.uiSectionTitleFont)
                    .foregroundStyle(palette.text.color)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .readerSurfaceCard()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drop EPUB or PDF file to open")
        .accessibilityIdentifier(ShellAccessibilityID.dropOverlay)
    }
}

/// Zero-size `NSViewRepresentable` bridging the hosted `NSWindow` to ``ReaderWindowCloseGuard``
/// and main-window presentation hooks without replacing SwiftUI scene management.
private struct ReaderWindowHostBridge: NSViewRepresentable {
    let terminationCoordinator: ReaderTerminationCoordinator?
    let terminatesOnWindowClose: Bool
    let onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?
    let onAttachWindow: (@MainActor (NSWindow) -> Void)?
    let isCovered: Bool

    @MainActor
    final class Coordinator {
        private var closeGuard: ReaderWindowCloseGuard?
        private weak var attachedWindow: NSWindow?
        private weak var observedWindow: NSWindow?
        private weak var observedToolbar: NSToolbar?
        private weak var lastReportedWindow: NSWindow?
        private var currentIsCovered = false
        private var didSuppressWindowChrome = false
        private var savedTitlebarSeparatorStyle: NSTitlebarSeparatorStyle?
        private var isApplyingWindowChrome = false
        private var windowToolbarObservation: NSKeyValueObservation?
        private var toolbarVisibilityObservation: NSKeyValueObservation?

        func sync(
            window: NSWindow?,
            terminationCoordinator: ReaderTerminationCoordinator?,
            terminatesOnWindowClose: Bool,
            onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?,
            onAttachWindow: (@MainActor (NSWindow) -> Void)?,
            isCovered: Bool
        ) {
            currentIsCovered = isCovered

            if let previous = observedWindow, previous !== window {
                windowToolbarObservation = nil
                restoreWindowChromeIfNeeded(on: previous)
                observedWindow = nil
            }

            if let previous = attachedWindow, previous !== window {
                closeGuard?.detach(from: previous)
                attachedWindow = nil
            }

            guard let window else {
                windowToolbarObservation = nil
                restoreWindowChromeIfNeeded(on: observedWindow)
                observedWindow = nil
                if let previous = attachedWindow {
                    closeGuard?.detach(from: previous)
                    attachedWindow = nil
                }
                return
            }

            if terminatesOnWindowClose, let terminationCoordinator {
                let guardDelegate: ReaderWindowCloseGuard
                if let existing = closeGuard {
                    existing.configure(
                        terminationCoordinator: terminationCoordinator,
                        isEnabled: true,
                        onTerminationConfirmed: onTerminationConfirmed
                    )
                    guardDelegate = existing
                } else {
                    guardDelegate = ReaderWindowCloseGuard(
                        terminationCoordinator: terminationCoordinator,
                        isEnabled: true,
                        onTerminationConfirmed: onTerminationConfirmed
                    )
                    closeGuard = guardDelegate
                }
                guardDelegate.attach(to: window)
                attachedWindow = window
            } else if let closeGuard {
                closeGuard.detach(from: window)
                attachedWindow = nil
            }

            if observedWindow !== window {
                observedWindow = window
                observedToolbar = nil
                toolbarVisibilityObservation = nil
                windowToolbarObservation = window.observe(\.toolbar, options: [.initial, .new]) { [weak self] targetWindow, _ in
                    MainActor.assumeIsolated {
                        self?.applyWindowChrome(to: targetWindow)
                    }
                }
            }

            applyWindowChrome(to: window)

            if lastReportedWindow !== window {
                lastReportedWindow = window
                onAttachWindow?(window)
            }
        }

        func syncWindowChromeIfNeeded() {
            guard let window = observedWindow else { return }
            applyWindowChrome(to: window)
        }

        func teardown() {
            windowToolbarObservation = nil
            restoreWindowChromeIfNeeded(on: observedWindow)
            observedWindow = nil
            if let previous = attachedWindow {
                closeGuard?.detach(from: previous)
                attachedWindow = nil
            }
        }

        private func applyWindowChrome(to window: NSWindow) {
            guard observedWindow === window, !isApplyingWindowChrome else { return }

            if currentIsCovered {
                isApplyingWindowChrome = true
                defer { isApplyingWindowChrome = false }

                didSuppressWindowChrome = true
                if savedTitlebarSeparatorStyle == nil {
                    savedTitlebarSeparatorStyle = window.titlebarSeparatorStyle
                }
                if window.titlebarSeparatorStyle != .none {
                    window.titlebarSeparatorStyle = .none
                }

                if let toolbar = window.toolbar {
                    if observedToolbar !== toolbar {
                        observedToolbar = toolbar
                        toolbarVisibilityObservation = toolbar.observe(\.isVisible, options: [.new]) { [weak self, weak window] _, _ in
                            MainActor.assumeIsolated {
                                guard let self, let window else { return }
                                self.applyWindowChrome(to: window)
                            }
                        }
                    }
                    if toolbar.isVisible {
                        toolbar.isVisible = false
                    }
                } else {
                    toolbarVisibilityObservation = nil
                    observedToolbar = nil
                }
            } else if didSuppressWindowChrome {
                restoreWindowChromeIfNeeded(on: window)
            } else {
                toolbarVisibilityObservation = nil
                observedToolbar = nil
            }
        }

        private func restoreWindowChromeIfNeeded(on window: NSWindow?) {
            guard didSuppressWindowChrome else {
                toolbarVisibilityObservation = nil
                observedToolbar = nil
                return
            }
            guard !isApplyingWindowChrome else { return }
            isApplyingWindowChrome = true
            defer { isApplyingWindowChrome = false }

            didSuppressWindowChrome = false
            toolbarVisibilityObservation = nil
            observedToolbar = nil

            if let saved = savedTitlebarSeparatorStyle {
                window?.titlebarSeparatorStyle = saved
                savedTitlebarSeparatorStyle = nil
            }
            window?.toolbar?.isVisible = true
        }
    }

    final class AnchorView: NSView {
        var onWindowChanged: (@MainActor (NSWindow?) -> Void)?
        var onWindowStateNeedsSync: (@MainActor () -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }

        override func layout() {
            super.layout()
            onWindowStateNeedsSync?()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        view.isHidden = true
        let coordinator = context.coordinator
        view.onWindowChanged = { [weak coordinator] window in
            coordinator?.sync(
                window: window,
                terminationCoordinator: terminationCoordinator,
                terminatesOnWindowClose: terminatesOnWindowClose,
                onTerminationConfirmed: onTerminationConfirmed,
                onAttachWindow: onAttachWindow,
                isCovered: isCovered
            )
        }
        view.onWindowStateNeedsSync = { [weak coordinator] in
            coordinator?.syncWindowChromeIfNeeded()
        }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        let coordinator = context.coordinator
        nsView.onWindowChanged = { [weak coordinator] window in
            coordinator?.sync(
                window: window,
                terminationCoordinator: terminationCoordinator,
                terminatesOnWindowClose: terminatesOnWindowClose,
                onTerminationConfirmed: onTerminationConfirmed,
                onAttachWindow: onAttachWindow,
                isCovered: isCovered
            )
        }
        nsView.onWindowStateNeedsSync = { [weak coordinator] in
            coordinator?.syncWindowChromeIfNeeded()
        }
        coordinator.sync(
            window: nsView.window,
            terminationCoordinator: terminationCoordinator,
            terminatesOnWindowClose: terminatesOnWindowClose,
            onTerminationConfirmed: onTerminationConfirmed,
            onAttachWindow: onAttachWindow,
            isCovered: isCovered
        )
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.onWindowChanged = nil
        nsView.onWindowStateNeedsSync = nil
        coordinator.teardown()
    }
}
