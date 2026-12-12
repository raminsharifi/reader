import Foundation
import os
import ReaderCore

/// Thread-safe, lock-protected continuation slot that guarantees mathematically exact
/// once-and-only-once resolution across reply, worker error, decode failure, EOF, stop,
/// and Swift task cancellation — regardless of ordering between `arm` and `resolve`.
final class RequestSlot<Value: Sendable>: Sendable {
    private enum State {
        case pending
        case armed(CheckedContinuation<Value, any Error>)
        case resolvedBeforeArmed(Result<Value, any Error>)
        case finished
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

    var isFinished: Bool {
        state.withLock { current in
            switch current {
            case .finished, .resolvedBeforeArmed:
                true
            case .pending, .armed:
                false
            }
        }
    }

    /// Attaches the continuation once. If a result or cancellation already arrived before
    /// arming completed, resumes immediately on the caller.
    func arm(_ continuation: CheckedContinuation<Value, any Error>) {
        let immediateResult: Result<Value, any Error>? = state.withLock { current in
            switch current {
            case .pending:
                current = .armed(continuation)
                return nil
            case let .resolvedBeforeArmed(result):
                current = .finished
                return result
            case .armed, .finished:
                return nil
            }
        }
        if let immediateResult {
            continuation.resume(with: immediateResult)
        }
    }

    private enum ResolveAction {
        case resume(CheckedContinuation<Value, any Error>)
        case stored
        case ignored
    }

    /// Resolves the slot at most once. Subsequent calls are safe no-ops.
    @discardableResult
    func resolve(_ result: Result<Value, any Error>) -> Bool {
        let action: ResolveAction = state.withLock { current in
            switch current {
            case .pending:
                current = .resolvedBeforeArmed(result)
                return .stored
            case let .armed(continuation):
                current = .finished
                return .resume(continuation)
            case .resolvedBeforeArmed, .finished:
                return .ignored
            }
        }

        switch action {
        case let .resume(continuation):
            continuation.resume(with: result)
            return true
        case .stored:
            return true
        case .ignored:
            return false
        }
    }
}

/// Per-request off-main serial dispatcher for progress callbacks and ordered terminal delivery.
///
/// Isolates arbitrary caller progress closures from the stdout NDJSON consumer so a stalled
/// callback cannot block other worker lanes or hang session shutdown/restart, while preserving
/// strict FIFO progress-before-result semantics during normal completion.
final class ProgressDispatcher: Sendable {
    private struct State {
        var isCancelled = false
        var hasEnqueuedProgress = false
    }

    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(requestID: Int) {
        self.queue = DispatchQueue(
            label: "phonon.reader.worker.progress.\(requestID)",
            qos: .userInitiated
        )
    }

    func cancel() {
        state.withLock { $0.isCancelled = true }
    }

    func enqueueProgress(_ body: @escaping @Sendable () -> Void) {
        let shouldEnqueue = state.withLock { current -> Bool in
            guard !current.isCancelled else { return false }
            current.hasEnqueuedProgress = true
            return true
        }
        guard shouldEnqueue else { return }

        queue.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            body()
        }
    }

    /// Runs `body` strictly after all previously enqueued progress callbacks for this request.
    ///
    /// Returns `true` if `body` completed synchronously (or was cancelled), or `false` if it was
    /// scheduled asynchronously behind pending progress callbacks (in which case `onDeferredComplete`
    /// runs after `body` finishes).
    func finishTerminal(
        _ body: @escaping @Sendable () -> Void,
        onDeferredComplete: @escaping @Sendable () -> Void
    ) -> Bool {
        let decision: (cancelled: Bool, needsOrdering: Bool) = state.withLock { current in
            (current.isCancelled, current.hasEnqueuedProgress)
        }
        guard !decision.cancelled else {
            return true
        }
        if !decision.needsOrdering {
            body()
            return true
        }
        queue.async { [weak self] in
            defer { onDeferredComplete() }
            guard let self, !self.isCancelled else { return }
            body()
        }
        return false
    }

    private var isCancelled: Bool {
        state.withLock { $0.isCancelled }
    }
}

/// Type-erased in-flight request metadata held by ``ReaderWorker``.
struct PendingRequest: Sendable {
    let id: Int
    let operation: WorkerOperation
    let decode: @Sendable (Data, ValidatedEnvelopeIdentity?) -> DecodedWorkerMessage
    let deliverExportProgress: @Sendable (ExportProgress) -> Void
    let deliverModelProgress: @Sendable (ModelConfigurationProgress) -> Void
    let completeValue: @Sendable (any Sendable, @escaping @Sendable () -> Void) -> Bool
    let completeError: @Sendable (ReaderError, @escaping @Sendable () -> Void) -> Bool
    let resolveImmediatelyWithError: @Sendable (ReaderError) -> Void

    static func make<Payload: Decodable & Sendable>(
        id: Int,
        operation: WorkerOperation,
        expectedDocumentID: DocumentID?,
        slot: RequestSlot<Payload>,
        onExportProgress: (@Sendable (ExportProgress) -> Void)? = nil,
        onModelProgress: (@Sendable (ModelConfigurationProgress) -> Void)? = nil
    ) -> PendingRequest {
        let dispatcher: ProgressDispatcher? =
            (onExportProgress != nil || onModelProgress != nil)
            ? ProgressDispatcher(requestID: id)
            : nil

        return PendingRequest(
            id: id,
            operation: operation,
            decode: { line, prevalidatedEnvelope in
                WorkerErrorMapper.decodeResponseLine(
                    line,
                    expectedID: id,
                    as: Payload.self,
                    operation: operation,
                    expectedDocumentID: expectedDocumentID,
                    prevalidatedEnvelope: prevalidatedEnvelope
                )
            },
            deliverExportProgress: { progress in
                guard let onExportProgress, let dispatcher, !slot.isFinished else { return }
                dispatcher.enqueueProgress {
                    guard !slot.isFinished else { return }
                    onExportProgress(progress)
                }
            },
            deliverModelProgress: { progress in
                guard let onModelProgress, let dispatcher, !slot.isFinished else { return }
                dispatcher.enqueueProgress {
                    guard !slot.isFinished else { return }
                    onModelProgress(progress)
                }
            },
            completeValue: { anyValue, onDeferredComplete in
                let resolve: @Sendable () -> Void = {
                    if let typed = anyValue as? Payload {
                        slot.resolve(.success(typed))
                    } else {
                        slot.resolve(
                            .failure(
                                ReaderError.malformedPayload(
                                    detail: "Decoded payload type mismatch for '\(operation.rawValue)'."
                                )
                            )
                        )
                    }
                }
                if let dispatcher {
                    return dispatcher.finishTerminal(resolve, onDeferredComplete: onDeferredComplete)
                }
                resolve()
                return true
            },
            completeError: { error, onDeferredComplete in
                let resolve: @Sendable () -> Void = {
                    slot.resolve(.failure(error))
                }
                if let dispatcher {
                    return dispatcher.finishTerminal(resolve, onDeferredComplete: onDeferredComplete)
                }
                resolve()
                return true
            },
            resolveImmediatelyWithError: { error in
                dispatcher?.cancel()
                slot.resolve(.failure(error))
            }
        )
    }
}
