import AppKit
import SwiftUI

// The Xcode build folders card (#480).
extension DevToolsView {
    // MARK: Xcode build folders card (#480)

    static func isBuildFolder(_ tool: DevTool) -> Bool {
        XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName) != nil
    }

    /// A row drawn inside one of the cards instead of on its own.
    static func isInCard(_ tool: DevTool) -> Bool {
        isBuildFolder(tool) || isFinishedWorktree(tool) || isClaudeSessions(tool)
    }

    /// The live build folder rows the filter shows, in the list's order.
    func visibleBuildFolderTools() -> [DevTool] {
        sortedStandardToolIndices().map { store.devTools[$0] }.filter(Self.isBuildFolder)
    }

    /// The last scan's build folder rows the live list doesn't have yet.
    func visibleSavedBuildFolderTools() -> [DevTool] {
        let filter = currentSafetyFilter
        return lastScanTools.filter { Self.isBuildFolder($0) && filter.matches($0.safetyInfo) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    func buildFolderPart(of tool: DevTool) -> XcodeBuildFolderGroup.Part {
        let gone = XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName)
            .map(XcodeBuildFolderScanPolicy.isProjectGone) ?? false
        return gone ? .projectGone : .projectHere
    }

    /// The card's model, read from the current selection.
    func buildFolderGroup() -> XcodeBuildFolderGroup? {
        let selected = store.scanSelection.devToolIDs
        return XcodeBuildFolderGroup(members: visibleBuildFolderTools().map {
            .init(id: $0.id, bytes: $0.sizeBytes, isSelected: selected.contains($0.id), part: buildFolderPart(of: $0))
        })
    }

    func buildFolderTools(in part: XcodeBuildFolderGroup.Part) -> [DevTool] {
        visibleBuildFolderTools().filter { buildFolderPart(of: $0) == part }
    }

    func apply<Part>(_ change: PartedRowGroup<Part>.Change) {
        for id in change.select { store.setDevToolSelected(id: id, isSelected: true) }
        for id in change.deselect { store.setDevToolSelected(id: id, isSelected: false) }
    }

    /// The card opens and closes at once, with no animation. The list
    /// animates inserted rows its own way, fading them in and sliding them up
    /// from below, which read as a cut opening in the card rather than the box
    /// growing, and SwiftUI offers no way to change it.
    func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private static func title(of part: XcodeBuildFolderPart) -> String {
        switch part {
        case .projectGone: String(localized: "Built from a folder that's gone")
        case .projectHere: String(localized: "Built from a folder still here")
        }
    }

    func toggleBuildFoldersExpanded() {
        withoutAnimation { buildFoldersExpanded.toggle() }
    }

    func toggleBuildFolderPartExpanded(_ part: XcodeBuildFolderGroup.Part) {
        withoutAnimation {
            if expandedBuildFolderParts.contains(part) {
                expandedBuildFolderParts.remove(part)
            } else {
                expandedBuildFolderParts.insert(part)
            }
        }
    }

    typealias BuildFolderListRow = PartedCardRow<XcodeBuildFolderPart>

    /// The Xcode build folders card's rows (#480).
    func buildFolderListRows(tools: [DevTool]) -> [BuildFolderListRow] {
        BuildFolderListRow.rows(
            prefix: "bf", tools: tools, isExpanded: buildFoldersExpanded, openParts: expandedBuildFolderParts, part: buildFolderPart
        )
    }

    @ViewBuilder
    func buildFolderListRowView(_ row: BuildFolderListRow, tools: [DevTool]) -> some View {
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
                    title: Self.title(of: part),
                    count: String(localized: "\(count) folders"),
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
        case .tool(let tool):
            buildFolderRow(tool, isFirst: row.isFirstChild)
        case .footer:
            Color.clear
                .frame(height: XcodeBuildFolderTree.headerPadding)
                .accessibilityHidden(true)
        }
    }

    /// The project a folder was built from, and when.
    private static func detail(of facts: XcodeBuildFolderScanPolicy.FolderFacts) -> String? {
        guard let project = facts.project else { return nil }
        guard let lastBuilt = facts.lastBuilt else { return project }
        return project + " · " + lastBuilt.formatted(date: .abbreviated, time: .omitted)
    }

    /// One folder inside an open part, as a compact row of the tree.
    private func buildFolderRow(_ tool: DevTool, isFirst: Bool) -> some View {
        let toolID = tool.id
        let path = XcodeBuildFolderScanPolicy.folderPath(inLabel: tool.toolName) ?? ""
        let facts = XcodeBuildFolderScanPolicy.facts(ofFolder: path)
        let locations = { tool.paths.map { ScanRowLocation(url: $0, sizeBytes: tool.sizeBytes) } }
        return ScanSelectionScope(
            selection: store.scanSelection,
            isSelected: { $0.devToolIDs.contains(toolID) }
        ) { selected in
            XcodeBuildFolderRow(
                name: facts?.name ?? URL(fileURLWithPath: path).lastPathComponent,
                detail: facts.flatMap(Self.detail),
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
    var lastScanBuildFolderCard: some View {
        let tools = visibleSavedBuildFolderTools()
        lastScanCard(
            tools: tools,
            title: String(localized: "Xcode build folders"),
            summary: XcodeBuildFolderGroupHeader.summary(folderCount: tools.count),
            key: .buildFolders
        )
    }

    /// A closed card in parts from the last scan. The Claude Code sessions card
    /// is drawn with it too (#597).
    @ViewBuilder
    func lastScanCard(tools: [DevTool], title: String, summary: String, key: DevRowKey) -> some View {
        if let iconTool = tools.first {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                LastScanRowMarker()
                    .frame(width: 24)
                AdaptiveBrandIconImage(source: .devTool(iconTool), squareSize: AppStyle.Row.listIconFrameSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(title)
                        .font(AppStyle.Typography.rowTitle)
                    Text(summary)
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
            .onTapGesture(perform: highlightAction(key))
            .help(LastScanRowMarker.help)
            .devToolsGroupCardChrome()
            .scanListRow(key, in: keyboard)
            .opacity(0.55)
            .accessibilityElement(children: .combine)
            .accessibilityHint(LastScanRowMarker.help)
        }
    }
}
