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
}
