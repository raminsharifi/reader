import CoreGraphics
import Foundation
import ImageIO
import Observation
import os
import ReaderCore
import ReaderState

/// Compact deterministic fingerprint for rendered PNG payloads (`byteCount` + FNV-1a 64-bit hash).
public struct PDFPayloadFingerprint: Hashable, Sendable {
    public let byteCount: Int
    public let digest: UInt64

    public init(byteCount: Int, digest: UInt64) {
        self.byteCount = byteCount
        self.digest = digest
    }

    public static func compute(for data: Data) -> PDFPayloadFingerprint {
        var hash: UInt64 = 0xcbf29ce484222325
        let count = data.count
        hash ^= UInt64(bitPattern: Int64(count))
        hash &*= 0x100000001b3

        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard !bytes.isEmpty else { return }

            let fullHashLimit = 65_536
            if bytes.count <= fullHashLimit {
                for byte in bytes {
                    hash ^= UInt64(byte)
                    hash &*= 0x100000001b3
                }
            } else {
                let edgeBytes = 4_096
                for index in 0..<edgeBytes {
                    hash ^= UInt64(bytes[index])
                    hash &*= 0x100000001b3
                }
                let middleStart = edgeBytes
                let middleEnd = bytes.count - edgeBytes
                let strideStep = max(1, (middleEnd - middleStart) / 4_096)
                var index = middleStart
                while index < middleEnd {
                    hash ^= UInt64(bytes[index])
                    hash &*= 0x100000001b3
                    index += strideStep
                }
                for index in middleEnd..<bytes.count {
                    hash ^= UInt64(bytes[index])
                    hash &*= 0x100000001b3
                }
            }
        }
        return PDFPayloadFingerprint(byteCount: count, digest: hash)
    }
}

/// Identity of a specific rendered PDF page payload produced by the backend worker.
public struct PDFRenderIdentity: Hashable, Sendable {
    public let documentID: DocumentID
    public let sectionIndex: Int
    public let renderedScale: Double
    public let fingerprint: PDFPayloadFingerprint

    public init(
        documentID: DocumentID,
        sectionIndex: Int,
        renderedScale: Double,
        fingerprint: PDFPayloadFingerprint
    ) {
        self.documentID = documentID
        self.sectionIndex = sectionIndex
        self.renderedScale = renderedScale
        self.fingerprint = fingerprint
    }
}

/// Immutable, pre-decompressed PDF page bitmap prepared off the main actor.
public struct PreparedPDFPageImage: Sendable {
    public let identity: PDFRenderIdentity
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let renderedScale: Double

    public init(
        identity: PDFRenderIdentity,
        cgImage: CGImage,
        renderedScale: Double
    ) {
        self.identity = identity
        self.cgImage = cgImage
        self.pixelWidth = max(1, cgImage.width)
        self.pixelHeight = max(1, cgImage.height)
        self.renderedScale = (renderedScale.isFinite && renderedScale > 0)
            ? renderedScale
            : 2.0
    }

    /// Logical page size in points at 100% zoom (`pixels / renderedScale`).
    public var baseSizePoints: CGSize {
        CGSize(
            width: max(1.0, Double(pixelWidth) / renderedScale),
            height: max(1.0, Double(pixelHeight) / renderedScale)
        )
    }

    /// Width-to-height ratio of the rendered page.
    public var aspectRatio: Double {
        Double(pixelWidth) / Double(max(1, pixelHeight))
    }

    /// Computes logical display size matching `PDFViewerModel.displayWidth(forBaseImageWidth:)`.
    @MainActor
    public func displaySize(
        zoom: Double,
        isFitWidth: Bool,
        viewportWidth: Double?
    ) -> CGSize {
        PDFPageLayoutGeometry.displaySize(
            baseWidth: baseSizePoints.width,
            baseHeight: baseSizePoints.height,
            zoom: zoom,
            isFitWidth: isFitWidth,
            viewportWidth: viewportWidth
        )
    }

    /// Computes effective display zoom percentage normalized against this prepared bitmap's own
    /// base point width (`pixelWidth / renderedScale`), preventing mixed-scale distortion when
    /// `PDFViewerModel.renderedScale` has moved ahead of a retained fallback bitmap.
    @MainActor
    public func effectiveZoomPercentage(using pdfModel: PDFViewerModel) -> Int {
        let baseWidth = Double(baseSizePoints.width)
        guard baseWidth.isFinite, baseWidth > 0 else {
            return pdfModel.zoomPercentage
        }
        let displayedWidth = pdfModel.displayWidth(forBaseImageWidth: baseWidth)
        return Int(((displayedWidth * 100.0) / baseWidth).rounded())
    }
}

