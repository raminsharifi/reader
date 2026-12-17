import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Workspace header bar displaying the active section title, progress, PDF view mode switcher,
/// and manual/automatic offline OCR controls.
struct WorkspaceSectionHeaderBar: View {
    let model: AppModel
    let section: DocumentSection
    let ocrPresentation: WorkspaceOCRPresentation
    let onRunOCR: @MainActor () -> Void

    @ResolvedWorkspaceThemeStyle private var style

    private var resolvedTitle: String {
        let trimmed = section.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let unit = model.document.isPDF ? "Page" : "Chapter"
        let number = section.pageNumber ?? (section.index + 1)
        return "\(unit) \(number)"
    }

    private var sectionProgressFraction: Double {
        let total = max(1, model.document.sectionCount)
        return min(max(Double(section.index + 1) / Double(total), 0.0), 1.0)
    }

    var body: some View {
        let palette = style.palette

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                titleClusterInline
                Spacer(minLength: 12)
                controlsClusterWide
            }

            VStack(alignment: .leading, spacing: 10) {
                titleClusterAdaptive
                controlsClusterAdaptive
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [
                    palette.surface.color,
                    palette.highlightBackground.color.opacity(palette.colorScheme == .dark ? 0.16 : 0.12),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .overlay(alignment: .bottom) {
            OrnamentalFiligreeDivider()
                .readerThemeStyle(style)
        }
        .overlay(alignment: .bottomLeading) {
            if !style.accessibility.reduceMotion {
                SectionTurnRule(index: section.index)
                    .id(model.document.activeDocument?.id)
                    .foregroundStyle(palette.accent.color)
                    .frame(maxWidth: 156, maxHeight: 2 + style.borderWidth)
                    .padding(.horizontal, 16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WorkspaceAccessibilityID.sectionHeaderBar)
    }

    private var titleClusterInline: some View {
        let palette = style.palette

        return HStack(alignment: .center, spacing: 10) {
            EditorialChapterCrestView(
                progressFraction: sectionProgressFraction,
                isRecognizingOCR: ocrPresentation.isRecognizing
            )
            .readerThemeStyle(style)
            .fixedSize(horizontal: true, vertical: false)

            Text(resolvedTitle)
                .font(style.typography.uiSectionTitleFont)
                .foregroundStyle(palette.text.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 110, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(WorkspaceAccessibilityID.sectionTitle)

            if !model.document.sectionProgressText.isEmpty {
                sectionProgress
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var titleClusterAdaptive: some View {
        let palette = style.palette

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                titleClusterInline
                Spacer(minLength: 8)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    EditorialChapterCrestView(
                        progressFraction: sectionProgressFraction,
                        isRecognizingOCR: ocrPresentation.isRecognizing
                    )
                    .readerThemeStyle(style)
                    .fixedSize(horizontal: true, vertical: false)

                    Text(resolvedTitle)
                        .font(style.typography.uiSectionTitleFont)
                        .foregroundStyle(palette.text.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(WorkspaceAccessibilityID.sectionTitle)
                }

                if !model.document.sectionProgressText.isEmpty {
                    sectionProgress
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sectionProgress: some View {
        let reduced = style.accessibility.reduceMotion
        return Text(model.document.sectionProgressText)
            .font(style.typography.uiMutedFont.monospacedDigit())
            .foregroundStyle(style.palette.textMuted.color)
            .lineLimit(1)
            .contentTransition(reduced ? .identity : .numericText(value: Double(section.index)))
            .animation(reduced ? nil : .smooth(duration: 0.26), value: section.index)
            .transaction(value: model.document.activeDocument?.id) { $0.disablesAnimations = true }
            .accessibilityIdentifier(WorkspaceAccessibilityID.sectionProgress)
    }

    private var controlsClusterWide: some View {
        HStack(alignment: .center, spacing: 8) {
            if model.document.isPDF {
                pdfModeSegmentedSwitcher
                autoOCRToggle(fixedWidth: true)
            }

            if !ocrPresentation.isAvailable {
                availabilityBadge(fixedWidth: true)
            }

            manualOCRButton(fixedWidth: true)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var controlsClusterAdaptive: some View {
        ViewThatFits(in: .horizontal) {
            controlsClusterWide

            VStack(alignment: .leading, spacing: 8) {
                if model.document.isPDF {
                    pdfModeSegmentedSwitcher
                }
                HStack(alignment: .center, spacing: 8) {
                    if model.document.isPDF {
                        autoOCRToggle(fixedWidth: true)
                    }
                    if !ocrPresentation.isAvailable {
                        availabilityBadge(fixedWidth: true)
                    }
                    manualOCRButton(fixedWidth: true)
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                if model.document.isPDF {
                    pdfModeSegmentedSwitcher
                }
                HStack(alignment: .center, spacing: 8) {
                    if model.document.isPDF {
                        autoOCRToggle(fixedWidth: true)
                    }
                    manualOCRButton(fixedWidth: true)
                }
                .fixedSize(horizontal: true, vertical: false)
                if !ocrPresentation.isAvailable {
                    availabilityBadge(fixedWidth: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                if model.document.isPDF {
                    pdfModeMenuSwitcher
                }
                HStack(alignment: .center, spacing: 8) {
                    if model.document.isPDF {
                        autoOCRToggle(fixedWidth: true)
                    }
                    manualOCRButton(fixedWidth: true)
                }
                .fixedSize(horizontal: true, vertical: false)
                if !ocrPresentation.isAvailable {
                    availabilityBadge(fixedWidth: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                if model.document.isPDF {
                    pdfModeMenuSwitcher
                    autoOCRToggle(fixedWidth: false)
                }
                manualOCRButton(fixedWidth: false)
                if !ocrPresentation.isAvailable {
                    availabilityBadge(fixedWidth: false)
                }
            }
        }
    }

    private func availabilityBadge(fixedWidth: Bool) -> some View {
        ReaderStatusBadge("OCR Unavailable", variant: .neutral, symbolName: "eye.slash")
            .modifier(OptionalHorizontalFixedSize(isFixed: fixedWidth))
            .help(ocrPresentation.availabilitySummary)
            .accessibilityIdentifier(WorkspaceAccessibilityID.ocrAvailabilityBadge)
    }

    private var pdfModeSegmentedSwitcher: some View {
        let palette = style.palette
        let activeMode = model.pdf.viewMode

        return HStack(spacing: 2) {
            ForEach(PDFViewMode.allCases, id: \.self) { mode in
                let isSelected = activeMode == mode
                Button {
                    Task { await model.setPDFViewMode(mode) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: modeSymbol(for: mode))
                            .font(style.typography.uiBadgeFont)
                            .accessibilityHidden(true)
                        Text(mode.displayName)
                            .font(style.typography.uiBodyFont.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(
                        isSelected ? palette.accentForeground.color : palette.text.color
                    )
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(
                            cornerRadius: max(5, style.metrics.controlCornerRadius - 2),
                            style: .continuous
                        )
                        .fill(isSelected ? palette.primary.color : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.isShutDown)
                .accessibilityLabel(mode.displayName)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(WorkspaceAccessibilityID.pdfModeOption(mode))
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(palette.surfaceAlt.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .fixedSize(horizontal: true, vertical: false)
        .animation(style.accessibility.transitionAnimation, value: activeMode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PDF view mode")
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfModePicker)
    }

    private var pdfModeMenuSwitcher: some View {
        let palette = style.palette
        let activeMode = model.pdf.viewMode
        let cornerRadius = style.metrics.controlCornerRadius

        return Menu {
            ForEach(PDFViewMode.allCases, id: \.self) { mode in
                Button {
                    Task { await model.setPDFViewMode(mode) }
                } label: {
                    HStack {
                        Text(mode.displayName)
                        if mode == activeMode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityIdentifier(WorkspaceAccessibilityID.pdfModeOption(mode))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: modeSymbol(for: activeMode))
                    .font(style.typography.uiBadgeFont)
                    .accessibilityHidden(true)
                Text(activeMode.displayName)
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(model.isShutDown ? palette.textMuted.color : palette.text.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surfaceAlt.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.isShutDown)
        .help("Choose PDF view mode")
        .accessibilityLabel("PDF view mode")
        .accessibilityValue(activeMode.displayName)
        .accessibilityIdentifier(WorkspaceAccessibilityID.pdfModePicker)
    }

    private func autoOCRToggle(fixedWidth: Bool) -> some View {
        let enabled = ocrPresentation.autoOCREnabled

        return Button {
            Task { await model.setAutoOCRScannedPDF(!enabled) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                    .font(style.typography.uiBadgeFont)
                    .accessibilityHidden(true)
                Text("Auto OCR")
                    .lineLimit(1)
            }
            .modifier(OptionalHorizontalFixedSize(isFixed: fixedWidth))
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary, isChecked: enabled))
        .disabled(!ocrPresentation.canToggleAutoOCR)
        .help(
            ocrPresentation.isAvailable
                ? "Automatically run offline OCR when viewing scanned PDF pages"
                : "Preference saved; install a local OCR engine to run automatic OCR"
        )
        .accessibilityLabel("Automatically OCR scanned PDFs")
        .accessibilityValue(enabled ? "On" : "Off")
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .accessibilityIdentifier(WorkspaceAccessibilityID.ocrAutoToggle)
    }

    private func manualOCRButton(fixedWidth: Bool) -> some View {
        Button(action: onRunOCR) {
            HStack(spacing: 5) {
                if ocrPresentation.isRecognizing {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "ellipsis.circle")
                            .font(style.typography.uiBadgeFont)
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                    }
                } else {
                    Image(systemName: ocrPresentation.buttonSymbolName)
                        .font(style.typography.uiBadgeFont)
                        .accessibilityHidden(true)
                }
                Text(ocrPresentation.buttonTitle)
                    .lineLimit(1)
            }
            .modifier(OptionalHorizontalFixedSize(isFixed: fixedWidth))
        }
        .buttonStyle(ReaderButtonStyle(variant: ocrPresentation.buttonVariant))
        .disabled(!ocrPresentation.canRunOCR)
        .help(ocrPresentation.buttonAccessibilityHint)
        .accessibilityLabel(ocrPresentation.buttonAccessibilityLabel)
        .accessibilityHint(ocrPresentation.buttonAccessibilityHint)
        .accessibilityIdentifier(WorkspaceAccessibilityID.ocrRunButton)
    }

    private func modeSymbol(for mode: PDFViewMode) -> String {
        switch mode {
        case .split: "rectangle.split.2x1"
        case .text: "doc.plaintext"
        case .page: "doc.richtext"
        }
    }
}

private struct OptionalHorizontalFixedSize: ViewModifier {
    let isFixed: Bool

    func body(content: Content) -> some View {
        if isFixed {
            content.fixedSize(horizontal: true, vertical: false)
        } else {
            content
        }
    }
}

/// Two edges of a short accent stroke follow one another like a turning leaf.
/// Only the header rule redraws, and both ends of the transition are clear.
struct SectionTurn: Equatable {
    let from: Int
    let to: Int

    func segment(at progress: CGFloat) -> ClosedRange<CGFloat> {
        guard progress.isFinite else { return 0...0 }
        let t = min(max(progress, 0), 1)
        let tail = t * t
        let head = t * (2 - t)
        return to > from ? tail...head : (1 - head)...(1 - tail)
    }
}

private struct SectionTurnRule: View {
    let index: Int
    @State private var turn: SectionTurn?

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: CGFloat(1), trigger: turn) { [turn] content, progress in
                content.overlay {
                    if let turn {
                        let segment = turn.segment(at: progress)
                        GeometryReader { geometry in
                            Capsule()
                                .frame(width: geometry.size.width * (segment.upperBound - segment.lowerBound))
                                .offset(x: geometry.size.width * segment.lowerBound)
                        }
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(CGFloat.zero)
                LinearKeyframe(CGFloat(1), duration: 0.4)
            }
            .onChange(of: index) { previous, current in
                turn = SectionTurn(from: previous, to: current)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
