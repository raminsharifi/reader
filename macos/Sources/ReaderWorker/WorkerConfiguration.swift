import Foundation
import ReaderCore

/// Configuration for launching and supervising the Python `desktop_reader.worker` subprocess.
public struct WorkerConfiguration: Hashable, Sendable {
    public static let defaultArguments = ["-u", "-m", "desktop_reader.worker"]
    public static let embeddedWorkerExecutableName = "phonon-engine-worker"
    public static let embeddedWorkerArguments = ["--worker"]
    public static let defaultGracefulShutdownTimeout: Duration = .milliseconds(500)
    public static let defaultTerminateEscalationTimeout: Duration = .milliseconds(500)
    public static let embeddedWorkerGracefulShutdownTimeout: Duration = .seconds(6)
    public static let embeddedWorkerTerminateEscalationTimeout: Duration = .seconds(3)
    public static let defaultMaxRetainedStderrBytes = 16_384

    /// Explicit backend directory override. When `nil`, ``BackendLocator`` checks
    /// `PHONON_BACKEND_DIR` and then searches independently of the current working directory.
    public let backendDirectory: URL?

    /// Explicit Python executable override. When `nil`, ``BackendLocator`` checks
    /// `PHONON_BACKEND_PYTHON` and then defaults to `<backendDirectory>/.venv/bin/python`.
    public let pythonExecutable: URL?

    /// Explicit `PHONON_LIBRARY_PATH` override for the subprocess.
    /// When `nil`, any inherited `PHONON_LIBRARY_PATH` environment variable is preserved.
    public let libraryPath: URL?

    /// Process arguments passed to the Python interpreter.
    public let arguments: [String]

    /// Additional environment variables merged into the subprocess environment.
    public let additionalEnvironment: [String: String]

    /// Maximum time to wait for graceful exit after closing stdin before sending `SIGTERM`.
    public let gracefulShutdownTimeout: Duration

    /// Maximum time to wait after `SIGTERM` before escalating to `SIGKILL`.
    public let terminateEscalationTimeout: Duration

    /// Maximum number of recent stderr bytes retained in memory for diagnostics.
    public let maxRetainedStderrBytes: Int

    public init(
        backendDirectory: URL? = nil,
        pythonExecutable: URL? = nil,
        libraryPath: URL? = nil,
        arguments: [String] = WorkerConfiguration.defaultArguments,
        additionalEnvironment: [String: String] = [:],
        gracefulShutdownTimeout: Duration = WorkerConfiguration.defaultGracefulShutdownTimeout,
        terminateEscalationTimeout: Duration = WorkerConfiguration.defaultTerminateEscalationTimeout,
        maxRetainedStderrBytes: Int = WorkerConfiguration.defaultMaxRetainedStderrBytes
    ) {
        self.backendDirectory = backendDirectory
        self.pythonExecutable = pythonExecutable
        self.libraryPath = libraryPath
        self.arguments = arguments
        self.additionalEnvironment = additionalEnvironment
        self.gracefulShutdownTimeout = gracefulShutdownTimeout
        self.terminateEscalationTimeout = terminateEscalationTimeout
        self.maxRetainedStderrBytes = max(1_024, maxRetainedStderrBytes)
    }
}

/// Concrete launch parameters resolved from ``WorkerConfiguration`` and process environment.
public struct ResolvedWorkerLaunch: Hashable, Sendable {
    public let backendDirectory: URL
    public let pythonExecutable: URL
    public let arguments: [String]
    public let environment: [String: String]

    public init(
        backendDirectory: URL,
        pythonExecutable: URL,
        arguments: [String],
        environment: [String: String]
    ) {
        self.backendDirectory = backendDirectory
        self.pythonExecutable = pythonExecutable
        self.arguments = arguments
        self.environment = environment
    }
}

