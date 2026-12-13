import AppKit
import Foundation
import ReaderAppSupport
import ReaderAudio
import ReaderCore
import ReaderDesign
@testable import ReaderShellUI
import ReaderSpeechUI
import ReaderState
import ReaderWorker
import SwiftUI
import Testing

extension ReaderShellUITestSuites {
    @Suite("CUDA SSH vs Mac Hardware Compute Prompt & Embedded Worker Integration", .serialized)
    @MainActor
    struct ReaderCudaComputeTests {
        private static func makeIsolatedUserDefaults() -> (UserDefaults, String) {
            let suiteName = "local.phonon.tests.cuda.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName) ?? .standard
            defaults.removePersistentDomain(forName: suiteName)
            return (defaults, suiteName)
        }

        private static func repositoryRootURL() -> URL {
            URL(fileURLWithPath: #filePath)
                .resolvingSymlinksInPath()
                .deletingLastPathComponent() // ReaderShellUITests
                .deletingLastPathComponent() // Tests
                .deletingLastPathComponent() // macos
                .deletingLastPathComponent() // repository root
                .standardizedFileURL
        }

        private static func locateEmbeddedWorkerBinary() throws -> URL {
            let repoRoot = repositoryRootURL()
            let candidates = [
                repoRoot.appendingPathComponent("gpui/target/release/phonon-engine-worker"),
                repoRoot.appendingPathComponent("gpui/target/debug/phonon-engine-worker"),
                repoRoot.appendingPathComponent("macos/build/phonon-reader.app/Contents/MacOS/phonon-engine-worker"),
            ]
            if let existing = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
                return existing.standardizedFileURL
            }
            throw CocoaError(.fileNoSuchFile)
        }

        @Test("1. First-launch CUDA prompt waits until launch intro finishes, latches UserDefaults when answered, and never interrupts subsequent launches")
        func firstLaunchPromptLifecycleAndLatching() async throws {
            let (defaults, suiteName) = Self.makeIsolatedUserDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let backend1 = CudaControllableMockBackend()
            let session1 = ReaderAppSession(
                services: ReaderServices(backend: backend1, playback: SilentShellMockPlayback()),
                validator: SyntacticDocumentIntakeValidator()
            )
            let shell1 = ReaderShellModel(
                session: session1,
                showsLaunchIntro: true,
                promptsForCudaOnFirstLaunch: true,
                userDefaults: defaults
            )
            defer { shell1.cancelPendingTasks() }

            await shell1.startSessionIfNeeded()
            #expect(shell1.appModel.isWorkerReady)
            // While launch intro is still active, CUDA prompt must NOT cover or interrupt the intro!
            #expect(shell1.isLaunchIntroActive)
            #expect(!shell1.isCudaComputeSheetPresented)
            #expect(!shell1.hasAnsweredCudaPrompt)

            // As soon as the launch intro finishes or is skipped, the CUDA prompt presents automatically!
            shell1.dismissLaunchIntro()
            #expect(!shell1.isLaunchIntroActive)
            #expect(shell1.isCudaComputeSheetPresented)

            // Selecting Option B ("No CUDA — Use This Mac's Hardware") closes the sheet and latches UserDefaults.
            await shell1.useMacLocalHardwareAsync()
            #expect(!shell1.isCudaComputeSheetPresented)
            #expect(shell1.hasAnsweredCudaPrompt)
            #expect(!shell1.isRemoteComputeActive)
            _ = await session1.shutdown()

            // Subsequent launch sharing the same UserDefaults does NOT re-present the prompt!
            let backend2 = CudaControllableMockBackend()
            let session2 = ReaderAppSession(
                services: ReaderServices(backend: backend2, playback: SilentShellMockPlayback()),
                validator: SyntacticDocumentIntakeValidator()
            )
            let shell2 = ReaderShellModel(
                session: session2,
                showsLaunchIntro: false,
                promptsForCudaOnFirstLaunch: true,
                userDefaults: defaults
            )
            defer { shell2.cancelPendingTasks() }

            await shell2.startSessionIfNeeded()
            #expect(shell2.appModel.isWorkerReady)
            #expect(!shell2.isCudaComputeSheetPresented)
            _ = await session2.shutdown()
        }

