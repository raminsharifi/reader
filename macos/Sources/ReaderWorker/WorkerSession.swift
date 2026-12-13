import Darwin
import Foundation
import os
import ReaderCore

struct ProcessExitStatus: Hashable, Sendable {
    let terminationStatus: Int32
    let reason: Process.TerminationReason

    var summary: String {
        switch reason {
        case .exit:
            return "exit status \(terminationStatus)"
        case .uncaughtSignal:
            return "signal \(terminationStatus)"
        @unknown default:
            return "status \(terminationStatus)"
        }
    }
}

/// Async, non-blocking waiter for `Process` termination backed by `terminationHandler`.
final class ProcessExitWaiter: Sendable {
    private final class WaiterSlot: Sendable {
        private enum SlotState {
            case pending
            case armed(CheckedContinuation<ProcessExitStatus?, Never>)
            case resolvedBeforeArmed(ProcessExitStatus?)
            case finished
        }

        let id = UUID()
        private let state = OSAllocatedUnfairLock<SlotState>(initialState: .pending)

        @discardableResult
        func arm(_ continuation: CheckedContinuation<ProcessExitStatus?, Never>) -> Bool {
            let immediate: ProcessExitStatus?? = state.withLock { current in
                switch current {
                case .pending:
                    current = .armed(continuation)
                    return nil
                case let .resolvedBeforeArmed(status):
                    current = .finished
                    return .some(status)
                case .armed, .finished:
                    return nil
                }
            }
            if let immediate {
                continuation.resume(returning: immediate)
                return false
            }
            return true
        }

        @discardableResult
        func resolve(_ status: ProcessExitStatus?) -> Bool {
            enum Action {
                case resume(CheckedContinuation<ProcessExitStatus?, Never>)
                case stored
                case ignored
            }

            let action: Action = state.withLock { current in
                switch current {
                case .pending:
                    current = .resolvedBeforeArmed(status)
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
                continuation.resume(returning: status)
                return true
            case .stored:
                return true
            case .ignored:
                return false
            }
        }
    }

    private struct TimeoutTaskState {
        var task: Task<Void, Never>?
        var finished = false
    }

    private enum State {
        case running([UUID: WaiterSlot])
        case exited(ProcessExitStatus)
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .running([:]))

    var currentStatus: ProcessExitStatus? {
        state.withLock { current in
            if case let .exited(status) = current {
                return status
            }
            return nil
        }
    }

    func markExited(_ status: ProcessExitStatus) {
        let waiters: [WaiterSlot] = state.withLock { current in
            switch current {
            case let .running(pending):
                current = .exited(status)
                return Array(pending.values)
            case .exited:
                return []
            }
        }
        for slot in waiters {
            _ = slot.resolve(status)
        }
    }

    func wait(timeout: Duration) async -> ProcessExitStatus? {
        if let alreadyExited = currentStatus {
            return alreadyExited
        }
        if timeout <= .zero || Task.isCancelled {
            return currentStatus
        }

        let slot = WaiterSlot()
        let timeoutTaskBox = OSAllocatedUnfairLock<TimeoutTaskState>(initialState: TimeoutTaskState())
        defer {
            let taskToCancel: Task<Void, Never>? = timeoutTaskBox.withLock { box in
                box.finished = true
                let task = box.task
                box.task = nil
                return task
            }
            taskToCancel?.cancel()
            removeWaiter(id: slot.id)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Atomically register the waiter slot before arming or scheduling timeout expiration.
                let alreadyExited: ProcessExitStatus? = state.withLock { current in
                    switch current {
                    case let .exited(status):
                        return status
                    case var .running(pending):
                        pending[slot.id] = slot
                        current = .running(pending)
                        return nil
                    }
                }

                if let alreadyExited {
                    _ = slot.resolve(alreadyExited)
                    slot.arm(continuation)
                    return
                }

                if Task.isCancelled {
                    removeWaiter(id: slot.id)
                    _ = slot.resolve(nil)
                    slot.arm(continuation)
                    return
                }

                // Arm continuation before scheduling timeoutTask so expiration can never outrun registration.
                guard slot.arm(continuation) else {
                    removeWaiter(id: slot.id)
                    return
                }

                let timeoutTask = Task.detached(priority: .utility) { [weak self, slot] in
                    try? await Task.sleep(for: timeout)
                    self?.removeWaiter(id: slot.id)
                    _ = slot.resolve(nil)
                }

                let alreadyFinished: Bool = timeoutTaskBox.withLock { box in
                    if box.finished {
                        return true
                    }
                    box.task = timeoutTask
                    return false
                }
                if alreadyFinished {
                    timeoutTask.cancel()
                }
            }
        } onCancel: { [weak self, slot] in
            self?.removeWaiter(id: slot.id)
            _ = slot.resolve(nil)
        }
    }

