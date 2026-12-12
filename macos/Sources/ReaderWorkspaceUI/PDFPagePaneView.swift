import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Complete PDF rendered page pane combining ``PDFToolbarView``, off-main PNG preparation via
/// ``PDFPageImageController``, backing-scale-aware viewport tracking, loading, and retry UI.
struct PDFPagePaneView: View {
    let model: AppModel
    let section: DocumentSection
    let imageController: PDFPageImageController

    @Environment(\.displayScale) private var displayScale
    @ResolvedWorkspaceThemeStyle private var style

    @State private var latestViewportWidth: Double?
    @State private var latestBackingScale: Double = 2.0
    @State private var hasDeferredViewportUpdate: Bool = false
    @State private var retryTask: Task<Void, Never>?
    @State private var viewportUpdateTask: Task<Void, Never>?

    init(
        model: AppModel,
        section: DocumentSection,
        imageController: PDFPageImageController
    ) {
        self.model = model
        self.section = section
        self.imageController = imageController
    }

    private var pageNumber: Int {
        section.pageNumber ?? (section.index + 1)
    }

    private var totalPages: Int {
        max(1, model.document.sectionCount)
    }

    private var activeDocumentID: DocumentID? {
        model.document.activeDocument?.id
    }

    private var matchedDecodeError: ReaderError? {
        imageController.scopedDecodeError(
            documentID: activeDocumentID,
            sectionIndex: section.index,
            renderedSectionIndex: model.pdf.renderedSectionIndex,
            renderedScale: model.pdf.renderedScale,
            imageData: model.pdf.renderedImageData
        )
    }

    private var activeRenderError: ReaderError? {
        model.pdf.renderError ?? matchedDecodeError
    }

    private var matchedPreparedImage: PreparedPDFPageImage? {
        guard let image = imageController.preparedImage,
              let activeDocumentID,
              image.identity.documentID == activeDocumentID,
              image.identity.sectionIndex == section.index else {
            return nil
        }
        return image
    }

    private var effectiveZoomPercentage: Int {
        if let image = matchedPreparedImage {
            return image.effectiveZoomPercentage(using: model.pdf)
        }
        return model.pdf.zoomPercentage
    }

    private var renderSyncToken: PDFRenderSyncToken {
        PDFRenderSyncToken(
            documentID: activeDocumentID,
            sectionIndex: section.index,
            renderedSectionIndex: model.pdf.renderedSectionIndex,
            renderedScale: model.pdf.renderedScale,
            imageData: model.pdf.renderedImageData
        )
    }

