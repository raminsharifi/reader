import Foundation
import ReaderCore
import ReaderWorker

/// Injectable process-launch inputs used to resolve the worker configuration and optional CLI document.
public struct ReaderLaunchOptions: Hashable, Sendable {
    /// Raw process arguments (including `argv[0]`).
    public var arguments: [String]

    /// Process environment variables (`PHONON_BACKEND_DIR`, `PHONON_BACKEND_PYTHON`, `PHONON_LIBRARY_PATH`, etc.).
    public var environment: [String: String]

    /// Caller working directory used only to expand relative CLI paths or relative explicit overrides.
    /// Automatic backend discovery never relies on `currentDirectoryURL`.
    public var currentDirectoryURL: URL

    /// Explicit backend directory override taking precedence over `PHONON_BACKEND_DIR` and discovery.
    public var backendDirectoryOverride: URL?

    /// Explicit Python interpreter override taking precedence over `PHONON_BACKEND_PYTHON` and `.venv/bin/python`.
    public var pythonExecutableOverride: URL?

    /// Explicit `PHONON_LIBRARY_PATH` override taking precedence over the environment variable.
    public var libraryPathOverride: URL?

    /// Optional custom upward-search anchors for backend discovery (primarily for deterministic tests).
    public var searchAnchors: [URL]?

    /// Optional `.app` bundle URL consulted when resolving `Info.plist` `PhononBackendDirectory`
    /// and bundle-relative search anchors (defaults to `Bundle.main` when `nil`).
    public var bundleURL: URL?

    /// Additional environment variables merged into the worker subprocess environment.
    public var additionalEnvironment: [String: String]

    private var _gracefulShutdownTimeout: Duration
    private var _terminateEscalationTimeout: Duration
    fileprivate var hasExplicitGracefulShutdownTimeout: Bool
    fileprivate var hasExplicitTerminateEscalationTimeout: Bool

    /// Maximum graceful wait after closing worker stdin before sending `SIGTERM`.
    public var gracefulShutdownTimeout: Duration {
        get { _gracefulShutdownTimeout }
        set {
            _gracefulShutdownTimeout = newValue
            hasExplicitGracefulShutdownTimeout = true
        }
    }

    /// Maximum wait after `SIGTERM` before escalating to `SIGKILL`.
    public var terminateEscalationTimeout: Duration {
        get { _terminateEscalationTimeout }
        set {
            _terminateEscalationTimeout = newValue
            hasExplicitTerminateEscalationTimeout = true
        }
    }

    /// Maximum rolling stderr bytes retained by ``ReaderWorker``.
    public var maxRetainedStderrBytes: Int

    public init(
        arguments: [String] = [],
        environment: [String: String] = [:],
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        backendDirectoryOverride: URL? = nil,
        pythonExecutableOverride: URL? = nil,
        libraryPathOverride: URL? = nil,
        searchAnchors: [URL]? = nil,
        additionalEnvironment: [String: String] = [:],
        gracefulShutdownTimeout: Duration? = nil,
        terminateEscalationTimeout: Duration? = nil,
        maxRetainedStderrBytes: Int = WorkerConfiguration.defaultMaxRetainedStderrBytes,
        bundleURL: URL? = nil
    ) {
        self.arguments = arguments
        self.environment = environment
        self.currentDirectoryURL = ReaderLaunchResolver.normalizeDirectoryURL(currentDirectoryURL)
        self.backendDirectoryOverride = backendDirectoryOverride
        self.pythonExecutableOverride = pythonExecutableOverride
        self.libraryPathOverride = libraryPathOverride
        self.searchAnchors = searchAnchors
        self.bundleURL = bundleURL
        self.additionalEnvironment = additionalEnvironment
        self._gracefulShutdownTimeout = gracefulShutdownTimeout ?? WorkerConfiguration.defaultGracefulShutdownTimeout
        self._terminateEscalationTimeout = terminateEscalationTimeout ?? WorkerConfiguration.defaultTerminateEscalationTimeout
        self.hasExplicitGracefulShutdownTimeout = gracefulShutdownTimeout != nil
        self.hasExplicitTerminateEscalationTimeout = terminateEscalationTimeout != nil
        self.maxRetainedStderrBytes = maxRetainedStderrBytes
    }

