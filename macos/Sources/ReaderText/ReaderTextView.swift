import AppKit
import ReaderCore
import ReaderDesign
import SwiftUI

/// Public SwiftUI reading surface for displaying a ``DocumentSection`` with semantic formatting,
/// off-main UTF-16 sentence indexing, simultaneous selectable text and playback highlighting,
/// adaptive themes/typography, keyboard access, and VoiceOver support.
public struct ReaderTextView: View {
    private let documentID: DocumentID?
    private let section: DocumentSection
    private let highlightedChunkIndex: Int?
    private let autoScrollToHighlight: Bool
    private let scrollRequestToken: Int
    private let themeOverride: ReaderTheme?
    private let fontSizeOverride: Int?
    private let precomputedLayout: PreparedSectionLayout?
    private let actions: ReaderTextActions

    @Environment(\.explicitReaderThemeStyle) private var injectedStyle
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    @State private var preparedRecord: PreparedSectionRecord?
    @State private var isSurfaceFocused: Bool = false

    public init(
        documentID: DocumentID? = nil,
        section: DocumentSection,
        highlightedChunkIndex: Int? = nil,
        autoScrollToHighlight: Bool = true,
        scrollRequestToken: Int = 0,
        themeOverride: ReaderTheme? = nil,
        fontSizeOverride: Int? = nil,
        precomputedLayout: PreparedSectionLayout? = nil,
        actions: ReaderTextActions = .none
    ) {
        self.documentID = documentID
        self.section = section
        self.highlightedChunkIndex = highlightedChunkIndex
        self.autoScrollToHighlight = autoScrollToHighlight
        self.scrollRequestToken = scrollRequestToken
        self.themeOverride = themeOverride
        self.fontSizeOverride = fontSizeOverride
        self.precomputedLayout = precomputedLayout
        self.actions = actions
    }

    private var renderKey: ReaderSectionRenderKey {
        ReaderSectionRenderKey(documentID: documentID, section: section)
    }

