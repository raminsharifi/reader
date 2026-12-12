import Foundation
import ReaderCore
import ReaderDesign
import ReaderLibraryUI
import ReaderNavigationUI
import ReaderState
import SwiftUI

/// Reusable macOS `NavigationSplitView` sidebar uniting the Library surface
/// (``ReaderLibrarySidebarView`` -> ``LibrarySidebarContentView``) and open-book navigation tabs
/// (``ReaderDocumentNavigationView`` -> ``DocumentNavigationSidebarView`` for Contents, Bookmarks,
/// and Search with active metadata and cover).
///
/// Injects a single ``AppModel``, external file-picker callback, and shell-owned navigation
/// bindings while preserving all approved child views, attaching root-level library monitoring
/// regardless of active section, and limiting `@Observable` observation to active sidebar surfaces.
public struct ReaderSidebarView: View {
    private let model: AppModel
    @Binding private var selectedSection: ReaderSidebarSection
    @Binding private var selectedDocumentTab: ReaderSidebarTab
    private let injectedController: ReaderLibraryController?
    private let fileExistenceProbe: LibraryFileExistenceProbe
    private let showsMetadataCard: Bool
    private let showsLibraryHeader: Bool
    private let showsLibraryOpenAction: Bool
    private let referenceDate: Date?
    private let applyPreferredColorScheme: Bool
    private let onOpenDocumentPicker: @MainActor @Sendable () -> Void
    private let onDocumentOpened: (@MainActor @Sendable (String) -> Void)?

    @ResolvedSidebarThemeStyle private var style: ReaderThemeStyle
    @State private var ownedController: ReaderLibraryController?
    @FocusState private var focusedSection: ReaderSidebarSection?

    public init(
        model: AppModel,
        selectedSection: Binding<ReaderSidebarSection>,
        selectedDocumentTab: Binding<ReaderSidebarTab>,
        libraryController: ReaderLibraryController? = nil,
        fileExistenceProbe: @escaping LibraryFileExistenceProbe = LibraryFileAvailabilityMonitor.defaultFileExistenceProbe,
        showsMetadataCard: Bool = true,
        showsLibraryHeader: Bool = true,
        showsLibraryOpenAction: Bool = true,
        referenceDate: Date? = nil,
        applyPreferredColorScheme: Bool = false,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.model = model
        self._selectedSection = selectedSection
        self._selectedDocumentTab = selectedDocumentTab
        self.injectedController = libraryController
        self.fileExistenceProbe = fileExistenceProbe
        self.showsMetadataCard = showsMetadataCard
        self.showsLibraryHeader = showsLibraryHeader
        self.showsLibraryOpenAction = showsLibraryOpenAction
        self.referenceDate = referenceDate
        self.applyPreferredColorScheme = applyPreferredColorScheme
        self.onOpenDocumentPicker = onOpenDocumentPicker
        self.onDocumentOpened = onDocumentOpened
        self._style = ResolvedSidebarThemeStyle(preferences: model.preferences)
    }

    public init(
        model: AppModel,
        navigation: ReaderSidebarNavigationModel,
        showsMetadataCard: Bool = true,
        showsLibraryHeader: Bool = true,
        showsLibraryOpenAction: Bool = true,
        referenceDate: Date? = nil,
        applyPreferredColorScheme: Bool = false,
        onOpenDocumentPicker: @escaping @MainActor @Sendable () -> Void,
        onDocumentOpened: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        @Bindable var bindableNavigation = navigation
        let resolvedOnDocumentOpened: @MainActor @Sendable (String) -> Void = onDocumentOpened ?? { _ in
            navigation.focusOpenedDocument()
        }
        self.init(
            model: model,
            selectedSection: $bindableNavigation.selectedSection,
            selectedDocumentTab: $bindableNavigation.selectedDocumentTab,
            libraryController: navigation.libraryController,
            showsMetadataCard: showsMetadataCard,
            showsLibraryHeader: showsLibraryHeader,
            showsLibraryOpenAction: showsLibraryOpenAction,
            referenceDate: referenceDate,
            applyPreferredColorScheme: applyPreferredColorScheme,
            onOpenDocumentPicker: onOpenDocumentPicker,
            onDocumentOpened: resolvedOnDocumentOpened
        )
    }

    private var activeController: ReaderLibraryController? {
        injectedController ?? ownedController
    }

    private func ensureController() -> ReaderLibraryController {
        if let injectedController {
            return injectedController
        }
        if let ownedController {
            return ownedController
        }
        let created = ReaderLibraryController(fileExistenceProbe: fileExistenceProbe)
        ownedController = created
        return created
    }

