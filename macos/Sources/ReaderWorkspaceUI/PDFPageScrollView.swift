import AppKit
import CoreGraphics
import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// Pure, testable layout geometry calculations for the native PDF scroll surface.
public enum PDFPageLayoutGeometry: Sendable {
    /// Horizontal margin on each side of the page canvas (9pt per side, 18pt total), matching
    /// `PDFViewerModel.fitWidthHorizontalInset` so Fit Width never overflows the scroll viewport horizontally.
    public static let horizontalCanvasPadding: CGFloat = 9.0
    public static let verticalCanvasPadding: CGFloat = 16.0
    public static let canvasPadding: CGFloat = horizontalCanvasPadding
    public static let viewportWidthChangeThreshold: Double = 1.0
    public static let backingScaleChangeThreshold: Double = 0.01

    /// Computes logical page display size in points matching `PDFViewerModel.displayWidth(forBaseImageWidth:)`.
    @MainActor
    public static func displaySize(
        baseWidth: Double,
        baseHeight: Double,
        zoom: Double,
        isFitWidth: Bool,
        viewportWidth: Double?
    ) -> CGSize {
        guard baseWidth.isFinite, baseWidth > 0, baseHeight.isFinite, baseHeight > 0 else {
            return CGSize(width: PDFViewerModel.minimumFittedWidth, height: PDFViewerModel.minimumFittedWidth)
        }
        let clampedZoom = zoom.isFinite
            ? min(max(zoom, PDFViewerModel.minZoom), PDFViewerModel.maxZoom)
            : 1.0
        let width: Double
        if isFitWidth, let viewportWidth, viewportWidth.isFinite, viewportWidth > 0 {
            width = max(
                PDFViewerModel.minimumFittedWidth,
                floor(viewportWidth - PDFViewerModel.fitWidthHorizontalInset)
            )
        } else {
            width = max(1.0, (baseWidth * clampedZoom).rounded())
        }
        let height = max(1.0, (width * (baseHeight / baseWidth)).rounded())
        return CGSize(width: width, height: height)
    }

    /// Computes the scroll document canvas size, ensuring at least viewport size so small pages stay centered
    /// and Fit Width matches the horizontal inset without horizontal overflow.
    public static func canvasSize(
        displaySize: CGSize,
        viewportSize: CGSize,
        horizontalPadding: CGFloat = horizontalCanvasPadding,
        verticalPadding: CGFloat = verticalCanvasPadding
    ) -> CGSize {
        CGSize(
            width: max(max(1.0, viewportSize.width), displaySize.width + horizontalPadding * 2.0),
            height: max(max(1.0, viewportSize.height), displaySize.height + verticalPadding * 2.0)
        )
    }

    /// Computes the centered frame of the rendered page inside the scroll canvas.
    public static func imageFrame(
        displaySize: CGSize,
        canvasSize: CGSize
    ) -> CGRect {
        let originX = max(0.0, ((canvasSize.width - displaySize.width) / 2.0).rounded())
        let originY = max(0.0, ((canvasSize.height - displaySize.height) / 2.0).rounded())
        return CGRect(
            x: originX,
            y: originY,
            width: max(1.0, displaySize.width),
            height: max(1.0, displaySize.height)
        )
    }

    /// Returns `true` when viewport width or display backing scale changed meaningfully enough to report.
    public static func shouldReportViewport(
        width: Double,
        backingScale: Double,
        lastWidth: Double?,
        lastBackingScale: Double?
    ) -> Bool {
        guard width.isFinite, width >= 1.0, backingScale.isFinite, backingScale > 0 else {
            return false
        }
        guard let lastWidth, let lastBackingScale else {
            return true
        }
        return abs(width - lastWidth) >= viewportWidthChangeThreshold
            || abs(backingScale - lastBackingScale) >= backingScaleChangeThreshold
    }
}

