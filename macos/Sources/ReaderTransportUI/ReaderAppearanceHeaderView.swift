import CoreGraphics
import ReaderControlsUI
import ReaderCore
import ReaderState
import SwiftUI

/// Live-bound reading appearance control strip (Obsidian Dark / Light / Sepia theme selector and
/// 11–32 pt typography stepper) safe for embedding inside shared horizontal header or toolbar rows.
///
/// Always resolves an explicit ``ControlsLayoutTier`` and passes ``ControlsLayoutMode/fixed(_:)``
/// to ``ReadingAppearanceControlsView`` with intrinsic horizontal sizing so it never claims
/// `maxWidth: .infinity` or fights sibling flexible `Spacer`s or titles.
public struct ReaderAppearanceHeaderView: View {
    private struct OwnedConfiguration {
        let appModel: AppModel
        let showsTypographyControls: Bool
    }

    private struct OwnedSyncKey: Equatable {
        let appModelID: ObjectIdentifier
        let showsTypographyControls: Bool
    }

    private let externalController: ReaderAppearanceController?
    private let ownedConfig: OwnedConfiguration?
    private let layoutTier: ControlsLayoutTier?
    private let availableWidth: CGFloat?
    private let themeSelectorStyle: ThemeSelectorStyle

    @State private var ownedController: ReaderAppearanceController?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Creates an appearance header strip driven by a shell-owned ``ReaderAppearanceController``.
    ///
    /// - Parameters:
    ///   - controller: Controller projecting and mutating live `AppModel` appearance preferences.
    ///   - layoutTier: Explicit layout tier override. When `nil`, resolved from `availableWidth`
    ///     and Dynamic Type without expanding horizontally.
    ///   - availableWidth: Optional width measured by an enclosing header container used to pick
    ///     `.regular`, `.compact`, or `.narrow` cleanly without competing spacers.
    ///   - themeSelectorStyle: Selector presentation style (`.adaptive` switches between segmented
    ///     pills on `.regular` and a compact menu on `.compact`/`.narrow`).
    public init(
        controller: ReaderAppearanceController,
        layoutTier: ControlsLayoutTier? = nil,
        availableWidth: CGFloat? = nil,
        themeSelectorStyle: ThemeSelectorStyle = .adaptive
    ) {
        self.externalController = controller
        self.ownedConfig = nil
        self.layoutTier = layoutTier
        self.availableWidth = availableWidth
        self.themeSelectorStyle = themeSelectorStyle
        self._ownedController = State(initialValue: nil)
    }

    /// Creates an appearance header strip that lazily owns and synchronizes its
    /// ``ReaderAppearanceController`` across parent view updates without allocating throwaway
    /// controllers inside `View.init`.
    public init(
        appModel: AppModel,
        showsTypographyControls: Bool = true,
        layoutTier: ControlsLayoutTier? = nil,
        availableWidth: CGFloat? = nil,
        themeSelectorStyle: ThemeSelectorStyle = .adaptive
    ) {
        self.externalController = nil
        self.ownedConfig = OwnedConfiguration(
            appModel: appModel,
            showsTypographyControls: showsTypographyControls
        )
        self.layoutTier = layoutTier
        self.availableWidth = availableWidth
        self.themeSelectorStyle = themeSelectorStyle
        self._ownedController = State(initialValue: nil)
    }

    public var body: some View {
        if let externalController {
            let tier = externalController.resolvedLayoutTier(
                explicitTier: layoutTier,
                availableWidth: availableWidth,
                dynamicTypeSize: dynamicTypeSize
            )

            ReadingAppearanceControlsView(
                state: externalController.snapshot,
                actions: externalController.makeActions(),
                layoutMode: .fixed(tier),
                themeSelectorStyle: themeSelectorStyle
            )
            .fixedSize(horizontal: true, vertical: false)
        } else if let config = ownedConfig {
            let matchingOwned = (ownedController?.appModel === config.appModel) ? ownedController : nil
            let snapshot = ReaderTransportProjection.appearanceSnapshot(
                for: config.appModel,
                showsTypographyControls: config.showsTypographyControls
            )
            let tier = layoutTier ?? ReaderTransportProjection.resolveAppearanceLayoutTier(
                availableWidth: availableWidth,
                showsTypographyControls: config.showsTypographyControls,
                dynamicTypeSize: dynamicTypeSize
            )
            let actions = matchingOwned?.makeActions() ?? makeFallbackActions(for: config)
            let syncKey = OwnedSyncKey(
                appModelID: ObjectIdentifier(config.appModel),
                showsTypographyControls: config.showsTypographyControls
            )

            ReadingAppearanceControlsView(
                state: snapshot,
                actions: actions,
                layoutMode: .fixed(tier),
                themeSelectorStyle: themeSelectorStyle
            )
            .fixedSize(horizontal: true, vertical: false)
            .onAppear {
                syncOwnedController(for: config)
            }
            .onChange(of: syncKey) { _, _ in
                syncOwnedController(for: config)
            }
        }
    }

    @discardableResult
    private func ensureOwnedController(for config: OwnedConfiguration) -> ReaderAppearanceController {
        if let owned = ownedController, owned.appModel === config.appModel {
            if owned.showsTypographyControls != config.showsTypographyControls {
                owned.showsTypographyControls = config.showsTypographyControls
            }
            return owned
        }
        ownedController?.cancelPendingTasks()
        let created = ReaderAppearanceController(
            appModel: config.appModel,
            showsTypographyControls: config.showsTypographyControls
        )
        ownedController = created
        return created
    }

    private func syncOwnedController(for config: OwnedConfiguration) {
        _ = ensureOwnedController(for: config)
    }

    private func makeFallbackActions(for config: OwnedConfiguration) -> ReadingAppearanceActions {
        ReadingAppearanceActions(
            onSelectTheme: { theme in
                let controller = ensureOwnedController(for: config)
                controller.makeActions().onSelectTheme(theme)
            },
            onChangeFontSize: { size in
                let controller = ensureOwnedController(for: config)
                controller.makeActions().onChangeFontSize(size)
            }
        )
    }
}
