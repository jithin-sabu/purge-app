import AppKit
import Foundation

/// Which page the Overview tab shows.
nonisolated enum OverviewPage: Equatable, Sendable {
    case summary
    /// Everything else opened as its own page: the map above the list (#159).
    case everythingElse
}

/// Where the Everything else walk stands right now.
nonisolated enum EverythingElsePhase: Equatable, Sendable {
    case notMeasured
    /// Waiting in the scan queue behind another step.
    case waiting
    case measuring
    /// A finished walk is on screen, the last session's or this one's, and a
    /// new one is waiting or running behind it. The map stays usable and takes
    /// the new figures when the walk is done.
    case refreshing
    case ready
}

/// How far a walk running behind the one on screen has got, in groups.
nonisolated struct EverythingElseRefreshProgress: Equatable, Sendable {
    var finishedGroups: Int
    var plannedGroups: Int
}

/// Everything the Everything else breakdown is computed from, so it is rebuilt
/// only when one of these changes rather than on every render.
struct EverythingElseBreakdownKey: Equatable {
    let inputsRevision: Int
    let measurementRevision: Int
    let everythingElseBytes: Int64
    let trashBytes: Int64?
    let excludedPaths: Set<String>
}

/// A folder opened on the map being sized, and how far along, 0...1 (#437).
nonisolated struct EverythingElseFolderSizing: Equatable, Sendable {
    let path: String
    let name: String
    var fraction: Double
}

/// Everything an opened folder's tiles are computed from.
struct EverythingElseLevelKey: Equatable {
    let openPaths: [String]
    let contentsRevision: Int
    let inputsRevision: Int
    let measurementRevision: Int
    let excludedPaths: Set<String>
}

/// The Everything else walk (#159, #220): measuring on demand, and the read-only
/// breakdown the drill-in shows. There is no delete path in this file, and the
/// views built on it have none either; the only ways out of these screens are
/// Show in Finder, Copy Path, opening another app or tab, and excluding a folder
/// from scans.
extension PurgeStore {
    var everythingElsePhase: EverythingElsePhase {
        let showsFinishedWalk = everythingElseMeasurement?.isComplete == true
        if scanQueue.active == .everythingElse || isMeasuringEverythingElse {
            return showsFinishedWalk ? .refreshing : .measuring
        }
        if scanQueue.isQueued(.everythingElse) {
            return showsFinishedWalk ? .refreshing : .waiting
        }
        return showsFinishedWalk ? .ready : .notMeasured
    }

    /// The Overview row was clicked: Everything else as its own page, measured
    /// if this session has no result yet.
    func showEverythingElsePage() {
        closeEverythingElseFolders(keeping: 0)
        overviewPage = .everythingElse
        selectedTab = .overview
        requestScanIfNeeded(.everythingElse)
    }

    func showOverviewSummary() {
        overviewPage = .summary
    }

    /// Measure again, ahead of anything waiting in the queue.
    func measureEverythingElseAgain() {
        requestScan(.everythingElse)
    }

    /// Returns once no walk is running or waiting and the open folders sized
    /// again after the last one landed have landed too. Anything that has to
    /// see a walk's whole outcome waits here, not on a clock.
    func waitUntilEverythingElseSettled() async {
        // A walk asked for while the resize runs cancels it, and can land and
        // start a resize of its own before this wakes, so the queue and the
        // resize are checked again once the resize ends. A cancelled caller
        // stops: its waits return at once, so it would otherwise spin.
        var resize: Task<Void, Never>?
        repeat {
            await waitUntilSettled(.everythingElse)
            resize = everythingElseResizeTask
            await resize?.value
        } while !Task.isCancelled
            && (scanQueue.active == .everythingElse || scanQueue.isQueued(.everythingElse)
                || (everythingElseResizeTask != nil && everythingElseResizeTask != resize))
    }

    /// Returns once the folder opened last is sized and on the map, the
    /// folders it passes through to included, or has closed because it can't
    /// be read. Returns at once when nothing is being sized.
    func waitForEverythingElseFolderSizing() async {
        // A sizing that lands on a folder it passes through starts the next
        // one before it ends, so this follows the chain to its last link.
        while let sizing = everythingElseFolderTask {
            await sizing.value
            if everythingElseFolderTask == sizing { return }
        }
    }

    /// Returns once the grace period of the last open is over: the map has
    /// moved, with or without the folder's tiles.
    func waitForEverythingElseOpenGrace() async {
        await everythingElseOpenGraceTask?.value
    }

    /// Stops the walk, running or waiting, and leaves the rest of the queue alone.
    /// The page goes back to the last walk that finished, or to "Not measured".
    func stopEverythingElse() {
        scanQueue.remove(.everythingElse)
        scanQueueForcedSteps.remove(.everythingElse)
        guard scanQueue.active == .everythingElse else { return }
        // The runner awaits this step, then moves on to whatever is waiting.
        scanQueueStepTask?.cancel()
    }

