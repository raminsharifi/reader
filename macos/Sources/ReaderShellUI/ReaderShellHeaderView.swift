import CoreGraphics
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderSpeechUI
import ReaderTransportUI
import SwiftUI

/// Top shell header bar inside the main detail column hosting sidebar/queue toggles, document
/// title/subtitle, ``SpeechStatusBadgeView``, unified Export WAV / Open actions, and
/// responsive ``ReaderAppearanceHeaderView`` tiers that never clip down to 980 pt windows
/// across standard and accessibility Dynamic Type sizes.
public struct ReaderShellHeaderView: View {
    private let shellModel: ReaderShellModel

    @Environment(\.readerThemeStyle) private var style
    @State private var measuredHeaderWidth: CGFloat = 0

    public init(shellModel: ReaderShellModel) {
        self.shellModel = shellModel
    }

    private var dynamicTypeScale: CGFloat {
        max(style.typography.dynamicTypeScale, 1.0)
    }

    private var isAccessibilityDynamicType: Bool {
        style.accessibility.dynamicTypeSize.isAccessibilitySize
    }

    private var isCompactHeader: Bool {
        isAccessibilityDynamicType
            || measuredHeaderWidth <= 0
            || measuredHeaderWidth < 860 * dynamicTypeScale
    }

    private var appearanceAvailableWidth: CGFloat {
        let baseReserved: CGFloat = (shellModel.canToggleQueuePanel ? 630 : 510) * dynamicTypeScale
        let effectiveWidth: CGFloat = measuredHeaderWidth > 0 ? measuredHeaderWidth : 520
        return max(160, effectiveWidth - baseReserved)
    }

