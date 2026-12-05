import AppKit
import SwiftUI

// The Git worktrees card (#483, #530).
extension DevToolsView {
    // MARK: Git worktrees card (#483, #530)

    /// Only while the worktree itself is on the row: once it has gone, a
    /// build folder left behind shows as a row of its own.
    static func isFinishedWorktree(_ tool: DevTool) -> Bool {
        guard let worktree = FinishedWorktreeScanPolicy.worktreePath(inLabel: tool.toolName) else { return false }
        return tool.standardizedPaths.contains(worktree)
    }

    /// The live worktree rows the filter shows, in the list's order.
    func visibleFinishedWorktreeTools() -> [DevTool] {
        sortedStandardToolIndices().map { store.devTools[$0] }.filter(Self.isFinishedWorktree)
    }

    /// The last scan's worktree rows the live list doesn't have yet.
    func visibleSavedFinishedWorktreeTools() -> [DevTool] {
        let filter = currentSafetyFilter
        return lastScanTools.filter { Self.isFinishedWorktree($0) && filter.matches($0.safetyInfo) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// The card's model, read from the current selection.
    func finishedWorktreeGroup() -> FinishedWorktreeGroup? {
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
    static func groupedByState(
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
    func visibleKeptWorktrees() -> [FinishedWorktreeScanPolicy.Kept] {
        guard currentSafetyFilter != .safe else { return [] }
        return FinishedWorktreeScanPolicy.keptWorktrees()
    }

    func apply(_ change: FinishedWorktreeGroup.Change) {
        for id in change.select { store.setDevToolSelected(id: id, isSelected: true) }
        for id in change.deselect { store.setDevToolSelected(id: id, isSelected: false) }
    }

    func toggleFinishedWorktreesExpanded() {
        withoutAnimation { finishedWorktreesExpanded.toggle() }
    }

    /// Shows or hides one worktree's build folders. Each starts closed.
    func toggleFinishedWorktreeExpanded(_ id: String) {
        withoutAnimation {
            if expandedFinishedWorktrees.contains(id) {
                expandedFinishedWorktrees.remove(id)
            } else {
                expandedFinishedWorktrees.insert(id)
            }
        }
    }

    /// Whether a finished worktree in the card has build folders to show.
    func finishedWorktreeHasBuildFolders(_ id: String) -> Bool {
        guard let tool = visibleFinishedWorktreeTools().first(where: { $0.id == id }) else { return false }
        return !Self.buildFolderPaths(of: tool).isEmpty
    }

    /// One row of the finished worktrees card.
    struct FinishedWorktreeListRow: Identifiable {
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
    func finishedWorktreeListRows(tools: [DevTool]) -> [FinishedWorktreeListRow] {
        let kept = visibleKeptWorktrees()
        let hasChildren = !tools.isEmpty || !kept.isEmpty
        var rows = [FinishedWorktreeListRow(kind: .header, id: "fw-header", showsStub: finishedWorktreesExpanded && hasChildren)]
        let footer = FinishedWorktreeListRow(kind: .footer, id: "fw-footer")
        guard finishedWorktreesExpanded, hasChildren else { return rows + [footer] }
        if !tools.isEmpty, !showsPullRequests, !pullRequestHintDismissed, GitHubPullRequests.isInstalled {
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
        if !kept.isEmpty {
            rows.append(FinishedWorktreeListRow(
                kind: .keptHeader(count: kept.count), id: "fw-kept-header", isFirstChild: tools.isEmpty, showsStub: true
            ))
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

    /// The kept-only header's second line (#534).
    private static func keptOnlyWorktreeSummary(count: Int) -> String {
        String(localized: "\(count) worktrees") + " · " + String(localized: "None can go yet")
    }

    /// The icon the worktree rows get from their definition, for the kept-only
    /// header, which has no row to take it from (#534).
    private static let gitWorktreeIcon = AdaptiveBrandIconImage.Source.glyph(
        slug: BrandIconMapping.slug(forDefinitionKey: FinishedWorktreeScanPolicy.explanationKey) ?? "git",
        fallbackSymbol: CacheKind.code.symbolName
    )

    @ViewBuilder
    func finishedWorktreeListRowView(_ row: FinishedWorktreeListRow, tools: [DevTool]) -> some View {
        switch row.kind {
        case .header:
            if let iconTool = tools.first {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    XcodeBuildFolderGroupHeader(
                        icon: .devTool(iconTool),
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
            } else {
                // Every worktree stays (#534): nothing to tick, so a lock and
                // no size. Its rows are display only.
                let keptCount = visibleKeptWorktrees().count
                XcodeBuildFolderGroupHeader(
                    icon: Self.gitWorktreeIcon,
                    folderCount: keptCount,
                    bytes: 0,
                    isExpanded: finishedWorktreesExpanded,
                    showsStub: row.showsStub,
                    selectionState: .none,
                    onToggleSelection: {},
                    onToggleExpanded: {
                        keyboard.highlight(DevRowKey.finishedWorktrees)
                        toggleFinishedWorktreesExpanded()
                    },
                    customTitle: String(localized: "Git worktrees"),
                    customSummary: Self.keptOnlyWorktreeSummary(count: keptCount),
                    isLocked: true
                )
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
            KeptWorktreesHeader(count: count, showsElbow: row.isFirstChild)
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
    var lastScanFinishedWorktreeCard: some View {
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
}
