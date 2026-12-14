import ReaderCore
import ReaderDesign
import SwiftUI

/// Separate reusable native macOS SwiftUI sentence queue panel supporting section narration,
/// selection narration mode, active sentence tracking, click-to-read, auto-scroll,
/// keyboard navigation, and VoiceOver access.
public struct SentenceQueuePanelView: View {
    private let presentation: SentenceQueuePresentation
    private let actions: SentenceQueueActions

    @ResolvedNavigationThemeStyle private var style
    @State private var focusedItemID: SentenceQueueItemID?
    @State private var hoveredItemID: SentenceQueueItemID?
    @State private var previewCache = QueuePreviewCache()
    @FocusState private var isQueueFocused: Bool

    public init(
        presentation: SentenceQueuePresentation,
        actions: SentenceQueueActions = .none
    ) {
        self.presentation = presentation
        self.actions = actions
    }

    public var body: some View {
        let palette = style.palette
        let rows = QueueRowIndexCollection(presentation: presentation)
        let contentScope = QueueContentScope(presentation: presentation)
        let activeID = presentation.activeItemID
        let scrollTrigger = QueueAutoScrollTrigger(
            activeItemID: activeID,
            autoScrollToActive: presentation.autoScrollToActive,
            scrollRequestToken: presentation.scrollRequestToken
        )

        VStack(spacing: 10) {
            headerSection

            NavigationListContainer(isFocused: isQueueFocused) {
                if presentation.isPreparingSelection {
                    preparingSelectionView
                } else if rows.isEmpty {
                    emptyQueueView
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(rows) { rowRef in
                                    if let item = makeItem(
                                        at: rowRef.index,
                                        id: rowRef.id,
                                        scope: contentScope
                                    ) {
                                        queueRow(item: item, totalCount: rows.count)
                                            .id(rowRef.id)
                                    }
                                }
                            }
                            .padding(6)
                        }
                        .focusable(true)
                        .focused($isQueueFocused)
                        .focusEffectDisabled(true)
                        .onKeyPress(.upArrow) {
                            moveFocus(.previous, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.downArrow) {
                            moveFocus(.next, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.home) {
                            moveFocus(.first, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.end) {
                            moveFocus(.last, rows: rows, proxy: proxy)
                        }
                        .onKeyPress(.return) {
                            activateFocusedItem(in: rows)
                        }
                        .onKeyPress(.space) {
                            activateFocusedItem(in: rows)
                        }
                        .onAppear {
                            if presentation.autoScrollToActive, let activeID {
                                scrollToItem(activeID, proxy: proxy, animated: false)
                            }
                        }
                        .onChange(of: scrollTrigger) { _, newTrigger in
                            guard newTrigger.autoScrollToActive,
                                  let targetID = newTrigger.activeItemID else {
                                return
                            }
                            scrollToItem(
                                targetID,
                                proxy: proxy,
                                animated: !$style.reduced
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: contentScope) { _, _ in
            focusedItemID = nil
            hoveredItemID = nil
        }
        .padding(10)
        .frame(minWidth: 210, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .fill(palette.surface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.queuePanel)
    }

    private var headerSection: some View {
        let palette = style.palette
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(presentation.headerTitle)
                    .font(style.typography.uiTitleFont)
                    .foregroundStyle(palette.text.color)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(presentation.countText)
                    .font(style.typography.uiMutedFont.monospacedDigit())
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
                    .accessibilityLabel("Sentence \(presentation.countText)")
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.queueHeaderCount)
            }

            if presentation.isSelectionMode {
                HStack(spacing: 8) {
                    ReaderStatusBadge(
                        presentation.isPreparingSelection ? "Preparing" : "Selection",
                        variant: presentation.isPreparingSelection ? .neutral : .ok,
                        symbolName: "text.quote"
                    )
                    .accessibilityIdentifier(ReaderNavigationAccessibilityID.queueSelectionBadge)

                    Spacer(minLength: 4)

                    if let onClear = actions.onClearSelectionQueue {
                        Button("Back to Section") {
                            onClear()
                        }
                        .buttonStyle(ReaderButtonStyle(variant: .secondary))
                        .accessibilityIdentifier(ReaderNavigationAccessibilityID.queueClearSelectionButton)
                    }
                }
            } else if let subtitle = presentation.subtitle {
                Text(subtitle)
                    .font(style.typography.uiBadgeFont)
                    .foregroundStyle(palette.textMuted.color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette.surfaceAlt.color,
                            palette.highlightBackground.color.opacity(0.34),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
    }

    private var preparingSelectionView: some View {
        let palette = style.palette
        return VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text("Preparing selection…")
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)
            Text("Splitting selected passage into spoken sentences.")
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.textMuted.color)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.queueLoadingState)
    }

    private var emptyQueueView: some View {
        let title: String
        let message: String
        let symbol: String
        let badgeText: String?
        let badgeVariant: ReaderBadgeVariant

        if presentation.isSelectionMode {
            symbol = "text.quote"
            title = "No selection sentences"
            message = "Select readable text in the document to build a selection queue."
            badgeText = nil
            badgeVariant = .neutral
        } else if presentation.needsOCR {
            symbol = "doc.text.viewfinder"
            title = "No readable text"
            message = "Run offline OCR on this page to extract spoken sentences."
            badgeText = "Offline OCR Recommended"
            badgeVariant = .warning
        } else {
            symbol = "text.line.first.and.arrowtriangle.forward"
            title = "No sentences in queue"
            message = "This section does not contain spoken sentences."
            badgeText = nil
            badgeVariant = .neutral
        }

        return NavigationEmptyStateView(
            symbolName: symbol,
            illustratedScene: .queue,
            title: title,
            message: message,
            badgeText: badgeText,
            badgeVariant: badgeVariant,
            accessibilityIdentifier: ReaderNavigationAccessibilityID.queueEmptyState
        )
    }

    @ViewBuilder
    private func queueRow(
        item: SentenceQueueItem,
        totalCount: Int
    ) -> some View {
        let palette = style.palette
        let isFocusedRow = isQueueFocused && focusedItemID == item.id
        let isHoveredRow = hoveredItemID == item.id
        let backgroundColor: ThemeColor = if item.isActive {
            palette.highlightBackground
        } else if isHoveredRow {
            palette.surfaceAlt
        } else {
            ThemeColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        let textColor: ThemeColor = item.isActive ? palette.highlightForeground : palette.text
        let borderColor: ThemeColor? = if isFocusedRow {
            palette.focusRing
        } else if item.isActive && style.accessibility.prefersEmphasizedBorders {
            palette.playbackAccent
        } else if item.isActive {
            palette.playbackAccent.withAlpha(0.45)
        } else {
            nil
        }

        Button {
            focusedItemID = item.id
            SentenceQueueBuilder.activate(item: item, actions: actions)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                NavigationLocationIndicator(isActive: item.isActive)
                    .frame(minHeight: 18)

                leadingBadge(for: item, palette: palette)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.previewText)
                        .font(style.typography.uiBodyFont.weight(item.isActive ? .semibold : .regular))
                        .foregroundStyle(textColor.color)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if item.isOCR {
                        Text("OCR")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.ocrTagForeground.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.ocrTagBackground.color)
                            )
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        borderColor?.color ?? .clear,
                        lineWidth: borderColor == nil ? 0 : style.borderWidth
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.text)
        .onHover { hovering in
            if hovering {
                hoveredItemID = item.id
            } else if hoveredItemID == item.id {
                hoveredItemID = nil
            }
        }
        .accessibilityLabel(
            SentenceQueueBuilder.accessibilityLabel(
                for: item,
                totalCount: totalCount,
                playbackState: presentation.playbackState
            )
        )
        .accessibilityHint("Activates to read starting from sentence \(item.ordinalNumber).")
        .accessibilityAddTraits(item.isActive ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.queueRow(item.id))
    }

    @ViewBuilder
    private func leadingBadge(
        for item: SentenceQueueItem,
        palette: ReaderColorPalette
    ) -> some View {
        Group {
            if item.isActive {
                if presentation.playbackState == .playing || presentation.playbackState == .buffering {
                    MiniHarmonicWaveBadgeView(isAnimating: presentation.playbackState == .playing)
                        .readerThemeStyle(style)
                } else {
                    Image(systemName: SentenceQueueBuilder.activeSymbolName(for: presentation.playbackState))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.playbackAccent.color)
                }
            } else {
                Text("\(item.ordinalNumber)")
                    .font(style.typography.uiBadgeFont.monospacedDigit())
                    .foregroundStyle(palette.textMuted.color)
            }
        }
        .frame(minWidth: 22, alignment: .trailing)
        .padding(.top, 2)
        .accessibilityHidden(true)
    }

    private func makeItem(
        at index: Int,
        id: SentenceQueueItemID,
        scope: QueueContentScope
    ) -> SentenceQueueItem? {
        let activeIndex = presentation.validActiveIndex
        switch presentation.mode {
        case let .section(_, _, _, chunks, _, _):
            guard chunks.indices.contains(index) else { return nil }
            let chunk = chunks[index]
            let preview = previewCache.previewText(for: chunk.text, at: index, scope: scope)
            return SentenceQueueItem(
                id: id,
                index: index,
                text: chunk.text,
                previewText: preview,
                isOCR: chunk.isOCR,
                isActive: activeIndex == index,
                isSelectionItem: false
            )
        case let .selection(chunks, _, _, _, _):
            guard chunks.indices.contains(index) else { return nil }
            let text = chunks[index]
            let preview = previewCache.previewText(for: text, at: index, scope: scope)
            return SentenceQueueItem(
                id: id,
                index: index,
                text: text,
                previewText: preview,
                isOCR: false,
                isActive: activeIndex == index,
                isSelectionItem: true
            )
        }
    }

    private func scrollToItem(
        _ targetID: SentenceQueueItemID,
        proxy: ScrollViewProxy,
        animated: Bool
    ) {
        if animated, let animation = $style.scroll {
            withAnimation(animation) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        } else {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    private func moveFocus(
        _ step: NavigationFocusStep,
        rows: QueueRowIndexCollection,
        proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let currentIndex = focusedItemID.flatMap { rows.index(of: $0) }
        let nextIndex: Int = switch step {
        case .first:
            0
        case .last:
            rows.count - 1
        case .previous:
            if let currentIndex {
                max(0, currentIndex - 1)
            } else {
                rows.count - 1
            }
        case .next:
            if let currentIndex {
                min(rows.count - 1, currentIndex + 1)
            } else {
                0
            }
        }
        let nextID = rows[nextIndex].id
        focusedItemID = nextID
        scrollToItem(nextID, proxy: proxy, animated: !$style.reduced)
        return .handled
    }

    private func activateFocusedItem(in rows: QueueRowIndexCollection) -> KeyPress.Result {
        guard let focusedItemID,
              let index = rows.index(of: focusedItemID) else {
            return .ignored
        }
        if presentation.isSelectionMode {
            actions.onReadSelectionChunk(index)
        } else {
            actions.onReadSectionChunk(index)
        }
        return .handled
    }
}

private struct QueueAutoScrollTrigger: Equatable {
    let activeItemID: SentenceQueueItemID?
    let autoScrollToActive: Bool
    let scrollRequestToken: Int
}

private enum QueueContentModeScope: Equatable {
    case section(sectionIndex: Int)
    case selection(selectionRevision: Int)
}

private struct QueueContentScope: Equatable {
    let documentID: DocumentID?
    let mode: QueueContentModeScope
    let count: Int

    init(presentation: SentenceQueuePresentation) {
        self.documentID = presentation.documentID
        switch presentation.mode {
        case let .section(sectionIndex, _, _, chunks, _, _):
            self.mode = .section(sectionIndex: sectionIndex)
            self.count = chunks.count
        case let .selection(chunks, _, _, selectionRevision, _):
            self.mode = .selection(selectionRevision: selectionRevision)
            self.count = chunks.count
        }
    }
}

private struct QueueRowRef: Identifiable {
    let id: SentenceQueueItemID
    let index: Int
}

private struct QueueRowIndexCollection: RandomAccessCollection {
    let count: Int
    let documentID: DocumentID?
    let mode: QueueContentModeScope

    init(presentation: SentenceQueuePresentation) {
        self.documentID = presentation.documentID
        switch presentation.mode {
        case let .section(sectionIndex, _, _, chunks, _, _):
            self.mode = .section(sectionIndex: sectionIndex)
            self.count = chunks.count
        case let .selection(chunks, _, _, selectionRevision, _):
            self.mode = .selection(selectionRevision: selectionRevision)
            self.count = chunks.count
        }
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    subscript(position: Int) -> QueueRowRef {
        let id: SentenceQueueItemID = switch mode {
        case let .section(sectionIndex):
            .sectionChunk(documentID: documentID, sectionIndex: sectionIndex, chunkIndex: position)
        case let .selection(selectionRevision):
            .selectionChunk(documentID: documentID, selectionRevision: selectionRevision, index: position)
        }
        return QueueRowRef(id: id, index: position)
    }

    func index(of id: SentenceQueueItemID) -> Int? {
        switch (mode, id) {
        case let (.section(sectionIndex), .sectionChunk(docID, rowSectionIndex, chunkIndex)):
            guard docID == documentID, rowSectionIndex == sectionIndex, (0..<count).contains(chunkIndex) else {
                return nil
            }
            return chunkIndex
        case let (.selection(selectionRevision), .selectionChunk(docID, rowRevision, index)):
            guard docID == documentID, rowRevision == selectionRevision, (0..<count).contains(index) else {
                return nil
            }
            return index
        default:
            return nil
        }
    }
}

@MainActor
private final class QueuePreviewCache {
    private var scope: QueueContentScope?
    private var entries: [Int: (source: String, preview: String)] = [:]

    func previewText(for source: String, at index: Int, scope: QueueContentScope) -> String {
        if self.scope != scope {
            self.scope = scope
            entries.removeAll(keepingCapacity: true)
        }
        if let cached = entries[index], cached.source == source {
            return cached.preview
        }
        let preview = SentenceQueueBuilder.previewText(for: source)
        entries[index] = (source: source, preview: preview)
        return preview
    }
}
