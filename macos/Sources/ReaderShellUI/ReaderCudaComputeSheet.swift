import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderState
import SwiftUI

/// Native macOS SwiftUI sheet prompting or configuring remote CUDA acceleration over SSH
/// (`user@gpu-host`, `ssh://user@host:2222`, `~/.ssh/config` host alias, or direct `http(s)://` URL)
/// with automatic encrypted SSH tunnel bootstrap, remote `/tmp/phonon-cuda-server-*` cleanup,
/// and one-click fallback to this Mac's own hardware.
public struct ReaderCudaComputeSheet: View {
    public let shellModel: ReaderShellModel

    @Environment(\.readerThemeStyle) private var style
    @FocusState private var isAddressFieldFocused: Bool

    public init(shellModel: ReaderShellModel) {
        self.shellModel = shellModel
    }

    private var settings: SpeechSettingsModel {
        shellModel.appModel.speechSettings
    }

    public var body: some View {
        @Bindable var bindableShell = shellModel
        let palette = style.palette

        VStack(spacing: 0) {
            headerBar

            Divider()
                .overlay(palette.border.color)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CudaTunnelTopologyGraphicView(
                        isRemoteActive: shellModel.isRemoteComputeActive,
                        isConnecting: settings.isConfiguring,
                        isSSH: shellModel.isRemoteCudaSSHActive
                    )
                    .readerThemeStyle(style)

                    if shellModel.isRemoteComputeActive {
                        activeRemoteStatusCard
                    }

                    remoteCudaOptionCard(addressBinding: $bindableShell.cudaAddressDraft)

                    if settings.isConfiguring {
                        sshBootstrapProgressCard
                    } else if let configError = settings.configurationError {
                        configurationErrorBanner(configError)
                    }

                    macHardwareOptionCard
                }
                .padding(20)
            }

            Divider()
                .overlay(palette.border.color)

