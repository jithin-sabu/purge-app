import AppKit
import SwiftUI

struct DevToolsView: View {
    @EnvironmentObject private var store: PurgeStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isLoading: Bool
    let scanPhase: PurgeStore.ScanPhase
    /// When true, the parent supplies the page header and this view renders only its
    /// controls and scrolling list.
    var usesExternalScrollContainer = false

    init(
        isLoading: Bool,
        scanPhase: PurgeStore.ScanPhase,
        usesExternalScrollContainer: Bool = false
    ) {
        self.isLoading = isLoading
        self.scanPhase = scanPhase
        self.usesExternalScrollContainer = usesExternalScrollContainer
    }

    @State private var showsProjectScanIssues = false
    @State private var expandedProjectRoots = Set<String>()
    /// Whether the Xcode build folders card is open, and which of its parts (#480).
    @State private var buildFoldersExpanded = false
    @State private var expandedBuildFolderParts = Set<XcodeBuildFolderGroup.Part>()
    /// Whether the finished worktrees card is open (#483).
    @State private var finishedWorktreesExpanded = false
    /// The worktrees in it whose build folders are showing, by tool ID.
    @State private var expandedFinishedWorktrees = Set<String>()

    /// The keyboard highlight and keys (#96). Held as a plain reference so this
    /// view never observes the highlight; only the rows do.
    @State private var keyboard = ScanListKeyboardController()

    /// A row the keyboard can stand on. Project headers and their folders are
    /// rows of their own, as in Finder's list view.
    enum DevRowKey: Hashable {
        case tool(String)
        case simulator(UUID)
        case runtime(String)
        case component(String)
        case project(String)
        case artifact(group: String, artifact: String)
        /// The Xcode build folders card's header, and one of its parts (#480).
        /// The folders themselves are `.tool` rows.
        case buildFolders
        case buildFolderPart(XcodeBuildFolderGroup.Part)
        /// The finished worktrees card's header (#483). The worktrees are `.tool` rows.
        case finishedWorktrees
        /// Claude's Cowork VM disk while it can't be removed (#545).
        case heldCoworkDisk
    }

    /// The project card's expand chevron, and the empty slot that stands in for it
    /// on a saved card.
    private static let chevronSize: CGFloat = 12

    /// Stable list IDs so sibling `ForEach` loops in the same `List` never share
    /// bare `Int` identities (which can duplicate or swap rows on expand/collapse).
    private struct ProjectGroupRowKey: Hashable, Identifiable {
        let id: String
        let groupIndex: Int
        /// A group from the last scan (#283); `groupIndex` then points into the
        /// saved rows. Same id as the live group, so it turns live in place.
        var isFromLastScan = false
        static func make(group: ProjectGroup, groupIndex: Int, isFromLastScan: Bool = false) -> ProjectGroupRowKey {
            ProjectGroupRowKey(id: "project-group-\(group.id)", groupIndex: groupIndex, isFromLastScan: isFromLastScan)
        }
    }

    private struct ProjectArtifactRowKey: Hashable, Identifiable {
        let id: String
        let groupIndex: Int
        let artifactIndex: Int
        let groupID: String
        let artifactID: String
        static func make(group: ProjectGroup, groupIndex: Int, artifactIndex: Int) -> ProjectArtifactRowKey {
            let artifact = group.artifacts[artifactIndex]
            return ProjectArtifactRowKey(
                id: "project-\(group.id)-artifact-\(artifact.id)",
                groupIndex: groupIndex,
                artifactIndex: artifactIndex,
                groupID: group.id,
                artifactID: artifact.id
            )
        }
    }

    private enum MergedDevStandardRow: Hashable, Identifiable {
        case tool(id: String, index: Int)
        /// A tool from the last scan (#283), indexing the saved rows. Shares the live
        /// row's id, so it turns live in place.
        case savedTool(id: String, index: Int)
        /// The Xcode build folders card, in place of their rows (#480).
        case buildFolders
        /// The same card from the last scan, read only, until the scan lands one.
        case savedBuildFolders
        /// The finished worktrees card, in place of their rows (#483), and the
        /// last scan's until the scan lands one.
        case finishedWorktrees
        case savedFinishedWorktrees
        /// Claude's Cowork VM disk while it can't be removed, with its checkbox off (#545).
        case heldCoworkDisk

        var id: String {
            switch self {
            case .tool(let id, _), .savedTool(let id, _): return "merged-tool-\(id)"
            case .buildFolders, .savedBuildFolders: return "merged-build-folders"
            case .finishedWorktrees, .savedFinishedWorktrees: return "merged-finished-worktrees"
            case .heldCoworkDisk: return "merged-held-cowork-disk"
            }
        }
    }

    @AppStorage(SafetyFilter.devToolsKey) private var filterRaw: String = SafetyFilter.safe.rawValue
    @AppStorage(SortOption.devToolsKey) private var sortRaw: String = SortOption.sizeDesc.rawValue
    /// Settings' Show pull requests from GitHub, and whether its hint in the
    /// git worktrees card was hidden (#530).
    @AppStorage(GitHubPullRequests.userDefaultsKey) private var showsPullRequests = false
    @AppStorage(GitHubPullRequests.hintDismissedKey) private var pullRequestHintDismissed = false

    /// Safe while the Overview has this tab open for a visit, the saved filter otherwise.
    private var currentSafetyFilter: SafetyFilter {
        store.safetyFilter(for: .devTools, saved: SafetyFilter(rawValue: filterRaw) ?? .all)
    }

    /// Picking a filter saves it and ends an Overview visit's Safe.
    private var safetyFilterBinding: Binding<SafetyFilter> {
        Binding(
            get: { currentSafetyFilter },
            set: {
                filterRaw = $0.rawValue
                store.endSafetyFilterVisit()
            }
        )
    }

    private var sortOptionBinding: Binding<SortOption> {
        Binding(
            get: { SortOption(rawValue: sortRaw) ?? .sizeDesc },
            set: { sortRaw = $0.rawValue }
        )
    }

    private var currentSort: SortOption {
        SortOption(rawValue: sortRaw) ?? .sizeDesc
    }

    /// Each pass reads the filter once and hands it down. `currentSafetyFilter`
    /// goes through `@AppStorage`, and reading it per row made every Dev Tools
    /// render read it thousands of times (#190).
    private func groupHasVisibleArtifacts(_ group: ProjectGroup, filter: SafetyFilter) -> Bool {
        group.artifacts.contains { store.showsRow($0, under: filter) }
    }