    /// Captures live process launch inputs (`CommandLine.arguments`, `ProcessInfo.processInfo.environment`,
    /// and current working directory), optionally applying explicit overrides.
    public static func current(
        backendDirectoryOverride: URL? = nil,
        pythonExecutableOverride: URL? = nil,
        libraryPathOverride: URL? = nil,
        searchAnchors: [URL]? = nil,
        additionalEnvironment: [String: String] = [:],
        gracefulShutdownTimeout: Duration? = nil,
        terminateEscalationTimeout: Duration? = nil,
        maxRetainedStderrBytes: Int = WorkerConfiguration.defaultMaxRetainedStderrBytes,
        bundleURL: URL? = nil
    ) -> ReaderLaunchOptions {
        ReaderLaunchOptions(
            arguments: CommandLine.arguments,
            environment: ProcessInfo.processInfo.environment,
            currentDirectoryURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            backendDirectoryOverride: backendDirectoryOverride,
            pythonExecutableOverride: pythonExecutableOverride,
            libraryPathOverride: libraryPathOverride,
            searchAnchors: searchAnchors,
            additionalEnvironment: additionalEnvironment,
            gracefulShutdownTimeout: gracefulShutdownTimeout,
            terminateEscalationTimeout: terminateEscalationTimeout,
            maxRetainedStderrBytes: maxRetainedStderrBytes,
            bundleURL: bundleURL
        )
    }
}

/// Parsed command-line launch arguments with macOS/LaunchServices system flags stripped.
public struct ParsedCommandLineLaunch: Equatable, Sendable {
    /// Positional candidate file URLs extracted from CLI arguments (in order).
    public let candidateDocumentURLs: [URL]

    /// System/macOS flags (and their consumed values) ignored during parsing.
    public let ignoredArguments: [String]

    public init(
        candidateDocumentURLs: [URL] = [],
        ignoredArguments: [String] = []
    ) {
        self.candidateDocumentURLs = candidateDocumentURLs
        self.ignoredArguments = ignoredArguments
    }
}

/// Parses optional CLI EPUB/PDF positional arguments while ignoring macOS LaunchServices,
/// AppKit, Xcode, and Cocoa `NSUserDefaults` system flags.
public enum CommandLineDocumentParser: Sendable {
    /// Flag prefixes corresponding to macOS/Cocoa `NSUserDefaults` arguments that accept a
    /// following value token (for example, `-NSDocumentRevisionsDebugMode YES` or `-AppleLanguages (en)`).
    private static let valueTakingSystemFlagPrefixes: [String] = [
        "-NS",
        "-Apple",
        "-CF",
        "-CG",
        "-UI",
        "-com.apple.",
        "-WebKit",
        "-MTL",
        "-CA",
        "-OS",
        "-AK",
        "-QL",
        "-SK",
        "-HI",
        "-IDE",
        "-XCTest",
    ]

