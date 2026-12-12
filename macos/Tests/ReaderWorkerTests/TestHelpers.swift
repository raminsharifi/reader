import CoreGraphics
import CoreText
import Foundation
import os
import ReaderCore
import ReaderWorker
import Testing

/// Creates a unique scratch directory inside `FileManager.default.temporaryDirectory`
/// with an isolated `library.json` path so tests never touch the user's real library.
struct TemporaryTestWorkspace: Sendable {
    let rootURL: URL
    let libraryURL: URL

    init(prefix: String = "ReaderWorkerTests") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.rootURL = base
        self.libraryURL = base.appendingPathComponent("library.json")
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func fileURL(_ name: String) -> URL {
        rootURL.appendingPathComponent(name)
    }
}

enum TestBackendFixtures {
    /// Resolves the repository's real `backend` directory and `.venv/bin/python`
    /// while forcing `PHONON_LIBRARY_PATH` to an isolated temporary path.
    static func realWorkerConfiguration(
        libraryURL: URL,
        gracefulShutdownTimeout: Duration = .milliseconds(500),
        terminateEscalationTimeout: Duration = .milliseconds(500)
    ) throws -> WorkerConfiguration {
        let backendDir = try locateRealBackendDirectory()
        let pythonURL = backendDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw ReaderError.workerTerminated(detail: "Missing test venv python at \(pythonURL.path)")
        }
        return WorkerConfiguration(
            backendDirectory: backendDir,
            pythonExecutable: pythonURL,
            libraryPath: libraryURL,
            gracefulShutdownTimeout: gracefulShutdownTimeout,
            terminateEscalationTimeout: terminateEscalationTimeout
        )
    }

    /// Creates a `WorkerConfiguration` launching a custom Python protocol harness script.
    static func scriptWorkerConfiguration(
        script: String,
        in workspace: TemporaryTestWorkspace,
        name: String = "harness.py",
        gracefulShutdownTimeout: Duration = .milliseconds(250),
        terminateEscalationTimeout: Duration = .milliseconds(250),
        maxRetainedStderrBytes: Int = WorkerConfiguration.defaultMaxRetainedStderrBytes
    ) throws -> WorkerConfiguration {
        let scriptURL = workspace.fileURL(name)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let pythonURL = resolveAnyPythonExecutable()
        return WorkerConfiguration(
            backendDirectory: workspace.rootURL,
            pythonExecutable: pythonURL,
            libraryPath: workspace.libraryURL,
            arguments: ["-u", scriptURL.path],
            gracefulShutdownTimeout: gracefulShutdownTimeout,
            terminateEscalationTimeout: terminateEscalationTimeout,
            maxRetainedStderrBytes: maxRetainedStderrBytes
        )
    }

    static func locateRealBackendDirectory() throws -> URL {
        if let discovered = BackendLocator.discoverBackendDirectory() {
            return discovered
        }
        throw ReaderError.workerTerminated(detail: "Could not locate repository backend directory for tests.")
    }

    static func resolveAnyPythonExecutable() -> URL {
        if let backendDir = try? locateRealBackendDirectory() {
            let venvPython = backendDir.appendingPathComponent(".venv/bin/python")
            if FileManager.default.isExecutableFile(atPath: venvPython.path) {
                return venvPython
            }
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    /// Generates a minimal, spec-valid EPUB 3 archive readable by `desktop_reader.parsers.epub_parser`.
    static func createSampleEPUB(
        at destinationURL: URL,
        title: String = "The Signal and the Shelf",
        author: String = "Ada Lovelace",
        chapters: [(title: String, body: String)] = [
            (
                "Chapter One",
                "First sentence of chapter one. Second sentence contains the lantern keyword for searching."
            ),
            (
                "Chapter Two",
                "Chapter two opens on a quiet morning. Another sentence verifies cross-chapter navigation."
            ),
        ]
    ) throws {
        let staging = destinationURL.deletingLastPathComponent()
            .appendingPathComponent("epub-staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let metaInf = staging.appendingPathComponent("META-INF", isDirectory: true)
        let oebps = staging.appendingPathComponent("OEBPS", isDirectory: true)
        try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)

        try "application/epub+zip".write(
            to: staging.appendingPathComponent("mimetype"),
            atomically: true,
            encoding: .utf8
        )

        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        try containerXML.write(
            to: metaInf.appendingPathComponent("container.xml"),
            atomically: true,
            encoding: .utf8
        )

        var manifestItems: [String] = [
            #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
        ]
        var spineItems: [String] = []
        var navEntries: [String] = []

        for (index, chapter) in chapters.enumerated() {
            let fileName = "chapter\(index + 1).xhtml"
            let itemID = "ch\(index + 1)"
            manifestItems.append(
                #"<item id="\#(itemID)" href="\#(fileName)" media-type="application/xhtml+xml"/>"#
            )
            spineItems.append(#"<itemref idref="\#(itemID)"/>"#)
            navEntries.append(#"<li><a href="\#(fileName)">\#(escapeXML(chapter.title))</a></li>"#)

            let chapterHTML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
              <head><title>\(escapeXML(chapter.title))</title></head>
              <body>
                <h1>\(escapeXML(chapter.title))</h1>
                <p>\(escapeXML(chapter.body))</p>
              </body>
            </html>
            """
            try chapterHTML.write(
                to: oebps.appendingPathComponent(fileName),
                atomically: true,
                encoding: .utf8
            )
        }

        let navHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <head><title>Contents</title></head>
          <body>
            <nav epub:type="toc">
              <ol>
                \(navEntries.joined(separator: "\n                "))
              </ol>
            </nav>
          </body>
        </html>
        """
        try navHTML.write(
            to: oebps.appendingPathComponent("nav.xhtml"),
            atomically: true,
            encoding: .utf8
        )

        let contentOPF = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">urn:uuid:\(UUID().uuidString)</dc:identifier>
            <dc:title>\(escapeXML(title))</dc:title>
            <dc:creator>\(escapeXML(author))</dc:creator>
            <dc:language>en</dc:language>
            <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
          </metadata>
          <manifest>
            \(manifestItems.joined(separator: "\n            "))
          </manifest>
          <spine>
            \(spineItems.joined(separator: "\n            "))
          </spine>
        </package>
        """
        try contentOPF.write(
            to: oebps.appendingPathComponent("content.opf"),
            atomically: true,
            encoding: .utf8
        )

        try? FileManager.default.removeItem(at: destinationURL)
        // Zip `mimetype` uncompressed first, then the remaining EPUB tree.
        let zip1 = Process()
        zip1.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip1.currentDirectoryURL = staging
        zip1.arguments = ["-X0q", destinationURL.path, "mimetype"]
        try zip1.run()
        zip1.waitUntilExit()
        try #require(zip1.terminationStatus == 0)

        let zip2 = Process()
        zip2.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip2.currentDirectoryURL = staging
        zip2.arguments = ["-Xr9Dq", destinationURL.path, "META-INF", "OEBPS"]
        try zip2.run()
        zip2.waitUntilExit()
        try #require(zip2.terminationStatus == 0)
    }

    /// Generates a real multi-page PDF with searchable text using CoreGraphics + CoreText.
    static func createSamplePDF(
        at destinationURL: URL,
        pages: [String] = [
            "Page one introduces the acoustic compass in clear printed prose.",
            "Page two continues with a second distinct paragraph for rendering.",
        ]
    ) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw ReaderError.workerFailure(operation: nil, message: "Could not create CGContext PDF at \(destinationURL.path)")
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pages {
            context.beginPDFPage(nil)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(mediaBox)
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.textMatrix = .identity

            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private static func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

struct TestDeadlineExceededError: Error, CustomStringConvertible {
    let label: String
    let timeout: Duration

    var description: String {
        "Timed out after \(timeout) waiting for \(label)."
    }
}

private final class DeadlineRaceBox<Value: Sendable>: Sendable {
    private enum State {
        case pending
        case armed(CheckedContinuation<Value, any Error>)
        case resolvedBeforeArmed(Result<Value, any Error>)
        case finished
    }

    private enum ResolveAction {
        case resume(CheckedContinuation<Value, any Error>)
        case stored
        case ignored
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

    func arm(_ continuation: CheckedContinuation<Value, any Error>) {
        let immediate: Result<Value, any Error>? = state.withLock { current in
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
        if let immediate {
            continuation.resume(with: immediate)
        }
    }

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

/// Races `operation` against an independent wall-clock deadline so a hung operation
/// fails deterministically instead of stalling the test suite.
func withDeadline<T: Sendable>(
    _ timeout: Duration,
    label: String,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let box = DeadlineRaceBox<T>()
    let workTask = Task.detached(priority: .userInitiated) {
        do {
            let value = try await operation()
            box.resolve(.success(value))
        } catch {
            box.resolve(.failure(error))
        }
    }
    let timerTask = Task.detached(priority: .utility) {
        try? await Task.sleep(for: timeout)
        if box.resolve(.failure(TestDeadlineExceededError(label: label, timeout: timeout))) {
            workTask.cancel()
        }
    }
    defer {
        timerTask.cancel()
        workTask.cancel()
    }
    return try await withCheckedThrowingContinuation { continuation in
        box.arm(continuation)
    }
}

/// Captures subprocess `stderr` chunks and lets tests await deterministic acknowledgments
/// with independent deadlines instead of fragile `Task.sleep` timing.
final class StderrSignal: Sendable {
    private struct Waiter {
        let id: UUID
        let marker: String
        let minOccurrences: Int
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var buffer = ""
        var waiters: [Waiter] = []
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func append(_ chunk: String) {
        let ready: [CheckedContinuation<Void, any Error>] = state.withLock { current in
            current.buffer.append(chunk)
            var matched: [CheckedContinuation<Void, any Error>] = []
            current.waiters.removeAll { waiter in
                if Self.occurrences(of: waiter.marker, in: current.buffer) >= waiter.minOccurrences {
                    matched.append(waiter.continuation)
                    return true
                }
                return false
            }
            return matched
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    func waitFor(
        _ marker: String,
        occurrences minOccurrences: Int = 1,
        timeout: Duration = .seconds(3)
    ) async throws {
        try await withDeadline(timeout, label: "stderr marker '\(marker)' (x\(minOccurrences))") {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    enum Decision {
                        case resume
                        case cancel
                        case waiting
                    }
                    let decision: Decision = self.state.withLock { current in
                        if Self.occurrences(of: marker, in: current.buffer) >= minOccurrences {
                            return .resume
                        }
                        if Task.isCancelled {
                            return .cancel
                        }
                        current.waiters.append(
                            Waiter(
                                id: waiterID,
                                marker: marker,
                                minOccurrences: minOccurrences,
                                continuation: continuation
                            )
                        )
                        return .waiting
                    }
                    switch decision {
                    case .resume:
                        continuation.resume()
                    case .cancel:
                        continuation.resume(throwing: CancellationError())
                    case .waiting:
                        break
                    }
                }
            } onCancel: {
                let removed: CheckedContinuation<Void, any Error>? = self.state.withLock { current in
                    guard let index = current.waiters.firstIndex(where: { $0.id == waiterID }) else {
                        return nil
                    }
                    return current.waiters.remove(at: index).continuation
                }
                removed?.resume(throwing: CancellationError())
            }
        }
    }

    private static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }
}

/// One-shot async latch for deterministic cross-thread synchronization in tests.
final class AsyncLatch: Sendable {
    private struct State {
        var signaled = false
        var waiters: [(UUID, CheckedContinuation<Void, any Error>)] = []
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func signal() {
        let continuations: [CheckedContinuation<Void, any Error>] = state.withLock { current in
            guard !current.signaled else { return [] }
            current.signaled = true
            let list = current.waiters.map(\.1)
            current.waiters.removeAll(keepingCapacity: false)
            return list
        }
        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait(timeout: Duration = .seconds(3), label: String = "latch") async throws {
        try await withDeadline(timeout, label: label) {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    enum Decision {
                        case resume
                        case cancel
                        case waiting
                    }
                    let decision: Decision = self.state.withLock { current in
                        if current.signaled {
                            return .resume
                        }
                        if Task.isCancelled {
                            return .cancel
                        }
                        current.waiters.append((id, continuation))
                        return .waiting
                    }
                    switch decision {
                    case .resume:
                        continuation.resume()
                    case .cancel:
                        continuation.resume(throwing: CancellationError())
                    case .waiting:
                        break
                    }
                }
            } onCancel: {
                let removed: CheckedContinuation<Void, any Error>? = self.state.withLock { current in
                    guard let index = current.waiters.firstIndex(where: { $0.0 == id }) else {
                        return nil
                    }
                    return current.waiters.remove(at: index).1
                }
                removed?.resume(throwing: CancellationError())
            }
        }
    }
}
