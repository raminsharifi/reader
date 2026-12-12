import CoreGraphics
import Foundation
import Observation
import ReaderControlsUI
import ReaderCore
import ReaderDesign
import ReaderState
import SwiftUI

/// `@MainActor` `@Observable` controller binding ``ReadingAppearanceControlsView`` to live
/// ``AppModel`` theme (`Obsidian Dark`, `Light`, `Sepia`) and typography (`11...32` pt, 2 pt steps)
/// preferences.
@MainActor
@Observable
public final class ReaderAppearanceController {
    private enum TaskKey {
        static let theme = "theme"
        static let fontSize = "fontSize"
    }

    internal static var _allocationCountForTesting: Int = 0

    public let appModel: AppModel
    public var showsTypographyControls: Bool

    @ObservationIgnored private let tasks = TransportTaskRegistry()

    public init(
        appModel: AppModel,
        showsTypographyControls: Bool = true
    ) {
        Self._allocationCountForTesting &+= 1
        self.appModel = appModel
        self.showsTypographyControls = showsTypographyControls
    }

    deinit {
        tasks.cancelAll()
    }

    internal var activeTaskCountForTesting: Int {
        tasks.activeTaskCount()
    }

    /// Cancels all in-flight asynchronous appearance preference tasks owned by this controller.
    public func cancelPendingTasks() {
        tasks.cancelAll()
    }

    /// Live immutable appearance snapshot consumed by ``ReadingAppearanceControlsView``.
    public var snapshot: ReadingAppearanceSnapshot {
        ReaderTransportProjection.appearanceSnapshot(
            for: appModel,
            showsTypographyControls: showsTypographyControls
        )
    }

    /// Resolves an explicit non-expanding layout tier for embedding inside shared header bars.
    public func resolvedLayoutTier(
        explicitTier: ControlsLayoutTier?,
        availableWidth: CGFloat?,
        dynamicTypeSize: DynamicTypeSize
    ) -> ControlsLayoutTier {
        if let explicitTier {
            return explicitTier
        }
        return ReaderTransportProjection.resolveAppearanceLayoutTier(
            availableWidth: availableWidth,
            showsTypographyControls: showsTypographyControls,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    /// Builds ``ReadingAppearanceActions`` wiring theme and font-size controls to this controller.
    public func makeActions() -> ReadingAppearanceActions {
        ReadingAppearanceActions(
            onSelectTheme: { [weak self] theme in
                guard let self else { return }
                self.dispatch(forKey: TaskKey.theme) { await $0.selectTheme(theme) }
            },
            onChangeFontSize: { [weak self] size in
                guard let self else { return }
                self.dispatch(forKey: TaskKey.fontSize) { await $0.setFontSize(size) }
            }
        )
    }

    public func selectTheme(_ theme: ReaderTheme) async {
        guard snapshot.canSelectTheme else {
            return
        }
        await appModel.setTheme(theme)
    }

    public func setFontSize(_ size: Int) async {
        guard snapshot.isTypographyEnabled && !snapshot.isLoading else {
            return
        }
        let clamped = ReaderTypography.clampedFontSize(size)
        await appModel.setFontSize(clamped)
    }

    public func increaseFontSize() async {
        guard snapshot.canIncreaseFontSize else {
            return
        }
        let nextSize = ReaderTypography.increasedFontSize(from: appModel.preferences.fontSize)
        await appModel.setFontSize(nextSize)
    }

    public func decreaseFontSize() async {
        guard snapshot.canDecreaseFontSize else {
            return
        }
        let nextSize = ReaderTypography.decreasedFontSize(from: appModel.preferences.fontSize)
        await appModel.setFontSize(nextSize)
    }

    private func dispatch(
        forKey key: String,
        _ operation: @escaping @MainActor (ReaderAppearanceController) async -> Void
    ) {
        let token = tasks.allocateToken()
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer { self?.tasks.clear(forKey: key, ifMatching: token) }
            guard let self else { return }
            await operation(self)
        }
        tasks.set(task, forKey: key, token: token)
    }
}
