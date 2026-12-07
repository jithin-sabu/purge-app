import Combine
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ordering for the app grid. Recently used is the last time the user opened
/// the app. There is no install-date sort: macOS keeps no reliable first-install
/// date for drag-installed apps, since updates and restores reset Date Added.
///
/// Default is name: leftover sizes must never reshuffle the list. Size order is
/// offered only after every app's total has been measured, and is not persisted.
enum AppSortOption: String, CaseIterable, Identifiable {
    case largest
    case smallest
    case nameAZ
    case recentlyUsed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .largest: return String(localized: "Size (largest first)")
        case .smallest: return String(localized: "Size (smallest first)")
        case .nameAZ: return String(localized: "Name (A to Z)")
        case .recentlyUsed: return String(localized: "Recently used")
        }
    }

    var shortDisplayName: String {
        switch self {
        case .largest: return String(localized: "Largest")
        case .smallest: return String(localized: "Smallest")
        case .nameAZ: return String(localized: "Name")
        case .recentlyUsed: return String(localized: "Used")
        }
    }

    /// Size order keys on leftover-inclusive totals, which are not known until
    /// the background pass finishes. Name and last used never wait.
    var needsFullMeasurement: Bool {
        switch self {
        case .largest, .smallest: return true
        case .nameAZ, .recentlyUsed: return false
        }
    }

    /// Caption shown while sorting by last used. Name and size return nil.
    func activityLabel(for app: InstalledApp, now: Date) -> String? {
        switch self {
        case .recentlyUsed:
            guard let opened = app.lastOpened else { return String(localized: "Not opened") }
            return String(localized: "Opened \(Self.lowercasedLead(relativeDateText(for: opened, referenceDate: now)))")
        case .largest, .smallest, .nameAZ:
            return nil
        }
    }

    private static func lowercasedLead(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// `bytes` is the figure each tile shows, so the size sorts order by what
    /// the user sees: the bundle plus its leftovers once they are measured.
    func sorted(_ apps: [InstalledApp], bytes: (InstalledApp) -> Int64) -> [InstalledApp] {
        switch self {
        case .largest: return apps.sorted { bytes($0) > bytes($1) }
        case .smallest: return apps.sorted { bytes($0) < bytes($1) }
        case .nameAZ: return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .recentlyUsed: return apps.sorted(by: Self.newerUse)
        }
    }

    /// Most recently opened first. Apps with no open date come after every dated
    /// app, then by name, so the list stays ordered when Spotlight has no day.
    private static func newerUse(_ lhs: InstalledApp, _ rhs: InstalledApp) -> Bool {
        switch (lhs.lastOpened, rhs.lastOpened) {
        case let (left?, right?) where left != right:
            return left > right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

private enum UninstallAppViewMode: String, CaseIterable, Identifiable {
    case list
    case grid

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: return String(localized: "List")
        case .grid: return String(localized: "Grid")
        }
    }

    var symbolName: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        }
    }
}

/// The Uninstall tab: a list or grid of installed apps, multi-selectable. Ticking apps
/// and pressing Uninstall Selected gathers each app's leftovers and opens a
/// review sheet before anything moves to the Trash.
struct UninstallView: View {
    @EnvironmentObject private var store: PurgeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appSearchQuery = ""
    /// The app Uninstall an App filled the search box for. While the box still
    /// holds that text, only that installation shows, since a name can match
    /// apps that are not ticked ("Xcode" and "Xcode-beta", or two copies of one
    /// app). Editing or clearing the search drops it.
    @State private var focusedSearch: UninstallerFocus?
    /// Session-only: leaving this tab rebuilds the view, and a launch starts
    /// fresh, so size sort never survives a trip away from Uninstall.
    @State private var selectedSort = AppSortOption.nameAZ
    /// Grid is the first-run default; after that, honor the user's preferred
    /// density across tab changes and launches.
    @AppStorage("view.uninstaller.mode") private var viewMode = UninstallAppViewMode.grid
    @AppStorage("sort.leftovers") private var leftoversSortRaw = SortOption.sizeDesc.rawValue
    /// Why a folder picked from the hint under the list could not be added (#99).
    @State private var appFolderMessage: String?

    /// The keyboard highlight and keys (#96), one per section. Held as plain
    /// references so this view never observes a highlight; only the rows do.
    @State private var appsKeyboard = ScanListKeyboardController()
    /// The one view that shows the app rows' right-click menus (#457).
    @State private var appRowMenus = ScanRowMenuCenter()
    /// The sorted lists, kept between renders (#457). Not observed state.
    @State private var appListMemo = AppListMemo()
    /// Each app row's own state, so a tick or a new size redraws that row only (#457).
    @State private var appRowStates = AppRowStates()
    @State private var leftoversKeyboard = ScanListKeyboardController()

    /// A tile or row the keyboard can stand on: an app, or a vendor's group.
    enum AppRowKey: Hashable {
        case app(String)
        case group(String)
    }
    /// The vendor group whose tray is open in the grid (#155), and the groups
    /// opened in the list. Kept on the store for the session, so a group stays
    /// open across a trip to another tab.
    private var openGridGroupID: String? { store.openGridAppGroupID }
    private var expandedListGroupIDs: Set<String> { store.expandedListAppGroupIDs }

    /// The active view lives on the store so the tab header can swap its action
    /// button to match; this view reads and writes it through `store`.
    private var section: UninstallSection { store.uninstallSection }

    /// Where the switcher's thumb sits. It follows `section` on its own spring,
    /// so the thumb glides while the page below only crossfades: animating the
    /// page's layout along with it made the switch feel heavy.
    @State private var thumbSection: UninstallSection?
    private var shownThumb: UninstallSection { thumbSection ?? section }

    private static let thumbSpring = Animation.spring(response: 0.34, dampingFraction: 0.86)
    private static let sectionFade = Animation.easeOut(duration: 0.18)

    /// The Leftovers segment appears once a scan has found something, so the tab
    /// looks exactly as before for the common case of no orphans. It also stays up
    /// while the Overview's Leftovers row has opened it ahead of the scan.
    private var showsSectionTabs: Bool {
        showsLeftoversSegment || showsCommandLineToolsSegment
    }

    private var showsLeftoversSegment: Bool {
        !store.orphanLeftovers.isEmpty
            || !store.lastScanRows.orphanLeftovers.isEmpty
            || (section == .leftovers && store.isLeftoversScanPending)
    }

    /// The Command-line tools segment appears once its scan finds a tool (#225).
    private var showsCommandLineToolsSegment: Bool {
        !store.commandLineTools.isEmpty
            || (section == .commandLineTools && store.isCommandLineToolsScanPending)
    }

    private var currentSort: AppSortOption {
        if selectedSort.needsFullMeasurement, !store.hasMeasuredAllRemovableTotals {
            return .nameAZ
        }
        return selectedSort
    }

    /// Soft, near-critically damped spring so tiles glide to their new slots
    /// without a hard snap or an under-damped overshoot.
    private let tileReorderAnimation: Animation = .spring(response: 0.38, dampingFraction: 0.92)

    /// Shared geometry for sort reorders so the same app slides to its new slot
    /// instead of fading out in one place and in from another.
    @Namespace private var listReorderNamespace
    @Namespace private var sectionTabNamespace
    @Namespace private var gridReorderNamespace

