import ReaderCore
import ReaderDesign
import SwiftUI

/// Reusable sidebar library content showing all recent documents, active-document highlighting,
/// inline open/remove actions, and compact loading, empty, error, and unavailable states.
///
/// Designed for hosting inside a macOS `NavigationSplitView` sidebar tab or standalone library panel.
public struct LibrarySidebarContentView: View {
    private let state: LibraryViewState
    private let actions: LibraryActions
    private let showsHeader: Bool
    private let showsOpenAction: Bool
    private let themeOverride: ReaderTheme?
    private let referenceDate: Date?

    @ResolvedLibraryThemeStyle private var resolvedStyle

    public init(
        state: LibraryViewState,
        actions: LibraryActions = .none,
        showsHeader: Bool = true,
        showsOpenAction: Bool = true,
        themeOverride: ReaderTheme? = nil,
        referenceDate: Date? = nil
    ) {
        self.state = state
        self.actions = actions
        self.showsHeader = showsHeader
        self.showsOpenAction = showsOpenAction
        self.themeOverride = themeOverride
        self.referenceDate = referenceDate
        self._resolvedStyle = ResolvedLibraryThemeStyle(themeOverride: themeOverride)
    }

    public var body: some View {
        let style = resolvedStyle
        let palette = style.palette
        let entries = LibraryPresentationBuilder.allEntryPresentations(
            for: state,
            referenceDate: referenceDate
        )
        let usesAccessibilitySizing = style.accessibility.dynamicTypeSize.isAccessibilitySize

        GeometryReader { proxy in
            let viewportWidth = max(proxy.size.width, 160)
            let isCompactHeader = usesAccessibilitySizing && viewportWidth < 300

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if showsHeader {
                        sidebarHeader(
                            style: style,
                            entryCount: entries.count,
                            isCompactLayout: isCompactHeader
                        )
                    }

                    if let error = state.error {
                        LibraryErrorBannerView(
                            error: error,
                            style: style,
                            compact: true,
                            containerID: LibraryAccessibilityID.sidebarErrorBanner,
                            retryButtonID: LibraryAccessibilityID.sidebarErrorRetryButton,
                            dismissButtonID: LibraryAccessibilityID.sidebarErrorDismissButton,
                            onRetry: actions.onRetry,
                            onDismiss: actions.onDismissError
                        )
                    }

                    if let openingStatus = state.openingStatusDescription {
                        HStack(spacing: 7) {
                            ProgressView()
                                .controlSize(.small)
                            Text(openingStatus)
                                .font(style.typography.uiBadgeFont)
                                .foregroundStyle(palette.textMuted.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                                .fill(palette.surfaceAlt.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(LibraryAccessibilityID.sidebarOpeningStatus)
                    }

                    sidebarContent(entries: entries, style: style)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(10)
                .frame(width: proxy.size.width, alignment: .topLeading)
                .frame(minHeight: proxy.size.height, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            ZStack {
                palette.background.color
                AmbientAuroraBackdropView(variant: .sidebar)
                    .readerThemeStyle(style)
            }
        }
        .readerThemeStyle(style)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(LibraryAccessibilityID.sidebarRoot)
    }

    @ViewBuilder
    private func sidebarHeader(
        style: ReaderThemeStyle,
        entryCount: Int,
        isCompactLayout: Bool
    ) -> some View {
        let palette = style.palette

        let titleBlock = VStack(alignment: .leading, spacing: 2) {
            Text("Recent Documents")
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if state.availability.isReady && entryCount > 0 {
                Text(LibraryPresentationBuilder.recentCountLabel(count: entryCount))
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
            }
        }

        Group {
            if isCompactLayout {
                VStack(alignment: .leading, spacing: 8) {
                    titleBlock

                    if showsOpenAction {
                        Button("Open…") {
                            actions.onOpenDocumentPicker()
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .secondary))
                        .disabled(!state.canOpenDocuments)
                        .accessibilityIdentifier(LibraryAccessibilityID.sidebarOpenButton)
                        .accessibilityHint("Choose an EPUB or PDF file to open.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 8) {
                    titleBlock

                    Spacer(minLength: 0)

                    if showsOpenAction {
                        Button("Open…") {
                            actions.onOpenDocumentPicker()
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .secondary))
                        .disabled(!state.canOpenDocuments)
                        .accessibilityIdentifier(LibraryAccessibilityID.sidebarOpenButton)
                        .accessibilityHint("Choose an EPUB or PDF file to open.")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(LibraryAccessibilityID.sidebarHeader)
    }

    @ViewBuilder
    private func sidebarContent(
        entries: [LibraryEntryPresentation],
        style: ReaderThemeStyle
    ) -> some View {
        let palette = style.palette
        let cardShape = RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)

        Group {
            switch state.availability {
            case let .loading(message):
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(LibraryPresentationBuilder.sidebarLoadingMessage(from: message))
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(LibraryAccessibilityID.sidebarLoadingState)

            case let .unavailable(title, message, canRetry):
                let copy = LibraryPresentationBuilder.sidebarUnavailableCopy(
                    title: title,
                    message: message
                )
                VStack(alignment: .leading, spacing: 10) {
                    ReaderStatusBadge(
                        "Unavailable",
                        variant: .warning,
                        symbolName: "exclamationmark.triangle.fill"
                    )

                    Text(copy.title)
                        .font(style.typography.uiTitleFont)
                        .foregroundStyle(palette.text.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(copy.message)
                        .font(style.typography.uiMutedFont)
                        .foregroundStyle(palette.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)

                    if canRetry, let onRetry = actions.onRetry {
                        Button("Retry") {
                            onRetry()
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .primary))
                        .accessibilityIdentifier(LibraryAccessibilityID.sidebarUnavailableRetryButton)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(LibraryAccessibilityID.sidebarUnavailableState)

            case .ready:
                if entries.isEmpty {
                    VStack(spacing: 10) {
                        IllustratedEmptySceneView(kind: .library)
                            .readerThemeStyle(style)

                        Text("No recent documents")
                            .font(style.typography.uiTitleFont)
                            .foregroundStyle(palette.text.color)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("Open an EPUB or PDF to start building your library.")
                            .font(style.typography.uiMutedFont)
                            .foregroundStyle(palette.textMuted.color)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Button("Open a document…") {
                            actions.onOpenDocumentPicker()
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .primary))
                        .disabled(!state.canOpenDocuments)
                        .accessibilityIdentifier(LibraryAccessibilityID.sidebarEmptyOpenButton)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(LibraryAccessibilityID.sidebarEmptyState)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(entries) { presentation in
                            LibraryDocumentRowView(
                                presentation: presentation,
                                layoutStyle: .sidebar,
                                style: style,
                                isCompactWidth: true,
                                onOpen: actions.onOpenRecent,
                                onRemove: actions.onRemoveRecent
                            )
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(LibraryAccessibilityID.sidebarList)
                }
            }
        }
        .background(cardShape.fill(palette.surface.color))
        .overlay(cardShape.strokeBorder(palette.border.color, lineWidth: style.borderWidth))
    }
}