        @Test("2. Hosted ReaderCudaComputeSheet and header Compute pill validate SSH targets, report live SSH phases, connect, and disconnect back to Mac hardware")
        func hostedCudaComputeSheetConnectProgressAndDisconnect() async throws {
            let (defaults, suiteName) = Self.makeIsolatedUserDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let connectGate = CudaAsyncGate()
            let backend = CudaControllableMockBackend(connectGate: connectGate)
            let session = ReaderAppSession(
                services: ReaderServices(backend: backend, playback: SilentShellMockPlayback()),
                validator: SyntacticDocumentIntakeValidator()
            )
            let shell = ReaderShellModel(
                session: session,
                showsLaunchIntro: false,
                promptsForCudaOnFirstLaunch: false,
                userDefaults: defaults
            )
            defer { shell.cancelPendingTasks() }

            await shell.startSessionIfNeeded()

            let windowHost = ShellHostedWindow(
                rootView: ReaderWindowView(
                    shellModel: shell,
                    autoStartSession: false,
                    applyPreferredColorScheme: false
                ),
                size: NSSize(width: 1080, height: 700)
            )
            defer { windowHost.close() }
            windowHost.layoutAndSettle(passes: 4)

            // Header Compute pill button is accessible in the reader chrome
            #expect(shell.computeHeaderButtonTitle == "Compute…")
            #expect(windowHost.accessibilityElement(identifier: ShellAccessibilityID.computeHeaderButton) != nil)
            #expect(windowHost.pressAccessibilityElement(identifier: ShellAccessibilityID.computeHeaderButton))
            #expect(shell.isCudaComputeSheetPresented)

            // Host ReaderCudaComputeSheet directly to verify validation, progress card, and controls
            let sheetHost = ShellHostedWindow(
                rootView: ReaderCudaComputeSheet(shellModel: shell)
                    .readerTheme(.dark, fontSize: 16, applyPreferredColorScheme: false),
                size: NSSize(width: 580, height: 520)
            )
            defer { sheetHost.close() }
            sheetHost.layoutAndSettle(passes: 3)

            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaSheetTitle) != nil)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaAddressField) != nil)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaUseMacHardwareButton) != nil)

            // Invalid scheme shows inline validation message and blocks connection
            shell.cudaAddressDraft = "ftp://invalid.example.net"
            sheetHost.layoutAndSettle(passes: 2)
            #expect(shell.cudaAddressValidationError == ReaderError.invalidBackendURL("ftp://invalid.example.net"))
            #expect(!shell.canConnectRemoteCuda)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaAddressValidation) != nil)

            // Valid SSH target enables Connect & streams SSH bootstrap phases
            shell.cudaAddressDraft = "ubuntu@gpu-workstation.lan:2222"
            sheetHost.layoutAndSettle(passes: 2)
            #expect(shell.cudaAddressValidationError == nil)
            #expect(shell.canConnectRemoteCuda)

            let connectTask = Task { @MainActor in
                await shell.connectRemoteCudaAsync()
            }
            await connectGate.waitUntilArrived()
            let sawProgress = await shellWaitUntil {
                shell.appModel.speechSettings.isConfiguring
                    && shell.appModel.speechSettings.configurationProgress?.phase == ModelConfigurationPhase.forwardingTunnel
            }
            #expect(sawProgress)
            sheetHost.layoutAndSettle(passes: 2)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaProgressCard) != nil)
            #expect(shell.appModel.speechSettings.progressMessage?.contains("SSH") == true)

            await connectGate.open()
            await connectTask.value

            #expect(!shell.isCudaComputeSheetPresented)
            #expect(shell.hasAnsweredCudaPrompt)
            #expect(shell.isRemoteCudaSSHActive)
            #expect(shell.activeComputeAddress == "ubuntu@gpu-workstation.lan:2222")
            #expect(shell.computeHeaderButtonTitle == "CUDA SSH")

            // Re-open sheet while connected -> shows Active Status Card + "Disconnect & Clean Up Remote CUDA"
            shell.presentCudaComputeSheet()
            sheetHost.layoutAndSettle(passes: 3)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaActiveStatusCard) != nil)
            #expect(sheetHost.accessibilityElement(identifier: ShellAccessibilityID.cudaDisconnectButton) != nil)

            await shell.disconnectAndCleanupRemoteCudaAsync()
            #expect(!shell.isRemoteCudaSSHActive)
            #expect(!shell.isRemoteComputeActive)
            #expect(shell.activeComputeAddress.isEmpty)
            #expect(shell.computeHeaderButtonTitle == "Compute…")

            let recorded = await backend.recordedConfigureRequests
            #expect(recorded == [
                ConfigureSpeechRequest(backend: "ubuntu@gpu-workstation.lan:2222", repo: ""),
                ConfigureSpeechRequest(backend: "", repo: ""),
            ])

            _ = await session.shutdown()
        }

        @Test("3. Standalone bundled phonon-engine-worker boots with zero Python, tunnels CUDA speech over fake-ssh, and cleans up remote /tmp/phonon-cuda-server-* on disconnect and quit")
        func realBundledEmbeddedWorkerSshTunnelSynthesisAndRemoteCleanup() async throws {
            let workerBinary = try Self.locateEmbeddedWorkerBinary()
            let temp = try ShellTemporaryWorkspace(prefix: "EmbeddedCudaSsh")
            defer { temp.cleanup() }

            let (defaults, suiteName) = Self.makeIsolatedUserDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            // Assemble a standalone .app bundle containing ONLY stub phonon-reader + real phonon-engine-worker (no Python!)
            let appBundleURL = temp.rootURL.appendingPathComponent("phonon-reader.app", isDirectory: true)
            let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
            let macOSDir = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
            try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

            let infoPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleIdentifier</key>
                <string>local.phonon.embedded-cuda-test</string>
                <key>CFBundleExecutable</key>
                <string>phonon-reader</string>
                <key>CFBundlePackageType</key>
                <string>APPL</string>
            </dict>
            </plist>
            """
            try infoPlist.write(
                to: contentsURL.appendingPathComponent("Info.plist"),
                atomically: true,
                encoding: .utf8
            )

            let stubAppExec = macOSDir.appendingPathComponent("phonon-reader")
            try "#!/bin/sh\nexit 0\n".write(to: stubAppExec, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubAppExec.path)

            let bundledWorkerURL = macOSDir.appendingPathComponent(WorkerConfiguration.embeddedWorkerExecutableName)
            try FileManager.default.copyItem(at: workerBinary, to: bundledWorkerURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledWorkerURL.path)

            // Create hermetic fake-ssh script simulating a remote Linux NVIDIA CUDA host + port forward
            let fakeSshURL = temp.fileURL("fake-ssh")
            let runtimeDir = temp.rootURL.appendingPathComponent("audiocpp-runtime", isDirectory: true)
            let modelsDir = temp.rootURL.appendingPathComponent("audiocpp-models", isDirectory: true)
            try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
            let sessionRecordFile = temp.fileURL("remote_session_dir.txt")
            let masterPidFile = temp.fileURL("fake_ssh_master.pid")
            let remotePidFile = temp.fileURL("remote_server.pid")
            let shutdownDelayFile = temp.fileURL("shutdown_delay_seconds.txt")

            let fakeSshScript = Self.makeFakeSshScript(
                runtimeDir: runtimeDir.path,
                modelsDir: modelsDir.path,
                remotePidFile: remotePidFile.path,
                sessionRecordFile: sessionRecordFile.path,
                masterPidFile: masterPidFile.path,
                shutdownDelayFile: shutdownDelayFile.path
            )
            try fakeSshScript.write(to: fakeSshURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSshURL.path)

            let launchOptions = ReaderLaunchOptions(
                arguments: [stubAppExec.path],
                environment: [
                    BackendLocator.libraryPathEnvironmentKey: temp.libraryURL.path,
                    "PHONON_SSH_PROGRAM": fakeSshURL.path,
                    "PHONON_ALLOW_MOCK_CUDA": "1",
                ],
                currentDirectoryURL: URL(fileURLWithPath: "/tmp", isDirectory: true),
                bundleURL: appBundleURL
            )

            let session = ReaderAppSession(
                launchOptions: launchOptions,
                audioOutput: ShellHeadlessAudioOutput()
            )
            #expect(session.launchContext.workerConfiguration.pythonExecutable == bundledWorkerURL.standardizedFileURL)
            #expect(session.launchContext.workerConfiguration.arguments == ["--worker"])
            #expect(session.launchContext.workerConfiguration.gracefulShutdownTimeout >= .seconds(6))
            #expect(session.launchContext.workerConfiguration.terminateEscalationTimeout >= .seconds(3))

            let shell = ReaderShellModel(
                session: session,
                showsLaunchIntro: false,
                promptsForCudaOnFirstLaunch: true,
                userDefaults: defaults
            )
            defer { shell.cancelPendingTasks() }

            await shell.startSessionIfNeeded()
            #expect(shell.appModel.isWorkerReady)
            #expect(shell.isCudaComputeSheetPresented)

            // 1. Connect to fake-ssh remote CUDA machine via Option A!
            await shell.connectRemoteCudaAsync(address: "ubuntu@cuda-box.example")
            #expect(shell.appModel.speechSettings.configurationError == nil)
            #expect(!shell.isCudaComputeSheetPresented)
            #expect(shell.isRemoteCudaSSHActive)
            #expect(shell.activeComputeAddress == "ubuntu@cuda-box.example")
            #expect(shell.appModel.speechSettings.activeTarget.model?.device == "cuda")

            let recordedSessionPath1 = try String(contentsOf: sessionRecordFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!recordedSessionPath1.isEmpty)
            #expect(FileManager.default.fileExists(atPath: recordedSessionPath1))

            // 2. Open a real EPUB and export a WAV chapter synthesized over the forwarded SSH CUDA tunnel!
            let epubURL = temp.fileURL("cuda-ssh-book.epub")
            try ShellDocumentFixtures.createSixtySentenceEPUB(
                at: epubURL,
                title: "CUDA SSH Verification",
                author: "Ada Lovelace"
            )
            let intake = await session.openDocument(url: epubURL)
            #expect(intake.isAccepted)
            #expect(shell.appModel.document.activeDocument?.title == "CUDA SSH Verification")

            let exportedWAV = temp.fileURL("cuda-chapter.wav")
            await shell.appModel.exportCurrentSection(to: exportedWAV.path)
            #expect(shell.appModel.export.error == nil)
            let wavBytes = try Data(contentsOf: exportedWAV)
            #expect(wavBytes.count > 44)
            #expect(SynthesizeSpeechResult(wavData: wavBytes).isValidRIFFWave)

            // 3. Click "Disconnect & Clean Up Remote CUDA" -> remote /tmp/phonon-cuda-server-* is deleted!
            await shell.disconnectAndCleanupRemoteCudaAsync()
            #expect(!shell.isRemoteCudaSSHActive)
            let cleanedOnDisconnect = await shellWaitUntil(timeout: 5.0) {
                !FileManager.default.fileExists(atPath: recordedSessionPath1)
            }
            #expect(cleanedOnDisconnect)

            // 4. Reconnect via SSH, simulate a 1.2s (> 500ms) network teardown delay, and quit the app session ->
            //    worker stdin EOF waits gracefully and cleans up remote host completely before shutdown() returns!
            await shell.connectRemoteCudaAsync(address: "ssh://ubuntu@cuda-box.example:2222")
            #expect(shell.isRemoteCudaSSHActive)
            let recordedSessionPath2 = try String(contentsOf: sessionRecordFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!recordedSessionPath2.isEmpty)
            #expect(FileManager.default.fileExists(atPath: recordedSessionPath2))

            try "1.2".write(to: shutdownDelayFile, atomically: true, encoding: .utf8)
            let shutdownOutcome = await session.shutdown()
            #expect(shutdownOutcome == .completed(abortedActiveExport: false))
            let cleanedOnQuit = await shellWaitUntil(timeout: 5.0) {
                !FileManager.default.fileExists(atPath: recordedSessionPath2)
            }
            #expect(cleanedOnQuit)
        }

        private static func makeFakeSshScript(
            runtimeDir: String,
            modelsDir: String,
            remotePidFile: String,
            sessionRecordFile: String,
            masterPidFile: String,
            shutdownDelayFile: String = ""
        ) -> String {
            """
            #!/usr/bin/env python3
            import json, os, socket, subprocess, sys, threading, time

            RUNTIME_DIR = \(String(reflecting: runtimeDir))
            MODELS_DIR = \(String(reflecting: modelsDir))
            PID_FILE = \(String(reflecting: remotePidFile))
            SESSION_FILE = \(String(reflecting: sessionRecordFile))
            MASTER_PID_FILE = \(String(reflecting: masterPidFile))
            SHUTDOWN_DELAY_FILE = \(String(reflecting: shutdownDelayFile))


            def pump(src, dst):
                try:
                    while True:
                        data = src.recv(16384)
                        if not data:
                            break
                        dst.sendall(data)
                except Exception:
                    pass
                finally:
                    try:
                        dst.shutdown(socket.SHUT_WR)
                    except Exception:
                        pass
                    try:
                        dst.close()
                    except Exception:
                        pass


            def start_tcp_forwarder(local_port, remote_port, stop_event, listeners):
                srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                srv.bind(("127.0.0.1", local_port))
                srv.listen(32)
                srv.settimeout(0.2)
                listeners.append(srv)

                def accept_loop():
                    while not stop_event.is_set():
                        try:
                            client, _ = srv.accept()
                        except socket.timeout:
                            continue
                        except Exception:
                            break
                        try:
                            upstream = socket.create_connection(("127.0.0.1", remote_port), timeout=3)
                        except Exception:
                            client.close()
                            continue
                        threading.Thread(target=pump, args=(client, upstream), daemon=True).start()
                        threading.Thread(target=pump, args=(upstream, client), daemon=True).start()

                threading.Thread(target=accept_loop, daemon=True).start()


            def parse_cli(argv):
                ctrl_sock = None
                ctrl_op = None
                forward_spec = None
                is_master = False

                dd_idx = argv.index("--")
                opts = argv[:dd_idx]
                rest = argv[dd_idx + 1 :]

                i = 0
                while i < len(opts):
                    tok = opts[i]
                    if tok == "-M":
                        is_master = True
                        i += 1
                    elif tok == "-S":
                        ctrl_sock = opts[i + 1]
                        i += 2
                    elif tok == "-O":
                        ctrl_op = opts[i + 1]
                        i += 2
                    elif tok == "-L":
                        forward_spec = opts[i + 1]
                        i += 2
                    elif tok in ("-o", "-p", "-i", "-l"):
                        i += 2
                    else:
                        i += 1

                remote_cmd = rest[1:]
                return is_master, ctrl_sock, ctrl_op, forward_spec, remote_cmd


            def send_ctrl_msg(ctrl_sock, payload):
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.settimeout(3.0)
                s.connect(ctrl_sock)
                s.sendall(json.dumps(payload).encode("utf-8") + b"\\n")
                reply = s.recv(1024).decode("utf-8", errors="replace").strip()
                s.close()
                if reply != "OK":
                    sys.exit(1)
                sys.exit(0)


            def main():
                is_master, ctrl_sock, ctrl_op, forward_spec, remote_cmd = parse_cli(sys.argv[1:])

                if ctrl_op == "forward":
                    parts = (forward_spec or "").split(":")
                    send_ctrl_msg(ctrl_sock, {"op": "forward", "local_port": int(parts[1]), "remote_port": int(parts[3])})

                if ctrl_op == "exit":
                    if ctrl_sock and os.path.exists(ctrl_sock):
                        try:
                            send_ctrl_msg(ctrl_sock, {"op": "exit"})
                        except Exception:
                            sys.exit(0)
                    sys.exit(0)

                env = dict(os.environ)
                env["PHONON_ALLOW_MOCK_CUDA"] = "1"
                env["PHONON_MOCK_GPU_NAME"] = "NVIDIA GeForce RTX 4090, 24564 MiB"
                env["AUDIOCPP_HOME"] = RUNTIME_DIR
                env["AUDIOCPP_MODELS_ROOT"] = MODELS_DIR
                env["PHONON_TEST_PID_FILE"] = PID_FILE

                if not is_master:
                    if len(remote_cmd) == 1:
                        rc = subprocess.call(["bash", "-c", remote_cmd[0]], env=env)
                    elif remote_cmd:
                        rc = subprocess.call(remote_cmd, env=env)
                    else:
                        rc = 0
                    sys.exit(rc)

                with open(MASTER_PID_FILE, "w", encoding="utf-8") as fh:
                    fh.write(str(os.getpid()))

                if len(remote_cmd) >= 4 and remote_cmd[-2] == "--":
                    with open(SESSION_FILE, "w", encoding="utf-8") as fh:
                        fh.write(f"/tmp/phonon-cuda-server-{remote_cmd[-1]}")

                stop_event = threading.Event()
                listeners = []
                unix_srv = None

                if ctrl_sock:
                    if os.path.exists(ctrl_sock):
                        os.unlink(ctrl_sock)
                    unix_srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                    unix_srv.bind(ctrl_sock)
                    unix_srv.listen(8)
                    unix_srv.settimeout(0.2)

                proc = subprocess.Popen(
                    remote_cmd,
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=sys.stderr,
                    env=env,
                )

                def forward_stdin():
                    try:
                        while True:
                            chunk = os.read(0, 4096)
                            if not chunk:
                                break
                            if SHUTDOWN_DELAY_FILE and b"SHUTDOWN" in chunk and os.path.exists(SHUTDOWN_DELAY_FILE):
                                try:
                                    with open(SHUTDOWN_DELAY_FILE, "r", encoding="utf-8") as df:
                                        delay_sec = float(df.read().strip() or "0")
                                    if delay_sec > 0:
                                        time.sleep(delay_sec)
                                except Exception:
                                    pass
                            proc.stdin.write(chunk)
                            proc.stdin.flush()
                    except Exception:
                        pass
                    finally:
                        try:
                            proc.stdin.close()
                        except Exception:
                            pass

                def forward_stdout():
                    try:
                        while True:
                            chunk = proc.stdout.read1(4096) if hasattr(proc.stdout, "read1") else proc.stdout.read(1)
                            if not chunk:
                                break
                            sys.stdout.buffer.write(chunk)
                            sys.stdout.buffer.flush()
                    except Exception:
                        pass

                threading.Thread(target=forward_stdin, daemon=True).start()
                out_thread = threading.Thread(target=forward_stdout, daemon=True)
                out_thread.start()

                def ctrl_loop():
                    while not stop_event.is_set() and unix_srv is not None:
                        try:
                            conn, _ = unix_srv.accept()
                        except socket.timeout:
                            continue
                        except Exception:
                            break
                        try:
                            msg = json.loads(conn.recv(4096).decode("utf-8").strip())
                            if msg.get("op") == "forward":
                                start_tcp_forwarder(int(msg["local_port"]), int(msg["remote_port"]), stop_event, listeners)
                                conn.sendall(b"OK\\n")
                            elif msg.get("op") == "exit":
                                conn.sendall(b"OK\\n")
                                stop_event.set()
                                try:
                                    proc.terminate()
                                except Exception:
                                    pass
                                break
                        except Exception:
                            pass
                        finally:
                            conn.close()

                if unix_srv is not None:
                    threading.Thread(target=ctrl_loop, daemon=True).start()

                try:
                    rc = proc.wait()
                    out_thread.join(timeout=1.0)
                finally:
                    stop_event.set()
                    for srv in listeners:
                        try:
                            srv.close()
                        except Exception:
                            pass
                    if unix_srv is not None:
                        try:
                            unix_srv.close()
                        except Exception:
                            pass
                    if ctrl_sock and os.path.exists(ctrl_sock):
                        try:
                            os.unlink(ctrl_sock)
                        except Exception:
                            pass

                sys.exit(rc)


            if __name__ == "__main__":
                main()
            """
        }
    }
}

private actor CudaAsyncGate {
    private var isOpen = false
    private var arrived = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func arriveAndWait() async {
        arrived = true
        let waiters = arrivalWaiters
        arrivalWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func waitUntilArrived() async {
        guard !arrived else { return }
        await withCheckedContinuation { continuation in
            arrivalWaiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor CudaControllableMockBackend: ReaderBackendServicing {
    private let connectGate: CudaAsyncGate?
    private(set) var recordedConfigureRequests: [ConfigureSpeechRequest] = []

    init(connectGate: CudaAsyncGate? = nil) {
        self.connectGate = connectGate
    }

    func start() async throws {}

    func initialize() async throws -> InitResult {
        InitResult(
            preferences: .default,
            recent: [],
            ocrEngines: [.macOSVision],
            weightsReady: true,
            selectedModelCached: true
        )
    }

    func stop() async {}

    func openDocument(_ request: OpenDocumentRequest) async throws -> OpenedDocument {
        OpenedDocument(
            id: request.document,
            path: request.path,
            title: "Mock Book",
            format: .epub,
            sections: [DocumentSection(index: 0, title: "Chapter 1")],
            entry: LibraryEntry(filePath: request.path, title: "Mock Book", format: .epub, totalSections: 1)
        )
    }

    func searchDocument(_ request: SearchDocumentRequest) async throws -> SearchDocumentResult {
        SearchDocumentResult(hits: [])
    }

    func renderPage(_ request: RenderPageRequest) async throws -> RenderPageResult {
        RenderPageResult(imageData: Data())
    }

    func runOCR(_ request: OCRSectionRequest) async throws -> OCRSectionResult {
        OCRSectionResult(section: DocumentSection(index: request.section, title: "OCR", ocrApplied: true))
    }

    func chunkSelection(_ request: ChunkSelectionRequest) async throws -> ChunkSelectionResult {
        ChunkSelectionResult(texts: [request.text])
    }

    func updatePreferences(_ patch: PreferencesPatch) async throws {}
    func updatePosition(_ request: UpdatePositionRequest) async throws {}

    func removeRecent(_ request: RemoveRecentRequest) async throws -> RecentDocumentsResult {
        RecentDocumentsResult(recent: [])
    }

    func addBookmark(_ request: AddBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func removeBookmark(_ request: RemoveBookmarkRequest) async throws -> BookmarksResult {
        BookmarksResult(bookmarks: [])
    }

    func synthesize(_ request: SynthesizeSpeechRequest) async throws -> SynthesizeSpeechResult {
        SynthesizeSpeechResult(wavData: Data("RIFF\u{24}\u{00}\u{00}\u{00}WAVEfmt ".utf8))
    }

    func listSpeechModels(_ request: ListSpeechModelsRequest) async throws -> ListSpeechModelsResult {
        ListSpeechModelsResult(models: [
            SpeechCatalogEntry(id: "pocket_tts_english_q8_0", name: "Pocket TTS English Q8", isInstalled: true),
        ])
    }

    func configureSpeech(
        _ request: ConfigureSpeechRequest,
        onProgress: @escaping @Sendable (ModelConfigurationProgress) -> Void
    ) async throws -> ConfigureSpeechResult {
        recordedConfigureRequests.append(request)
        if request.backend.isEmpty {
            return ConfigureSpeechResult(preferences: .localDefault, weightsReady: true)
        }

        onProgress(ModelConfigurationProgress(phase: .sshHandshake))
        onProgress(ModelConfigurationProgress(phase: .verifyingCudaGPU))
        onProgress(ModelConfigurationProgress(phase: .startingRemoteServer))
        onProgress(ModelConfigurationProgress(phase: .forwardingTunnel))
        if let connectGate {
            await connectGate.arriveAndWait()
        }
        onProgress(ModelConfigurationProgress(phase: .loading))

        let repo = request.repo.isEmpty ? "pocket_tts_english_q8_0" : request.repo
        let remoteModel = SpeechModel(
            repo: repo,
            engine: .audioCpp,
            path: nil,
            device: "cuda",
            revision: "ssh",
            voices: ["default"],
            isManaged: true
        )
        let prefsUpdate = try SpeechPreferencesUpdate(
            speechBackend: request.backend,
            speechModel: remoteModel
        )
        return ConfigureSpeechResult(preferences: prefsUpdate, weightsReady: true)
    }

    func exportAudio(
        _ request: ExportAudioRequest,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> ExportAudioResult {
        onProgress(ExportProgress(completed: request.texts.count, total: request.texts.count))
        return ExportAudioResult(path: request.path)
    }
}