/// Interactive keyboard/accessibility callbacks for the native PDF page surface.
struct PDFPageSurfaceActions: Sendable {
    let onZoomIn: @MainActor @Sendable () -> Void
    let onZoomOut: @MainActor @Sendable () -> Void
    let onResetZoom: @MainActor @Sendable () -> Void
    let onToggleFitWidth: @MainActor @Sendable () -> Void
    let onViewportChange: @MainActor @Sendable (_ width: Double, _ backingScale: Double) -> Void
}

/// SwiftUI view presenting a pre-decompressed `CGImage` PDF page with paper chrome, border,
/// and centered framing inside the narrow `NSScrollView` bridge.
private struct PDFPageImagePresentationView: View {
    struct Configuration: Equatable {
        let preparedImage: PreparedPDFPageImage
        let displaySize: CGSize
        let canvasSize: CGSize
        let style: ReaderThemeStyle

        static func == (lhs: Configuration, rhs: Configuration) -> Bool {
            lhs.preparedImage.identity == rhs.preparedImage.identity
                && abs(lhs.displaySize.width - rhs.displaySize.width) < 0.01
                && abs(lhs.displaySize.height - rhs.displaySize.height) < 0.01
                && abs(lhs.canvasSize.width - rhs.canvasSize.width) < 0.01
                && abs(lhs.canvasSize.height - rhs.canvasSize.height) < 0.01
                && lhs.style == rhs.style
        }
    }

    let configuration: Configuration?

    var body: some View {
        if let configuration {
            ZStack(alignment: .center) {
                configuration.style.palette.background.color

                Image(
                    decorative: configuration.preparedImage.cgImage,
                    scale: CGFloat(configuration.preparedImage.renderedScale),
                    orientation: .up
                )
                .resizable()
                .interpolation(.high)
                .frame(
                    width: configuration.displaySize.width,
                    height: configuration.displaySize.height
                )
                .background(Color.white)
                .overlay {
                    Rectangle()
                        .strokeBorder(
                            configuration.style.palette.border.color,
                            lineWidth: configuration.style.borderWidth
                        )
                }
                .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)
            }
            .frame(
                width: configuration.canvasSize.width,
                height: configuration.canvasSize.height
            )
            .accessibilityHidden(true)
        } else {
            Color.clear
                .accessibilityHidden(true)
        }
    }
}

/// Narrow macOS `NSScrollView` bridge for macOS 14 clip positioning, native keyboard scrolling/zoom,
/// and window backing-scale observation, delegating prepared `CGImage` presentation to SwiftUI.
@MainActor
struct PDFPageScrollViewRepresentable: NSViewRepresentable {
    let preparedImage: PreparedPDFPageImage
    let zoom: Double
    let isFitWidth: Bool
    let pageNumber: Int
    let totalPages: Int
    let sectionTitle: String
    let effectiveZoomPercentage: Int
    let preferredDisplayScale: Double
    let style: ReaderThemeStyle
    let actions: PDFPageSurfaceActions

    func makeCoordinator() -> Coordinator {
        Coordinator(actions: actions)
    }

