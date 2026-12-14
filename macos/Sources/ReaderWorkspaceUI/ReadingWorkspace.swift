import ReaderCore
import ReaderDesign
import ReaderState
import ReaderText
import SwiftUI

/// Captured document, section, and section-content snapshot validating deferred text actions
/// against concurrent navigation, document switches, mode changes, or OCR replacements.
struct WorkspaceTextActionOrigin: Equatable, Sendable {
    let documentID: DocumentID
    let sectionIndex: Int
    let section: DocumentSection

    @MainActor
    func isValid(in model: AppModel) -> Bool {
        guard !model.isShutDown,
              model.isWorkerReady,
              !model.document.isOpening,
              let activeDoc = model.document.activeDocument,
              activeDoc.id == documentID,
              model.document.position.sectionIndex == sectionIndex,
              (!activeDoc.isPDF || model.pdf.showsTextPane),
              let currentSection = model.document.currentSection,
              currentSection == section else {
            return false
        }
        return true
    }
}

/// Identifies the active text pane instance and document/section/content epoch so external
/// selection state is explicitly invalidated on pane teardown or context changes, and delayed
/// clears from superseded panes or sections can never overwrite newer selections.
@MainActor
final class WorkspaceSelectionCoordinator {
    private var activePaneID: UUID?
    private var activeOrigin: WorkspaceTextActionOrigin?
    private var lastReportedSelection: String = ""
    private var fallbackConsumer: (@MainActor @Sendable (String) -> Void)?

    init(consumer: (@MainActor @Sendable (String) -> Void)? = nil) {
        self.fallbackConsumer = consumer
    }

    func setFallbackConsumer(_ consumer: (@MainActor @Sendable (String) -> Void)?) {
        fallbackConsumer = consumer
    }

    func activate(
        paneID: UUID,
        origin: WorkspaceTextActionOrigin,
        consumer: (@MainActor @Sendable (String) -> Void)?
    ) {
        fallbackConsumer = consumer
        guard activePaneID != paneID || activeOrigin != origin else {
            return
        }
        activePaneID = paneID
        activeOrigin = origin
        emitClearIfNeeded(using: consumer)
    }

    func updateOrigin(
        paneID: UUID,
        origin: WorkspaceTextActionOrigin,
        consumer: (@MainActor @Sendable (String) -> Void)?
    ) {
        fallbackConsumer = consumer
        guard activePaneID == paneID || activePaneID == nil else {
            return
        }
        guard activePaneID != paneID || activeOrigin != origin else {
            return
        }
        activePaneID = paneID
        activeOrigin = origin
        emitClearIfNeeded(using: consumer)
    }

    func deactivateIfMatching(
        paneID: UUID,
        consumer: (@MainActor @Sendable (String) -> Void)?
    ) {
        guard activePaneID == paneID else {
            return
        }
        activePaneID = nil
        activeOrigin = nil
        emitClearIfNeeded(using: consumer ?? fallbackConsumer)
    }

    func invalidateActiveSelection(
        consumer: (@MainActor @Sendable (String) -> Void)?
    ) {
        activePaneID = nil
        activeOrigin = nil
        emitClearIfNeeded(using: consumer ?? fallbackConsumer)
    }

    func makeSelectionHandler(
        paneID: UUID,
        origin: WorkspaceTextActionOrigin,
        consumer: (@MainActor @Sendable (String) -> Void)?
    ) -> (@MainActor @Sendable (String) -> Void)? {
        guard let consumer else {
            return nil
        }
        return { [weak self] text in
            self?.receiveSelection(
                text,
                fromPaneID: paneID,
                origin: origin,
                consumer: consumer
            )
        }
    }

    private func receiveSelection(
        _ text: String,
        fromPaneID paneID: UUID,
        origin: WorkspaceTextActionOrigin,
        consumer: @escaping @MainActor @Sendable (String) -> Void
    ) {
        fallbackConsumer = consumer
        guard activePaneID == paneID, activeOrigin == origin else {
            return
        }
        guard text != lastReportedSelection else {
            return
        }
        lastReportedSelection = text
        consumer(text)
    }

    private func emitClearIfNeeded(using consumer: (@MainActor @Sendable (String) -> Void)?) {
        guard !lastReportedSelection.isEmpty else {
            return
        }
        lastReportedSelection = ""
        consumer?("")
    }
}

