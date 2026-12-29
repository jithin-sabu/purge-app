import AppKit
import SwiftUI

// The Claude Code sessions card (#597), drawn like the Xcode build folders card:
// one row per project, in two parts.
extension DevToolsView {
    typealias ClaudeSessionListRow = PartedCardRow<ClaudeCodeSessionScanPolicy.Part>

    static var claudeSessionsTitle: String { String(localized: "Claude Code sessions") }

    static func isClaudeSessions(_ tool: DevTool) -> Bool {
        ClaudeCodeSessionScanPolicy.projectPath(inLabel: tool.toolName) != nil
    }

    /// The live rows the filter shows, in the list's order.
    func visibleClaudeSessionTools() -> [DevTool] {
        sortedStandardToolIndices().map { store.devTools[$0] }.filter { Self.isClaudeSessions($0) }
    }

    /// The last scan's rows the live list doesn't have yet.
    func visibleSavedClaudeSessionTools() -> [DevTool] {
        let filter = currentSafetyFilter
        return lastScanTools.filter { Self.isClaudeSessions($0) && filter.matches($0.safetyInfo) }
            .sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func facts(of tool: DevTool) -> ClaudeCodeSessionScanPolicy.Facts? {
        ClaudeCodeSessionScanPolicy.projectPath(inLabel: tool.toolName).flatMap(ClaudeCodeSessionScanPolicy.facts(ofProject:))
    }

    func claudeSessionPart(of tool: DevTool) -> ClaudeCodeSessionScanPolicy.Part {
        Self.facts(of: tool)?.part ?? .unused
    }

    /// The card's model, read from the current selection.
    func claudeSessionGroup() -> ClaudeCodeSessionGroup? {
        let selected = store.scanSelection.devToolIDs
        return ClaudeCodeSessionGroup(members: visibleClaudeSessionTools().map {
            .init(id: $0.id, bytes: $0.sizeBytes, isSelected: selected.contains($0.id), part: claudeSessionPart(of: $0))
        })
    }

    func claudeSessionTools(in part: ClaudeCodeSessionScanPolicy.Part) -> [DevTool] {
        visibleClaudeSessionTools().filter { claudeSessionPart(of: $0) == part }
    }

    func toggleClaudeSessionsExpanded() {
        withoutAnimation { claudeSessionsExpanded.toggle() }
    }

    func toggleClaudeSessionPartExpanded(_ part: ClaudeCodeSessionScanPolicy.Part) {
        withoutAnimation {
            if expandedClaudeSessionParts.contains(part) {
                expandedClaudeSessionParts.remove(part)
            } else {
                expandedClaudeSessionParts.insert(part)
            }
        }
    }

    func claudeSessionListRows(tools: [DevTool]) -> [ClaudeSessionListRow] {
        ClaudeSessionListRow.rows(
            prefix: "cc", tools: tools, isExpanded: claudeSessionsExpanded,
            openParts: expandedClaudeSessionParts, part: claudeSessionPart
        )
    }

    /// The count, then what the rows are, in the two lines every card's text has.
    static func claudeSessionsSummary(projectCount: Int) -> String {
        String(localized: "\(projectCount) projects") + " · "
            + String(localized: "Past conversations with Claude Code. Nothing rebuilds them. Each project's memory notes stay.")
    }

    private static func title(of part: ClaudeCodeSessionScanPolicy.Part) -> String {
        switch part {
        case .folderGone: String(localized: "Project folder is gone")
        case .unused: String(localized: "Project not used lately")
        }
    }

    @ViewBuilder
    func claudeSessionListRowView(_ row: ClaudeSessionListRow, tools: [DevTool]) -> some View {
        switch row.kind {
        case .header:
            if let iconTool = tools.first {
                ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                    XcodeBuildFolderGroupHeader(
                        iconTool: iconTool,
                        folderCount: tools.count,
                        bytes: tools.reduce(0) { $0 + $1.sizeBytes },
                        isExpanded: claudeSessionsExpanded,
                        showsStub: row.showsStub,
                        selectionState: claudeSessionGroup()?.state ?? .none,
                        onToggleSelection: {
                            keyboard.highlight(DevRowKey.claudeSessions)
                            if let group = claudeSessionGroup() { apply(group.toggled()) }
                        },
                        onToggleExpanded: {
                            keyboard.highlight(DevRowKey.claudeSessions)
                            toggleClaudeSessionsExpanded()
                        },
                        customTitle: Self.claudeSessionsTitle,
                        customSummary: Self.claudeSessionsSummary(projectCount: tools.count),
                        selectAllLabel: String(localized: "Select all Claude Code sessions"),
                        showHint: Text("Show projects"),
                        hideHint: Text("Hide projects")
                    )
                }
                .scanListRow(DevRowKey.claudeSessions, in: keyboard, ring: .inside)
                .accessibilityElement(children: .contain)
            }
        case .part(let part, let count, let bytes):
            ScanSelectionScope(selection: store.scanSelection, isSelected: { _ in false }) { _ in
                XcodeBuildFolderPartHeader(
                    title: Self.title(of: part),
                    count: String(localized: "\(count) projects"),
                    bytes: bytes,
                    isExpanded: expandedClaudeSessionParts.contains(part),
                    showsElbow: row.isFirstChild,
                    showsStub: row.showsStub,
                    selectionState: claudeSessionGroup()?.state(in: part) ?? .none,
                    onToggleSelection: {
                        keyboard.highlight(DevRowKey.claudeSessionPart(part))
                        if let group = claudeSessionGroup() { apply(group.toggled(part: part)) }
                    },
                    onToggleExpanded: {
                        keyboard.highlight(DevRowKey.claudeSessionPart(part))
                        toggleClaudeSessionPartExpanded(part)
                    },
                    showHint: Text("Show projects"),
                    hideHint: Text("Hide projects")
                )
            }
            .scanListRow(DevRowKey.claudeSessionPart(part), in: keyboard, cornerRadius: AppStyle.Radius.md, ring: .inside)
        case .tool(let tool):
            claudeSessionRow(tool, isFirst: row.isFirstChild)
        case .footer:
            Color.clear
                .frame(height: XcodeBuildFolderTree.headerPadding)
                .accessibilityHidden(true)
        }
    }

    /// One project inside an open part, as a compact row of the tree.
    private func claudeSessionRow(_ tool: DevTool, isFirst: Bool) -> some View {
        let toolID = tool.id
        let facts = Self.facts(of: tool)
        let locations = { tool.paths.map { ScanRowLocation(url: $0, sizeBytes: tool.sizeBytes) } }
        return ScanSelectionScope(
            selection: store.scanSelection,
            isSelected: { $0.devToolIDs.contains(toolID) }
        ) { selected in
            XcodeBuildFolderRow(
                name: facts.map { ClaudeCodeSessionScanPolicy.displayName(ofFolder: $0.folder) } ?? tool.safetyInfo.headline,
                detail: facts.map(ClaudeCodeSessionScanPolicy.detail),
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

    /// The card from the last scan, read only.
    @ViewBuilder
    var lastScanClaudeSessionCard: some View {
        let tools = visibleSavedClaudeSessionTools()
        lastScanCard(
            tools: tools,
            title: Self.claudeSessionsTitle,
            summary: Self.claudeSessionsSummary(projectCount: tools.count),
            key: .claudeSessions
        )
    }
}
