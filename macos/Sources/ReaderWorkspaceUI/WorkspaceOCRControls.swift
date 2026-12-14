import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Identifies the exact document and section that originated an offline OCR operation.
public struct WorkspaceOCRSectionOrigin: Hashable, Sendable {
    public let documentID: DocumentID
    public let sectionIndex: Int

    public init(documentID: DocumentID, sectionIndex: Int) {
        self.documentID = documentID
        self.sectionIndex = sectionIndex
    }

    /// Derives the authoritative failed `(documentID, sectionIndex)` origin directly from ``OCRModel``.
    @MainActor
    public static func failureOrigin(from ocr: OCRModel) -> WorkspaceOCRSectionOrigin? {
        guard ocr.error != nil,
              let failedDocumentID = ocr.failedDocumentID,
              let failedSectionIndex = ocr.failedSectionIndex else {
            return nil
        }
        return WorkspaceOCRSectionOrigin(
            documentID: failedDocumentID,
            sectionIndex: failedSectionIndex
        )
    }
}

/// Pure presentation model for manual and automatic offline OCR controls and feedback banners.
public struct WorkspaceOCRPresentation: Hashable, Sendable {
    public enum BannerKind: Hashable, Sendable {
        case recognizing(badge: String, detail: String)
        case error(message: String, canRetry: Bool)
        case unavailable(detail: String)
        case applied(badge: String, badgeVariant: ReaderBadgeVariant, detail: String)
        case epubFiguresRecommended(detail: String)
    }

    public let isPDF: Bool
    public let isAvailable: Bool
    public let isRecognizing: Bool
    public let canRunOCR: Bool
    public let autoOCREnabled: Bool
    public let canToggleAutoOCR: Bool
    public let buttonTitle: String
    public let buttonSymbolName: String
    public let buttonVariant: ReaderButtonVariant
    public let buttonAccessibilityLabel: String
    public let buttonAccessibilityHint: String
    public let availabilitySummary: String
    public let banner: BannerKind?