/// Public SwiftUI reading workspace bound to an injected ``AppModel``.
///
/// Composes ``ReaderTextView`` for EPUB and reflowed PDF sections with narration and bookmark
/// callbacks, highlighted sentence scrolling, section updates, PDF split/text/page modes,
/// native scrolling/zoom/fit-width PDF rendering with off-main PNG decoding, and manual/automatic
/// offline OCR controls for scanned PDFs and EPUB figures.
///
/// Excludes surrounding library/navigation sidebars, global commands, playback transport,
/// speech settings, and WAV export (owned by dedicated modules).
public struct ReadingWorkspace: View {
    private let model: AppModel
    private let autoScrollToHighlight: Bool
    private let scrollRequestToken: Int
    private let applyPreferredColorScheme: Bool
    private let onSelectionChange: (@MainActor @Sendable (String) -> Void)?

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    @State private var pdfImageController: PDFPageImageController
    @State private var selectionCoordinator: WorkspaceSelectionCoordinator

    public init(
        model: AppModel,
        autoScrollToHighlight: Bool = true,
        scrollRequestToken: Int = 0,
        applyPreferredColorScheme: Bool = false,
        imagePreparer: PDFPageImagePreparer = .live,
        onSelectionChange: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.model = model
        self.autoScrollToHighlight = autoScrollToHighlight
        self.scrollRequestToken = scrollRequestToken
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self.onSelectionChange = onSelectionChange
        self._pdfImageController = State(initialValue: PDFPageImageController(preparer: imagePreparer))
        self._selectionCoordinator = State(initialValue: WorkspaceSelectionCoordinator(consumer: onSelectionChange))
    }

    private var resolvedStyle: ReaderThemeStyle {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return WorkspaceThemeResolver.resolve(
            injected: injectedStyle,
            theme: model.preferences.theme,
            fontSize: model.preferences.fontSize,
            liveAccessibility: liveAccessibility
        )
    }

    private var isPDFPagePaneVisible: Bool {
        guard let activeDocument = model.document.activeDocument,
              model.document.currentSection != nil else {
            return false
        }
        return activeDocument.isPDF && model.pdf.showsPagePane
    }

    private var isTextPaneVisible: Bool {
        guard let activeDocument = model.document.activeDocument,
              model.document.currentSection != nil else {
            return false
        }
        return !activeDocument.isPDF || model.pdf.showsTextPane
    }

    public var body: some View {
        let style = resolvedStyle
        let content = workspaceRoot(style: style)
            .readerThemeStyle(style)

        if applyPreferredColorScheme {
            content.preferredColorScheme(style.palette.colorScheme)
        } else {
            content
        }
    }