    /// The scan queue's Everything else step. Groups fill in as their roots
    /// finish. A walk that is stopped leaves nothing half-measured behind: the
    /// last finished walk comes back, or none.
    ///
    /// With a finished walk on screen (the last session's, read at launch, or
    /// this one's), the new walk runs behind it: the page keeps showing it and
    /// stays usable, and the new figures replace it in one step when the walk
    /// is done. A walk of a big home folder reads millions of entries and takes
    /// longer than anyone should wait for a page to open.
    ///
    /// Folders open on that map are sized again before the walk starts, the
    /// one on screen first, and each shows its new tiles as soon as it is
    /// sized (#527). Someone who deleted a folder inside the one they are
    /// looking at sees it go in seconds, not after the whole walk.
    func measureEverythingElse() async {
        refreshPermission()
        everythingElseMeasureGeneration += 1
        let generation = everythingElseMeasureGeneration
        everythingElseResizeTask?.cancel()
        everythingElseResizeTask = nil
        let access: ScanAccess = hasFullDiskAccess ? .full : .limited
        // A walk made without Full Disk Access is not shown behind one with it:
        // the groups it could not read would land as new tiles all at once.
        let previous = everythingElseMeasurement.flatMap { shown in
            shown.isComplete && !(shown.access == .limited && access == .full) ? shown : nil
        }
        isMeasuringEverythingElse = true
        if previous == nil {
            // Opened folders were claimed against the last walk's figures.
            closeEverythingElseFolders(keeping: 0)
            everythingElseFolderContents = [:]
            everythingElseStaleContents = []
            everythingElseTileBaselines = [:]
            everythingElseOpenableCache = [:]
            everythingElseFolderContentsRevision &+= 1
        }
        // After the folders closed above, which may have asked for one.
        everythingElseMapResizeTasks.values.forEach { $0.cancel() }
        everythingElseMapResizeTasks = [:]
        var measurement = EverythingElseMeasurement(access: access)
        if previous == nil {
            everythingElseMeasurement = measurement
            everythingElseMeasurementRevision &+= 1
        } else {
            everythingElseRefreshProgress = EverythingElseRefreshProgress(finishedGroups: 0, plannedGroups: 0)
        }
        defer {
            if everythingElseMeasureGeneration == generation {
                isMeasuringEverythingElse = false
                everythingElseRefreshProgress = nil
            }
        }
        // Sized again before the walk, so not again once it lands.
        var sizedBeforeWalk: Set<String> = []
        if previous != nil {
            sizedBeforeWalk = await resizeOpenEverythingElseFoldersFirst(generation: generation, access: access)
            guard everythingElseMeasureGeneration == generation else { return }
        }
        // Any sizing numbered after this one started while the walk ran.
        let lastSizingBeforeWalk = everythingElseSizingsStarted

        // What the other tabs measured this session: the walk counts it without
        // reading it again, and the breakdown takes it back out as before.
        // Stopped while the open folders were sized, the walk never starts.
        let events = Task.isCancelled
            ? AsyncStream { $0.finish() }
            : scanSources.everythingElse(access, sizesMeasuredByOtherTabs())
        for await event in events {
            guard everythingElseMeasureGeneration == generation else { return }
            guard !Task.isCancelled else { break }
            measurement.apply(event)
            // Progress inside a root changes no figure, so the breakdown and
            // the map stay cached; only the ring moves.
            if case .progress = event {
                if previous == nil { everythingElseMeasurement = measurement }
                continue
            }
            if previous == nil {
                everythingElseMeasurement = measurement
                everythingElseMeasurementRevision &+= 1
            } else {
                let progress = EverythingElseRefreshProgress(
                    finishedGroups: measurement.finishedGroupCount,
                    plannedGroups: measurement.plannedGroups.count
                )
                if progress != everythingElseRefreshProgress { everythingElseRefreshProgress = progress }
            }
        }
        guard everythingElseMeasureGeneration == generation else { return }
        if Task.isCancelled {
            // A walk behind the map never wrote to it, so what shows is still
            // the walk before, with any folder sized again since carried in.
            if previous == nil, everythingElseMeasurement != nil {
                everythingElseMeasurement = nil
                everythingElseMeasurementRevision &+= 1
            }
            // A stopped walk may have stopped the sizing of open folders that
            // were still from the walk before: they are sized again against
            // the figures back on screen.
            let stale = (everythingElseOpenFolders + everythingElsePendingFolders).filter {
                everythingElseStaleContents.contains(OverviewSizedItem.normalized($0.path))
            }
            resizeEverythingElseFolders(stale)
            return
        }
        measurement.isComplete = true
        measurement.completedAt = Date()
        everythingElseMeasurement = measurement
        everythingElseMeasurementRevision &+= 1
        // Each tile is the new walk's figure now. A folder sized just before
        // the walk and unchanged since still moves its tile from that sizing.
        // Any other sizing from before the walk landed says nothing about
        // what changed since, so it moves no tile.
        everythingElseWalksLanded &+= 1
        // The new walk counted what is on disk now, Trash included.
        everythingElseTrashedTiles = []
        let sizedJustBefore = previous == nil ? [] : sizedBeforeWalk.subtracting(everythingElseStaleContents)
        everythingElseTileBaselines = everythingElseTileBaselines.filter { path, baseline in
            sizedJustBefore.contains(path) && baseline.order <= lastSizingBeforeWalk
        }
        if previous != nil {
            // Folders opened while the walk ran, or waiting to open, stay open,
            // claimed against the new figures. Those with contents from
            // before the walk are sized again so their tiles add up to the new
            // ones. A folder still on its first sizing is not: that sizing ran
            // during the walk, as it did before #527. Nor is a folder sized
            // just before this walk. Any other folder is sized again when next
            // opened.
            let openFolders = everythingElseOpenFolders + everythingElsePendingFolders
            let openPaths = Set(openFolders.map { OverviewSizedItem.normalized($0.path) })
            everythingElseFolderContents = everythingElseFolderContents.filter { openPaths.contains($0.key) }
            // The rest of what is kept was sized against the walk before. A
            // folder sized before the walk that changed on disk since stays
            // stale too.
            let changedSince = everythingElseStaleContents
            everythingElseStaleContents = Set(everythingElseFolderContents.keys)
                .subtracting(sizedBeforeWalk.subtracting(changedSince))
            everythingElseOpenableCache = [:]
            everythingElseFolderContentsRevision &+= 1
            everythingElseRefreshLandedCount &+= 1
            resizeEverythingElseFolders(openFolders.filter {
                everythingElseStaleContents.contains(OverviewSizedItem.normalized($0.path))
            })
        }
        if let saved = SavedEverythingElse(measurement) {
            lastScanStore?.saveEverythingElse(saved)
        }
    }

    /// The unsorted space split into groups, or nil before the first measure.
    /// Claims against the five categories as they stand now, so a rescan of App
    /// Caches moves bytes between App Data and App Caches without a new walk.
    /// `trashBytes` is `TrashStore`'s figure, nil when the Trash can't be read.
    func everythingElseBreakdown(totalBytes: Int64, freeBytes: Int64, trashBytes: Int64?) -> EverythingElseBreakdown? {
        guard let measurement = everythingElseMeasurement else { return nil }
        let overview = overviewBreakdown(totalBytes: totalBytes, freeBytes: freeBytes)
        let key = EverythingElseBreakdownKey(
            inputsRevision: categoryInputsRevision,
            measurementRevision: everythingElseMeasurementRevision,
            everythingElseBytes: overview.everythingElseBytes,
            trashBytes: trashBytes,
            excludedPaths: excludedPaths
        )
        if let cached = everythingElseBreakdownCache, cached.key == key {
            return cached.breakdown
        }
        // Keys are symlink-resolved, which spells `/var` where the walk says
        // `/private/var`; both go through the same normalization first.
        let exclusions = ScanExclusions(keys: Set(excludedPaths.map(OverviewSizedItem.normalized)))
        // A tile whose folder sits in the Trash now is counted in the Trash's
        // tile alone (#527).
        let trashed = everythingElseTrashedTiles
        let breakdown = EverythingElseBreakdown(
            measurement: measurement.droppingFolders {
                exclusions.covers(path: $0) || trashed.contains(OverviewSizedItem.normalized($0))
            },
            claimedFirst: overviewLiveItemsInClaimOrder(),
            everythingElseBytes: overview.everythingElseBytes,
            trashBytes: trashBytes,
            includesRecordedFigures: overviewShowsRecordedFigures()
        )
        everythingElseBreakdownCache = (key, breakdown)
        return breakdown
    }

