import Darwin
import Dispatch
import Foundation
import os
import ReaderCore

/// Configures a pipe file descriptor for non-blocking I/O and suppresses `SIGPIPE` on macOS.
enum PipeDescriptorConfiguration {
    static func configureNonBlocking(fileDescriptor: Int32, disableSIGPIPE: Bool) throws(ReaderError) {
        if disableSIGPIPE {
            if Darwin.fcntl(fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
                let code = errno
                let reason = String(cString: Darwin.strerror(code))
                throw .workerTerminated(
                    detail: "Failed to disable SIGPIPE on pipe descriptor \(fileDescriptor): \(reason) (errno \(code))."
                )
            }
        }
        let flags = Darwin.fcntl(fileDescriptor, F_GETFL)
        guard flags >= 0 else {
            let code = errno
            let reason = String(cString: Darwin.strerror(code))
            throw .workerTerminated(
                detail: "Failed to read flags for pipe descriptor \(fileDescriptor): \(reason) (errno \(code))."
            )
        }
        if (flags & O_NONBLOCK) == 0 {
            if Darwin.fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) == -1 {
                let code = errno
                let reason = String(cString: Darwin.strerror(code))
                throw .workerTerminated(
                    detail: "Failed to configure O_NONBLOCK on pipe descriptor \(fileDescriptor): \(reason) (errno \(code))."
                )
            }
        }
    }
}

/// Serialized, non-blocking FIFO pipe writer backed by `DispatchSourceWrite`.
///
/// Guarantees ordered writes across concurrent callers, never blocks Swift's cooperative thread pool,
/// prevents `SIGPIPE` process termination, and closes the underlying `FileHandle` at most once.
final class NonBlockingPipeWriter: @unchecked Sendable {
    private let fileHandle: FileHandle
    private let fileDescriptor: Int32
    private let queue: DispatchQueue
    private let source: any DispatchSourceWrite
    private let onError: @Sendable (String) -> Void

    // State below is exclusively accessed on `queue`.
    private var pendingChunks: [Data] = []
    private var headChunkIndex = 0
    private var headByteOffset = 0
    private var isSourceResumed = false
    private var closeWhenDrained = false
    private var isClosed = false

    init(
        fileHandle: FileHandle,
        label: String,
        onError: @escaping @Sendable (String) -> Void
    ) throws(ReaderError) {
        self.fileHandle = fileHandle
        self.fileDescriptor = fileHandle.fileDescriptor
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.onError = onError

        try PipeDescriptorConfiguration.configureNonBlocking(
            fileDescriptor: fileDescriptor,
            disableSIGPIPE: true
        )

        let writeSource = DispatchSource.makeWriteSource(fileDescriptor: fileDescriptor, queue: queue)
        self.source = writeSource

        writeSource.setEventHandler { [weak self] in
            self?.drainWritable()
        }
        writeSource.setCancelHandler { [fileHandle] in
            try? fileHandle.close()
        }
    }

    deinit {
        if !isClosed {
            if !isSourceResumed {
                source.resume()
            }
            source.cancel()
        }
    }