    private func removeWaiter(id: UUID) {
        state.withLock { current in
            guard case var .running(pending) = current else {
                return
            }
            pending.removeValue(forKey: id)
            current = .running(pending)
        }
    }
}

struct StdoutBackpressureThresholds: Sendable {
    static let `default` = StdoutBackpressureThresholds(
        highWaterEvents: 128,
        lowWaterEvents: 64,
        highWaterBytes: 8 * 1024 * 1024,
        lowWaterBytes: 4 * 1024 * 1024
    )

    let highWaterEvents: Int
    let lowWaterEvents: Int
    let highWaterBytes: Int
    let lowWaterBytes: Int
}

/// Bounds queued stdout NDJSON frames in memory by pausing/resuming `PipeStreamReader`
/// against high/low water marks so kernel pipe backpressure throttles runaway writers
/// without ever dropping protocol frames.
final class StdoutBackpressureController: Sendable {
    private struct State {
        var bufferedEvents = 0
        var bufferedBytes = 0
        var isPaused = false
    }

    private let thresholds: StdoutBackpressureThresholds
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(thresholds: StdoutBackpressureThresholds = .default) {
        self.thresholds = thresholds
    }

    func willYield(eventCount: Int, byteCount: Int) -> Bool {
        guard eventCount > 0 else { return true }
        return state.withLock { current in
            current.bufferedEvents += eventCount
            current.bufferedBytes += byteCount
            if !current.isPaused
                && (current.bufferedEvents >= thresholds.highWaterEvents
                    || current.bufferedBytes >= thresholds.highWaterBytes)
            {
                current.isPaused = true
                return false
            }
            return !current.isPaused
        }
    }

    func didConsume(byteCount: Int) -> Bool {
        state.withLock { current in
            current.bufferedEvents = max(0, current.bufferedEvents - 1)
            current.bufferedBytes = max(0, current.bufferedBytes - byteCount)
            if current.isPaused
                && current.bufferedEvents <= thresholds.lowWaterEvents
                && current.bufferedBytes <= thresholds.lowWaterBytes
            {
                current.isPaused = false
                return true
            }
            return false
        }
    }
}

/// Exclusive-queue wrapper around `NDJSONFramer` so the stdout `PipeStreamReader`
/// serial queue can frame lines incrementally without extra locks.
final class SerialNDJSONFramerBox: @unchecked Sendable {
    private var framer = NDJSONFramer()

    func append(_ bytes: UnsafeBufferPointer<UInt8>) -> [Data] {
        framer.append(bytes)
    }

    func finish() -> Data? {
        framer.finish()
    }
}

/// Exclusive-queue wrapper around `WorkerStreamFramer` so the stdout `PipeStreamReader`
/// serial queue can frame interleaved NDJSON lines and `\0PHB` binary payloads without extra locks.
final class SerialWorkerStreamFramerBox: @unchecked Sendable {
    private var framer = WorkerStreamFramer()

    func append(_ bytes: UnsafeBufferPointer<UInt8>) -> [WorkerStdoutFrame] {
        framer.append(bytes)
    }

    func finish() -> WorkerStreamTrailingEOF {
        framer.finish()
    }
}

enum StdoutStreamEvent: Sendable {
    case frame(WorkerStdoutFrame)
    case trailingFragment(Data)
    case truncatedBinaryEOF(Int)
    case readError(Int32)
}

/// Owns all OS resources for a single launched worker subprocess generation.
final class WorkerSession: @unchecked Sendable {
    let sessionID: UInt64
    let launch: ResolvedWorkerLaunch
    let process: Process
    let writer: NonBlockingPipeWriter
    let stdoutReader: PipeStreamReader
    let stderrDrainer: StderrDrainer
    let exitWaiter = ProcessExitWaiter()

    private let gracefulShutdownTimeout: Duration
    private let terminateEscalationTimeout: Duration
    private let stateLock = OSAllocatedUnfairLock<InternalState>(initialState: InternalState())

    private struct InternalState {
        var consumerTask: Task<Void, Never>?
        var eofWatchdogTask: Task<Void, Never>?
        var didShutdown = false
    }

