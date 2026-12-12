import Foundation
import ReaderCore

enum RequestDispatchTarget: Sendable {
    case pending(PendingRequest)
    case orphanedSynthesis
    case unknown
}

/// Actor-isolated request broker and subprocess supervisor implementing ``ReaderBackendServicing``
/// against `backend/desktop_reader/worker.py`.
///
/// Key guarantees:
/// - Monotonic request IDs with serialized non-blocking stdin writes (`DispatchSourceWrite`, `O_NONBLOCK`, `F_SETNOSIGPIPE`).
/// - Linear O(N) incremental NDJSON framing for arbitrarily fragmented and multi-megabyte replies with bounded stdout backpressure.
/// - Off-main, off-actor JSON decoding with isolated per-request ordered progress delivery (`progress`, `model_progress`).
/// - Hard transport-level cap of 2 submitted outstanding `synthesize` requests until terminal reply or session failure.
/// - Independent concurrent worker lanes (`documents`, `speech`, `exports`, `model_setup`) without head-of-line blocking.
/// - Continuous bounded stderr draining so child logging never stalls on pipe buffers.
/// - Exactly-once continuation resolution across reply, worker error, decode failure, EOF, stop, and task cancellation.
/// - Bounded graceful shutdown (EOF -> `SIGTERM` -> `SIGKILL`) with generation-isolated restarts.
public actor ReaderWorker: ReaderBackendServicing {
    /// Hard transport-level upper bound on submitted outstanding `synthesize` requests per session.
    public static let maxOutstandingSyntheses = 2

    private enum LifecycleState {
        case stopped
        case running(WorkerSession)
        case stopping(UInt64, Task<Void, Never>)
        case failed(UInt64, String, Task<Void, Never>?)
    }

    private struct SynthesisWaiter {
        let id: UUID
        let sessionID: UInt64
        let slot: RequestSlot<UInt64>
    }

    public nonisolated let configuration: WorkerConfiguration
    private let onStderr: (@Sendable (String) -> Void)?

    private var state: LifecycleState = .stopped
    private var nextSessionID: UInt64 = 0
    private var nextLifecycleToken: UInt64 = 0
    private var nextRequestID: Int = 0
    private var pendingRequests: [Int: PendingRequest] = [:]
    private var drainingRequests: [Int: PendingRequest] = [:]
    private var outstandingSynthesisIDs: Set<Int> = []
    private var reservedSynthesisPermits: Int = 0
    private var synthesisWaiters: [SynthesisWaiter] = []
    private var lastStderrTail: String = ""

    /// Creates a new worker broker.
    ///
    /// - Parameters:
    ///   - configuration: Subprocess launch and timeout configuration.
    ///   - onStderr: Optional diagnostic observer invoked off the main thread on an isolated
    ///     background serial queue. The observer is decoupled from the OS stderr pipe drain so a
    ///     slow callback cannot deadlock the worker, but it should still return promptly to avoid
    ///     delayed or dropped diagnostic chunks under heavy stderr output.
    public init(
        configuration: WorkerConfiguration = WorkerConfiguration(),
        onStderr: (@Sendable (String) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.onStderr = onStderr
    }

    deinit {
        if case let .running(session) = state {
            session.terminateImmediatelySync()
        }
        let error = ReaderError.workerTerminated(detail: "The reader backend was deallocated.")
        let lingering = pendingRequests
        pendingRequests.removeAll(keepingCapacity: false)
        for pending in lingering.values {
            pending.resolveImmediatelyWithError(error)
        }
        let draining = drainingRequests
        drainingRequests.removeAll(keepingCapacity: false)
        for pending in draining.values {
            pending.resolveImmediatelyWithError(error)
        }
        outstandingSynthesisIDs.removeAll(keepingCapacity: false)
        reservedSynthesisPermits = 0
        let waiters = synthesisWaiters
        synthesisWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.slot.resolve(.failure(error))
        }
    }

    /// Whether a healthy worker subprocess session is currently active.
    public var isRunning: Bool {
        if case .running = state {
            return true
        }
        return false
    }

    /// Rolling tail of stderr captured from the active (or most recently terminated) worker session.
    public var recentStderr: String {
        if case let .running(session) = state {
            return session.stderrDrainer.recentText()
        }
        return lastStderrTail
    }

    /// Stops any active session cleanly and starts a fresh worker subprocess.
    public func restart() async throws {
        await stop()
        try await start()
    }

    // MARK: - WorkerLifecycleServicing

    public func start() async throws {
        while true {
            switch state {
            case let .stopping(token, stopTask):
                await stopTask.value
                if case let .stopping(currentToken, _) = state, currentToken == token {
                    state = .stopped
                }
            case let .failed(token, detail, cleanupTask?):
                await cleanupTask.value
                if case let .failed(currentToken, _, _) = state, currentToken == token {
                    state = .failed(token, detail, nil)
                }
            case .running:
                return
            case .stopped, .failed(_, _, nil):
                break
            }
            if case .stopped = state {
                break
            }
            if case .failed(_, _, nil) = state {
                break
            }
        }

        do {
            let launch = try BackendLocator.resolveLaunch(configuration: configuration)
            nextSessionID &+= 1
            if nextSessionID == 0 {
                nextSessionID = 1
            }
            let session = try WorkerSession(
                sessionID: nextSessionID,
                launch: launch,
                configuration: configuration,
                onStderr: onStderr,
                owner: self
            )
            resetSynthesisTracking(failingWaitersWith: nil)
            lastStderrTail = ""
            state = .running(session)
        } catch {
            let detail = error.errorDescription ?? "Could not start the reader backend. Run ./setup.sh first."
            state = .failed(allocateLifecycleToken(), detail, nil)
            throw error
        }
    }

    public func initialize() async throws -> InitResult {
        try await sendRequest(
            operation: .initialize,
            args: EmptyOperationResult()
        )
    }

    public func stop() async {
        switch state {
        case .stopped:
            return
        case let .failed(_, _, cleanupTask):
            failAllPending(with: .workerTerminated(detail: "The reader backend was stopped."))
            if let cleanupTask {
                let token = allocateLifecycleToken()
                state = .stopping(token, cleanupTask)
                await cleanupTask.value
                if case let .stopping(currentToken, _) = state, currentToken == token {
                    state = .stopped
                }
            } else {
                state = .stopped
            }
            return
        case let .stopping(token, existingTask):
            await existingTask.value
            if case let .stopping(currentToken, _) = state, currentToken == token {
                state = .stopped
            }
            return
        case let .running(session):
            lastStderrTail = session.stderrDrainer.recentText()
            failAllPending(with: .workerTerminated(detail: "The reader backend was stopped."))

            let token = allocateLifecycleToken()
            let stopTask = Task {
                await session.shutdownGracefullyThenForce()
            }
            state = .stopping(token, stopTask)
            await stopTask.value

            if case let .stopping(currentToken, _) = state, currentToken == token {
                lastStderrTail = session.stderrDrainer.recentText()
                state = .stopped
            }
        }
    }

    // MARK: - DocumentServicing

    public func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        guard !request.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidDocumentPath(request.path)
        }
        return try await sendRequest(
            operation: .open,
            args: request
        )
    }

    public func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        try await sendRequest(
            operation: .search,
            args: request,
            expectedDocumentID: request.document
        )
    }

    public func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        try await sendRequest(
            operation: .render,
            args: request,
            expectedDocumentID: request.document
        )
    }

    public func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        try await sendRequest(
            operation: .ocr,
            args: request,
            expectedDocumentID: request.document
        )
    }

    public func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        try await sendRequest(
            operation: .chunkSelection,
            args: request
        )
    }

    // MARK: - LibraryServicing

    public func updatePreferences(_ patch: PreferencesPatch) async throws {
        let _: EmptyOperationResult = try await sendRequest(
            operation: .preferences,
            args: patch
        )
    }

    public func updatePosition(_ request: UpdatePositionRequest) async throws {
        let _: EmptyOperationResult = try await sendRequest(
            operation: .position,
            args: request
        )
    }

    public func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        try await sendRequest(
            operation: .removeRecent,
            args: request
        )
    }

    public func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        try await sendRequest(
            operation: .bookmark,
            args: request,
            expectedDocumentID: request.document
        )
    }

    public func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        try await sendRequest(
            operation: .removeBookmark,
            args: request,
            expectedDocumentID: request.document
        )
    }

    // MARK: - SpeechServicing

    public func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        if Task.isCancelled {
            throw ReaderError.cancelled
        }

        let acquiredSessionID = try await acquireSynthesisPermit()

        if Task.isCancelled {
            releaseReservedSynthesisPermit(sessionID: acquiredSessionID)
            throw ReaderError.cancelled
        }
        guard let session = activeSession(matching: acquiredSessionID) else {
            throw sessionChangedError()
        }

        let requestID = allocateRequestID()
        let frameData: Data
        do {
            frameData = try WorkerErrorMapper.encodeRequestLine(
                id: requestID,
                operation: .synthesize,
                args: request
            )
        } catch {
            releaseReservedSynthesisPermit(sessionID: acquiredSessionID)
            throw error
        }

        reservedSynthesisPermits = max(0, reservedSynthesisPermits - 1)
        outstandingSynthesisIDs.insert(requestID)

        return try await dispatchEncodedRequest(
            session: session,
            requestID: requestID,
            operation: .synthesize,
            frameData: frameData
        )
    }

    // MARK: - ModelManagementServicing

    public func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        let validated = try request.validated()
        return try await sendRequest(
            operation: .listSpeechModels,
            args: validated
        )
    }

    public func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        let validated = try request.validated()
        return try await sendRequest(
            operation: .configureSpeech,
            args: validated,
            onModelProgress: onProgress
        )
    }

    // MARK: - AudioExportServicing

    public func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        let validated = try request.validated()
        return try await sendRequest(
            operation: .export,
            args: validated,
            onExportProgress: onProgress
        )
    }

    // MARK: - Request Brokerage

    private func sendRequest<Args: Encodable, Payload: Decodable & Sendable>(
        operation: WorkerOperation,
        args: Args,
        expectedDocumentID: DocumentID? = nil,
        onExportProgress: (@Sendable (ExportProgress) -> Void)? = nil,
        onModelProgress: (@Sendable (ModelConfigurationProgress) -> Void)? = nil
    ) async throws -> Payload {
        if Task.isCancelled {
            throw ReaderError.cancelled
        }

        let session = try requireActiveSession()
        let requestID = allocateRequestID()
        let frameData = try WorkerErrorMapper.encodeRequestLine(
            id: requestID,
            operation: operation,
            args: args
        )

        return try await dispatchEncodedRequest(
            session: session,
            requestID: requestID,
            operation: operation,
            frameData: frameData,
            expectedDocumentID: expectedDocumentID,
            onExportProgress: onExportProgress,
            onModelProgress: onModelProgress
        )
    }

    private func dispatchEncodedRequest<Payload: Decodable & Sendable>(
        session: WorkerSession,
        requestID: Int,
        operation: WorkerOperation,
        frameData: Data,
        expectedDocumentID: DocumentID? = nil,
        onExportProgress: (@Sendable (ExportProgress) -> Void)? = nil,
        onModelProgress: (@Sendable (ModelConfigurationProgress) -> Void)? = nil
    ) async throws -> Payload {
        let slot = RequestSlot<Payload>()
        let pending = PendingRequest.make(
            id: requestID,
            operation: operation,
            expectedDocumentID: expectedDocumentID,
            slot: slot,
            onExportProgress: onExportProgress,
            onModelProgress: onModelProgress
        )
        pendingRequests[requestID] = pending
        session.writer.enqueue(frameData)

        let sessionID = session.sessionID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                slot.arm(continuation)
            }
        } onCancel: {
            pending.resolveImmediatelyWithError(.cancelled)
            Task { [weak self] in
                await self?.discardPendingRequest(sessionID: sessionID, id: requestID)
            }
        }
    }

    private func acquireSynthesisPermit() async throws -> UInt64 {
        if Task.isCancelled {
            throw ReaderError.cancelled
        }
        let session = try requireActiveSession()
        let sessionID = session.sessionID

        synthesisWaiters.removeAll { $0.slot.isFinished }
        if synthesisWaiters.isEmpty,
           (outstandingSynthesisIDs.count + reservedSynthesisPermits) < Self.maxOutstandingSyntheses
        {
            reservedSynthesisPermits += 1
            return sessionID
        }

        let waiterID = UUID()
        let waiterSlot = RequestSlot<UInt64>()
        synthesisWaiters.append(
            SynthesisWaiter(id: waiterID, sessionID: sessionID, slot: waiterSlot)
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiterSlot.arm(continuation)
            }
        } onCancel: {
            waiterSlot.resolve(.failure(ReaderError.cancelled))
            Task { [weak self] in
                await self?.removeCancelledSynthesisWaiter(id: waiterID)
            }
        }
    }

    private func removeCancelledSynthesisWaiter(id: UUID) {
        if let index = synthesisWaiters.firstIndex(where: { $0.id == id }) {
            synthesisWaiters.remove(at: index)
        }
    }

    private func releaseReservedSynthesisPermit(sessionID: UInt64) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        reservedSynthesisPermits = max(0, reservedSynthesisPermits - 1)
        drainSynthesisWaiters(sessionID: sessionID)
    }

    private func releaseSynthesisIfTracked(sessionID: UInt64, id: Int) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        if outstandingSynthesisIDs.remove(id) != nil {
            drainSynthesisWaiters(sessionID: sessionID)
        }
    }

    private func drainSynthesisWaiters(sessionID: UInt64) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        while (outstandingSynthesisIDs.count + reservedSynthesisPermits) < Self.maxOutstandingSyntheses,
              !synthesisWaiters.isEmpty
        {
            let waiter = synthesisWaiters.removeFirst()
            guard waiter.sessionID == sessionID else {
                waiter.slot.resolve(.failure(ReaderError.workerTerminated(detail: "The reader backend was restarted.")))
                continue
            }
            if waiter.slot.resolve(.success(sessionID)) {
                reservedSynthesisPermits += 1
            }
        }
    }

    private func resetSynthesisTracking(failingWaitersWith error: ReaderError?) {
        outstandingSynthesisIDs.removeAll(keepingCapacity: false)
        reservedSynthesisPermits = 0
        let waiters = synthesisWaiters
        synthesisWaiters.removeAll(keepingCapacity: false)
        if let error {
            for waiter in waiters {
                waiter.slot.resolve(.failure(error))
            }
        }
    }

    private func requireActiveSession() throws(ReaderError) -> WorkerSession {
        switch state {
        case let .running(session):
            return session
        case .stopped, .stopping:
            throw .workerNotReady
        case let .failed(_, detail, _):
            throw .workerTerminated(detail: detail)
        }
    }

    private func sessionChangedError() -> ReaderError {
        switch state {
        case let .failed(_, detail, _):
            return .workerTerminated(detail: detail)
        case .stopping, .stopped:
            return .workerTerminated(detail: "The reader backend was stopped.")
        case .running:
            return .workerTerminated(detail: "The reader backend was restarted.")
        }
    }

    private func allocateLifecycleToken() -> UInt64 {
        nextLifecycleToken &+= 1
        if nextLifecycleToken == 0 {
            nextLifecycleToken = 1
        }
        return nextLifecycleToken
    }

    private func allocateRequestID() -> Int {
        if nextRequestID == Int.max {
            nextRequestID = 1
        } else {
            nextRequestID += 1
        }
        return nextRequestID
    }

    private func discardPendingRequest(sessionID: UInt64, id: Int) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        pendingRequests.removeValue(forKey: id)
        drainingRequests.removeValue(forKey: id)
        // Intentionally keep `id` in `outstandingSynthesisIDs` when a synthesis caller cancels
        // after submission: Python continues synthesizing until it emits a terminal response
        // or the session fails/stops.
    }

    private func failAllPending(with error: ReaderError) {
        let entries = pendingRequests
        pendingRequests.removeAll(keepingCapacity: false)
        for pending in entries.values {
            pending.resolveImmediatelyWithError(error)
        }

        let draining = drainingRequests
        drainingRequests.removeAll(keepingCapacity: false)
        for pending in draining.values {
            pending.resolveImmediatelyWithError(error)
        }

        resetSynthesisTracking(failingWaitersWith: error)
    }

    // MARK: - Internal Diagnostics (for Testing)

    var pendingRequestCount: Int {
        pendingRequests.count
    }

    var outstandingSynthesisCount: Int {
        outstandingSynthesisIDs.count + reservedSynthesisPermits
    }

    var queuedSynthesisWaiterCount: Int {
        synthesisWaiters.reduce(into: 0) { count, waiter in
            if !waiter.slot.isFinished {
                count += 1
            }
        }
    }

    // MARK: - Session Event Handlers (Generation-Isolated)

    private func activeSession(matching sessionID: UInt64) -> WorkerSession? {
        guard case let .running(session) = state, session.sessionID == sessionID else {
            return nil
        }
        return session
    }

    func lookupRequestTarget(sessionID: UInt64, id: Int) -> RequestDispatchTarget {
        guard activeSession(matching: sessionID) != nil else {
            return .unknown
        }
        if let pending = pendingRequests[id] {
            return .pending(pending)
        }
        if outstandingSynthesisIDs.contains(id) {
            return .orphanedSynthesis
        }
        return .unknown
    }

    func completeOrphanedSynthesis(sessionID: UInt64, id: Int) {
        releaseSynthesisIfTracked(sessionID: sessionID, id: id)
    }

    func failOrphanedSynthesisProtocolViolation(sessionID: UInt64, id: Int, error: ReaderError) {
        guard let session = activeSession(matching: sessionID),
              outstandingSynthesisIDs.contains(id)
        else {
            return
        }
        // Terminal status of the submitted synthesis could not be established: fail the session
        // atomically without releasing the permit or admitting queued syntheses to this worker.
        terminateSessionAsFailed(session: session, error: error)
    }

    func completePendingRequest(
        sessionID: UInt64,
        id: Int,
        value: any Sendable,
        releaseSynthesisPermit: Bool = true
    ) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        if releaseSynthesisPermit {
            releaseSynthesisIfTracked(sessionID: sessionID, id: id)
        }
        guard let pending = pendingRequests.removeValue(forKey: id) else {
            return
        }
        drainingRequests[id] = pending
        let finishedSynchronously = pending.completeValue(value) { [weak self] in
            Task {
                await self?.finishDrainingRequest(sessionID: sessionID, id: id)
            }
        }
        if finishedSynchronously {
            drainingRequests.removeValue(forKey: id)
        }
    }

    func failPendingRequest(
        sessionID: UInt64,
        id: Int,
        error: ReaderError,
        isUnambiguousTerminal: Bool,
        releaseSynthesisPermit: Bool = true
    ) {
        guard let session = activeSession(matching: sessionID) else {
            return
        }
        let isTrackedSynthesis = outstandingSynthesisIDs.contains(id)
            || pendingRequests[id]?.operation == .synthesize
        if isTrackedSynthesis {
            guard isUnambiguousTerminal else {
                // Terminal status of the submitted synthesis could not be established: fail the
                // session atomically before any queued synthesis can be admitted to this worker.
                terminateSessionAsFailed(session: session, error: error)
                return
            }
            if releaseSynthesisPermit {
                releaseSynthesisIfTracked(sessionID: sessionID, id: id)
            }
        }
        guard let pending = pendingRequests.removeValue(forKey: id) else {
            return
        }
        drainingRequests[id] = pending
        let finishedSynchronously = pending.completeError(error) { [weak self] in
            Task {
                await self?.finishDrainingRequest(sessionID: sessionID, id: id)
            }
        }
        if finishedSynchronously {
            drainingRequests.removeValue(forKey: id)
        }
    }

    private func finishDrainingRequest(sessionID: UInt64, id: Int) {
        guard activeSession(matching: sessionID) != nil else {
            return
        }
        drainingRequests.removeValue(forKey: id)
    }

    func handleProcessTerminated(sessionID: UInt64, status: ProcessExitStatus) {
        guard let session = activeSession(matching: sessionID) else {
            return
        }
        // Stop writing to a dead subprocess and bound stdout EOF wait in case a grandchild inherited stdout.
        session.writer.abortAndClose()
        session.scheduleEOFWatchdog()
    }

    func handleWriteError(sessionID: UInt64, detail: String) {
        guard let session = activeSession(matching: sessionID) else {
            return
        }
        terminateSessionAsFailed(
            session: session,
            error: .workerTerminated(detail: formatFailureDetail(base: detail, session: session, exitStatus: session.exitWaiter.currentStatus))
        )
    }

    func handleProtocolViolation(sessionID: UInt64, detail: String) {
        guard let session = activeSession(matching: sessionID) else {
            return
        }
        terminateSessionAsFailed(
            session: session,
            error: .malformedPayload(detail: detail)
        )
    }

    func handleStdoutEOF(sessionID: UInt64, readErrorCode: Int32?) async {
        guard let session = activeSession(matching: sessionID) else {
            return
        }
        session.cancelEOFWatchdog()

        var exitStatus = session.exitWaiter.currentStatus
        if exitStatus == nil {
            exitStatus = await session.exitWaiter.wait(timeout: .milliseconds(75))
        }
        // Allow the independent stderr pipe drainer a brief bounded window to flush final crash diagnostics.
        await session.stderrDrainer.waitForEOF(timeout: .milliseconds(50))

        // Re-check session identity after suspension (restart / stop isolation).
        guard activeSession(matching: sessionID) != nil else {
            return
        }

        var base = "The reader backend exited. Restart the reader to reconnect."
        if let readErrorCode {
            let reason = String(cString: Darwin.strerror(readErrorCode))
            base = "The reader backend stdout stream failed (\(reason), errno \(readErrorCode))."
        }
        let detail = formatFailureDetail(base: base, session: session, exitStatus: exitStatus)
        terminateSessionAsFailed(
            session: session,
            error: .workerTerminated(detail: detail)
        )
    }

    private func terminateSessionAsFailed(session: WorkerSession, error: ReaderError) {
        let detail = error.errorDescription ?? "The reader backend exited. Restart the reader to reconnect."
        lastStderrTail = session.stderrDrainer.recentText()
        session.writer.abortAndClose()
        let token = allocateLifecycleToken()
        let cleanupTask = Task.detached(priority: .utility) {
            await session.shutdownGracefullyThenForce()
        }
        state = .failed(token, detail, cleanupTask)
        failAllPending(with: error)
    }

    private func formatFailureDetail(
        base: String,
        session: WorkerSession,
        exitStatus: ProcessExitStatus?
    ) -> String {
        var components: [String] = [base]
        if let exitStatus {
            components.append("(\(exitStatus.summary))")
        }
        let stderr = session.stderrDrainer.recentText()
        if !stderr.isEmpty {
            let lastLines = stderr
                .split(whereSeparator: \.isNewline)
                .suffix(4)
                .joined(separator: " | ")
            if !lastLines.isEmpty {
                components.append("stderr: \(lastLines)")
            }
        }
        return components.joined(separator: " ")
    }
}