/// Lock-backed bounded concurrency limiter with immediate cancellation for waiting decode tasks.
final class PDFDecodeConcurrencyLimiter: Sendable {
    static let defaultMaxConcurrent = 2
    static let shared = PDFDecodeConcurrencyLimiter(maxConcurrent: defaultMaxConcurrent)

    private struct State {
        var activeCount: Int = 0
        var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
        var cancelledBeforeEnqueue: Set<UUID> = []
    }

    private enum EnqueueOutcome {
        case acquired
        case cancelled
        case waiting
    }

    let maxConcurrent: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func withPermit<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        let acquiredImmediately = state.withLock { state -> Bool in
            if state.activeCount < maxConcurrent {
                state.activeCount += 1
                return true
            }
            return false
        }
        if acquiredImmediately {
            return
        }

        let waiterID = UUID()
        defer {
            state.withLock { state in
                _ = state.cancelledBeforeEnqueue.remove(waiterID)
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> EnqueueOutcome in
                    if state.cancelledBeforeEnqueue.remove(waiterID) != nil || Task.isCancelled {
                        return .cancelled
                    }
                    if state.activeCount < maxConcurrent {
                        state.activeCount += 1
                        return .acquired
                    }
                    state.waiters.append((id: waiterID, continuation: continuation))
                    return .waiting
                }
                switch outcome {
                case .acquired:
                    continuation.resume()
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                case .waiting:
                    break
                }
            }
        } onCancel: {
            let cancelledContinuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                if let index = state.waiters.firstIndex(where: { $0.id == waiterID }) {
                    return state.waiters.remove(at: index).continuation
                }
                state.cancelledBeforeEnqueue.insert(waiterID)
                return nil
            }
            cancelledContinuation?.resume(throwing: CancellationError())
        }
    }

    private func release() {
        let nextContinuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            if !state.waiters.isEmpty {
                return state.waiters.removeFirst().continuation
            }
            state.activeCount = max(0, state.activeCount - 1)
            return nil
        }
        nextContinuation?.resume()
    }
}

/// Off-main PNG decoder turning raw worker bytes into pre-decompressed ``PreparedPDFPageImage`` values
/// with bounded decode concurrency and cooperative task cancellation propagation.
public struct PDFPageImagePreparer: Sendable {
    public typealias DecodeHandler = @Sendable (Data) async throws -> CGImage

    public static let defaultMaxConcurrentDecodes = PDFDecodeConcurrencyLimiter.defaultMaxConcurrent

    private let decodeHandler: DecodeHandler
    private let limiter: PDFDecodeConcurrencyLimiter

    /// Production preparer decoding and decompressing PNG bytes off the main actor via ImageIO.
    public static let live = PDFPageImagePreparer(
        limiter: .shared,
        decodeHandler: PDFPageImagePreparer.decodePNGOffMainUnbounded
    )

    public init(
        maxConcurrentDecodes: Int = PDFPageImagePreparer.defaultMaxConcurrentDecodes,
        decodeHandler: DecodeHandler? = nil
    ) {
        self.limiter = PDFDecodeConcurrencyLimiter(maxConcurrent: maxConcurrentDecodes)
        self.decodeHandler = decodeHandler ?? PDFPageImagePreparer.decodePNGOffMainUnbounded
    }

    private init(
        limiter: PDFDecodeConcurrencyLimiter,
        decodeHandler: @escaping DecodeHandler
    ) {
        self.limiter = limiter
        self.decodeHandler = decodeHandler
    }

    public func prepare(
        data: Data,
        identity: PDFRenderIdentity
    ) async throws -> PreparedPDFPageImage {
        try await limiter.withPermit {
            try Task.checkCancellation()
            let cgImage = try await decodeHandler(data)
            try Task.checkCancellation()
            guard cgImage.width > 0, cgImage.height > 0 else {
                throw ReaderError.malformedPayload(detail: "Rendered PDF page image has empty dimensions.")
            }
            return PreparedPDFPageImage(
                identity: identity,
                cgImage: cgImage,
                renderedScale: identity.renderedScale
            )
        }
    }

    /// Decodes and eagerly decompresses PNG bytes on a background executor so the main thread
    /// never stalls on PNG decoding during compositing. Propagates cancellation and bounds concurrency.
    public static func decodePNGOffMain(_ data: Data) async throws -> CGImage {
        try await PDFDecodeConcurrencyLimiter.shared.withPermit {
            try await decodePNGOffMainUnbounded(data)
        }
    }