    var body: some View {
        let palette = style.palette

        VStack(spacing: 0) {
            PDFToolbarView(
                model: model,
                preparedImage: matchedPreparedImage,
                isPreparingImage: imageController.isPreparing
            )

            if let error = activeRenderError, matchedPreparedImage != nil {
                inlineErrorBanner(error: error)
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                handleOuterGeometryViewport(
                                    width: Double(proxy.size.width),
                                    backingScale: resolvedEnvironmentScale
                                )
                            }
                            .onChange(of: proxy.size.width) { _, newWidth in
                                handleOuterGeometryViewport(
                                    width: Double(newWidth),
                                    backingScale: resolvedEnvironmentScale
                                )
                            }
                            .onChange(of: displayScale) { _, newScale in
                                handleOuterGeometryViewport(
                                    width: Double(proxy.size.width),
                                    backingScale: normalizedScale(Double(newScale))
                                )
                            }
                    }
                )
        }
        .background(palette.background.color)
        .clipShape(RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PDF page viewer")
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfPane)
        .onAppear {
            syncImageController(force: false)
        }
        .onDisappear {
            retryTask?.cancel()
            retryTask = nil
            viewportUpdateTask?.cancel()
            viewportUpdateTask = nil
        }
        .onChange(of: renderSyncToken) { _, _ in
            syncImageController(force: false)
        }
        .onChange(of: model.pdf.isRendering) { wasRendering, isRendering in
            if wasRendering && !isRendering {
                if model.pdf.renderError == nil && matchedDecodeError != nil {
                    syncImageController(force: true)
                }
                flushDeferredViewportUpdateIfNeeded()
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        if let image = matchedPreparedImage {
            PDFPageScrollViewRepresentable(
                preparedImage: image,
                zoom: model.pdf.zoom,
                isFitWidth: model.pdf.isFitWidth,
                pageNumber: pageNumber,
                totalPages: totalPages,
                sectionTitle: section.title,
                effectiveZoomPercentage: effectiveZoomPercentage,
                preferredDisplayScale: resolvedEnvironmentScale,
                style: style,
                actions: PDFPageSurfaceActions(
                    onZoomIn: {
                        Task { await model.zoomInPDF() }
                    },
                    onZoomOut: {
                        Task { await model.zoomOutPDF() }
                    },
                    onResetZoom: {
                        Task { await model.setPDFZoom(1.0) }
                    },
                    onToggleFitWidth: {
                        Task { await model.togglePDFFitWidth() }
                    },
                    onViewportChange: { width, scale in
                        handleObservedViewport(width: width, backingScale: scale)
                    }
                )
            )
        } else if let error = activeRenderError, !model.pdf.isRendering && !imageController.isPreparing {
            WorkspacePlaceholderView(
                symbolName: "exclamationmark.triangle",
                title: "Unable to Render Page \(pageNumber)",
                message: error.localizedDescription,
                badgeText: "Render Failed",
                badgeVariant: .warning,
                actionTitle: "Retry",
                actionEnabled: model.isWorkerReady && !model.isShutDown && !model.document.isOpening,
                actionAccessibilityID: WorkspaceAccessibilityID.pdfRetryButton,
                action: {
                    retryPDFPage()
                },
                accessibilityIdentifier: WorkspaceAccessibilityID.pdfErrorState
            )
        } else {
            WorkspacePlaceholderView(
                symbolName: "doc.richtext",
                title: "Rendering page \(pageNumber)…",
                message: "Preparing a crisp page preview for \(section.title.isEmpty ? "page \(pageNumber)" : section.title).",
                showsProgress: true,
                accessibilityIdentifier: WorkspaceAccessibilityID.pdfLoadingState
            )
        }
    }

    private func inlineErrorBanner(error: ReaderError) -> some View {
        let palette = style.palette

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ReaderStatusBadge("Render Error", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: true, vertical: false)

                Text(error.localizedDescription)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .lineLimit(2)
                    .frame(minWidth: 140, alignment: .leading)

                Spacer(minLength: 8)

                inlineRetryButton
            }

            VStack(alignment: .leading, spacing: 8) {
                ReaderStatusBadge("Render Error", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: true, vertical: false)

                Text(error.localizedDescription)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                inlineRetryButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.badgeWarningBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.badgeWarningForeground.color.opacity(0.4))
                .frame(height: style.borderWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfErrorBanner)
    }

    private var inlineRetryButton: some View {
        Button("Retry") {
            retryPDFPage()
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary))
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!model.isWorkerReady || model.isShutDown || model.document.isOpening)
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfRetryButton)
    }

    private var resolvedEnvironmentScale: Double {
        normalizedScale(Double(displayScale))
    }

    private func normalizedScale(_ value: Double) -> Double {
        (value.isFinite && value > 0) ? value : 2.0
    }

    private func syncImageController(force: Bool) {
        imageController.sync(
            documentID: activeDocumentID,
            sectionIndex: section.index,
            renderedSectionIndex: model.pdf.renderedSectionIndex,
            renderedScale: model.pdf.renderedScale,
            imageData: model.pdf.renderedImageData,
            force: force
        )
    }

    private func retryPDFPage() {
        let targetDocumentID = activeDocumentID
        let targetSectionIndex = section.index
        retryTask?.cancel()
        imageController.clearDecodeErrorForRetry()

        retryTask = Task { @MainActor in
            await model.reloadPDFPage()
            guard !Task.isCancelled,
                  model.document.activeDocument?.id == targetDocumentID,
                  model.document.position.sectionIndex == targetSectionIndex,
                  model.pdf.showsPagePane,
                  !model.pdf.isRendering,
                  model.pdf.renderError == nil else {
                return
            }
            imageController.sync(
                documentID: targetDocumentID,
                sectionIndex: targetSectionIndex,
                renderedSectionIndex: model.pdf.renderedSectionIndex,
                renderedScale: model.pdf.renderedScale,
                imageData: model.pdf.renderedImageData,
                force: true
            )
        }
    }

    /// Reports fallback container geometry only while the inner `NSScrollView` clip view is not
    /// mounted, preventing conflicting outer-vs-clip-view widths (e.g. legacy 15pt scrollbars).
    private func handleOuterGeometryViewport(width: Double, backingScale: Double) {
        guard matchedPreparedImage == nil else {
            return
        }
        handleObservedViewport(width: width, backingScale: backingScale)
    }

    private func handleObservedViewport(width: Double, backingScale: Double) {
        guard width.isFinite, width >= 1.0, backingScale.isFinite, backingScale > 0 else {
            return
        }

        let scaleDiffersFromModel = abs(backingScale - model.pdf.displayBackingScale)
            >= PDFPageLayoutGeometry.backingScaleChangeThreshold
        let widthDiffersFromModel: Bool = {
            guard let modelWidth = model.pdf.viewportWidth else { return true }
            return abs(width - modelWidth) >= PDFPageLayoutGeometry.viewportWidthChangeThreshold
        }()

        latestViewportWidth = width
        latestBackingScale = backingScale

        guard scaleDiffersFromModel || widthDiffersFromModel else {
            return
        }

        // Avoid cancelling an in-flight render of the same backing scale during initial layout,
        // and avoid auto-retrying a failed page render/decode on layout resize (user clicks Retry explicitly).
        if model.pdf.isRendering && !scaleDiffersFromModel {
            hasDeferredViewportUpdate = true
            return
        }
        if (model.pdf.renderError != nil && model.pdf.renderedImageData == nil)
            || (matchedDecodeError != nil && matchedPreparedImage == nil) {
            hasDeferredViewportUpdate = true
            return
        }

        hasDeferredViewportUpdate = false
        let targetDocumentID = activeDocumentID
        let targetSectionIndex = section.index
        viewportUpdateTask?.cancel()
        viewportUpdateTask = Task { @MainActor in
            guard !Task.isCancelled,
                  model.document.activeDocument?.id == targetDocumentID,
                  model.document.position.sectionIndex == targetSectionIndex,
                  model.pdf.showsPagePane else {
                return
            }
            await model.updatePDFViewport(width: width, backingScale: backingScale)
        }
    }

    private func flushDeferredViewportUpdateIfNeeded() {
        guard hasDeferredViewportUpdate,
              !model.pdf.isRendering,
              model.pdf.renderError == nil,
              matchedDecodeError == nil,
              let width = latestViewportWidth else {
            return
        }
        hasDeferredViewportUpdate = false
        let scale = latestBackingScale
        let targetDocumentID = activeDocumentID
        let targetSectionIndex = section.index
        viewportUpdateTask?.cancel()
        viewportUpdateTask = Task { @MainActor in
            guard !Task.isCancelled,
                  model.document.activeDocument?.id == targetDocumentID,
                  model.document.position.sectionIndex == targetSectionIndex,
                  model.pdf.showsPagePane else {
                return
            }
            await model.updatePDFViewport(width: width, backingScale: scale)
        }
    }
}

private struct PDFRenderSyncToken: Equatable {
    let documentID: DocumentID?
    let sectionIndex: Int
    let renderedSectionIndex: Int?
    let renderedScale: Double
    let imageData: Data?
}