    private var resolvedStyle: ReaderThemeStyle {
        let liveAccessibility = ReaderAccessibilityPreferences(
            contrast: ReaderContrastMode(colorSchemeContrast),
            reduceMotion: reduceMotion,
            differentiateWithoutColor: differentiateWithoutColor,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        return ReaderThemeStyle.resolved(
            injected: injectedStyle,
            themeOverride: themeOverride,
            fontSizeOverride: fontSizeOverride,
            liveAccessibility: liveAccessibility
        )
    }

    private func resolvedActivePrepared(
        for key: ReaderSectionRenderKey,
        validatedPrecomputed: PreparedSectionLayout?
    ) -> PreparedSectionRecord? {
        if let validatedPrecomputed {
            return PreparedSectionRecord(key: key, layout: validatedPrecomputed)
        }
        if let preparedRecord, preparedRecord.key == key {
            return preparedRecord
        }
        return nil
    }

    public var body: some View {
        let key = renderKey
        let style = resolvedStyle
        let palette = style.palette
        let validatedPrecomputed = precomputedLayout.flatMap { $0.matches(key) ? $0 : nil }
        let prepared = resolvedActivePrepared(for: key, validatedPrecomputed: validatedPrecomputed)
        let taskID = LayoutPreparationTaskID(
            renderKey: key,
            needsAsyncBuild: validatedPrecomputed == nil
        )

        VStack(spacing: 0) {
            if let statusBanner = statusBannerConfiguration(prepared: prepared) {
                HStack(spacing: 8) {
                    ReaderStatusBadge(
                        statusBanner.title,
                        variant: statusBanner.variant,
                        symbolName: statusBanner.symbolName
                    )
                    if let detail = statusBanner.detail {
                        Text(detail)
                            .font(style.typography.uiMutedFont)
                            .foregroundStyle(palette.textMuted.color)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.surface.color)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(palette.border.color)
                        .frame(height: 1)
                }
            }

            ReaderPlatformTextViewRepresentable(
                expectedRenderKey: key,
                prepared: prepared,
                style: style,
                highlightedChunkIndex: highlightedChunkIndex,
                autoScrollToHighlight: autoScrollToHighlight,
                scrollRequestToken: scrollRequestToken,
                actions: actions,
                onFocusChange: { focused in
                    isSurfaceFocused = focused
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.readerBackground.color)
        .clipShape(RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .strokeBorder(
                    isSurfaceFocused ? palette.focusRing.color : palette.border.color,
                    lineWidth: isSurfaceFocused ? style.metrics.emphasizedBorderWidth : style.borderWidth
                )
        )
        .readerThemeStyle(style)
        .task(id: taskID) {
            guard taskID.needsAsyncBuild else {
                return
            }
            let targetKey = taskID.renderKey
            if preparedRecord?.key == targetKey {
                return
            }
            do {
                let built = try await ReaderTextLayoutBuilder.buildAsync(
                    section: targetKey.section,
                    documentID: targetKey.documentID
                )
                guard !Task.isCancelled else {
                    return
                }
                preparedRecord = PreparedSectionRecord(key: targetKey, layout: built)
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    private func statusBannerConfiguration(prepared: PreparedSectionRecord?) -> StatusBannerConfiguration? {
        if section.paragraphs.isEmpty && section.needsOCR {
            return StatusBannerConfiguration(
                title: "Offline OCR Recommended",
                detail: "This page appears to be a scan or figure without embedded text.",
                variant: .warning,
                symbolName: "doc.text.viewfinder"
            )
        }
        let hasOCRContent = section.ocrApplied
            || prepared?.layout.hasOCRContent == true
            || section.paragraphs.contains(where: { $0.kind == .ocr })
            || section.chunks.contains(where: \.isOCR)
        if hasOCRContent {
            return StatusBannerConfiguration(
                title: "OCR Text",
                detail: nil,
                variant: .ok,
                symbolName: "text.viewfinder"
            )
        }
        return nil
    }
}

private struct LayoutPreparationTaskID: Equatable {
    let renderKey: ReaderSectionRenderKey
    let needsAsyncBuild: Bool
}

private struct PreparedSectionRecord: Equatable {
    let key: ReaderSectionRenderKey
    let layout: PreparedSectionLayout
}

private struct StatusBannerConfiguration {
    let title: String
    let detail: String?
    let variant: ReaderBadgeVariant
    let symbolName: String
}

/// Narrow `NSViewRepresentable` bridging ``ReaderPlatformTextView`` into SwiftUI with stable identity.
@MainActor
private struct ReaderPlatformTextViewRepresentable: NSViewRepresentable {
    let expectedRenderKey: ReaderSectionRenderKey
    let prepared: PreparedSectionRecord?
    let style: ReaderThemeStyle
    let highlightedChunkIndex: Int?
    let autoScrollToHighlight: Bool
    let scrollRequestToken: Int
    let actions: ReaderTextActions
    let onFocusChange: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let isMatched = prepared?.key == expectedRenderKey
        let pair = ReaderPlatformTextView.makeScrollablePair(
            style: style,
            actions: isMatched ? actions : .none
        )
        pair.textView.onFocusChange = onFocusChange
        context.coordinator.textView = pair.textView

        if let prepared, isMatched {
            pair.textView.apply(
                layout: prepared.layout,
                style: style,
                resetScroll: true,
                identityChanged: true,
                updatedActions: actions,
                deferSelectionNotification: true
            )
            context.coordinator.appliedRenderKey = prepared.key
            context.coordinator.appliedStyle = style
            pair.textView.updateHighlight(
                chunkIndex: highlightedChunkIndex,
                scroll: autoScrollToHighlight
            )
            context.coordinator.lastHighlightedChunkIndex = highlightedChunkIndex
            context.coordinator.lastScrollRequestToken = scrollRequestToken
        } else {
            pair.textView.clearForPendingSection(
                style: style,
                deferSelectionNotification: true
            )
            context.coordinator.appliedRenderKey = nil
            context.coordinator.appliedStyle = style
            context.coordinator.lastHighlightedChunkIndex = nil
            context.coordinator.lastScrollRequestToken = scrollRequestToken
        }
        return pair.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else {
            return
        }
        textView.onFocusChange = onFocusChange

        if let prepared, prepared.key == expectedRenderKey {
            let keyChanged = context.coordinator.appliedRenderKey != prepared.key
            let styleChanged = context.coordinator.appliedStyle != style
            let layoutChanged = textView.preparedLayout != prepared.layout
            let wasPending = textView.isPendingSection

            if keyChanged || styleChanged || layoutChanged || wasPending {
                textView.apply(
                    layout: prepared.layout,
                    style: style,
                    resetScroll: keyChanged || wasPending,
                    identityChanged: keyChanged || wasPending,
                    updatedActions: actions,
                    deferSelectionNotification: true
                )
                context.coordinator.appliedRenderKey = prepared.key
                context.coordinator.appliedStyle = style
            } else {
                textView.actions = actions
            }

            let highlightChanged = context.coordinator.lastHighlightedChunkIndex != highlightedChunkIndex
            let scrollRequested = context.coordinator.lastScrollRequestToken != scrollRequestToken
            if highlightChanged || scrollRequested || keyChanged || layoutChanged || wasPending {
                let shouldScroll = autoScrollToHighlight && (highlightChanged || scrollRequested || keyChanged || wasPending)
                textView.updateHighlight(
                    chunkIndex: highlightedChunkIndex,
                    scroll: shouldScroll
                )
                context.coordinator.lastHighlightedChunkIndex = highlightedChunkIndex
                context.coordinator.lastScrollRequestToken = scrollRequestToken
            }
        } else {
            textView.clearForPendingSection(
                style: style,
                deferSelectionNotification: true
            )
            context.coordinator.appliedRenderKey = nil
            context.coordinator.appliedStyle = style
            context.coordinator.lastHighlightedChunkIndex = nil
            context.coordinator.lastScrollRequestToken = scrollRequestToken
        }
    }

    @MainActor
    final class Coordinator {
        weak var textView: ReaderPlatformTextView?
        var appliedRenderKey: ReaderSectionRenderKey?
        var appliedStyle: ReaderThemeStyle?
        var lastHighlightedChunkIndex: Int?
        var lastScrollRequestToken: Int = 0
    }
}