    private static func decodePNGOffMainUnbounded(_ data: Data) async throws -> CGImage {
        try Task.checkCancellation()
        let decodeTask = Task.detached(priority: .userInitiated) { () throws -> CGImage in
            try Task.checkCancellation()
            guard !data.isEmpty else {
                throw ReaderError.malformedPayload(detail: "Unable to render page.")
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                throw ReaderError.malformedPayload(detail: "Unable to decode rendered PDF page image.")
            }
            try Task.checkCancellation()
            let options: [CFString: Any] = [
                kCGImageSourceShouldCache: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldAllowFloat: false,
            ]
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
                throw ReaderError.malformedPayload(detail: "Unable to decode rendered PDF page image.")
            }
            try Task.checkCancellation()
            return image
        }
        return try await withTaskCancellationHandler {
            try await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
    }
}

/// `@MainActor` coordinator driving off-main PDF page PNG preparation with strict
/// generation-based stale-result rejection, render-identity-scoped decode errors,
/// explicit retry support, and zero-flicker high-resolution upgrades.
@MainActor
@Observable
public final class PDFPageImageController {
    public private(set) var preparedImage: PreparedPDFPageImage?
    public private(set) var isPreparing: Bool = false
    public private(set) var decodeError: ReaderError?
    public private(set) var decodeErrorIdentity: PDFRenderIdentity?
    public private(set) var currentGeneration: UInt64 = 0
    public private(set) var rejectedStaleResultCount: Int = 0

    @ObservationIgnored private let preparer: PDFPageImagePreparer
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var activeExpectedDocumentID: DocumentID?
    @ObservationIgnored private var activeExpectedSectionIndex: Int?
    @ObservationIgnored private var activeExpectedIdentity: PDFRenderIdentity?
    @ObservationIgnored private var lastDispatchedData: Data?
    @ObservationIgnored private var lastDispatchedDocumentID: DocumentID?
    @ObservationIgnored private var lastDispatchedSectionIndex: Int?
    @ObservationIgnored private var lastDispatchedScale: Double?

    public init(preparer: PDFPageImagePreparer = .live) {
        self.preparer = preparer
    }

    deinit {
        activeTask?.cancel()
    }

    /// Returns the active decode error strictly when its originating ``PDFRenderIdentity``
    /// matches the currently presented document, section, render scale, and payload bytes.
    public func scopedDecodeError(
        documentID: DocumentID?,
        sectionIndex: Int,
        renderedSectionIndex: Int?,
        renderedScale: Double,
        imageData: Data?
    ) -> ReaderError? {
        guard let decodeError,
              let decodeErrorIdentity,
              let documentID,
              decodeErrorIdentity.documentID == documentID,
              decodeErrorIdentity.sectionIndex == sectionIndex,
              renderedSectionIndex == sectionIndex,
              abs(decodeErrorIdentity.renderedScale - renderedScale) < 0.0001,
              let imageData,
              !imageData.isEmpty else {
            return nil
        }
        if lastDispatchedDocumentID == documentID,
           lastDispatchedSectionIndex == sectionIndex,
           let lastScale = lastDispatchedScale,
           abs(lastScale - renderedScale) < 0.0001,
           lastDispatchedData == imageData {
            return decodeError
        }
        guard PDFPayloadFingerprint.compute(for: imageData) == decodeErrorIdentity.fingerprint else {
            return nil
        }
        return decodeError
    }

