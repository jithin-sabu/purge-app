import AppKit
import Combine
import SwiftUI

// The app grid and list behind the uninstaller: the AppKit collection that
// hosts them, and the memo and row state that keep their renders cheap (#457).

/// The sorted app lists, kept between renders. Sorting by name compares every
/// pair with the user's locale, and the view asked for these lists several
/// times on every render, so each store change cost far more than it needed
/// to on a Mac with hundreds of apps (#457). A list is built again only when
/// its key changes.
@MainActor
final class AppListMemo {
    struct Key: Equatable {
        let installedApps: [InstalledApp]
        let savedApps: [InstalledApp]
        let savedTotals: [String: Int64]
        let totals: [String: Int64]
        let groups: [AppSuiteGroup]
        let query: String
        let focus: UninstallerFocus?
        let sort: AppSortOption
        let measuredAll: Bool
    }

    private var appsKey: Key?
    private var apps: [InstalledApp] = []
    private var entriesKey: Key?
    private var entries: [AppListEntry] = []
    private var savedKey: (installed: [InstalledApp], saved: [InstalledApp])?
    private var saved: [InstalledApp] = []

    func filteredApps(for key: Key, make: () -> [InstalledApp]) -> [InstalledApp] {
        if key != appsKey {
            apps = make()
            appsKey = key
        }
        return apps
    }

    func entries(for key: Key, make: () -> [AppListEntry]) -> [AppListEntry] {
        if key != entriesKey {
            entries = make()
            entriesKey = key
        }
        return entries
    }

    func lastScanApps(installed: [InstalledApp], saved: [InstalledApp], make: () -> [InstalledApp]) -> [InstalledApp] {
        if savedKey?.installed != installed || savedKey?.saved != saved {
            self.saved = make()
            savedKey = (installed, saved)
        }
        return self.saved
    }
}

/// What decides the app collection's layout: the order of entries, the
/// groups and their own figures, and what is open. Each app row's own values
/// live in `AppRowValue`, so they are not part of this.
struct AppCollectionKey: Equatable {
    enum Entry: Equatable {
        case app(String)
        case group(String, [String])

        init(_ entry: AppListEntry) {
            switch entry {
            case .app(let app): self = .app(app.id)
            case .group(let group, let apps): self = .group(group.id, apps.map(\.id))
            }
        }
    }

    let entries: [Entry]
    let groups: [String: AppGroupRowValue]
    let sort: AppSortOption
    let openGridGroupID: String?
    let expandedListGroupIDs: Set<String>
    let reduceMotion: Bool
}

/// What a group's tile or row draws.
struct AppGroupRowValue: Equatable {
    let group: AppSuiteGroup
    let apps: [InstalledApp]
    let size: AppRowSize
    let activityLabel: String?
    let selection: SelectAllTriState
    let pickedCount: Int
    let canSelect: Bool
}

/// What one app's tile or row draws.
struct AppRowValue: Equatable {
    let app: InstalledApp
    let size: AppRowSize
    let activityLabel: String?
    let isSelected: Bool
    let isFromLastScan: Bool
}

/// One app row's values. The row observes this alone, so a change to another
/// app, or to anything else in the store, does not redraw it.
@MainActor
final class AppRowState: ObservableObject {
    @Published fileprivate(set) var value: AppRowValue

    init(_ value: AppRowValue) {
        self.value = value
    }
}

/// The row states of the app collection, by app id.
@MainActor
final class AppRowStates {
    private var states: [String: AppRowState] = [:]

    /// How many rows have a state, for tests.
    var count: Int { states.count }

    /// Brings every row up to date, and publishes only for the rows that changed.
    /// `values` holds every live and saved app, not only the ones the search
    /// shows, so an app that is still there keeps its state.
    func apply(_ values: [String: AppRowValue]) {
        for (id, value) in values {
            if let state = states[id] {
                if state.value != value { state.value = value }
            } else {
                states[id] = AppRowState(value)
            }
        }
        // Every id in `values` is in `states` now, so a larger count means
        // some apps have left, as after a rescan without a drive.
        if states.count > values.count {
            states = states.filter { values[$0.key] != nil }
        }
    }

    /// The row's state. `apply` runs before the collection is drawn, so it has
    /// one for every app the collection shows.
    func state(for id: String) -> AppRowState {
        if let state = states[id] { return state }
        let state = AppRowState(AppRowValue(
            app: InstalledApp(name: "", bundleURL: URL(fileURLWithPath: id), bundleID: nil, bundleSizeBytes: 0, isRunning: false),
            size: AppRowSize(bytes: 0, isPending: true, isFromLastScan: false),
            activityLabel: nil,
            isSelected: false,
            isFromLastScan: false
        ))
        states[id] = state
        return state
    }
}