    /// Parses process arguments (`argv`, including `argv[0]`) relative to `currentDirectoryURL`.
    public static func parse(
        arguments: [String],
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    ) -> ParsedCommandLineLaunch {
        guard arguments.count > 1 else {
            return ParsedCommandLineLaunch()
        }

        let tail = Array(arguments.dropFirst())
        var candidates: [URL] = []
        var ignored: [String] = []
        var treatRemainingAsPositional = false
        var index = 0

        while index < tail.count {
            let token = tail[index]
            defer { index += 1 }

            if !treatRemainingAsPositional {
                if token == "--" {
                    treatRemainingAsPositional = true
                    ignored.append(token)
                    continue
                }

                if token.hasPrefix("-") {
                    ignored.append(token)

                    // LaunchServices `-psn_0_...` and key=value flags never consume a separate token.
                    if token.hasPrefix("-psn_") || token.contains("=") {
                        continue
                    }

                    // Cocoa / Xcode system defaults flags (`-NS...`, `-Apple...`, `-com.apple...`, etc.)
                    // consume a following value token unless that token is itself a flag or supported document.
                    if isValueTakingSystemFlag(token), index + 1 < tail.count {
                        let nextToken = tail[index + 1]
                        if !nextToken.hasPrefix("-") && !looksLikeSupportedDocumentToken(nextToken) {
                            ignored.append(nextToken)
                            index += 1
                        }
                    }
                    continue
                }
            }

            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            candidates.append(resolveCandidateURL(token, relativeTo: currentDirectoryURL))
        }

        return ParsedCommandLineLaunch(
            candidateDocumentURLs: candidates,
            ignoredArguments: ignored
        )
    }

    private static func isValueTakingSystemFlag(_ token: String) -> Bool {
        valueTakingSystemFlagPrefixes.contains { token.hasPrefix($0) }
    }

    private static func looksLikeSupportedDocumentToken(_ token: String) -> Bool {
        let url: URL
        if token.hasPrefix("file://"), let parsed = URL(string: token) {
            url = parsed
        } else {
            let expanded = (token as NSString).expandingTildeInPath
            url = URL(fileURLWithPath: expanded)
        }
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ext == DocumentFormat.epub.rawValue || ext == DocumentFormat.pdf.rawValue
    }

    private static func resolveCandidateURL(_ rawToken: String, relativeTo currentDirectoryURL: URL) -> URL {
        if rawToken.hasPrefix("file://"), let fileURL = URL(string: rawToken), fileURL.isFileURL {
            return fileURL.standardizedFileURL
        }
        if let schemeRange = rawToken.range(of: "://"),
           !rawToken.hasPrefix("/"),
           !rawToken.hasPrefix("~"),
           let parsedURL = URL(string: rawToken),
           parsedURL.scheme != nil,
           schemeRange.lowerBound > rawToken.startIndex
        {
            return parsedURL
        }

        let expanded = (rawToken as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let normalizedBase = ReaderLaunchResolver.normalizeDirectoryURL(currentDirectoryURL)
        return URL(fileURLWithPath: expanded, relativeTo: normalizedBase).standardizedFileURL
    }
}

/// Immutable resolved launch context owned by ``ReaderAppSession``.
public struct ReaderLaunchContext: Equatable, Sendable {
    /// Resolved subprocess launch configuration passed to ``ReaderWorker``.
    public let workerConfiguration: WorkerConfiguration

    /// Validated initial document URL parsed from CLI arguments, if present.
    public let initialDocumentURL: URL?

    /// Validation error produced when CLI positional arguments contained no valid EPUB/PDF.
    public let initialDocumentError: DocumentIntakeError?

    /// Extra or invalid positional CLI URLs skipped because only one initial document can be opened.
    public let skippedCommandLineURLs: [URL]

    /// Ignored macOS/system CLI flags (and any consumed flag values).
    public let ignoredCommandLineArguments: [String]

    /// Optional `Info.plist` `PhononBackendDirectory` discovered alongside a bundled embedded worker.
    private let infoBackendDirectoryFallback: URL?

    /// Resolved backend directory if an explicit override, environment override, or upward discovery succeeded.
    public var discoveredBackendDirectory: URL? {
        infoBackendDirectoryFallback ?? workerConfiguration.backendDirectory
    }