    /// Synchronizes the controller with the latest worker render state from ``AppModel``.
    ///
    /// - Rejects mismatched section payloads immediately.
    /// - Clears stale images and obsolete decode errors immediately on document or section change.
    /// - Preserves the current same-section image while a higher-resolution render is decoding
    ///   so zooming never flashes blank.
    /// - Fast-paths in O(1) when the same payload reference is already prepared or in flight,
    ///   unless `force` is `true` for an explicit retry.
    public func sync(
        documentID: DocumentID?,
        sectionIndex: Int?,
        renderedSectionIndex: Int?,
        renderedScale: Double,
        imageData: Data?,
        force: Bool = false
    ) {
        activeExpectedDocumentID = documentID
        activeExpectedSectionIndex = sectionIndex

        guard let documentID, let sectionIndex else {
            resetAll()
            return
        }

        if let existing = preparedImage,
           existing.identity.documentID != documentID || existing.identity.sectionIndex != sectionIndex {
            preparedImage = nil
            clearDecodeError()
        }

        if let errorIdentity = decodeErrorIdentity,
           errorIdentity.documentID != documentID || errorIdentity.sectionIndex != sectionIndex {
            clearDecodeError()
        }

        guard let imageData, !imageData.isEmpty, renderedSectionIndex == sectionIndex else {
            cancelActivePreparation()
            // Clear prepared image when worker cleared rendered data for a fresh page load.
            if imageData == nil {
                preparedImage = nil
            }
            clearDecodeError()
            clearDispatchTracking()
            activeExpectedIdentity = nil
            return
        }

        // O(1) COW fast path when the exact same payload was already dispatched or decoded,
        // bypassed when the user explicitly requests a retry (`force == true`).
        if !force,
           lastDispatchedDocumentID == documentID,
           lastDispatchedSectionIndex == sectionIndex,
           lastDispatchedScale == renderedScale,
           lastDispatchedData == imageData {
            return
        }

        let identity = PDFRenderIdentity(
            documentID: documentID,
            sectionIndex: sectionIndex,
            renderedScale: renderedScale,
            fingerprint: PDFPayloadFingerprint.compute(for: imageData)
        )

        if !force, preparedImage?.identity == identity {
            recordDispatched(
                documentID: documentID,
                sectionIndex: sectionIndex,
                scale: renderedScale,
                data: imageData
            )
            activeExpectedIdentity = identity
            clearDecodeError()
            isPreparing = false
            return
        }

        cancelActivePreparation()
        currentGeneration &+= 1
        let generation = currentGeneration
        activeExpectedIdentity = identity
        recordDispatched(
            documentID: documentID,
            sectionIndex: sectionIndex,
            scale: renderedScale,
            data: imageData
        )
        isPreparing = true
        clearDecodeError()

        let preparer = self.preparer
        activeTask = Task { @MainActor [weak self] in
            do {
                let prepared = try await preparer.prepare(data: imageData, identity: identity)
                guard let self else { return }
                self.finishPreparation(
                    result: .success(prepared),
                    generation: generation,
                    identity: identity
                )
            } catch is CancellationError {
                guard let self else { return }
                self.finishCancellation(generation: generation, identity: identity)
            } catch {
                guard let self else { return }
                let readerError = (error as? ReaderError)
                    ?? .malformedPayload(detail: error.localizedDescription)
                self.finishPreparation(
                    result: .failure(readerError),
                    generation: generation,
                    identity: identity
                )
            }
        }
    }

    /// Clears a failed decode error and dispatch cache before an explicit retry while keeping
    /// any already-prepared same-page bitmap visible for zero-flicker resolution upgrades.
    public func clearDecodeErrorForRetry() {
        clearDecodeError()
        clearDispatchTracking()
    }

    /// Cancels in-flight decoding and releases the retained bitmap and any obsolete decode error
    /// when leaving the PDF page pane or tearing down the workspace.
    public func cancel() {
        resetAll()
    }

    private func finishPreparation(
        result: Result<PreparedPDFPageImage, ReaderError>,
        generation: UInt64,
        identity: PDFRenderIdentity
    ) {
        guard generation == currentGeneration,
              activeExpectedDocumentID == identity.documentID,
              activeExpectedSectionIndex == identity.sectionIndex,
              activeExpectedIdentity == identity else {
            rejectedStaleResultCount += 1
            return
        }

        activeTask = nil
        isPreparing = false

        switch result {
        case let .success(prepared):
            preparedImage = prepared
            clearDecodeError()
        case let .failure(error):
            decodeError = error
            decodeErrorIdentity = identity
        }
    }

    private func finishCancellation(generation: UInt64, identity: PDFRenderIdentity) {
        if generation != currentGeneration || activeExpectedIdentity != identity {
            rejectedStaleResultCount += 1
            return
        }
        activeTask = nil
        isPreparing = false
    }

    private func cancelActivePreparation() {
        if activeTask != nil {
            currentGeneration &+= 1
            activeTask?.cancel()
            activeTask = nil
        }
        isPreparing = false
    }

    private func clearDecodeError() {
        decodeError = nil
        decodeErrorIdentity = nil
    }

    private func resetAll() {
        cancelActivePreparation()
        preparedImage = nil
        clearDecodeError()
        activeExpectedDocumentID = nil
        activeExpectedSectionIndex = nil
        activeExpectedIdentity = nil
        clearDispatchTracking()
    }

    private func recordDispatched(
        documentID: DocumentID,
        sectionIndex: Int,
        scale: Double,
        data: Data
    ) {
        lastDispatchedDocumentID = documentID
        lastDispatchedSectionIndex = sectionIndex
        lastDispatchedScale = scale
        lastDispatchedData = data
    }

    private func clearDispatchTracking() {
        lastDispatchedDocumentID = nil
        lastDispatchedSectionIndex = nil
        lastDispatchedScale = nil
        lastDispatchedData = nil
    }
}
