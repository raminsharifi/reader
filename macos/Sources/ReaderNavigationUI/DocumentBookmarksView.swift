import ReaderCore
import ReaderDesign
import SwiftUI

/// Native SwiftUI bookmarks list supporting precise jump, add current passage, and remove actions
/// across pointer, context menu, keyboard, and VoiceOver interactions.
public struct DocumentBookmarksView: View {
    private let documentID: DocumentID?
    private let bookmarks: [BookmarkEntry]
    private let format: DocumentFormat
    private let currentPosition: ReadingPosition?
    private let canAddBookmark: Bool
    private let isMutating: Bool
    private let errorMessage: String?
    private let onJump: @MainActor @Sendable (ReadingPosition) -> Void
    private let onAdd: @MainActor @Sendable () -> Void
    private let onRemove: @MainActor @Sendable (ReadingPosition) -> Void

    @ResolvedNavigationThemeStyle private var style
    @State private var focusedItem: ScopedBookmarkFocus?
    @State private var hoveredItem: ScopedBookmarkFocus?
    @FocusState private var isListFocused: Bool

    public init(
        documentID: DocumentID? = nil,
        bookmarks: [BookmarkEntry],
        format: DocumentFormat = .epub,
        currentPosition: ReadingPosition? = nil,
        canAddBookmark: Bool = true,
        isMutating: Bool = false,
        errorMessage: String? = nil,
        onJump: @escaping @MainActor @Sendable (ReadingPosition) -> Void = { _ in },
        onAdd: @escaping @MainActor @Sendable () -> Void = {},
        onRemove: @escaping @MainActor @Sendable (ReadingPosition) -> Void = { _ in }
    ) {
        self.documentID = documentID
        self.bookmarks = bookmarks
        self.format = format
        self.currentPosition = currentPosition
        self.canAddBookmark = canAddBookmark
        self.isMutating = isMutating
        self.errorMessage = errorMessage
        self.onJump = onJump
        self.onAdd = onAdd
        self.onRemove = onRemove
    }