    public var body: some View {
        let palette = style.palette

        VStack(spacing: 0) {
            // Unconstrained width probe independent of header row child intrinsic widths so
            // narrow detail columns never self-inflate into a stuck wide layout.
            Color.clear
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 0)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                updateHeaderWidth(proxy.size.width)
                            }
                            .onChange(of: proxy.size.width) { _, newWidth in
                                updateHeaderWidth(newWidth)
                            }
                    }
                )

            responsiveHeaderBody
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(palette.surface.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: style.borderWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellAccessibilityID.headerBar)
    }

    @ViewBuilder
    private var responsiveHeaderBody: some View {
        if isAccessibilityDynamicType {
            stackedHeaderLayout
        } else {
            ViewThatFits(in: .horizontal) {
                singleRowRegularLayout
                singleRowCompactLayout
                stackedHeaderLayout
            }
        }
    }

    private var singleRowRegularLayout: some View {
        HStack(spacing: 10) {
            sidebarToggleButton
                .fixedSize(horizontal: true, vertical: false)

            titleBlock
                .frame(
                    minWidth: 120,
                    idealWidth: 160 * dynamicTypeScale,
                    maxWidth: .infinity,
                    alignment: .leading
                )

            HStack(spacing: 8) {
                SpeechStatusBadgeView(appModel: shellModel.appModel)
                    .fixedSize(horizontal: true, vertical: false)

                computeHeaderButton(isCompact: false)
                    .fixedSize(horizontal: true, vertical: false)

                primaryActionButton(isCompact: false)
                    .fixedSize(horizontal: true, vertical: false)

                ReaderAppearanceHeaderView(
                    controller: shellModel.appearanceController,
                    layoutTier: .regular
                )

                if shellModel.canToggleQueuePanel {
                    queueToggleButton(showsLabel: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private var singleRowCompactLayout: some View {
        HStack(spacing: 8) {
            sidebarToggleButton
                .fixedSize(horizontal: true, vertical: false)

            titleBlock
                .frame(
                    minWidth: 100,
                    idealWidth: 140 * dynamicTypeScale,
                    maxWidth: .infinity,
                    alignment: .leading
                )

            HStack(spacing: 8) {
                SpeechStatusBadgeView(appModel: shellModel.appModel)
                    .fixedSize(horizontal: true, vertical: false)

                computeHeaderButton(isCompact: true)
                    .fixedSize(horizontal: true, vertical: false)

                primaryActionButton(isCompact: true)
                    .fixedSize(horizontal: true, vertical: false)

                ReaderAppearanceHeaderView(
                    controller: shellModel.appearanceController,
                    layoutTier: .compact,
                    availableWidth: appearanceAvailableWidth
                )

                if shellModel.canToggleQueuePanel {
                    queueToggleButton(showsLabel: false)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private var stackedHeaderLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sidebarToggleButton
                    .fixedSize(horizontal: true, vertical: false)

                titleBlock
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(-1)

                if shellModel.canToggleQueuePanel {
                    queueToggleButton(showsLabel: false)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            ViewThatFits(in: .horizontal) {
                if !isAccessibilityDynamicType {
                    HStack(spacing: 8) {
                        SpeechStatusBadgeView(appModel: shellModel.appModel)
                            .fixedSize(horizontal: true, vertical: false)

                        computeHeaderButton(isCompact: true)
                            .fixedSize(horizontal: true, vertical: false)

                        primaryActionButton(isCompact: true)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 4)

                        ReaderAppearanceHeaderView(
                            controller: shellModel.appearanceController,
                            layoutTier: .compact,
                            availableWidth: appearanceAvailableWidth
                        )
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            SpeechStatusBadgeView(appModel: shellModel.appModel)
                                .fixedSize(horizontal: true, vertical: false)

                            computeHeaderButton(isCompact: true)
                                .fixedSize(horizontal: true, vertical: false)

                            primaryActionButton(isCompact: true)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            SpeechStatusBadgeView(appModel: shellModel.appModel)
                                .fixedSize(horizontal: true, vertical: false)

                            computeHeaderButton(isCompact: true)
                                .fixedSize(horizontal: true, vertical: false)

                            primaryActionButton(isCompact: true)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    ViewThatFits(in: .horizontal) {
                        if !isAccessibilityDynamicType {
                            ReaderAppearanceHeaderView(
                                controller: shellModel.appearanceController,
                                layoutTier: .compact,
                                availableWidth: appearanceAvailableWidth
                            )
                        }

                        ReaderAppearanceHeaderView(
                            controller: shellModel.appearanceController,
                            layoutTier: .narrow,
                            availableWidth: appearanceAvailableWidth
                        )
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func updateHeaderWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, abs(width - measuredHeaderWidth) > 1.0 else {
            return
        }
        measuredHeaderWidth = width
    }

    private var sidebarToggleButton: some View {
        Button {
            shellModel.toggleSidebarVisibility()
        } label: {
            Image(systemName: "sidebar.leading")
                .font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary, isChecked: shellModel.isSidebarVisible))
        .help(shellModel.isSidebarVisible ? "Hide sidebar" : "Show sidebar")
        .accessibilityLabel(shellModel.isSidebarVisible ? "Hide sidebar" : "Show sidebar")
        .accessibilityIdentifier(ShellAccessibilityID.sidebarToggleButton)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(shellModel.headerTitle)
                .font(style.typography.uiTitleFont)
                .foregroundStyle(style.palette.text.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier(ShellAccessibilityID.headerTitle)

            Text(shellModel.headerSubtitle)
                .font(style.typography.uiBadgeFont)
                .foregroundStyle(style.palette.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier(ShellAccessibilityID.headerSubtitle)
        }
    }

    private func computeHeaderButton(isCompact: Bool) -> some View {
        let labelTitle = isCompact
            ? shellModel.computeHeaderCompactTitle
            : shellModel.computeHeaderButtonTitle
        let tooltip = shellModel.isRemoteCudaSSHActive
            ? "Connected to remote CUDA machine (\(shellModel.activeComputeAddress)) over SSH"
            : (shellModel.isRemoteComputeActive
                ? "Connected to remote speech server (\(shellModel.activeComputeAddress))"
                : "Configure remote CUDA SSH acceleration or local Mac hardware")

        return Button {
            shellModel.presentCudaComputeSheet()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: shellModel.computeHeaderSymbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)

                Text(labelTitle)
                    .lineLimit(1)
            }
        }
        .buttonStyle(
            ReaderButtonStyle(
                variant: .secondary,
                isChecked: shellModel.isRemoteComputeActive
            )
        )
        .disabled(!shellModel.canPresentCudaComputeSheet)
        .help(tooltip)
        .accessibilityLabel("Compute acceleration")
        .accessibilityValue(shellModel.isRemoteComputeActive ? shellModel.activeComputeAddress : "This Mac")
        .accessibilityIdentifier(ShellAccessibilityID.computeHeaderButton)
    }

    @ViewBuilder
    private func primaryActionButton(isCompact: Bool) -> some View {
        if shellModel.shouldShowWelcome {
            openDocumentButton
        } else {
            exportWAVButton(isCompact: isCompact)
        }
    }

    private var openDocumentButton: some View {
        Button {
            shellModel.presentFileImporter()
        } label: {
            Label("Open…", systemImage: "folder")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
        }
        .buttonStyle(ReaderButtonStyle(variant: .primary))
        .disabled(!shellModel.canOpenDocument)
        .help("Open an EPUB or PDF document (⌘O)")
        .accessibilityLabel("Open EPUB or PDF")
        .accessibilityIdentifier(ShellAccessibilityID.openDocumentButton)
    }

    /// Unified shell Export WAV button dispatching through ``ReaderShellModel/triggerExportSectionWAV()``
    /// so both header clicks and `Cmd+E` honor `shellModel`'s default export directory and task tracking.
    private func exportWAVButton(isCompact: Bool) -> some View {
        let appModel = shellModel.appModel
        let isBackgroundExporting = appModel.export.isProgressDismissed
        let isExporting = appModel.export.isExporting
        let isEnabled = shellModel.speechCapabilities.canTriggerExportCommand
        let title: String = {
            if isBackgroundExporting {
                if let progress = appModel.export.progress, progress.total > 0 {
                    return isCompact
                        ? "\(progress.completed)/\(progress.total)"
                        : "Exporting \(progress.completed)/\(progress.total)…"
                }
                return isCompact ? "Export…" : "Export Progress…"
            }
            if isExporting {
                return isCompact ? "Export…" : "Exporting…"
            }
            return isCompact ? "Export" : "Export WAV…"
        }()
        let tooltip: String = {
            if isBackgroundExporting {
                return "Show active WAV export progress"
            }
            if isExporting {
                return "A WAV export is already in progress"
            }
            if !appModel.isWorkerReady || appModel.isShutDown {
                return "Reader backend is not ready"
            }
            if !appModel.document.hasSections {
                return "Open a document to export WAV audio"
            }
            if appModel.document.currentChunks.isEmpty {
                return "There is no readable text in this section to export"
            }
            let unit = WAVExportFormatting.sectionUnitName(for: appModel.document.activeDocument?.format).lowercased()
            let speed = WAVExportFormatting.formattedSpeed(appModel.preferences.speed)
            return "Export the current \(unit) to a WAV file at \(speed)"
        }()

        return Button {
            shellModel.triggerExportSectionWAV()
        } label: {
            HStack(spacing: 6) {
                if isExporting {
                    if style.accessibility.reduceMotion {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityHidden(true)
                    }
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .accessibilityHidden(true)
                }

                Text(title)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
        .buttonStyle(ReaderButtonStyle(variant: isBackgroundExporting ? .primary : .secondary))
        .disabled(!isEnabled)
        .help(tooltip)
        .accessibilityLabel(isBackgroundExporting ? "Show WAV export progress" : "Export WAV")
        .accessibilityValue(appModel.export.progressText ?? "")
        .accessibilityHint(tooltip)
        .accessibilityIdentifier(SpeechAccessibilityID.exportButton)
    }

    private func queueToggleButton(showsLabel: Bool) -> some View {
        Button {
            shellModel.toggleQueuePanelVisibility()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
                if showsLabel && !isCompactHeader {
                    Text("Queue")
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(ReaderButtonStyle(variant: .secondary, isChecked: shellModel.isQueuePanelVisible))
        .help(shellModel.isQueuePanelVisible ? "Hide narration queue" : "Show narration queue")
        .accessibilityLabel("Narration queue")
        .accessibilityValue(shellModel.isQueuePanelVisible ? "Shown" : "Hidden")
        .accessibilityIdentifier(ShellAccessibilityID.queueToggleButton)
    }
}
