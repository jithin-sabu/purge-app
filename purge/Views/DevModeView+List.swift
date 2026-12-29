import AppKit
import SwiftUI

// The sections of the Dev Tools list: tools, simulators, runtimes, Xcode
// components and projects, with their headers and row motion.
extension DevToolsView {
    var developerListOnly: some View {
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
            standardListRows

            simulatorListSection

            runtimeListSection

            xcodeComponentListSection

            projectListSection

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

    /// The tool rows, build folders, finished worktrees, Claude Code sessions and the held Cowork disk,
    /// in one sorted run.
    private var standardListRows: some View {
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
            case .claudeSessions:
                // Drawn like the build folders card (#597).
                let tools = visibleClaudeSessionTools()
                let rows = claudeSessionListRows(tools: tools)
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let slice = XcodeBuildFolderCardSlice.at(index, of: rows.count)
                    claudeSessionListRowView(row, tools: tools)
                        .modifier(XcodeBuildFolderCardChrome(slice: slice))
                        .id(row.isHeader ? AnyHashable(DeveloperListRowID.claudeSessions) : AnyHashable(row.id))
                        .listRowInsets(XcodeBuildFolderCardSlice.listInsets)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .transition(row.isHeader || row.isFooter ? rowInsertionTransition : .identity)
                }
            case .savedClaudeSessions:
                lastScanClaudeSessionCard
                    .id(DeveloperListRowID.claudeSessions)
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
    }

    /// iOS Simulators: the devices found, then the ones saved from the last scan.
    @ViewBuilder
    private var simulatorListSection: some View {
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
    }

    /// Simulator Runtimes.
    @ViewBuilder
    private var runtimeListSection: some View {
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
    }

    /// Xcode Components.
    @ViewBuilder
    private var xcodeComponentListSection: some View {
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
    }

    /// Projects: a card for each, or skeleton cards while the first ones are found.
    @ViewBuilder
    private var projectListSection: some View {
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

    var expandCollapseAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86, blendDuration: 0.08)
    }

    var expandCollapseTransition: AnyTransition {
        .opacity
    }

    var cleaningRowRemovalTransition: AnyTransition {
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
}