    public init(
        workerConfiguration: WorkerConfiguration = WorkerConfiguration(),
        initialDocumentURL: URL? = nil,
        initialDocumentError: DocumentIntakeError? = nil,
        skippedCommandLineURLs: [URL] = [],
        ignoredCommandLineArguments: [String] = []
    ) {
        self.init(
            workerConfiguration: workerConfiguration,
            initialDocumentURL: initialDocumentURL,
            initialDocumentError: initialDocumentError,
            skippedCommandLineURLs: skippedCommandLineURLs,
            ignoredCommandLineArguments: ignoredCommandLineArguments,
            infoBackendDirectoryFallback: nil
        )
    }

    init(
        workerConfiguration: WorkerConfiguration,
        initialDocumentURL: URL?,
        initialDocumentError: DocumentIntakeError?,
        skippedCommandLineURLs: [URL],
        ignoredCommandLineArguments: [String],
        infoBackendDirectoryFallback: URL?
    ) {
        self.workerConfiguration = workerConfiguration
        self.initialDocumentURL = initialDocumentURL
        self.initialDocumentError = initialDocumentError
        self.skippedCommandLineURLs = skippedCommandLineURLs
        self.ignoredCommandLineArguments = ignoredCommandLineArguments
        self.infoBackendDirectoryFallback = infoBackendDirectoryFallback
    }

    func updatingWorkerConfiguration(_ workerConfiguration: WorkerConfiguration) -> ReaderLaunchContext {
        let preservedFallback = workerConfiguration.arguments == WorkerConfiguration.embeddedWorkerArguments
            ? infoBackendDirectoryFallback
            : nil
        return ReaderLaunchContext(
            workerConfiguration: workerConfiguration,
            initialDocumentURL: initialDocumentURL,
            initialDocumentError: initialDocumentError,
            skippedCommandLineURLs: skippedCommandLineURLs,
            ignoredCommandLineArguments: ignoredCommandLineArguments,
            infoBackendDirectoryFallback: preservedFallback
        )
    }
}

/// Resolves ``ReaderLaunchOptions`` into a deterministic ``ReaderLaunchContext`` respecting
/// explicit overrides, environment overrides, independent-of-cwd backend discovery, and CLI parsing.
public enum ReaderLaunchResolver: Sendable {
    /// Resolves worker launch configuration and optional initial CLI document.
    public static func resolve(
        options: ReaderLaunchOptions = .current(),
        validator: any DocumentIntakeValidating = FileSystemDocumentIntakeValidator()
    ) -> ReaderLaunchContext {
        let resolvedWorker = resolveWorkerConfigurationAndInfoFallback(options: options)

        let parsedCLI = CommandLineDocumentParser.parse(
            arguments: options.arguments,
            currentDirectoryURL: options.currentDirectoryURL
        )

        let initialURL: URL?
        let initialError: DocumentIntakeError?
        let skippedURLs: [URL]

        if parsedCLI.candidateDocumentURLs.isEmpty {
            initialURL = nil
            initialError = nil
            skippedURLs = []
        } else {
            let validation = validator.validateBatch(parsedCLI.candidateDocumentURLs)
            initialURL = validation.acceptedURL
            skippedURLs = validation.skippedURLs
            initialError = validation.acceptedURL == nil ? validation.errors.first : nil
        }

        return ReaderLaunchContext(
            workerConfiguration: resolvedWorker.configuration,
            initialDocumentURL: initialURL,
            initialDocumentError: initialError,
            skippedCommandLineURLs: skippedURLs,
            ignoredCommandLineArguments: parsedCLI.ignoredArguments,
            infoBackendDirectoryFallback: resolvedWorker.infoBackendFallback
        )
    }

    /// Resolves only the subprocess ``WorkerConfiguration`` from ``ReaderLaunchOptions``,
    /// ensuring injected environment options are hermetic against live process overrides.
    static func resolveWorkerConfiguration(options: ReaderLaunchOptions) -> WorkerConfiguration {
        resolveWorkerConfigurationAndInfoFallback(options: options).configuration
    }