    var body: some View {
        VStack(spacing: AppStyle.Spacing.xSmall) {
            if showsSectionTabs || !isAwaitingFirstAppsScan {
                controls
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppColors.surfaceBase)
        .task {
            store.requestScanIfNeeded(.apps, .leftovers, .commandLineTools)
        }
        .onAppear(perform: applyUninstallerFocus)
        .onAppear { thumbSection = store.uninstallSection }
        .alert(
            AppFolderAdding.refusalTitle,
            isPresented: Binding(
                get: { appFolderMessage != nil },
                set: { if !$0 { appFolderMessage = nil } }
            )
        ) {
            Button("OK") { appFolderMessage = nil }
        } message: {
            Text(appFolderMessage ?? "")
        }
        .onChange(of: store.uninstallerFocus) { _ in applyUninstallerFocus() }
        .onChange(of: appSearchQuery) { query in
            if let focusedSearch, query != focusedSearch.name { self.focusedSearch = nil }
        }
        // The Leftovers segment can vanish (all removed, or a rescan finds none)
        // while it is the active view; fall back to the apps so the tab never
        // shows a segment that is no longer there.
        .onChange(of: showsLeftoversSegment) { shows in
            if !shows, section == .leftovers { store.uninstallSection = .installedApps }
        }
        .onChange(of: showsCommandLineToolsSegment) { shows in
            if !shows, section == .commandLineTools { store.uninstallSection = .installedApps }
        }
        .onChange(of: store.uninstallSection) { newSection in
            if reduceMotion {
                thumbSection = newSection
            } else {
                withAnimation(Self.thumbSpring) { thumbSection = newSection }
            }
        }
        .onChange(of: store.hasMeasuredAllRemovableTotals) { measured in
            if !measured, selectedSort.needsFullMeasurement {
                selectedSort = .nameAZ
            }
        }
    }

    private var content: some View {
        Group {
            switch section {
            case .installedApps:
                appsContent
                    .scanListKeyboard(appsKeyboard, rows: appKeyboardRows, actions: appKeyboardActions, isBlocked: isKeyboardBlocked)
            case .leftovers:
                leftoversScroll
                    .scanListKeyboard(
                        leftoversKeyboard,
                        rows: orphanSections.flatMap(\.items).map { [$0.id] },
                        actions: leftoverKeyboardActions,
                        isBlocked: isKeyboardBlocked
                    )
            case .commandLineTools:
                if store.commandLineTools.isEmpty {
                    if store.isCommandLineToolsScanPending { leftoversSkeleton } else { Color.clear }
                } else {
                    CommandLineToolsSection()
                }
            }
        }
        .id(section)
        .transition(.opacity.animation(reduceMotion ? nil : Self.sectionFade))
    }

    private var isKeyboardBlocked: () -> Bool {
        { [store] in store.isShowingReviewOrCleaning || store.isAnotherSheetOpen }
    }

    // MARK: Keyboard (#96)

    /// The apps the keys walk, as drawn. In the list, one per row, with an open
    /// group's apps under it. In the grid, the rows of four, with the open
    /// group's tray rows under the row that holds the group.
    private var appKeyboardRows: [[AppRowKey]] {
        let key: (AppListEntry) -> AppRowKey = { entry in
            switch entry {
            case .app(let app): return .app(app.id)
            case .group(let group, _): return .group(group.id)
            }
        }
        var rows: [[AppRowKey]] = []
        switch viewMode {
        case .list:
            for entry in filteredEntries {
                rows.append([key(entry)])
                if case .group(let group, let apps) = entry, expandedListGroupIDs.contains(group.id) {
                    rows += apps.map { [.app($0.id)] }
                }
            }
        case .grid:
            for row in gridRows {
                rows.append(row.entries.map(key))
                for entry in row.entries {
                    guard case .group(let group, let apps) = entry, group.id == openGridGroupID else { continue }
                    rows += stride(from: 0, to: apps.count, by: 4).map {
                        apps[$0..<min($0 + 4, apps.count)].map { .app($0.id) }
                    }
                }
            }
        }
        return rows
    }

    /// What the keys do to an app or a group. ⌘⌫ opens the uninstall review
    /// for one app; a group, and an app Homebrew installed (whose review
    /// defaults to Homebrew's permanent uninstall), beep instead.
    private var appKeyboardActions: ScanListKeyActions<AppRowKey> {
        let store = store
        let entries = filteredEntries
        let saved = lastScanApps
        var groups: [String: (group: AppSuiteGroup, apps: [InstalledApp])] = [:]
        var parentOf: [String: String] = [:]
        for entry in entries {
            guard case .group(let group, let apps) = entry else { continue }
            groups[group.id] = (group, apps)
            for app in apps { parentOf[app.id] = group.id }
        }
        let app: (String) -> InstalledApp? = { id in
            store.installedApps.first { $0.id == id } ?? saved.first { $0.id == id }
        }
        let location: (AppRowKey) -> URL? = { key in
            switch key {
            case .app(let id): return app(id)?.bundleURL
            case .group(let id): return groups[id]?.group.folderURL
            }
        }
        let isGrid = viewMode == .grid
        let openGroup: (String) -> Bool = { id in
            guard groups[id] != nil else { return false }
            if isGrid {
                guard openGridGroupID != id else { return false }
                toggleGridGroup(id)
            } else {
                guard !expandedListGroupIDs.contains(id) else { return false }
                toggleListGroup(id)
            }
            return true
        }
        let closeGroup: (String) -> Bool = { id in
            if isGrid {
                guard openGridGroupID == id else { return false }
                toggleGridGroup(id)
            } else {
                guard expandedListGroupIDs.contains(id) else { return false }
                toggleListGroup(id)
            }
            return true
        }
        return ScanListKeyActions(
            toggle: { key in
                switch key {
                case .app(let id):
                    guard store.installedApps.contains(where: { $0.id == id }) else { return false }
                    store.toggleAppSelected(id: id)
                case .group(let id):
                    guard let apps = groups[id]?.apps, !liveIDs(apps).isEmpty else { return false }
                    toggleGroupSelection(apps)
                }
                return true
            },
            trash: { key in
                guard case .app(let id) = key else { return false }
                return store.requestUninstall(appID: id) != nil
            },
            previewURL: location,
            copyURLs: { key in location(key).map { [$0] } ?? [] },
            // A saved app from the last scan counts: a search that hides one
            // clears the highlight rather than handing it to another app.
            stillExists: { key in
                switch key {
                case .app(let id): return app(id) != nil
                case .group(let id): return store.appSuiteGroups.contains { $0.id == id }
                }
            },
            parent: { key in
                guard case .app(let id) = key, let group = parentOf[id] else { return nil }
                return .group(group)
            },
            expand: { key in
                guard !isGrid, case .group(let id) = key else { return false }
                return openGroup(id)
            },
            collapse: { key in
                guard !isGrid, case .group(let id) = key else { return false }
                return closeGroup(id)
            },
            openGroup: { key in
                guard case .group(let id) = key else { return false }
                return openGroup(id)
            },
            closeGroup: { key in
                switch key {
                case .group(let id): return closeGroup(id)
                case .app(let id): return parentOf[id].map(closeGroup) ?? false
                }
            },
            arrowsStepSideways: isGrid
        )
    }

    /// Leftovers: ⌘⌫ opens the leftover review for one row. A saved row from
    /// the last scan can be previewed and copied, nothing more.
    private var leftoverKeyboardActions: ScanListKeyActions<String> {
        let store = store
        let saved = lastScanLeftovers
        let item: (String) -> UninstallItem? = { id in
            store.orphanLeftovers.first { $0.id == id } ?? saved.first { $0.id == id }
        }
        return ScanListKeyActions(
            toggle: { id in
                guard store.orphanLeftovers.contains(where: { $0.id == id }) else { return false }
                store.toggleOrphanSelected(id: id)
                return true
            },
            trash: { id in store.requestOrphanCleanup(forLeftoverID: id) },
            previewURL: { id in item(id)?.path },
            copyURLs: { id in item(id).map { [$0.path] } ?? [] },
            stillExists: { id in item(id) != nil }
        )
    }

    private var leftoversSort: SortOption {
        SortOption(rawValue: leftoversSortRaw) ?? .sizeDesc
    }

    /// Leftovers from the last scan (#283) this scan has not found again yet.
    private var lastScanLeftovers: [UninstallItem] {
        let saved = store.lastScanRows.orphanLeftovers
        guard !saved.isEmpty else { return [] }
        let live = Set(store.orphanLeftovers.map(\.path.path))
        return saved.filter { !live.contains($0.path.path) }
    }

    private var sortedOrphans: [UninstallItem] {
        let items = store.orphanLeftovers + lastScanLeftovers
        switch leftoversSort {
        case .sizeDesc: return items.sorted { $0.sizeBytes > $1.sizeBytes }
        case .sizeAsc: return items.sorted { $0.sizeBytes < $1.sizeBytes }
        case .dateNewest: return items.sorted { $0.lastModified > $1.lastModified }
        case .dateOldest: return items.sorted { $0.lastModified < $1.lastModified }
        case .nameAZ:
            return items.sorted {
                $0.safetyInfo.headline.localizedCaseInsensitiveCompare($1.safetyInfo.headline) == .orderedAscending
            }
        }
    }

    /// The leftovers segment: a pinned Select All + sort row (matching the App
    /// Caches / Dev Tools chrome), then the rows in their own scroll below.
    @ViewBuilder
    private var leftoversScroll: some View {
        let savedPaths = Set(lastScanLeftovers.map(\.path.path))
        if store.orphanLeftovers.isEmpty && savedPaths.isEmpty {
            if store.isLeftoversScanPending {
                leftoversSkeleton
            } else {
                // Only reachable in the brief window between the last item being
                // removed, or a scan finding none, and the fall back to Installed Apps.
                Color.clear
            }
        } else {
            VStack(spacing: 0) {
                leftoversToolbar
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                        ForEach(Array(orphanSections.enumerated()), id: \.element.reason) { index, section in
                            UninstallSectionHeader(title: section.reason.leftoverSectionTitle)
                                .padding(.top, index == 0 ? 0 : AppStyle.Spacing.small)
                            ForEach(section.items) { item in
                                let itemID = item.id
                                Group {
                                    if savedPaths.contains(item.path.path) {
                                        UninstallItemRow(
                                            item: item,
                                            isSelected: .constant(false),
                                            showsShortLocation: true,
                                            isFromLastScan: true,
                                            onHighlight: { [leftoversKeyboard] in leftoversKeyboard.highlight(itemID) }
                                        )
                                    } else {
                                        UninstallItemRow(
                                            item: item,
                                            isSelected: Binding(
                                                get: { store.orphanSelectedIDs.contains(itemID) },
                                                set: { _ in store.toggleOrphanSelected(id: itemID) }
                                            ),
                                            togglesOnRowTap: true,
                                            showsShortLocation: true,
                                            onHighlight: { [leftoversKeyboard] in leftoversKeyboard.highlight(itemID) }
                                        )
                                    }
                                }
                                .scanListRow(itemID, in: leftoversKeyboard)
                            }
                        }
                    }
                    .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                    .padding(.top, AppStyle.Spacing.xxxSmall)
                    .padding(.bottom, AppStyle.Spacing.large)
                }
                .scrollContentBackground(.hidden)
                .background(AppColors.surfaceBase)
            }
        }
    }

    /// One section per match reason, strongest first, each in the chosen sort.
    private var orphanSections: [(reason: MatchReason, items: [UninstallItem])] {
        let items = sortedOrphans
        let reasons = Set(items.map(\.matchReason)).sorted { $0.leftoverSectionRank < $1.leftoverSectionRank }
        return reasons.map { reason in (reason, items.filter { $0.matchReason == reason }) }
    }

    private var leftoversSelectAllState: SelectAllTriState {
        let items = store.orphanLeftovers
        guard !items.isEmpty else { return .none }
        let selected = items.filter { store.orphanSelectedIDs.contains($0.id) }.count
        if selected == 0 { return .none }
        if selected == items.count { return .all }
        return .mixed
    }

    private var leftoversToolbar: some View {
        HStack(alignment: .bottom) {
            TriStateCheckbox(title: String(localized: "Select All"), state: leftoversSelectAllState) {
                let ids = store.orphanLeftovers.map(\.id)
                store.setAllOrphansSelected(leftoversSelectAllState != .all, ids: ids)
            }
            .fixedSize()
            // Nothing to tick while the list holds only the last scan's rows (#283).
            .disabled(store.orphanLeftovers.isEmpty)
            Spacer()
            AppSortMenu(selection: Binding(
                get: { leftoversSort },
                set: { leftoversSortRaw = $0.rawValue }
            ))
        }
        .scanTabSelectAllRowLayout()
    }

    /// Uninstall an App from Spotlight or Shortcuts: show just that app, already
    /// ticked by the store. Clearing the search shows every app again.
    private func applyUninstallerFocus() {
        guard let focus = store.uninstallerFocus else { return }
        focusedSearch = focus
        appSearchQuery = focus.name
        store.uninstallerFocus = nil
    }

    private var filteredApps: [InstalledApp] {
        appListMemo.filteredApps(for: appListKey) {
            sortedApps(Self.matchingApps(
                store.installedApps + lastScanApps,
                query: appSearchQuery,
                focus: focusedSearch,
                groups: store.appSuiteGroups
            ))
        }
    }

    /// Everything the sorted lists below are built from, so they are built once
    /// per change instead of several times on every render (#457).
    private var appListKey: AppListMemo.Key {
        AppListMemo.Key(
            installedApps: store.installedApps,
            savedApps: store.lastScanRows.installedApps,
            savedTotals: store.lastScanRows.removableBytesByAppPath,
            totals: store.removableBytesByAppID,
            groups: store.appSuiteGroups,
            query: appSearchQuery,
            focus: focusedSearch,
            sort: selectedSort,
            measuredAll: store.hasMeasuredAllRemovableTotals
        )
    }

    /// While the search has text, matching apps show on their own, as before #155.
    private var isSearching: Bool {
        focusedSearch != nil || !appSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// What the grid and list show: a vendor's apps folded into one group entry
    /// (#155), each app still on its own while searching.
    private var filteredEntries: [AppListEntry] {
        if isSearching { return filteredApps.map { .app($0) } }
        return appListMemo.entries(for: appListKey) {
            sortedEntries(store.appListEntries(store.installedApps + lastScanApps))
        }
    }

    /// Groups sort with the apps: by folder name, by the members' total size,
    /// or by the newest open among them. Members follow the same order inside.
    private func sortedEntries(_ entries: [AppListEntry]) -> [AppListEntry] {
        let inner: [AppListEntry] = entries.map { entry in
            if case .group(let group, let apps) = entry { return .group(group, sortedApps(apps)) }
            return entry
        }
        let savedPaths = Set(lastScanApps.map(\.bundleURL.path))
        // Each entry's total once, not twice per comparison. The bytes don't
        // depend on `measuredAll`, which only sets the pending flag.
        var totals: [String: Int64] = [:]
        for entry in inner {
            totals[entry.id] = displayedSize(for: entry.apps, savedPaths: savedPaths, measuredAll: true).bytes
        }
        func bytes(_ entry: AppListEntry) -> Int64 { totals[entry.id] ?? 0 }
        func newest(_ entry: AppListEntry) -> Date? { entry.apps.compactMap(\.lastOpened).max() }
        func byName(_ lhs: AppListEntry, _ rhs: AppListEntry) -> Bool {
            lhs.sortName.localizedCaseInsensitiveCompare(rhs.sortName) == .orderedAscending
        }
        switch currentSort {
        case .largest where store.hasMeasuredAllRemovableTotals:
            return inner.sorted { bytes($0) > bytes($1) }
        case .smallest where store.hasMeasuredAllRemovableTotals:
            return inner.sorted { bytes($0) < bytes($1) }
        case .largest, .smallest, .nameAZ:
            return inner.sorted(by: byName)
        case .recentlyUsed:
            return inner.sorted { lhs, rhs in
                switch (newest(lhs), newest(rhs)) {
                case let (left?, right?) where left != right: return left > right
                case (.some, .none): return true
                case (.none, .some): return false
                default: return byName(lhs, rhs)
                }
            }
        }
    }

    /// A group's size: the sum its members show, pending while any is.
    /// `measuredAll` is `store.hasMeasuredAllRemovableTotals` when the caller
    /// has it already.
    private func displayedSize(for apps: [InstalledApp], savedPaths: Set<String>, measuredAll: Bool? = nil) -> AppRowSize {
        let measuredAll = measuredAll ?? store.hasMeasuredAllRemovableTotals
        let sizes = apps.map {
            displayedSize(for: $0, isFromLastScan: savedPaths.contains($0.bundleURL.path), measuredAll: measuredAll)
        }
        return AppRowSize(
            bytes: sizes.reduce(Int64(0)) { $0 + $1.bytes },
            isPending: sizes.contains(where: \.isPending),
            isFromLastScan: sizes.contains(where: \.isFromLastScan)
        )
    }

    /// The caption a group shows while sorting by last used: its newest open.
    private func activityLabel(for apps: [InstalledApp]) -> String? {
        guard let newest = apps.max(by: { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }) else {
            return nil
        }
        return activityLabel(for: newest)
    }

    private func groupSelection(_ apps: [InstalledApp]) -> SelectAllTriState {
        let live = liveIDs(apps)
        return live.isEmpty ? .none : AppGroupSelection.state(appIDs: live, selected: store.selectedAppIDs)
    }

    /// The members that can be ticked: not the last scan's saved rows (#283).
    private func liveIDs(_ apps: [InstalledApp]) -> [String] {
        let saved = Set(lastScanApps.map(\.id))
        return apps.map(\.id).filter { !saved.contains($0) }
    }

    private func toggleGroupSelection(_ apps: [InstalledApp]) {
        store.setAppsSelected(liveIDs(apps), groupSelection(apps) != .all)
    }

    private func uninstaller(of group: AppSuiteGroup, in apps: [InstalledApp]) -> InstalledApp? {
        guard let id = group.uninstallerID else { return nil }
        return apps.first { $0.id == id }
    }

    private func toggleGridGroup(_ id: String) {
        let change = { store.openGridAppGroupID = store.openGridAppGroupID == id ? nil : id }
        if reduceMotion { change() } else { withAnimation(Self.groupExpandAnimation, change) }
    }

    private func toggleListGroup(_ id: String) {
        let change = {
            if store.expandedListAppGroupIDs.contains(id) {
                store.expandedListAppGroupIDs.remove(id)
            } else {
                store.expandedListAppGroupIDs.insert(id)
            }
        }
        if reduceMotion { change() } else { withAnimation(Self.groupExpandAnimation, change) }
    }

    /// The Dev Tools project card's spring, so groups open the same way.
    private static let groupExpandAnimation = Animation.spring(response: 0.28, dampingFraction: 0.86, blendDuration: 0.08)

    /// Apps from the last scan (#283) this scan has not listed yet, by bundle path.
    private var lastScanApps: [InstalledApp] {
        let saved = store.lastScanRows.installedApps
        guard !saved.isEmpty else { return [] }
        return appListMemo.lastScanApps(installed: store.installedApps, saved: saved) {
            let live = Set(store.installedApps.map(\.bundleURL.path))
            return saved.filter { !live.contains($0.bundleURL.path) }
        }
    }

    /// The size an app's row shows. A saved app shows its total from the last scan,
    /// and so does a live app until this session has measured it, dimmed in both
    /// cases, so the figure doesn't blank out and come back.
    private func displayedSize(for app: InstalledApp, isFromLastScan: Bool) -> AppRowSize {
        displayedSize(for: app, isFromLastScan: isFromLastScan, measuredAll: store.hasMeasuredAllRemovableTotals)
    }

    /// `measuredAll` is `store.hasMeasuredAllRemovableTotals`, worked out once
    /// by callers that size every app.
    private func displayedSize(for app: InstalledApp, isFromLastScan: Bool, measuredAll: Bool) -> AppRowSize {
        let saved = store.lastScanRows.removableBytesByAppPath[app.bundleURL.path]
        if isFromLastScan {
            return AppRowSize(bytes: saved ?? app.bundleSizeBytes, isPending: false, isFromLastScan: true)
        }
        if let saved, store.removableBytesByAppID[app.id] == nil {
            return AppRowSize(bytes: saved, isPending: false, isFromLastScan: true)
        }
        let bytes = store.removableBytes(for: app)
        return AppRowSize(bytes: bytes, isPending: bytes == 0 && !measuredAll, isFromLastScan: false)
    }

    /// Whether the search is someone looking for Purge itself: two letters or
    /// more of its name. Purge never lists itself (#330).
    nonisolated static func searchesForPurge(_ query: String) -> Bool {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return typed.count >= 2 && "purge".hasPrefix(typed)
    }

    /// The apps the search shows: the focused installation alone while the box
    /// still holds the text Uninstall an App filled in, otherwise every app whose
    /// name or bundle id contains the query.
    /// A query that names a vendor group's folder lists every app in it (#155).
    static func matchingApps(
        _ apps: [InstalledApp],
        query: String,
        focus: UninstallerFocus?,
        groups: [AppSuiteGroup] = []
    ) -> [InstalledApp] {
        if let focus, query == focus.name {
            return apps.filter { $0.id == focus.appID }
        }
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return apps }
        let inMatchingGroup = Set(groups.filter { $0.name.lowercased().contains(query) }.flatMap(\.appIDs))
        return apps.filter {
            $0.name.lowercased().contains(query)
                || ($0.bundleID?.lowercased().contains(query) ?? false)
                || inMatchingGroup.contains($0.id)
        }
    }

    /// Size sorts key on the total shown on each tile (bundle + all leftovers),
    /// including the saved total an app from the last scan shows. `currentSort`
    /// holds them back as Name until every app is measured, or the grid would
    /// reshuffle tile by tile as the background pass lands.
    private func sortedApps(_ apps: [InstalledApp]) -> [InstalledApp] {
        let savedPaths = Set(lastScanApps.map(\.bundleURL.path))
        // Each app's total once, not twice per comparison. The bytes don't
        // depend on `measuredAll`, which only sets the pending flag.
        var totals: [String: Int64] = [:]
        for app in apps {
            totals[app.id] = displayedSize(for: app, isFromLastScan: savedPaths.contains(app.bundleURL.path), measuredAll: true).bytes
        }
        return currentSort.sorted(apps) { app in totals[app.id] ?? 0 }
    }

    /// Relative date for the active date sort. Last-used sorts say "Not opened"
    /// when macOS has no open date, so that app still has a caption for its place
    /// in the list. Name and size sorts leave this nil.
    private func activityLabel(for app: InstalledApp) -> String? {
        currentSort.activityLabel(for: app, now: Date())
    }

    // MARK: Controls

    // No Select All here on purpose: selecting every installed app for removal is
    // not something anyone means to do, and offering it invites an accident.

    private var controls: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            if showsSectionTabs {
                sectionTabs
            }

            // Sort, search and view mode apply to installed apps only. The
            // other sections bring their own Select All row. They wait for the
            // apps list; the section tabs stay so the other lists stay reachable.
            if section == .installedApps, !isAwaitingFirstAppsScan {
                HStack(spacing: AppStyle.Spacing.small) {
                    sortMenu
                    Spacer(minLength: AppStyle.Spacing.xSmall)
                    CapsuleSearchField(
                        query: $appSearchQuery,
                        prompt: "Search apps",
                        accessibilityLabel: "Search apps by name",
                        width: 180
                    )
                    viewModePicker
                }
                .transition(.opacity.animation(reduceMotion ? nil : Self.sectionFade))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppDetailPageLayout.horizontalInset)
    }

    private var sortMenu: some View {
        AppDropdown(
            options: AppSortOption.allCases,
            selection: currentSort,
            optionLabel: { $0.displayName },
            isOptionEnabled: { option in
                !option.needsFullMeasurement || store.hasMeasuredAllRemovableTotals
            },
            onSelect: { option in
                guard option != selectedSort else { return }
                if reduceMotion {
                    selectedSort = option
                } else {
                    withAnimation(tileReorderAnimation) { selectedSort = option }
                }
            }
        ) {
            FilterChip(
                style: .dropdown,
                label: currentSort.shortDisplayName,
                leadingSystemImage: "arrow.up.arrow.down"
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Sort apps")
        .accessibilityValue(currentSort.displayName)
    }

    /// Installed Apps, Leftovers and Command-Line Tools as one segmented pill on
    /// its own row, so the switcher never competes with sort and search for
    /// width. Shown once a second section has something.
    private var sectionTabs: some View {
        HStack(spacing: AppStyle.Spacing.xxxSmall) {
            sectionTab(.installedApps, count: store.installedApps.isEmpty ? nil : store.installedApps.count)
            if showsLeftoversSegment {
                // Counts the last scan's rows too, as the list under it shows them (#283).
                sectionTab(.leftovers, count: store.orphanLeftovers.count + lastScanLeftovers.count)
            }
            if showsCommandLineToolsSegment {
                sectionTab(
                    .commandLineTools,
                    count: store.commandLineTools.standalone.count + store.commandLineTools.managed.count
                )
            }
        }
        .padding(AppStyle.Spacing.xxSmall)
        .background(Capsule(style: .continuous).fill(AppColors.surfaceCard))
        .overlay(Capsule(style: .continuous).strokeBorder(AppColors.borderSubtle, lineWidth: 1))
        .fixedSize()
    }

    private func sectionTabLabel(_ target: UninstallSection, count: Int?, isOn: Bool) -> some View {
        HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
            Image(systemName: target.symbolName)
                // Badged symbols report a taller ideal size; clip so every
                // segment shares one height, as `FilterChip` does.
                .font(AppStyle.Typography.callout.weight(.medium))
                .frame(width: 14, height: 14)
                .clipped()
                .accessibilityHidden(true)
            // One weight for every segment: a bolder selected label would push
            // its name and count sideways each time the selection moves.
            Text(target.label)
                .font(AppStyle.Typography.body.weight(.medium))
            if let count {
                Text("\(count)")
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(isOn ? AppColors.textSecondary : AppColors.textTertiary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }
        }
    }

    private func sectionTab(_ target: UninstallSection, count: Int?) -> some View {
        let isOn = shownThumb == target
        return Button {
            store.uninstallSection = target
        } label: {
            sectionTabLabel(target, count: count, isOn: isOn)
            .foregroundStyle(isOn ? AppColors.textPrimary : AppColors.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, AppStyle.Spacing.small)
            .padding(.vertical, AppStyle.Spacing.xxSmallPlus)
            .background {
                if isOn {
                    Capsule(style: .continuous)
                        .fill(AppColors.fillSecondaryPressed)
                        .overlay(Capsule(style: .continuous).strokeBorder(AppColors.borderStrong, lineWidth: 1))
                        .matchedGeometryEffect(id: "sectionTabThumb", in: sectionTabNamespace)
                }
            }
            .fixedSize()
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count.map { String(localized: "\(target.label), \($0) items") } ?? target.label)
        .accessibilityAddTraits(section == target ? .isSelected : [])
    }

    private var viewModePicker: some View {
        UninstallViewModeSwitcher(selection: $viewMode)
    }

    // MARK: App collection

    private var isLoadingApps: Bool {
        store.isScanningInstalledApps && store.installedApps.isEmpty && store.lastScanRows.installedApps.isEmpty
    }

    /// The apps list has not been found yet this session. Sort, search and view
    /// mode have nothing to act on, so they wait; the section tabs stay, since
    /// Leftovers and Command-line tools may already have results.
    private var isAwaitingFirstAppsScan: Bool {
        section == .installedApps && store.installedApps.isEmpty && store.lastScanRows.installedApps.isEmpty
            && !store.hasCompletedInstalledAppsScan
    }

    @ViewBuilder
    private var appsContent: some View {
        if store.installedApps.isEmpty && lastScanApps.isEmpty && !store.isScanningInstalledApps {
            if store.hasCompletedInstalledAppsScan {
                emptyState(
                    symbol: "app.badge",
                    title: String(localized: "No apps found"),
                    detail: String(localized: "Purge looks in Applications, your home Applications folder, the Applications folder on each drive, and folders you add in Settings.")
                )
            } else {
                ScanStatusPlaceholder(
                    status: store.scanWaitStatus(for: .apps, isScanning: false),
                    copy: .apps
                )
            }
        } else {
            // Crossfade the status into the real collection instead of swapping view
            // trees, so the load resolves smoothly rather than popping in.
            ScanContentCrossfade(isLoading: isLoadingApps, contentAlignment: .top) {
                ScanStatusPlaceholder(status: .scanning, copy: .apps)
            } loaded: {
                loadedApps
            }
        }
    }

    @ViewBuilder
    private var loadedApps: some View {
        if store.installedApps.isEmpty && lastScanApps.isEmpty {
            // Held behind the skeleton while the first scan runs; nothing to show.
            Color.clear
        } else if filteredApps.isEmpty, Self.searchesForPurge(appSearchQuery) {
            // Purge never lists itself, so someone looking for it here gets the
            // way out instead (#330).
            emptyState(
                symbol: "trash",
                title: String(localized: "Purge isn\u{2019}t listed here"),
                detail: nil,
                action: (String(localized: "Uninstall Purge\u{2026}"), { store.presentSelfUninstall() }),
                actionSymbol: nil
            )
        } else if filteredApps.isEmpty {
            // The moment someone looks for an app Purge does not list, so the
            // one place outside Settings that offers to add a folder (#99).
            emptyState(
                symbol: "magnifyingglass",
                title: String(localized: "No app matches \u{201C}\(appSearchQuery)\u{201D}"),
                detail: String(localized: "If it\u{2019}s on a drive or in another folder, add that folder and Purge lists it."),
                action: (String(localized: "Add folder\u{2026}"), addAppFolder)
            )
        } else {
            // The collection has its own hosting view, so a change to the store
            // stops here instead of reaching every row, and each app row redraws
            // from its own state (#457).
            switch viewMode {
            case .list:
                AppCollectionHost(key: collectionKey, rowValues: appRowValues, rowStates: appRowStates) { loadedList }
            case .grid:
                AppCollectionHost(key: collectionKey, rowValues: appRowValues, rowStates: appRowStates) { loadedGrid }
            }
        }
    }

    /// What the grid and the list are built from, apart from each app row's
    /// own values in `appRowValues`. Their taps only reach the store, the
    /// keyboard controller and the ids drawn, which stay the same while this
    /// does.
    private var collectionKey: AppCollectionKey {
        let entries = filteredEntries
        let savedPaths = Set(lastScanApps.map(\.bundleURL.path))
        let measuredAll = store.hasMeasuredAllRemovableTotals
        var groups: [String: AppGroupRowValue] = [:]
        for entry in entries {
            guard case .group(let group, let apps) = entry else { continue }
            let live = liveIDs(apps)
            groups[group.id] = AppGroupRowValue(
                group: group,
                apps: apps,
                size: displayedSize(for: apps, savedPaths: savedPaths, measuredAll: measuredAll),
                activityLabel: activityLabel(for: apps),
                selection: groupSelection(apps),
                pickedCount: live.filter(store.selectedAppIDs.contains).count,
                canSelect: !live.isEmpty
            )
        }
        return AppCollectionKey(
            entries: entries.map(AppCollectionKey.Entry.init),
            groups: groups,
            sort: currentSort,
            openGridGroupID: openGridGroupID,
            expandedListGroupIDs: expandedListGroupIDs,
            reduceMotion: reduceMotion
        )
    }

    /// What each app row draws. The rows read it from `appRowStates`, so only
    /// the rows whose values changed redraw.
    private var appRowValues: [String: AppRowValue] {
        let saved = lastScanApps
        let measuredAll = store.hasMeasuredAllRemovableTotals
        let sort = currentSort
        let now = Date()
        var values: [String: AppRowValue] = [:]
        values.reserveCapacity(store.installedApps.count + saved.count)
        for (apps, isFromLastScan) in [(store.installedApps, false), (saved, true)] {
            for app in apps {
                values[app.id] = AppRowValue(
                    app: app,
                    size: displayedSize(for: app, isFromLastScan: isFromLastScan, measuredAll: measuredAll),
                    activityLabel: sort.activityLabel(for: app, now: now),
                    isSelected: !isFromLastScan && store.selectedAppIDs.contains(app.id),
                    isFromLastScan: isFromLastScan
                )
            }
        }
        return values
    }

    private var loadedList: some View {
        let savedPaths = Set(lastScanApps.map(\.bundleURL.path))
        return ScrollView {
            // Non-lazy so every row stays in the hierarchy and can slide to its
            // new index on sort. LazyVStack treats reorders as remove + insert.
            VStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                ForEach(filteredEntries) { entry in
                    switch entry {
                    case .app(let app):
                        appListRow(app, savedPaths: savedPaths)
                            .matchedGeometryEffect(id: entry.id, in: listReorderNamespace)
                    case .group(let group, let apps):
                        groupListRows(group, apps: apps, savedPaths: savedPaths)
                            .matchedGeometryEffect(id: entry.id, in: listReorderNamespace)
                    }
                }
            }
            .appRowMenus(appRowMenus)
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.top, AppStyle.Spacing.xxxSmall)
            .padding(.bottom, AppStyle.Spacing.large)
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.surfaceBase)
        // Layout animations may draw a moving row beyond its final slot.
        // Keep that intermediate drawing inside the visible collection viewport.
        .clipped()
    }

    private func appListRow(_ app: InstalledApp, savedPaths: Set<String>) -> some View {
        let store = store
        return AppListRowCell(
            state: appRowStates.state(for: app.id),
            onHighlight: { [appsKeyboard] in appsKeyboard.highlight(AppRowKey.app(app.id)) }
        ) {
            store.toggleAppSelected(id: app.id)
        }
        .scanListRow(AppRowKey.app(app.id), in: appsKeyboard)
    }

    /// A group's header row and, while it is open, the uninstaller note and its
    /// apps indented under it (#155).
    private func groupListRows(_ group: AppSuiteGroup, apps: [InstalledApp], savedPaths: Set<String>) -> some View {
        let isExpanded = expandedListGroupIDs.contains(group.id)
        let live = liveIDs(apps)
        return VStack(spacing: AppStyle.Spacing.xxSmallPlus) {
            AppGroupListRow(
                group: group,
                apps: apps,
                size: displayedSize(for: apps, savedPaths: savedPaths),
                activityLabel: activityLabel(for: apps),
                selection: groupSelection(apps),
                pickedCount: live.filter(store.selectedAppIDs.contains).count,
                isExpanded: isExpanded,
                canSelect: !live.isEmpty,
                onToggleExpanded: {
                    appsKeyboard.highlight(AppRowKey.group(group.id))
                    toggleListGroup(group.id)
                },
                onToggleSelection: {
                    appsKeyboard.highlight(AppRowKey.group(group.id))
                    toggleGroupSelection(apps)
                }
            )
            .scanListRow(AppRowKey.group(group.id), in: appsKeyboard)
            if isExpanded {
                VStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                    if let uninstaller = uninstaller(of: group, in: apps) {
                        SuiteUninstallerNote(groupName: group.name, uninstallerName: uninstaller.name) {
                            store.openSuiteUninstaller(at: uninstaller.bundleURL)
                        }
                        .padding(.horizontal, AppStyle.Spacing.small)
                        .padding(.vertical, AppStyle.Spacing.xxSmall)
                    }
                    ForEach(apps) { app in
                        appListRow(app, savedPaths: savedPaths)
                    }
                }
                .padding(.leading, AppStyle.Spacing.large)
                .transition(.opacity)
            }
        }
    }

    private var loadedGrid: some View {
        let savedPaths = Set(lastScanApps.map(\.bundleURL.path))
        return ScrollView {
            // Non-lazy so tiles keep identity across sort and slide in place.
            // LazyVGrid recycles cells and makes reorders look like fly-ins.
            VStack(spacing: AppStyle.Spacing.small) {
                ForEach(gridRows, id: \.startIndex) { row in
                    HStack(spacing: AppStyle.Spacing.small) {
                        ForEach(row.entries) { entry in
                            gridCell(entry, savedPaths: savedPaths)
                                .matchedGeometryEffect(id: entry.id, in: gridReorderNamespace)
                                .frame(maxWidth: .infinity)
                        }

                        // Keep the last row's columns aligned with the ones above.
                        ForEach(0..<row.leadingPad, id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                    }

                    // The open group's tray sits right under the row that holds it.
                    if let open = row.entries.first(where: { $0.id == openGridGroupID.map { "group:" + $0 } }),
                       case .group(let group, let apps) = open {
                        groupTray(group, apps: apps, savedPaths: savedPaths)
                            .transition(.opacity)
                    }
                }
            }
            .appRowMenus(appRowMenus)
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.top, AppStyle.Spacing.xxxSmall)
            .padding(.bottom, AppStyle.Spacing.large)
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.surfaceBase)
        // Reordering edge tiles must not paint over the surrounding window.
        .clipped()
    }

    @ViewBuilder
    private func gridCell(_ entry: AppListEntry, savedPaths: Set<String>) -> some View {
        switch entry {
        case .app(let app):
            appTile(app, savedPaths: savedPaths)
        case .group(let group, let apps):
            let live = liveIDs(apps)
            AppGroupTile(
                group: group,
                apps: apps,
                size: displayedSize(for: apps, savedPaths: savedPaths),
                activityLabel: activityLabel(for: apps),
                selection: groupSelection(apps),
                pickedCount: live.filter(store.selectedAppIDs.contains).count,
                isOpen: openGridGroupID == group.id,
                canSelect: !live.isEmpty,
                onToggleOpen: {
                    appsKeyboard.highlight(AppRowKey.group(group.id))
                    toggleGridGroup(group.id)
                },
                onToggleSelection: {
                    appsKeyboard.highlight(AppRowKey.group(group.id))
                    toggleGroupSelection(apps)
                }
            )
            .scanListRow(AppRowKey.group(group.id), in: appsKeyboard)
        }
    }

    private func appTile(_ app: InstalledApp, savedPaths: Set<String>) -> some View {
        let store = store
        return AppTileCell(
            state: appRowStates.state(for: app.id),
            onHighlight: { [appsKeyboard] in appsKeyboard.highlight(AppRowKey.app(app.id)) }
        ) {
            store.toggleAppSelected(id: app.id)
        }
        .scanListRow(AppRowKey.app(app.id), in: appsKeyboard)
    }

    /// The open group in the grid (#155): its name and checkbox, the uninstaller
    /// note when it has one, then its apps as ordinary tiles, four to a row.
    private func groupTray(_ group: AppSuiteGroup, apps: [InstalledApp], savedPaths: Set<String>) -> some View {
        let live = liveIDs(apps)
        let picked = live.filter(store.selectedAppIDs.contains).count
        let folder = (group.folderURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let rows = stride(from: 0, to: apps.count, by: 4).map { Array(apps[$0..<min($0 + 4, apps.count)]) }
        return VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            HStack(spacing: AppStyle.Spacing.xSmall) {
                if !live.isEmpty {
                    TriStateCheckbox(title: "", state: groupSelection(apps)) { toggleGroupSelection(apps) }
                        .fixedSize()
                        .accessibilityLabel(String(localized: "Select every app in \(group.name)"))
                }
                Text(group.name)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                Text("\(folder) · \(AppGroupSelection.countLine(total: apps.count, picked: picked))")
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: AppStyle.Spacing.small)
                Button {
                    toggleGridGroup(group.id)
                } label: {
                    Label(String(localized: "Close"), systemImage: "chevron.up")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.purge(.quiet, size: .small, width: .square))
                .help(String(localized: "Collapse group"))
            }
            if let uninstaller = uninstaller(of: group, in: apps) {
                SuiteUninstallerNote(groupName: group.name, uninstallerName: uninstaller.name) {
                    store.openSuiteUninstaller(at: uninstaller.bundleURL)
                }
            }
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: AppStyle.Spacing.small) {
                    ForEach(rows[index]) { app in
                        appTile(app, savedPaths: savedPaths)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(0..<max(0, 4 - rows[index].count), id: \.self) { _ in
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(AppStyle.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderStrong, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "\(group.name), \(apps.count) apps"))
    }

    private struct AppGridRow: Identifiable {
        let startIndex: Int
        let entries: ArraySlice<AppListEntry>
        var id: Int { startIndex }
        var leadingPad: Int { max(0, 4 - entries.count) }
    }

    private var gridRows: [AppGridRow] {
        let entries = filteredEntries
        var rows: [AppGridRow] = []
        var index = 0
        while index < entries.count {
            let end = min(index + 4, entries.count)
            rows.append(AppGridRow(startIndex: index, entries: entries[index..<end]))
            index = end
        }
        return rows
    }

    // MARK: Loading

    /// Leftovers opened from the Overview before its scan has landed.
    private var leftoversSkeleton: some View {
        ScrollView {
            LazyVStack(spacing: AppStyle.Spacing.xxSmallPlus) {
                ForEach(0..<8, id: \.self) { _ in
                    SkeletonAppListRow()
                }
            }
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            .padding(.top, AppStyle.Spacing.xxxSmall)
            .padding(.bottom, AppStyle.Spacing.large)
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.surfaceBase)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finding leftovers from deleted apps")
    }

    // MARK: Shared bits

    private func addAppFolder() {
        AppFolderAdding.chooseFolder { folder in
            Task { appFolderMessage = await AppFolderAdding.add(folder, store: store) }
        }
    }

    private func emptyState(
        symbol: String,
        title: String,
        detail: String?,
        action: (title: String, run: () -> Void)? = nil,
        actionSymbol: String? = "folder.badge.plus"
    ) -> some View {
        VStack(spacing: AppStyle.Spacing.small) {
            Image(systemName: symbol)
                .font(.system(size: 38))
                .foregroundStyle(AppColors.textSecondary)
            Text(title)
                .font(AppStyle.Typography.sectionTitle.weight(.regular))
            if let detail {
                Text(detail)
                    .foregroundStyle(AppColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            if let action {
                Button(action: action.run) {
                    if let actionSymbol {
                        Label(action.title, systemImage: actionSymbol)
                    } else {
                        Text(action.title)
                    }
                }
                .buttonStyle(.purge(.secondary))
                .padding(.top, AppStyle.Spacing.xSmall)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, AppStyle.Spacing.large)
    }
}

// MARK: - View mode switcher

/// One pill, two segments — same idea as a segmented control, but the active
/// thumb uses a quiet overlay instead of the native white highlight.
private struct UninstallViewModeSwitcher: View {
    @Binding var selection: UninstallAppViewMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let segmentWidth: CGFloat = 30
    private static let inset: CGFloat = AppStyle.Spacing.xxxSmall

    var body: some View {
        HStack(spacing: 0) {
            ForEach(UninstallAppViewMode.allCases) { mode in
                segment(mode)
            }
        }
        .padding(Self.inset)
        .background {
            Capsule(style: .continuous)
                .fill(AppColors.fillSecondary)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App view")
    }

    private func segment(_ mode: UninstallAppViewMode) -> some View {
        let isOn = selection == mode
        return Button {
            guard selection != mode else { return }
            if reduceMotion {
                selection = mode
            } else {
                withAnimation(.easeInOut(duration: 0.15)) { selection = mode }
            }
        } label: {
            Image(systemName: mode.symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? AppColors.textPrimary : AppColors.textSecondary)
                .frame(width: Self.segmentWidth, height: AppStyle.Control.height - (Self.inset * 2))
                .background {
                    if isOn {
                        Capsule(style: .continuous)
                            // Quiet lift over the track — avoids the native white thumb.
                            .fill(AppColors.surfaceRaised)
                    }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help(mode.label)
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Uninstall path row

/// Leftover list and review-sheet rows share this chrome so Show in Finder is
/// available everywhere a path can go to Trash.
private struct UninstallItemRow: View {
    let item: UninstallItem
    @Binding var isSelected: Bool
    var isToggleDisabled: Bool = false
    var togglesOnRowTap: Bool = false
    /// What attributed the path to a removed app, shown under the path on
    /// Leftovers rows (#224). The uninstaller's own rows leave it out: there the
    /// user picked the app, so the link is not in question.
    var evidenceNote: String? = nil
    /// The review sheet marks a name-only match as the one to check (#508).
    var evidenceIsCaution = false
    /// Leftovers rows name only the folder the item sits in; the full path is
    /// in the tooltip and Reveal in Finder.
    var showsShortLocation = false
    /// A leftover from the last scan (#283): dimmed, a clock for the checkbox, and
    /// nothing to tick until the scan finds it again.
    var isFromLastScan = false
    /// Makes the row the keyboard's current row (#96). Off in the review sheets.
    var onHighlight: (() -> Void)?
    @State private var isContextMenuActive = false

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            if isFromLastScan {
                LastScanRowMarker()
            } else {
                Toggle("", isOn: $isSelected)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .disabled(isToggleDisabled)
                    // Leftover list rows select from the whole-row tap, like App Caches.
                    // Review-sheet rows keep a live checkbox because they have no row tap.
                    .allowsHitTesting(!togglesOnRowTap)
            }

            Image(systemName: item.category.symbolName)
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(item.safetyInfo.headline)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(showsShortLocation ? shortLocationLabel(for: item.path) : displayDirectoryPath(for: item.path))
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let keptForApp = item.keptForApp {
                    RemovalRowNote(String(localized: "Kept, still used by \(keptForApp)"), tone: .info)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let evidenceNote {
                    if evidenceIsCaution {
                        RemovalRowNote(evidenceNote)
                    } else {
                        Text(evidenceNote)
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            Spacer(minLength: AppStyle.Spacing.xSmall)

            Text(item.formattedSize)
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(isContextMenuActive ? AppColors.surfaceCardHover : AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .opacity(isFromLastScan ? 0.55 : 1)
        .help(isFromLastScan ? LastScanRowMarker.help : showsShortLocation ? displayDirectoryPath(for: item.path) : "")
        .modifier(OptionalRowTap(
            enabled: togglesOnRowTap && !isToggleDisabled && !isFromLastScan,
            onHighlight: onHighlight
        ) {
            isSelected.toggle()
        })
        .finderRevealMenu(isMenuActive: $isContextMenuActive) {
            [ScanRowLocation(url: item.path, sizeBytes: item.sizeBytes)]
        }
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }
}

/// A section title in the uninstaller's Leftovers and Command-line tools lists.
struct UninstallSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(AppStyle.Typography.headline)
            .foregroundStyle(AppColors.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppStyle.Spacing.xxSmall)
            .padding(.bottom, AppStyle.Spacing.xxSmall)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct OptionalRowTap: ViewModifier {
    let enabled: Bool
    /// Runs on any tap, before the toggle, even when the row can't toggle.
    var onHighlight: (() -> Void)?
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Rectangle())
                .onTapGesture {
                    onHighlight?()
                    action()
                }
        } else if let onHighlight {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: onHighlight)
        } else {
            content
        }
    }
}

// MARK: - App list row

/// What an app row shows for its size.
struct AppRowSize: Equatable {
    let bytes: Int64
    /// No size to show yet (Spotlight and `du` pending).
    let isPending: Bool
    /// The total from the last scan (#283), shown dimmed until this one measures it.
    let isFromLastScan: Bool
}

private struct AppListRow: View {
    let app: InstalledApp
    let size: AppRowSize
    /// Set while a date sort is active. Nil for name and size.
    let activityLabel: String?
    let isSelected: Bool
    /// An app from the last scan (#283), shown read only until this scan lists it.
    var isFromLastScan = false
    /// Makes the app the keyboard's current row (#96), on any tap.
    var onHighlight: (() -> Void)?
    let onToggle: () -> Void

    private var totalBytes: Int64 { size.bytes }
    private var isSizePending: Bool { size.isPending }

    @State private var isHovering = false
    @State private var isContextMenuActive = false

    /// The folder, plus who installed it when Homebrew did (#254), so the
    /// review sheet's Homebrew choice is no surprise, or the drive it is on (#99).
    private var locationLine: String {
        let folder = app.bundleURL.deletingLastPathComponent().path
        if app.homebrewCask != nil { return String(localized: "\(folder) · Installed by Homebrew") }
        if let drive = app.volumeName { return String(localized: "\(folder) · On \(drive)") }
        return folder
    }

    // The pieces of the modifiers below, typed here so the compiler doesn't
    // have to work them out inside the body.
    private var sizeLabel: String { isSizePending ? "…" : formatBytes(totalBytes) }

    private var sizeColor: Color { size.isFromLastScan ? AppColors.textTertiary : AppColors.textSecondary }

    private var rowFill: Color {
        isSelected || isHovering || isContextMenuActive ? AppColors.surfaceCardHover : AppColors.surfaceCard
    }

    private var helpText: String { isFromLastScan ? LastScanRowMarker.help : app.name }

    private var spokenSize: String {
        isSizePending ? String(localized: "calculating size") : formatBytes(totalBytes)
    }

    private var spokenActivity: String {
        guard let activityLabel else { return "" }
        return ", \(activityLabel)"
    }

    private var spokenHomebrew: String {
        app.homebrewCask == nil ? "" : ", " + String(localized: "Installed by Homebrew")
    }

    private var selectionValue: LocalizedStringKey {
        if isFromLastScan { return LocalizedStringKey(LastScanRowMarker.help) }
        return isSelected ? LocalizedStringKey("Selected") : LocalizedStringKey("Not selected")
    }

    private var rowTraits: AccessibilityTraits {
        isSelected ? [.isButton, .isSelected] : .isButton
    }

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            // Same pattern as App Caches: a native checkbox for appearance, with
            // selection driven by the whole-row tap so AppKit doesn't steal focus.
            if isFromLastScan {
                LastScanRowMarker()
            } else {
                Toggle("", isOn: .constant(isSelected))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(AppColors.actionPrimary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            Image(nsImage: BrandIconService.shared.installedAppIcon(standardizedPath: app.id))
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(locationLine)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppStyle.Spacing.small)

            if let activityLabel {
                Text(activityLabel)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
            }

            Text(sizeLabel)
                .font(AppStyle.Typography.metadataEmphasis.numbers)
                .foregroundStyle(sizeColor)
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .opacity(isFromLastScan ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            onHighlight?()
            if !isFromLastScan { onToggle() }
        }
        .onHover { isHovering = $0 && !isFromLastScan }
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), \(spokenSize)\(spokenActivity)\(spokenHomebrew)")
        .accessibilityValue(selectionValue)
        .accessibilityAddTraits(rowTraits)
        .accessibilityAction(.default) { if !isFromLastScan { onToggle() } }
        .finderRevealMenu(isMenuActive: $isContextMenuActive, rowID: app.id) {
            [ScanRowLocation(url: app.bundleURL, sizeBytes: app.bundleSizeBytes)]
        }
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }
}

private struct SkeletonAppListRow: View {
    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                .stroke(AppColors.textSecondary.opacity(SkeletonOpacity.medium), lineWidth: 1)
                .frame(width: 14, height: 14)

            RoundedRectangle(cornerRadius: AppStyle.Radius.md, style: .continuous)
                .fill(AppColors.textSecondary.opacity(SkeletonOpacity.medium))
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                SkeletonBar(width: 120, height: 12, cornerRadius: AppStyle.Radius.xs)
                SkeletonBar(width: 180, height: 9, cornerRadius: AppStyle.Radius.xs)
            }

            Spacer()
            SkeletonBar(width: 54, height: 10, cornerRadius: AppStyle.Radius.xs)
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .shimmering()
        .accessibilityHidden(true)
    }
}

// MARK: - App tile

/// Shared so the real tile and the loading skeleton are the exact same size.
private enum AppTileMetrics {
    /// Height of the content column (icon + name + size), before the card padding.
    static let contentHeight: CGFloat = 96
}

private struct AppTile: View {
    let app: InstalledApp
    /// Bundle plus all matched leftovers once measured, bundle size until then.
    let size: AppRowSize
    /// Relative date while a date sort is active. Nil for name and size, so the
    /// tile stays the skeleton height.
    let activityLabel: String?
    let isSelected: Bool
    /// An app from the last scan (#283), shown read only until this scan lists it.
    var isFromLastScan = false
    /// Makes the app the keyboard's current row (#96), on any tap.
    var onHighlight: (() -> Void)?
    let onToggle: () -> Void

    private var totalBytes: Int64 { size.bytes }
    private var isSizePending: Bool { size.isPending }
    private var driveLabel: String? { app.volumeName.map { String(localized: "On \($0)") } }

    // The pieces of the modifiers below, typed here so the compiler doesn't
    // have to work them out inside the body.
    private var helpText: String {
        if isFromLastScan { return LastScanRowMarker.help }
        let parts: [String?] = [app.name, driveLabel, activityLabel]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private var spokenSize: String {
        isSizePending ? String(localized: "calculating size") : formatBytes(totalBytes)
    }

    private var spokenDrive: String {
        guard let driveLabel else { return "" }
        return ", \(driveLabel)"
    }

    private var spokenActivity: String {
        guard let activityLabel else { return "" }
        return ", \(activityLabel)"
    }

    private var selectionValue: LocalizedStringKey {
        if isFromLastScan { return LocalizedStringKey(LastScanRowMarker.help) }
        return isSelected ? LocalizedStringKey("Selected") : LocalizedStringKey("Not selected")
    }

    private var tileTraits: AccessibilityTraits {
        isSelected ? [.isButton, .isSelected] : .isButton
    }

    @State private var isHovering = false
    @State private var isContextMenuActive = false

    var body: some View {
        VStack(spacing: AppStyle.Spacing.xSmall) {
            Image(nsImage: BrandIconService.shared.installedAppIcon(standardizedPath: app.id))
                .resizable()
                .frame(width: 56, height: 56)
                // An app on a drive keeps the tile's height: the drive shows as a
                // badge, and its name in the tooltip (#99).
                .overlay(alignment: .bottomTrailing) {
                    if app.volumeName != nil {
                        Image(systemName: "externaldrive.fill")
                            .font(AppStyle.Typography.metadata)
                            .foregroundStyle(AppColors.textSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity)

            VStack(spacing: AppStyle.Spacing.xxxSmall) {
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(isSizePending ? "…" : formatBytes(totalBytes))
                    .font(AppStyle.Typography.metadata.numbers)
                    .foregroundStyle(size.isFromLastScan ? AppColors.textTertiary : AppColors.textSecondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())

                if let activityLabel {
                    Text(activityLabel)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: AppTileMetrics.contentHeight)
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.medium)
        .background {
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.fillSecondary)
                .overlay {
                    if isSelected || isHovering || isContextMenuActive {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                            .fill(AppColors.surfaceRaised)
                    }
                }
        }
        .overlay(alignment: .topLeading) {
            // Always shown, so an untouched tile still reads as selectable: a
            // hollow circle at rest, filled when picked, brighter on hover.
            selectionIndicator
                .padding(AppStyle.Spacing.small)
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .stroke(
                    isSelected ? AppColors.actionPrimary : AppColors.borderSubtle,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .opacity(isFromLastScan ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            onHighlight?()
            if !isFromLastScan { onToggle() }
        }
        .onHover { isHovering = $0 && !isFromLastScan }
        // Full name on hover, since the tile truncates longer ones.
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), \(spokenSize)\(spokenDrive)\(spokenActivity)")
        .accessibilityValue(selectionValue)
        .accessibilityAddTraits(tileTraits)
        .accessibilityAction(.default) { if !isFromLastScan { onToggle() } }
        .finderRevealMenu(isMenuActive: $isContextMenuActive, rowID: app.id) {
            [ScanRowLocation(url: app.bundleURL, sizeBytes: app.bundleSizeBytes)]
        }
        .animation(.easeOut(duration: 0.12), value: isContextMenuActive)
    }

    @ViewBuilder
    private var selectionIndicator: some View {
        if isFromLastScan {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(AppColors.textTertiary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
                .accessibilityHidden(true)
        } else if isSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(AppColors.actionPrimary)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
        } else {
            Image(systemName: "circle")
                .font(.system(size: 20))
                .foregroundStyle(isHovering ? AppColors.textSecondary : AppColors.textTertiary)
                .background(Circle().fill(AppColors.fillSecondary).padding(1)) // design-lint: allow, sits the fill under the glyph's own circle
        }
    }
}

// MARK: - Review sheet

struct UninstallReviewSheet: View {
    @State private var plan: UninstallPlan
    let onCancel: () -> Void
    let onConfirm: (UninstallPlan) -> Void
    /// Opens a suite's own uninstaller from the partial-suite warning (#155).
    let onOpenUninstaller: (URL) -> Void

    init(
        plan: UninstallPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (UninstallPlan) -> Void,
        onOpenUninstaller: @escaping (URL) -> Void = { _ in }
    ) {
        _plan = State(initialValue: plan)
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.onOpenUninstaller = onOpenUninstaller
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
                    ForEach($plan.apps) { $appPlan in
                        appSection($appPlan)
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 280)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 540)
        .background(AppColors.surfaceBase)
    }

    /// Header, then the permanent note when Homebrew would remove a cask app,
    /// then one caution note for every partial suite (#508).
    @ViewBuilder
    private var header: some View {
        RemovalSheetHeader(title: titleText, intro: Self.introText(for: plan))

        if let homebrew = Self.homebrewNotice(for: plan) {
            RemovalNotice(tone: .permanent, lead: homebrew.lead, points: homebrew.points)
        }

        let suites = plan.partialSuites
        if !suites.isEmpty {
            RemovalNotice(
                tone: .caution,
                lead: suites.count == 1 ? Self.suiteText(suites[0]) : String(localized: "Check these before you uninstall"),
                points: suites.count == 1 ? [] : suites.map {
                    RemovalNotePoint(names: $0.groupName, outcome: Self.suiteText($0), sentence: Self.suiteText($0))
                }
            ) {
                HStack(spacing: AppStyle.Spacing.xSmall) {
                    ForEach(suites, id: \.self) { suite in
                        Button(String(localized: "Open \(suite.uninstallerName)")) { onOpenUninstaller(suite.uninstallerURL) }
                            .buttonStyle(.purge(.secondary, size: .small))
                            .fixedSize()
                    }
                }
            }
        }
    }

    /// Why taking only part of a suite matters (#155).
    static func suiteText(_ suite: PartialSuite) -> String {
        switch suite.kind {
        case .uninstallerRemoved:
            return String(localized: "\(suite.uninstallerName) is the uninstaller that came with \(suite.groupName). Open it first, so it can remove the parts it installed outside this folder.")
        case .someParts:
            return String(localized: "You picked \(suite.pickedCount) of \(suite.totalCount) apps in \(suite.groupName). Removing only some can stop its uninstaller from removing the rest.")
        }
    }

    private var titleText: String {
        let count = plan.apps.count
        if count == 1 { return String(localized: "Uninstall \(plan.apps[0].app.name)?") }
        return String(localized: "Uninstall \(count) apps?")
    }

    /// Which apps in the plan Homebrew could remove (#254): cask apps whose
    /// bundle is ticked. They decide whether the sheet offers the two buttons.
    static func homebrewCandidates(in plan: UninstallPlan) -> [UninstallAppPlan] {
        plan.apps.filter { $0.app.homebrewCask != nil && $0.bundleItem?.isSelected == true }
    }

    /// The intro follows where the ticked items go. With a cask app in the plan
    /// the permanent note explains the two buttons, because that choice is the
    /// one place the permanent removal is decided, so the intro only says what
    /// both buttons share (#508).
    static func introText(for plan: UninstallPlan) -> String {
        if homebrewCandidates(in: plan).isEmpty {
            return String(localized: "Purge moves each app and the items you keep ticked to the Trash. Nothing is deleted permanently, so you can put anything back if you change your mind.")
        }
        return String(localized: "Ticked leftovers that are still there afterwards go to the Trash either way.")
    }

    /// The permanent note when a cask app's bundle is ticked (#254): what Remove
    /// with Homebrew does that the Trash can't undo, and what Move All to Trash
    /// keeps.
    static func homebrewNotice(for plan: UninstallPlan) -> (lead: String, points: [RemovalNotePoint])? {
        let candidates = homebrewCandidates(in: plan)
        guard !candidates.isEmpty else { return nil }
        let names = RemovalNoteNames.list(candidates.map(\.app.name))
        let lead = String(localized: "Remove with Homebrew deletes \(names) permanently")
        let homebrew = candidates.count == 1
            ? String(localized: "Runs the cask's own uninstall and Homebrew forgets the app. It can also stop background services and permanently delete helper tools and installer files.")
            : String(localized: "Runs each cask's own uninstall and Homebrew forgets those apps. It can also stop background services and permanently delete helper tools and installer files.")
        let trash = candidates.count == 1
            ? String(localized: "Keeps \(names) recoverable, but Homebrew still lists it.")
            : String(localized: "Keeps them recoverable, but Homebrew still lists them.")
        return (lead, [
            RemovalNotePoint(names: String(localized: "Remove with Homebrew"), outcome: homebrew, sentence: homebrew),
            RemovalNotePoint(names: String(localized: "Move All to Trash"), outcome: trash, sentence: trash),
        ])
    }

    /// With no cask app there is one button, as before. With one, the choice
    /// is the button: Remove with Homebrew, or Move All to Trash beside it.
    static func primaryButtonTitle(for plan: UninstallPlan) -> String {
        if homebrewCandidates(in: plan).isEmpty { return String(localized: "Move \(plan.totalSelectedItems) to Trash") }
        return String(localized: "Remove with Homebrew")
    }

    static func secondaryButtonTitle(for plan: UninstallPlan) -> String? {
        homebrewCandidates(in: plan).isEmpty ? nil : String(localized: "Move All to Trash")
    }

    /// The plan a button hands back: every cask app set to Homebrew, or every
    /// one set to the Trash. An app that is not a cask ignores the flag.
    static func plan(_ plan: UninstallPlan, removingThroughHomebrew: Bool) -> UninstallPlan {
        var plan = plan
        for index in plan.apps.indices { plan.apps[index].removesThroughHomebrew = removingThroughHomebrew }
        return plan
    }

    private func appSection(_ appPlan: Binding<UninstallAppPlan>) -> some View {
        let app = appPlan.wrappedValue.app
        return VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
            HStack(spacing: AppStyle.Spacing.small) {
                TriStateCheckbox(
                    title: "",
                    state: selectAllState(appPlan.wrappedValue),
                    action: { toggleAll(appPlan) }
                )
                .fixedSize()
                .accessibilityLabel("Select all \(app.name) items")

                Image(nsImage: BrandIconService.shared.installedAppIcon(at: app.bundleURL))
                    .resizable()
                    .frame(width: 24, height: 24)
                Text(app.name)
                    .font(AppStyle.Typography.rowTitle)
                if app.homebrewCask != nil {
                    Text("Installed by Homebrew")
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                }
                Spacer()
                Text(formatBytes(appPlan.wrappedValue.selectedBytes))
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
            }
            // The same inset as the cards' contents, so the header's checkbox
            // sits over the rows' checkboxes and its size over their sizes.
            .padding(.horizontal, AppStyle.Spacing.small)

            if appPlan.wrappedValue.quitsAppFirst {
                RemovalRowNote(String(localized: "Purge quits \(app.name) first."))
                    .padding(.horizontal, AppStyle.Spacing.small)
            }

            ForEach(appPlan.items) { $item in
                UninstallItemRow(
                    item: item,
                    isSelected: $item.isSelected,
                    // Locked off: while the other app is installed, the deletion
                    // pass holds this file back regardless, so the tick must not
                    // imply otherwise.
                    isToggleDisabled: item.isKeptForOtherApp
                )
            }
        }
    }

    /// Tri-state over the rows the header ticks. Items kept for a surviving
    /// app are locked off, and a catalog dot folder (#228) is ticked only on its
    /// own row, so neither counts toward "all". The rule lives on the plan, in
    /// `UninstallAppPlan.headerSelection`, where the tests reach it.
    private func selectAllState(_ appPlan: UninstallAppPlan) -> SelectAllTriState {
        switch appPlan.headerSelection {
        case .none: return .none
        case .mixed: return .mixed
        case .all: return .all
        }
    }

    private func toggleAll(_ appPlan: Binding<UninstallAppPlan>) {
        appPlan.wrappedValue.toggleAllFromHeader()
    }

    /// One button, or three when a cask app's bundle is ticked (#254). The
    /// choice is made here, not in a toggle, so each button hands back the
    /// plan with every app set the way it says. With three, the size line keeps
    /// the left, and Cancel sits with the two real choices on the right.
    @ViewBuilder
    private var footer: some View {
        if let secondary = Self.secondaryButtonTitle(for: plan) {
            HStack(spacing: AppStyle.Spacing.small) {
                // Not "Moving … to Trash" or "Freeing …": which one is true
                // depends on the button (#191).
                Text(String(localized: "\(formatBytes(plan.totalSelectedBytes)) selected"))
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)

                Spacer()

                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)

                Button(secondary) {
                    onConfirm(Self.plan(plan, removingThroughHomebrew: false))
                }
                .buttonStyle(.purge(.secondary))
                .disabled(plan.totalSelectedItems == 0)

                // No Return: this one deletes permanently (#508).
                Button(Self.primaryButtonTitle(for: plan)) {
                    onConfirm(Self.plan(plan, removingThroughHomebrew: true))
                }
                .buttonStyle(.purge(.destructive))
                .disabled(plan.totalSelectedItems == 0)
            }
        } else {
            RemovalSheetFooter(
                sizeLine: RemovalSizeLine.text(toTrash: plan.totalSelectedBytes),
                confirmTitle: Self.primaryButtonTitle(for: plan),
                itemCount: plan.totalSelectedItems,
                onCancel: onCancel,
                onConfirm: { onConfirm(Self.plan(plan, removingThroughHomebrew: true)) }
            )
        }
    }
}

// MARK: - Orphan review sheet

struct OrphanReviewSheet: View {
    @State private var plan: OrphanCleanupPlan
    let onCancel: () -> Void
    let onConfirm: (OrphanCleanupPlan) -> Void

    init(
        plan: OrphanCleanupPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (OrphanCleanupPlan) -> Void
    ) {
        _plan = State(initialValue: plan)
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                    ForEach($plan.items) { $item in
                        UninstallItemRow(
                            item: item,
                            isSelected: $item.isSelected,
                            evidenceNote: item.matchReason.rowNote,
                            evidenceIsCaution: item.matchReason == .appName
                        )
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 260)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 520)
        .background(AppColors.surfaceBase)
    }

    @ViewBuilder
    private var header: some View {
        RemovalSheetHeader(
            title: String(localized: "Remove leftovers from removed apps?"),
            intro: String(localized: "This is app data, not a cache, so it won't come back on its own. You can put it back from the Trash until you empty it.")
        )
        let nameOnly = plan.items.filter { $0.matchReason == .appName }.map(\.safetyInfo.headline)
        if !nameOnly.isEmpty {
            RemovalNotice(
                tone: .caution,
                lead: String(localized: "\(RemovalNoteNames.list(nameOnly)) matched by name only. Check each belongs to the app.")
            )
        }
    }

    private var footer: some View {
        RemovalSheetFooter(
            sizeLine: RemovalSizeLine.text(toTrash: plan.totalSelectedBytes),
            confirmTitle: String(localized: "Move \(plan.totalSelectedItems) to Trash"),
            itemCount: plan.totalSelectedItems,
            onCancel: onCancel,
            onConfirm: { onConfirm(plan) }
        )
    }
}

// MARK: - Removed app review sheet

/// Shown unprompted when an app leaves the Applications folders outside Purge
/// (issue #65), so it says which app and why Purge appeared before anything else.
struct RemovedAppLeftoverSheet: View {
    @State private var plan: RemovedAppLeftoverPlan
    let onCancel: () -> Void
    let onConfirm: (RemovedAppLeftoverPlan) -> Void

    init(
        plan: RemovedAppLeftoverPlan,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (RemovedAppLeftoverPlan) -> Void
    ) {
        _plan = State(initialValue: plan)
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            header

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                    ForEach($plan.items) { $item in
                        UninstallItemRow(
                            item: item,
                            isSelected: $item.isSelected
                        )
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 220)

            footer
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 600, minHeight: 460)
        .background(AppColors.surfaceBase)
    }

    private var appIcon: NSImage {
        if let trashed = plan.trashedBundleURL {
            return BrandIconService.shared.installedAppIcon(at: trashed)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: AppStyle.Spacing.medium) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text("\(plan.app.name) left files behind")
                    .font(AppStyle.Typography.pageTitle)
                    .foregroundStyle(AppColors.textPrimary)
                Text("\(plan.app.name) was removed, but these files are still on your Mac. Anything you keep ticked moves to the Trash, so you can put it back until you empty it.")
                    .font(AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        RemovalSheetFooter(
            sizeLine: RemovalSizeLine.text(toTrash: plan.totalSelectedBytes),
            cancelTitle: "Keep Files",
            confirmTitle: String(localized: "Move \(plan.totalSelectedItems) to Trash"),
            itemCount: plan.totalSelectedItems,
            onCancel: onCancel,
            onConfirm: { onConfirm(plan) }
        )
    }
}

// MARK: - Render cost (#457)

/// The sorted app lists, kept between renders. Sorting by name compares every
/// pair with the user's locale, and the view asked for these lists several
/// times on every render, so each store change cost far more than it needed
/// to on a Mac with hundreds of apps (#457). A list is built again only when
/// its key changes.
@MainActor
private final class AppListMemo {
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
private struct AppCollectionKey: Equatable {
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
private struct AppGroupRowValue: Equatable {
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
private struct AppTileCell: View {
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
private struct AppListRowCell: View {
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
private struct AppCollectionHost<Content: View>: NSViewRepresentable {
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
private final class AppCollectionCoordinator {
    var model: AppCollectionRootModel?
    var key: AppCollectionKey?
    var locale: Locale?
    var layoutDirection: LayoutDirection?
    var isEnabled = true
}

/// The collection host's root view. It is set once; each new collection
/// arrives through the model.
@MainActor private final class AppCollectionRootModel: ObservableObject {
    @Published var root: AnyView

    init(_ root: AnyView) {
        self.root = root
    }
}

private struct AppCollectionRoot: View {
    @ObservedObject var model: AppCollectionRootModel

    var body: some View {
        model.root
    }
}

private extension View {
    /// Serves the app rows' right-click menus from one view (#457).
    func appRowMenus(_ center: ScanRowMenuCenter) -> some View {
        environment(\.scanRowMenuCenter, center)
            .coordinateSpace(name: ScanRowMenuCenter.coordinateSpace)
            .overlay(ScanRowMenuCenterLayer(center: center))
    }
}
