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

        shellSplitView(columnVisibility: $bindableShell.columnVisibility)
            .frame(
                minWidth: minimumContentSize?.width,
                minHeight: minimumContentSize?.height
            )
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
            .wavExportPresentation(
                appModel: shellModel.appModel,
                controller: shellModel.exportController
            )
            .background(
                ReaderWindowHostBridge(
                    terminationCoordinator: windowCloseTerminationCoordinator,
                    terminatesOnWindowClose: terminatesOnWindowClose,
                    onTerminationConfirmed: onWindowCloseTerminationConfirmed,
                    onAttachWindow: onAttachWindow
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
        columnVisibility: Binding<NavigationSplitViewVisibility>
    ) -> some View {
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
            .navigationSplitViewColumnWidth(min: 254, ideal: 276, max: 360)
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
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

    final class Coordinator {
        private var closeGuard: ReaderWindowCloseGuard?
        private weak var attachedWindow: NSWindow?
        private weak var lastReportedWindow: NSWindow?

        @MainActor
        func sync(
            window: NSWindow?,
            terminationCoordinator: ReaderTerminationCoordinator?,
            terminatesOnWindowClose: Bool,
            onTerminationConfirmed: (@MainActor (NSWindow?) -> Void)?,
            onAttachWindow: (@MainActor (NSWindow) -> Void)?
        ) {
            if let previous = attachedWindow, previous !== window {
                closeGuard?.detach(from: previous)
                attachedWindow = nil
            }

            guard let window else {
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

            if lastReportedWindow !== window {
                lastReportedWindow = window
                onAttachWindow?(window)
            }
        }

        @MainActor
        func teardown() {
            if let previous = attachedWindow {
                closeGuard?.detach(from: previous)
                attachedWindow = nil
            }
        }
    }

    final class AnchorView: NSView {
        var onWindowChanged: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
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
                onAttachWindow: onAttachWindow
            )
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
                onAttachWindow: onAttachWindow
            )
        }
        coordinator.sync(
            window: nsView.window,
            terminationCoordinator: terminationCoordinator,
            terminatesOnWindowClose: terminatesOnWindowClose,
            onTerminationConfirmed: onTerminationConfirmed,
            onAttachWindow: onAttachWindow
        )
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.onWindowChanged = nil
        coordinator.teardown()
    }
}