    private static func resolveWorkerConfigurationAndInfoFallback(
        options: ReaderLaunchOptions
    ) -> (configuration: WorkerConfiguration, infoBackendFallback: URL?) {
        let fileManager = FileManager.default
        let resolvedLibraryPath = resolveLibraryPath(options: options)
        let mergedAdditionalEnvironment = resolveAdditionalEnvironment(
            options: options,
            resolvedLibraryPath: resolvedLibraryPath
        )

        let resolvedBackendDir = resolveBackendDirectory(options: options)
        let resolvedPython = resolvePythonExecutable(
            options: options,
            backendDirectory: resolvedBackendDir,
            fileManager: fileManager
        )

        // Caramel-2 uses MLX in the local Python runtime on Apple Silicon.
        let useCaramelRuntime = mergedAdditionalEnvironment["PHONON_DEFAULT_SPEECH_MODEL"] == "naklecha/caramel-2"
            && resolvedPython.map { fileManager.isExecutableFile(atPath: $0.path) } == true
        if !useCaramelRuntime, let embedded = resolveEmbeddedWorker(
            options: options,
            resolvedLibraryPath: resolvedLibraryPath,
            mergedAdditionalEnvironment: mergedAdditionalEnvironment,
            fileManager: fileManager
        ) {
            return embedded
        }

        let config = WorkerConfiguration(
            backendDirectory: resolvedBackendDir,
            pythonExecutable: resolvedPython,
            libraryPath: resolvedLibraryPath,
            additionalEnvironment: mergedAdditionalEnvironment,
            gracefulShutdownTimeout: options.gracefulShutdownTimeout,
            terminateEscalationTimeout: options.terminateEscalationTimeout,
            maxRetainedStderrBytes: options.maxRetainedStderrBytes
        )
        return (config, nil)
    }

    private static func resolveEmbeddedWorker(
        options: ReaderLaunchOptions,
        resolvedLibraryPath: URL?,
        mergedAdditionalEnvironment: [String: String],
        fileManager: FileManager
    ) -> (configuration: WorkerConfiguration, infoBackendFallback: URL?)? {
        guard options.backendDirectoryOverride == nil,
              options.pythonExecutableOverride == nil,
              options.searchAnchors == nil,
              nonEmptyEnvironmentValue(BackendLocator.backendDirEnvironmentKey, in: options.environment) == nil,
              nonEmptyEnvironmentValue(BackendLocator.backendPythonEnvironmentKey, in: options.environment) == nil,
              !isTruthyEnvironmentFlag(BackendLocator.usePythonBackendEnvironmentKey, in: options.environment)
        else {
            return nil
        }

        let targetBundle: Bundle?
        let candidateBundleRoot: URL
        if let explicitBundleURL = options.bundleURL {
            candidateBundleRoot = normalizeDirectoryURL(explicitBundleURL)
            targetBundle = Bundle(url: explicitBundleURL)
        } else {
            targetBundle = .main
            candidateBundleRoot = normalizeDirectoryURL(Bundle.main.bundleURL)
        }

        var candidateWorkerURLs: [URL] = [
            candidateBundleRoot
                .appendingPathComponent("Contents/MacOS/\(WorkerConfiguration.embeddedWorkerExecutableName)")
                .standardizedFileURL,
        ]
        if options.bundleURL == nil,
           Bundle.main.bundleURL.pathExtension.lowercased() == "app",
           let mainExecURL = Bundle.main.executableURL
        {
            let siblingURL = URL(fileURLWithPath: mainExecURL.path)
                .standardizedFileURL
                .deletingLastPathComponent()
                .appendingPathComponent(WorkerConfiguration.embeddedWorkerExecutableName)
                .standardizedFileURL
            if !candidateWorkerURLs.contains(siblingURL) {
                candidateWorkerURLs.append(siblingURL)
            }
        }

        guard let embeddedWorkerURL = candidateWorkerURLs.first(where: { url in
            !isDirectory(url, fileManager: fileManager)
                && fileManager.fileExists(atPath: url.path)
                && fileManager.isExecutableFile(atPath: url.path)
        }) else {
            return nil
        }

        let macOSDir = embeddedWorkerURL.deletingLastPathComponent().standardizedFileURL
        var infoFallback: URL?
        if let targetBundle,
           let infoAnchor = bundleInfoBackendDirectoryAnchor(from: targetBundle),
           hasWorkerScript(in: infoAnchor, fileManager: fileManager)
        {
            infoFallback = infoAnchor
        }

        let resolvedGracefulTimeout = options.hasExplicitGracefulShutdownTimeout
            ? options.gracefulShutdownTimeout
            : max(
                options.gracefulShutdownTimeout,
                WorkerConfiguration.embeddedWorkerGracefulShutdownTimeout
            )
        let resolvedEscalationTimeout = options.hasExplicitTerminateEscalationTimeout
            ? options.terminateEscalationTimeout
            : max(
                options.terminateEscalationTimeout,
                WorkerConfiguration.embeddedWorkerTerminateEscalationTimeout
            )

        let config = WorkerConfiguration(
            backendDirectory: macOSDir,
            pythonExecutable: embeddedWorkerURL,
            libraryPath: resolvedLibraryPath,
            arguments: WorkerConfiguration.embeddedWorkerArguments,
            additionalEnvironment: mergedAdditionalEnvironment,
            gracefulShutdownTimeout: resolvedGracefulTimeout,
            terminateEscalationTimeout: resolvedEscalationTimeout,
            maxRetainedStderrBytes: options.maxRetainedStderrBytes
        )
        return (config, infoFallback)
    }