    /// Enqueues bytes to be written in FIFO order without blocking the caller.
    func enqueue(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.closeWhenDrained else { return }
            self.pendingChunks.append(data)
            self.resumeSourceIfNeeded()
        }
    }

    /// Flushes already-queued writes and then closes stdin cleanly to signal EOF.
    func closeGracefully() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.closeWhenDrained = true
            if self.headChunkIndex >= self.pendingChunks.count {
                self.finalizeSource()
            } else {
                self.resumeSourceIfNeeded()
            }
        }
    }

    /// Immediately drops unsent bytes and closes stdin (used during shutdown and failure recovery).
    func abortAndClose() {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.pendingChunks.removeAll(keepingCapacity: false)
            self.headChunkIndex = 0
            self.headByteOffset = 0
            self.finalizeSource()
        }
    }

    private func resumeSourceIfNeeded() {
        guard !isClosed, !isSourceResumed else { return }
        isSourceResumed = true
        source.resume()
    }

    private func suspendSourceIfNeeded() {
        guard !isClosed, isSourceResumed else { return }
        isSourceResumed = false
        source.suspend()
    }

    private func finalizeSource() {
        guard !isClosed else { return }
        isClosed = true
        if !isSourceResumed {
            isSourceResumed = true
            source.resume()
        }
        source.cancel()
    }

    private func drainWritable() {
        guard !isClosed else { return }

        while headChunkIndex < pendingChunks.count {
            let chunk = pendingChunks[headChunkIndex]
            let remaining = chunk.count - headByteOffset
            if remaining <= 0 {
                headChunkIndex += 1
                headByteOffset = 0
                continue
            }

            let writeOutcome: (written: Int, errorCode: Int32) = chunk.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else {
                    return (0, 0)
                }
                let pointer = base.advanced(by: headByteOffset)
                let result = Darwin.write(fileDescriptor, pointer, remaining)
                if result < 0 {
                    return (-1, errno)
                }
                return (result, 0)
            }

            if writeOutcome.written > 0 {
                headByteOffset += writeOutcome.written
                if headByteOffset >= chunk.count {
                    headChunkIndex += 1
                    headByteOffset = 0
                }
                continue
            }

            if writeOutcome.written < 0 {
                if writeOutcome.errorCode == EINTR {
                    continue
                }
                if writeOutcome.errorCode == EAGAIN || writeOutcome.errorCode == EWOULDBLOCK {
                    compactQueueIfNeeded()
                    return
                }
                let message = String(cString: Darwin.strerror(writeOutcome.errorCode))
                pendingChunks.removeAll(keepingCapacity: false)
                headChunkIndex = 0
                headByteOffset = 0
                finalizeSource()
                onError("Failed to write to reader backend stdin: \(message) (errno \(writeOutcome.errorCode)).")
                return
            }

            break
        }

        compactQueueIfNeeded()
        if headChunkIndex >= pendingChunks.count {
            if closeWhenDrained {
                finalizeSource()
            } else {
                suspendSourceIfNeeded()
            }
        }
    }

    private func compactQueueIfNeeded() {
        if headChunkIndex >= pendingChunks.count {
            pendingChunks.removeAll(keepingCapacity: pendingChunks.capacity <= 64)
            headChunkIndex = 0
            headByteOffset = 0
        } else if headChunkIndex >= 32 && headChunkIndex * 2 >= pendingChunks.count {
            pendingChunks.removeFirst(headChunkIndex)
            headChunkIndex = 0
        }
    }
}

/// Non-blocking `DispatchSourceRead` pipe reader that drains available bytes on a dedicated background queue.
final class PipeStreamReader: @unchecked Sendable {
    private static let readBufferSize = 65_536

    private let fileHandle: FileHandle
    private let fileDescriptor: Int32
    private let queue: DispatchQueue
    private let source: any DispatchSourceRead
    private let onChunk: @Sendable (UnsafeBufferPointer<UInt8>) -> Bool
    private let onEOF: @Sendable (Int32?) -> Void

    // State below is exclusively accessed on `queue`.
    private var readScratch: [UInt8]
    private var isStarted = false
    private var isPaused = false
    private var isClosed = false
    private var didEmitEOF = false

    init(
        fileHandle: FileHandle,
        label: String,
        onChunk: @escaping @Sendable (UnsafeBufferPointer<UInt8>) -> Bool,
        onEOF: @escaping @Sendable (Int32?) -> Void
    ) throws(ReaderError) {
        self.fileHandle = fileHandle
        self.fileDescriptor = fileHandle.fileDescriptor
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.onChunk = onChunk
        self.onEOF = onEOF
        self.readScratch = Array(repeating: 0, count: Self.readBufferSize)

        try PipeDescriptorConfiguration.configureNonBlocking(
            fileDescriptor: fileDescriptor,
            disableSIGPIPE: false
        )

        let readSource = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)
        self.source = readSource

        readSource.setEventHandler { [weak self] in
            self?.drainReadable()
        }
        readSource.setCancelHandler { [fileHandle] in
            try? fileHandle.close()
        }
    }

    deinit {
        if !isClosed {
            let currentlySuspended = !isStarted || isPaused
            if currentlySuspended {
                source.resume()
            }
            source.cancel()
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, !self.isStarted else { return }
            self.isStarted = true
            if !self.isPaused {
                self.source.resume()
            }
        }
    }

    func resumeReading() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, self.isPaused else { return }
            self.isPaused = false
            if self.isStarted {
                self.source.resume()
            }
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self else { return }
            self.finish(errorCode: nil)
        }
    }

    private func pauseOnQueue() {
        guard !isClosed, !isPaused else { return }
        isPaused = true
        if isStarted {
            source.suspend()
        }
    }

    private func drainReadable() {
        guard !isClosed, !isPaused else { return }

        while !isClosed, !isPaused {
            let outcome: (bytesRead: Int, errorCode: Int32) = readScratch.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else {
                    return (0, 0)
                }
                let count = Darwin.read(fileDescriptor, base, rawBuffer.count)
                if count < 0 {
                    return (-1, errno)
                }
                return (count, 0)
            }

            if outcome.bytesRead > 0 {
                let shouldContinue: Bool = readScratch.withUnsafeBufferPointer { fullBuffer in
                    let slice = UnsafeBufferPointer(start: fullBuffer.baseAddress, count: outcome.bytesRead)
                    return onChunk(slice)
                }
                if !shouldContinue {
                    pauseOnQueue()
                    return
                }
                continue
            }

            if outcome.bytesRead == 0 {
                finish(errorCode: nil)
                return
            }

            if outcome.errorCode == EINTR {
                continue
            }
            if outcome.errorCode == EAGAIN || outcome.errorCode == EWOULDBLOCK {
                return
            }

            finish(errorCode: outcome.errorCode)
            return
        }
    }

    private func finish(errorCode: Int32?) {
        if !isClosed {
            let currentlySuspended = !isStarted || isPaused
            isClosed = true
            isStarted = true
            isPaused = false
            if currentlySuspended {
                source.resume()
            }
            source.cancel()
        }
        if !didEmitEOF {
            didEmitEOF = true
            onEOF(errorCode)
        }
    }
}