/// An app tile drawn from its row state.
struct AppTileCell: View {
    @ObservedObject var state: AppRowState
    let onHighlight: () -> Void
    let onToggle: () -> Void

    var body: some View {
        let value = state.value
        AppTile(
            app: value.app,
            size: value.size,
            activityLabel: value.activityLabel,
            isSelected: value.isSelected,
            isFromLastScan: value.isFromLastScan,
            onHighlight: onHighlight,
            onToggle: onToggle
        )
    }
}

/// An app list row drawn from its row state.
struct AppListRowCell: View {
    @ObservedObject var state: AppRowState
    let onHighlight: () -> Void
    let onToggle: () -> Void

    var body: some View {
        let value = state.value
        AppListRow(
            app: value.app,
            size: value.size,
            activityLabel: value.activityLabel,
            isSelected: value.isSelected,
            isFromLastScan: value.isFromLastScan,
            onHighlight: onHighlight,
            onToggle: onToggle
        )
    }
}

/// Hosts the app collection in its own `NSHostingView`.
///
/// SwiftUI marks every view under a changed view as possibly changed before it
/// checks any of them. The uninstaller observes the whole store, so any store
/// change walked every row, even with nothing in it changed: about 55 ms with
/// 423 apps on an M4, and seconds on an older Intel Mac (#457). In a hosting
/// view of its own, the collection is rebuilt only when `key` changes, and an
/// app row redraws only when its own value does.
struct AppCollectionHost<Content: View>: NSViewRepresentable {
    let key: AppCollectionKey
    let rowValues: [String: AppRowValue]
    let rowStates: AppRowStates
    let content: () -> Content

    func makeCoordinator() -> AppCollectionCoordinator { AppCollectionCoordinator() }

    func makeNSView(context: Context) -> NSHostingView<AppCollectionRoot> {
        rowStates.apply(rowValues)
        let model = AppCollectionRootModel(root(context))
        context.coordinator.model = model
        let view = NSHostingView(rootView: AppCollectionRoot(model: model))
        // The collection fills the space it is given and never sizes the window.
        view.sizingOptions = []
        remember(context)
        return view
    }

    func updateNSView(_ view: NSHostingView<AppCollectionRoot>, context: Context) {
        // Inside the parent's transaction, so a sort or a group opening
        // animates as it did before. The new root goes through an observed
        // model, not `rootView`: the hosting view redraws later in a pass of
        // its own, which drops the transaction, while an observed change
        // keeps the one it was made in.
        withTransaction(context.transaction) {
            rowStates.apply(rowValues)
            let coordinator = context.coordinator
            guard coordinator.key != key
                || coordinator.locale != context.environment.locale
                || coordinator.layoutDirection != context.environment.layoutDirection
                || coordinator.isEnabled != context.environment.isEnabled
            else { return }
            remember(context)
            coordinator.model?.root = root(context)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<AppCollectionRoot>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    private func remember(_ context: Context) {
        context.coordinator.key = key
        context.coordinator.locale = context.environment.locale
        context.coordinator.layoutDirection = context.environment.layoutDirection
        context.coordinator.isEnabled = context.environment.isEnabled
    }

    /// The parent's environment does not cross into a hosting view, so what
    /// the rows depend on goes across by hand: the language, the text
    /// direction, whether the window is disabled while a clean runs, and the
    /// window's tint from `ContentView`. Light and dark mode need nothing: the
    /// hosting view takes them from the window's appearance.
    private func root(_ context: Context) -> AnyView {
        AnyView(
            content()
                .environment(\.locale, context.environment.locale)
                .environment(\.layoutDirection, context.environment.layoutDirection)
                .environment(\.isEnabled, context.environment.isEnabled)
                .tint(AppColors.textPrimary)
        )
    }
}

/// What `AppCollectionHost` last drew. Outside the generic host: nested in it,
/// the Xcode 26 compiler crashed optimizing its deinit.
final class AppCollectionCoordinator {
    var model: AppCollectionRootModel?
    var key: AppCollectionKey?
    var locale: Locale?
    var layoutDirection: LayoutDirection?
    var isEnabled = true
}

struct AppCollectionRoot: View {
    @ObservedObject var model: AppCollectionRootModel

    var body: some View {
        model.root
    }
}

extension View {
    /// Serves the app rows' right-click menus from one view (#457).
    func appRowMenus(_ center: ScanRowMenuCenter) -> some View {
        environment(\.scanRowMenuCenter, center)
            .coordinateSpace(name: ScanRowMenuCenter.coordinateSpace)
            .overlay(ScanRowMenuCenterLayer(center: center))
    }
}

/// The collection host's root view. It is set once; each new collection
/// arrives through the model.
@MainActor final class AppCollectionRootModel: ObservableObject {
    @Published var root: AnyView

    init(_ root: AnyView) {
        self.root = root
    }
}