    private func filteredProjectGroupIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.projectGroups.indices.filter { groupHasVisibleArtifacts(store.projectGroups[$0], filter: filter) }
    }

    /// Live project groups and the last scan's (#283) in one sorted list.
    private func sortedProjectGroupRows() -> [ProjectGroupRowKey] {
        let filter = currentSafetyFilter
        let groups = store.projectGroups
        let saved = lastScanProjectGroups
        var rows = filteredProjectGroupIndices().map { ProjectGroupRowKey.make(group: groups[$0], groupIndex: $0) }
        for index in saved.indices where saved[index].artifacts.contains(where: { filter.matches($0.safetyInfo) }) {
            rows.append(.make(group: saved[index], groupIndex: index, isFromLastScan: true))
        }
        let group: (ProjectGroupRowKey) -> ProjectGroup = { $0.isFromLastScan ? saved[$0.groupIndex] : groups[$0.groupIndex] }
        switch currentSort {
        case .sizeDesc:
            return rows.sorted { group($0).totalBytes > group($1).totalBytes }
        case .sizeAsc:
            return rows.sorted { group($0).totalBytes < group($1).totalBytes }
        case .dateNewest:
            return rows.sorted { groupModified(group($0)) > groupModified(group($1)) }
        case .dateOldest:
            return rows.sorted { groupModified(group($0)) < groupModified(group($1)) }
        case .nameAZ:
            return rows.sorted {
                group($0).displayName.localizedCaseInsensitiveCompare(group($1).displayName) == .orderedAscending
            }
        }
    }

    // MARK: Rows from the last scan (#283)

    /// Saved rows the live lists don't have yet. Read only: nothing here feeds
    /// Select All, the selected count or Clean, which read the live lists.
    private var lastScanTools: [DevTool] {
        let saved = store.lastScanRows.devTools
        guard !saved.isEmpty else { return [] }
        let live = Set(store.devTools.map(\.id))
        return saved.filter { $0.isDetected && !live.contains($0.id) }
    }

    private var lastScanSimulators: [SimulatorDevice] {
        let saved = store.lastScanRows.simulatorDevices
        guard !saved.isEmpty else { return [] }
        let live = Set(store.simulatorDevices.map(\.id)).union(store.runningSimulatorDevices.map(\.id))
        return saved.filter { !live.contains($0.id) }
    }

    private var lastScanRuntimes: [SimulatorRuntime] {
        let saved = store.lastScanRows.simulatorRuntimes
        guard !saved.isEmpty else { return [] }
        let live = Set(store.simulatorRuntimes.map(\.id))
        return saved.filter { !live.contains($0.id) }
    }

    private var lastScanXcodeComponents: [XcodeComponent] {
        let saved = store.lastScanRows.xcodeComponents
        guard !saved.isEmpty else { return [] }
        let live = Set(store.xcodeComponents.map(\.kind))
        return saved.filter { !live.contains($0.kind) }
    }

    private var lastScanProjectGroups: [ProjectGroup] {
        let saved = store.lastScanRows.projectGroups
        guard !saved.isEmpty else { return [] }
        let live = Set(store.projectGroups.map(\.id))
        return saved.filter { !live.contains($0.id) }
    }

    private var hasLastScanRows: Bool {
        !store.lastScanRows.devTools.isEmpty
            || !store.lastScanRows.simulatorDevices.isEmpty
            || !store.lastScanRows.simulatorRuntimes.isEmpty
            || !store.lastScanRows.xcodeComponents.isEmpty
            || !store.lastScanRows.projectGroups.isEmpty
    }

    private func groupModified(_ group: ProjectGroup) -> Date {
        group.artifacts.map(\.lastModified).max() ?? .distantPast
    }

    private func standardToolIndices() -> [Int] {
        Array(store.devTools.indices)
    }

    private func standardToolVisible(_ index: Int, filter: SafetyFilter) -> Bool {
        store.showsRow(store.devTools[index], under: filter)
    }

    private func filteredStandardToolIndices() -> [Int] {
        let filter = currentSafetyFilter
        return standardToolIndices().filter { standardToolVisible($0, filter: filter) }
    }

    private func sortedStandardToolIndices() -> [Int] {
        let ix = filteredStandardToolIndices()
        let tools = store.devTools
        switch currentSort {
        case .sizeDesc:
            return ix.sorted { tools[$0].sizeBytes > tools[$1].sizeBytes }
        case .sizeAsc:
            return ix.sorted { tools[$0].sizeBytes < tools[$1].sizeBytes }
        case .dateNewest:
            return ix.sorted { devToolModified(tools[$0]) > devToolModified(tools[$1]) }
        case .dateOldest:
            return ix.sorted { devToolModified(tools[$0]) < devToolModified(tools[$1]) }
        case .nameAZ:
            return ix.sorted {
                tools[$0].safetyInfo.headline.localizedCaseInsensitiveCompare(tools[$1].safetyInfo.headline) == .orderedAscending
            }
        }
    }

    private var simulatorSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.simulatorDevices.contains { filter.matches($0.safetyInfo) }
            || !visibleRunningSimulators.isEmpty
            || lastScanSimulators.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved simulators by id, in the list's order.
    private func sortedSimulatorRowIDs() -> [UUID] {
        let filter = currentSafetyFilter
        let list = store.simulatorDevices.filter { filter.matches($0.safetyInfo) }
            + lastScanSimulators.filter { filter.matches($0.safetyInfo) }
        let sorted: [SimulatorDevice]
        switch currentSort {
        case .sizeDesc:
            sorted = list.sorted { ($0.sizeOnDisk ?? 0) > ($1.sizeOnDisk ?? 0) }
        case .sizeAsc:
            sorted = list.sorted { ($0.sizeOnDisk ?? 0) < ($1.sizeOnDisk ?? 0) }
        case .dateNewest:
            sorted = list.sorted { ($0.lastBootedAt ?? .distantPast) > ($1.lastBootedAt ?? .distantPast) }
        case .dateOldest:
            sorted = list.sorted { ($0.lastBootedAt ?? .distantPast) < ($1.lastBootedAt ?? .distantPast) }
        case .nameAZ:
            sorted = list.sorted { $0.safetyInfo.headline.localizedCaseInsensitiveCompare($1.safetyInfo.headline) == .orderedAscending }
        }
        return sorted.map(\.id)
    }

    /// Claude's Cowork VM disk while it can't be removed, if the filter shows it.
    private var visibleCoworkHold: CoworkVMImageScanPolicy.Hold? {
        guard let hold = store.coworkVMImageHold, currentSafetyFilter.matches(hold.safetyInfo) else { return nil }
        return hold
    }

    /// Simulators that are not shut down, shown under the ones that can be removed.
    private var visibleRunningSimulators: [SimulatorDevice] {
        let filter = currentSafetyFilter
        return store.runningSimulatorDevices.filter { filter.matches($0.safetyInfo) }
    }

    private func visibleSimulatorIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.simulatorDevices.indices.filter { filter.matches(store.simulatorDevices[$0].safetyInfo) }
    }

    private var runtimeSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.simulatorRuntimes.contains { filter.matches($0.safetyInfo) }
            || lastScanRuntimes.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved runtimes by id, in the list's order.
    private func sortedRuntimeRowIDs() -> [String] {
        let filter = currentSafetyFilter
        let list = store.simulatorRuntimes.filter { filter.matches($0.safetyInfo) }
            + lastScanRuntimes.filter { filter.matches($0.safetyInfo) }
        let sorted: [SimulatorRuntime]
        switch currentSort {
        case .sizeDesc:
            sorted = list.sorted { $0.sizeBytes > $1.sizeBytes }
        case .sizeAsc:
            sorted = list.sorted { $0.sizeBytes < $1.sizeBytes }
        case .dateNewest:
            sorted = list.sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        case .dateOldest:
            sorted = list.sorted { ($0.lastUsedAt ?? .distantPast) < ($1.lastUsedAt ?? .distantPast) }
        case .nameAZ:
            sorted = list.sorted { $0.safetyInfo.headline.localizedCaseInsensitiveCompare($1.safetyInfo.headline) == .orderedAscending }
        }
        return sorted.map(\.id)
    }

    private func visibleRuntimeIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.simulatorRuntimes.indices.filter { filter.matches(store.simulatorRuntimes[$0].safetyInfo) }
    }

    private var xcodeComponentSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.xcodeComponents.contains { filter.matches($0.safetyInfo) }
            || lastScanXcodeComponents.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved components by id, largest first. There is one per kind, so
    /// the list's other orders would change nothing worth the code.
    private func sortedXcodeComponentRowIDs() -> [String] {
        let filter = currentSafetyFilter
        let list = store.xcodeComponents.filter { filter.matches($0.safetyInfo) }
            + lastScanXcodeComponents.filter { filter.matches($0.safetyInfo) }
        return list.sorted { $0.sizeBytes > $1.sizeBytes }.map(\.id)
    }

    private func visibleXcodeComponentIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.xcodeComponents.indices.filter { filter.matches(store.xcodeComponents[$0].safetyInfo) }
    }

    private func mergedStandardRowEntries() -> [MergedDevStandardRow] {
        let tools = sortedStandardToolIndices().filter { !Self.isInCard(store.devTools[$0]) }
        var rows: [MergedDevStandardRow] = tools.map { .tool(id: store.devTools[$0].id, index: $0) }
        let filter = currentSafetyFilter
        let saved = store.lastScanRows.devTools
        let liveIDs = Set(store.devTools.map(\.id))
        for index in saved.indices where saved[index].isDetected && !liveIDs.contains(saved[index].id)
            && filter.matches(saved[index].safetyInfo) && !Self.isInCard(saved[index]) {
            rows.append(.savedTool(id: saved[index].id, index: index))
        }
        // The build folders go in one card (#480): the live one once the scan
        // has any, the last scan's until then.
        let liveBuildFolders = visibleBuildFolderTools()
        let savedBuildFolders = liveBuildFolders.isEmpty ? visibleSavedBuildFolderTools() : []
        if !liveBuildFolders.isEmpty {
            rows.append(.buildFolders)
        } else if !savedBuildFolders.isEmpty {
            rows.append(.savedBuildFolders)
        }
        // The same for the finished worktrees (#483).
        let liveWorktrees = visibleFinishedWorktreeTools()
        let savedWorktrees = liveWorktrees.isEmpty ? visibleSavedFinishedWorktreeTools() : []
        if !liveWorktrees.isEmpty {
            rows.append(.finishedWorktrees)
        } else if !savedWorktrees.isEmpty {
            rows.append(.savedFinishedWorktrees)
        }
        let hold = visibleCoworkHold
        if hold != nil {
            rows.append(.heldCoworkDisk)
        }

        func members(_ e: MergedDevStandardRow) -> [DevTool] {
            switch e {
            case .tool(_, let i): return [store.devTools[i]]
            case .savedTool(_, let i): return [saved[i]]
            case .buildFolders: return liveBuildFolders
            case .savedBuildFolders: return savedBuildFolders
            case .finishedWorktrees: return liveWorktrees
            case .savedFinishedWorktrees: return savedWorktrees
            case .heldCoworkDisk: return []
            }
        }

        func entrySize(_ e: MergedDevStandardRow) -> Int64 {
            switch e {
            case .heldCoworkDisk: return hold?.sizeBytes ?? 0
            case .tool, .savedTool, .buildFolders, .savedBuildFolders, .finishedWorktrees, .savedFinishedWorktrees:
                return members(e).reduce(0) { $0 + $1.sizeBytes }
            }
        }

        func entryDate(_ e: MergedDevStandardRow) -> Date {
            switch e {
            case .heldCoworkDisk: return hold?.lastModified ?? .distantPast
            case .tool, .savedTool, .buildFolders, .savedBuildFolders, .finishedWorktrees, .savedFinishedWorktrees:
                return members(e).map(devToolModified).max() ?? .distantPast
            }
        }

        func entryName(_ e: MergedDevStandardRow) -> String {
            switch e {
            case .buildFolders, .savedBuildFolders: return String(localized: "Xcode build folders")
            case .finishedWorktrees, .savedFinishedWorktrees: return String(localized: "Git worktrees")
            case .tool, .savedTool: return members(e).first?.safetyInfo.headline ?? ""
            case .heldCoworkDisk: return hold?.safetyInfo.headline ?? ""
            }
        }

        switch currentSort {
        case .sizeDesc:
            rows.sort { entrySize($0) > entrySize($1) }
        case .sizeAsc:
            rows.sort { entrySize($0) < entrySize($1) }
        case .dateNewest:
            rows.sort { entryDate($0) > entryDate($1) }
        case .dateOldest:
            rows.sort { entryDate($0) < entryDate($1) }
        case .nameAZ:
            rows.sort { entryName($0).localizedCaseInsensitiveCompare(entryName($1)) == .orderedAscending }
        }
        return rows
    }

    // MARK: Xcode build folders card (#480)

    private static func isBuildFolder(_ tool: DevTool) -> Bool {
        XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName) != nil
    }

    /// A row drawn inside one of the cards instead of on its own.
    private static func isInCard(_ tool: DevTool) -> Bool {
        isBuildFolder(tool) || isFinishedWorktree(tool)
    }

    /// The live build folder rows the filter shows, in the list's order.
    private func visibleBuildFolderTools() -> [DevTool] {
        sortedStandardToolIndices().map { store.devTools[$0] }.filter(Self.isBuildFolder)
    }

    /// The last scan's build folder rows the live list doesn't have yet.
    private func visibleSavedBuildFolderTools() -> [DevTool] {
        let filter = currentSafetyFilter
        return lastScanTools.filter { Self.isBuildFolder($0) && filter.matches($0.safetyInfo) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func buildFolderPart(of tool: DevTool) -> XcodeBuildFolderGroup.Part {
        let gone = XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName)
            .map(XcodeBuildFolderScanPolicy.isProjectGone) ?? false
        return gone ? .projectGone : .projectHere
    }

    /// The card's model, read from the current selection.
    private func buildFolderGroup() -> XcodeBuildFolderGroup? {
        let selected = store.scanSelection.devToolIDs
        return XcodeBuildFolderGroup(members: visibleBuildFolderTools().map {
            .init(id: $0.id, bytes: $0.sizeBytes, isSelected: selected.contains($0.id), part: buildFolderPart(of: $0))
        })
    }

    private func buildFolderTools(in part: XcodeBuildFolderGroup.Part) -> [DevTool] {
        visibleBuildFolderTools().filter { buildFolderPart(of: $0) == part }
    }

    private func apply(_ change: XcodeBuildFolderGroup.Change) {
        for id in change.select { store.setDevToolSelected(id: id, isSelected: true) }
        for id in change.deselect { store.setDevToolSelected(id: id, isSelected: false) }
    }

    /// The card opens and closes at once, with no animation. The list
    /// animates inserted rows its own way, fading them in and sliding them up
    /// from below, which read as a cut opening in the card rather than the box
    /// growing, and SwiftUI offers no way to change it.
    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private func toggleBuildFoldersExpanded() {
        withoutAnimation { buildFoldersExpanded.toggle() }
    }

    private func toggleBuildFolderPartExpanded(_ part: XcodeBuildFolderGroup.Part) {
        withoutAnimation {
            if expandedBuildFolderParts.contains(part) {
                expandedBuildFolderParts.remove(part)
            } else {
                expandedBuildFolderParts.insert(part)
            }
        }
    }

    /// Resolves a group by identity rather than by position.
    ///
    /// The row helpers below are read from closures that SwiftUI re-invokes on its own
    /// schedule — `ScanSelectionScope` exists precisely so a selection change re-renders
    /// the checkbox without rebuilding the whole list. A rescan replaces `projectGroups`
    /// wholesale, so a position captured when the row was first built can point past the
    /// end of the new array by the time such a closure runs. Identity survives that;
    /// a position does not.
    private func projectGroupIndex(forID id: String) -> Int? {
        store.projectGroups.firstIndex { $0.id == id }
    }

    private func eligibleArtifactIndices(forGroupID id: String) -> [Int] {
        guard let gi = projectGroupIndex(forID: id) else { return [] }
        return eligibleArtifactIndices(forGroupIndex: gi)
    }

    private func projectSelectTriState(forGroupID id: String) -> SelectAllTriState {
        guard let gi = projectGroupIndex(forID: id) else { return .none }
        return projectSelectTriState(forGroupIndex: gi)
    }

    private func toggleProjectEligibleSelection(groupID id: String) {
        guard let gi = projectGroupIndex(forID: id) else { return }
        toggleProjectEligibleSelection(groupIndex: gi)
    }

    private func eligibleArtifactIndices(forGroupIndex gi: Int) -> [Int] {
        // Defence in depth: the id-addressed entry points above are the supported route,
        // but a stale index must degrade to an empty result rather than trap.
        guard store.projectGroups.indices.contains(gi) else { return [] }
        let g = store.projectGroups[gi]
        let filter = currentSafetyFilter
        return g.artifacts.indices.filter { store.showsRow(g.artifacts[$0], under: filter) }
    }

    private func projectSelectTriState(forGroupIndex gi: Int) -> SelectAllTriState {
        let eligible = eligibleArtifactIndices(forGroupIndex: gi)
        guard !eligible.isEmpty, store.projectGroups.indices.contains(gi) else { return .none }

        let g = store.projectGroups[gi]
        let selectedIDs = store.scanSelection.artifactIDs
        let selectedCount = eligible.filter { selectedIDs.contains(g.artifacts[$0].id) }.count
        if selectedCount == 0 { return .none }
        if selectedCount == eligible.count { return .all }
        return .mixed
    }

    private func toggleProjectEligibleSelection(groupIndex gi: Int) {
        let eligible = eligibleArtifactIndices(forGroupIndex: gi)
        guard !eligible.isEmpty, store.projectGroups.indices.contains(gi) else { return }
        let group = store.projectGroups[gi]
        let selectedIDs = store.scanSelection.artifactIDs
        let allOn = eligible.allSatisfy { selectedIDs.contains(group.artifacts[$0].id) }
        let newVal = !allOn
        for ai in eligible {
            store.setProjectArtifactSelected(groupIndex: gi, artifactIndex: ai, isSelected: newVal)
        }
    }

    private func sortedVisibleArtifactIndices(forGroup gi: Int) -> [Int] {
        guard store.projectGroups.indices.contains(gi) else { return [] }
        let g = store.projectGroups[gi]
        let raw = eligibleArtifactIndices(forGroupIndex: gi)
        switch currentSort {
        case .sizeDesc:
            return raw.sorted { g.artifacts[$0].sizeBytes > g.artifacts[$1].sizeBytes }
        case .sizeAsc:
            return raw.sorted { g.artifacts[$0].sizeBytes < g.artifacts[$1].sizeBytes }
        case .dateNewest:
            return raw.sorted { g.artifacts[$0].lastModified > g.artifacts[$1].lastModified }
        case .dateOldest:
            return raw.sorted { g.artifacts[$0].lastModified < g.artifacts[$1].lastModified }
        case .nameAZ:
            return raw.sorted {
                g.artifacts[$0].safetyInfo.headline.localizedCaseInsensitiveCompare(g.artifacts[$1].safetyInfo.headline) == .orderedAscending
            }
        }
    }

    private func toolShowsUncommitted(_ tool: DevTool) -> Bool {
        tool.standardizedPaths.contains { store.devToolRepoStatusByPath[$0] == .dirty }
    }

    private func eligibleProjectArtifactPairs() -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        let filter = currentSafetyFilter
        for gi in filteredProjectGroupIndices() {
            for ai in store.projectGroups[gi].artifacts.indices {
                guard store.showsRow(store.projectGroups[gi].artifacts[ai], under: filter) else { continue }
                pairs.append((gi, ai))
            }
        }
        return pairs
    }

    private enum SelectAllKey: Hashable {
        case tool(String)
        case artifact(groupID: String, artifactID: String)
        case simulator(UUID)
        case runtime(String)
        case xcodeComponent(String)
    }

    /// Every visible row in one list, so Select All treats tools, project artifacts
    /// and simulators alike: safe ones first on the All filter.
    private var selectAll: SafeFirstSelectAll<SelectAllKey> {
        let sel = store.scanSelection
        var entries: [SafeFirstSelectAll<SelectAllKey>.Entry] = []
        for ti in filteredStandardToolIndices() {
            let tool = store.devTools[ti]
            entries.append(.init(
                key: .tool(tool.id),
                isSafe: tool.safetyInfo.level == .safe,
                isSelected: sel.devToolIDs.contains(tool.id),
                bytes: tool.sizeBytes
            ))
        }
        for (gi, ai) in eligibleProjectArtifactPairs() {
            let group = store.projectGroups[gi]
            let artifact = group.artifacts[ai]
            entries.append(.init(
                key: .artifact(groupID: group.id, artifactID: artifact.id),
                isSafe: artifact.safetyInfo.level == .safe,
                isSelected: sel.artifactIDs.contains(artifact.id),
                bytes: artifact.sizeBytes
            ))
        }
        for si in visibleSimulatorIndices() {
            let device = store.simulatorDevices[si]
            entries.append(.init(
                key: .simulator(device.id),
                isSafe: device.safetyInfo.level == .safe,
                isSelected: sel.simulatorIDs.contains(device.id),
                bytes: device.sizeOnDisk ?? 0
            ))
        }
        for ri in visibleRuntimeIndices() {
            let runtime = store.simulatorRuntimes[ri]
            entries.append(.init(
                key: .runtime(runtime.id),
                isSafe: runtime.safetyInfo.level == .safe,
                isSelected: sel.simulatorRuntimeIDs.contains(runtime.id),
                bytes: runtime.sizeBytes
            ))
        }
        for ci in visibleXcodeComponentIndices() {
            let component = store.xcodeComponents[ci]
            entries.append(.init(
                key: .xcodeComponent(component.id),
                isSafe: component.safetyInfo.level == .safe,
                isSelected: sel.xcodeComponentIDs.contains(component.id),
                bytes: component.sizeBytes
            ))
        }
        return SafeFirstSelectAll(entries: entries, filter: currentSafetyFilter)
    }

    private func applySelectAll(_ change: SafeFirstSelectAll<SelectAllKey>.Change) {
        for key in change.select { setSelected(key, true) }
        for key in change.deselect { setSelected(key, false) }
    }

    private func setSelected(_ key: SelectAllKey, _ isSelected: Bool) {
        switch key {
        case .tool(let id):
            store.setDevToolSelected(id: id, isSelected: isSelected)
        case .artifact(let groupID, let artifactID):
            store.setProjectArtifactSelected(groupID: groupID, artifactID: artifactID, isSelected: isSelected)
        case .simulator(let id):
            store.setSimulatorDeviceSelected(id: id, isSelected: isSelected)
        case .runtime(let id):
            store.setSimulatorRuntimeSelected(id: id, isSelected: isSelected)
        case .xcodeComponent(let id):
            store.setXcodeComponentSelected(id: id, isSelected: isSelected)
        }
    }

    private func developerSafetySnapshotsForChipRow() -> [SafetyInfo] {
        var infos: [SafetyInfo] = store.devTools.filter(\.isDetected).map(\.safetyInfo)
        for group in store.projectGroups {
            for art in group.artifacts {
                infos.append(art.safetyInfo)
            }
        }
        for sim in store.simulatorDevices {
            infos.append(sim.safetyInfo)
        }
        for runtime in store.simulatorRuntimes {
            infos.append(runtime.safetyInfo)
        }
        for component in store.xcodeComponents {
            infos.append(component.safetyInfo)
        }
        // The held Cowork disk is a row the filter shows, so its chip counts it,
        // though the header's recoverable total doesn't (#545).
        if let hold = store.coworkVMImageHold {
            infos.append(hold.safetyInfo)
        }
        // Rows from the last scan count in the chips, so a filter never looks
        // empty while they show (#283).
        infos += lastScanTools.map(\.safetyInfo)
        infos += lastScanSimulators.map(\.safetyInfo)
        infos += lastScanRuntimes.map(\.safetyInfo)
        infos += lastScanXcodeComponents.map(\.safetyInfo)
        infos += lastScanProjectGroups.flatMap(\.artifacts).map(\.safetyInfo)
        return infos
    }

    private var chipCounts: [SafetyFilter: Int] {
        let infos = developerSafetySnapshotsForChipRow()
        var d: [SafetyFilter: Int] = [:]
        for filter in SafetyFilter.allCases {
            d[filter] = infos.filter { filter.matches($0) }.count
        }
        return d
    }

    private var developerListEmpty: Bool {
        !store.hasLiveDevToolsRows && !hasLastScanRows
    }

    private var showsDeveloperListContent: Bool {
        !developerListEmpty && !nothingMatchesFilter
    }

    private func isDevToolMetadataPending(_ tool: DevTool) -> Bool {
        if store.pendingDevToolSizeIDs.contains(tool.id) { return true }
        guard store.isEnrichingDeveloper else { return false }
        return tool.standardizedPaths.contains { store.devToolRepoStatusByPath[$0] == nil }
    }

    private func isArtifactMetadataPending(_ artifact: ProjectCacheArtifact) -> Bool {
        store.isEnrichingDeveloper && artifact.gitStatus == .unknown
    }

    private func isSimulatorMetadataPending(_ device: SimulatorDevice) -> Bool {
        store.isEnrichingDeveloper && device.sizeOnDisk == nil
    }

    private var nothingMatchesFilter: Bool {
        mergedStandardRowEntries().isEmpty
            && !simulatorSectionVisible
            && !runtimeSectionVisible
            && !xcodeComponentSectionVisible
            && sortedProjectGroupRows().isEmpty
    }

    /// Row counts mirror the dev tools list + chip aggregates (detected tools + all project artifacts),
    /// excluding items tagged `.unknown` since they are hidden from display.
    private var developerTotalRowCount: Int {
        store.devTools.filter { $0.isDetected && $0.safetyInfo.level != .unknown }.count +
            store.simulatorDevices.filter { $0.safetyInfo.level != .unknown }.count +
            store.simulatorRuntimes.filter { $0.safetyInfo.level != .unknown }.count +
            store.xcodeComponents.filter { $0.safetyInfo.level != .unknown }.count +
            store.projectGroups.reduce(0) { sum, group in
                sum + group.artifacts.filter { $0.safetyInfo.level != .unknown }.count
            }
    }

    var body: some View {
        Group {
            if usesExternalScrollContainer {
                externalScrollBody
            } else {
                standardBody
            }
        }
        .background(AppColors.surfaceBase)
        .sheet(isPresented: $showsProjectScanIssues) {
            ProjectScanIssuesSheet(issues: store.projectScanIssues)
        }
        .scanListKeyboard(
            keyboard,
            rows: keyboardRows,
            actions: keyboardActions,
            isBlocked: { [store] in showsProjectScanIssues || store.isShowingReviewOrCleaning || store.isAnotherSheetOpen }
        )
    }

    /// The rows the keys walk, in the order the list draws them.
    private var keyboardRows: [[DevRowKey]] {
        var keys: [DevRowKey] = []
        for entry in mergedStandardRowEntries() {
            switch entry {
            case .tool(let id, _), .savedTool(let id, _):
                keys.append(.tool(id))
            case .savedBuildFolders:
                keys.append(.buildFolders)
            case .buildFolders:
                keys.append(.buildFolders)
                guard buildFoldersExpanded, let group = buildFolderGroup() else { continue }
                for part in group.parts {
                    keys.append(.buildFolderPart(part))
                    if expandedBuildFolderParts.contains(part) {
                        keys += group.members(in: part).map { .tool($0.id) }
                    }
                }
            case .savedFinishedWorktrees:
                keys.append(.finishedWorktrees)
            case .finishedWorktrees:
                keys.append(.finishedWorktrees)
                guard finishedWorktreesExpanded else { continue }
                // Build folder lines have no checkbox, so the keys skip them.
                // In the card's order: grouped by pull request state (#530).
                keys += Self.groupedByState(visibleFinishedWorktreeTools()).flatMap(\.tools).map { .tool($0.id) }
            case .heldCoworkDisk:
                keys.append(.heldCoworkDisk)
            }
        }
        if simulatorSectionVisible {
            keys += sortedSimulatorRowIDs().map(DevRowKey.simulator)
            keys += visibleRunningSimulators.map { .simulator($0.id) }
        }
        if runtimeSectionVisible {
            keys += sortedRuntimeRowIDs().map(DevRowKey.runtime)
        }
        if xcodeComponentSectionVisible {
            keys += sortedXcodeComponentRowIDs().map(DevRowKey.component)
        }
        for row in sortedProjectGroupRows() {
            let gi = row.groupIndex
            if row.isFromLastScan {
                let saved = lastScanProjectGroups
                if saved.indices.contains(gi) { keys.append(.project(saved[gi].id)) }
            } else if store.projectGroups.indices.contains(gi) {
                let group = store.projectGroups[gi]
                keys.append(.project(group.id))
                if sortedVisibleArtifactIndices(forGroup: gi).count > 1, expandedProjectRoots.contains(group.id) {
                    keys += sortedVisibleArtifactIndices(forGroup: gi).map {
                        .artifact(group: group.id, artifact: group.artifacts[$0].id)
                    }
                }
            }
        }
        return keys.map { [$0] }
    }

    /// What the keys do to each kind of row (#96). Simulators, runtimes and Xcode
    /// components are deleted permanently, so ⌘⌫ refuses them; they can still be
    /// ticked and cleaned with Clean Selected, whose sheet says so. A project's
    /// folders can be ticked from its header or individually.
    private var keyboardActions: ScanListKeyActions<DevRowKey> {
        let store = store
        let savedTools = lastScanTools
        let savedSimulators = lastScanSimulators
        let savedRuntimes = lastScanRuntimes
        let savedComponents = lastScanXcodeComponents
        let savedGroups = lastScanProjectGroups

        func tool(_ id: String) -> DevTool? {
            store.devTools.first { $0.id == id } ?? savedTools.first { $0.id == id }
        }
        func simulator(_ id: UUID) -> SimulatorDevice? {
            store.simulatorDevices.first { $0.id == id }
                ?? store.runningSimulatorDevices.first { $0.id == id }
                ?? savedSimulators.first { $0.id == id }
        }
        func runtime(_ id: String) -> SimulatorRuntime? {
            store.simulatorRuntimes.first { $0.id == id } ?? savedRuntimes.first { $0.id == id }
        }
        func component(_ id: String) -> XcodeComponent? {
            store.xcodeComponents.first { $0.id == id } ?? savedComponents.first { $0.id == id }
        }
        func group(_ id: String) -> ProjectGroup? {
            store.projectGroups.first { $0.id == id } ?? savedGroups.first { $0.id == id }
        }
        func artifact(_ groupID: String, _ artifactID: String) -> ProjectCacheArtifact? {
            store.projectGroups.first { $0.id == groupID }?.artifacts.first { $0.id == artifactID }
        }
        func locations(_ key: DevRowKey) -> [URL] {
            switch key {
            case .tool(let id):
                guard let tool = tool(id) else { return [] }
                return zip(tool.paths, tool.standardizedPaths)
                    .sorted { (tool.pathSizeBytesByPath[$0.1] ?? 0) > (tool.pathSizeBytesByPath[$1.1] ?? 0) }
                    .map(\.0)
            case .simulator(let id): return simulator(id).map { [$0.folderURL] } ?? []
            case .runtime(let id): return runtime(id).map { [$0.locationURL] } ?? []
            case .component(let id): return component(id).map { [$0.assetURL] } ?? []
            case .project(let id): return group(id).map { [$0.rootPath] } ?? []
            case .artifact(let groupID, let artifactID): return artifact(groupID, artifactID).map { [$0.path] } ?? []
            case .buildFolders:
                let live = visibleBuildFolderTools()
                return (live.isEmpty ? visibleSavedBuildFolderTools() : live).flatMap(\.paths)
            case .buildFolderPart(let part): return buildFolderTools(in: part).flatMap(\.paths)
            case .finishedWorktrees:
                let live = visibleFinishedWorktreeTools()
                return (live.isEmpty ? visibleSavedFinishedWorktreeTools() : live).flatMap(\.paths)
            case .heldCoworkDisk: return store.coworkVMImageHold.map { [$0.image] } ?? []
            }
        }

        return ScanListKeyActions(
            toggle: { key in
                switch key {
                case .tool(let id):
                    guard store.devTools.contains(where: { $0.id == id && $0.isDetected }) else { return false }
                    store.setDevToolSelected(id: id, isSelected: !store.scanSelection.devToolIDs.contains(id))
                case .simulator(let id):
                    guard store.simulatorDevices.contains(where: { $0.id == id }) else { return false }
                    store.setSimulatorDeviceSelected(id: id, isSelected: !store.scanSelection.simulatorIDs.contains(id))
                case .runtime(let id):
                    guard store.simulatorRuntimes.contains(where: { $0.id == id }) else { return false }
                    store.setSimulatorRuntimeSelected(id: id, isSelected: !store.scanSelection.simulatorRuntimeIDs.contains(id))
                case .component(let id):
                    guard store.xcodeComponents.contains(where: { $0.id == id }) else { return false }
                    store.setXcodeComponentSelected(id: id, isSelected: !store.scanSelection.xcodeComponentIDs.contains(id))
                case .project(let id):
                    guard !eligibleArtifactIndices(forGroupID: id).isEmpty else { return false }
                    toggleProjectEligibleSelection(groupID: id)
                case .artifact(let groupID, let artifactID):
                    guard artifact(groupID, artifactID) != nil else { return false }
                    store.setProjectArtifactSelected(groupID: groupID, artifactID: artifactID,
                        isSelected: !store.scanSelection.artifactIDs.contains(artifactID))
                case .buildFolders:
                    guard let group = buildFolderGroup() else { return false }
                    apply(group.toggled())
                case .buildFolderPart(let part):
                    guard let group = buildFolderGroup(), !group.members(in: part).isEmpty else { return false }
                    apply(group.toggled(part: part))
                case .finishedWorktrees:
                    guard let group = finishedWorktreeGroup() else { return false }
                    apply(group.toggled())
                case .heldCoworkDisk:
                    // Never selected: it can't be removed until Claude is quit (#545).
                    return false
                }
                return true
            },
            trash: { key in
                switch key {
                case .tool(let id): return store.presentKeyboardDeletionSheet(.devTool(id: id))
                case .artifact(_, let artifactID): return store.presentKeyboardDeletionSheet(.artifact(id: artifactID))
                case .project(let id):
                    guard let gi = projectGroupIndex(forID: id) else { return false }
                    let visible = sortedVisibleArtifactIndices(forGroup: gi)
                    guard visible.count == 1 else { return false }
                    return store.presentKeyboardDeletionSheet(.artifact(id: store.projectGroups[gi].artifacts[visible[0]].id))
                case .simulator, .runtime, .component: return false
                // Never offered while it is held (#545).
                case .heldCoworkDisk: return false
                // Several folders at once go through Clean Selected and its sheet.
                case .buildFolders, .buildFolderPart, .finishedWorktrees: return false
                }
            },
            previewURL: { locations($0).first },
            copyURLs: locations,
            // Saved rows from the last scan count: a filter that hides one
            // clears the highlight rather than handing it on.
            stillExists: { key in
                switch key {
                case .tool(let id): return tool(id) != nil
                case .simulator(let id): return simulator(id) != nil
                case .runtime(let id): return runtime(id) != nil
                case .component(let id): return component(id) != nil
                case .project(let id): return group(id) != nil
                case .artifact(let groupID, let artifactID): return artifact(groupID, artifactID) != nil
                case .buildFolders: return !visibleBuildFolderTools().isEmpty || !visibleSavedBuildFolderTools().isEmpty
                case .buildFolderPart(let part): return !buildFolderTools(in: part).isEmpty
                case .finishedWorktrees:
                    return !visibleFinishedWorktreeTools().isEmpty || !visibleSavedFinishedWorktreeTools().isEmpty
                // In the results whatever the filter, so hiding it clears the
                // highlight instead of handing it to another row.
                case .heldCoworkDisk: return store.coworkVMImageHold != nil
                }
            },
            parent: { key in
                switch key {
                case .artifact(let groupID, _): return .project(groupID)
                case .buildFolderPart: return .buildFolders
                case .tool(let id):
                    // A build folder's row sits in its part of the card, and a
                    // finished worktree's in its card.
                    guard let tool = store.devTools.first(where: { $0.id == id }) else { return nil }
                    if Self.isFinishedWorktree(tool) { return .finishedWorktrees }
                    guard Self.isBuildFolder(tool) else { return nil }
                    return .buildFolderPart(buildFolderPart(of: tool))
                case .simulator, .runtime, .component, .project, .buildFolders, .finishedWorktrees, .heldCoworkDisk:
                    return nil
                }
            },
            expand: { key in
                switch key {
                case .project(let id):
                    guard let gi = projectGroupIndex(forID: id),
                          sortedVisibleArtifactIndices(forGroup: gi).count > 1, !expandedProjectRoots.contains(id)
                    else { return false }
                    toggleProjectExpanded(id)
                case .buildFolders:
                    guard !buildFoldersExpanded, !visibleBuildFolderTools().isEmpty else { return false }
                    toggleBuildFoldersExpanded()
                case .buildFolderPart(let part):
                    guard !expandedBuildFolderParts.contains(part) else { return false }
                    toggleBuildFolderPartExpanded(part)
                case .finishedWorktrees:
                    guard !finishedWorktreesExpanded, !visibleFinishedWorktreeTools().isEmpty else { return false }
                    toggleFinishedWorktreesExpanded()
                case .tool(let id):
                    guard !expandedFinishedWorktrees.contains(id), finishedWorktreeHasBuildFolders(id) else { return false }
                    toggleFinishedWorktreeExpanded(id)
                case .simulator, .runtime, .component, .artifact, .heldCoworkDisk: return false
                }
                return true
            },
            collapse: { key in
                switch key {
                case .project(let id):
                    guard expandedProjectRoots.contains(id) else { return false }
                    toggleProjectExpanded(id)
                case .buildFolders:
                    guard buildFoldersExpanded else { return false }
                    toggleBuildFoldersExpanded()
                case .buildFolderPart(let part):
                    guard expandedBuildFolderParts.contains(part) else { return false }
                    toggleBuildFolderPartExpanded(part)
                case .finishedWorktrees:
                    guard finishedWorktreesExpanded else { return false }
                    toggleFinishedWorktreesExpanded()
                case .tool(let id):
                    guard expandedFinishedWorktrees.contains(id) else { return false }
                    toggleFinishedWorktreeExpanded(id)
                case .simulator, .runtime, .component, .artifact, .heldCoworkDisk: return false
                }
                return true
            }
        )
    }

    private func highlightAction(_ key: DevRowKey) -> () -> Void {
        { [keyboard] in keyboard.highlight(key) }
    }

    private var standardBody: some View {
        VStack(spacing: 0) {
            if !isAwaitingFirstScan {
                scanControlsChrome
            }
            scanListStack
        }
    }

    private var externalScrollBody: some View {
        // Controls and the Select All row sit above the list as opaque chrome; the
        // list cuts off cleanly at its own edge with no scroll-edge blur, matching
        // the App Uninstaller tab.
        VStack(spacing: 0) {
            if !isAwaitingFirstScan {
                fixedScanTabHeader
                selectAllRowChrome
            }
            scanListStack
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// No cache scan has finished this session and nothing has landed yet: the
    /// filters, Select All and sort have nothing to act on, so the tab shows only
    /// its status.
    private var isAwaitingFirstScan: Bool {
        store.isAwaitingFirstDevToolsScan && !hasLastScanRows
    }

    private var scanStatus: some View {
        ScanStatusPlaceholder(
            status: store.scanWaitStatus(for: .cachesAndDevTools, isScanning: isLoading),
            copy: .devTools
        )
    }

    /// Filter chips — fixed above the scroll edge; page title lives in the parent column header.
    private var fixedScanTabHeader: some View {
        filterToolbarChrome
    }

    private var filterToolbarChrome: some View {
        SafetyFilterChipRow(safetyFilter: safetyFilterBinding, chipCounts: chipCounts)
            .padding(.horizontal, AppDetailPageLayout.horizontalInset)
    }

    /// Bottom edge of the blur zone — list rows fade under this row only.
    private var selectAllRowChrome: some View {
        // Scoped so the tri-state updates on selection without re-rendering the
        // container (which would revert list scroll).
        ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
            HStack(alignment: .bottom) {
                SafeFirstSelectAllControl(model: selectAll, apply: applySelectAll)
                Spacer()
                if !store.projectScanIssues.isEmpty {
                    Button {
                        showsProjectScanIssues = true
                    } label: {
                        Label("Folders needing attention (\(store.projectScanIssues.count))", systemImage: "exclamationmark.circle")
                    }
                    .buttonStyle(.purge(.secondary, size: .small))
                }
                AppSortMenu(selection: sortOptionBinding)
            }
            .scanTabSelectAllRowLayout()
        }
    }

    private var scanControlsChrome: some View {
        VStack(spacing: 0) {
            filterToolbarChrome
            selectAllRowChrome
        }
    }

    private var scanListStack: some View {
        ZStack {
            scanListOrPlaceholder

            if store.isDeleting && showsDeveloperListContent && !store.isInteractiveSafeCleanupInProgress
                && store.manualDeletionSession == nil {
                CleaningOverlay()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var scanListOrPlaceholder: some View {
        if developerListEmpty {
            if isLoading || isAwaitingFirstScan {
                scanStatus
            } else {
                placeholderNoData
            }
        } else if nothingMatchesFilter {
            if isLoading {
                scanStatus
            } else {
                emptyFilterState
            }
        } else {
            developerListOnly
        }
    }

    private var placeholderNoData: some View {
        VStack(spacing: AppStyle.Spacing.xSmall) {
            Text("No dev tool folders surfaced yet.")
                .font(AppStyle.Typography.headline)
            Text(scanPhase == .completed ? LocalizedStringKey("Your Mac is looking clean. Check back later.") : LocalizedStringKey("Run a scan after adding projects or tool-generated folders."))
                .foregroundStyle(AppColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum DeveloperListRowID: Hashable {
        case tool(String)
        case buildFolders
        case finishedWorktrees
        case heldCoworkDisk
        case simulators
        case runtimes
        case xcodeComponents
        case projects
    }

    /// Scroll to real content: even a zero-height anchor occupies a native List row.
    private var firstDeveloperListRowID: DeveloperListRowID? {
        switch mergedStandardRowEntries().first {
        case .tool(let id, _): return .tool(id)
        case .buildFolders, .savedBuildFolders: return .buildFolders
        case .finishedWorktrees, .savedFinishedWorktrees: return .finishedWorktrees
        // The held Cowork disk often sorts first (10 GB), so it has an id of its
        // own: skipping it would scroll every standard row out of view (#545).
        case .heldCoworkDisk: return .heldCoworkDisk
        // A saved row is never scrolled to, as before.
        case .savedTool, nil: break
        }
        if simulatorSectionVisible { return .simulators }
        if runtimeSectionVisible { return .runtimes }
        if xcodeComponentSectionVisible { return .xcodeComponents }
        if !sortedProjectGroupRows().isEmpty || store.isScanningProjects { return .projects }
        return nil
    }

    private var developerListOnly: some View {
        ScrollViewReader { proxy in
            developerListContent
                .onChange(of: scanPhase) { newPhase in
                    // A new scan just finished populating the list.
                    guard newPhase == .completed, let firstRowID = firstDeveloperListRowID else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(firstRowID, anchor: .top)
                    }
                }
        }
    }

    private var developerListContent: some View {
        List {
            ForEach(mergedStandardRowEntries()) { entry in
                switch entry {
                case .tool(let entryID, let index):
                    if store.devTools.indices.contains(index), store.devTools[index].id == entryID {
                    let tool = store.devTools[index]
                    let toolID = tool.id
                    ScanSelectionScope(
                        selection: store.scanSelection,
                        isSelected: { $0.devToolIDs.contains(toolID) }
                    ) { selected in
                        ScanResultRow(
                            isSelected: selected,
                            onToggle: {
                                store.setDevToolSelected(
                                    id: toolID,
                                    isSelected: !store.scanSelection.devToolIDs.contains(toolID)
                                )
                            },
                            primaryLabel: tool.safetyInfo.headline,
                            formattedSize: tool.formattedSize,
                            safetyInfo: tool.safetyInfo,
                            brandIcon: .devTool(tool),
                            detailCaption: nil,
                            reinstallSafety: tool.reinstallSafety,
                            showUncommittedRepoChanges: !isDevToolMetadataPending(tool) && toolShowsUncommitted(tool),
                            onExcludeFromScans: { store.excludeFromScans(tool) },
                            revealLocations: {
                                // `standardizedPaths` is precomputed and parallel to `paths`,
                                // and is the key `pathSizeBytesByPath` uses.
                                zip(tool.paths, tool.standardizedPaths).map { path, key in
                                    ScanRowLocation(
                                        url: path,
                                        sizeBytes: tool.pathSizeBytesByPath[key]
                                            ?? (tool.paths.count == 1 ? tool.sizeBytes : nil)
                                    )
                                }
                            },
                            isMetadataPending: isDevToolMetadataPending(tool),
                            onHighlight: highlightAction(.tool(toolID))
                        )
                    }
                    .scanListRow(DevRowKey.tool(toolID), in: keyboard)
                    .disabled(!tool.isDetected)
                    .opacity(tool.isDetected ? 1 : 0.45)
                    .id(DeveloperListRowID.tool(toolID))
                    .listRowInsets(ScanListRowInsets.standard)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .transition(rowInsertionTransition)
                    }
                case .savedTool(let entryID, let index):
                    let saved = store.lastScanRows.devTools
                    if saved.indices.contains(index), saved[index].id == entryID {
                        let tool = saved[index]
                        ScanResultRow(
                            isSelected: false,
                            primaryLabel: tool.safetyInfo.headline,
                            formattedSize: tool.formattedSize,
                            safetyInfo: tool.safetyInfo,
                            brandIcon: .devTool(tool),
                            reinstallSafety: tool.reinstallSafety,
                            revealLocations: {
                                zip(tool.paths, tool.standardizedPaths).map { path, key in
                                    ScanRowLocation(
                                        url: path,
                                        sizeBytes: tool.pathSizeBytesByPath[key]
                                            ?? (tool.paths.count == 1 ? tool.sizeBytes : nil)
                                    )
                                }
                            },
                            isFromLastScan: true,
                            onHighlight: highlightAction(.tool(tool.id))
                        )
                        .scanListRow(DevRowKey.tool(tool.id), in: keyboard)
                        .id(DeveloperListRowID.tool(tool.id))
                        .listRowInsets(ScanListRowInsets.standard)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(rowInsertionTransition)
                    }
                case .buildFolders:
                    // A list row each, so opening a part inserts rows and
                    // nothing above them moves (#480).
                    let tools = visibleBuildFolderTools()
                    let rows = buildFolderListRows(tools: tools)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let slice = XcodeBuildFolderCardSlice.at(index, of: rows.count)
                        buildFolderListRowView(row, tools: tools)
                            .modifier(XcodeBuildFolderCardChrome(slice: slice))
                            .id(row.isHeader ? AnyHashable(DeveloperListRowID.buildFolders) : AnyHashable(row.id))
                            .listRowInsets(XcodeBuildFolderCardSlice.listInsets)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(row.isHeader || row.isFooter ? rowInsertionTransition : .identity)
                    }
                case .savedBuildFolders:
                    lastScanBuildFolderCard
                        .id(DeveloperListRowID.buildFolders)
                        .listRowInsets(ScanListRowInsets.standard)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(rowInsertionTransition)
                case .finishedWorktrees:
                    // Drawn like the build folders card (#483).
                    let tools = visibleFinishedWorktreeTools()
                    let rows = finishedWorktreeListRows(tools: tools)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let slice = XcodeBuildFolderCardSlice.at(index, of: rows.count)
                        finishedWorktreeListRowView(row, tools: tools)
                            .modifier(XcodeBuildFolderCardChrome(slice: slice))
                            .id(row.isHeader ? AnyHashable(DeveloperListRowID.finishedWorktrees) : AnyHashable(row.id))
                            .listRowInsets(XcodeBuildFolderCardSlice.listInsets)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(row.isHeader || row.isFooter ? rowInsertionTransition : .identity)
                    }
                case .savedFinishedWorktrees:
                    lastScanFinishedWorktreeCard
                        .id(DeveloperListRowID.finishedWorktrees)
                        .listRowInsets(ScanListRowInsets.standard)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(rowInsertionTransition)
                case .heldCoworkDisk:
                    // The offered row with its checkbox off: the disk is listed so
                    // its space is accounted for, and offered only once Claude is
                    // quit and nothing uses it (#545).
                    if let hold = visibleCoworkHold {
                        ScanResultRow(
                            isSelected: false,
                            primaryLabel: hold.safetyInfo.headline,
                            formattedSize: hold.formattedSize,
                            safetyInfo: hold.safetyInfo,
                            brandIcon: .glyph(slug: "anthropic", fallbackSymbol: "externaldrive"),
                            revealLocations: {
                                [ScanRowLocation(url: hold.image, sizeBytes: hold.sizeBytes)]
                            },
                            allowsBulkSelection: false,
                            hold: ScanRowHold(badge: hold.caption, detail: hold.detail),
                            onHighlight: highlightAction(.heldCoworkDisk)
                        )
                        .scanListRow(DevRowKey.heldCoworkDisk, in: keyboard)
                        .id(DeveloperListRowID.heldCoworkDisk)
                        .listRowInsets(ScanListRowInsets.standard)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(rowInsertionTransition)
                    }
                }
            }

            if simulatorSectionVisible {
                Group {
                    iosSimulatorsSectionHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(sortedSimulatorRowIDs(), id: \.self) { deviceID in
                        if let device = store.simulatorDevices.first(where: { $0.id == deviceID }) {
                            ScanSelectionScope(
                                selection: store.scanSelection,
                                isSelected: { $0.simulatorIDs.contains(device.id) }
                            ) { selected in
                                ScanResultRow(
                                    isSelected: selected,
                                    onToggle: {
                                        store.setSimulatorDeviceSelected(
                                            id: device.id,
                                            isSelected: !store.scanSelection.simulatorIDs.contains(device.id)
                                        )
                                    },
                                    primaryLabel: device.safetyInfo.headline,
                                    formattedSize: device.formattedSize,
                                    safetyInfo: device.safetyInfo,
                                    brandIcon: .sfSymbol("ipad.and.iphone"),
                                    detailCaption: nil,
                                    reinstallSafety: .notApplicable,
                                    showUncommittedRepoChanges: false,
                                    onExcludeFromScans: { store.excludeFromScans(device) },
                                    revealLocations: {
                                        [ScanRowLocation(url: device.folderURL, sizeBytes: device.sizeOnDisk)]
                                    },
                                    allowsBulkSelection: true,
                                    isMetadataPending: isSimulatorMetadataPending(device),
                                    usesCompactExplanation: true,
                                    onHighlight: highlightAction(.simulator(device.id))
                                )
                            }
                            .scanListRow(DevRowKey.simulator(device.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        } else if let device = lastScanSimulators.first(where: { $0.id == deviceID }) {
                            ScanResultRow(
                                isSelected: false,
                                primaryLabel: device.safetyInfo.headline,
                                formattedSize: device.formattedSize,
                                safetyInfo: device.safetyInfo,
                                brandIcon: .sfSymbol("ipad.and.iphone"),
                                revealLocations: {
                                    [ScanRowLocation(url: device.folderURL, sizeBytes: device.sizeOnDisk)]
                                },
                                usesCompactExplanation: true,
                                isFromLastScan: true,
                                onHighlight: highlightAction(.simulator(device.id))
                            )
                            .scanListRow(DevRowKey.simulator(device.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        }
                    }

                    // No checkbox: a device that is not shut down is never offered for removal.
                    ForEach(visibleRunningSimulators) { device in
                        ScanResultRow(
                            isSelected: false,
                            primaryLabel: device.safetyInfo.headline,
                            formattedSize: device.formattedSize,
                            safetyInfo: device.safetyInfo,
                            brandIcon: .sfSymbol("ipad.and.iphone"),
                            revealLocations: {
                                [ScanRowLocation(url: device.folderURL, sizeBytes: device.sizeOnDisk)]
                            },
                            allowsBulkSelection: false,
                            usesCompactExplanation: true,
                            onHighlight: highlightAction(.simulator(device.id))
                        )
                        .scanListRow(DevRowKey.simulator(device.id), in: keyboard)
                        .listRowInsets(ScanListRowInsets.standard)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(rowInsertionTransition)
                    }
                }
            }

            if runtimeSectionVisible {
                Group {
                    simulatorRuntimesSectionHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(sortedRuntimeRowIDs(), id: \.self) { runtimeID in
                        if let runtime = store.simulatorRuntimes.first(where: { $0.id == runtimeID }) {
                            ScanSelectionScope(
                                selection: store.scanSelection,
                                isSelected: { $0.simulatorRuntimeIDs.contains(runtime.id) }
                            ) { selected in
                                ScanResultRow(
                                    isSelected: selected,
                                    onToggle: {
                                        store.setSimulatorRuntimeSelected(
                                            id: runtime.id,
                                            isSelected: !store.scanSelection.simulatorRuntimeIDs.contains(runtime.id)
                                        )
                                    },
                                    primaryLabel: runtime.safetyInfo.headline,
                                    formattedSize: runtime.formattedSize,
                                    safetyInfo: runtime.safetyInfo,
                                    brandIcon: .sfSymbol("internaldrive"),
                                    detailCaption: runtime.detailCaption,
                                    reinstallSafety: .notApplicable,
                                    showUncommittedRepoChanges: false,
                                    onExcludeFromScans: { store.excludeFromScans(runtime) },
                                    revealLocations: {
                                        [ScanRowLocation(url: runtime.locationURL, sizeBytes: runtime.sizeBytes)]
                                    },
                                    allowsBulkSelection: true,
                                    isMetadataPending: false,
                                    onHighlight: highlightAction(.runtime(runtime.id))
                                )
                            }
                            .scanListRow(DevRowKey.runtime(runtime.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        } else if let runtime = lastScanRuntimes.first(where: { $0.id == runtimeID }) {
                            ScanResultRow(
                                isSelected: false,
                                primaryLabel: runtime.safetyInfo.headline,
                                formattedSize: runtime.formattedSize,
                                safetyInfo: runtime.safetyInfo,
                                brandIcon: .sfSymbol("internaldrive"),
                                detailCaption: runtime.detailCaption,
                                revealLocations: {
                                    [ScanRowLocation(url: runtime.locationURL, sizeBytes: runtime.sizeBytes)]
                                },
                                isFromLastScan: true,
                                onHighlight: highlightAction(.runtime(runtime.id))
                            )
                            .scanListRow(DevRowKey.runtime(runtime.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        }
                    }
                }
            }

            if xcodeComponentSectionVisible {
                Group {
                    xcodeComponentsSectionHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(sortedXcodeComponentRowIDs(), id: \.self) { componentID in
                        if let component = store.xcodeComponents.first(where: { $0.id == componentID }) {
                            ScanSelectionScope(
                                selection: store.scanSelection,
                                isSelected: { $0.xcodeComponentIDs.contains(component.id) }
                            ) { selected in
                                ScanResultRow(
                                    isSelected: selected,
                                    onToggle: {
                                        store.setXcodeComponentSelected(
                                            id: component.id,
                                            isSelected: !store.scanSelection.xcodeComponentIDs.contains(component.id)
                                        )
                                    },
                                    primaryLabel: component.safetyInfo.headline,
                                    formattedSize: component.formattedSize,
                                    safetyInfo: component.safetyInfo,
                                    brandIcon: .glyph(slug: "xcode", fallbackSymbol: "hammer"),
                                    detailCaption: xcodeComponentCaption(component),
                                    reinstallSafety: .notApplicable,
                                    revealLocations: {
                                        [ScanRowLocation(url: component.assetURL, sizeBytes: component.sizeBytes)]
                                    },
                                    allowsBulkSelection: true,
                                    onHighlight: highlightAction(.component(component.id))
                                )
                            }
                            .scanListRow(DevRowKey.component(component.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        } else if let component = lastScanXcodeComponents.first(where: { $0.id == componentID }) {
                            ScanResultRow(
                                isSelected: false,
                                primaryLabel: component.safetyInfo.headline,
                                formattedSize: component.formattedSize,
                                safetyInfo: component.safetyInfo,
                                brandIcon: .glyph(slug: "xcode", fallbackSymbol: "hammer"),
                                detailCaption: xcodeComponentCaption(component),
                                revealLocations: {
                                    [ScanRowLocation(url: component.assetURL, sizeBytes: component.sizeBytes)]
                                },
                                isFromLastScan: true,
                                onHighlight: highlightAction(.component(component.id))
                            )
                            .scanListRow(DevRowKey.component(component.id), in: keyboard)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(rowInsertionTransition)
                        }
                    }
                }
            }

            if !sortedProjectGroupRows().isEmpty {
                Group {
                    developerProjectsSectionHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(sortedProjectGroupRows()) { row in
                        let gi = row.groupIndex
                        if row.isFromLastScan {
                            let saved = lastScanProjectGroups
                            if saved.indices.contains(gi), row.id == "project-group-\(saved[gi].id)" {
                                lastScanProjectGroupCard(saved[gi])
                                    .listRowInsets(ScanListRowInsets.standard)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .transition(rowInsertionTransition)
                            }
                        } else if store.projectGroups.indices.contains(gi), row.id == "project-group-\(store.projectGroups[gi].id)" {
                            let group = store.projectGroups[gi]
                            let isExpanded = expandedProjectRoots.contains(group.id)

                            projectGroupCard(for: group, groupIndex: gi, isExpanded: isExpanded)
                                .listRowInsets(ScanListRowInsets.standard)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .transition(rowInsertionTransition)
                        }
                    }

                    // One more card's shape under the projects found so far, while
                    // the search goes on.
                    if store.isScanningProjects {
                        ProjectGroupSkeletonCard(titleWidth: 130)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(.opacity)
                    }
                }
            } else if store.isScanningProjects {
                Group {
                    developerProjectsSectionHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    // Cards in the shape of the ones the search lands, so nothing
                    // moves when the first project arrives.
                    ForEach(ProjectGroupSkeletonCard.titleWidths, id: \.self) { width in
                        ProjectGroupSkeletonCard(titleWidth: width)
                            .listRowInsets(ScanListRowInsets.standard)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .transition(.opacity)
                    }
                }
            }

            ScanListBottomSpacer()
        }
        .listStyle(.plain)
        // Headings use their own token-based padding, without a minimum row height
        // or native Section spacing adding a second gap.
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .background(AppColors.surfaceBase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: store.interactiveSafeCleanupRemovedPaths)
        .animation(rowInsertionAnimation, value: developerTotalRowCount)
        .animation(expandCollapseAnimation, value: expandedProjectRoots)
    }

    private var rowInsertionAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86, blendDuration: 0.08)
    }

    private var rowInsertionTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .scanRowInsertion,
                removal: cleaningRowRemovalTransition
            )
    }

    private var expandCollapseAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86, blendDuration: 0.08)
    }

    private var expandCollapseTransition: AnyTransition {
        .opacity
    }

    private var cleaningRowRemovalTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .identity,
                removal: .opacity.combined(with: .move(edge: .trailing))
            )
    }

    private var developerProjectsSectionHeader: some View {
        devToolsSectionHeader(.projects) {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                Text("Developer Projects")
                    .font(AppStyle.Typography.metadataEmphasis)
                    .foregroundStyle(AppColors.textSecondary)
                Spacer(minLength: AppStyle.Spacing.small)
                if store.isScanningProjects {
                    ProjectSearchStatus(found: sortedProjectGroupRows().filter { !$0.isFromLastScan }.count)
                }
            }
        }
    }

    private var iosSimulatorsSectionHeader: some View {
        devToolsSectionHeader(.simulators) {
            permanentSectionTitle(String(localized: "iOS Simulators"))
        }
    }

    private var simulatorRuntimesSectionHeader: some View {
        devToolsSectionHeader(.runtimes) {
            permanentSectionTitle(String(localized: "Simulator Runtimes"))
        }
    }

    private var xcodeComponentsSectionHeader: some View {
        devToolsSectionHeader(.xcodeComponents) {
            permanentSectionTitle(String(localized: "Xcode Components"))
        }
    }

    private func xcodeComponentCaption(_ component: XcodeComponent) -> String? {
        component.build.isEmpty ? nil : String(localized: "Build \(component.build)")
    }

    /// `simctl` deletes simulators and runtimes, and `xcodebuild` Xcode
    /// components, so the header says they skip the Trash before anything is
    /// ticked (#170, #132).
    private func permanentSectionTitle(_ title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.small) {
            Text(title)
                .font(AppStyle.Typography.metadataEmphasis)
                .foregroundStyle(AppColors.textSecondary)
            Spacer(minLength: AppStyle.Spacing.small)
            Text("Deleted permanently, not moved to the Trash")
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(AppColors.textTertiary)
                .lineLimit(1)
        }
    }

    private func devToolsSectionHeader<Content: View>(_ rowID: DeveloperListRowID, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, firstDeveloperListRowID == rowID ? 0 : AppStyle.Spacing.medium)
            .padding(.bottom, AppStyle.Spacing.xxSmall)
            .padding(.leading, ScanListRowInsets.standard.leading)
            .padding(.trailing, ScanListRowInsets.standard.trailing)
            .id(rowID)
    }

    @ViewBuilder
    private func projectGroupCard(for group: ProjectGroup, groupIndex _: Int, isExpanded: Bool) -> some View {
        if let currentGroupIndex = store.projectGroups.firstIndex(where: { $0.id == group.id }) {
            let visibleIndices = sortedVisibleArtifactIndices(forGroup: currentGroupIndex)
            let artifacts = visibleIndices.map { store.projectGroups[currentGroupIndex].artifacts[$0] }
            let canExpand = artifacts.count > 1
            VStack(alignment: .leading, spacing: 0) {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    DeveloperProjectHeader(
                        group: group,
                        artifacts: artifacts,
                        level: projectLevel(groupIndex: currentGroupIndex),
                        isExpanded: canExpand && isExpanded,
                        selectionState: projectSelectTriState(forGroupID: group.id),
                        onToggleSelection: {
                            keyboard.highlight(DevRowKey.project(group.id))
                            toggleProjectEligibleSelection(groupID: group.id)
                        },
                        onToggleExpanded: {
                            keyboard.highlight(DevRowKey.project(group.id))
                            toggleProjectExpanded(group.id)
                        }
                    )
                }
                .scanListRow(DevRowKey.project(group.id), in: keyboard, ring: .inside)
                // Header only: an overlay across the whole card would swallow the
                // right-click meant for an individual artifact row.
                .overlay {
                    ScanRowContextMenu(isMenuActive: .constant(false)) {
                        [
                            .action(title: String(localized: "Exclude project from scans")) {
                                store.excludeProjectGroupFromScans(groupID: group.id)
                            },
                            .separator,
                        ] + FinderReveal.menuEntries(for: [ScanRowLocation(url: artifacts.count == 1 ? artifacts[0].path : group.rootPath)])
                    }
                }
                // The overlay only answers a secondary click, which VoiceOver and the
                // keyboard cannot produce.
                .accessibilityAction(named: Text("Exclude project from scans")) {
                    store.excludeProjectGroupFromScans(groupID: group.id)
                }
                .accessibilityAction(named: Text("Show in Finder")) {
                    FinderReveal.show(artifacts.count == 1 ? artifacts[0].path : group.rootPath)
                }
                .accessibilityAction(named: Text("Copy Path")) {
                    FinderReveal.copyPaths([artifacts.count == 1 ? artifacts[0].path : group.rootPath])
                }

                if canExpand && isExpanded {
                    projectArtifactRows(groupIndex: currentGroupIndex)
                        .transition(expandCollapseTransition)
                }
            }
            .padding(.bottom, canExpand && isExpanded ? AppStyle.Spacing.xSmall : 0)
            .devToolsGroupCardChrome()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Project \(group.reviewTitle)")
            .accessibilityHint("Grouped dev tool cleanup targets")
        }
    }

    /// A project from the last scan (#283): the card's header, read only, with the
    /// clock where its checkbox goes. Its folders are named in the summary line.
    private func lastScanProjectGroupCard(_ group: ProjectGroup) -> some View {
        let filter = currentSafetyFilter
        let artifacts = group.artifacts.filter { filter.matches($0.safetyInfo) }
        let level: SafetyLevel = artifacts.contains { $0.safetyInfo.level == .medium } ? .medium : .safe
        let summary = Array(Set(artifacts.map { $0.kind.rowTag })).sorted().joined(separator: String(localized: ", "))
        return HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            LastScanRowMarker()
                .frame(width: 24)
            AdaptiveBrandIconImage(
                source: .projectGroup(group),
                squareSize: AppStyle.Row.listIconFrameSize
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(group.reviewTitle)
                    .font(AppStyle.Typography.rowTitle)
                Text(summary)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatBytes(artifacts.reduce(Int64(0)) { $0 + $1.sizeBytes }))
                .font(AppStyle.Typography.rowTitle.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
            projectBadge(level: level)
            // Where the chevron sits, so sizes line up with the live cards.
            Color.clear
                .frame(width: Self.chevronSize, height: Self.chevronSize)
                .padding(.trailing, AppStyle.Spacing.xSmall)
        }
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .padding(.horizontal, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.parentHeight)
        .contentShape(Rectangle())
        .onTapGesture(perform: highlightAction(.project(group.id)))
        .help(LastScanRowMarker.help)
        .overlay {
            ScanRowContextMenu(isMenuActive: .constant(false)) {
                FinderReveal.menuEntries(for: [ScanRowLocation(url: group.rootPath)])
            }
        }
        .devToolsGroupCardChrome()
        .scanListRow(DevRowKey.project(group.id), in: keyboard)
        .opacity(0.55)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Project \(group.reviewTitle)")
        .accessibilityHint(LastScanRowMarker.help)
    }

    /// The strictest level among the folders on show, so a closed card never reads
    /// Safe while one of its folders is Check First.
    private func projectLevel(groupIndex gi: Int) -> SafetyLevel {
        let levels = sortedVisibleArtifactIndices(forGroup: gi).map { store.projectGroups[gi].artifacts[$0].safetyInfo.level }
        if levels.contains(.unknown) { return .unknown }
        if levels.contains(.medium) { return .medium }
        return .safe
    }

    /// As wide as the widest level's badge, so sizes line up down the list in any
    /// language.
    private func projectBadge(level: SafetyLevel) -> some View {
        ZStack(alignment: .trailing) {
            ForEach(SafetyLevel.allCases, id: \.self) { slot in
                AppBadge(level: slot).hidden()
            }
            AppBadge(level: level)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func projectArtifactRows(groupIndex gi: Int) -> some View {
        if store.projectGroups.indices.contains(gi) {
            let group = store.projectGroups[gi]
            ForEach(
                sortedVisibleArtifactIndices(forGroup: gi).map {
                    ProjectArtifactRowKey.make(group: group, groupIndex: gi, artifactIndex: $0)
                }
            ) { artRow in
                projectArtifactRow(
                    groupIndex: artRow.groupIndex,
                    artifactIndex: artRow.artifactIndex,
                    groupID: artRow.groupID,
                    artifactID: artRow.artifactID
                )
            }
        }
    }

    @ViewBuilder
    private func projectArtifactRow(groupIndex gi: Int, artifactIndex ai: Int, groupID: String, artifactID: String) -> some View {
        if store.projectGroups.indices.contains(gi),
           store.projectGroups[gi].id == groupID,
           store.projectGroups[gi].artifacts.indices.contains(ai),
           store.projectGroups[gi].artifacts[ai].id == artifactID {
            let art = store.projectGroups[gi].artifacts[ai]

            ScanSelectionScope(
                selection: store.scanSelection,
                isSelected: { $0.artifactIDs.contains(artifactID) }
            ) { selected in
                ScanResultRow(
                    isSelected: selected,
                    onToggle: {
                        store.setProjectArtifactSelected(
                            groupID: groupID,
                            artifactID: artifactID,
                            isSelected: !store.scanSelection.artifactIDs.contains(artifactID)
                        )
                    },
                    primaryLabel: art.safetyInfo.headline,
                    formattedSize: art.formattedSize,
                    safetyInfo: art.safetyInfo,
                    brandIcon: nil,
                    detailCaption: nil,
                    reinstallSafety: nil,
                    showUncommittedRepoChanges: !isArtifactMetadataPending(art) && art.gitStatus == .dirty,
                    onExcludeFromScans: {
                        store.excludeProjectArtifactFromScans(groupID: groupID, artifactID: artifactID)
                    },
                    revealLocations: {
                        [ScanRowLocation(url: art.path, sizeBytes: art.sizeBytes)]
                    },
                    showsBulkCheckbox: true,
                    isMetadataPending: isArtifactMetadataPending(art) || store.projectArtifactHasPendingSize(art),
                    showsCardChrome: false,
                    showsLeadingIcon: false,
                    onHighlight: highlightAction(.artifact(group: groupID, artifact: artifactID))
                )
            }
            .scanListRow(DevRowKey.artifact(group: groupID, artifact: artifactID), in: keyboard, cornerRadius: AppStyle.Radius.md, ring: .inside)
            .padding(.trailing, AppStyle.Spacing.xSmall)
            .padding(.leading, AppStyle.Row.projectArtifactLeadingInset)
            .transition(cleaningRowRemovalTransition)
        }
    }

    /// One row of the Xcode build folders card (#480).
    private struct BuildFolderListRow: Identifiable {
        enum Kind {
            case header
            case part(XcodeBuildFolderGroup.Part, count: Int, bytes: Int64)
            case folder(DevTool)
            /// The space under the header while the card is closed.
            case footer
        }

        let kind: Kind
        let id: String
        /// The first child of its parent, which gets the elbow.
        var isFirstChild = false
        /// Has its first child right below, so the elbow starts in this row.
        var showsStub = false

        var isHeader: Bool {
            if case .header = kind { return true }
            return false
        }

        var isFooter: Bool {
            if case .footer = kind { return true }
            return false
        }
    }

    /// The card's rows in order: the header and, closed, the footer; open,
    /// each part and the folders of each open part.
    private func buildFolderListRows(tools: [DevTool]) -> [BuildFolderListRow] {
        let parts = XcodeBuildFolderGroup.Part.allCases.compactMap { part -> (XcodeBuildFolderGroup.Part, [DevTool])? in
            let members = tools.filter { buildFolderPart(of: $0) == part }
            return members.isEmpty ? nil : (part, members)
        }
        var rows = [BuildFolderListRow(kind: .header, id: "bf-header", showsStub: buildFoldersExpanded && !parts.isEmpty)]
        // Closed, the footer holds the space under the header. Open, the last
        // row's own space already matches the gap above the header, and it
        // takes the card's bottom corners.
        let footer = BuildFolderListRow(kind: .footer, id: "bf-footer")
        guard buildFoldersExpanded, !parts.isEmpty else { return rows + [footer] }
        for (partIndex, (part, members)) in parts.enumerated() {
            let isOpen = expandedBuildFolderParts.contains(part)
            rows.append(BuildFolderListRow(
                kind: .part(part, count: members.count, bytes: members.reduce(0) { $0 + $1.sizeBytes }),
                id: "bf-part-\(part)",
                isFirstChild: partIndex == 0,
                showsStub: isOpen
            ))
            guard isOpen else { continue }
            for (folderIndex, tool) in members.enumerated() {
                rows.append(BuildFolderListRow(kind: .folder(tool), id: "bf-folder-\(tool.id)", isFirstChild: folderIndex == 0))
            }
        }
        return rows
    }

    @ViewBuilder
    private func buildFolderListRowView(_ row: BuildFolderListRow, tools: [DevTool]) -> some View {
        switch row.kind {
        case .header:
            if let iconTool = tools.first {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    XcodeBuildFolderGroupHeader(
                        iconTool: iconTool,
                        folderCount: tools.count,
                        bytes: tools.reduce(0) { $0 + $1.sizeBytes },
                        isExpanded: buildFoldersExpanded,
                        showsStub: row.showsStub,
                        selectionState: buildFolderGroup()?.state ?? .none,
                        onToggleSelection: {
                            keyboard.highlight(DevRowKey.buildFolders)
                            if let group = buildFolderGroup() { apply(group.toggled()) }
                        },
                        onToggleExpanded: {
                            keyboard.highlight(DevRowKey.buildFolders)
                            toggleBuildFoldersExpanded()
                        }
                    )
                }
                .scanListRow(DevRowKey.buildFolders, in: keyboard, ring: .inside)
                .accessibilityElement(children: .contain)
            }
        case .part(let part, let count, let bytes):
            ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                XcodeBuildFolderPartHeader(
                    part: part,
                    folderCount: count,
                    bytes: bytes,
                    isExpanded: expandedBuildFolderParts.contains(part),
                    showsElbow: row.isFirstChild,
                    showsStub: row.showsStub,
                    selectionState: buildFolderGroup()?.state(in: part) ?? .none,
                    onToggleSelection: {
                        keyboard.highlight(DevRowKey.buildFolderPart(part))
                        if let group = buildFolderGroup() { apply(group.toggled(part: part)) }
                    },
                    onToggleExpanded: {
                        keyboard.highlight(DevRowKey.buildFolderPart(part))
                        toggleBuildFolderPartExpanded(part)
                    }
                )
            }
            .scanListRow(DevRowKey.buildFolderPart(part), in: keyboard, cornerRadius: AppStyle.Radius.md, ring: .inside)
        case .folder(let tool):
            buildFolderRow(tool, isFirst: row.isFirstChild)
        case .footer:
            Color.clear
                .frame(height: XcodeBuildFolderTree.headerPadding)
                .accessibilityHidden(true)
        }
    }

    /// One folder inside an open part, as a compact row of the tree.
    private func buildFolderRow(_ tool: DevTool, isFirst: Bool) -> some View {
        let toolID = tool.id
        let path = XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName) ?? ""
        let locations = { tool.paths.map { ScanRowLocation(url: $0, sizeBytes: tool.sizeBytes) } }
        return ScanSelectionScope(
            selection: store.scanSelection,
            isSelected: { $0.devToolIDs.contains(toolID) }
        ) { selected in
            XcodeBuildFolderRow(
                facts: XcodeBuildFolderScanPolicy.facts(ofFolder: path),
                fallbackName: URL(fileURLWithPath: path).lastPathComponent,
                formattedSize: tool.formattedSize,
                isSelected: selected,
                showsElbow: isFirst,
                onToggle: {
                    keyboard.highlight(DevRowKey.tool(toolID))
                    store.setDevToolSelected(id: toolID, isSelected: !store.scanSelection.devToolIDs.contains(toolID))
                }
            )
            .overlay {
                ScanRowContextMenu(isMenuActive: .constant(false)) {
                    [
                        .action(title: String(localized: "Exclude from scans")) { store.excludeFromScans(tool) },
                        .separator,
                    ] + FinderReveal.menuEntries(for: locations())
                }
            }
            .modifier(ScanRowAccessibilityActions(
                onExcludeFromScans: { store.excludeFromScans(tool) },
                revealLocations: locations
            ))
        }
        .scanListRow(DevRowKey.tool(toolID), in: keyboard, cornerRadius: AppStyle.Radius.md, ring: .inside)
    }

    /// The card from the last scan (#283), read only, with the clock where its
    /// checkbox goes, until the scan lands the live one.
    @ViewBuilder
    private var lastScanBuildFolderCard: some View {
        let tools = visibleSavedBuildFolderTools()
        if let iconTool = tools.first {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                LastScanRowMarker()
                    .frame(width: 24)
                AdaptiveBrandIconImage(source: .devTool(iconTool), squareSize: AppStyle.Row.listIconFrameSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text("Xcode build folders")
                        .font(AppStyle.Typography.rowTitle)
                    Text(XcodeBuildFolderGroupHeader.summary(folderCount: tools.count))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(formatBytes(tools.reduce(Int64(0)) { $0 + $1.sizeBytes }))
                    .font(AppStyle.Typography.rowTitle.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
                projectBadge(level: .medium)
                // Where the chevron sits, so sizes line up with the live cards.
                Color.clear
                    .frame(width: Self.chevronSize, height: Self.chevronSize)
                    .padding(.trailing, AppStyle.Spacing.xSmall)
            }
            .padding(.vertical, AppStyle.Spacing.xSmall)
            .padding(.horizontal, AppStyle.Spacing.xSmall)
            .frame(minHeight: AppStyle.Row.parentHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: highlightAction(.buildFolders))
            .help(LastScanRowMarker.help)
            .devToolsGroupCardChrome()
            .scanListRow(DevRowKey.buildFolders, in: keyboard)
            .opacity(0.55)
            .accessibilityElement(children: .combine)
            .accessibilityHint(LastScanRowMarker.help)
        }
    }

    // MARK: Git worktrees card (#483, #530)

    /// Only while the worktree itself is on the row: once it has gone, a
    /// build folder left behind shows as a row of its own.
    private static func isFinishedWorktree(_ tool: DevTool) -> Bool {
        guard let worktree = FinishedWorktreeScanPolicy.worktreePath(inLabel: tool.toolName) else { return false }
        return tool.standardizedPaths.contains(worktree)
    }

    /// The live worktree rows the filter shows, in the list's order.
    private func visibleFinishedWorktreeTools() -> [DevTool] {
        sortedStandardToolIndices().map { store.devTools[$0] }.filter(Self.isFinishedWorktree)
    }

    /// The last scan's worktree rows the live list doesn't have yet.
    private func visibleSavedFinishedWorktreeTools() -> [DevTool] {
        let filter = currentSafetyFilter
        return lastScanTools.filter { Self.isFinishedWorktree($0) && filter.matches($0.safetyInfo) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// The card's model, read from the current selection.
    private func finishedWorktreeGroup() -> FinishedWorktreeGroup? {
        let selected = store.scanSelection.devToolIDs
        return FinishedWorktreeGroup(members: visibleFinishedWorktreeTools().map {
            .init(
                id: $0.id,
                bytes: $0.sizeBytes,
                isSelected: selected.contains($0.id),
                state: Self.pullRequestState(of: $0) ?? .noPullRequest
            )
        })
    }

    /// A worktree row's pull request state, from the facts the scan recorded.
    private static func pullRequestState(of tool: DevTool) -> FinishedWorktreeScanPolicy.PullRequestState? {
        FinishedWorktreeScanPolicy.worktreePath(inLabel: tool.toolName)
            .flatMap(FinishedWorktreeScanPolicy.facts(ofWorktree:))
            .map(FinishedWorktreeScanPolicy.state(of:))
    }

    /// The card's worktrees under their pull request states (#530), in the
    /// states' own order, each keeping the list's order. A state with none
    /// is left out.
    private static func groupedByState(
        _ tools: [DevTool]
    ) -> [(state: FinishedWorktreeScanPolicy.PullRequestState, tools: [DevTool])] {
        let byState = Dictionary(grouping: tools) { pullRequestState(of: $0) ?? .noPullRequest }
        return FinishedWorktreeScanPolicy.PullRequestState.allCases.compactMap { state in
            byState[state].map { (state, $0) }
        }
    }

    /// The worktrees the last scan kept (#530), shown greyed below the rest
    /// while Check First rows are shown. Not rows Purge can clean. The scan
    /// already left out excluded folders.
    private func visibleKeptWorktrees() -> [FinishedWorktreeScanPolicy.Kept] {
        guard currentSafetyFilter != .safe else { return [] }
        return FinishedWorktreeScanPolicy.keptWorktrees()
    }

    private func apply(_ change: FinishedWorktreeGroup.Change) {
        for id in change.select { store.setDevToolSelected(id: id, isSelected: true) }
        for id in change.deselect { store.setDevToolSelected(id: id, isSelected: false) }
    }

    private func toggleFinishedWorktreesExpanded() {
        withoutAnimation { finishedWorktreesExpanded.toggle() }
    }

    /// Shows or hides one worktree's build folders. Each starts closed.
    private func toggleFinishedWorktreeExpanded(_ id: String) {
        withoutAnimation {
            if expandedFinishedWorktrees.contains(id) {
                expandedFinishedWorktrees.remove(id)
            } else {
                expandedFinishedWorktrees.insert(id)
            }
        }
    }

    /// Whether a finished worktree in the card has build folders to show.
    private func finishedWorktreeHasBuildFolders(_ id: String) -> Bool {
        guard let tool = visibleFinishedWorktreeTools().first(where: { $0.id == id }) else { return false }
        return !Self.buildFolderPaths(of: tool).isEmpty
    }

    /// One row of the finished worktrees card.
    private struct FinishedWorktreeListRow: Identifiable {
        enum Kind {
            case header
            /// What Settings' Show pull requests from GitHub adds, while it is
            /// off (#530).
            case gitHubHint
            /// A pull request state's own header, with a checkbox for its
            /// worktrees (#530).
            case state(FinishedWorktreeScanPolicy.PullRequestState)
            case worktree(DevTool)
            /// The header over the worktrees that stay (#530).
            case keptHeader(count: Int)
            /// A worktree that stays, greyed (#530).
            case kept(FinishedWorktreeScanPolicy.Kept)
            /// A build folder under its worktree: the path and its size.
            case buildFolder(path: String, sizeBytes: Int64?)
            /// The space at the bottom of the card, open or closed. It is
            /// always there, so opening the last worktree never moves the
            /// card's bottom corners to another row.
            case footer
        }

        let kind: Kind
        let id: String
        /// The first child of its parent, which gets the elbow.
        var isFirstChild = false
        /// Has its first child right below, so the elbow starts in this row.
        var showsStub = false
        /// A worktree's build folders, and whether they are showing.
        var folderCount = 0
        var isExpanded = false

        var isHeader: Bool {
            if case .header = kind { return true }
            return false
        }

        var isFooter: Bool {
            if case .footer = kind { return true }
            return false
        }
    }

    /// The build folders on a worktree's row: every path but the worktree's.
    private static func buildFolderPaths(of tool: DevTool) -> [(path: String, sizeBytes: Int64?)] {
        let worktree = FinishedWorktreeScanPolicy.worktreePath(inLabel: tool.toolName)
        return zip(tool.paths, tool.standardizedPaths)
            .filter { $0.1 != worktree }
            .map { ($0.1, tool.pathSizeBytesByPath[$0.1]) }
    }

    /// The card's rows in order: the header; open, each pull request state
    /// with its worktrees and, when one is open too, the build folders built
    /// from it; then the worktrees that stay, under their own header; then
    /// the footer.
    private func finishedWorktreeListRows(tools: [DevTool]) -> [FinishedWorktreeListRow] {
        var rows = [FinishedWorktreeListRow(kind: .header, id: "fw-header", showsStub: finishedWorktreesExpanded && !tools.isEmpty)]
        let footer = FinishedWorktreeListRow(kind: .footer, id: "fw-footer")
        guard finishedWorktreesExpanded, !tools.isEmpty else { return rows + [footer] }
        if !showsPullRequests, !pullRequestHintDismissed, GitHubPullRequests.isInstalled {
            rows.append(FinishedWorktreeListRow(kind: .gitHubHint, id: "fw-github-hint"))
        }
        for (groupIndex, group) in Self.groupedByState(tools).enumerated() {
            rows.append(FinishedWorktreeListRow(
                kind: .state(group.state), id: "fw-state-\(group.state)", isFirstChild: groupIndex == 0, showsStub: true
            ))
            for (index, tool) in group.tools.enumerated() {
                let folders = Self.buildFolderPaths(of: tool)
                let isOpen = expandedFinishedWorktrees.contains(tool.id) && !folders.isEmpty
                rows.append(FinishedWorktreeListRow(
                    kind: .worktree(tool),
                    id: "fw-worktree-\(tool.id)",
                    isFirstChild: index == 0,
                    showsStub: isOpen,
                    folderCount: folders.count,
                    isExpanded: isOpen
                ))
                guard isOpen else { continue }
                for (folderIndex, folder) in folders.enumerated() {
                    rows.append(FinishedWorktreeListRow(
                        kind: .buildFolder(path: folder.path, sizeBytes: folder.sizeBytes),
                        id: "fw-build-\(tool.id)-\(folder.path)",
                        isFirstChild: folderIndex == 0
                    ))
                }
            }
        }
        let kept = visibleKeptWorktrees()
        if !kept.isEmpty {
            rows.append(FinishedWorktreeListRow(kind: .keptHeader(count: kept.count), id: "fw-kept-header", showsStub: true))
            for (index, item) in kept.enumerated() {
                rows.append(FinishedWorktreeListRow(
                    kind: .kept(item), id: "fw-kept-\(item.worktree.path)", isFirstChild: index == 0
                ))
            }
        }
        return rows + [footer]
    }

    /// The header's second line: how many, and what goes with them.
    private static func finishedWorktreeSummary(count: Int) -> String {
        String(localized: "\(count) worktrees") + " · "
            + String(localized: "Their commits stay in git. Their Xcode build folders go with them.")
    }

    @ViewBuilder
    private func finishedWorktreeListRowView(_ row: FinishedWorktreeListRow, tools: [DevTool]) -> some View {
        switch row.kind {
        case .header:
            if let iconTool = tools.first {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    XcodeBuildFolderGroupHeader(
                        iconTool: iconTool,
                        folderCount: tools.count,
                        bytes: tools.reduce(0) { $0 + $1.sizeBytes },
                        isExpanded: finishedWorktreesExpanded,
                        showsStub: row.showsStub,
                        selectionState: finishedWorktreeGroup()?.state ?? .none,
                        onToggleSelection: {
                            keyboard.highlight(DevRowKey.finishedWorktrees)
                            if let group = finishedWorktreeGroup() { apply(group.toggled()) }
                        },
                        onToggleExpanded: {
                            keyboard.highlight(DevRowKey.finishedWorktrees)
                            toggleFinishedWorktreesExpanded()
                        },
                        customTitle: String(localized: "Git worktrees"),
                        customSummary: Self.finishedWorktreeSummary(count: tools.count),
                        selectAllLabel: String(localized: "Select all git worktrees")
                    )
                }
                .scanListRow(DevRowKey.finishedWorktrees, in: keyboard, ring: .inside)
                .accessibilityElement(children: .contain)
            }
        case .gitHubHint:
            GitHubPullRequestHintRow(
                onAsk: { store.openSettings(at: .pullRequestsFromGitHub) },
                onDismiss: { withoutAnimation { pullRequestHintDismissed = true } }
            )
        case .state(let state):
            // In a selection scope, like the header, so its checkbox follows
            // every tick and clear made anywhere else.
            ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                if let group = finishedWorktreeGroup() {
                    FinishedWorktreeStateRow(
                        state: state,
                        count: group.count(of: state),
                        formattedSize: formatBytes(group.bytes(of: state)),
                        selection: group.selectionState(of: state),
                        showsElbow: row.isFirstChild,
                        onToggle: {
                            keyboard.highlight(DevRowKey.finishedWorktrees)
                            if let group = finishedWorktreeGroup() { apply(group.toggled(state)) }
                        }
                    )
                }
            }
        case .worktree(let tool):
            finishedWorktreeRow(tool, isFirst: row.isFirstChild, folderCount: row.folderCount, isExpanded: row.isExpanded)
        case .keptHeader(let count):
            KeptWorktreesHeader(count: count)
        case .kept(let kept):
            KeptWorktreeRow(
                name: kept.facts.name,
                detail: FinishedWorktreeTree.keptDetail(of: kept),
                state: FinishedWorktreeScanPolicy.state(of: kept.facts),
                showsElbow: row.isFirstChild
            )
        case .buildFolder(let path, let sizeBytes):
            let facts = XcodeBuildFolderScanPolicy.facts(ofFolder: path)
            FinishedWorktreeBuildFolderLine(
                name: facts?.name ?? URL(fileURLWithPath: path).lastPathComponent,
                detail: facts?.lastBuilt.map {
                    String(localized: "Last built \($0.formatted(date: .abbreviated, time: .omitted))")
                },
                formattedSize: sizeBytes.map(formatBytes),
                showsElbow: row.isFirstChild
            )
        case .footer:
            Color.clear
                .frame(height: XcodeBuildFolderTree.headerPadding)
                .accessibilityHidden(true)
        }
    }

    /// One worktree inside the open card, as a compact row of the tree.
    private func finishedWorktreeRow(_ tool: DevTool, isFirst: Bool, folderCount: Int, isExpanded: Bool) -> some View {
        let toolID = tool.id
        let path = FinishedWorktreeScanPolicy.worktreePath(inLabel: tool.toolName) ?? ""
        let facts = FinishedWorktreeScanPolicy.facts(ofWorktree: path)
        let locations = {
            zip(tool.paths, tool.standardizedPaths).map { ScanRowLocation(url: $0, sizeBytes: tool.pathSizeBytesByPath[$1]) }
        }
        return ScanSelectionScope(
            selection: store.scanSelection,
            isSelected: { $0.devToolIDs.contains(toolID) }
        ) { selected in
            FinishedWorktreeRow(
                name: facts?.name ?? URL(fileURLWithPath: path).lastPathComponent,
                detail: facts.map(FinishedWorktreeTree.shortDetail(of:)),
                state: facts.map(FinishedWorktreeScanPolicy.state(of:)),
                formattedSize: tool.formattedSize,
                folderCount: folderCount,
                isSelected: selected,
                isExpanded: isExpanded,
                showsElbow: isFirst,
                onToggle: {
                    keyboard.highlight(DevRowKey.tool(toolID))
                    store.setDevToolSelected(id: toolID, isSelected: !store.scanSelection.devToolIDs.contains(toolID))
                },
                onToggleExpanded: {
                    keyboard.highlight(DevRowKey.tool(toolID))
                    toggleFinishedWorktreeExpanded(toolID)
                }
            )
            .overlay {
                ScanRowContextMenu(isMenuActive: .constant(false)) {
                    [
                        .action(title: String(localized: "Exclude from scans")) { store.excludeFromScans(tool) },
                        .separator,
                    ] + FinderReveal.menuEntries(for: locations())
                }
            }
            .modifier(ScanRowAccessibilityActions(
                onExcludeFromScans: { store.excludeFromScans(tool) },
                revealLocations: locations
            ))
        }
        .scanListRow(DevRowKey.tool(toolID), in: keyboard, cornerRadius: AppStyle.Radius.md, ring: .inside)
    }

    /// The card from the last scan (#283), read only, with the clock where its
    /// checkbox goes, until the scan lands the live one.
    @ViewBuilder
    private var lastScanFinishedWorktreeCard: some View {
        let tools = visibleSavedFinishedWorktreeTools()
        if let iconTool = tools.first {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                LastScanRowMarker()
                    .frame(width: 24)
                AdaptiveBrandIconImage(source: .devTool(iconTool), squareSize: AppStyle.Row.listIconFrameSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text("Git worktrees")
                        .font(AppStyle.Typography.rowTitle)
                    Text(Self.finishedWorktreeSummary(count: tools.count))
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(formatBytes(tools.reduce(Int64(0)) { $0 + $1.sizeBytes }))
                    .font(AppStyle.Typography.rowTitle.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
                projectBadge(level: .medium)
                // Where the chevron sits, so sizes line up with the live cards.
                Color.clear
                    .frame(width: Self.chevronSize, height: Self.chevronSize)
                    .padding(.trailing, AppStyle.Spacing.xSmall)
            }
            .padding(.vertical, AppStyle.Spacing.xSmall)
            .padding(.horizontal, AppStyle.Spacing.xSmall)
            .frame(minHeight: AppStyle.Row.parentHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: highlightAction(.finishedWorktrees))
            .help(LastScanRowMarker.help)
            .devToolsGroupCardChrome()
            .scanListRow(DevRowKey.finishedWorktrees, in: keyboard)
            .opacity(0.55)
            .accessibilityElement(children: .combine)
            .accessibilityHint(LastScanRowMarker.help)
        }
    }

    private func toggleProjectExpanded(_ groupID: String) {
        withAnimation(expandCollapseAnimation) {
            if expandedProjectRoots.contains(groupID) {
                expandedProjectRoots.remove(groupID)
            } else {
                expandedProjectRoots.insert(groupID)
            }
        }
    }

    private var emptyFilterState: some View {
        VStack(spacing: AppStyle.Spacing.xxSmall) {
            Text("Nothing here.")
                .font(AppStyle.Typography.headline)
            Text("No items match this filter.")
                .foregroundStyle(AppColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func devToolModified(_ tool: DevTool) -> Date {
        tool.lastModified
    }


}

/// Beside the Developer Projects heading while the search runs. The count is of
/// the projects this scan has listed, so it grows as they land.
private struct ProjectSearchStatus: View {
    let found: Int

    var body: some View {
        HStack(spacing: AppStyle.Spacing.xxSmallPlus) {
            ProgressView()
                .controlSize(.mini)
            Text(found > 0 ? String(localized: "\(found) found, still looking…") : String(localized: "Searching…"))
                .font(AppStyle.Typography.metadata.numbers)
                .foregroundStyle(AppColors.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A project card with no project in it: the same checkbox, icon, two text lines
/// and chevron at the same height, so the card that replaces it doesn't move.
private struct ProjectGroupSkeletonCard: View {
    /// Title widths for the cards shown before any project lands, so they read as
    /// a list, not a pattern.
    static let titleWidths: [CGFloat] = [140, 110, 160]

    let titleWidth: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
            RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                .stroke(AppColors.textSecondary.opacity(SkeletonOpacity.medium), lineWidth: 1)
                .frame(width: 14, height: 14)
                .frame(width: 24)
            RoundedRectangle(cornerRadius: AppStyle.Radius.xs, style: .continuous)
                .fill(AppColors.textSecondary.opacity(SkeletonOpacity.medium))
                .frame(width: AppStyle.Row.projectGroupIconSize, height: AppStyle.Row.projectGroupIconSize)
            // Invisible text in the real card's styles holds its line heights.
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                ZStack(alignment: .leading) {
                    Text(verbatim: " ").font(AppStyle.Typography.rowTitle).opacity(0)
                    SkeletonBar(width: titleWidth, height: 10)
                }
                ZStack(alignment: .leading) {
                    Text(verbatim: " ").font(AppStyle.Typography.metadata).opacity(0)
                    SkeletonBar(width: titleWidth * 0.6, height: 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SkeletonBar(width: 52, height: 10)
            SkeletonBar(width: 12, height: 12)
                .padding(.trailing, AppStyle.Spacing.xSmall)
        }
        .padding(.vertical, AppStyle.Spacing.xSmall)
        .padding(.horizontal, AppStyle.Spacing.xSmall)
        .frame(minHeight: AppStyle.Row.parentHeight)
        .devToolsGroupCardChrome()
        .shimmering()
        .accessibilityHidden(true)
    }
}

private extension View {
    func devToolsGroupCardChrome() -> some View {
        modifier(ScanRowCardChrome())
    }
}

#Preview("Dev Tools — scanning") {
    DevToolsView(
        isLoading: true,
        scanPhase: .scanning
    )
        .environmentObject(PurgeStore())
        .frame(width: 720, height: 560)
}

#Preview("Dev Tools — loaded") {
    let store = PurgeStore()
    return DevToolsView(
        isLoading: false,
        scanPhase: .idle
    )
        .environmentObject(store)
        .frame(width: 720, height: 560)
}