/// Isolates optional `onStderr` observer callbacks onto a dedicated bounded serial queue so a
/// slow or stalled caller observer can never backpressure the OS stderr pipe drain or hang cleanup.
private final class StderrObserverDispatcher: Sendable {
    private static let maxPendingBytes = 4 * 1024 * 1024

    private struct State {
        var isCancelled = false
        var isScheduled = false
        var chunks: [String] = []
        var headIndex = 0
        var pendingBytes = 0
    }

    private let queue: DispatchQueue
    private let onStderr: @Sendable (String) -> Void
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(label: String, onStderr: @escaping @Sendable (String) -> Void) {
        self.queue = DispatchQueue(label: "\(label).observer", qos: .utility)
        self.onStderr = onStderr
    }

    func enqueue(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        let chunkBytes = chunk.utf8.count
        let shouldSchedule: Bool = state.withLock { current in
            guard !current.isCancelled else { return false }
            current.chunks.append(chunk)
            current.pendingBytes += chunkBytes
            // Bound memory if a slow/stalled observer falls far behind heavy child stderr output.
            while current.pendingBytes > Self.maxPendingBytes, current.headIndex < current.chunks.count - 1 {
                current.pendingBytes -= current.chunks[current.headIndex].utf8.count
                current.headIndex += 1
            }
            if current.headIndex >= 32 && current.headIndex * 2 >= current.chunks.count {
                current.chunks.removeFirst(current.headIndex)
                current.headIndex = 0
            }
            if !current.isScheduled {
                current.isScheduled = true
                return true
            }
            return false
        }
        if shouldSchedule {
            queue.async { [weak self] in
                self?.drain()
            }
        }
    }

    func cancel() {
        state.withLock { current in
            current.isCancelled = true
            current.chunks.removeAll(keepingCapacity: false)
            current.headIndex = 0
            current.pendingBytes = 0
        }
    }

    private func drain() {
        while true {
            let nextChunk: String? = state.withLock { current in
                if current.isCancelled || current.headIndex >= current.chunks.count {
                    current.chunks.removeAll(keepingCapacity: false)
                    current.headIndex = 0
                    current.pendingBytes = 0
                    current.isScheduled = false
                    return nil
                }
                let chunk = current.chunks[current.headIndex]
                current.headIndex += 1
                current.pendingBytes = max(0, current.pendingBytes - chunk.utf8.count)
                if current.headIndex >= current.chunks.count {
                    current.chunks.removeAll(keepingCapacity: false)
                    current.headIndex = 0
                    current.pendingBytes = 0
                } else if current.headIndex >= 32 && current.headIndex * 2 >= current.chunks.count {
                    current.chunks.removeFirst(current.headIndex)
                    current.headIndex = 0
                }
                return chunk
            }
            guard let nextChunk else { return }
            onStderr(nextChunk)
        }
    }
}

/// One-shot bounded waiter signaled when `StderrDrainer` finishes draining the stderr pipe to EOF.
private final class StderrEOFWaiter: Sendable {
    private final class Slot: Sendable {
        private enum State {
            case pending
            case armed(CheckedContinuation<Void, Never>)
            case resolvedBeforeArmed
            case finished
        }

        let id = UUID()
        private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

        @discardableResult
        func arm(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            let immediate: Bool = state.withLock { current in
                switch current {
                case .pending:
                    current = .armed(continuation)
                    return false
                case .resolvedBeforeArmed:
                    current = .finished
                    return true
                case .armed, .finished:
                    return false
                }
            }
            if immediate {
                continuation.resume()
                return false
            }
            return true
        }