    /// "Exclude from Scans" on an Everything else row: the folder joins the
    /// Excluded Paths list in Settings, where it can be put back, and every tab's
    /// rows under it go too, so nothing excluded stays ready to clean. Nothing
    /// is deleted; the remainder absorbs its bytes.
    func hideFromEverythingElse(_ folder: EverythingElseFolder) {
        // An opened folder at or under the excluded one closes with it.
        if let index = everythingElseOpenFolders.firstIndex(where: { PathContainment.isSameOrInside($0.path, folder.path) }) {
            closeEverythingElseFolders(keeping: index)
        }
        excludeFoldersFromScans([folder.url])
    }

    // MARK: Opening a folder (#437)

    /// Whether a folder tile can be opened to show the folders inside it. A
    /// folder inside an opened one can when its sizing found it could; a tile
    /// on the whole map, by its group and the access the scan has now.
    func everythingElseCanOpen(_ folder: EverythingElseFolder) -> Bool {
        let path = OverviewSizedItem.normalized(folder.path)
        if let open = everythingElseOpenFolders.last,
           let contents = everythingElseFolderContents[OverviewSizedItem.normalized(open.path)],
           contents.folders.contains(where: { $0.path == path }) {
            return contents.openablePaths.contains(path)
        }
        // Asked for every tile on every render. A URL made without
        // `isDirectory` would stat the disk, and a limited scan's answer
        // reads links on the way, so each answer is kept until the next walk.
        let access: ScanAccess = hasFullDiskAccess ? .full : .limited
        let key = "\(access == .full ? "full" : "limited") \(folder.group.rawValue) \(path)"
        if let known = everythingElseOpenableCache[key] { return known }
        let canOpen = EverythingElseFolderOpening.canOpen(
            URL(fileURLWithPath: path, isDirectory: true),
            group: folder.group,
            access: access,
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        everythingElseOpenableCache[key] = canOpen
        return canOpen
    }

    /// How long an open waits for the folder's sizing before the map moves. A
    /// folder sized within it zooms straight into its tiles; a slower one zooms
    /// into its own tile and is measured under the glass.
    static let everythingElseOpenGrace: UInt64 = 250_000_000

    /// A folder that holds only one folder opens through to it, this many
    /// steps at most, so a chain like `Metadata/CoreSpotlight` is one click.
    static let everythingElsePassThroughLimit = 8
    /// Passed through when everything beside that one folder is under this
    /// share of the level: a few loose files or an empty folder would
    /// otherwise stop it, and the map would show one tile anyway.
    static let everythingElsePassThroughShare = 0.01

    /// Opens a folder on the map: its folders replace the map, sized now unless
    /// this walk already sized them. Only a folder on the map as it stands can
    /// be opened, so the path always runs down from a tile. The map waits
    /// `everythingElseOpenGrace` for the sizing before it moves, and a folder
    /// whose only content is one folder that opens is passed through.
    func openEverythingElseFolder(_ folder: EverythingElseFolder) {
        switch everythingElsePhase {
        case .ready, .refreshing:
            break
        case .notMeasured, .waiting, .measuring:
            return
        }
        guard everythingElseCanOpen(folder) else { return }
        everythingElseOpenGeneration += 1
        let generation = everythingElseOpenGeneration
        everythingElsePendingFolders = [folder]
        everythingElseOpenGraceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.everythingElseOpenGrace)
            guard let self, self.everythingElseOpenGeneration == generation else { return }
            self.showPendingEverythingElseFolders()
        }
        continueOpeningEverythingElseFolder(folder)
    }

    /// Goes back up the path: `count` folders stay open, 0 shows the whole map.
    /// A folder passed through closes too, since its level is one tile
    /// filling the map, with nothing to zoom back out to. An open still
    /// waiting to show is dropped, and a sizing for a folder that closes stops.
    func closeEverythingElseFolders(keeping count: Int) {
        let outermost = everythingElseOpenFolders.first
        everythingElseOpenGeneration += 1
        everythingElsePendingFolders = []
        let passedThrough = everythingElsePassedThroughFolders()
        var kept = max(0, min(count, everythingElseOpenFolders.count))
        while kept > 0, kept < everythingElseOpenFolders.count,
              passedThrough.contains(OverviewSizedItem.normalized(everythingElseOpenFolders[kept - 1].path)) {
            kept -= 1
        }
        if kept < everythingElseOpenFolders.count {
            everythingElseOpenFolders.removeSubrange(kept...)
        }
        // A stopped sizing leaves its folders marked stale, so reopening one
        // sizes it again.
        if everythingElseOpenFolders.isEmpty {
            everythingElseResizeTask?.cancel()
            everythingElseResizeTask = nil
        }
        if let sizing = everythingElseFolderSizing,
           !everythingElseOpenFolders.contains(where: { OverviewSizedItem.normalized($0.path) == sizing.path }) {
            cancelEverythingElseFolderSizing()
        }
        // A folder sized before a walk that closes: the walk stops waiting.
        if let preSizing = everythingElsePreSizing,
           !everythingElseOpenFolders.contains(where: { OverviewSizedItem.normalized($0.path) == preSizing.path }) {
            preSizing.abandon()
        }
        // Back up to a folder that changed on disk while a folder below it
        // was on screen (#527): its old tiles show until the new ones land.
        if let shown = everythingElseOpenFolders.last,
           everythingElseStaleContents.contains(OverviewSizedItem.normalized(shown.path)) {
            scheduleEverythingElseWatchResize()
        }
        // Back on the whole map, where nothing is watched: the tile of the
        // folder that was outermost follows what changed under it.
        if everythingElseOpenFolders.isEmpty, let outermost {
            resizeEverythingElseMapFolder(outermost)
        }
    }

    /// The tiles for the folder open now, or nil on the whole map and while its
    /// sizing runs. Claimed against the categories and the groups before the
    /// outermost open folder, as the breakdown claims, so the tiles add up to it.
    func everythingElseOpenLevel() -> EverythingElseFolderLevel? {
        guard let top = everythingElseOpenFolders.first, let open = everythingElseOpenFolders.last else { return nil }
        let key = EverythingElseLevelKey(
            openPaths: everythingElseOpenFolders.map(\.path),
            contentsRevision: everythingElseFolderContentsRevision,
            inputsRevision: categoryInputsRevision,
            measurementRevision: everythingElseMeasurementRevision,
            excludedPaths: excludedPaths
        )
        if let cached = everythingElseLevelCache, cached.key == key {
            return cached.level
        }
        let level = everythingElseLevel(for: open, top: top)
        everythingElseLevelCache = (key, level)
        return level
    }

    /// The open folders, by normalized path, that open straight through to the
    /// next one on the path: their own level would be one tile filling the
    /// map. Worked out from the figures as they are now, so a folder that an
    /// exclusion or a new count changes stops being passed through. The path
    /// shows each with the folder after it as one step.
    func everythingElsePassedThroughFolders() -> Set<String> {
        let open = everythingElseOpenFolders
        guard let top = open.first, open.count > 1 else { return [] }
        let key = EverythingElseLevelKey(
            openPaths: open.map(\.path),
            contentsRevision: everythingElseFolderContentsRevision,
            inputsRevision: categoryInputsRevision,
            measurementRevision: everythingElseMeasurementRevision,
            excludedPaths: excludedPaths
        )
        if let cached = everythingElsePassThroughCache, cached.key == key {
            return cached.paths
        }
        var paths: Set<String> = []
        for (folder, next) in zip(open, open.dropFirst()) {
            guard let level = everythingElseLevel(for: folder, top: top),
                  let through = Self.everythingElsePassThrough(of: level),
                  OverviewSizedItem.normalized(through.path) == OverviewSizedItem.normalized(next.path)
            else { continue }
            paths.insert(OverviewSizedItem.normalized(folder.path))
        }
        everythingElsePassThroughCache = (key, paths)
        return paths
    }

    /// The folder a level opens straight through to: nearly all it holds is
    /// one folder that opens. Never a level with folders a limited scan
    /// could not read, so its note that they need Full Disk Access shows.
    static func everythingElsePassThrough(of level: EverythingElseFolderLevel) -> EverythingElseFolder? {
        guard level.lockedFolderCount == 0,
              let biggest = level.items.first,
              case .folder(let only) = biggest.kind,
              level.openablePaths.contains(OverviewSizedItem.normalized(only.path)),
              Double(level.bytes - biggest.bytes) < everythingElsePassThroughShare * Double(level.bytes)
        else { return nil }
        return only
    }

    /// The tiles for `folder` once it is sized, counted below `top`, the
    /// outermost folder on its path.
    private func everythingElseLevel(for folder: EverythingElseFolder, top: EverythingElseFolder) -> EverythingElseFolderLevel? {
        guard let measurement = everythingElseMeasurement,
              let contents = everythingElseFolderContents[OverviewSizedItem.normalized(folder.path)]
        else { return nil }
        let exclusions = ScanExclusions(keys: Set(excludedPaths.map(OverviewSizedItem.normalized)))
        let claims = measurement
            .droppingFolders { exclusions.covers(path: $0) }
            .claims(before: top.path, claimedFirst: overviewLiveItemsInClaimOrder())
        return EverythingElseFolderLevel(
            folder: folder,
            contents: contents.droppingFolders { exclusions.covers(path: $0) },
            claims: claims
        )
    }

    /// The folders opened but not shown yet join the path, so the map moves.
    private func showPendingEverythingElseFolders() {
        guard !everythingElsePendingFolders.isEmpty else { return }
        everythingElseOpenFolders.append(contentsOf: everythingElsePendingFolders)
        everythingElsePendingFolders = []
    }

    /// Sizes `folder` unless this walk already did, then lands it.
    private func continueOpeningEverythingElseFolder(_ folder: EverythingElseFolder) {
        let path = OverviewSizedItem.normalized(folder.path)
        // Contents from the walk before are not opened onto: they go, and the
        // folder opens as one never sized, its new tiles landing after the
        // zoom, so the map never settles on the old ones.
        if everythingElseStaleContents.contains(path) {
            everythingElseStaleContents.remove(path)
            if everythingElseFolderContents.removeValue(forKey: path) != nil {
                everythingElseFolderContentsRevision &+= 1
            }
        }
        if everythingElseFolderContents[path] != nil {
            cancelEverythingElseFolderSizing()
            everythingElseFolderLanded(folder)
        } else {
            sizeEverythingElseFolder(folder)
        }
    }

    /// `folder` is sized. If nearly all it holds is one folder that opens,
    /// that one opens too: still waiting with it if the map has not moved yet, on the
    /// map at once if it has. Otherwise whatever is waiting is shown.
    private func everythingElseFolderLanded(_ folder: EverythingElseFolder) {
        let opened = everythingElseOpenFolders + everythingElsePendingFolders
        if opened.count < Self.everythingElsePassThroughLimit,
           let top = opened.first,
           let level = everythingElseLevel(for: folder, top: top),
           let only = Self.everythingElsePassThrough(of: level) {
            if everythingElsePendingFolders.isEmpty {
                everythingElseOpenFolders.append(only)
            } else {
                everythingElsePendingFolders.append(only)
            }
            continueOpeningEverythingElseFolder(only)
            return
        }
        everythingElseOpenGeneration += 1
        showPendingEverythingElseFolders()
    }

    /// Sizes `folders` again after a new walk landed behind them, one after
    /// another, with no glass: their old contents stay on screen until the new
    /// ones are in, and then the map takes them as it takes the walk's figures.
    /// A folder that can no longer be read closes, with the folders under it,
    /// as an open that can't be read does: its old tiles would not add up to
    /// the new figures.
    private func resizeEverythingElseFolders(_ folders: [EverythingElseFolder]) {
        guard !folders.isEmpty else { return }
        let generation = everythingElseMeasureGeneration
        let since = everythingElseChangeCount
        let stamp = everythingElseSizingStamp()
        let access: ScanAccess = hasFullDiskAccess ? .full : .limited
        let sources = scanSources
        everythingElseResizeTask?.cancel()
        everythingElseResizeTask = Task { [weak self] in
            var sized: [String: EverythingElseFolderContents] = [:]
            var unreadable: Set<String> = []
            for folder in folders {
                if Task.isCancelled { return }
                let path = OverviewSizedItem.normalized(folder.path)
                if let contents = await sources.everythingElseFolder(folder.url, folder.group, access, { _ in }) {
                    sized[path] = contents
                } else {
                    unreadable.insert(path)
                }
            }
            guard let self, !Task.isCancelled, self.everythingElseMeasureGeneration == generation else { return }
            self.everythingElseResizeTask = nil
            self.landResizedEverythingElseFolders(sized, unreadable: unreadable, since: since, stamp: stamp)
        }
    }

    /// Before a walk runs behind the map (#527): sizes the open folders again,
    /// the one on screen first and then each folder above it, and shows each
    /// as soon as it is sized. A folder closed before or during its sizing is
    /// skipped at once, so going back up never leaves the walk waiting for a
    /// sizing nobody will see. One that can no longer be read closes, as it
    /// does after a walk. Returns the folders it sized, by normalized path. A
    /// Stop or a newer walk ends it, and the folders it had not reached keep
    /// the contents they had, which were sized against the walk still on
    /// screen.
    private func resizeOpenEverythingElseFoldersFirst(generation: Int, access: ScanAccess) async -> Set<String> {
        // A change on disk during these sizings waited for them: the folder on
        // screen is sized again now if it is still stale.
        defer { everythingElseVisibilityChanged() }
        // A folder waiting to open with no contents yet is being sized now.
        let folders = (everythingElseOpenFolders + everythingElsePendingFolders)
            .filter { everythingElseFolderContents[OverviewSizedItem.normalized($0.path)] != nil }
        let sources = scanSources
        var sized: Set<String> = []
        for folder in folders.reversed() {
            let path = OverviewSizedItem.normalized(folder.path)
            let isOpen = (everythingElseOpenFolders + everythingElsePendingFolders)
                .contains { OverviewSizedItem.normalized($0.path) == path }
            guard isOpen else { continue }
            let preSizing = EverythingElsePreSizing(path: path)
            everythingElsePreSizing = preSizing
            let since = everythingElseChangeCount
            let stamp = everythingElseSizingStamp()
            let outcome = await withTaskCancellationHandler {
                await preSizing.run { await sources.everythingElseFolder(folder.url, folder.group, access, { _ in }) }
            } onCancel: {
                Task { @MainActor in preSizing.abandon() }
            }
            if everythingElsePreSizing === preSizing { everythingElsePreSizing = nil }
            // A stopped sizing returns nothing, which must not read as a folder
            // that can't be read.
            guard !Task.isCancelled, everythingElseMeasureGeneration == generation else { return sized }
            switch outcome {
            case .abandoned:
                continue
            case .sized(let contents?):
                sized.formUnion(landResizedEverythingElseFolders([path: contents], unreadable: [], since: since, stamp: stamp))
            case .sized(nil):
                landResizedEverythingElseFolders([:], unreadable: [path], since: since, stamp: stamp)
            }
        }
        return sized
    }

    /// Takes folders sized again into the open path. A folder that can no
    /// longer be read closes, with the folders under it, rather than keep
    /// tiles that no longer add up. Returns the folders that landed: only
    /// folders still open, since one closed meanwhile is sized again when
    /// next opened. `since` is the change count when the sizing started: a
    /// folder that changed on disk after that stays stale. `stamp` says when
    /// the sizing started, for the whole map's figures.
    @discardableResult
    private func landResizedEverythingElseFolders(
        _ sized: [String: EverythingElseFolderContents],
        unreadable: Set<String>,
        since: Int,
        stamp: EverythingElseSizingStamp
    ) -> Set<String> {
        if let index = everythingElseOpenFolders.firstIndex(where: {
            unreadable.contains(OverviewSizedItem.normalized($0.path))
        }) {
            closeEverythingElseFolders(keeping: index)
        } else if everythingElsePendingFolders.contains(where: {
            unreadable.contains(OverviewSizedItem.normalized($0.path))
        }) {
            closeEverythingElseFolders(keeping: everythingElseOpenFolders.count)
        }
        if !unreadable.isEmpty {
            // The folders under one closed with it, and their contents are
            // from before as well: reopening sizes them again.
            everythingElseFolderContents = everythingElseFolderContents.filter { key, _ in
                !unreadable.contains { key == $0 || key.hasPrefix($0 + "/") }
            }
            everythingElseStaleContents.subtract(unreadable)
            everythingElseFolderContentsRevision &+= 1
            for path in unreadable { carryEverythingElseResize(at: path, stamp: stamp, to: nil) }
        }
        guard !sized.isEmpty else { return [] }
        let stillOpen = Set((everythingElseOpenFolders + everythingElsePendingFolders)
            .map { OverviewSizedItem.normalized($0.path) })
        let landed = sized.filter { stillOpen.contains($0.key) }
        guard !landed.isEmpty else { return [] }
        for (path, contents) in landed {
            carryEverythingElseResize(at: path, stamp: stamp, to: contents)
        }
        everythingElseFolderContents.merge(landed) { _, new in new }
        everythingElseStaleContents.subtract(landed.keys)
        keepEverythingElseChanges(since: since, in: landed.keys)
        everythingElseFolderContentsRevision &+= 1
        everythingElseRefreshLandedCount &+= 1
        return Set(landed.keys)
    }

    private func sizeEverythingElseFolder(_ folder: EverythingElseFolder) {
        cancelEverythingElseFolderSizing()
        everythingElseFolderGeneration += 1
        let generation = everythingElseFolderGeneration
        let path = OverviewSizedItem.normalized(folder.path)
        let since = everythingElseChangeCount
        let stamp = everythingElseSizingStamp()
        everythingElseFolderSizing = EverythingElseFolderSizing(path: path, name: folder.displayName, fraction: 0)
        let access: ScanAccess = hasFullDiskAccess ? .full : .limited
        let sources = scanSources
        // Called on a sizing thread. The store outlives any sizing, so holding
        // it here until the sizing ends costs nothing.
        let onProgress: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in
                guard self.everythingElseFolderGeneration == generation,
                      var sizing = self.everythingElseFolderSizing, sizing.path == path
                else { return }
                // Folders finish on their own threads; the figure only moves forward.
                sizing.fraction = max(sizing.fraction, min(1, fraction))
                self.everythingElseFolderSizing = sizing
            }
        }
        everythingElseFolderTask = Task { [weak self] in
            let contents = await sources.everythingElseFolder(folder.url, folder.group, access, onProgress)
            guard let self, self.everythingElseFolderGeneration == generation, !Task.isCancelled else { return }
            self.everythingElseFolderSizing = nil
            self.everythingElseFolderTask = nil
            self.carryEverythingElseResize(at: path, stamp: stamp, to: contents)
            guard let contents else {
                // A folder that can't be read closes again rather than showing
                // an empty map that would read as an empty folder. One still
                // waiting goes, and the folders above it show.
                if let index = self.everythingElsePendingFolders.firstIndex(where: { OverviewSizedItem.normalized($0.path) == path }) {
                    self.everythingElsePendingFolders.removeSubrange(index...)
                    self.everythingElseOpenGeneration += 1
                    self.showPendingEverythingElseFolders()
                } else if let index = self.everythingElseOpenFolders.firstIndex(where: { OverviewSizedItem.normalized($0.path) == path }) {
                    self.closeEverythingElseFolders(keeping: index)
                }
                return
            }
            self.everythingElseFolderContents[path] = contents
            self.everythingElseStaleContents.remove(path)
            self.everythingElseFolderContentsRevision &+= 1
            self.everythingElseFolderLanded(folder)
            self.keepEverythingElseChanges(since: since, in: [path])
        }
    }

    private func cancelEverythingElseFolderSizing() {
        everythingElseFolderGeneration += 1
        everythingElseFolderTask?.cancel()
        everythingElseFolderTask = nil
        everythingElseFolderSizing = nil
    }

    /// Numbers a folder sizing as it starts, with the walk on screen (#527).
    private func everythingElseSizingStamp() -> EverythingElseSizingStamp {
        everythingElseSizingsStarted &+= 1
        return EverythingElseSizingStamp(walk: everythingElseWalksLanded, order: everythingElseSizingsStarted)
    }

    /// Carries a folder sized again into the whole map's figures (#527). A
    /// tile on the whole map is the walk's figure, which no sizing below it
    /// changes. The first sizing of a folder after the walk landed is where
    /// its tile starts from. Each later one moves the tile by the difference
    /// from the last one that moved it, so the tile moves by what changed on
    /// disk and keeps anything the walk counted that a sizing does not. A
    /// sizing that started before the walk on screen landed, or before the
    /// sizing that last moved the tile, moves nothing: it read the folder
    /// earlier. A folder that can't be read and is gone leaves the map. A
    /// folder the walk didn't list by itself, one inside a tile, changes
    /// nothing here: its tiles are its parent's contents, and the parent is
    /// sized again when the map goes back to it. Nothing is read here but
    /// whether the folder is still there.
    private func carryEverythingElseResize(
        at path: String,
        stamp: EverythingElseSizingStamp,
        to new: EverythingElseFolderContents?
    ) {
        guard let measurement = everythingElseMeasurement, measurement.isComplete else { return }
        let updated: EverythingElseMeasurement
        if let new {
            guard stamp.walk == everythingElseWalksLanded else { return }
            let baseline = everythingElseTileBaselines[path]
            if let baseline, baseline.order > stamp.order { return }
            everythingElseTileBaselines[path] = EverythingElseTileBaseline(bytes: new.totalBytes, order: stamp.order)
            guard let baseline else { return }
            let delta = new.totalBytes - baseline.bytes
            guard delta != 0, let adjusted = measurement.adjustingFolder(path, by: delta) else { return }
            updated = adjusted
        } else {
            guard let folderExists = scanSources.folderExists,
                  !folderExists(URL(fileURLWithPath: path, isDirectory: true))
            else { return }
            everythingElseTileBaselines[path] = nil
            let dropped = measurement.droppingFolders { OverviewSizedItem.normalized($0) == path }
            guard dropped != measurement else { return }
            updated = dropped
        }
        everythingElseMeasurement = updated
        everythingElseMeasurementRevision &+= 1
        // The map takes new figures at once only from a sizing or a walk
        // that landed. Otherwise it holds them until it is next shown.
        everythingElseRefreshLandedCount &+= 1
        if let saved = SavedEverythingElse(updated) {
            lastScanStore?.saveEverythingElse(saved)
        }
    }

    /// Back on the whole map (#527), where nothing is watched: when the folder
    /// that was outermost changed on disk while it was open, it is sized once
    /// more and its tile takes the difference. Its new contents are kept for
    /// the next open. Each folder has its own sizing, so leaving another
    /// folder meanwhile doesn't stop this one. The sizing starts once the
    /// code that closed the folders is done, so a folder that closed because
    /// it can't be read is already off the map and is not read again.
    private func resizeEverythingElseMapFolder(_ folder: EverythingElseFolder) {
        let path = OverviewSizedItem.normalized(folder.path)
        let generation = everythingElseMeasureGeneration
        let access: ScanAccess = hasFullDiskAccess ? .full : .limited
        let sources = scanSources
        everythingElseMapResizeTasks[path]?.cancel()
        everythingElseMapResizeTasks[path] = Task { [weak self] in
            // Cancelled means a newer sizing of this folder or a walk took its place.
            guard let self, !Task.isCancelled else { return }
            guard self.everythingElseMeasureGeneration == generation,
                  self.everythingElseStaleContents.contains(path),
                  self.everythingElseTileBaselines[path] != nil,
                  let old = self.everythingElseFolderContents[path],
                  !ScanExclusions(keys: Set(self.excludedPaths.map(OverviewSizedItem.normalized))).covers(path: path)
            else {
                self.everythingElseMapResizeTasks[path] = nil
                return
            }
            let stamp = self.everythingElseSizingStamp()
            let contents = await sources.everythingElseFolder(folder.url, folder.group, access, { _ in })
            guard !Task.isCancelled, self.everythingElseMeasureGeneration == generation else { return }
            self.everythingElseMapResizeTasks[path] = nil
            // A walk landed meanwhile, or a newer sizing of this folder did,
            // such as an open: what they left stays, even when it matches
            // what was here when this sizing started. Asked before the carry,
            // which forgets the folder's starting point when it is gone.
            let superseded = stamp.walk != self.everythingElseWalksLanded
                || (self.everythingElseTileBaselines[path]?.order ?? stamp.order) > stamp.order
            self.carryEverythingElseResize(at: path, stamp: stamp, to: contents)
            guard !superseded, self.everythingElseFolderContents[path] == old else { return }
            if let contents {
                self.everythingElseFolderContents[path] = contents
            } else {
                // As when an open folder can't be read: the folders under it
                // go too, and reopening sizes them again.
                self.everythingElseFolderContents = self.everythingElseFolderContents.filter { key, _ in
                    !PathContainment.isSameOrInside(key, path)
                }
            }
            self.everythingElseStaleContents.remove(path)
            self.everythingElseFolderContentsRevision &+= 1
        }
    }

    /// Finds the tiles on the whole map whose folder sits in the Trash now
    /// (#527). Nothing watches the whole map, so a folder moved to the Trash
    /// with Show in Finder kept its tile, and the Trash's own tile counted it
    /// a second time. Such a tile is hidden while its folder is in the Trash,
    /// and the walk keeps its figure, so a folder put back gets its tile
    /// back. A folder counts as in the Trash when nothing is at its path any
    /// more and an item of its name, or its name and a space, sits at the top
    /// of a Trash. A folder renamed or moved elsewhere on the disk, or deleted
    /// for good, keeps its tile until Measure again, as before. Called when
    /// the Trash figure moves and when Purge comes back to the front. Each
    /// tile's folder is looked at once, off the main actor, and nothing inside
    /// it is read. A folder that can't be looked at stays. On a limited scan
    /// only folders a limited walk may read are looked at, so no access
    /// prompt comes from here.
    func lookForTrashedEverythingElseTiles() {
        guard let folderIsGone = scanSources.folderIsGone,
              let trashEntryNames = scanSources.trashEntryNames,
              let measurement = everythingElseMeasurement, measurement.isComplete
        else { return }
        let generation = everythingElseMeasureGeneration
        let walk = everythingElseWalksLanded
        let full = hasFullDiskAccess
        let home = FileManager.default.homeDirectoryForCurrentUser
        // A whole root, such as a Photos library, is a tile of its own.
        let paths = measurement.measuredRoots.flatMap { measured in
            measured.root.kind == .whole ? [measured.root.path] : measured.folders.map(\.path)
        }
        everythingElseTrashedTilesTask?.cancel()
        everythingElseTrashedTilesTask = Task { [weak self] in
            let trashed: [String] = await Task.detached(priority: .utility) {
                let names = trashEntryNames()
                guard !names.isEmpty else { return [] }
                return paths.filter { path in
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    guard full || EverythingElseRootPlan.isReadableByLimitedWalk(url, home: home),
                          ScanSources.trashHolds(url.lastPathComponent, in: names)
                    else { return false }
                    return folderIsGone(url)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.everythingElseTrashedTilesTask = nil
            self.showTrashedEverythingElseTiles(Set(trashed.map(OverviewSizedItem.normalized)), generation: generation, walk: walk)
        }
    }

    /// Hides the tiles at `trashed`, normalized paths, and shows again any
    /// tile hidden before that is not among them. Nothing changes when a walk
    /// started or landed since the look began. A tile that is open now, or
    /// holds an open folder, is left to the open folders' own watch.
    func showTrashedEverythingElseTiles(_ trashed: Set<String>, generation: Int, walk: Int) {
        guard everythingElseMeasureGeneration == generation,
              everythingElseWalksLanded == walk,
              everythingElseMeasurement?.isComplete == true
        else { return }
        let openPaths = (everythingElseOpenFolders + everythingElsePendingFolders).map { OverviewSizedItem.normalized($0.path) }
        let hidden = trashed.filter { path in !openPaths.contains { PathContainment.isSameOrInside($0, path) } }
        guard hidden != everythingElseTrashedTiles else { return }
        everythingElseTrashedTiles = hidden
        everythingElseMeasurementRevision &+= 1
        // The map takes new figures at once, and the used space is read again.
        everythingElseRefreshLandedCount &+= 1
    }

    // MARK: Following changes on disk (#527)

    /// The shortest time between two sizings of the folder on screen that
    /// changes on disk asked for, so an app writing to its cache all the time
    /// can't keep the disk busy re-reading it.
    static let everythingElseWatchInterval: Duration = .seconds(2)

    /// Keeps one watch on the outermost open folder, which covers every folder
    /// on the path below it. With no folder open, nothing is watched: the
    /// whole map keeps the walk's figures until Measure again.
    func syncEverythingElseFolderWatch() {
        let top = everythingElseOpenFolders.first
        let topPath = top.map { OverviewSizedItem.normalized($0.path) }
        guard everythingElseFolderWatch?.path != topPath else { return }
        everythingElseFolderWatch?.watch.stop()
        everythingElseFolderWatch = nil
        guard let top, let topPath, let watchFolder = scanSources.watchFolder else {
            everythingElseWatchTask?.cancel()
            everythingElseWatchTask = nil
            everythingElseChangedAt = [:]
            return
        }
        // A watch that could not start is not recorded, so the next open or
        // close tries again.
        guard let watch = watchFolder(top.url, { [weak self] changes in
            self?.everythingElseFoldersChanged(changes)
        }) else { return }
        everythingElseFolderWatch = (topPath, watch)
    }

    /// Something changed on disk under the open folders. Every folder sized
    /// this walk that the change touches is marked stale. The folder on screen
    /// is sized again now; a folder above it when the map goes back up to it;
    /// any other when it is next opened. While the page is out of sight the
    /// folder on screen waits too, until the page shows again. Nothing is read
    /// here.
    func everythingElseFoldersChanged(_ changes: EverythingElseFolderChanges) {
        // A folder still on its first sizing has no contents yet, but the
        // change is noted so that sizing doesn't land as current.
        let openFolders = everythingElseOpenFolders + everythingElsePendingFolders
        let openPaths = openFolders.map { OverviewSizedItem.normalized($0.path) }
        var touched = Set(everythingElseFolderContents.keys).union(openPaths).filter { changes.touches($0) }
        // Finder's Move to Trash shows only as a change in the folder that held
        // the open folder. An open folder in a folder that changed and that is
        // gone counts as changed, with the open folders inside it, so its
        // sizing finds it can't be read and it closes.
        if let folderExists = scanSources.folderExists {
            for folder in openFolders {
                let path = OverviewSizedItem.normalized(folder.path)
                let parent = OverviewSizedItem.normalized((path as NSString).deletingLastPathComponent)
                guard changes.folders.contains(parent), !touched.contains(path), !folderExists(folder.url) else { continue }
                touched.formUnion(openPaths.filter { PathContainment.isSameOrInside($0, path) })
            }
        }
        guard !touched.isEmpty else { return }
        everythingElseChangeCount += 1
        for path in touched { everythingElseChangedAt[path] = everythingElseChangeCount }
        let sized = touched.filter { everythingElseFolderContents[$0] != nil }
        everythingElseStaleContents.formUnion(sized)
        if let shown = everythingElseOpenFolders.last,
           sized.contains(OverviewSizedItem.normalized(shown.path)) {
            scheduleEverythingElseWatchResize()
        }
    }

    /// After a sizing that started at change count `since` lands: the folders
    /// among `paths` that changed on disk while it read are stale again, and
    /// the folder on screen is sized again if it is one of them.
    private func keepEverythingElseChanges(since: Int, in paths: some Sequence<String>) {
        let changed = paths.filter {
            (everythingElseChangedAt[$0] ?? 0) > since && everythingElseFolderContents[$0] != nil
        }
        guard !changed.isEmpty else { return }
        everythingElseStaleContents.formUnion(changed)
        if let shown = everythingElseOpenFolders.last,
           changed.contains(OverviewSizedItem.normalized(shown.path)) {
            scheduleEverythingElseWatchResize()
        }
    }

    /// Whether the Everything else page is the one showing, in a window that
    /// can be seen.
    var isEverythingElsePageShown: Bool {
        selectedTab == .overview && overviewPage == .everythingElse
            && scanSources.isAppWindowVisible?() != false
    }

    /// The tab, the Overview page or whether the window can be seen changed.
    /// Back on Everything else, a folder on screen that changed on disk while
    /// the page was away is sized again.
    func everythingElseVisibilityChanged() {
        guard isEverythingElsePageShown,
              let shown = everythingElseOpenFolders.last,
              everythingElseStaleContents.contains(OverviewSizedItem.normalized(shown.path))
        else { return }
        scheduleEverythingElseWatchResize()
    }

    /// Sizes the folder on screen again while it is stale, after any sizing
    /// still running and no sooner than `everythingElseWatchInterval` after the
    /// last one a change asked for ended. Its old tiles show until the new ones
    /// land. One loop runs at a time and reads the open path each round; a
    /// change during a round leaves the folder stale, so the loop goes again.
    private func scheduleEverythingElseWatchResize() {
        guard everythingElseWatchTask == nil, isEverythingElsePageShown else { return }
        everythingElseWatchTask = Task { [weak self] in
            while true {
                guard let self, !Task.isCancelled else { return }
                if let running = self.everythingElseResizeTask { await running.value }
                if let last = self.everythingElseLastWatchResize {
                    let wait = Self.everythingElseWatchInterval - last.duration(to: .now)
                    if wait > .zero { try? await Task.sleep(for: wait) }
                }
                // Cancelled means the watch was replaced, and its owner already
                // let this task go.
                guard !Task.isCancelled else { return }
                if let running = self.everythingElseResizeTask { await running.value }
                guard !Task.isCancelled else { return }
                // A sizing before a walk reads the open folders already. When
                // those are done, the folder on screen is looked at again.
                guard self.everythingElsePreSizing == nil,
                      self.isEverythingElsePageShown, let shown = self.everythingElseOpenFolders.last,
                      self.everythingElseStaleContents.contains(OverviewSizedItem.normalized(shown.path)),
                      self.everythingElseFolderContents[OverviewSizedItem.normalized(shown.path)] != nil
                else {
                    self.everythingElseWatchTask = nil
                    return
                }
                self.resizeEverythingElseFolders([shown])
                if let sizing = self.everythingElseResizeTask { await sizing.value }
                self.everythingElseLastWatchResize = .now
            }
        }
    }

    /// The app that owns a folder, when its name is a bundle id (a container) and
    /// the app is installed. Asked on right-click only: it is a LaunchServices call.
    func everythingElseOwningApp(for folder: EverythingElseFolder) -> (bundleID: String, name: String)? {
        let name = folder.name
        guard name.contains("."), !name.hasPrefix("."),
              let appName = appDisplayName(forBundleID: name)
        else { return nil }
        return (name, appName)
    }

    func everythingElseFolderHint(for folder: EverythingElseFolder) -> EverythingElseFolderHint? {
        EverythingElseFolderHint.hint(
            for: folder.path,
            group: folder.group,
            home: FileManager.default.homeDirectoryForCurrentUser,
            steamGames: everythingElseMeasurement?.steamGames ?? [:],
            // The uninstaller is locked without Full Disk Access, so the link
            // would land on the lock page.
            commandLineTools: hasFullDiskAccess ? (everythingElseMeasurement?.commandLineTools ?? [:]) : [:],
            isAppInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        )
    }

    /// Opens an app, a link the app handles, or another tab. Nothing here
    /// touches a file.
    func performEverythingElseHint(_ action: EverythingElseFolderHint.Action) {
        switch action {
        case .openApp(let bundleID, _):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .openURL(let url, _):
            NSWorkspace.shared.open(url)
        case .showInLargeFiles:
            selectedTab = .largeFiles
        case .showInDevTools:
            selectedTab = .devTools
        case .showInCommandLineTools:
            uninstallSection = .commandLineTools
            selectedTab = .uninstaller
            requestScanIfNeeded(.commandLineTools)
        }
    }
}

extension EverythingElseMeasurement {
    /// The measurement with every folder the user excluded taken out. An excluded
    /// root loses its whole figure; an excluded folder inside a root leaves the
    /// root's other folders alone.
    func droppingFolders(where isHidden: (String) -> Bool) -> EverythingElseMeasurement {
        var copy = self
        copy.measuredRoots = measuredRoots.compactMap { measured in
            if isHidden(measured.root.path) { return nil }
            let kept = measured.folders.filter { !isHidden($0.path) }
            guard kept.count != measured.folders.count else { return measured }
            return EverythingElseMeasuredRoot(
                root: measured.root,
                folders: kept,
                looseFileBytes: measured.looseFileBytes,
                unlistedBytes: measured.unlistedBytes
            )
        }
        return copy
    }

    /// The measurement with the folder at `path`, one a root lists directly,
    /// `delta` bytes bigger, or smaller but never below zero. Nil when no
    /// root lists it.
    func adjustingFolder(_ path: String, by delta: Int64) -> EverythingElseMeasurement? {
        let target = OverviewSizedItem.normalized(path)
        for (index, measured) in measuredRoots.enumerated() {
            guard let at = measured.folders.firstIndex(where: { OverviewSizedItem.normalized($0.path) == target }) else { continue }
            var folders = measured.folders
            folders[at] = OverviewSizedItem(path: folders[at].path, bytes: folders[at].bytes + delta)
            var copy = self
            copy.measuredRoots[index] = EverythingElseMeasuredRoot(
                root: measured.root,
                folders: folders,
                looseFileBytes: measured.looseFileBytes,
                unlistedBytes: measured.unlistedBytes
            )
            return copy
        }
        return nil
    }
}

/// When a folder sizing started (#527): which walk was on screen, and its
/// place among all sizings.
nonisolated struct EverythingElseSizingStamp: Equatable, Sendable {
    let walk: Int
    let order: Int
}

/// The size a whole-map tile last moved from, and the sizing that read it
/// (#527).
nonisolated struct EverythingElseTileBaseline: Equatable, Sendable {
    let bytes: Int64
    let order: Int
}
