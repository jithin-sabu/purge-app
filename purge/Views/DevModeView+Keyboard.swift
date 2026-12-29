import AppKit
import SwiftUI

// The rows the arrow keys walk on the Dev Tools tab, and what each key does.
extension DevToolsView {
    /// The rows the keys walk, in the order the list draws them.
    var keyboardRows: [[DevRowKey]] {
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
            case .savedClaudeSessions:
                keys.append(.claudeSessions)
            case .claudeSessions:
                keys.append(.claudeSessions)
                guard claudeSessionsExpanded, let group = claudeSessionGroup() else { continue }
                for part in group.parts {
                    keys.append(.claudeSessionPart(part))
                    if expandedClaudeSessionParts.contains(part) {
                        keys += group.members(in: part).map { .tool($0.id) }
                    }
                }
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
    var keyboardActions: ScanListKeyActions<DevRowKey> {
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
            case .claudeSessions:
                let live = visibleClaudeSessionTools()
                return (live.isEmpty ? visibleSavedClaudeSessionTools() : live).flatMap(\.paths)
            case .claudeSessionPart(let part): return claudeSessionTools(in: part).flatMap(\.paths)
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
                case .claudeSessions:
                    guard let group = claudeSessionGroup() else { return false }
                    apply(group.toggled())
                case .claudeSessionPart(let part):
                    guard let group = claudeSessionGroup(), !group.members(in: part).isEmpty else { return false }
                    apply(group.toggled(part: part))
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
                case .buildFolders, .buildFolderPart, .finishedWorktrees, .claudeSessions, .claudeSessionPart: return false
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
                case .claudeSessions: return !visibleClaudeSessionTools().isEmpty || !visibleSavedClaudeSessionTools().isEmpty
                case .claudeSessionPart(let part): return !claudeSessionTools(in: part).isEmpty
                // In the results whatever the filter, so hiding it clears the
                // highlight instead of handing it to another row.
                case .heldCoworkDisk: return store.coworkVMImageHold != nil
                }
            },
            parent: { key in
                switch key {
                case .artifact(let groupID, _): return .project(groupID)
                case .buildFolderPart: return .buildFolders
                case .claudeSessionPart: return .claudeSessions
                case .tool(let id):
                    // A build folder's row sits in its part of the card, a
                    // project's sessions in theirs, and a finished worktree's
                    // in its card.
                    guard let tool = store.devTools.first(where: { $0.id == id }) else { return nil }
                    if Self.isFinishedWorktree(tool) { return .finishedWorktrees }
                    if Self.isClaudeSessions(tool) { return .claudeSessionPart(claudeSessionPart(of: tool)) }
                    guard Self.isBuildFolder(tool) else { return nil }
                    return .buildFolderPart(buildFolderPart(of: tool))
                case .simulator, .runtime, .component, .project, .buildFolders, .finishedWorktrees, .claudeSessions,
                     .heldCoworkDisk:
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
                case .claudeSessions:
                    guard !claudeSessionsExpanded, !visibleClaudeSessionTools().isEmpty else { return false }
                    toggleClaudeSessionsExpanded()
                case .claudeSessionPart(let part):
                    guard !expandedClaudeSessionParts.contains(part) else { return false }
                    toggleClaudeSessionPartExpanded(part)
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
                case .claudeSessions:
                    guard claudeSessionsExpanded else { return false }
                    toggleClaudeSessionsExpanded()
                case .claudeSessionPart(let part):
                    guard expandedClaudeSessionParts.contains(part) else { return false }
                    toggleClaudeSessionPartExpanded(part)
                case .tool(let id):
                    guard expandedFinishedWorktrees.contains(id) else { return false }
                    toggleFinishedWorktreeExpanded(id)
                case .simulator, .runtime, .component, .artifact, .heldCoworkDisk: return false
                }
                return true
            }
        )
    }

    func highlightAction(_ key: DevRowKey) -> () -> Void {
        { [keyboard] in keyboard.highlight(key) }
    }
}