    init(
        sessionID: UInt64,
        launch: ResolvedWorkerLaunch,
        configuration: WorkerConfiguration,
        onStderr: (@Sendable (String) -> Void)?,
        owner: ReaderWorker,
        backpressureThresholds: StdoutBackpressureThresholds = .default
    ) throws(ReaderError) {
        self.sessionID = sessionID
        self.launch = launch
        self.gracefulShutdownTimeout = configuration.gracefulShutdownTimeout
        self.terminateEscalationTimeout = configuration.terminateEscalationTimeout

        let process = Process()
        process.executableURL = launch.pythonExecutable
        process.arguments = launch.arguments
        process.currentDirectoryURL = launch.backendDirectory
        process.environment = launch.environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        self.process = process

        let (stdoutStream, stdoutContinuation) = AsyncStream<StdoutStreamEvent>.makeStream()
        let framerBox = SerialWorkerStreamFramerBox()
        let backpressure = StdoutBackpressureController(thresholds: backpressureThresholds)

        let constructedWriter: NonBlockingPipeWriter
        let constructedStdoutReader: PipeStreamReader
        let constructedStderrDrainer: StderrDrainer
        do throws(ReaderError) {
            constructedWriter = try NonBlockingPipeWriter(
                fileHandle: stdinPipe.fileHandleForWriting,
                label: "phonon.reader.worker.stdin.\(sessionID)",
                onError: { [weak owner] message in
                    Task {
                        await owner?.handleWriteError(sessionID: sessionID, detail: message)
                    }
                }
            )
            do throws(ReaderError) {
                constructedStdoutReader = try PipeStreamReader(
                    fileHandle: stdoutPipe.fileHandleForReading,
                    label: "phonon.reader.worker.stdout.\(sessionID)",
                    onChunk: { bytes in
                        let frames = framerBox.append(bytes)
                        guard !frames.isEmpty else { return true }
                        let totalBytes = frames.reduce(0) { $0 + $1.accountedByteCount }
                        let shouldContinue = backpressure.willYield(
                            eventCount: frames.count,
                            byteCount: totalBytes
                        )
                        for frame in frames {
                            stdoutContinuation.yield(.frame(frame))
                        }
                        return shouldContinue
                    },
                    onEOF: { errorCode in
                        switch framerBox.finish() {
                        case .none:
                            break
                        case let .ndjsonFragment(trailing):
                            stdoutContinuation.yield(.trailingFragment(trailing))
                        case let .truncatedBinaryFrame(byteCount):
                            stdoutContinuation.yield(.truncatedBinaryEOF(byteCount))
                        }
                        if let errorCode {
                            stdoutContinuation.yield(.readError(errorCode))
                        }
                        stdoutContinuation.finish()
                    }
                )
            } catch {
                constructedWriter.abortAndClose()
                stdoutContinuation.finish()
                throw error
            }
            do throws(ReaderError) {
                constructedStderrDrainer = try StderrDrainer(
                    fileHandle: stderrPipe.fileHandleForReading,
                    label: "phonon.reader.worker.stderr.\(sessionID)",
                    maxRetainedBytes: configuration.maxRetainedStderrBytes,
                    onStderr: onStderr
                )
            } catch {
                constructedWriter.abortAndClose()
                constructedStdoutReader.cancel()
                stdoutContinuation.finish()
                throw error
            }
        } catch {
            throw error
        }

        self.writer = constructedWriter
        self.stdoutReader = constructedStdoutReader
        self.stderrDrainer = constructedStderrDrainer

        let exitWaiter = self.exitWaiter
        process.terminationHandler = { [weak owner] terminatedProcess in
            let status = ProcessExitStatus(
                terminationStatus: terminatedProcess.terminationStatus,
                reason: terminatedProcess.terminationReason
            )
            exitWaiter.markExited(status)
            Task {
                await owner?.handleProcessTerminated(sessionID: sessionID, status: status)
            }
        }

        do {
            try process.run()
        } catch {
            // Release all pipes cleanly on launch failure.
            process.terminationHandler = nil
            self.writer.abortAndClose()
            self.stdoutReader.cancel()
            self.stderrDrainer.cancel()
            stdoutContinuation.finish()
            throw .workerTerminated(
                detail: "Could not start the reader backend. Run ./setup.sh first. (\(error.localizedDescription))"
            )
        }

        // Start off-main stdout consumer BEFORE starting pipe readers so zero frames are missed.
        let stdoutReaderRef = self.stdoutReader
        let consumer = Task.detached(priority: .userInitiated) { [weak owner] in
            var readErrorCode: Int32?
            for await event in stdoutStream {
                if case let .frame(frame) = event {
                    if backpressure.didConsume(byteCount: frame.accountedByteCount) {
                        stdoutReaderRef.resumeReading()
                    }
                }
                if Task.isCancelled {
                    return
                }
                guard let owner else { return }

                switch event {
                case let .frame(frame):
                    switch frame {
                    case let .ndjsonLine(lineData):
                        await Self.processCompleteLine(
                            lineData,
                            sessionID: sessionID,
                            owner: owner
                        )
                    case let .binaryFrame(requestID, kind, payload):
                        await Self.processBinaryFrame(
                            id: requestID,
                            kind: kind,
                            payload: payload,
                            sessionID: sessionID,
                            owner: owner
                        )
                    case let .protocolViolation(detail):
                        await owner.handleProtocolViolation(
                            sessionID: sessionID,
                            detail: detail
                        )
                    }
                case let .trailingFragment(fragmentData):
                    await Self.processTrailingFragment(
                        fragmentData,
                        sessionID: sessionID,
                        owner: owner
                    )
                case .truncatedBinaryEOF:
                    // Ignore incomplete mid-crash binary frames at EOF so `handleStdoutEOF`
                    // surfaces `ReaderError.workerTerminated` identically to truncated NDJSON.
                    break
                case let .readError(code):
                    readErrorCode = code
                }
            }
            if !Task.isCancelled {
                await owner?.handleStdoutEOF(sessionID: sessionID, readErrorCode: readErrorCode)
            }
        }

        stateLock.withLock { state in
            state.consumerTask = consumer
        }

        self.stderrDrainer.start()
        self.stdoutReader.start()
    }

