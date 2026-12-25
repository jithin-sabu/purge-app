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
    @ObservedObject private var slimStore = AppEnvironment.store.appSlimmingStore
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

    /// Installed Apps and Command-Line Tools are always in the switcher (#578), so
    /// it is there from the moment the tab opens and never appears part way
    /// through a scan. The Leftovers segment joins once a scan has found
    /// something, and stays up while the Overview's Leftovers row has opened it
    /// ahead of the scan.
    private var showsLeftoversSegment: Bool {
        !store.orphanLeftovers.isEmpty
            || !store.lastScanRows.orphanLeftovers.isEmpty
            || (section == .leftovers && store.isLeftoversScanPending)
    }

    /// App Slimming count shown on its segment once scanned on Apple Silicon.
    private var appSlimmingCount: Int? {
        guard slimStore.hasScanned else { return nil }
        let count = slimStore.apps.count
        return count > 0 ? count : nil
    }

    /// The Command-Line Tools count: what the list under it shows, the last
    /// scan's rows included (#578). Nil until a scan or the saved file has an
    /// answer, so the segment never reads 0 before anything has looked.
    private var commandLineToolsCount: Int? {
        let count = store.commandLineTools.standalone.count + store.commandLineTools.managed.count
            + store.lastScanRows.commandLineTools.count
        return count > 0 || store.hasSessionResults(for: .commandLineTools) ? count : nil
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
            controls
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppColors.surfaceBase)
        .task {
            store.requestUninstallerScans()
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
        .onChange(of: store.uninstallSection) { newSection in
            // The section now open scans next (#578).
            store.requestUninstallerScans()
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
                if store.commandLineTools.isEmpty && store.lastScanRows.commandLineTools.isEmpty {
                    if store.isCommandLineToolsScanPending {
                        leftoversSkeleton
                    } else if store.hasSessionResults(for: .commandLineTools) {
                        emptyState(
                            symbol: UninstallSection.commandLineTools.symbolName,
                            title: String(localized: "No command-line tools found"),
                            detail: String(localized: "Purge looks for tools a script installed in your home folder, tools installed with Homebrew, npm, pnpm, pipx, uv, or Cargo, and programs go install left.")
                        )
                    } else {
                        // A scan that was stopped: opening the section asks again.
                        Color.clear
                    }
                } else {
                    CommandLineToolsSection()
                }
            case .appSlimming:
                AppSlimmingView(slimStore: slimStore)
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
            sectionTabs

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
    /// width. Always shown (#578); Leftovers joins when it has something.
    private var sectionTabs: some View {
        HStack(spacing: AppStyle.Spacing.xxxSmall) {
            sectionTab(.installedApps, count: store.installedApps.isEmpty ? nil : store.installedApps.count)
            if showsLeftoversSegment {
                // Counts the last scan's rows too, as the list under it shows them (#283).
                sectionTab(.leftovers, count: store.orphanLeftovers.count + lastScanLeftovers.count)
            }
            sectionTab(.commandLineTools, count: commandLineToolsCount)
            if AppSlimScanPolicy.isAppleSilicon {
                sectionTab(.appSlimming, count: appSlimmingCount)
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
struct UninstallItemRow: View {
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