            footerBar
        }
        .background(palette.background.color)
        .preferredColorScheme(palette.colorScheme)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 440)
        .onAppear {
            if !shellModel.isRemoteComputeActive {
                isAddressFieldFocused = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compute Acceleration Settings")
        .accessibilityIdentifier(ShellAccessibilityID.cudaSheetRoot)
    }

    // MARK: - Header

    private var headerBar: some View {
        let palette = style.palette

        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Do you have access to a CUDA machine?")
                    .font(style.typography.uiSectionTitleFont)
                    .foregroundStyle(palette.text.color)
                    .accessibilityIdentifier(ShellAccessibilityID.cudaSheetTitle)

                Text("Accelerate Phonon neural speech synthesis over an encrypted SSH tunnel to any Linux/Windows NVIDIA GPU machine, or run 100% locally on this Mac's own hardware.")
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            ReaderStatusBadge(
                shellModel.isRemoteCudaSSHActive
                    ? "CUDA SSH Active"
                    : (shellModel.isRemoteComputeActive ? "Server Active" : "This Mac"),
                variant: shellModel.isRemoteComputeActive ? .ok : .neutral,
                symbolName: shellModel.computeHeaderSymbolName
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(palette.surface.color)
    }

    // MARK: - Active Remote CUDA Session Card

    private var activeRemoteStatusCard: some View {
        let palette = style.palette

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: shellModel.isRemoteCudaSSHActive ? "bolt.horizontal.circle.fill" : "network")
                    .foregroundStyle(palette.accent.color)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(shellModel.isRemoteCudaSSHActive ? "Connected to Remote CUDA Machine via SSH" : "Connected to Remote Speech Server")
                        .font(style.typography.uiBodyFont.weight(.semibold))
                        .foregroundStyle(palette.text.color)

                    Text("\(shellModel.activeComputeAddress) · \(settings.modelSummary)")
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button("Disconnect & Clean Up Remote CUDA") {
                    shellModel.disconnectAndCleanupRemoteCuda()
                }
                .buttonStyle(ReaderButtonStyle(variant: .secondary))
                .disabled(!shellModel.appModel.canConfigureSpeech)
                .help("Tear down the SSH tunnel, remove temporary remote session files, and switch back to this Mac's hardware")
                .accessibilityIdentifier(ShellAccessibilityID.cudaDisconnectButton)

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellAccessibilityID.cudaActiveStatusCard)
    }

    // MARK: - Option A: Connect Remote CUDA Machine

    private func remoteCudaOptionCard(addressBinding: Binding<String>) -> some View {
        let palette = style.palette
        let validationError = shellModel.cudaAddressValidationError

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.fill")
                    .foregroundStyle(palette.accent.color)
                    .accessibilityHidden(true)

                Text("Option A — Connect Remote CUDA Machine (SSH or Server URL)")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)
            }

            Text("Enter an SSH host (`user@gpu-host`, `ssh://user@host:2222`, or `~/.ssh/config` alias) or a direct `http(s)://` server URL. Phonon automatically bootstraps the remote CUDA server over SSH, tunnels localhost traffic, and cleans up `/tmp/phonon-cuda-server-*` on disconnect or app quit.")
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)

            TextField("user@gpu-host or ssh://user@host:2222", text: addressBinding)
                .textFieldStyle(.plain)
                .font(style.typography.uiBodyFont)
                .foregroundStyle(palette.text.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                        .fill(palette.surface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                        .strokeBorder(
                            validationError == nil ? palette.border.color : palette.badgeWarningForeground.color,
                            lineWidth: style.borderWidth
                        )
                )
                .disabled(!shellModel.appModel.canConfigureSpeech)
                .focused($isAddressFieldFocused)
                .onSubmit {
                    if shellModel.canConnectRemoteCuda {
                        shellModel.connectRemoteCuda()
                    }
                }
                .accessibilityLabel("CUDA SSH host or server URL")
                .accessibilityIdentifier(ShellAccessibilityID.cudaAddressField)

            if let validationError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.badgeWarningForeground.color)
                        .padding(.top, 2)
                        .accessibilityHidden(true)

                    Text(validationError.localizedDescription)
                        .font(style.typography.uiBadgeFont)
                        .foregroundStyle(palette.badgeWarningForeground.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Validation error: \(validationError.localizedDescription)")
                .accessibilityIdentifier(ShellAccessibilityID.cudaAddressValidation)
            }

            HStack(spacing: 10) {
                Button(settings.isConfiguring ? "Connecting…" : "Connect & Use CUDA") {
                    shellModel.connectRemoteCuda()
                }
                .buttonStyle(ReaderButtonStyle(variant: .primary))
                .disabled(!shellModel.canConnectRemoteCuda)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(ShellAccessibilityID.cudaConnectButton)

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .readerSurfaceCard()
    }

    // MARK: - Live SSH Bootstrap Progress & Error Banners

    private var sshBootstrapProgressCard: some View {
        let palette = style.palette
        let currentPhase = settings.configurationProgress?.phase

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !style.accessibility.reduceMotion {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                Text(settings.progressMessage ?? "Connecting to remote CUDA machine…")
                    .font(style.typography.uiBodyFont.weight(.medium))
                    .foregroundStyle(palette.text.color)
            }

            HStack(spacing: 8) {
                phaseBadge("1. SSH", active: currentPhase == .sshHandshake)
                phaseBadge("2. GPU Check", active: currentPhase == .verifyingCudaGPU)
                phaseBadge("3. Server", active: currentPhase == .startingRemoteServer)
                phaseBadge("4. Tunnel", active: currentPhase == .forwardingTunnel)
            }
        }
        .padding(12)
        .readerSurfaceCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellAccessibilityID.cudaProgressCard)
    }

    private func phaseBadge(_ title: String, active: Bool) -> some View {
        ReaderStatusBadge(
            title,
            variant: active ? .ok : .neutral,
            symbolName: active ? "bolt.fill" : "circle"
        )
    }

    private func configurationErrorBanner(_ error: ReaderError) -> some View {
        let palette = style.palette

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.badgeWarningForeground.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Could Not Connect to CUDA Machine")
                    .font(style.typography.uiBodyFont.weight(.semibold))
                    .foregroundStyle(palette.text.color)

                Text(error.localizedDescription)
                    .font(style.typography.uiMutedFont)
                    .foregroundStyle(palette.text.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellAccessibilityID.cudaErrorBanner)
    }

    // MARK: - Option B: Use This Mac's Hardware

    private var macHardwareOptionCard: some View {
        let palette = style.palette

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .foregroundStyle(palette.text.color)
                    .accessibilityHidden(true)

                Text("Option B — Local Mac Acceleration")
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)
            }

            Text("Synthesize narration and chapter WAV exports 100% locally on this Mac using Apple Silicon / Metal or native macOS speech with zero network traffic.")
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)

            Button("No CUDA — Use This Mac's Hardware") {
                shellModel.useMacLocalHardware()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(settings.isConfiguring)
            .accessibilityIdentifier(ShellAccessibilityID.cudaUseMacHardwareButton)
        }
        .padding(14)
        .readerSurfaceCard()
    }

    // MARK: - Footer

    private var footerBar: some View {
        let palette = style.palette

        return HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button("Done") {
                shellModel.dismissCudaComputeSheet()
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier(ShellAccessibilityID.cudaDoneButton)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(palette.surface.color)
    }
}
