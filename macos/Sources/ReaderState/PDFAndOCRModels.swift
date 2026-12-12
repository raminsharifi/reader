import Foundation
import Observation
import ReaderCore

/// Observable PDF split/text/page workspace, zoom, fit-width, and page-rendering state.
@MainActor
@Observable
public final class PDFViewerModel {
    public static let minZoom: Double = 0.5
    public static let maxZoom: Double = 3.0
    public static let zoomStep: Double = 0.25
    public static let minRenderScale: Double = 2.0
    public static let maxRenderScale: Double = 4.0
    public static let rerenderScaleThreshold: Double = 0.25
    public static let fitWidthHorizontalInset: Double = 18.0
    public static let minimumFittedWidth: Double = 100.0

    public private(set) var viewMode: PDFViewMode = .split
    public private(set) var isPDFDocument: Bool = false
    public private(set) var zoom: Double = 1.0
    public private(set) var isFitWidth: Bool = false
    public private(set) var displayBackingScale: Double = 2.0
    public private(set) var viewportWidth: Double?
    public private(set) var renderedImageData: Data?
    public private(set) var renderedSectionIndex: Int?
    public private(set) var renderedScale: Double = 2.0
    public private(set) var isRendering: Bool = false
    public private(set) var renderError: ReaderError?

    public init() {}

    public var showsPagePane: Bool {
        isPDFDocument && viewMode != .text
    }

    public var showsTextPane: Bool {
        !isPDFDocument || viewMode != .page
    }

    public var targetRenderScale: Double {
        let raw = zoom * displayBackingScale
        return min(max(raw, Self.minRenderScale), Self.maxRenderScale)
    }

    public var needsHigherResolutionRender: Bool {
        !isFitWidth && targetRenderScale > (renderedScale + Self.rerenderScaleThreshold)
    }

    public var zoomPercentage: Int {
        Int((zoom * 100.0).rounded())
    }

    public var canZoomIn: Bool {
        zoom < Self.maxZoom - 0.0001
    }

    public var canZoomOut: Bool {
        zoom > Self.minZoom + 0.0001
    }

    /// Computes logical display width in points matching `MainWindow::resizePdfPage()`.
    public func displayWidth(forBaseImageWidth baseWidth: Double) -> Double {
        guard baseWidth.isFinite, baseWidth > 0 else {
            return Self.minimumFittedWidth
        }
        if isFitWidth, let viewportWidth, viewportWidth.isFinite {
            return max(Self.minimumFittedWidth, viewportWidth - Self.fitWidthHorizontalInset)
        }
        return (baseWidth * zoom).rounded()
    }

    /// Computes effective display zoom percentage given a rendered image pixel width.
    public func effectiveZoomPercentage(forRenderedPixelWidth pixelWidth: Double) -> Int {
        guard pixelWidth.isFinite, pixelWidth > 0, renderedScale > 0 else {
            return zoomPercentage
        }
        let baseWidth = pixelWidth / renderedScale
        guard baseWidth > 0 else { return zoomPercentage }
        let width = displayWidth(forBaseImageWidth: baseWidth)
        return Int(((width * 100.0) / baseWidth).rounded())
    }

    func setViewMode(_ mode: PDFViewMode) {
        viewMode = mode
    }

    func setIsPDFDocument(_ isPDF: Bool) {
        isPDFDocument = isPDF
    }

    func setZoom(_ value: Double) {
        guard value.isFinite else { return }
        zoom = min(max(value, Self.minZoom), Self.maxZoom)
    }

    func setFitWidth(_ fitWidth: Bool) {
        isFitWidth = fitWidth
    }

    func setViewport(width: Double?, backingScale: Double) {
        if let width, width.isFinite, width > 0 {
            viewportWidth = width
        } else {
            viewportWidth = nil
        }
        if backingScale.isFinite, backingScale > 0 {
            displayBackingScale = backingScale
        }
    }

    func clearRenderedPage() {
        renderedImageData = nil
        renderedSectionIndex = nil
        renderError = nil
        isRendering = false
    }

    func beginRendering() {
        isRendering = true
        renderError = nil
    }

    func completeRendering(imageData: Data, sectionIndex: Int, scale: Double) {
        renderedImageData = imageData
        renderedSectionIndex = sectionIndex
        renderedScale = scale
        renderError = nil
        isRendering = false
    }

    func failRendering(_ error: ReaderError) {
        renderError = error
        isRendering = false
    }

    func stopRenderingWithoutError() {
        isRendering = false
    }
}

/// Observable offline OCR availability and section recognition state.
@MainActor
@Observable
public final class OCRModel {
    public private(set) var availableEngines: [OCREngine] = []
    public private(set) var isRecognizing: Bool = false
    public private(set) var recognizingSectionIndex: Int?
    public private(set) var lastRecognizedChunkCount: Int?
    public private(set) var error: ReaderError?
    public private(set) var failedSectionIndex: Int?
    public private(set) var failedDocumentID: DocumentID?

    public init() {}

    public var isAvailable: Bool {
        !availableEngines.isEmpty
    }

    func setAvailableEngines(_ engines: [OCREngine]) {
        availableEngines = engines
    }

    func beginRecognition(sectionIndex: Int) {
        isRecognizing = true
        recognizingSectionIndex = sectionIndex
        error = nil
        failedSectionIndex = nil
        failedDocumentID = nil
    }

    func completeRecognition(recognizedChunkCount: Int) {
        isRecognizing = false
        recognizingSectionIndex = nil
        lastRecognizedChunkCount = recognizedChunkCount
        error = nil
        failedSectionIndex = nil
        failedDocumentID = nil
    }

    func failRecognition(_ error: ReaderError, sectionIndex: Int, documentID: DocumentID) {
        isRecognizing = false
        recognizingSectionIndex = nil
        self.error = error
        failedSectionIndex = sectionIndex
        failedDocumentID = documentID
    }

    func resetTransientState() {
        isRecognizing = false
        recognizingSectionIndex = nil
        error = nil
        failedSectionIndex = nil
        failedDocumentID = nil
    }

    func resetForDocumentChange() {
        isRecognizing = false
        recognizingSectionIndex = nil
        lastRecognizedChunkCount = nil
        error = nil
        failedSectionIndex = nil
        failedDocumentID = nil
    }
}