    public var body: some View {
        let items = BookmarkListBuilder.buildItems(
            from: bookmarks,
            format: format,
            currentPosition: currentPosition
        )

        VStack(spacing: 10) {
            headerBar(count: items.count)

            if let trimmedError = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedError.isEmpty {
                errorBanner(message: trimmedError)
            }

            NavigationListContainer(isFocused: isListFocused) {
                if items.isEmpty {
                    NavigationEmptyStateView(
                        symbolName: "bookmark",
                        illustratedScene: .bookmarks,
                        title: "No bookmarks yet",
                        message: canAddBookmark
                            ? "Add a bookmark to save the current passage and jump back anytime."
                            : "Open a document to create and manage passage bookmarks.",
                        accessibilityIdentifier: ReaderNavigationAccessibilityID.bookmarksEmptyState
                    )
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(items) { item in
                                    bookmarkRow(item: item)
                                        .id(item.id)
                                }
                            }
                            .padding(6)
                        }
                        .focusable(true)
                        .focused($isListFocused)
                        .focusEffectDisabled(true)
                        .onKeyPress(.upArrow) {
                            moveFocus(.previous, items: items, proxy: proxy)
                        }
                        .onKeyPress(.downArrow) {
                            moveFocus(.next, items: items, proxy: proxy)
                        }
                        .onKeyPress(.home) {
                            moveFocus(.first, items: items, proxy: proxy)
                        }
                        .onKeyPress(.end) {
                            moveFocus(.last, items: items, proxy: proxy)
                        }
                        .onKeyPress(.return) {
                            activateFocusedBookmark(in: items)
                        }
                        .onKeyPress(.space) {
                            activateFocusedBookmark(in: items)
                        }
                        .onKeyPress(.delete) {
                            removeFocusedBookmark(in: items)
                        }
                        .onKeyPress(.deleteForward) {
                            removeFocusedBookmark(in: items)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: documentID) { _, _ in
            focusedItem = nil
            hoveredItem = nil
            isListFocused = false
        }
        .onDisappear {
            focusedItem = nil
            hoveredItem = nil
            isListFocused = false
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.bookmarksContainer)
    }

    private func headerBar(count: Int) -> some View {
        let palette = style.palette
        return HStack(spacing: 8) {
            Text("Bookmarks")
                .font(style.typography.uiTitleFont)
                .foregroundStyle(palette.text.color)

            Text("\(count)")
                .font(style.typography.uiBadgeFont.monospacedDigit())
                .foregroundStyle(palette.textMuted.color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(palette.surfaceAlt.color)
                )
                .accessibilityLabel("\(count) \(count == 1 ? "bookmark" : "bookmarks")")

            Spacer(minLength: 4)

            if isMutating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Updating bookmarks")
            }

            Button {
                guard canAddBookmark && !isMutating else { return }
                onAdd()
            } label: {
                Label("Add", systemImage: "bookmark.fill")
            }
            .buttonStyle(ReaderButtonStyle(variant: .secondary))
            .disabled(!canAddBookmark || isMutating)
            .help("Bookmark current passage")
            .accessibilityLabel("Bookmark current passage")
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.bookmarksAddButton)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette.surface.color,
                            palette.highlightBackground.color.opacity(0.32),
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

    private func errorBanner(message: String) -> some View {
        let palette = style.palette
        return HStack(alignment: .top, spacing: 8) {
            ReaderStatusBadge("Error", variant: .warning)
            Text(message)
                .font(style.typography.uiMutedFont)
                .foregroundStyle(palette.text.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .fill(palette.badgeWarningBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.surfaceCornerRadius, style: .continuous)
                .strokeBorder(palette.badgeWarningForeground.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(ReaderNavigationAccessibilityID.bookmarksErrorBanner)
    }

    @ViewBuilder
    private func bookmarkRow(item: BookmarkItemPresentation) -> some View {
        let palette = style.palette
        let isFocusedRow = isListFocused && activeFocusedItemID == item.id
        let isHoveredRow = activeHoveredItemID == item.id
        let backgroundColor: ThemeColor = if item.isCurrentPosition {
            palette.highlightBackground
        } else if isHoveredRow {
            palette.surfaceAlt
        } else {
            ThemeColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        let titleColor: ThemeColor = item.isCurrentPosition ? palette.highlightForeground : palette.text
        let subtitleColor: ThemeColor = item.isCurrentPosition ? palette.highlightForeground : palette.textMuted
        let borderColor: ThemeColor? = if isFocusedRow {
            palette.focusRing
        } else if item.isCurrentPosition && style.accessibility.prefersEmphasizedBorders {
            palette.playbackAccent
        } else {
            nil
        }

        HStack(alignment: .top, spacing: 8) {
            Button {
                isListFocused = true
                focusedItem = ScopedBookmarkFocus(documentID: documentID, itemID: item.id)
                onJump(item.position)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: item.isCurrentPosition ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(item.isCurrentPosition ? palette.playbackAccent.color : palette.textMuted.color)
                        .padding(.top, 2)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.label)
                            .font(style.typography.uiBodyFont.weight(item.isCurrentPosition ? .semibold : .medium))
                            .foregroundStyle(titleColor.color)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            Text(item.locationSummary)
                                .font(style.typography.uiBadgeFont)
                                .foregroundStyle(subtitleColor.color)
                                .lineLimit(1)

                            if item.isCurrentPosition {
                                Text("Current")
                                    .font(style.typography.uiBadgeFont)
                                    .foregroundStyle(palette.playbackAccent.color)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.label)
            .accessibilityLabel(BookmarkListBuilder.accessibilityLabel(for: item))
            .accessibilityHint("Activates to jump to \(item.locationSummary).")
            .accessibilityAddTraits(item.isCurrentPosition ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction(named: "Remove Bookmark") {
                guard !isMutating else { return }
                onRemove(item.position)
            }
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.bookmarkRow(item.id))

            Button {
                guard !isMutating else { return }
                onRemove(item.position)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textMuted.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isMutating)
            .help("Remove Bookmark")
            .accessibilityLabel("Remove bookmark \(item.label)")
            .accessibilityIdentifier(ReaderNavigationAccessibilityID.bookmarkRemoveButton(item.id))
        }
        .padding(.horizontal, 8)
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
        .onHover { hovering in
            if hovering {
                hoveredItem = ScopedBookmarkFocus(documentID: documentID, itemID: item.id)
            } else if hoveredItem?.documentID == documentID && hoveredItem?.itemID == item.id {
                hoveredItem = nil
            }
        }
        .contextMenu {
            Button("Jump to Bookmark") {
                onJump(item.position)
            }
            Divider()
            Button("Remove Bookmark", role: .destructive) {
                guard !isMutating else { return }
                onRemove(item.position)
            }
            .disabled(isMutating)
        }
    }

    private var activeFocusedItemID: BookmarkItemID? {
        guard let focusedItem, focusedItem.documentID == documentID else {
            return nil
        }
        return focusedItem.itemID
    }

    private var activeHoveredItemID: BookmarkItemID? {
        guard let hoveredItem, hoveredItem.documentID == documentID else {
            return nil
        }
        return hoveredItem.itemID
    }

    private func moveFocus(
        _ step: NavigationFocusStep,
        items: [BookmarkItemPresentation],
        proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        guard let nextID = LinearNavigationFocus.nextID(
            from: activeFocusedItemID,
            in: items.map(\.id),
            step: step
        ) else {
            return .ignored
        }
        focusedItem = ScopedBookmarkFocus(documentID: documentID, itemID: nextID)
        if let animation = $style.scroll {
            withAnimation(animation) {
                proxy.scrollTo(nextID, anchor: .center)
            }
        } else {
            proxy.scrollTo(nextID, anchor: .center)
        }
        return .handled
    }

    private func activateFocusedBookmark(in items: [BookmarkItemPresentation]) -> KeyPress.Result {
        guard let focusedItemID = activeFocusedItemID,
              let item = items.first(where: { $0.id == focusedItemID }) else {
            return .ignored
        }
        onJump(item.position)
        return .handled
    }

    private func removeFocusedBookmark(in items: [BookmarkItemPresentation]) -> KeyPress.Result {
        guard !isMutating,
              let focusedItemID = activeFocusedItemID,
              let item = items.first(where: { $0.id == focusedItemID }) else {
            return .ignored
        }
        onRemove(item.position)
        return .handled
    }
}

private struct ScopedBookmarkFocus: Equatable {
    let documentID: DocumentID?
    let itemID: BookmarkItemID
}