    @MainActor
    public init(
        isPDF: Bool,
        section: DocumentSection,
        ocr: OCRModel,
        autoOCREnabled: Bool,
        canRunOCR: Bool,
        canToggleAutoOCR: Bool,
        documentID: DocumentID? = nil,
        recognizingSection: DocumentSection? = nil,
        errorOrigin: WorkspaceOCRSectionOrigin? = nil
    ) {
        self.isPDF = isPDF
        self.isAvailable = ocr.isAvailable
        self.isRecognizing = ocr.isRecognizing
        self.canRunOCR = canRunOCR
        self.autoOCREnabled = autoOCREnabled
        self.canToggleAutoOCR = canToggleAutoOCR

        let needsAttention = section.needsOCR && !section.ocrApplied
        let engineSummary = Self.formatEngineList(ocr.availableEngines)
        self.availabilitySummary = ocr.isAvailable
            ? "Offline OCR ready (\(engineSummary))"
            : "Offline OCR unavailable"

        let targetIndex = ocr.recognizingSectionIndex ?? section.index
        let resolvedRecognizingSection: DocumentSection? = {
            if let recognizingSection, recognizingSection.index == targetIndex {
                return recognizingSection
            }
            if section.index == targetIndex {
                return section
            }
            return nil
        }()
        let recognizingPageNumber = resolvedRecognizingSection?.pageNumber ?? (targetIndex + 1)
        let recognizingTitle = resolvedRecognizingSection?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let recognizingChapterLabel = recognizingTitle.isEmpty ? "chapter \(targetIndex + 1)" : recognizingTitle

        if ocr.isRecognizing {
            self.buttonTitle = isPDF ? "Running OCR…" : "Scanning Figures…"
            self.buttonSymbolName = "doc.text.viewfinder"
            self.buttonVariant = .secondary
            if targetIndex == section.index {
                self.buttonAccessibilityLabel = isPDF
                    ? "Running offline OCR on this page"
                    : "Running offline OCR on chapter figures"
            } else {
                self.buttonAccessibilityLabel = isPDF
                    ? "Running offline OCR on page \(recognizingPageNumber)"
                    : "Running offline OCR on figures in \(recognizingChapterLabel)"
            }
            self.buttonAccessibilityHint = "Offline OCR is currently running."
        } else if isPDF {
            self.buttonTitle = "Run OCR"
            self.buttonSymbolName = "doc.text.viewfinder"
            self.buttonVariant = (needsAttention && ocr.isAvailable) ? .needsOCR : .secondary
            self.buttonAccessibilityLabel = needsAttention
                ? "Run offline OCR on scanned page"
                : "Run offline OCR on this page"
            self.buttonAccessibilityHint = ocr.isAvailable
                ? "Extracts readable text from scanned PDF page images using \(engineSummary)."
                : "No local offline OCR engine is installed."
        } else {
            self.buttonTitle = "OCR Figures"
            self.buttonSymbolName = "text.viewfinder"
            self.buttonVariant = (needsAttention && ocr.isAvailable) ? .needsOCR : .secondary
            self.buttonAccessibilityLabel = needsAttention
                ? "Run offline OCR on figures in this chapter, recommended"
                : "Run offline OCR on figures in this chapter"
            self.buttonAccessibilityHint = ocr.isAvailable
                ? "Extracts readable text from figure images in this EPUB chapter using \(engineSummary)."
                : "No local offline OCR engine is installed."
        }

        let displaySectionNumber = section.pageNumber ?? (section.index + 1)
        let resolvedErrorOrigin = WorkspaceOCRSectionOrigin.failureOrigin(from: ocr) ?? errorOrigin
        let errorMatchesCurrentSection: Bool = {
            guard !section.ocrApplied, let resolvedErrorOrigin else {
                return false
            }
            if let documentID {
                return resolvedErrorOrigin.documentID == documentID
                    && resolvedErrorOrigin.sectionIndex == section.index
            }
            return resolvedErrorOrigin.sectionIndex == section.index
        }()

        if ocr.isRecognizing {
            let detail = isPDF
                ? "Recognizing text on page \(recognizingPageNumber) using \(engineSummary)…"
                : "Recognizing text from figures in \(recognizingChapterLabel)…"
            self.banner = .recognizing(badge: "Running OCR", detail: detail)
        } else if let error = ocr.error, errorMatchesCurrentSection {
            self.banner = .error(
                message: error.localizedDescription,
                canRetry: canRunOCR
            )
        } else if !ocr.isAvailable && needsAttention {
            let detail = isPDF
                ? "Page \(displaySectionNumber) appears to be scanned, but no local offline OCR engine is available."
                : "This chapter contains figures that need OCR, but no local offline OCR engine is available."
            self.banner = .unavailable(detail: detail)
        } else if section.ocrApplied {
            let recognized = section.recognizedOCRChunkCount
            if recognized > 0 {
                let sentenceWord = recognized == 1 ? "sentence" : "sentences"
                let detail = isPDF
                    ? "Recognized \(recognized) \(sentenceWord) on page \(displaySectionNumber)."
                    : "Recognized \(recognized) figure \(sentenceWord) in this chapter."
                self.banner = .applied(badge: "OCR Applied", badgeVariant: .ok, detail: detail)
            } else {
                let detail = isPDF
                    ? "OCR completed on page \(displaySectionNumber), but no readable text was found."
                    : "Figure OCR completed, but no readable text was found in this chapter."
                self.banner = .applied(badge: "OCR Complete", badgeVariant: .neutral, detail: detail)
            }
        } else if !isPDF && needsAttention && ocr.isAvailable {
            self.banner = .epubFiguresRecommended(
                detail: "This chapter includes figures that may contain readable text. Use OCR Figures to extract them."
            )
        } else {
            self.banner = nil
        }
    }

    public static func formatEngineList(_ engines: [OCREngine]) -> String {
        guard !engines.isEmpty else { return "None" }
        return engines.map { engine in
            switch engine {
            case .macOSVision: "macOS Vision"
            case .tesseract: "Tesseract"
            default: engine.rawValue
            }
        }
        .joined(separator: ", ")
    }
}

/// Inline status, progress, and error-retry banner for scanned PDF OCR and EPUB figure OCR.
struct WorkspaceOCRStatusBanner: View {
    let presentation: WorkspaceOCRPresentation
    let onRetryOCR: @MainActor () -> Void

    @ResolvedWorkspaceThemeStyle private var style

    var body: some View {
        if let banner = presentation.banner {
            bannerView(banner)
                .animation(style.accessibility.transitionAnimation, value: banner)
        }
    }

