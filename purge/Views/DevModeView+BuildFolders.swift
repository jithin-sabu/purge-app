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
        isBuildFolder(tool) || isFinishedWorktree(tool)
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

    func apply(_ change: XcodeBuildFolderGroup.Change) {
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

    /// One row of the Xcode build folders card (#480).
    struct BuildFolderListRow: Identifiable {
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
    func buildFolderListRows(tools: [DevTool]) -> [BuildFolderListRow] {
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
    func buildFolderListRowView(_ row: BuildFolderListRow, tools: [DevTool]) -> some View {
        switch row.kind {
        case .header:
            if let iconTool = tools.first {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    XcodeBuildFolderGroupHeader(
                        icon: .devTool(iconTool),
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
    var lastScanBuildFolderCard: some View {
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
}
