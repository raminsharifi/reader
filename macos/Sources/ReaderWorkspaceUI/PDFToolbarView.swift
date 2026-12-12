import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Native themed toolbar for the PDF rendered page pane: zoom out/in (50%–300% in 25% steps),
/// effective zoom readout, Fit Width toggle, and non-blocking higher-resolution render indicator.
/// Adapts across narrow panes and large Accessibility Dynamic Type sizes without truncating controls.
struct PDFToolbarView: View {
    let model: AppModel
    let preparedImage: PreparedPDFPageImage?
    let isPreparingImage: Bool

    @ResolvedWorkspaceThemeStyle private var style

    private var effectiveZoomPercentage: Int {
        if let preparedImage {
            return preparedImage.effectiveZoomPercentage(using: model.pdf)
        }
        return model.pdf.zoomPercentage
    }

    private var canZoomOut: Bool {
        !model.isShutDown && (model.pdf.isFitWidth || model.pdf.canZoomOut)
    }

    private var canZoomIn: Bool {
        !model.isShutDown && (model.pdf.isFitWidth || model.pdf.canZoomIn)
    }

    private var showsUpdatingIndicator: Bool {
        preparedImage != nil && (model.pdf.isRendering || isPreparingImage)
    }

    var body: some View {
        let palette = style.palette

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                zoomCluster
                fitWidthButton
                Spacer(minLength: 8)
                if showsUpdatingIndicator {
                    updatingIndicator
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    zoomCluster
                    Spacer(minLength: 0)
                    if showsUpdatingIndicator {
                        updatingIndicator
                    }
                }
                fitWidthButton
            }

            VStack(alignment: .leading, spacing: 6) {
                zoomCluster
                fitWidthButton
                if showsUpdatingIndicator {
                    updatingIndicator
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: style.borderWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfToolbar)
    }

    private var zoomCluster: some View {
        let palette = style.palette

        return HStack(spacing: 8) {
            Button {
                Task { await model.zoomOutPDF() }
            } label: {
                Image(systemName: "minus")
                    .frame(minWidth: 14, minHeight: 14)
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canZoomOut)
            .help("Zoom out PDF page by 25%")
            .accessibilityLabel("Zoom Out PDF")
            .accessibilityHint("Decreases PDF zoom by 25 percent, down to 50 percent.")
            .accessibilityIdentifier(WorkspaceAccessibilityID.pdfZoomOutButton)

            Text("\(effectiveZoomPercentage)%")
                .font(style.typography.uiMutedFont.monospacedDigit())
                .foregroundStyle(palette.textMuted.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 46, alignment: .center)
                .accessibilityLabel("PDF zoom \(effectiveZoomPercentage) percent")
                .accessibilityValue(model.pdf.isFitWidth ? "Fit Width" : "\(effectiveZoomPercentage)%")
                .accessibilityIdentifier(WorkspaceAccessibilityID.pdfZoomLabel)

            Button {
                Task { await model.zoomInPDF() }
            } label: {
                Image(systemName: "plus")
                    .frame(minWidth: 14, minHeight: 14)
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canZoomIn)
            .help("Zoom in PDF page by 25%")
            .accessibilityLabel("Zoom In PDF")
            .accessibilityHint("Increases PDF zoom by 25 percent, up to 300 percent.")
            .accessibilityIdentifier(WorkspaceAccessibilityID.pdfZoomInButton)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var fitWidthButton: some View {
        Button {
            Task { await model.togglePDFFitWidth() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.left.and.right.square")
                    .accessibilityHidden(true)
                Text("Fit Width")
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary, isChecked: model.pdf.isFitWidth))
        .disabled(model.isShutDown)
        .help("Scale the PDF page to fit the pane width")
        .accessibilityLabel("Fit Width")
        .accessibilityValue(model.pdf.isFitWidth ? "On" : "Off")
        .accessibilityAddTraits(model.pdf.isFitWidth ? .isSelected : [])
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfFitWidthButton)
    }

    private var updatingIndicator: some View {
        let palette = style.palette

        return HStack(spacing: 6) {
            if style.accessibility.reduceMotion {
                Image(systemName: "ellipsis.circle")
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.accent.color)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.accent.color)
            }
            Text("Sharpening…")
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(palette.textMuted.color)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Updating PDF page resolution")
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfUpdatingIndicator)
    }
}