    func scheduleEOFWatchdog(after delay: Duration = .milliseconds(250)) {
        let watchdog = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.stdoutReader.cancel()
        }
        let previous: Task<Void, Never>? = stateLock.withLock { state in
            guard !state.didShutdown else {
                watchdog.cancel()
                return nil
            }
            let old = state.eofWatchdogTask
            state.eofWatchdogTask = watchdog
            return old
        }
        previous?.cancel()
    }

    func cancelEOFWatchdog() {
        let task: Task<Void, Never>? = stateLock.withLock { state in
            let current = state.eofWatchdogTask
            state.eofWatchdogTask = nil
            return current
        }
        task?.cancel()
    }

    /// Bounded graceful shutdown (close stdin -> wait -> SIGTERM -> wait -> SIGKILL) and full cleanup.
    func shutdownGracefullyThenForce() async {
        let alreadyShutDown: Bool = stateLock.withLock { state in
            if state.didShutdown {
                return true
            }
            state.didShutdown = true
            state.eofWatchdogTask?.cancel()
            state.eofWatchdogTask = nil
            return false
        }
        guard !alreadyShutDown else { return }

        // Step 1: Close stdin so `for line in sys.stdin:` in worker.py exits cleanly.
        writer.abortAndClose()

        if exitWaiter.currentStatus == nil, process.isRunning {
            // Wait bounded graceful window for clean EOF exit.
            let exitedGracefully = await exitWaiter.wait(timeout: gracefulShutdownTimeout) != nil

            // Step 2: Escalate to SIGTERM.
            if !exitedGracefully, exitWaiter.currentStatus == nil, process.isRunning {
                process.terminate()
                let exitedAfterTerm = await exitWaiter.wait(timeout: terminateEscalationTimeout) != nil

                // Step 3: Escalate to SIGKILL.
                if !exitedAfterTerm, exitWaiter.currentStatus == nil, process.isRunning {
                    let pid = process.processIdentifier
                    if pid > 0 {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                    _ = await exitWaiter.wait(timeout: .milliseconds(500))
                }
            }
        }

        // Step 4: Tear down pipe readers and consumer task cleanly.
        stdoutReader.cancel()
        stderrDrainer.cancel()

        let consumer: Task<Void, Never>? = stateLock.withLock { state in
            let current = state.consumerTask
            state.consumerTask = nil
            return current
        }
        consumer?.cancel()
        _ = await consumer?.value
    }

    /// Best-effort synchronous cleanup invoked only from `ReaderWorker.deinit`.
    func terminateImmediatelySync() {
        let consumer: Task<Void, Never>? = stateLock.withLock { state in
            state.didShutdown = true
            state.eofWatchdogTask?.cancel()
            state.eofWatchdogTask = nil
            let current = state.consumerTask
            state.consumerTask = nil
            return current
        }
        consumer?.cancel()
        writer.abortAndClose()
        stdoutReader.cancel()
        stderrDrainer.cancel()
        if exitWaiter.currentStatus == nil, process.isRunning {
            process.terminate()
        }
    }

    private static func processCompleteLine(
        _ lineData: Data,
        sessionID: UInt64,
        owner: ReaderWorker
    ) async {
        let validatedEnvelope: ValidatedEnvelopeIdentity
        switch JSONEnvelopeValidator.validate(lineData) {
        case let .valid(envelope):
            validatedEnvelope = envelope
        case let .invalid(failure):
            await owner.handleProtocolViolation(
                sessionID: sessionID,
                detail: failure.frameDetail(for: lineData)
            )
            return
        }

        let requestID = validatedEnvelope.id
        switch await owner.lookupRequestTarget(sessionID: sessionID, id: requestID) {
        case .unknown:
            return
        case .orphanedSynthesis:
            // Require an identifiable, unambiguous terminal result or error before releasing the
            // submitted synthesis permit; fail the session atomically if terminal status cannot be established.
            if let violation = WorkerErrorMapper.validateOrphanedSynthesisTerminal(
                lineData,
                expectedID: requestID,
                prevalidatedEnvelope: validatedEnvelope
            ) {
                await owner.failOrphanedSynthesisProtocolViolation(
                    sessionID: sessionID,
                    id: requestID,
                    error: violation
                )
            } else {
                await owner.completeOrphanedSynthesis(sessionID: sessionID, id: requestID)
            }
            return
        case let .pending(pending):
            // Decode completely off-main and outside actor isolation.
            let decoded = pending.decode(lineData, validatedEnvelope)

            switch decoded {
            case let .exportProgress(progress):
                pending.deliverExportProgress(progress)
            case let .modelProgress(progress):
                pending.deliverModelProgress(progress)
            case let .result(value):
                await owner.completePendingRequest(sessionID: sessionID, id: requestID, value: value)
            case let .terminalFailure(error):
                await owner.failPendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    error: error,
                    isUnambiguousTerminal: true
                )
            case let .nonTerminalMalformed(error):
                await owner.failPendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    error: error,
                    isUnambiguousTerminal: false
                )
            }
        }
    }

    private static func processBinaryFrame(
        id requestID: Int,
        kind: WorkerBinaryFrameKind,
        payload: Data,
        sessionID: UInt64,
        owner: ReaderWorker
    ) async {
        switch await owner.lookupRequestTarget(sessionID: sessionID, id: requestID) {
        case .unknown:
            return
        case .orphanedSynthesis:
            if kind == .synthesizeWAV {
                await owner.completeOrphanedSynthesis(sessionID: sessionID, id: requestID)
            } else {
                await owner.failOrphanedSynthesisProtocolViolation(
                    sessionID: sessionID,
                    id: requestID,
                    error: .malformedPayload(
                        detail: "Worker binary reply kind '\(kind.wireLabel)' did not match cancelled 'synthesize' (id \(requestID))."
                    )
                )
            }
            return
        case let .pending(pending):
            let decoded = WorkerErrorMapper.decodeBinaryFrame(
                id: requestID,
                kind: kind,
                payload: payload,
                operation: pending.operation
            )
            switch decoded {
            case let .result(value):
                await owner.completePendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    value: value
                )
            case let .terminalFailure(error):
                await owner.failPendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    error: error,
                    isUnambiguousTerminal: true
                )
            case let .nonTerminalMalformed(error):
                await owner.failPendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    error: error,
                    isUnambiguousTerminal: false
                )
            case let .exportProgress(progress):
                pending.deliverExportProgress(progress)
            case let .modelProgress(progress):
                pending.deliverModelProgress(progress)
            }
        }
    }

    private static func processTrailingFragment(
        _ fragmentData: Data,
        sessionID: UInt64,
        owner: ReaderWorker
    ) async {
        guard case let .valid(validatedEnvelope) = JSONEnvelopeValidator.validate(fragmentData) else {
            return
        }
        let requestID = validatedEnvelope.id

        switch await owner.lookupRequestTarget(sessionID: sessionID, id: requestID) {
        case .unknown:
            return
        case .orphanedSynthesis:
            // Stdout has already reached EOF; never release permits to admit queued syntheses onto a dead worker.
            return
        case let .pending(pending):
            let decoded = pending.decode(fragmentData, validatedEnvelope)
            switch decoded {
            case let .result(value):
                await owner.completePendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    value: value,
                    releaseSynthesisPermit: false
                )
            case let .terminalFailure(error):
                await owner.failPendingRequest(
                    sessionID: sessionID,
                    id: requestID,
                    error: error,
                    isUnambiguousTerminal: true,
                    releaseSynthesisPermit: false
                )
            case .nonTerminalMalformed, .exportProgress, .modelProgress:
                // If trailing EOF bytes failed to decode (truncated mid-line on crash),
                // let the immediately following EOF report `workerTerminated`.
                return
            }
        }
    }
}