    private func workspaceRoot(style: ReaderThemeStyle) -> some View {
        let palette = style.palette

        return VStack(spacing: 0) {
            if let openError = model.document.openError, model.document.hasDocument {
                openErrorBanner(error: openError, style: style)
            }

            if let activeDocument = model.document.activeDocument {
                if let currentSection = model.document.currentSection {
                    activeDocumentWorkspace(
                        document: activeDocument,
                        section: currentSection,
                        style: style
                    )
                } else {
                    WorkspacePlaceholderView(
                        symbolName: "doc.text",
                        title: "No Readable Sections",
                        message: "\(activeDocument.title) does not contain any readable sections.",
                        accessibilityIdentifier: WorkspaceAccessibilityID.emptySectionsState
                    )
                }
            } else if model.document.isOpening {
                let displayName = model.document.openingPath.map {
                    URL(fileURLWithPath: $0).lastPathComponent
                } ?? "document"
                WorkspacePlaceholderView(
                    symbolName: "book",
                    title: "Opening \(displayName)…",
                    message: "Preparing document text and layout.",
                    showsProgress: true,
                    accessibilityIdentifier: WorkspaceAccessibilityID.openingState
                )
            } else {
                let errorDetail = model.document.openError?.localizedDescription
                WorkspacePlaceholderView(
                    symbolName: errorDetail == nil ? "book.closed" : "exclamationmark.triangle",
                    title: errorDetail == nil ? "No Document Open" : "Unable to Open Document",
                    message: errorDetail ?? "Open an EPUB or PDF document to begin reading.",
                    badgeText: errorDetail == nil ? nil : "Open Failed",
                    badgeVariant: .warning,
                    accessibilityIdentifier: WorkspaceAccessibilityID.emptyDocumentState
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                palette.background.color
                AmbientAuroraBackdropView(variant: .margin)
                    .readerThemeStyle(style)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WorkspaceAccessibilityID.root)
        .onAppear {
            selectionCoordinator.setFallbackConsumer(onSelectionChange)
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            pdfImageController.cancel()
            selectionCoordinator.invalidateActiveSelection(consumer: onSelectionChange)
        }
        .onChange(of: isPDFPagePaneVisible) { _, showsPage in
            if !showsPage {
                pdfImageController.cancel()
            }
        }
        .onChange(of: isTextPaneVisible) { _, showsText in
            if !showsText {
                selectionCoordinator.invalidateActiveSelection(consumer: onSelectionChange)
            }
        }
        .onDisappear {
            pdfImageController.cancel()
            selectionCoordinator.invalidateActiveSelection(consumer: onSelectionChange)
        }
    }

    private func activeDocumentWorkspace(
        document: OpenedDocument,
        section: DocumentSection,
        style: ReaderThemeStyle
    ) -> some View {
        let recognizingSection = model.ocr.recognizingSectionIndex.flatMap {
            document.section(at: $0)
        }
        let errorOrigin = WorkspaceOCRSectionOrigin.failureOrigin(from: model.ocr)
        let ocrPresentation = WorkspaceOCRPresentation(
            isPDF: document.isPDF,
            section: section,
            ocr: model.ocr,
            autoOCREnabled: model.preferences.autoOCRScannedPDF,
            canRunOCR: model.canRunOCR,
            canToggleAutoOCR: model.isWorkerReady && !model.isShutDown,
            documentID: document.id,
            recognizingSection: recognizingSection,
            errorOrigin: errorOrigin
        )
        let currentOCROrigin = WorkspaceOCRSectionOrigin(
            documentID: document.id,
            sectionIndex: section.index
        )

        return VStack(spacing: 0) {
            WorkspaceSectionHeaderBar(
                model: model,
                section: section,
                ocrPresentation: ocrPresentation,
                onRunOCR: {
                    dispatchScopedOCR(for: currentOCROrigin)
                }
            )

            WorkspaceOCRStatusBanner(
                presentation: ocrPresentation,
                onRetryOCR: {
                    guard let liveFailureOrigin = WorkspaceOCRSectionOrigin.failureOrigin(from: model.ocr),
                          liveFailureOrigin == currentOCROrigin,
                          model.document.currentSection?.ocrApplied != true else {
                        return
                    }
                    dispatchScopedOCR(for: liveFailureOrigin)
                }
            )

            workspacePanes(
                document: document,
                section: section,
                style: style
            )
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func dispatchScopedOCR(for origin: WorkspaceOCRSectionOrigin) {
        Task { @MainActor in
            guard !model.isShutDown,
                  model.isWorkerReady,
                  !model.document.isOpening,
                  model.document.activeDocument?.id == origin.documentID,
                  model.document.position.sectionIndex == origin.sectionIndex,
                  model.canRunOCR else {
                return
            }
            await model.runOCR()
        }
    }

    @ViewBuilder
    private func workspacePanes(
        document: OpenedDocument,
        section: DocumentSection,
        style: ReaderThemeStyle
    ) -> some View {
        let showsText = !document.isPDF || model.pdf.showsTextPane
        let showsPage = document.isPDF && model.pdf.showsPagePane

        if showsText {
            // Keeping the text pane as the unconditional first child of HSplitView preserves
            // ReaderTextView and ReaderPlatformTextView identity across Split <-> Text mode changes.
            HSplitView {
                WorkspaceTextPaneHost(
                    model: model,
                    document: document,
                    section: section,
                    style: style,
                    autoScrollToHighlight: autoScrollToHighlight,
                    scrollRequestToken: scrollRequestToken,
                    selectionCoordinator: selectionCoordinator,
                    onSelectionChange: onSelectionChange
                )
                .frame(
                    minWidth: showsPage ? 260 : nil,
                    idealWidth: showsPage ? 460 : nil,
                    maxWidth: .infinity,
                    maxHeight: .infinity
                )
                .padding(.trailing, showsPage ? 4 : 0)

                if showsPage {
                    PDFPagePaneView(
                        model: model,
                        section: section,
                        imageController: pdfImageController
                    )
                    .frame(minWidth: 260, idealWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, 4)
                }
            }
            .accessibilityIdentifier(showsPage ? WorkspaceAccessibilityID.splitContainer : "")
        } else if showsPage {
            PDFPagePaneView(
                model: model,
                section: section,
                imageController: pdfImageController
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openErrorBanner(error: ReaderError, style: ReaderThemeStyle) -> some View {
        let palette = style.palette
        let dismissButton = Button("Dismiss") {
            model.dismissOpenError()
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .accessibilityLabel("Dismiss open error")
        .accessibilityIdentifier(WorkspaceAccessibilityID.openErrorDismissButton)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ReaderStatusBadge("Open Failed", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: true, vertical: false)
                Text(error.localizedDescription)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .lineLimit(2)
                    .frame(minWidth: 140, alignment: .leading)
                Spacer(minLength: 8)
                dismissButton
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ReaderStatusBadge("Open Failed", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    dismissButton
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(error.localizedDescription)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.badgeWarningBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.badgeWarningForeground.color.opacity(0.45))
                .frame(height: style.borderWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open failed: \(error.localizedDescription)")
        .accessibilityIdentifier(WorkspaceAccessibilityID.openErrorBanner)
    }
}

/// Hosts ``ReaderTextView`` with a stable per-mount instance ID, origin-validated deferred action
/// callbacks, and coordinated external selection lifecycle.
private struct WorkspaceTextPaneHost: View {
    let model: AppModel
    let document: OpenedDocument
    let section: DocumentSection
    let style: ReaderThemeStyle
    let autoScrollToHighlight: Bool
    let scrollRequestToken: Int
    let selectionCoordinator: WorkspaceSelectionCoordinator
    let onSelectionChange: (@MainActor @Sendable (String) -> Void)?

    @State private var paneInstanceID = UUID()

    private var actionOrigin: WorkspaceTextActionOrigin {
        WorkspaceTextActionOrigin(
            documentID: document.id,
            sectionIndex: section.index,
            section: section
        )
    }

    var body: some View {
        let origin = actionOrigin
        let paneID = paneInstanceID

        ReaderTextView(
            documentID: document.id,
            section: section,
            highlightedChunkIndex: model.document.highlightedChunkIndex,
            autoScrollToHighlight: autoScrollToHighlight,
            scrollRequestToken: scrollRequestToken,
            themeOverride: style.theme,
            fontSizeOverride: style.typography.baseFontSize,
            actions: ReaderTextActions(
                onReadFromChunk: { chunkIndex in
                    guard origin.section.chunks.indices.contains(chunkIndex) else {
                        return
                    }
                    Task { @MainActor in
                        guard origin.isValid(in: model) else {
                            return
                        }
                        await model.readFrom(chunkIndex: chunkIndex)
                    }
                },
                onReadSelectedText: { selectedText in
                    Task { @MainActor in
                        guard origin.isValid(in: model) else {
                            return
                        }
                        await model.readSelection(selectedText)
                    }
                },
                onBookmarkChunk: { chunkIndex in
                    guard origin.section.chunks.indices.contains(chunkIndex) else {
                        return
                    }
                    Task { @MainActor in
                        guard origin.isValid(in: model) else {
                            return
                        }
                        await model.addBookmark(atChunk: chunkIndex)
                    }
                },
                onSelectionChange: selectionCoordinator.makeSelectionHandler(
                    paneID: paneID,
                    origin: origin,
                    consumer: onSelectionChange
                )
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WorkspaceAccessibilityID.textPane)
        .onAppear {
            selectionCoordinator.activate(
                paneID: paneID,
                origin: origin,
                consumer: onSelectionChange
            )
        }
        .onChange(of: origin) { _, updatedOrigin in
            selectionCoordinator.updateOrigin(
                paneID: paneID,
                origin: updatedOrigin,
                consumer: onSelectionChange
            )
        }
        .onDisappear {
            selectionCoordinator.deactivateIfMatching(
                paneID: paneID,
                consumer: onSelectionChange
            )
        }
    }
}