    @ViewBuilder
    private func bannerView(_ banner: WorkspaceOCRPresentation.BannerKind) -> some View {
        let palette = style.palette

        switch banner {
        case let .recognizing(badge, detail):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    progressIndicator(palette: palette)
                    ReaderStatusBadge(badge, variant: .neutral, symbolName: "doc.text.viewfinder")
                        .fixedSize(horizontal: true, vertical: false)
                    Text(detail)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .lineLimit(2)
                        .frame(minWidth: 160, alignment: .leading)
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        progressIndicator(palette: palette)
                        ReaderStatusBadge(badge, variant: .neutral, symbolName: "doc.text.viewfinder")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(detail)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                LinearGradient(
                    colors: [
                        palette.surface.color,
                        palette.highlightBackground.color.opacity(0.32),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .overlay(alignment: .bottom) {
                HolographicLaserScanBarView()
                    .readerThemeStyle(style)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(badge). \(detail)")
            .accessibilityIdentifier(WorkspaceAccessibilityID.ocrStatusBanner)

        case let .error(message, canRetry):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    ReaderStatusBadge("OCR Failed", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                        .fixedSize(horizontal: true, vertical: false)
                    Text(message)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .lineLimit(2)
                        .frame(minWidth: 160, alignment: .leading)
                    Spacer(minLength: 8)
                    retryButton(canRetry: canRetry)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ReaderStatusBadge("OCR Failed", variant: .warning, symbolName: "exclamationmark.triangle.fill")
                        .fixedSize(horizontal: true, vertical: false)
                    Text(message)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.text.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    retryButton(canRetry: canRetry)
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
            .accessibilityIdentifier(WorkspaceAccessibilityID.ocrErrorBanner)

        case let .unavailable(detail):
            adaptiveInfoBanner(
                badge: "OCR Unavailable",
                variant: .neutral,
                symbolName: "eye.slash",
                detail: detail,
                detailColor: palette.textMuted.color,
                verticalPadding: 8,
                accessibilityLabel: "Offline OCR unavailable. \(detail)",
                palette: palette
            )

        case let .applied(badge, variant, detail):
            adaptiveInfoBanner(
                badge: badge,
                variant: variant,
                symbolName: "text.viewfinder",
                detail: detail,
                detailColor: palette.textMuted.color,
                verticalPadding: 7,
                accessibilityLabel: "\(badge). \(detail)",
                palette: palette
            )

        case let .epubFiguresRecommended(detail):
            adaptiveInfoBanner(
                badge: "Figure OCR Available",
                variant: .warning,
                symbolName: "text.viewfinder",
                detail: detail,
                detailColor: palette.text.color,
                verticalPadding: 7,
                accessibilityLabel: "Figure OCR available. \(detail)",
                palette: palette
            )
        }
    }

    private func progressIndicator(palette: ReaderColorPalette) -> some View {
        Group {
            if style.accessibility.reduceMotion {
                Image(systemName: "ellipsis.circle")
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.accent.color)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.accent.color)
            }
        }
        .accessibilityIdentifier(WorkspaceAccessibilityID.ocrProgressIndicator)
    }

    private func retryButton(canRetry: Bool) -> some View {
        Button("Retry OCR", action: onRetryOCR)
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!canRetry)
            .accessibilityLabel("Retry offline OCR")
            .accessibilityIdentifier(WorkspaceAccessibilityID.ocrRetryButton)
    }

    private func adaptiveInfoBanner(
        badge: String,
        variant: ReaderBadgeVariant,
        symbolName: String,
        detail: String,
        detailColor: Color,
        verticalPadding: CGFloat,
        accessibilityLabel: String,
        palette: ReaderColorPalette
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ReaderStatusBadge(badge, variant: variant, symbolName: symbolName)
                    .fixedSize(horizontal: true, vertical: false)
                Text(detail)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(detailColor)
                    .lineLimit(2)
                    .frame(minWidth: 160, alignment: .leading)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                ReaderStatusBadge(badge, variant: variant, symbolName: symbolName)
                    .fixedSize(horizontal: true, vertical: false)
                Text(detail)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(detailColor)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, verticalPadding)
        .background(palette.surface.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: style.borderWidth)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(WorkspaceAccessibilityID.ocrStatusBanner)
    }
}
