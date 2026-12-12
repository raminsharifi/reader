import Foundation
import ReaderCore

/// Stable, deterministic accessibility identifiers for `ReaderWorkspaceUI` controls and panes.
public enum WorkspaceAccessibilityID: Sendable {
    // MARK: - Root & Lifecycle States

    public static let root = "reader.workspace.root"
    public static let openingState = "reader.workspace.opening"
    public static let emptyDocumentState = "reader.workspace.emptyDocument"
    public static let emptySectionsState = "reader.workspace.emptySections"
    public static let openErrorBanner = "reader.workspace.openErrorBanner"
    public static let openErrorDismissButton = "reader.workspace.openErrorBanner.dismiss"

    // MARK: - Section Header Bar

    public static let sectionHeaderBar = "reader.workspace.sectionHeader"
    public static let sectionTitle = "reader.workspace.sectionHeader.title"
    public static let sectionProgress = "reader.workspace.sectionHeader.progress"

    // MARK: - PDF View Mode Picker

    public static let pdfModePicker = "reader.workspace.pdfMode"

    public static func pdfModeOption(_ mode: PDFViewMode) -> String {
        "reader.workspace.pdfMode.\(mode.rawValue)"
    }

    // MARK: - OCR Controls & Feedback

    public static let ocrRunButton = "reader.workspace.ocr.runButton"
    public static let ocrAutoToggle = "reader.workspace.ocr.autoToggle"
    public static let ocrAvailabilityBadge = "reader.workspace.ocr.availabilityBadge"
    public static let ocrStatusBanner = "reader.workspace.ocr.statusBanner"
    public static let ocrProgressIndicator = "reader.workspace.ocr.progress"
    public static let ocrErrorBanner = "reader.workspace.ocr.errorBanner"
    public static let ocrRetryButton = "reader.workspace.ocr.retryButton"

    // MARK: - Panes

    public static let splitContainer = "reader.workspace.split"
    public static let textPane = "reader.workspace.textPane"
    public static let pdfPane = "reader.workspace.pdfPane"

    // MARK: - PDF Toolbar & Page Surface

    public static let pdfToolbar = "reader.workspace.pdf.toolbar"
    public static let pdfZoomOutButton = "reader.workspace.pdf.zoomOut"
    public static let pdfZoomLabel = "reader.workspace.pdf.zoomValue"
    public static let pdfZoomInButton = "reader.workspace.pdf.zoomIn"
    public static let pdfFitWidthButton = "reader.workspace.pdf.fitWidth"
    public static let pdfUpdatingIndicator = "reader.workspace.pdf.updating"
    public static let pdfScrollSurface = "reader.workspace.pdf.scrollSurface"
    public static let pdfPageImage = "reader.workspace.pdf.pageImage"
    public static let pdfLoadingState = "reader.workspace.pdf.loading"
    public static let pdfErrorState = "reader.workspace.pdf.error"
    public static let pdfErrorBanner = "reader.workspace.pdf.errorBanner"
    public static let pdfRetryButton = "reader.workspace.pdf.retryButton"
}