        func resolve() {
            let continuation: CheckedContinuation<Void, Never>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .resolvedBeforeArmed
                    return nil
                case let .armed(cont):
                    current = .finished
                    return cont
                case .resolvedBeforeArmed, .finished:
                    return nil
                }
            }
            continuation?.resume()
        }
    }

    private struct TimeoutBox {
        var task: Task<Void, Never>?
        var finished = false
    }

    private enum State {
        case open([UUID: Slot])
        case closed
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .open([:]))

    var isClosed: Bool {
        state.withLock { current in
            if case .closed = current { return true }
            return false
        }
    }

    func markEOF() {
        let slots: [Slot] = state.withLock { current in
            switch current {
            case let .open(pending):
                current = .closed
                return Array(pending.values)
            case .closed:
                return []
            }
        }
        for slot in slots {
            slot.resolve()
        }
    }

    func wait(timeout: Duration) async {
        if isClosed || timeout <= .zero || Task.isCancelled {
            return
        }

        let slot = Slot()
        let timeoutBox = OSAllocatedUnfairLock<TimeoutBox>(initialState: TimeoutBox())
        defer {
            let taskToCancel: Task<Void, Never>? = timeoutBox.withLock { box in
                box.finished = true
                let task = box.task
                box.task = nil
                return task
            }
            taskToCancel?.cancel()
            removeWaiter(id: slot.id)
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyClosed: Bool = state.withLock { current in
                    switch current {
                    case .closed:
                        return true
                    case var .open(pending):
                        pending[slot.id] = slot
                        current = .open(pending)
                        return false
                    }
                }
                if alreadyClosed || Task.isCancelled {
                    removeWaiter(id: slot.id)
                    slot.resolve()
                    slot.arm(continuation)
                    return
                }
                guard slot.arm(continuation) else {
                    removeWaiter(id: slot.id)
                    return
                }
                let timeoutTask = Task.detached(priority: .utility) { [weak self, slot] in
                    try? await Task.sleep(for: timeout)
                    self?.removeWaiter(id: slot.id)
                    slot.resolve()
                }
                let alreadyFinished: Bool = timeoutBox.withLock { box in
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
            slot.resolve()
        }
    }

    private func removeWaiter(id: UUID) {
        state.withLock { current in
            guard case var .open(pending) = current else { return }
            pending.removeValue(forKey: id)
            current = .open(pending)
        }
    }
}

/// Continuously drains subprocess stderr into a bounded rolling tail buffer so child logging
/// never stalls on pipe backpressure.
final class StderrDrainer: @unchecked Sendable {
    private let maxRetainedBytes: Int
    private let bufferLock = OSAllocatedUnfairLock<[UInt8]>(initialState: [])
    private let observerDispatcher: StderrObserverDispatcher?
    private let eofWaiter = StderrEOFWaiter()
    private let reader: PipeStreamReader

    init(
        fileHandle: FileHandle,
        label: String,
        maxRetainedBytes: Int,
        onStderr: (@Sendable (String) -> Void)?
    ) throws(ReaderError) {
        let cap = max(1_024, maxRetainedBytes)
        self.maxRetainedBytes = cap
        let lock = bufferLock
        let dispatcher = onStderr.map { StderrObserverDispatcher(label: label, onStderr: $0) }
        self.observerDispatcher = dispatcher
        let eofWaiter = self.eofWaiter

        self.reader = try PipeStreamReader(
            fileHandle: fileHandle,
            label: label,
            onChunk: { bytes in
                let sliceBytes: [UInt8]
                if bytes.count >= cap {
                    let start = bytes.count - cap
                    sliceBytes = Array(bytes[start..<bytes.count])
                } else {
                    sliceBytes = Array(bytes)
                }
                lock.withLock { tail in
                    if sliceBytes.count >= cap {
                        tail = sliceBytes
                    } else {
                        tail.append(contentsOf: sliceBytes)
                        if tail.count > cap {
                            tail.removeFirst(tail.count - cap)
                        }
                    }
                }
                if let dispatcher {
                    let chunkText = String(decoding: bytes, as: UTF8.self)
                    if !chunkText.isEmpty {
                        dispatcher.enqueue(chunkText)
                    }
                }
                return true
            },
            onEOF: { _ in
                eofWaiter.markEOF()
            }
        )
    }

    func start() {
        reader.start()
    }

    func waitForEOF(timeout: Duration) async {
        await eofWaiter.wait(timeout: timeout)
    }

    func cancel() {
        observerDispatcher?.cancel()
        reader.cancel()
        eofWaiter.markEOF()
    }

    func recentText() -> String {
        let bytes = bufferLock.withLock { $0 }
        guard !bytes.isEmpty else { return "" }
        // Skip leading UTF-8 continuation bytes (10xxxxxx) if the rolling window sliced mid-codepoint.
        var startIndex = 0
        while startIndex < bytes.count && (bytes[startIndex] & 0xC0) == 0x80 {
            startIndex += 1
        }
        let slice = bytes[startIndex..<bytes.count]
        return String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