    private static func isTruthyEnvironmentFlag(_ key: String, in environment: [String: String]) -> Bool {
        guard let raw = nonEmptyEnvironmentValue(key, in: environment)?.lowercased() else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    /// Normalizes any directory URL with `isDirectory: true` after standardizing so relative
    /// path resolution against symlinks (e.g. `/tmp`) or non-existent directories never strips
    /// the last path component.
    static func normalizeDirectoryURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    /// `Info.plist` key embedded by `run_gui.sh` pointing to the source checkout's `backend/` directory
    /// so external `PHONON_BUILD_DIR` or relocated `/Applications` bundles locate `backend/` cleanly.
    public static let bundleBackendDirectoryInfoKey = "PhononBackendDirectory"

    private static let bundleBackendDirectoryPlaceholder = "__PHONON_BACKEND_DIR__"

    /// Default upward-search anchors for backend discovery, deliberately independent of the
    /// caller's current working directory.
    ///
    /// Precedence order (after explicit and `PHONON_BACKEND_DIR` overrides):
    /// 1. Bundle-relative upward search (`resourceURL`, `bundleURL`, `executableURL` parent)
    /// 2. `Bundle.infoDictionary?["PhononBackendDirectory"]` fallback embedded in `Info.plist`
    /// 3. `#filePath` source-checkout anchor (when `includeSourceFileAnchor` is `true`)
    /// 4. `argv[0]` executable directory
    public static func defaultSearchAnchors(
        bundle: Bundle = .main,
        executableArgument: String? = CommandLine.arguments.first,
        includeSourceFileAnchor: Bool = true
    ) -> [URL] {
        var anchors: [URL] = []
        if let resourceURL = bundle.resourceURL {
            anchors.append(URL(fileURLWithPath: resourceURL.path).standardizedFileURL)
        }
        anchors.append(URL(fileURLWithPath: bundle.bundleURL.path).standardizedFileURL)
        if let executableURL = bundle.executableURL {
            anchors.append(URL(fileURLWithPath: executableURL.path).standardizedFileURL.deletingLastPathComponent())
        }
        if let infoBackendAnchor = bundleInfoBackendDirectoryAnchor(from: bundle) {
            anchors.append(infoBackendAnchor)
        }
        if includeSourceFileAnchor {
            // Source-checkout anchor so `swift run` and Xcode dev runs find `backend/` from any cwd.
            let sourceFileURL = URL(fileURLWithPath: #filePath).standardizedFileURL
            anchors.append(sourceFileURL.deletingLastPathComponent())
            let resolvedSourceFileURL = sourceFileURL.resolvingSymlinksInPath().standardizedFileURL
            if resolvedSourceFileURL.path != sourceFileURL.path {
                anchors.append(resolvedSourceFileURL.deletingLastPathComponent())
            }
        }

        if let executableArgument {
            let trimmed = executableArgument.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
                let expanded = (trimmed as NSString).expandingTildeInPath
                anchors.append(URL(fileURLWithPath: expanded).standardizedFileURL.deletingLastPathComponent())
            }
        }
        return anchors
    }

    private static func bundleInfoBackendDirectoryAnchor(from bundle: Bundle) -> URL? {
        let rawValue = (bundle.infoDictionary?[bundleBackendDirectoryInfoKey] as? String)
            ?? (bundle.object(forInfoDictionaryKey: bundleBackendDirectoryInfoKey) as? String)
        guard let raw = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != bundleBackendDirectoryPlaceholder
        else {
            return nil
        }
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let bundleBase = normalizeDirectoryURL(bundle.bundleURL)
        return URL(fileURLWithPath: expanded, relativeTo: bundleBase).standardizedFileURL
    }

    private static let workerRelativeScript = "desktop_reader/worker.py"
    private static let defaultVenvPythonRelativePath = ".venv/bin/python"

    private static func resolveBackendDirectory(options: ReaderLaunchOptions) -> URL? {
        if let override = options.backendDirectoryOverride {
            return expandPathURL(override.path, relativeTo: options.currentDirectoryURL)
        }
        if let envDir = nonEmptyEnvironmentValue(
            BackendLocator.backendDirEnvironmentKey,
            in: options.environment
        ) {
            // Respect explicit PHONON_BACKEND_DIR strictly without falling back to repo discovery.
            return expandPathURL(envDir, relativeTo: options.currentDirectoryURL)
        }

        let targetBundle: Bundle
        if let bundleURL = options.bundleURL, let loadedBundle = Bundle(url: bundleURL) {
            targetBundle = loadedBundle
        } else {
            targetBundle = .main
        }
        let anchors = options.searchAnchors ?? defaultSearchAnchors(
            bundle: targetBundle,
            executableArgument: options.arguments.first
        )
        return discoverBackendDirectory(searchAnchors: anchors)
    }

    /// Safe upward directory search independent of caller cwd.
    ///
    /// Normalizes every anchor via `URL(fileURLWithPath:)` and stops strictly at `/` so
    /// bridged `CFURL`/`NSURL` instances (such as `Bundle.resourceURL`) can never loop into `/../..`.
    private static func discoverBackendDirectory(
        searchAnchors: [URL],
        fileManager: FileManager = .default
    ) -> URL? {
        var visited: Set<String> = []
        for rawAnchor in searchAnchors {
            let normalized = URL(fileURLWithPath: rawAnchor.path).standardizedFileURL
            if let found = searchUpwardForBackend(
                from: normalized,
                visited: &visited,
                fileManager: fileManager
            ) {
                return found
            }
        }
        return nil
    }

    private static func searchUpwardForBackend(
        from anchor: URL,
        visited: inout Set<String>,
        fileManager: FileManager
    ) -> URL? {
        var cursor = anchor.standardizedFileURL
        if !isDirectory(cursor, fileManager: fileManager) {
            cursor = cursor.deletingLastPathComponent().standardizedFileURL
        }

        var remainingSteps = 128
        while remainingSteps > 0 {
            remainingSteps -= 1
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

            if key == "/" || key.isEmpty {
                return nil
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == key || parent.path.hasPrefix("/..") {
                return nil
            }
            cursor = parent
        }
        return nil
    }

    private static func hasWorkerScript(in directory: URL, fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: directory.appendingPathComponent(workerRelativeScript).path)
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func resolvePythonExecutable(
        options: ReaderLaunchOptions,
        backendDirectory: URL?,
        fileManager: FileManager
    ) -> URL? {
        if let override = options.pythonExecutableOverride {
            return expandPathURL(override.path, relativeTo: options.currentDirectoryURL)
        }
        if let envPython = nonEmptyEnvironmentValue(
            BackendLocator.backendPythonEnvironmentKey,
            in: options.environment
        ) {
            let expanded = (envPython as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return URL(fileURLWithPath: expanded).standardizedFileURL
            }
            if expanded.contains("/") {
                let base = normalizeDirectoryURL(backendDirectory ?? options.currentDirectoryURL)
                return URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL
            }
            if let pathEnv = options.environment["PATH"] {
                for entry in pathEnv.split(separator: ":") where !entry.isEmpty {
                    let candidate = URL(fileURLWithPath: String(entry), isDirectory: true)
                        .appendingPathComponent(expanded)
                        .standardizedFileURL
                    if fileManager.isExecutableFile(atPath: candidate.path) {
                        return candidate
                    }
                }
            }
            let base = normalizeDirectoryURL(backendDirectory ?? options.currentDirectoryURL)
            return URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL
        }

        // Supply the deterministic default venv interpreter whenever a backend directory is resolved
        // so omitting PHONON_BACKEND_PYTHON in injected ReaderLaunchOptions.environment never leaks
        // live ProcessInfo.processInfo.environment overrides inside BackendLocator.
        if let backendDirectory {
            return normalizeDirectoryURL(backendDirectory)
                .appendingPathComponent(defaultVenvPythonRelativePath)
                .standardizedFileURL
        }
        return nil
    }

    private static func resolveLibraryPath(options: ReaderLaunchOptions) -> URL? {
        if let override = options.libraryPathOverride {
            return expandPathURL(override.path, relativeTo: options.currentDirectoryURL)
        }
        guard let envLibrary = nonEmptyEnvironmentValue(
            BackendLocator.libraryPathEnvironmentKey,
            in: options.environment
        ) else {
            return nil
        }
        return expandPathURL(envLibrary, relativeTo: options.currentDirectoryURL)
    }

    private static func resolveAdditionalEnvironment(
        options: ReaderLaunchOptions,
        resolvedLibraryPath: URL?
    ) -> [String: String] {
        var merged = options.additionalEnvironment
        let dedicatedKeys: Set<String> = [
            BackendLocator.backendDirEnvironmentKey,
            BackendLocator.backendPythonEnvironmentKey,
            BackendLocator.libraryPathEnvironmentKey,
        ]
        for (key, value) in options.environment where key.hasPrefix("PHONON_") && !dedicatedKeys.contains(key) {
            if merged[key] == nil {
                merged[key] = value
            }
        }
        // Explicitly clear PHONON_LIBRARY_PATH when omitted from injected options so BackendLocator
        // and worker.py cannot silently inherit a live ProcessInfo.processInfo.environment override.
        if resolvedLibraryPath == nil && merged[BackendLocator.libraryPathEnvironmentKey] == nil {
            merged[BackendLocator.libraryPathEnvironmentKey] = ""
        }
        return merged
    }

    private static func nonEmptyEnvironmentValue(
        _ key: String,
        in environment: [String: String]
    ) -> String? {
        guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    private static func expandPathURL(_ rawPath: String, relativeTo baseURL: URL) -> URL {
        let expanded = (rawPath as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let normalizedBase = normalizeDirectoryURL(baseURL)
        return URL(fileURLWithPath: expanded, relativeTo: normalizedBase).standardizedFileURL
    }
}