    func makeNSView(context: Context) -> PDFPageContainerScrollView {
        let scrollView = PDFPageContainerScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 640))
        scrollView.coordinator = context.coordinator
        context.coordinator.scrollView = scrollView
        scrollView.apply(
            preparedImage: preparedImage,
            zoom: zoom,
            isFitWidth: isFitWidth,
            pageNumber: pageNumber,
            totalPages: totalPages,
            sectionTitle: sectionTitle,
            effectiveZoomPercentage: effectiveZoomPercentage,
            preferredDisplayScale: preferredDisplayScale,
            style: style,
            actions: actions
        )
        return scrollView
    }

    func updateNSView(_ scrollView: PDFPageContainerScrollView, context: Context) {
        context.coordinator.actions = actions
        scrollView.coordinator = context.coordinator
        scrollView.apply(
            preparedImage: preparedImage,
            zoom: zoom,
            isFitWidth: isFitWidth,
            pageNumber: pageNumber,
            totalPages: totalPages,
            sectionTitle: sectionTitle,
            effectiveZoomPercentage: effectiveZoomPercentage,
            preferredDisplayScale: preferredDisplayScale,
            style: style,
            actions: actions
        )
    }

    @MainActor
    final class Coordinator {
        weak var scrollView: PDFPageContainerScrollView?
        var actions: PDFPageSurfaceActions
        var lastReportedWidth: Double?
        var lastReportedBackingScale: Double?

        init(actions: PDFPageSurfaceActions) {
            self.actions = actions
        }

        func reportViewportIfNeeded(width: Double, backingScale: Double) {
            guard PDFPageLayoutGeometry.shouldReportViewport(
                width: width,
                backingScale: backingScale,
                lastWidth: lastReportedWidth,
                lastBackingScale: lastReportedBackingScale
            ) else {
                return
            }
            lastReportedWidth = width
            lastReportedBackingScale = backingScale
            actions.onViewportChange(width, backingScale)
        }
    }
}

/// Flipped `NSView` document canvas hosting the SwiftUI prepared-image presentation view while
/// owning native keyboard scrolling, zoom shortcuts, and VoiceOver image semantics.
@MainActor
final class PDFPageCanvasView: NSView {
    private let hostingView: NSHostingView<PDFPageImagePresentationView>
    private var currentImage: PreparedPDFPageImage?
    private var currentZoom: Double = 1.0
    private var currentFitWidth: Bool = false
    private var currentStyle: ReaderThemeStyle = .default
    private var lastPresentedConfiguration: PDFPageImagePresentationView.Configuration?

    var actions: PDFPageSurfaceActions?
    var pageAccessibilityLabel: String = "PDF page"
    var pageAccessibilityValue: String = "100%"

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        self.hostingView = NSHostingView(rootView: PDFPageImagePresentationView(configuration: nil))
        super.init(frame: frameRect)

        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.frame = bounds
        hostingView.setAccessibilityElement(false)
        hostingView.setAccessibilityHidden(true)
        addSubview(hostingView)