/// Resolves the backend working directory, Python interpreter, and subprocess environment
/// independently of the caller's current working directory.
public enum BackendLocator: Sendable {
    public static let backendDirEnvironmentKey = "PHONON_BACKEND_DIR"
    public static let backendPythonEnvironmentKey = "PHONON_BACKEND_PYTHON"
    public static let libraryPathEnvironmentKey = "PHONON_LIBRARY_PATH"
    public static let binaryIPCEnvironmentKey = "PHONON_BINARY_IPC"
    public static let usePythonBackendEnvironmentKey = "PHONON_USE_PYTHON_BACKEND"

    private static let workerRelativeScript = "desktop_reader/worker.py"
    private static let defaultVenvPythonRelativePath = ".venv/bin/python"
    private static let failedToStartPrefix = "Could not start the reader backend. Run ./setup.sh first."

    /// Resolves validated launch parameters for the worker subprocess.
    public static func resolveLaunch(
        configuration: WorkerConfiguration,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        searchAnchors: [URL]? = nil
    ) throws(ReaderError) -> ResolvedWorkerLaunch {
        let fileManager = FileManager.default
        let backendDir = try resolveBackendDirectory(
            configuration: configuration,
            processEnvironment: processEnvironment,
            searchAnchors: searchAnchors,
            fileManager: fileManager
        )

        let pythonURL = try resolvePythonExecutable(
            configuration: configuration,
            backendDirectory: backendDir,
            processEnvironment: processEnvironment,
            fileManager: fileManager
        )

        var environment = processEnvironment
        for (key, value) in configuration.additionalEnvironment {
            environment[key] = value
        }
        if environment["PYTHONUNBUFFERED"] == nil {
            environment["PYTHONUNBUFFERED"] = "1"
        }
        if environment[binaryIPCEnvironmentKey] == nil {
            environment[binaryIPCEnvironmentKey] = "1"
        }
        if let libraryPath = configuration.libraryPath {
            environment[libraryPathEnvironmentKey] = expandAndStandardize(libraryPath.path).path
        } else if let inheritedLibrary = environment[libraryPathEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !inheritedLibrary.isEmpty
        {
            environment[libraryPathEnvironmentKey] = expandAndStandardize(inheritedLibrary).path
        }

        return ResolvedWorkerLaunch(
            backendDirectory: backendDir,
            pythonExecutable: pythonURL,
            arguments: configuration.arguments,
            environment: environment
        )
    }

    /// Discovers the `backend` directory using `PHONON_BACKEND_DIR` or upward multi-anchor search.
    public static func discoverBackendDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        searchAnchors: [URL]? = nil
    ) -> URL? {
        let fileManager = FileManager.default
        if let configuredPath = nonEmptyEnvValue(backendDirEnvironmentKey, in: environment) {
            let candidate = expandAndStandardize(configuredPath)
            if isDirectory(candidate, fileManager: fileManager) {
                return candidate
            }
            return nil
        }

        let anchors = searchAnchors ?? defaultSearchAnchors()
        var visited: Set<String> = []
        for anchor in anchors {
            if let found = searchUpwardForBackend(from: anchor, visited: &visited, fileManager: fileManager) {
                return found
            }
        }
        return nil
    }

    private static func resolveBackendDirectory(
        configuration: WorkerConfiguration,
        processEnvironment: [String: String],
        searchAnchors: [URL]?,
        fileManager: FileManager
    ) throws(ReaderError) -> URL {
        let requiresWorkerModule = configuration.arguments.contains("desktop_reader.worker")
        let candidate: URL
        if let explicit = configuration.backendDirectory {
            candidate = expandAndStandardize(explicit.path)
        } else if let envDir = nonEmptyEnvValue(backendDirEnvironmentKey, in: processEnvironment) {
            candidate = expandAndStandardize(envDir)
        } else if let discovered = discoverBackendDirectory(
            environment: [:],
            searchAnchors: searchAnchors
        ) {
            candidate = discovered
        } else {
            throw .workerTerminated(
                detail: "\(failedToStartPrefix) Could not locate the backend directory containing \(workerRelativeScript)."
            )
        }

        guard isDirectory(candidate, fileManager: fileManager) else {
            throw .workerTerminated(
                detail: "\(failedToStartPrefix) Backend directory does not exist: \(candidate.path)."
            )
        }

        if requiresWorkerModule {
            let workerScript = candidate.appendingPathComponent(workerRelativeScript)
            guard fileManager.fileExists(atPath: workerScript.path) else {
                throw .workerTerminated(
                    detail: "\(failedToStartPrefix) Missing \(workerRelativeScript) in \(candidate.path)."
                )
            }
        }

        return candidate
    }

