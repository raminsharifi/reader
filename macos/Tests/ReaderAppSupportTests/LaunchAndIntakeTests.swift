import Foundation
import ReaderAppSupport
import ReaderCore
import ReaderWorker
import Testing
import UniformTypeIdentifiers

@Suite("Launch Resolution & Document Intake")
struct LaunchAndIntakeTests {
    // MARK: - Command-Line Argument Parsing

    @Test("Ignores macOS LaunchServices, Xcode, and NSUserDefaults flags while preserving optional EPUB/PDF")
    func parsesCLIWhileIgnoringSystemFlags() {
        let cwd = URL(fileURLWithPath: "/tmp/reader-cwd", isDirectory: true)
        let parsed = CommandLineDocumentParser.parse(
            arguments: [
                "/Applications/PhononReader.app/Contents/MacOS/PhononReader",
                "-psn_0_987654",
                "-NSDocumentRevisionsDebugMode", "YES",
                "-AppleLanguages", "(en)",
                "-AppleLocale", "en_US",
                "-ApplePersistenceIgnoreState", "YES",
                "-com.apple.CoreData.SQLDebug", "1",
                "--ignored-option=true",
                "relative/book.epub",
            ],
            currentDirectoryURL: cwd
        )

        #expect(parsed.candidateDocumentURLs == [
            URL(fileURLWithPath: "/tmp/reader-cwd/relative/book.epub").standardizedFileURL,
        ])
        #expect(parsed.ignoredArguments.contains("-psn_0_987654"))
        #expect(parsed.ignoredArguments.contains("-NSDocumentRevisionsDebugMode"))
        #expect(parsed.ignoredArguments.contains("YES"))
        #expect(parsed.ignoredArguments.contains("(en)"))
    }

    @Test("System flags alone produce no initial document and no validation error")
    func systemFlagsAloneHaveNoDocumentOrError() {
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [
                    "PhononReader",
                    "-psn_0_42",
                    "-NSDocumentRevisionsDebugMode", "YES",
                    "-AppleLanguages", "(en-US)",
                ],
                environment: [:],
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.initialDocumentURL == nil)
        #expect(context.initialDocumentError == nil)
        #expect(context.skippedCommandLineURLs.isEmpty)
        #expect(context.ignoredCommandLineArguments.count == 5)
    }

    @Test("Expands tilde paths, file URLs, and handles end-of-options '--' separator")
    func expandsTildeFileURLAndDoubleDash() {
        let cwd = URL(fileURLWithPath: "/tmp/work", isDirectory: true)

        let tildeParsed = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "~/Books/novel.EPUB"],
            currentDirectoryURL: cwd
        )
        let expectedTilde = URL(fileURLWithPath: ("~/Books/novel.EPUB" as NSString).expandingTildeInPath).standardizedFileURL
        #expect(tildeParsed.candidateDocumentURLs == [expectedTilde])

        let fileURLParsed = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "file:///tmp/my%20paper.pdf"],
            currentDirectoryURL: cwd
        )
        #expect(fileURLParsed.candidateDocumentURLs == [URL(fileURLWithPath: "/tmp/my paper.pdf")])

        let dashParsed = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "--", "-prefixed.pdf"],
            currentDirectoryURL: cwd
        )
        #expect(dashParsed.candidateDocumentURLs == [URL(fileURLWithPath: "/tmp/work/-prefixed.pdf")])
    }

    @Test("Value-taking system flag does not consume an immediately following supported EPUB/PDF path")
    func systemFlagDoesNotSwallowSupportedDocument() {
        let parsed = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "-NSDebugSomething", "/tmp/direct.pdf"]
        )
        #expect(parsed.candidateDocumentURLs == [URL(fileURLWithPath: "/tmp/direct.pdf")])
    }

    @Test("Reports typed validation error when CLI positional argument is unsupported")
    func reportsUnsupportedCLIArgument() {
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader", "-NSDocumentRevisionsDebugMode", "YES", "/tmp/notes.txt"],
                environment: [:],
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.initialDocumentURL == nil)
        #expect(context.initialDocumentError == .unsupportedFileType(path: "/tmp/notes.txt", fileExtension: "txt"))
    }

    @Test("Multiple CLI positional documents select the first valid one and record skipped extras")
    func multipleCLIDocumentsPickFirstValid() {
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader", "/tmp/ignore.txt", "/tmp/first.epub", "/tmp/second.pdf"],
                environment: [:],
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.initialDocumentURL == URL(fileURLWithPath: "/tmp/first.epub"))
        #expect(context.initialDocumentError == nil)
        #expect(context.skippedCommandLineURLs == [
            URL(fileURLWithPath: "/tmp/ignore.txt"),
            URL(fileURLWithPath: "/tmp/second.pdf"),
        ])
    }

    // MARK: - Launch Overrides & CWD-Independent Backend Lookup

    @Test("Explicit overrides take precedence over environment variables")
    func explicitOverridesBeatEnvironment() {
        let options = ReaderLaunchOptions(
            arguments: ["PhononReader"],
            environment: [
                BackendLocator.backendDirEnvironmentKey: "/env/backend",
                BackendLocator.backendPythonEnvironmentKey: "/env/python",
                BackendLocator.libraryPathEnvironmentKey: "/env/library.json",
                "PHONON_MODEL_DIR": "/env/models",
            ],
            currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
            backendDirectoryOverride: URL(fileURLWithPath: "/override/backend"),
            pythonExecutableOverride: URL(fileURLWithPath: "/override/python"),
            libraryPathOverride: URL(fileURLWithPath: "/override/library.json"),
            searchAnchors: []
        )

        let context = ReaderLaunchResolver.resolve(
            options: options,
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.workerConfiguration.backendDirectory == URL(fileURLWithPath: "/override/backend"))
        #expect(context.workerConfiguration.pythonExecutable == URL(fileURLWithPath: "/override/python"))
        #expect(context.workerConfiguration.libraryPath == URL(fileURLWithPath: "/override/library.json"))
        #expect(context.workerConfiguration.additionalEnvironment["PHONON_MODEL_DIR"] == "/env/models")
    }

    @Test("Environment overrides PHONON_BACKEND_DIR, PHONON_BACKEND_PYTHON, PHONON_LIBRARY_PATH are honored")
    func environmentOverridesHonored() {
        let cwd = URL(fileURLWithPath: "/tmp/launch-base", isDirectory: true)
        let options = ReaderLaunchOptions(
            arguments: ["PhononReader"],
            environment: [
                BackendLocator.backendDirEnvironmentKey: "custom-backend",
                BackendLocator.backendPythonEnvironmentKey: "venv/bin/python3",
                BackendLocator.libraryPathEnvironmentKey: "~/custom/library.json",
            ],
            currentDirectoryURL: cwd,
            searchAnchors: []
        )

        let context = ReaderLaunchResolver.resolve(
            options: options,
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.workerConfiguration.backendDirectory == URL(fileURLWithPath: "/tmp/launch-base/custom-backend"))
        #expect(
            context.workerConfiguration.pythonExecutable
                == URL(fileURLWithPath: "/tmp/launch-base/custom-backend/venv/bin/python3")
        )
        let expectedLib = URL(fileURLWithPath: ("~/custom/library.json" as NSString).expandingTildeInPath).standardizedFileURL
        #expect(context.workerConfiguration.libraryPath == expectedLib)
    }

    @Test("Backend discovery succeeds independently of caller cwd via search anchors")
    func backendDiscoveryIndependentOfCWD() throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "BackendDiscovery")
        defer { workspace.cleanup() }

        let fakeBackend = workspace.rootURL.appendingPathComponent("backend/desktop_reader", isDirectory: true)
        let fakeAppBundle = workspace.rootURL.appendingPathComponent("macos/build/PhononReader.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBackend, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppBundle, withIntermediateDirectories: true)
        try "# stub worker".write(
            to: fakeBackend.appendingPathComponent("worker.py"),
            atomically: true,
            encoding: .utf8
        )

        // Deliberately point currentDirectoryURL at `/` while anchoring search inside the built bundle tree.
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader"],
                environment: [:],
                currentDirectoryURL: URL(fileURLWithPath: "/", isDirectory: true),
                searchAnchors: [fakeAppBundle]
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(
            context.workerConfiguration.backendDirectory?.standardizedFileURL.path
                == workspace.rootURL.appendingPathComponent("backend").standardizedFileURL.path
        )
    }

    @Test("Explicit nonexistent PHONON_BACKEND_DIR does not silently fall back to anchor discovery")
    func brokenBackendEnvDoesNotFallBack() throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "BrokenBackendEnv")
        defer { workspace.cleanup() }

        let fakeBackend = workspace.rootURL.appendingPathComponent("backend/desktop_reader", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBackend, withIntermediateDirectories: true)
        try "# stub".write(to: fakeBackend.appendingPathComponent("worker.py"), atomically: true, encoding: .utf8)

        let missingDir = workspace.fileURL("does-not-exist")
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader"],
                environment: [BackendLocator.backendDirEnvironmentKey: missingDir.path],
                searchAnchors: [workspace.rootURL]
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.workerConfiguration.backendDirectory == missingDir.standardizedFileURL)
    }

    @Test("Upward search with bridged Bundle URLs terminates cleanly at root without looping")
    func bridgedBundleAnchorTerminatesAtRoot() {
        let bridgedAnchors = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0 }
        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader"],
                environment: [:],
                currentDirectoryURL: URL(fileURLWithPath: "/", isDirectory: true),
                searchAnchors: bridgedAnchors
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(context.workerConfiguration.backendDirectory == nil)
        #expect(context.discoveredBackendDirectory == nil)
    }

    @Test("Normalizes non-directory currentDirectoryURL (symlink /tmp and nonexistent path) for relative CLI and env overrides")
    func normalizesWorkingDirectoryURLWithoutIsDirectoryFlag() {
        // On macOS, `/tmp` is a symlink so `URL(fileURLWithPath: "/tmp")` has `hasDirectoryPath == false`.
        let symlinkCWD = URL(fileURLWithPath: "/tmp")
        let nonexistentCWD = URL(fileURLWithPath: "/nonexistent-phonon-cwd-dir")

        let parsedFromTmp = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "book.epub"],
            currentDirectoryURL: symlinkCWD
        )
        #expect(parsedFromTmp.candidateDocumentURLs == [URL(fileURLWithPath: "/tmp/book.epub")])

        let parsedFromNonexistent = CommandLineDocumentParser.parse(
            arguments: ["PhononReader", "nested/paper.pdf"],
            currentDirectoryURL: nonexistentCWD
        )
        #expect(
            parsedFromNonexistent.candidateDocumentURLs
                == [URL(fileURLWithPath: "/nonexistent-phonon-cwd-dir/nested/paper.pdf")]
        )

        let tmpContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader", "novel.epub"],
                environment: [
                    BackendLocator.backendDirEnvironmentKey: "my-backend",
                    BackendLocator.backendPythonEnvironmentKey: "venv/bin/python",
                    BackendLocator.libraryPathEnvironmentKey: "data/library.json",
                ],
                currentDirectoryURL: symlinkCWD,
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(tmpContext.initialDocumentURL == URL(fileURLWithPath: "/tmp/novel.epub"))
        #expect(tmpContext.workerConfiguration.backendDirectory == URL(fileURLWithPath: "/tmp/my-backend"))
        #expect(tmpContext.workerConfiguration.pythonExecutable == URL(fileURLWithPath: "/tmp/my-backend/venv/bin/python"))
        #expect(tmpContext.workerConfiguration.libraryPath == URL(fileURLWithPath: "/tmp/data/library.json"))

        let nonexistentContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader", "guide.pdf"],
                environment: [
                    BackendLocator.backendDirEnvironmentKey: "backend-rel",
                    BackendLocator.libraryPathEnvironmentKey: "lib.json",
                ],
                currentDirectoryURL: nonexistentCWD,
                searchAnchors: []
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(nonexistentContext.initialDocumentURL == URL(fileURLWithPath: "/nonexistent-phonon-cwd-dir/guide.pdf"))
        #expect(
            nonexistentContext.workerConfiguration.backendDirectory
                == URL(fileURLWithPath: "/nonexistent-phonon-cwd-dir/backend-rel")
        )
        #expect(
            nonexistentContext.workerConfiguration.libraryPath
                == URL(fileURLWithPath: "/nonexistent-phonon-cwd-dir/lib.json")
        )
    }

    @Test("Injected ReaderLaunchOptions.environment is hermetic against ambient PHONON_* overrides in BackendLocator")
    func injectedEnvironmentIsHermeticAgainstAmbientProcessEnv() throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "HermeticEnv")
        defer { workspace.cleanup() }

        let backendDir = workspace.rootURL.appendingPathComponent("backend", isDirectory: true)
        let workerDir = backendDir.appendingPathComponent("desktop_reader", isDirectory: true)
        let venvBinDir = backendDir.appendingPathComponent(".venv/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: workerDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: venvBinDir, withIntermediateDirectories: true)
        try "# stub".write(to: workerDir.appendingPathComponent("worker.py"), atomically: true, encoding: .utf8)

        let venvPython = venvBinDir.appendingPathComponent("python")
        try "#!/bin/sh\nexit 0\n".write(to: venvPython, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: venvPython.path)

        let context = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: ["PhononReader"],
                environment: [:],
                searchAnchors: [workspace.rootURL]
            ),
            validator: SyntacticDocumentIntakeValidator()
        )

        #expect(context.discoveredBackendDirectory == backendDir.standardizedFileURL)
        #expect(context.workerConfiguration.pythonExecutable == venvPython.standardizedFileURL)
        #expect(context.workerConfiguration.libraryPath == nil)
        #expect(context.workerConfiguration.additionalEnvironment[BackendLocator.libraryPathEnvironmentKey] == "")

        // Even if the live process environment defines conflicting PHONON_* overrides,
        // BackendLocator.resolveLaunch uses only the hermetic resolved configuration.
        let ambientEnv: [String: String] = [
            BackendLocator.backendDirEnvironmentKey: "/ambient/wrong-backend",
            BackendLocator.backendPythonEnvironmentKey: "/ambient/wrong-python",
            BackendLocator.libraryPathEnvironmentKey: "/ambient/wrong-library.json",
        ]
        let resolvedLaunch = try BackendLocator.resolveLaunch(
            configuration: context.workerConfiguration,
            processEnvironment: ambientEnv
        )
        #expect(resolvedLaunch.backendDirectory == backendDir.standardizedFileURL)
        #expect(resolvedLaunch.pythonExecutable == venvPython.standardizedFileURL)
        #expect(resolvedLaunch.environment[BackendLocator.libraryPathEnvironmentKey] == "")
    }

    // MARK: - FileSystem Validation & Intake Adapters

    @Test("FileSystemDocumentIntakeValidator validates schemes, extensions, existence, directories, and symlinks")
    func fileSystemValidatorChecksAllCases() throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "FSValidator")
        defer { workspace.cleanup() }

        let validator = FileSystemDocumentIntakeValidator()

        // Non-file URL
        let remoteURL = URL(string: "https://example.com/book.epub")!
        #expect(validator.validate(remoteURL) == .failure(.unsupportedURL(remoteURL.absoluteString)))

        // Valid existing EPUB & PDF
        let epubURL = workspace.fileURL("valid.epub")
        let pdfURL = workspace.fileURL("valid.PDF")
        try Data("epub".utf8).write(to: epubURL)
        try Data("pdf".utf8).write(to: pdfURL)
        #expect(validator.validate(epubURL) == .success(epubURL.standardizedFileURL))
        #expect(validator.validate(pdfURL) == .success(pdfURL.standardizedFileURL))

        // Unsupported file type
        let txtURL = workspace.fileURL("notes.txt")
        try Data("hello".utf8).write(to: txtURL)
        #expect(validator.validate(txtURL) == .failure(.unsupportedFileType(path: txtURL.path, fileExtension: "txt")))

        // Non-existent supported file
        let missingURL = workspace.fileURL("missing.epub")
        #expect(validator.validate(missingURL) == .failure(.fileNotFound(path: missingURL.path)))

        // Directory masquerading with .epub extension
        let dirURL = workspace.fileURL("folder.epub")
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        #expect(validator.validate(dirURL) == .failure(.directoryNotSupported(path: dirURL.path)))

        // Symlink without extension pointing to a valid .epub
        let symlinkURL = workspace.fileURL("latest-book")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: epubURL)
        #expect(validator.validate(symlinkURL) == .success(symlinkURL.standardizedFileURL))

        // Security-scoped symlink starts access on the original URL before resolving and balances stop.
        let spySymlink = SpyScopedNSURL(fileURLWithPath: symlinkURL.path)
        let spyResult = validator.validate(spySymlink as URL)
        #expect(spyResult == .success(symlinkURL.standardizedFileURL))
        #expect(spySymlink.startCount == 1)
        #expect(spySymlink.stopCount == 1)
        #expect(spySymlink.activeCount == 0)
        #expect(spySymlink.recordedEvents == ["start", "stop"])
    }

    @Test("File importer cancellation does not record an error while real errors are reported")
    @MainActor
    func fileImporterCancellationAndErrors() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let cancelled = await session.handleFileImporterResult(.failure(CocoaError(.userCancelled)))
        #expect(cancelled == .cancelled)
        #expect(session.lastIntakeError == nil)

        let emptyMulti = await session.handleFileImporterResults(.success([]))
        #expect(emptyMulti == .cancelled)
        #expect(session.lastIntakeError == nil)

        struct SampleImporterError: LocalizedError {
            var errorDescription: String? { "Permission denied by sandbox." }
        }
        let failed = await session.handleFileImporterResult(.failure(SampleImporterError()))
        #expect(failed == .rejected(.importerFailed(message: "Permission denied by sandbox.")))
        #expect(session.lastIntakeError == .importerFailed(message: "Permission denied by sandbox."))

        let validURL = URL(fileURLWithPath: "/tmp/imported.epub")
        let imported = await session.handleFileImporterResult(.success(validURL))
        #expect(imported == .accepted(url: validURL, skippedURLs: [], skippedErrors: []))
        #expect(session.lastIntakeError == nil)
        #expect(session.appModel.document.activeDocument?.path == validURL.path)
    }

    @Test("SwiftUI URL drop accepts mixed batches with a valid document and rejects unsupported batches")
    @MainActor
    func swiftUIDropURLIntake() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let unsupported = [URL(fileURLWithPath: "/tmp/readme.md")]
        #expect(session.handleDroppedURLs(unsupported) == false)
        #expect(session.lastIntakeError == .unsupportedFileType(path: "/tmp/readme.md", fileExtension: "md"))

        let mixed = [
            URL(fileURLWithPath: "/tmp/readme.md"),
            URL(fileURLWithPath: "/tmp/dropped.pdf"),
            URL(fileURLWithPath: "/tmp/second.epub"),
        ]
        #expect(session.handleDroppedURLs(mixed) == true)
        await session.waitForPendingIntake()

        #expect(session.lastIntakeError == nil)
        #expect(session.appModel.document.activeDocument?.path == "/tmp/dropped.pdf")
    }

    @Test("SwiftUI NSItemProvider drop extracts file-URL Data payloads and opens the document")
    @MainActor
    func swiftUIDropItemProviderIntake() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        let targetURL = URL(fileURLWithPath: "/tmp/provider-book.epub")
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { completion in
            completion(targetURL.dataRepresentation, nil)
            return nil
        }

        #expect(ReaderAppSession.canAcceptDrop(providers: [provider]) == true)
        #expect(session.handleDroppedItemProviders([provider]) == true)
        await session.waitForPendingIntake()

        #expect(session.lastIntakeError == nil)
        #expect(session.appModel.document.activeDocument?.path == targetURL.path)

        // Plain-text provider is rejected cleanly.
        let textProvider = NSItemProvider(object: "just plain text" as NSString)
        #expect(ReaderAppSession.canAcceptDrop(providers: [textProvider]) == false)
        #expect(session.handleDroppedItemProviders([textProvider]) == false)
        #expect(session.lastIntakeError != nil)
    }

    @Test("Completed drop-provider task is pruned from task registry so NSItemProvider is released immediately")
    @MainActor
    func completedDropTaskReleasesItemProvider() async {
        let backend = MockReaderBackend()
        let playback = MockPlaybackService()
        let session = ReaderAppSession(
            services: ReaderServices(backend: backend, playback: playback),
            validator: SyntacticDocumentIntakeValidator()
        )
        await session.start()

        weak var weakProvider: NSItemProvider?
        do {
            let targetURL = URL(fileURLWithPath: "/tmp/released-provider.epub")
            let provider = NSItemProvider()
            provider.registerDataRepresentation(
                forTypeIdentifier: UTType.fileURL.identifier,
                visibility: .all
            ) { completion in
                completion(targetURL.dataRepresentation, nil)
                return nil
            }
            weakProvider = provider
            #expect(session.handleDroppedItemProviders([provider]) == true)
        }

        await session.waitForPendingIntake()
        // Allow a turn for deferred cleanup / autorelease draining.
        await Task.yield()

        #expect(session.appModel.document.activeDocument?.path == "/tmp/released-provider.epub")
        #expect(weakProvider == nil)
    }

    // MARK: - Embedded Rust Worker Auto-Discovery in Standalone .app Bundle

    @Test("Bundled Contents/MacOS/phonon-engine-worker is auto-discovered standalone with zero Python dependency unless Python/explicit overrides are requested")
    func embeddedWorkerAutoDiscoveryAndOverridePrecedence() throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "EmbeddedWorkerBundle")
        defer { workspace.cleanup() }

        let appBundleURL = workspace.rootURL.appendingPathComponent("phonon-reader.app", isDirectory: true)
        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")
        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>local.phonon.test-standalone</string>
            <key>CFBundleExecutable</key>
            <string>phonon-reader</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
        </dict>
        </plist>
        """
        try plistXML.write(to: infoPlistURL, atomically: true, encoding: .utf8)

        let mainExecURL = macOSDir.appendingPathComponent("phonon-reader")
        let embeddedWorkerURL = macOSDir.appendingPathComponent(WorkerConfiguration.embeddedWorkerExecutableName)
        for binURL in [mainExecURL, embeddedWorkerURL] {
            try "#!/bin/sh\nexit 0\n".write(to: binURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
        }

        // 1. Standalone bundle without Python/backend resolves embedded phonon-engine-worker directly!
        let standaloneContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [mainExecURL.path],
                environment: [:],
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                bundleURL: appBundleURL
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(standaloneContext.workerConfiguration.backendDirectory == macOSDir.standardizedFileURL)
        #expect(standaloneContext.workerConfiguration.pythonExecutable == embeddedWorkerURL.standardizedFileURL)
        #expect(standaloneContext.workerConfiguration.arguments == WorkerConfiguration.embeddedWorkerArguments)
        #expect(standaloneContext.discoveredBackendDirectory == macOSDir.standardizedFileURL)
        #expect(standaloneContext.workerConfiguration.gracefulShutdownTimeout >= .seconds(6))
        #expect(standaloneContext.workerConfiguration.terminateEscalationTimeout >= .seconds(3))

        // Explicit caller-supplied test timeouts on ReaderLaunchOptions are still respected verbatim
        let customTimeoutContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [mainExecURL.path],
                environment: [:],
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                gracefulShutdownTimeout: .milliseconds(220),
                terminateEscalationTimeout: .milliseconds(180),
                bundleURL: appBundleURL
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(customTimeoutContext.workerConfiguration.pythonExecutable == embeddedWorkerURL.standardizedFileURL)
        #expect(customTimeoutContext.workerConfiguration.gracefulShutdownTimeout == .milliseconds(220))
        #expect(customTimeoutContext.workerConfiguration.terminateEscalationTimeout == .milliseconds(180))

        // Verify BackendLocator.resolveLaunch succeeds with zero Python/.venv/worker.py on disk!
        let resolvedLaunch = try BackendLocator.resolveLaunch(
            configuration: standaloneContext.workerConfiguration,
            processEnvironment: [:]
        )
        #expect(resolvedLaunch.backendDirectory == macOSDir.standardizedFileURL)
        #expect(resolvedLaunch.pythonExecutable == embeddedWorkerURL.standardizedFileURL)
        #expect(resolvedLaunch.arguments == ["--worker"])
        #expect(resolvedLaunch.environment[BackendLocator.binaryIPCEnvironmentKey] == "1")

        // 2. Explicit PHONON_USE_PYTHON_BACKEND=1 or custom searchAnchors or PHONON_BACKEND_DIR bypasses embedded worker
        let fakePythonBackend = workspace.rootURL.appendingPathComponent("python-backend", isDirectory: true)
        let fakeWorkerModuleDir = fakePythonBackend.appendingPathComponent("desktop_reader", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeWorkerModuleDir, withIntermediateDirectories: true)
        try "# python worker".write(
            to: fakeWorkerModuleDir.appendingPathComponent("worker.py"),
            atomically: true,
            encoding: .utf8
        )

        let envDirOverrideContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [mainExecURL.path],
                environment: [BackendLocator.backendDirEnvironmentKey: fakePythonBackend.path],
                bundleURL: appBundleURL
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(envDirOverrideContext.workerConfiguration.backendDirectory == fakePythonBackend.standardizedFileURL)
        #expect(envDirOverrideContext.workerConfiguration.arguments == WorkerConfiguration.defaultArguments)

        let customAnchorsContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [mainExecURL.path],
                environment: [:],
                searchAnchors: [fakePythonBackend],
                bundleURL: appBundleURL
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(customAnchorsContext.workerConfiguration.backendDirectory == fakePythonBackend.standardizedFileURL)
        #expect(customAnchorsContext.workerConfiguration.arguments == WorkerConfiguration.defaultArguments)

        let optInPythonContext = ReaderLaunchResolver.resolve(
            options: ReaderLaunchOptions(
                arguments: [mainExecURL.path],
                environment: [BackendLocator.usePythonBackendEnvironmentKey: "1"],
                bundleURL: appBundleURL
            ),
            validator: SyntacticDocumentIntakeValidator()
        )
        #expect(optInPythonContext.workerConfiguration.arguments == WorkerConfiguration.defaultArguments)
        #expect(optInPythonContext.workerConfiguration.pythonExecutable != embeddedWorkerURL.standardizedFileURL)
    }

    @Test("Bundled phonon-engine-worker grants >= 6s graceful shutdown budget and completes 1.2s remote SSH CUDA teardown cleanly on session.shutdown()")
    @MainActor
    func bundledEmbeddedWorkerCompletesSlowRemoteSshTeardownOnShutdown() async throws {
        let workspace = try TemporaryAppSupportWorkspace(prefix: "EmbeddedSlowSshShutdown")
        defer { workspace.cleanup() }

        let appBundleURL = workspace.rootURL.appendingPathComponent("phonon-reader.app", isDirectory: true)
        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>local.phonon.test-slow-ssh-shutdown</string>
            <key>CFBundleExecutable</key>
            <string>phonon-reader</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
        </dict>
        </plist>
        """
        try plistXML.write(
            to: contentsURL.appendingPathComponent("Info.plist"),
            atomically: true,
            encoding: .utf8
        )

        let mainExecURL = macOSDir.appendingPathComponent("phonon-reader")
        try "#!/bin/sh\nexit 0\n".write(to: mainExecURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mainExecURL.path)

        // Simulate a remote CUDA session directory whose SSH teardown over WAN takes 1.2s (> 500ms) on stdin EOF.
        let simulatedRemoteDir = workspace.rootURL.appendingPathComponent("remote-cuda-session-1200ms", isDirectory: true)
        try FileManager.default.createDirectory(at: simulatedRemoteDir, withIntermediateDirectories: true)
        try Data("ephemeral".utf8).write(to: simulatedRemoteDir.appendingPathComponent("server.pid"))

        let cleanupMarkerURL = workspace.fileURL("ssh-cleanup-completed.marker")
        let embeddedWorkerURL = macOSDir.appendingPathComponent(WorkerConfiguration.embeddedWorkerExecutableName)
        let workerScript = """
        #!/usr/bin/env python3
        import json, shutil, sys, time

        REMOTE_DIR = \(String(reflecting: simulatedRemoteDir.path))
        CLEANUP_MARKER = \(String(reflecting: cleanupMarkerURL.path))

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            req = json.loads(line)
            req_id = req["id"]
            op = req["op"]
            if op == "init":
                reply = {
                    "id": req_id,
                    "result": {
                        "preferences": {
                            "theme": "dark",
                            "font_size": 16,
                            "voice": "Easton",
                            "speed": 1.0,
                            "volume": 1.0,
                            "auto_advance_sections": True,
                            "auto_ocr_scanned_pdf": False,
                            "pdf_view_mode": "split",
                        },
                        "recent": [],
                        "ocr_engines": ["macos_vision"],
                        "weights_ready": True,
                        "selected_model_cached": True,
                    },
                }
            else:
                reply = {"id": req_id, "result": {}}
            sys.stdout.write(json.dumps(reply) + "\\n")
            sys.stdout.flush()

        # Simulate 1.2s WAN SSH teardown after stdin EOF (> old 500ms default timeout).
        time.sleep(1.2)
        shutil.rmtree(REMOTE_DIR, ignore_errors=True)
        with open(CLEANUP_MARKER, "w", encoding="utf-8") as handle:
            handle.write("PHONON_CUDA_CLEANED\\n")
        """
        try workerScript.write(to: embeddedWorkerURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: embeddedWorkerURL.path)

        let launchOptions = ReaderLaunchOptions(
            arguments: [mainExecURL.path],
            environment: [
                BackendLocator.libraryPathEnvironmentKey: workspace.libraryURL.path,
            ],
            currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
            bundleURL: appBundleURL
        )

        let session = ReaderAppSession(
            launchOptions: launchOptions,
            audioOutput: SilentTestAudioOutput()
        )
        #expect(session.launchContext.workerConfiguration.gracefulShutdownTimeout >= .seconds(6))
        #expect(session.launchContext.workerConfiguration.terminateEscalationTimeout >= .seconds(3))

        await session.start()
        #expect(session.appModel.isWorkerReady == true)
        #expect(FileManager.default.fileExists(atPath: simulatedRemoteDir.path))

        let outcome = await session.shutdown()
        #expect(outcome == .completed(abortedActiveExport: false))
        #expect(!FileManager.default.fileExists(atPath: simulatedRemoteDir.path))
        #expect(FileManager.default.fileExists(atPath: cleanupMarkerURL.path))
    }
}