    public var body: some View {
        let controller = activeController
        let palette = style.palette
        let recentPaths = model.library.recent.map(\.filePath)
        let recentCount = recentPaths.count
        let activeCoverKey = ActiveDocumentCoverSyncKey(document: model.document.activeDocument)
        let modelID = ObjectIdentifier(model)

        VStack(spacing: 0) {
            sectionSwitcher(recentCount: recentCount)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Divider()
                .overlay(palette.border.color.opacity(0.6))

            Group {
                switch selectedSection {
                case .document:
                    ReaderDocumentNavigationView(
                        model: model,
                        selectedTab: $selectedDocumentTab,
                        libraryController: controller,
                        showsMetadataCard: showsMetadataCard,
                        applyPreferredColorScheme: false
                    )

                case .library:
                    ReaderLibrarySidebarView(
                        model: model,
                        controller: controller,
                        fileExistenceProbe: fileExistenceProbe,
                        managesControllerLifecycle: false,
                        showsHeader: showsLibraryHeader,
                        showsOpenAction: showsLibraryOpenAction,
                        referenceDate: referenceDate,
                        applyPreferredColorScheme: false,
                        onOpenDocumentPicker: onOpenDocumentPicker,
                        onDocumentOpened: onDocumentOpened
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 254, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.background.color)
        .applySidebarTheme(style, applyPreferredColorScheme: applyPreferredColorScheme)
        .onChange(of: modelID, initial: true) { _, _ in
            let resolved = ensureController()
            resolved.attach(to: model)
            resolved.syncRecentPaths(
                recentPaths,
                activeDocumentPath: model.document.activeDocument?.path
            )
            resolved.syncActiveDocumentCover(from: model.document.activeDocument)
        }
        .onChange(of: recentPaths, initial: true) { _, newPaths in
            let resolved = ensureController()
            resolved.attach(to: model)
            resolved.syncRecentPaths(
                newPaths,
                activeDocumentPath: model.document.activeDocument?.path
            )
        }
        .onChange(of: activeCoverKey, initial: true) { _, _ in
            let resolved = ensureController()
            resolved.syncActiveDocumentCover(from: model.document.activeDocument)
            resolved.syncRecentPaths(
                model.library.recent.map(\.filePath),
                activeDocumentPath: model.document.activeDocument?.path
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderSidebarAccessibilityID.sidebarRoot)
    }

    private func sectionSwitcher(recentCount: Int) -> some View {
        let palette = style.palette

        return HStack(spacing: 4) {
            ForEach(ReaderSidebarSection.allCases) { section in
                let isSelected = selectedSection == section
                let isFocused = focusedSection == section
                let badgeCount: Int? = (section == .library && recentCount > 0) ? recentCount : nil

                Button {
                    focusedSection = section
                    selectSection(section)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: section.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityHidden(true)

                        Text(section.title)
                            .font(style.typography.uiBadgeFont.weight(isSelected ? .bold : .semibold))
                            .lineLimit(1)

                        if let badgeCount {
                            Text("\(badgeCount)")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(
                                    isSelected ? palette.accentForeground.color : palette.textMuted.color
                                )
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isSelected ? palette.accent.color : palette.surface.color)
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? palette.text.color : palette.textMuted.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? palette.surface.color : .clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isFocused
                                    ? palette.focusRing.color
                                    : (isSelected ? palette.border.color : .clear),
                                lineWidth: isFocused
                                    ? style.metrics.emphasizedBorderWidth
                                    : (isSelected ? style.borderWidth : 0)
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(true)
                .focusEffectDisabled()
                .focused($focusedSection, equals: section)
                .onKeyPress(.leftArrow) {
                    selectAdjacentSection(delta: -1)
                }
                .onKeyPress(.rightArrow) {
                    selectAdjacentSection(delta: 1)
                }
                .onKeyPress(.space) {
                    activateFocusedSection(section)
                }
                .onKeyPress(.return) {
                    activateFocusedSection(section)
                }
                .accessibilityLabel(sectionAccessibilityLabel(for: section, count: badgeCount))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(ReaderSidebarAccessibilityID.sectionButton(section))
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .fill(palette.surfaceAlt.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.metrics.controlCornerRadius, style: .continuous)
                .strokeBorder(palette.border.color, lineWidth: style.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ReaderSidebarAccessibilityID.sectionPicker)
    }

    private func selectSection(_ section: ReaderSidebarSection) {
        guard selectedSection != section else { return }
        if let animation = style.accessibility.transitionAnimation {
            withAnimation(animation) {
                selectedSection = section
            }
        } else {
            selectedSection = section
        }
    }

    private func activateFocusedSection(_ section: ReaderSidebarSection) -> KeyPress.Result {
        focusedSection = section
        selectSection(section)
        return .handled
    }

    private func selectAdjacentSection(delta: Int) -> KeyPress.Result {
        let sections = ReaderSidebarSection.allCases
        let current = focusedSection ?? selectedSection
        guard let index = sections.firstIndex(of: current) else { return .ignored }
        let targetIndex = min(max(index + delta, 0), sections.count - 1)
        let target = sections[targetIndex]
        focusedSection = target
        selectSection(target)
        return .handled
    }

    private func sectionAccessibilityLabel(for section: ReaderSidebarSection, count: Int?) -> String {
        switch section {
        case .document:
            return "Book navigation"
        case .library:
            guard let count, count > 0 else {
                return "Library"
            }
            return "Library, \(count) \(count == 1 ? "document" : "documents")"
        }
    }
}