        setAccessibilityRole(.image)
        setAccessibilityIdentifier(WorkspaceAccessibilityID.pdfPageImage)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PDFPageCanvasView does not support NSCoder initialization.")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    func configure(
        preparedImage: PreparedPDFPageImage,
        zoom: Double,
        isFitWidth: Bool,
        viewportSize: CGSize,
        style: ReaderThemeStyle,
        pageNumber: Int,
        totalPages: Int,
        sectionTitle: String,
        effectiveZoomPercentage: Int,
        actions: PDFPageSurfaceActions
    ) {
        self.currentImage = preparedImage
        self.currentZoom = zoom
        self.currentFitWidth = isFitWidth
        self.currentStyle = style
        self.actions = actions

        let cleanTitle = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleSuffix = cleanTitle.isEmpty ? "" : ", \(cleanTitle)"
        self.pageAccessibilityLabel = "PDF page \(pageNumber) of \(max(1, totalPages))\(titleSuffix)"
        self.pageAccessibilityValue = isFitWidth
            ? "\(effectiveZoomPercentage) percent, Fit Width enabled"
            : "\(effectiveZoomPercentage) percent"

        setAccessibilityLabel(pageAccessibilityLabel)
        setAccessibilityValue(pageAccessibilityValue)
        setAccessibilityHelp("Use arrow keys or Page Up and Page Down to scroll, or Plus and Minus to zoom.")
        updateAccessibilityCustomActions()

        relayout(forViewportSize: viewportSize)
    }

    func relayout(forViewportSize viewportSize: CGSize) {
        guard let currentImage else { return }
        let safeViewport = CGSize(
            width: max(1.0, viewportSize.width),
            height: max(1.0, viewportSize.height)
        )
        let displaySize = currentImage.displaySize(
            zoom: currentZoom,
            isFitWidth: currentFitWidth,
            viewportWidth: Double(safeViewport.width)
        )
        let canvasSize = PDFPageLayoutGeometry.canvasSize(
            displaySize: displaySize,
            viewportSize: safeViewport
        )

        if abs(frame.size.width - canvasSize.width) >= 0.01
            || abs(frame.size.height - canvasSize.height) >= 0.01 {
            setFrameSize(canvasSize)
        }

        let targetBounds = NSRect(origin: .zero, size: canvasSize)
        if abs(hostingView.frame.size.width - targetBounds.width) >= 0.01
            || abs(hostingView.frame.size.height - targetBounds.height) >= 0.01
            || hostingView.frame.origin != .zero {
            hostingView.frame = targetBounds
        }

        let configuration = PDFPageImagePresentationView.Configuration(
            preparedImage: currentImage,
            displaySize: displaySize,
            canvasSize: canvasSize,
            style: currentStyle
        )
        if lastPresentedConfiguration != configuration {
            lastPresentedConfiguration = configuration
            hostingView.rootView = PDFPageImagePresentationView(configuration: configuration)
        }
    }

    private func updateAccessibilityCustomActions() {
        var custom: [NSAccessibilityCustomAction] = []
        if let actions {
            custom.append(
                NSAccessibilityCustomAction(name: "Zoom In") { [weak self] in
                    guard self != nil else { return false }
                    actions.onZoomIn()
                    return true
                }
            )
            custom.append(
                NSAccessibilityCustomAction(name: "Zoom Out") { [weak self] in
                    guard self != nil else { return false }
                    actions.onZoomOut()
                    return true
                }
            )
            custom.append(
                NSAccessibilityCustomAction(name: "Reset Zoom to 100 Percent") { [weak self] in
                    guard self != nil else { return false }
                    actions.onResetZoom()
                    return true
                }
            )
            custom.append(
                NSAccessibilityCustomAction(name: currentFitWidth ? "Disable Fit Width" : "Enable Fit Width") { [weak self] in
                    guard self != nil else { return false }
                    actions.onToggleFitWidth()
                    return true
                }
            )
        }
        setAccessibilityCustomActions(custom)
    }

    override func keyDown(with event: NSEvent) {
        let shortcutModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.characters ?? ""
        let unshiftedChars = event.charactersIgnoringModifiers ?? ""

        if shortcutModifiers.intersection([.option, .control]).isEmpty {
            if chars == "+" || unshiftedChars == "+" || chars == "=" || unshiftedChars == "=" {
                actions?.onZoomIn()
                return
            }
            if chars == "-" || unshiftedChars == "-" || chars == "_" || unshiftedChars == "_" {
                actions?.onZoomOut()
                return
            }
            if (chars == "0" || unshiftedChars == "0") && !shortcutModifiers.contains(.shift) {
                actions?.onResetZoom()
                return
            }
        }

        guard let scrollView = enclosingScrollView else {
            super.keyDown(with: event)
            return
        }

        let clipBounds = scrollView.contentView.bounds
        let lineStep: CGFloat = 48
        let pageStep = max(80, clipBounds.height * 0.85)
        var targetOrigin = clipBounds.origin

        switch event.keyCode {
        case 126: // Up arrow
            targetOrigin.y -= lineStep
        case 125: // Down arrow
            targetOrigin.y += lineStep
        case 123: // Left arrow
            targetOrigin.x -= lineStep
        case 124: // Right arrow
            targetOrigin.x += lineStep
        case 116: // Page Up
            targetOrigin.y -= pageStep
        case 121: // Page Down
            targetOrigin.y += pageStep
        case 115: // Home
            targetOrigin = .zero
        case 119: // End
            targetOrigin.y = max(0, bounds.height - clipBounds.height)
        default:
            super.keyDown(with: event)
            return
        }

        let maxX = max(0, bounds.width - clipBounds.width)
        let maxY = max(0, bounds.height - clipBounds.height)
        targetOrigin.x = min(max(targetOrigin.x, 0), maxX)
        targetOrigin.y = min(max(targetOrigin.y, 0), maxY)
        scrollView.contentView.scroll(to: targetOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

/// Native `NSScrollView` container observing viewport frame and window backing scale changes.
@MainActor
final class PDFPageContainerScrollView: NSScrollView {
    weak var coordinator: PDFPageScrollViewRepresentable.Coordinator?
    private let canvasView = PDFPageCanvasView(frame: .zero)
    private var preferredDisplayScale: Double = 2.0
    private var lastObservedWindowBackingScale: Double?
    private var lastSectionKey: (DocumentID, Int)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = true
        allowsMagnification = false
        documentView = canvasView
        contentView.postsFrameChangedNotifications = true

        setAccessibilityRole(.scrollArea)
        setAccessibilityIdentifier(WorkspaceAccessibilityID.pdfScrollSurface)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleContentViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: contentView
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PDFPageContainerScrollView does not support NSCoder initialization.")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleContentViewFrameDidChange(_ notification: Notification) {
        handleViewportGeometryChange()
    }

    func apply(
        preparedImage: PreparedPDFPageImage,
        zoom: Double,
        isFitWidth: Bool,
        pageNumber: Int,
        totalPages: Int,
        sectionTitle: String,
        effectiveZoomPercentage: Int,
        preferredDisplayScale: Double,
        style: ReaderThemeStyle,
        actions: PDFPageSurfaceActions
    ) {
        self.preferredDisplayScale = (preferredDisplayScale.isFinite && preferredDisplayScale > 0)
            ? preferredDisplayScale
            : 2.0
        backgroundColor = style.palette.background.nsColor

        let currentKey = (preparedImage.identity.documentID, preparedImage.identity.sectionIndex)
        let didChangeSection = lastSectionKey?.0 != currentKey.0 || lastSectionKey?.1 != currentKey.1
        lastSectionKey = currentKey

        let viewportSize = contentView.bounds.size

        canvasView.configure(
            preparedImage: preparedImage,
            zoom: zoom,
            isFitWidth: isFitWidth,
            viewportSize: viewportSize,
            style: style,
            pageNumber: pageNumber,
            totalPages: totalPages,
            sectionTitle: sectionTitle,
            effectiveZoomPercentage: effectiveZoomPercentage,
            actions: actions
        )

        if didChangeSection {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }

        reportCurrentViewport()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scale = window?.backingScaleFactor, scale > 0 {
            lastObservedWindowBackingScale = Double(scale)
        }
        handleViewportGeometryChange()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor, scale > 0 {
            let numericScale = Double(scale)
            if lastObservedWindowBackingScale != numericScale {
                lastObservedWindowBackingScale = numericScale
                preferredDisplayScale = numericScale
            }
        }
        handleViewportGeometryChange()
    }

    override func layout() {
        super.layout()
        canvasView.relayout(forViewportSize: contentView.bounds.size)
        reportCurrentViewport()
    }

    private func handleViewportGeometryChange() {
        canvasView.relayout(forViewportSize: contentView.bounds.size)
        reportCurrentViewport()
    }

    private func resolvedBackingScale() -> Double {
        if preferredDisplayScale.isFinite, preferredDisplayScale > 0 {
            return preferredDisplayScale
        }
        if let windowScale = window?.backingScaleFactor, windowScale > 0 {
            return Double(windowScale)
        }
        return 2.0
    }

    private func reportCurrentViewport() {
        let width = Double(contentView.bounds.width)
        let scale = resolvedBackingScale()
        guard width >= 1.0, scale > 0 else { return }
        coordinator?.reportViewportIfNeeded(width: width, backingScale: scale)
    }
}