    private static func resolvePythonExecutable(
        configuration: WorkerConfiguration,
        backendDirectory: URL,
        processEnvironment: [String: String],
        fileManager: FileManager
    ) throws(ReaderError) -> URL {
        let candidate: URL
        if let explicit = configuration.pythonExecutable {
            candidate = expandAndStandardize(explicit.path)
        } else if let envPython = nonEmptyEnvValue(backendPythonEnvironmentKey, in: processEnvironment) {
            candidate = resolveExecutableReference(
                envPython,
                relativeTo: backendDirectory,
                processEnvironment: processEnvironment,
                fileManager: fileManager
            )
        } else {
            candidate = backendDirectory.appendingPathComponent(defaultVenvPythonRelativePath).standardizedFileURL
        }

        guard fileManager.fileExists(atPath: candidate.path),
              fileManager.isExecutableFile(atPath: candidate.path)
        else {
            throw .workerTerminated(
                detail: "\(failedToStartPrefix) Missing executable Python interpreter at \(candidate.path)."
            )
        }
        return candidate
    }

    private static func resolveExecutableReference(
        _ rawValue: String,
        relativeTo baseDirectory: URL,
        processEnvironment: [String: String],
        fileManager: FileManager
    ) -> URL {
        let expanded = (rawValue as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        if expanded.contains("/") {
            return baseDirectory.appendingPathComponent(expanded).standardizedFileURL
        }
        if let pathEnv = processEnvironment["PATH"] {
            for entry in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(entry))
                    .appendingPathComponent(expanded)
                    .standardizedFileURL
                if fileManager.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return baseDirectory.appendingPathComponent(expanded).standardizedFileURL
    }

    private static func defaultSearchAnchors() -> [URL] {
        var anchors: [URL] = []
        anchors.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())
        if let resourceURL = Bundle.main.resourceURL {
            anchors.append(resourceURL)
        }
        anchors.append(Bundle.main.bundleURL)
        if let executableURL = Bundle.main.executableURL {
            anchors.append(executableURL.deletingLastPathComponent())
        }
        if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
            let argURL = URL(fileURLWithPath: argv0).standardizedFileURL
            anchors.append(argURL.deletingLastPathComponent())
        }
        anchors.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        return anchors
    }

    private static func searchUpwardForBackend(
        from anchor: URL,
        visited: inout Set<String>,
        fileManager: FileManager
    ) -> URL? {
        var cursor = anchor.standardizedFileURL
        if !isDirectory(cursor, fileManager: fileManager) {
            cursor = cursor.deletingLastPathComponent()
        }

        while true {
            let key = cursor.path
            if !visited.insert(key).inserted {
                return nil
            }

            if hasWorkerScript(in: cursor, fileManager: fileManager) {
                return cursor
            }

            let nestedBackend = cursor.appendingPathComponent("backend", isDirectory: true)
            if hasWorkerScript(in: nestedBackend, fileManager: fileManager) {
                return nestedBackend
            }

            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                return nil
            }
            cursor = parent
        }
    }

    private static func hasWorkerScript(in directory: URL, fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: directory.appendingPathComponent(workerRelativeScript).path)
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func nonEmptyEnvValue(_ key: String, in environment: [String: String]) -> String? {
        guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    private static func expandAndStandardize(_ rawPath: String) -> URL {
        let expanded = (rawPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }
}
