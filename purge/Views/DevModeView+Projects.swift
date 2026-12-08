import AppKit
import SwiftUI

// Project cards on the Dev Tools tab, and how their rows are picked.
extension DevToolsView {
    /// Resolves a group by identity rather than by position.
    ///
    /// The row helpers below are read from closures that SwiftUI re-invokes on its own
    /// schedule — `ScanSelectionScope` exists precisely so a selection change re-renders
    /// the checkbox without rebuilding the whole list. A rescan replaces `projectGroups`
    /// wholesale, so a position captured when the row was first built can point past the
    /// end of the new array by the time such a closure runs. Identity survives that;
    /// a position does not.
    func projectGroupIndex(forID id: String) -> Int? {
        store.projectGroups.firstIndex { $0.id == id }
    }

    func eligibleArtifactIndices(forGroupID id: String) -> [Int] {
        guard let gi = projectGroupIndex(forID: id) else { return [] }
        return eligibleArtifactIndices(forGroupIndex: gi)
    }

    private func projectSelectTriState(forGroupID id: String) -> SelectAllTriState {
        guard let gi = projectGroupIndex(forID: id) else { return .none }
        return projectSelectTriState(forGroupIndex: gi)
    }

    func toggleProjectEligibleSelection(groupID id: String) {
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

    func sortedVisibleArtifactIndices(forGroup gi: Int) -> [Int] {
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

    func toolShowsUncommitted(_ tool: DevTool) -> Bool {
        tool.standardizedPaths.contains { store.devToolRepoStatusByPath[$0] == .dirty }
    }

    func eligibleProjectArtifactPairs() -> [(Int, Int)] {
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

    @ViewBuilder
    func projectGroupCard(for group: ProjectGroup, groupIndex _: Int, isExpanded: Bool) -> some View {
        if let currentGroupIndex = store.projectGroups.firstIndex(where: { $0.id == group.id }) {
            let visibleIndices = sortedVisibleArtifactIndices(forGroup: currentGroupIndex)
            let artifacts = visibleIndices.map { store.projectGroups[currentGroupIndex].artifacts[$0] }
            let canExpand = artifacts.count > 1
            // The one folder when only one is on show, else the project.
            let revealURL: URL = artifacts.count == 1 ? artifacts[0].path : group.rootPath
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
                    ScanRowContextMenu(isMenuActive: .constant(false)) { () -> [ScanRowMenuEntry] in
                        let exclude: [ScanRowMenuEntry] = [
                            .action(title: String(localized: "Exclude project from scans")) {
                                store.excludeProjectGroupFromScans(groupID: group.id)
                            },
                            .separator,
                        ]
                        return exclude + FinderReveal.menuEntries(for: [ScanRowLocation(url: revealURL)])
                    }
                }
                // The overlay only answers a secondary click, which VoiceOver and the
                // keyboard cannot produce.
                .accessibilityAction(named: Text("Exclude project from scans")) {
                    store.excludeProjectGroupFromScans(groupID: group.id)
                }
                .accessibilityAction(named: Text("Show in Finder")) {
                    FinderReveal.show(revealURL)
                }
                .accessibilityAction(named: Text("Copy Path")) {
                    FinderReveal.copyPaths([revealURL])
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
    func lastScanProjectGroupCard(_ group: ProjectGroup) -> some View {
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
    func projectBadge(level: SafetyLevel) -> some View {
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

    func toggleProjectExpanded(_ groupID: String) {
        withAnimation(expandCollapseAnimation) {
            if expandedProjectRoots.contains(groupID) {
                expandedProjectRoots.remove(groupID)
            } else {
                expandedProjectRoots.insert(groupID)
            }
        }
    }
}
