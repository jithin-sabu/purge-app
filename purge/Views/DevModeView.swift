import AppKit
import SwiftUI

struct DevToolsView: View {
    @EnvironmentObject var store: PurgeStore
    @Environment(\.accessibilityReduceMotion) var reduceMotion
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
    @State var expandedProjectRoots = Set<String>()
    /// Whether the Xcode build folders card is open, and which of its parts (#480).
    @State var buildFoldersExpanded = false
    @State var expandedBuildFolderParts = Set<XcodeBuildFolderGroup.Part>()
    /// The same for the Claude Code sessions card (#597).
    @State var claudeSessionsExpanded = false
    @State var expandedClaudeSessionParts = Set<ClaudeCodeSessionScanPolicy.Part>()
    /// Whether the finished worktrees card is open (#483).
    @State var finishedWorktreesExpanded = false
    /// The worktrees in it whose build folders are showing, by tool ID.
    @State var expandedFinishedWorktrees = Set<String>()

    /// The keyboard highlight and keys (#96). Held as a plain reference so this
    /// view never observes the highlight; only the rows do.
    @State var keyboard = ScanListKeyboardController()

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
        /// The Claude Code sessions card, the same way (#597).
        case claudeSessions
        case claudeSessionPart(ClaudeCodeSessionScanPolicy.Part)
        /// The finished worktrees card's header (#483). The worktrees are `.tool` rows.
        case finishedWorktrees
        /// Claude's Cowork VM disk while it can't be removed (#545).
        case heldCoworkDisk
    }

    /// The project card's expand chevron, and the empty slot that stands in for it
    /// on a saved card.
    static let chevronSize: CGFloat = 12

    /// Stable list IDs so sibling `ForEach` loops in the same `List` never share
    /// bare `Int` identities (which can duplicate or swap rows on expand/collapse).
    struct ProjectGroupRowKey: Hashable, Identifiable {
        let id: String
        let groupIndex: Int
        /// A group from the last scan (#283); `groupIndex` then points into the
        /// saved rows. Same id as the live group, so it turns live in place.
        var isFromLastScan = false
        static func make(group: ProjectGroup, groupIndex: Int, isFromLastScan: Bool = false) -> ProjectGroupRowKey {
            ProjectGroupRowKey(id: "project-group-\(group.id)", groupIndex: groupIndex, isFromLastScan: isFromLastScan)
        }
    }

    struct ProjectArtifactRowKey: Hashable, Identifiable {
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

    enum MergedDevStandardRow: Hashable, Identifiable {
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
        /// The Claude Code sessions card (#597), and the last scan's until the scan
        /// lands one.
        case claudeSessions
        case savedClaudeSessions
        /// Claude's Cowork VM disk while it can't be removed, with its checkbox off (#545).
        case heldCoworkDisk

        var id: String {
            switch self {
            case .tool(let id, _), .savedTool(let id, _): return "merged-tool-\(id)"
            case .buildFolders, .savedBuildFolders: return "merged-build-folders"
            case .finishedWorktrees, .savedFinishedWorktrees: return "merged-finished-worktrees"
            case .claudeSessions, .savedClaudeSessions: return "merged-claude-sessions"
            case .heldCoworkDisk: return "merged-held-cowork-disk"
            }
        }
    }

    @AppStorage(SafetyFilter.devToolsKey) private var filterRaw: String = SafetyFilter.safe.rawValue
    @AppStorage(SortOption.devToolsKey) private var sortRaw: String = SortOption.sizeDesc.rawValue
    /// Settings' Show pull requests from GitHub, and whether its hint in the
    /// git worktrees card was hidden (#530).
    @AppStorage(GitHubPullRequests.userDefaultsKey) var showsPullRequests = false
    @AppStorage(GitHubPullRequests.hintDismissedKey) var pullRequestHintDismissed = false

    /// Safe while the Overview has this tab open for a visit, the saved filter otherwise.
    var currentSafetyFilter: SafetyFilter {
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

    var currentSort: SortOption {
        SortOption(rawValue: sortRaw) ?? .sizeDesc
    }

    /// Each pass reads the filter once and hands it down. `currentSafetyFilter`
    /// goes through `@AppStorage`, and reading it per row made every Dev Tools
    /// render read it thousands of times (#190).
    private func groupHasVisibleArtifacts(_ group: ProjectGroup, filter: SafetyFilter) -> Bool {
        group.artifacts.contains { store.showsRow($0, under: filter) }
    }

    func filteredProjectGroupIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.projectGroups.indices.filter { groupHasVisibleArtifacts(store.projectGroups[$0], filter: filter) }
    }

    /// Live project groups and the last scan's (#283) in one sorted list.
    func sortedProjectGroupRows() -> [ProjectGroupRowKey] {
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
    var lastScanTools: [DevTool] {
        let saved = store.lastScanRows.devTools
        guard !saved.isEmpty else { return [] }
        let live = Set(store.devTools.map(\.id))
        return saved.filter { $0.isDetected && !live.contains($0.id) }
    }

    var lastScanSimulators: [SimulatorDevice] {
        let saved = store.lastScanRows.simulatorDevices
        guard !saved.isEmpty else { return [] }
        let live = Set(store.simulatorDevices.map(\.id)).union(store.runningSimulatorDevices.map(\.id))
        return saved.filter { !live.contains($0.id) }
    }

    var lastScanRuntimes: [SimulatorRuntime] {
        let saved = store.lastScanRows.simulatorRuntimes
        guard !saved.isEmpty else { return [] }
        let live = Set(store.simulatorRuntimes.map(\.id))
        return saved.filter { !live.contains($0.id) }
    }

    var lastScanXcodeComponents: [XcodeComponent] {
        let saved = store.lastScanRows.xcodeComponents
        guard !saved.isEmpty else { return [] }
        let live = Set(store.xcodeComponents.map(\.kind))
        return saved.filter { !live.contains($0.kind) }
    }

    var lastScanProjectGroups: [ProjectGroup] {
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

    func sortedStandardToolIndices() -> [Int] {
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

    var simulatorSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.simulatorDevices.contains { filter.matches($0.safetyInfo) }
            || !visibleRunningSimulators.isEmpty
            || lastScanSimulators.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved simulators by id, in the list's order.
    func sortedSimulatorRowIDs() -> [UUID] {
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
    var visibleCoworkHold: CoworkVMImageScanPolicy.Hold? {
        guard let hold = store.coworkVMImageHold, currentSafetyFilter.matches(hold.safetyInfo) else { return nil }
        return hold
    }

    /// Simulators that are not shut down, shown under the ones that can be removed.
    var visibleRunningSimulators: [SimulatorDevice] {
        let filter = currentSafetyFilter
        return store.runningSimulatorDevices.filter { filter.matches($0.safetyInfo) }
    }

    private func visibleSimulatorIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.simulatorDevices.indices.filter { filter.matches(store.simulatorDevices[$0].safetyInfo) }
    }

    var runtimeSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.simulatorRuntimes.contains { filter.matches($0.safetyInfo) }
            || lastScanRuntimes.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved runtimes by id, in the list's order.
    func sortedRuntimeRowIDs() -> [String] {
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

    var xcodeComponentSectionVisible: Bool {
        let filter = currentSafetyFilter
        return store.xcodeComponents.contains { filter.matches($0.safetyInfo) }
            || lastScanXcodeComponents.contains { filter.matches($0.safetyInfo) }
    }

    /// Live and saved components by id, largest first. There is one per kind, so
    /// the list's other orders would change nothing worth the code.
    func sortedXcodeComponentRowIDs() -> [String] {
        let filter = currentSafetyFilter
        let list = store.xcodeComponents.filter { filter.matches($0.safetyInfo) }
            + lastScanXcodeComponents.filter { filter.matches($0.safetyInfo) }
        return list.sorted { $0.sizeBytes > $1.sizeBytes }.map(\.id)
    }

    private func visibleXcodeComponentIndices() -> [Int] {
        let filter = currentSafetyFilter
        return store.xcodeComponents.indices.filter { filter.matches(store.xcodeComponents[$0].safetyInfo) }
    }

    func mergedStandardRowEntries() -> [MergedDevStandardRow] {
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
        // And for the Claude Code sessions (#597).
        let liveSessions = visibleClaudeSessionTools()
        let savedSessions = liveSessions.isEmpty ? visibleSavedClaudeSessionTools() : []
        if !liveSessions.isEmpty {
            rows.append(.claudeSessions)
        } else if !savedSessions.isEmpty {
            rows.append(.savedClaudeSessions)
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
            case .claudeSessions: return liveSessions
            case .savedClaudeSessions: return savedSessions
            case .heldCoworkDisk: return []
            }
        }

        func entrySize(_ e: MergedDevStandardRow) -> Int64 {
            switch e {
            case .heldCoworkDisk: return hold?.sizeBytes ?? 0
            case .tool, .savedTool, .buildFolders, .savedBuildFolders, .finishedWorktrees, .savedFinishedWorktrees,
                 .claudeSessions, .savedClaudeSessions:
                return members(e).reduce(0) { $0 + $1.sizeBytes }
            }
        }

        func entryDate(_ e: MergedDevStandardRow) -> Date {
            switch e {
            case .heldCoworkDisk: return hold?.lastModified ?? .distantPast
            case .tool, .savedTool, .buildFolders, .savedBuildFolders, .finishedWorktrees, .savedFinishedWorktrees,
                 .claudeSessions, .savedClaudeSessions:
                return members(e).map(devToolModified).max() ?? .distantPast
            }
        }

        func entryName(_ e: MergedDevStandardRow) -> String {
            switch e {
            case .buildFolders, .savedBuildFolders: return String(localized: "Xcode build folders")
            case .finishedWorktrees, .savedFinishedWorktrees: return String(localized: "Git worktrees")
            case .claudeSessions, .savedClaudeSessions: return Self.claudeSessionsTitle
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
            // Not counted while the store refuses its tick.
            guard !store.awaitsPullRequest(tool) else { continue }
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

    func isDevToolMetadataPending(_ tool: DevTool) -> Bool {
        if store.pendingDevToolSizeIDs.contains(tool.id) { return true }
        guard store.isEnrichingDeveloper else { return false }
        return tool.standardizedPaths.contains { store.devToolRepoStatusByPath[$0] == nil }
    }

    func isArtifactMetadataPending(_ artifact: ProjectCacheArtifact) -> Bool {
        store.isEnrichingDeveloper && artifact.gitStatus == .unknown
    }

    func isSimulatorMetadataPending(_ device: SimulatorDevice) -> Bool {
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
    var developerTotalRowCount: Int {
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
            if isLoading || store.isScanQueued(.cachesAndDevTools) {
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

    enum DeveloperListRowID: Hashable {
        case tool(String)
        case buildFolders
        case finishedWorktrees
        case claudeSessions
        case heldCoworkDisk
        case simulators
        case runtimes
        case xcodeComponents
        case projects
    }

    /// Scroll to real content: even a zero-height anchor occupies a native List row.
    var firstDeveloperListRowID: DeveloperListRowID? {
        switch mergedStandardRowEntries().first {
        case .tool(let id, _): return .tool(id)
        case .buildFolders, .savedBuildFolders: return .buildFolders
        case .finishedWorktrees, .savedFinishedWorktrees: return .finishedWorktrees
        case .claudeSessions, .savedClaudeSessions: return .claudeSessions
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
struct ProjectSearchStatus: View {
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
struct ProjectGroupSkeletonCard: View {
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

extension View {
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
