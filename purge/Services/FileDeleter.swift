import Foundation
import os

nonisolated struct DeletedItem: Identifiable {
    let id: UUID
    let path: String
    let sizeBytes: Int64
    /// Friendly label from the main list (e.g. explanation headline); nil if unknown.
    let displayName: String?
    /// `false` for items removed directly (e.g. simulators via `simctl delete`).
    let movedToTrash: Bool

    init(path: String, sizeBytes: Int64, displayName: String? = nil, movedToTrash: Bool = true) {
        self.id = UUID()
        self.path = path
        self.sizeBytes = sizeBytes
        self.displayName = displayName
        self.movedToTrash = movedToTrash
    }
}

nonisolated struct FailedDeletionItem: Identifiable, Equatable {
    let id = UUID()
    let path: String
    let displayName: String
    let reason: CleanFailureReason
    let sizeBytes: Int64
    /// The route that tried it, so Retry tries the same one (#174).
    let route: DeletionRoute

    init(
        path: String,
        displayName: String?,
        reason: CleanFailureReason,
        sizeBytes: Int64 = 0,
        route: DeletionRoute = .cache
    ) {
        self.path = path
        self.displayName = displayName ?? URL(fileURLWithPath: path).lastPathComponent
        self.reason = reason
        self.sizeBytes = sizeBytes
        self.route = route
    }
}

nonisolated struct SkippedDeletionItem: Identifiable, Hashable {
    let id = UUID()
    let path: String
    let displayName: String
    let reason: String
    /// `true` when the user should see a "skipped for safety" notice.
    /// `false` for silent never-delete blocks.
    let isUserVisible: Bool
    /// The route that refused it.
    let route: DeletionRoute

    init(
        path: String,
        displayName: String?,
        reason: String,
        isUserVisible: Bool,
        route: DeletionRoute = .cache
    ) {
        self.path = path
        self.displayName = displayName ?? URL(fileURLWithPath: path).lastPathComponent
        self.reason = reason
        self.isUserVisible = isUserVisible
        self.route = route
    }
}

nonisolated struct DeletionReport: Identifiable {
    let id = UUID()
    /// Sum of the sizes of items moved to the trash. This is what was *moved*, not
    /// what was reclaimed: the files still occupy the volume until the trash is
    /// emptied. Never present this as freed space.
    let bytesMovedToTrash: Int64
    /// Sum of the sizes of items removed outright rather than trashed (simulators,
    /// via `simctl delete`). These bytes really are gone, so they are not pending.
    let bytesRemovedDirectly: Int64
    let deletedItems: [DeletedItem]
    let failedItems: [FailedDeletionItem]
    let skippedItems: [SkippedDeletionItem]
    /// Volume readings taken immediately before and after the run. `nil` when the
    /// volume could not be read, which stays distinct from a reading of zero.
    let capacityBefore: VolumeCapacity?
    let capacityAfter: VolumeCapacity?
    let timestamp: Date
    /// Paths the privileged helper moved to the Trash but could not fully hand back
    /// to the user. They are gone from their source, but emptying the Trash may ask
    /// for a password. Empty for every ordinary, non-escalated removal.
    var ownershipWarningPaths: [String] = []
    /// Runtimes `simctl` removed while Apple kept the download they came from, so
    /// that space is still in use (#165). Empty for every ordinary run.
    var keptRuntimeDownloads: [KeptRuntimeDownload] = []
    /// Where the items landed in the Trash (#368). An item is missing here when
    /// the helper moved it or part of it couldn't be traced.
    var trashedCopies: [TrashedCopy] = []

    /// The measured volume delta, the only number that may be called reclaimed.
    /// `nil` when it was never measured. May be negative or near zero: a trash move
    /// frees nothing, and other processes write while we measure.
    var bytesReclaimedOnVolume: Int64? {
        guard let capacityBefore, let capacityAfter else { return nil }
        return capacityAfter.availableBytes - capacityBefore.availableBytes
    }

    /// The measured delta, but only when it clears measurement noise. `nil` means
    /// "we cannot claim anything", which is not the same as "zero was reclaimed",
    /// and must never be filled in with `bytesMovedToTrash`.
    var reportableBytesReclaimedOnVolume: Int64? {
        guard let measured = bytesReclaimedOnVolume,
              measured >= VolumeCapacityReader.noiseFloorBytes
        else { return nil }
        return measured
    }

    var movedToTrashCount: Int {
        deletedItems.lazy.filter(\.movedToTrash).count
    }

    /// True when nothing was deleted and at least one item failed: the run did
    /// not do its job, and a scheduled clean stays due. A run that moved some
    /// items, one that only skipped items for safety, and one that removed items
    /// permanently all count as done (#173).
    var movedNothingAndFailed: Bool {
        deletedItems.isEmpty && !failedItems.isEmpty
    }

    /// True when nothing moved and a build cache stayed because it was in use or
    /// couldn't be checked, so a scheduled clean can say that. Another item may
    /// have stayed for another reason.
    var movedNothingWithCacheInUse: Bool {
        let reasons = [BuildCacheInUseCheck.inUseReasonKey, BuildCacheInUseCheck.unavailableReasonKey]
        return deletedItems.isEmpty && failedItems.isEmpty
            && skippedItems.contains { reasons.contains($0.reason) }
    }
}

/// What one retry from the completion screen came to (#174).
nonisolated enum RetryOutcome: Sendable, Equatable {
    /// The item went: to the Trash, or outright for a simulator or runtime, which
    /// `movedToTrash` tells apart so the record and the Trash line stay honest.
    /// `remaining` is what still failed this time: the entries of a folder emptied
    /// one by one that did not move, each its own row from here on.
    /// `keptRuntimeDownloads` is a runtime whose download Apple kept (#165).
    /// `worktreeEntryKept` is a worktree that went while its entry in
    /// `.git/worktrees` stayed, so git still lists it (#483).
    /// `trashedCopies` is where it landed in the Trash (#368).
    case deleted(
        bytes: Int64,
        movedToTrash: Bool,
        remaining: [FailedDeletionItem],
        keptRuntimeDownloads: [KeptRuntimeDownload] = [],
        worktreeEntryKept: Bool = false,
        trashedCopies: [TrashedCopy] = []
    )
    /// Nothing was at the path any more. Something else removed it since the clean.
    case alreadyGone
    /// Still there, with the reason the route gave this time. A gate's refusal
    /// comes back as a reason that offers no Retry, `.safetySkipped` for most.
    case failed(CleanFailureReason)
}

/// Outcome of asking CoreSimulator to remove a runtime image.
nonisolated enum SimulatorRuntimeRemoval: Sendable, Equatable {
    /// Gone from `simctl runtime list`. `freed` is what the volume gave back,
    /// `download` what became of Apple's download of the runtime (#165).
    case removed(freed: VolumeCapacityReader.SettledGain, download: RuntimeDownloadAfterRemoval, isLegacyImage: Bool)
    /// Not attempted: an older runtime that lives in Apple's download, or one
    /// that could not be checked. The scan would not have offered it (#165).
    case refused(String)
    case failed(String)
}

/// Apple's download of a runtime once the runtime is gone (#165).
nonisolated enum RuntimeDownloadAfterRemoval: Sendable, Equatable {
    /// Apple keeps none now: there was none, or it went with the runtime.
    case notKept
    /// Still on disk. `bytes` is `nil` when it could not be measured.
    case kept(bytes: Int64?)
    /// The build, the runtime list or AssetsV2 could not be read.
    case unknown
}

/// A runtime `simctl` removed while Apple kept its download (#165).
nonisolated struct KeptRuntimeDownload: Sendable, Equatable {
    let displayName: String
    /// `nil` when the download could not be measured.
    let bytes: Int64?

    /// The completion screen's line for it.
    var note: String {
        guard let bytes else {
            return String(localized: "macOS kept the \(displayName) download, so that space is still in use.")
        }
        return String(localized: "macOS kept the \(displayName) download (\(formatBytes(bytes))), so that space is still in use.")
    }
}

/// Outcome of asking CoreSimulator to delete one simulator device.
nonisolated enum SimulatorDeviceRemoval: Sendable, Equatable {
    case removed
    /// `detail` is simctl's own text and exit status, for the log only.
    case failed(CleanFailureReason, detail: String)
}

/// Deletion engine. Runs off the main actor (`@concurrent`) so large removals
/// never block the UI; progress reaches the UI via the `onProgress` buffer.
nonisolated final class FileDeleter: Sendable {
    typealias SimulatorRuntimeRemover = @Sendable (_ identifier: String) async -> SimulatorRuntimeRemoval
    typealias SimulatorDeviceRemover = @Sendable (_ udid: String, _ folder: URL) -> SimulatorDeviceRemoval
    /// Asks `xcodebuild` to delete a component, after checking it still names
    /// `expectedAsset`. Tests pass a fake.
    typealias XcodeComponentRemover = @Sendable (_ kind: XcodeComponent.Kind, _ expectedAsset: URL) async -> XcodeComponentRemoval
    typealias PrivilegedMover = @Sendable (_ urls: [URL]) async -> PrivilegedMoveResult
    typealias Trasher = @Sendable (_ url: URL) throws -> Void
    /// Moves one item to the Trash and says where it landed.
    typealias LocatingTrasher = @Sendable (_ url: URL) throws -> URL?
    /// Whether something is using a build cache right before it moves.
    typealias InUseCheck = @Sendable (_ url: URL) -> BuildCacheInUseCheck.Result
    typealias ContentsLister = @Sendable (_ folder: URL) throws -> [URL]

    /// How one item moves to the Trash. Tests hand in a fake so nothing they make
    /// reaches the user's own Trash (#171).
    private let trash: LocatingTrasher

    /// Lists a folder that is emptied entry by entry, such as `~/Library/Caches`.
    /// Tests hand in a fixed list, so the per-entry gate can be checked without
    /// listing the user's own folder (#189).
    private let listContents: ContentsLister

    /// The home folder the user-selected gates check against. Tests hand in a
    /// temporary one. The cache route never uses it: `DeletionSafetyPolicy`
    /// knows only the real home, so its checks keep that one. The store reads
    /// it for the one check it runs on a path before a retry (#362).
    let home: URL

    /// How a simulator runtime row is removed. The live one calls `simctl`; tests
    /// hand in a fake so the dispatch can be checked without CoreSimulator.
    private let simulatorRuntimeRemover: SimulatorRuntimeRemover

    /// How a simulator device row is removed. Same reason as the runtime remover.
    private let simulatorDeviceRemover: SimulatorDeviceRemover

    /// How an Xcode component row is removed. The live one runs `xcodebuild`;
    /// tests hand in a fake (#132).
    private let xcodeComponentRemover: XcodeComponentRemover

    /// Moves root-owned paths to the Trash through the helper. Tests hand in a fake
    /// so the routing can be checked without a registered helper.
    private let privilegedMover: PrivilegedMover

    /// Whether `macOS Install Data` still holds only leftovers from a finished update.
    private let installLeftoverRule: @Sendable () -> Bool

    /// The last check before a Dev Tools row moves that reads what the list gate
    /// can't afford on the main thread: for an nvm (#400) or Vite+ (#398) Node
    /// version, a rustup toolchain (#406), a uv Python version (#405) or a pyenv Python (#404),
    /// its configs, `bin` links and `lsof`; for an Android build-tools or platform version (#467),
    /// its Gradle files, `bin` links and `lsof`; for an Xcode build folder outside DerivedData (#480),
    /// `lsof` and the LaunchAgents; for Claude's Cowork VM disk (#468), its cache, whether Claude
    /// runs, and `lsof`; and `lsof` for an unfinished Vite+ install. True lets
    /// the move go. Tests hand in a fake, since the real one only knows the real home's `~/.nvm`.
    private let immediateMoveCheck: @Sendable (URL) -> Bool

    /// Why a VN project can't move, given the folder the user picked, or nil when
    /// it may (#591). Apart from `immediateMoveCheck` because the skipped row
    /// shows its reason, which one answer has to give. Tests hand in a fake.
    private let vnProjectRefusal: @Sendable (URL, TrashedCopy.Identity?) -> String?

    /// The rules a project's Claude Code sessions move by (#597). Tests hand in
    /// ones that read a throwaway home, since the live ones know only the real one.
    /// The store reads the home, to know which of its rows are such projects.
    let claudeSessions: ClaudeSessionRules

    struct ClaudeSessionRules: Sendable {
        var home: String
        var context: ClaudeCodeSessionScanPolicy.Context
        /// The safety policy's answer, asked for the row and for each file and
        /// folder of a session right before it moves.
        var isAllowed: @Sendable (URL) -> Bool

        static let live = ClaudeSessionRules(
            home: FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
            context: .current,
            isAllowed: { DeletionSafetyPolicy.isOfferedForCleanup($0) && DeletionSafetyPolicy.evaluate($0) == .allow }
        )
    }

    /// The move check every real clean uses: nvm's rules, then Vite+'s, then
    /// rustup's, then uv's, then pyenv's, then an Android build-tools or platform version's (#467),
    /// then an Xcode build folder's (#480), then a finished worktree's (#483), then an orphaned agent
    /// worktree's (#528), then Claude's Cowork VM disk's (#468), then a browser
    /// cache's shape (#440), then old editor data's project. Tests pass a throwaway home and fake reads to prove each part runs.
    static func defaultImmediateMoveCheck(
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        nvm: NvmNodeVersionPolicy.Context? = nil,
        vitePlus: VitePlusNodeVersionPolicy.Context? = nil,
        rustup: RustupToolchainPolicy.Context? = nil,
        uv: UvPythonVersionPolicy.Context? = nil,
        pyenv: PyenvPythonVersionPolicy.Context? = nil,
        androidSDKVersions: AndroidSDKVersionPolicy.Context? = nil,
        openFiles: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        agentWorktreeLive: AgentWorktreeScanPolicy.LiveContext? = nil,
        coworkVMImage: CoworkVMImageScanPolicy.Context? = nil,
        chatRunningBundleIDs: (@Sendable () -> Set<String>)? = nil,
        access: @escaping @Sendable () -> ScanAccess = { PermissionChecker().hasFullDiskAccess() ? .full : .limited }
    ) -> @Sendable (URL) -> Bool {
        { url in
            NvmNodeVersionPolicy.passesImmediateTrashBoundary(url, home: home, context: nvm)
                && VitePlusNodeVersionPolicy.passesImmediateTrashBoundary(url, home: home, context: vitePlus)
                && RustupToolchainPolicy.passesImmediateTrashBoundary(url, home: home, context: rustup)
                && UvPythonVersionPolicy.passesImmediateTrashBoundary(url, home: home, context: uv)
                && PyenvPythonVersionPolicy.passesImmediateTrashBoundary(url, home: home, context: pyenv)
                && AndroidSDKVersionPolicy.passesImmediateTrashBoundary(url, home: home, context: androidSDKVersions)
                && XcodeBuildFolderScanPolicy.passesImmediateTrashBoundary(url, home: home, lister: openFiles)
                && FinishedWorktreeScanPolicy.passesImmediateTrashBoundary(url, home: home, lister: openFiles)
                && AgentWorktreeScanPolicy.passesMoveCheck(url, home: home, live: agentWorktreeLive)
                && CoworkVMImageScanPolicy.passesImmediateTrashBoundary(url, home: home, context: coworkVMImage)
                && ChatAppScanPolicy.passesImmediateTrashBoundary(url, home: home, runningBundleIDs: chatRunningBundleIDs?())
                && SafetyTierList.passesChromiumShapeBoundary(url, home: home)
                && EditorWorkspaceStoragePolicy.passesImmediateTrashBoundary(url, home: home, access: access)
        }
    }

    /// Whether the move check for `url` waits for the last read right before
    /// the move (#498): its removal reaches that read, and it is a linked
    /// worktree git lists (#483) or a folder with Xcode's build mark (#480).
    static func waitsForTheLastMoveCheck(_ url: URL) -> Bool {
        reachesTheLastMoveCheck(url) && isCheckedOnlyBeforeTheMove(url)
    }

    /// Whether removing `url` passes the move check right before the Trash.
    /// A folder emptied entry by entry never does, and neither does a
    /// simulator device, which `simctl delete` removes permanently. Both are
    /// known by their path alone.
    static func reachesTheLastMoveCheck(_ url: URL) -> Bool {
        !DeletionSafetyPolicy.shouldDeleteContentsOnly(url) && coreSimulatorDeviceUDID(from: url) == nil
    }

    /// A linked worktree git lists, or a folder with Xcode's build mark. Both
    /// reads are a few `lstat`s and one small file.
    static func isCheckedOnlyBeforeTheMove(_ url: URL) -> Bool {
        FinishedWorktreeScanPolicy.isRegisteredWorktree(url)
            || XcodeBuildFolderScanPolicy.mark(at: url.standardizedFileURL.path) != nil
    }

    /// Moves a worktree's entry in `.git/worktrees` to the Trash right after
    /// the worktree, so git forgets it without `git worktree prune`, which
    /// deletes the entry permanently and forgets every other missing
    /// worktree too (#483). The entry goes only while it still names the
    /// `.git` that just left. Otherwise it stays, git lists the worktree as
    /// prunable, and the clean says so. Returns the bytes moved.
    private func moveWorktreeAdminFolder(
        _ admin: FinishedWorktreeScanPolicy.AdminFolder,
        worktree: URL,
        deletedItems: inout [DeletedItem],
        skippedItems: inout [SkippedDeletionItem],
        trashedCopies: inout [TrashedCopy]
    ) -> Int64 {
        let name = String(localized: "Git's entry for \(worktree.lastPathComponent)")
        let size = FolderSizing.directoryByteSize(at: admin.folder)
        guard FinishedWorktreeScanPolicy.adminFolderStillFollows(admin) else {
            skippedItems.append(SkippedDeletionItem(
                path: admin.folder.path,
                displayName: name,
                reason: Self.worktreeEntryKeptReason,
                isUserVisible: true
            ))
            return 0
        }
        do {
            if let copy = try moveToTrash(admin.folder, itemPath: admin.folder.path, sizeBytes: size) {
                trashedCopies.append(copy)
            }
            deletedItems.append(DeletedItem(path: admin.folder.path, sizeBytes: size, displayName: name))
            return size
        } catch {
            skippedItems.append(SkippedDeletionItem(
                path: admin.folder.path,
                displayName: name,
                reason: Self.worktreeEntryKeptReason,
                isUserVisible: true
            ))
            return 0
        }
    }

    /// A localization key, like every skip reason.
    static let worktreeEntryKeptReason = "Git still lists this worktree. Run git worktree prune in its repository to remove it."

    /// Whether Purge has Full Disk Access. A clean asks once at the start, to read
    /// the added folders the way the scan did, and again after a permission
    /// error, since it changes how that error reads (#299). Tests hand in a
    /// fixed answer.
    private let fullDiskAccessGranted: @Sendable () -> Bool

    init(
        simulatorRuntimeRemover: @escaping SimulatorRuntimeRemover = { await FileDeleter.removeSimulatorRuntime(identifier: $0) },
        simulatorDeviceRemover: @escaping SimulatorDeviceRemover = { FileDeleter.removeSimulatorDevice(udid: $0, folder: $1) },
        xcodeComponentRemover: @escaping XcodeComponentRemover = { await FileDeleter.removeXcodeComponent($0, expectedAsset: $1) },
        privilegedMover: @escaping PrivilegedMover = { await PrivilegedUninstall.moveToTrash($0) },
        installLeftoverRule: @escaping @Sendable () -> Bool = { MacOSInstallLeftovers.isLeftover() },
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: Trasher? = nil,
        locatingTrash: @escaping LocatingTrasher = { url in
            var landed: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
            return landed as URL?
        },
        listContents: @escaping ContentsLister = { try FileDeleter.visibleContents(of: $0) },
        fullDiskAccessGranted: @escaping @Sendable () -> Bool = { PermissionChecker().hasFullDiskAccess() },
        immediateMoveCheck: @escaping @Sendable (URL) -> Bool = FileDeleter.defaultImmediateMoveCheck(),
        vnProjectRefusal: @escaping @Sendable (URL, TrashedCopy.Identity?) -> String? = { VNProjectScanPolicy.moveRefusal($0, reviewed: $1) },
        claudeSessions: ClaudeSessionRules = .live
    ) {
        self.claudeSessions = claudeSessions
        self.immediateMoveCheck = immediateMoveCheck
        self.vnProjectRefusal = vnProjectRefusal
        self.simulatorRuntimeRemover = simulatorRuntimeRemover
        self.simulatorDeviceRemover = simulatorDeviceRemover
        self.xcodeComponentRemover = xcodeComponentRemover
        self.privilegedMover = privilegedMover
        self.installLeftoverRule = installLeftoverRule
        self.home = home
        if let trash {
            self.trash = { url in
                try trash(url)
                return nil
            }
        } else {
            self.trash = locatingTrash
        }
        self.listContents = listContents
        self.fullDiskAccessGranted = fullDiskAccessGranted
    }

    /// - Parameter pathToDisplayName: Keys should be standardized file paths (`URL.standardizedFileURL.path`).
    /// - Parameter pathToExpectedSizeBytes: Pre-scan sizes from deletion candidates; avoids re-measuring folders at delete time.
    /// - Parameter simulatorRuntimeIDsByPath: Rows that are simulator runtimes, keyed by
    ///   standardized path, with the image identifier `simctl runtime delete` takes. These
    ///   never go near the filesystem policy: the path is a root-owned mount that only
    ///   CoreSimulator may remove.
    /// - Parameter xcodeComponentsByPath: Rows that are optional Xcode components, keyed
    ///   by the standardized path of their asset folder, with the component
    ///   `xcodebuild -deleteComponent` takes. Same rule: the path is Apple's asset
    ///   store, which only `xcodebuild` may change (#132).
    /// - Parameter vnProjectsByPath: The folder each picked VN project's row stands for,
    ///   keyed by standardized path (#591). A project that comes without one stays.
    /// - Parameter movesClaudeSessions: Set only for rows the user picked and confirmed,
    ///   and for their Retry (#597). Without it a project's Claude Code sessions stay.
    /// - Parameter requireOnDisk: On retry, drop files that have already disappeared.
    /// - Parameter inUseCheck: Asked about each item right before it moves. Anything but
    ///   `.free` leaves the item where it is and says why. Only a scheduled clean passes one:
    ///   it starts by itself, so a build can be running.
    /// - Parameter onProgress: Called on the engine's executor after each item starts / successfully
    ///   deletes. Must be cheap; UI publishing is buffered elsewhere.
    @concurrent func deleteItems(
        at urls: [URL],
        pathToDisplayName: [String: String] = [:],
        pathToExpectedSizeBytes: [String: Int64] = [:],
        simulatorRuntimeIDsByPath: [String: String] = [:],
        xcodeComponentsByPath: [String: XcodeComponent.Kind] = [:],
        vnProjectsByPath: [String: TrashedCopy.Identity] = [:],
        movesClaudeSessions: Bool = false,
        requireOnDisk: Bool = false,
        inUseCheck: InUseCheck? = nil,
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)? = nil
    ) async throws -> DeletionReport {
        var bytesMovedToTrash: Int64 = 0
        var trashedCopies: [TrashedCopy] = []
        var bytesRemovedDirectly: Int64 = 0
        var deletedItems: [DeletedItem] = []
        var failedItems: [FailedDeletionItem] = []
        var fullDiskAccess: Bool?
        var skippedItems: [SkippedDeletionItem] = []
        var ownershipWarningPaths: [String] = []
        var keptRuntimeDownloads: [KeptRuntimeDownload] = []
        var installLeftovers: [URL] = []
        let volumeURL = FileManager.default.homeDirectoryForCurrentUser
        let capacityBefore = VolumeCapacityReader.read(for: volumeURL)
        // `evaluate` takes a project folder in a folder the user added (#318)
        // only while that folder is on the list, so the list is read again from
        // disk before anything moves. A folder removed in Settings, or on a drive
        // that went away, is refused.
        let scanAccess: ScanAccess = fullDiskAccessGranted() ? .full : .limited
        ScanFolders.refreshSnapshot(home: home, insideHomeOnly: scanAccess == .limited)
        // Same for the Go module cache: `evaluate` takes the folder the last
        // read found, so a `GOMODCACHE` moved since the scan is refused (#397).
        GoModuleCacheScanPolicy.refreshSnapshot(insideHomeOnly: scanAccess == .limited)
        // And Cargo's shared target folder. Go's refresh just read launchd.
        CargoTargetDirScanPolicy.refreshSnapshot(insideHomeOnly: scanAccess == .limited, readingLaunchd: false)
        let projectHome = home.standardizedFileURL.path

        for url in urls {
            let standardizedPath = url.standardizedFileURL.path
            let friendlyTitle = pathToDisplayName[standardizedPath]
            let passesProjectBoundary = ScanFolders.permitsProjectArtifactMove(url, home: projectHome)
            if requireOnDisk, passesProjectBoundary, !Self.stillOnDisk(url) { continue }

            // Root-owned, so a plain Trash move can only fail. The helper moves them
            // after this loop, all in one request (#127).
            if MacOSInstallLeftovers.isEntryPath(standardizedPath) {
                if DeletionSafetyPolicy.isOfferedForCleanup(url),
                   DeletionSafetyPolicy.evaluate(url) == .allow {
                    installLeftovers.append(url)
                } else {
                    skippedItems.append(SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: "This file was skipped for safety",
                        isUserVisible: true
                    ))
                }
                continue
            }

            if let runtimeID = simulatorRuntimeIDsByPath[standardizedPath] {
                onProgress?(.itemStarted(name: friendlyTitle ?? url.lastPathComponent))
                // Never measured here: the location is an 8 GB mounted image, and
                // the scan already carries what `simctl` reported.
                let size = pathToExpectedSizeBytes[standardizedPath] ?? 0
                switch await simulatorRuntimeRemover(runtimeID) {
                case .removed(let freed, let download, let isLegacyImage):
                    let removedBytes = Self.runtimeRemovedBytes(
                        listed: size,
                        freed: freed,
                        download: download,
                        isLegacyImage: isLegacyImage
                    )
                    bytesRemovedDirectly += removedBytes
                    deletedItems.append(DeletedItem(
                        path: url.path,
                        sizeBytes: removedBytes,
                        displayName: friendlyTitle,
                        movedToTrash: false
                    ))
                    switch download {
                    case .kept(let bytes):
                        keptRuntimeDownloads.append(KeptRuntimeDownload(
                            displayName: friendlyTitle ?? url.lastPathComponent,
                            bytes: bytes
                        ))
                    case .notKept, .unknown:
                        break
                    }
                    onProgress?(.itemDeleted(sizeBytes: removedBytes))
                case .refused(let reason):
                    Self.simulatorLog.notice(
                        "Skipped simulator runtime \(runtimeID, privacy: .public): \(reason, privacy: .public)"
                    )
                    skippedItems.append(SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: "This file was skipped for safety",
                        isUserVisible: true
                    ))
                case .failed(let reason):
                    NSLog("Purge: failed to delete simulator runtime %@ — %@", runtimeID, reason)
                    failedItems.append(FailedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: .unknown,
                        sizeBytes: size
                    ))
                }
                continue
            }

            if let component = xcodeComponentsByPath[standardizedPath] {
                onProgress?(.itemStarted(name: friendlyTitle ?? url.lastPathComponent))
                // Never measured or touched here: the folder is Apple's asset store.
                let size = pathToExpectedSizeBytes[standardizedPath] ?? 0
                switch await xcodeComponentRemover(component, url.standardizedFileURL) {
                case .removed(let freed):
                    let removedBytes = Self.xcodeComponentRemovedBytes(listed: size, freed: freed)
                    bytesRemovedDirectly += removedBytes
                    deletedItems.append(DeletedItem(
                        path: url.path,
                        sizeBytes: removedBytes,
                        displayName: friendlyTitle,
                        movedToTrash: false
                    ))
                    onProgress?(.itemDeleted(sizeBytes: removedBytes))
                case .alreadyGone:
                    // Like a file that vanished before its move: nothing to book or
                    // record, so a Retry reads it as gone and drops the row.
                    Self.xcodeComponentLog.notice(
                        "Xcode component \(component.rawValue, privacy: .public) was already gone"
                    )
                case .refused(let reason):
                    Self.xcodeComponentLog.notice(
                        "Skipped Xcode component \(component.rawValue, privacy: .public): \(reason, privacy: .public)"
                    )
                    skippedItems.append(SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: "This file was skipped for safety",
                        isUserVisible: true
                    ))
                case .failed(let reason):
                    Self.xcodeComponentLog.error(
                        "Failed to delete Xcode component \(component.rawValue, privacy: .public): \(reason, privacy: .public)"
                    )
                    failedItems.append(FailedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: .unknown,
                        sizeBytes: size
                    ))
                }
                continue
            }

            // A project's Claude Code sessions have a route of their own: they go
            // one by one, and `memory` beside them stays (#597).
            if ClaudeCodeSessionScanPolicy.isWhitelistedPath(standardizedPath, home: claudeSessions.home) {
                moveClaudeSessions(
                    of: url,
                    displayName: friendlyTitle,
                    isPicked: movesClaudeSessions,
                    access: scanAccess,
                    bytesMovedToTrash: &bytesMovedToTrash,
                    deletedItems: &deletedItems,
                    failedItems: &failedItems,
                    skippedItems: &skippedItems,
                    trashedCopies: &trashedCopies,
                    fullDiskAccess: &fullDiskAccess,
                    onProgress: onProgress
                )
                continue
            }

            // First, so the row says why its project stayed: VN is open, or the
            // folder is not the one the user picked (#591).
            if let reason = vnProjectRefusal(url, vnProjectsByPath[standardizedPath]) {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: friendlyTitle,
                    reason: reason,
                    isUserVisible: true
                ))
                continue
            }

            // The scan offered every row here, so a refusal now means the answer
            // changed since: Mail opened, Spotify downloaded music, a project
            // started holding state. The row says so instead of vanishing (#174).
            guard passesProjectBoundary, DeletionSafetyPolicy.isOfferedForCleanup(url)
            else {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: friendlyTitle,
                    reason: "This file was skipped for safety",
                    isUserVisible: true
                ))
                continue
            }

            let decision = DeletionSafetyPolicy.evaluate(url)
            switch decision {
            case .allow:
                // The real home, the one `evaluate` just allowed this path under.
                let allowlistHome = FileManager.default.homeDirectoryForCurrentUser
                let failsCursorBoundary = CursorAgentLeftoverScanPolicy.looksLikeCursorLeftoverPath(url, home: allowlistHome)
                    && !CursorAgentLeftoverScanPolicy.passesImmediateTrashBoundary(url)
                // An agent's worktree goes only once git has dropped it (#61), or
                // while git lists it and it is finished (#483). The move check
                // proves the second: `FinishedWorktreeScanPolicy` re-reads it.
                let failsWorktreeBoundary = AgentWorktreeScanPolicy.looksLikeAgentWorktreePath(url, home: allowlistHome)
                    && !AgentWorktreeScanPolicy.passesImmediateTrashBoundary(url)
                    && !FinishedWorktreeScanPolicy.isRegisteredWorktree(url)
                // An nvm version a config or `bin` link names, or a process has
                // open, stays. `isOfferedForCleanup` skips these reads because it
                // also runs on the main thread (#400).
                // A finished worktree or an Xcode build folder gets the check
                // once, right before its move below, after sizing: it reads lsof,
                // ps and git, and asking twice doubled a clean of many worktrees
                // (#498). Anything whose removal never reaches that second check
                // is always asked here.
                let failsNvmBoundary = !Self.waitsForTheLastMoveCheck(url) && !immediateMoveCheck(url)
                let projectIsInUse = ProjectActivityPolicy.artifactBelongsToActiveProject(url, access: scanAccess)
                if failsCursorBoundary || failsWorktreeBoundary || failsNvmBoundary || projectIsInUse {
                    skippedItems.append(SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: "This file was skipped for safety",
                        isUserVisible: true
                    ))
                    continue
                }

                // Asked once per item, after the checks above. The path and
                // project checks below still run before the move, and the read
                // itself takes 0.1 to 0.3 s, so a tool that starts in that time
                // is not seen. The item goes to the Trash and can be put back.
                if let reason = inUseCheck?(url).skipReason {
                    skippedItems.append(SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: reason,
                        isUserVisible: true
                    ))
                    continue
                }

                onProgress?(.itemStarted(name: friendlyTitle ?? url.lastPathComponent))
                // A folder emptied entry by entry sums its entries below, so it is
                // never measured whole here.
                let deletesContentsOnly = DeletionSafetyPolicy.shouldDeleteContentsOnly(url)
                let size = deletesContentsOnly
                    ? 0
                    : (pathToExpectedSizeBytes[standardizedPath] ?? FolderSizing.directoryByteSize(at: url))

                if deletesContentsOnly {
                    var didDeleteAnyContent = false
                    var entryCopies: [TrashedCopy] = []
                    var tracedEveryEntry = true
                    var movedBytes: Int64 = 0
                    let isChatTarget = ChatAppScanPolicy.isChatAppTargetDirectory(
                        standardizedPath,
                        home: allowlistHome.standardizedFileURL.path
                    )

                    do {
                        let contents = try listContents(url)
                        // Entries move one at a time, and a Telegram media folder can
                        // hold tens of thousands. Each one reports its own size as it
                        // moves, so the progress screen keeps moving, and the total
                        // leaves out entries the policy refuses, failed moves and
                        // hidden files instead of claiming the folder's scanned size
                        // (#59). Measuring here also stops Crash Reports being counted
                        // twice when it is emptied before Application Logs. A file
                        // with several names among the entries counts once (#581).
                        var offered: [URL] = []
                        offered.reserveCapacity(contents.count)
                        for entry in contents {
                            if DeletionSafetyPolicy.isOfferedForCleanup(entry) {
                                offered.append(entry)
                            } else if isChatTarget {
                                skippedItems.append(SkippedDeletionItem(
                                    path: entry.path,
                                    displayName: entry.lastPathComponent,
                                    reason: "This file was skipped for safety",
                                    isUserVisible: true
                                ))
                            }
                        }
                        let entrySizes = Self.contentsEntrySizes(offered)
                        for contentURL in offered {
                            if isChatTarget, !immediateMoveCheck(contentURL) {
                                skippedItems.append(SkippedDeletionItem(
                                    path: contentURL.path,
                                    displayName: contentURL.lastPathComponent,
                                    reason: "This file was skipped for safety",
                                    isUserVisible: true
                                ))
                                continue
                            }
                            let entryBytes = entrySizes[contentURL] ?? 0
                            do {
                                if let copy = try moveToTrash(contentURL, itemPath: url.path, sizeBytes: entryBytes) {
                                    entryCopies.append(copy)
                                } else {
                                    tracedEveryEntry = false
                                }
                                didDeleteAnyContent = true
                                movedBytes += entryBytes
                                onProgress?(.itemPartlyDeleted(sizeBytes: entryBytes))
                            } catch {
                                recordDeletionFailure(
                                    path: contentURL.path,
                                    error: error,
                                    displayName: contentURL.lastPathComponent,
                                    sizeBytes: entryBytes,
                                    route: .cache,
                                    failedItems: &failedItems,
                                    fullDiskAccess: &fullDiskAccess
                                )
                            }
                        }
                    } catch {
                        // A folder that cannot even be listed is a failure with a
                        // reason, usually Full Disk Access, not a folder that was
                        // never there (#174).
                        recordDeletionFailure(
                            path: url.path,
                            error: error,
                            displayName: friendlyTitle,
                            sizeBytes: pathToExpectedSizeBytes[standardizedPath] ?? 0,
                            route: .cache,
                            failedItems: &failedItems,
                            fullDiskAccess: &fullDiskAccess
                        )
                    }

                    if didDeleteAnyContent {
                        if tracedEveryEntry { trashedCopies += entryCopies }
                        bytesMovedToTrash += movedBytes
                        deletedItems.append(DeletedItem(
                            path: url.path,
                            sizeBytes: movedBytes,
                            displayName: friendlyTitle
                        ))
                        onProgress?(.itemDeleted(sizeBytes: 0))
                    }
                } else if let udid = Self.coreSimulatorDeviceUDID(from: url) {
                    switch simulatorDeviceRemover(udid, url) {
                    case .removed:
                        bytesRemovedDirectly += size
                        deletedItems.append(DeletedItem(
                            path: url.path,
                            sizeBytes: size,
                            displayName: friendlyTitle,
                            movedToTrash: false
                        ))
                        onProgress?(.itemDeleted(sizeBytes: size))
                    case .failed(let reason, let detail):
                        Self.simulatorLog.error(
                            "simctl could not delete simulator \(udid, privacy: .public): \(detail, privacy: .public)"
                        )
                        failedItems.append(FailedDeletionItem(
                            path: url.path,
                            displayName: friendlyTitle,
                            reason: reason,
                            sizeBytes: size
                        ))
                    }
                } else {
                    // Sizing gives browsers, Node, and other projects time to
                    // start using a folder. Recheck before the Trash move.
                    guard ScanFolders.permitsProjectArtifactMove(url, home: projectHome),
                          DeletionSafetyPolicy.isOfferedForCleanup(url),
                          !ProjectActivityPolicy.artifactBelongsToActiveProject(url, access: scanAccess),
                          immediateMoveCheck(url)
                    else {
                        skippedItems.append(SkippedDeletionItem(
                            path: url.path,
                            displayName: friendlyTitle,
                            reason: "This file was skipped for safety",
                            isUserVisible: true
                        ))
                        continue
                    }
                    // VN could have opened while the project was measured (#591).
                    if let reason = vnProjectRefusal(url, vnProjectsByPath[standardizedPath]) {
                        skippedItems.append(SkippedDeletionItem(
                            path: url.path,
                            displayName: friendlyTitle,
                            reason: reason,
                            isUserVisible: true
                        ))
                        continue
                    }
                    // Go makes each module folder read-only, and the Trash could
                    // not empty them like that. The owner gets write permission
                    // first, as `go clean -modcache` does. A folder that can't be
                    // changed keeps the whole cache where it is (#397).
                    var goModeChanges: GoModuleCacheScanPolicy.ModeChanges?
                    if GoModuleCacheScanPolicy.isWholeCacheRoot(url) {
                        guard let changes = GoModuleCacheScanPolicy.makeFoldersWritable(in: url) else {
                            failedItems.append(FailedDeletionItem(
                                path: url.path,
                                displayName: friendlyTitle,
                                reason: .unknown,
                                sizeBytes: size
                            ))
                            continue
                        }
                        // The walk can take a while on a big cache. Something
                        // added meanwhile, such as a `src` folder, stops the move.
                        // The module folders just made writable were Go's.
                        let refused = GoModuleCacheScanPolicy.$foldersMadeWritable.withValue(changes.goModules) {
                            GoModuleCacheScanPolicy.refusesDeletion(url)
                        }
                        guard !refused else {
                            GoModuleCacheScanPolicy.restoreModes(changes)
                            skippedItems.append(SkippedDeletionItem(
                                path: url.path,
                                displayName: friendlyTitle,
                                reason: "This file was skipped for safety",
                                isUserVisible: true
                            ))
                            continue
                        }
                        goModeChanges = changes
                    }
                    // A worktree git lists takes its entry in `.git/worktrees`
                    // along (#483), read now while its `.git` file is still here.
                    var worktreeAdmin: FinishedWorktreeScanPolicy.AdminFolder?
                    if FinishedWorktreeScanPolicy.isRegisteredWorktree(url) {
                        guard let admin = FinishedWorktreeScanPolicy.adminFolder(ofWorktree: url) else {
                            skippedItems.append(SkippedDeletionItem(
                                path: url.path,
                                displayName: friendlyTitle,
                                reason: "This file was skipped for safety",
                                isUserVisible: true
                            ))
                            continue
                        }
                        worktreeAdmin = admin
                    }
                    do {
                        if let copy = try moveToTrash(
                            url, itemPath: url.path, sizeBytes: size, picked: vnProjectsByPath[standardizedPath]
                        ) {
                            trashedCopies.append(copy)
                        }
                        bytesMovedToTrash += size
                        deletedItems.append(DeletedItem(path: url.path, sizeBytes: size, displayName: friendlyTitle))
                        onProgress?(.itemDeleted(sizeBytes: size))
                        if let worktreeAdmin {
                            bytesMovedToTrash += moveWorktreeAdminFolder(
                                worktreeAdmin,
                                worktree: url,
                                deletedItems: &deletedItems,
                                skippedItems: &skippedItems,
                                trashedCopies: &trashedCopies
                            )
                        }
                    } catch is NotThePickedItem {
                        skippedItems.append(SkippedDeletionItem(
                            path: url.path,
                            displayName: friendlyTitle,
                            reason: "This file was skipped for safety",
                            isUserVisible: true
                        ))
                    } catch {
                        // Put Go's read-only mark back, so a Retry still
                        // recognises the cache.
                        if let goModeChanges { GoModuleCacheScanPolicy.restoreModes(goModeChanges) }
                        recordDeletionFailure(
                            path: url.path,
                            error: error,
                            displayName: friendlyTitle,
                            sizeBytes: size,
                            route: .cache,
                            failedItems: &failedItems,
                            fullDiskAccess: &fullDiskAccess
                        )
                    }
                }

            case .blockedNeverDelete, .blockedNotWhitelisted:
                let reason = decision.skipReason ?? "Skipped for safety"
                skippedItems.append(
                    SkippedDeletionItem(
                        path: url.path,
                        displayName: friendlyTitle,
                        reason: reason,
                        isUserVisible: decision.isUserVisibleSkip
                    )
                )
            }
        }

        if !installLeftovers.isEmpty {
            await moveInstallLeftovers(
                installLeftovers,
                pathToDisplayName: pathToDisplayName,
                pathToExpectedSizeBytes: pathToExpectedSizeBytes,
                bytesMovedToTrash: &bytesMovedToTrash,
                deletedItems: &deletedItems,
                failedItems: &failedItems,
                skippedItems: &skippedItems,
                ownershipWarningPaths: &ownershipWarningPaths,
                onProgress: onProgress
            )
        }

        let capacityAfter = VolumeCapacityReader.read(for: volumeURL)
        let report = DeletionReport(
            bytesMovedToTrash: bytesMovedToTrash,
            bytesRemovedDirectly: bytesRemovedDirectly,
            deletedItems: deletedItems,
            failedItems: failedItems,
            skippedItems: skippedItems,
            capacityBefore: capacityBefore,
            capacityAfter: capacityAfter,
            timestamp: Date(),
            ownershipWarningPaths: ownershipWarningPaths,
            keptRuntimeDownloads: keptRuntimeDownloads,
            trashedCopies: trashedCopies
        )
        return report
    }

    /// Moves a project's Claude Code sessions to the Trash, or one session when
    /// `url` is a session's path, which a Retry has (#597). The project's folder
    /// is never moved, so whatever is not a session stays in it.
    ///
    /// A session goes whole: its own folder first, then its transcript. When the
    /// folder can't move the transcript stays with it, and the session is one
    /// failed row under the transcript's path, so a Retry takes both.
    private func moveClaudeSessions(
        of url: URL,
        displayName: String?,
        isPicked: Bool,
        access: ScanAccess,
        bytesMovedToTrash: inout Int64,
        deletedItems: inout [DeletedItem],
        failedItems: inout [FailedDeletionItem],
        skippedItems: inout [SkippedDeletionItem],
        trashedCopies: inout [TrashedCopy],
        fullDiskAccess: inout Bool?,
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)?
    ) {
        func skip(_ path: String, _ reason: String) {
            skippedItems.append(SkippedDeletionItem(path: path, displayName: displayName, reason: reason, isUserVisible: true))
        }
        guard isPicked, claudeSessions.isAllowed(url) else {
            return skip(url.path, ClaudeCodeSessionScanPolicy.skippedReasonKey)
        }
        let cleared: ClaudeCodeSessionScanPolicy.Cleared
        switch ClaudeCodeSessionScanPolicy.sessionsToMove(
            url, home: claudeSessions.home, access: access, context: claudeSessions.context
        ) {
        case .failure(let refusal): return skip(url.path, refusal.reasonKey)
        case .success(let found): cleared = found
        }
        let sessions = cleared.sessions

        onProgress?(.itemStarted(name: displayName ?? url.lastPathComponent))
        let sizes = Self.contentsEntrySizes(sessions.flatMap(\.items))
        var movedBytes: Int64 = 0
        var movedAny = false
        var copies: [TrashedCopy] = []
        var tracedEveryCopy = true
        for session in sessions {
            // Claude Code can start in the project while the others go, and then
            // the rest stay, under one row.
            if let refusal = ClaudeCodeSessionScanPolicy.refusalNow(
                cleared, home: claudeSessions.home, access: access, context: claudeSessions.context
            ) {
                skip(url.path, refusal.reasonKey)
                break
            }
            // Asked last, since it covers this session alone.
            guard ClaudeCodeSessionScanPolicy.hasRested(session, context: claudeSessions.context) else {
                skip(session.transcript.path, BuildCacheInUseCheck.inUseReasonKey)
                continue
            }
            var waitingBytes = session.items.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
            for item in session.items {
                guard claudeSessions.isAllowed(item) else {
                    skip(session.transcript.path, ClaudeCodeSessionScanPolicy.skippedReasonKey)
                    break
                }
                do {
                    let bytes = sizes[item] ?? 0
                    if let copy = try moveToTrash(item, itemPath: url.path, sizeBytes: bytes) {
                        copies.append(copy)
                    } else {
                        tracedEveryCopy = false
                    }
                    movedAny = true
                    movedBytes += bytes
                    waitingBytes -= bytes
                    onProgress?(.itemPartlyDeleted(sizeBytes: bytes))
                } catch {
                    recordDeletionFailure(
                        path: session.transcript.path,
                        error: error,
                        displayName: displayName,
                        sizeBytes: waitingBytes,
                        route: .cache,
                        failedItems: &failedItems,
                        fullDiskAccess: &fullDiskAccess
                    )
                    break
                }
            }
        }
        guard movedAny else { return }
        if tracedEveryCopy { trashedCopies += copies }
        bytesMovedToTrash += movedBytes
        deletedItems.append(DeletedItem(path: url.path, sizeBytes: movedBytes, displayName: displayName))
        onProgress?(.itemDeleted(sizeBytes: 0))
    }

    /// Hands the selected `macOS Install Data` entries to the helper in one request.
    /// One request matters: every move changes the folder's date, so the helper
    /// decides the date rule once, before the first move. The rule is checked here
    /// too, so a waiting update is never even sent. There is no other route: with
    /// the helper off, the entries come back as one-time setup.
    private func moveInstallLeftovers(
        _ urls: [URL],
        pathToDisplayName: [String: String],
        pathToExpectedSizeBytes: [String: Int64],
        bytesMovedToTrash: inout Int64,
        deletedItems: inout [DeletedItem],
        failedItems: inout [FailedDeletionItem],
        skippedItems: inout [SkippedDeletionItem],
        ownershipWarningPaths: inout [String],
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)?
    ) async {
        guard installLeftoverRule() else {
            for url in urls {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: pathToDisplayName[url.standardizedFileURL.path],
                    reason: "This file was skipped for safety",
                    isUserVisible: true
                ))
            }
            return
        }

        let first = urls[0].standardizedFileURL.path
        onProgress?(.itemStarted(name: pathToDisplayName[first] ?? urls[0].lastPathComponent))
        // Each starts as a failure, so the shared folding below credits only what the
        // helper reports moved.
        let pending = urls.map { url in
            let key = url.standardizedFileURL.path
            return FailedDeletionItem(
                path: url.path,
                displayName: pathToDisplayName[key],
                reason: .unknown,
                sizeBytes: pathToExpectedSizeBytes[key] ?? FolderSizing.directoryByteSize(at: url)
            )
        }
        failedItems.append(contentsOf: pending)
        let result = await privilegedMover(urls)
        foldPrivilegedResult(
            result,
            candidateIDs: Set(pending.map(\.id)),
            bytesMovedToTrash: &bytesMovedToTrash,
            deletedItems: &deletedItems,
            failedItems: &failedItems,
            ownershipWarningPaths: &ownershipWarningPaths,
            pathToDisplayName: pathToDisplayName,
            onProgress: onProgress
        )
    }

    /// The route for items the user picks one by one: Large Files rows (single
    /// files, and whole VM and Safari download bundles), AI models, and the
    /// uninstaller's apps, leftovers and command-line tools. Each path must
    /// pass one of the four policy gates below; this route never consults the cache allowlist,
    /// which refuses the user's own files by design. Items always move to Trash.
    ///
    /// `aiModelPaths` are the components of AI model rows. They answer to
    /// `AIModelScanPolicy` alone: several stores sit under `~/Library`, where
    /// the uninstall gate admits any path, so the model gate's refusals (a
    /// store root, GPT4All's local-documents database) would never hold if
    /// another gate could still say yes (#157).
    ///
    /// `privilegedBundlePaths` are the `.app` bundles the user chose to uninstall,
    /// also in `privilegedEligiblePaths`. They may go to the helper after any
    /// permission error, not only one macOS gave no reason for (#299).
    ///
    /// `largeFilesOnly` makes `LargeFileScanPolicy` the only gate, for Move
    /// to… (#434), whose originals are always Large Files rows. `beforeTrash`
    /// is asked about each path right before it moves, after every gate, and
    /// a no leaves it where it is: Move to… uses it to check the original is
    /// still the file whose copy it checked. `duplicateKeeperCheck` is asked
    /// last of all, for Delete extra copies.
    @concurrent func deleteUserSelectedFiles(
        at urls: [URL],
        pathToDisplayName: [String: String] = [:],
        pathToExpectedSizeBytes: [String: Int64] = [:],
        aiModelPaths: Set<String> = [],
        goInstalledToolPaths: Set<String> = [],
        privilegedEligiblePaths: Set<String> = [],
        privilegedBundlePaths: Set<String> = [],
        largeFilesOnly: Bool = false,
        beforeTrash: (@Sendable (URL) -> Bool)? = nil,
        duplicateKeeperCheck: DuplicateKeeperCheck? = nil,
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)? = nil
    ) async throws -> DeletionReport {
        var bytesMovedToTrash: Int64 = 0
        var trashedCopies: [TrashedCopy] = []
        var deletedItems: [DeletedItem] = []
        var failedItems: [FailedDeletionItem] = []
        var fullDiskAccess: Bool?
        var skippedItems: [SkippedDeletionItem] = []
        var ownershipWarningPaths: [String] = []
        let volumeURL = home
        let capacityBefore = VolumeCapacityReader.read(for: volumeURL)
        // A command-line tool's shims are eligible only while they point into
        // its folder, so the pairs are read once, before anything moves (#225).
        // The gates read Ollama's store from launchd too, read again here (#318).
        LaunchdEnvironment.refresh()
        // Taken once, so every check in the batch reads the same store, even if
        // a scan reads launchd again meanwhile (#318 review).
        let modelEnvironment = AIModelScanPolicy.modelEnvironment
        let commandLineToolPaths = CommandLineToolScanPolicy.eligiblePaths(home: home, environment: modelEnvironment)
        // A tool `go install` left is one file in Go's bin folder, checked
        // with Go again here (#578). Only a path the caller marked as one is
        // asked about, and such a path has no other gate: a file Go no longer
        // vouches for must not pass as something else, such as an app
        // leftover when `GOBIN` sits under Application Support.
        let markedGoTools = largeFilesOnly ? [] : urls.filter {
            goInstalledToolPaths.contains($0.standardizedFileURL.path)
        }
        let goToolPaths = GoInstalledToolScanPolicy.eligiblePaths(among: markedGoTools, home: home)
        // The folders the user added for Large Files (#318), read once from
        // disk for the batch, so a folder removed in Settings is refused.
        let addedScanRoots = ScanFolders.roots(home: home)

        for url in urls {
            let standardizedPath = url.standardizedFileURL.path
            let friendlyTitle = pathToDisplayName[standardizedPath]

            // AI model components live in hidden runtime directories that the
            // large-file policy deliberately refuses, so they carry their own
            // equally narrow gate. The uninstaller adds a third: an app bundle in
            // an app root, or a leftover inside a known Library location. The
            // fourth is a command-line tool's folder, shims and job plists.
            let isAIModel = aiModelPaths.contains(standardizedPath)
            let isGoTool = goInstalledToolPaths.contains(standardizedPath)
            let isEligible = largeFilesOnly
                ? !isAIModel && !isGoTool
                    && LargeFileScanPolicy.isEligibleForDeletion(url, home: home, addedRoots: addedScanRoots)
                : isGoTool
                ? goToolPaths.contains(standardizedPath)
                : isAIModel
                ? AIModelScanPolicy.isEligibleForDeletion(url, home: home, environment: modelEnvironment)
                : LargeFileScanPolicy.isEligibleForDeletion(url, home: home, addedRoots: addedScanRoots)
                    || AIModelScanPolicy.isEligibleForDeletion(url, home: home, environment: modelEnvironment)
                    || AppUninstallScanPolicy.isEligibleForUninstallDeletion(url, home: home)
                    || commandLineToolPaths.contains(standardizedPath)
            // Stamped here, from the flags this call was given, so a retry asks the
            // same gate with the same flags (#174).
            let route = DeletionRoute.userSelected(
                isAIModel: isAIModel,
                privilegedEligible: privilegedEligiblePaths.contains(standardizedPath)
            )
            guard isEligible else {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: friendlyTitle,
                    reason: "This file was skipped for safety",
                    isUserVisible: true,
                    route: route
                ))
                continue
            }

            // Last, right before the move: the gates above read launchd and
            // walk folders, which takes time an app may use to save the file.
            if let beforeTrash, !beforeTrash(url) {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: friendlyTitle,
                    reason: "This file changed, so it was left in place",
                    isUserVisible: true,
                    route: route
                ))
                continue
            }
            if let duplicateKeeperCheck, !duplicateKeeperCheck.mayTrash(url) {
                skippedItems.append(SkippedDeletionItem(
                    path: url.path,
                    displayName: friendlyTitle,
                    reason: DuplicateKeeperCheck.reasonKey,
                    isUserVisible: true,
                    route: route
                ))
                continue
            }

            onProgress?(.itemStarted(name: friendlyTitle ?? url.lastPathComponent))
            let size = pathToExpectedSizeBytes[standardizedPath] ?? FolderSizing.singleFileSize(at: url)
            do {
                if let copy = try moveToTrash(url, itemPath: url.path, sizeBytes: size) {
                    trashedCopies.append(copy)
                }
                bytesMovedToTrash += size
                deletedItems.append(DeletedItem(path: url.path, sizeBytes: size, displayName: friendlyTitle))
                onProgress?(.itemDeleted(sizeBytes: size))
            } catch {
                recordDeletionFailure(
                    path: url.path,
                    error: error,
                    displayName: friendlyTitle,
                    sizeBytes: size,
                    route: route,
                    failedItems: &failedItems,
                    fullDiskAccess: &fullDiskAccess
                )
            }
        }

        // Only paths the uninstall planner proved have a non-writable parent may use
        // the administrator helper. Other deletion routes pass an empty set.
        if !privilegedEligiblePaths.isEmpty {
            await applyPrivilegedFallback(
                bytesMovedToTrash: &bytesMovedToTrash,
                deletedItems: &deletedItems,
                failedItems: &failedItems,
                ownershipWarningPaths: &ownershipWarningPaths,
                privilegedEligiblePaths: privilegedEligiblePaths,
                privilegedBundlePaths: privilegedBundlePaths,
                pathToDisplayName: pathToDisplayName,
                onProgress: onProgress
            )
        }

        let capacityAfter = VolumeCapacityReader.read(for: volumeURL)
        let report = DeletionReport(
            bytesMovedToTrash: bytesMovedToTrash,
            bytesRemovedDirectly: 0,
            deletedItems: deletedItems,
            failedItems: failedItems,
            skippedItems: skippedItems,
            capacityBefore: capacityBefore,
            capacityAfter: capacityAfter,
            timestamp: Date(),
            ownershipWarningPaths: ownershipWarningPaths,
            trashedCopies: trashedCopies
        )
        return report
    }

    /// Escalates only explicit uninstall paths whose ordinary move failed: the app
    /// bundles the user chose, and leftovers whose parent folder is not writable.
    /// When the helper is enabled, successful moves fold into `deletedItems`;
    /// otherwise the result screen can offer one-time setup. Nothing here shows a
    /// system prompt on its own.
    private func applyPrivilegedFallback(
        bytesMovedToTrash: inout Int64,
        deletedItems: inout [DeletedItem],
        failedItems: inout [FailedDeletionItem],
        ownershipWarningPaths: inout [String],
        privilegedEligiblePaths: Set<String>,
        privilegedBundlePaths: Set<String>,
        pathToDisplayName: [String: String],
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)?
    ) async {
        // A root-owned bundle and a locked one fail the same way without Full Disk
        // Access (Cocoa 513, OSStatus -5000, measured for #299), and both read as
        // needing it. Only a look at the flags tells them apart, so a locked or
        // SIP-marked bundle is named as protected and never sent.
        // A path counts as a chosen bundle only when the caller named it one *and*
        // it is a real `.app` in an app root. The helper also accepts a leftover
        // root's direct children (`~/Library/Containers/<id>`), so this never rests
        // on every caller keeping leftovers out of `privilegedBundlePaths`.
        func isChosenBundle(_ path: String) -> Bool {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard privilegedBundlePaths.contains(url.path),
                  url.pathExtension == "app",
                  AppUninstallScanPolicy.isRealAppBundle(url) else { return false }
            let appRoots = AppUninstallScanPolicy.installedAppRoots(home: home).map { $0.standardizedFileURL.path }
            return AppFolders.folderDepth(ofAppAtPath: url.path, roots: appRoots, home: home) != nil
        }

        // The helper takes a bundle only from the two built-in Applications
        // folders, and moves everything into `~/.Trash` with a rename, which
        // can't leave the home folder's volume. So an app on a drive or in a
        // folder the user added is never sent (#99).
        func helperCanReach(_ path: String) -> Bool {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard AppFolders.isOnHomeVolume(url, home: home) else { return false }
            guard isChosenBundle(path) else { return true }
            let builtIn = AppFolders.builtInRoots(home: home).map { $0.standardizedFileURL.path }
            return AppBundleReach.folderDepth(ofAppAtPath: url.path, roots: builtIn) != nil
        }

        failedItems = failedItems.map { item in
            guard item.reason == .needsFullDiskAccess,
                  isChosenBundle(item.path),
                  FileProtection.blocksRemoval(URL(fileURLWithPath: item.path)) else { return item }
            return FailedDeletionItem(
                path: item.path,
                displayName: item.displayName,
                reason: .systemProtected,
                sizeBytes: item.sizeBytes,
                route: item.route
            )
        }

        // With Full Disk Access granted, an ownership denial resolves to `.unknown`.
        // Without it, the same denial reads as needing Full Disk Access, which says
        // nothing about an app bundle: Full Disk Access guards user data, not app
        // folders, and the helper moves a root-owned bundle without it (#299). So a
        // chosen bundle goes to the helper either way. A leftover still goes only on
        // `.unknown`, so one in a privacy-protected folder is never moved as root.
        // Busy and system-protected failures keep their own handling.
        // An app the helper can't reach says to use Finder instead (#99).
        failedItems = failedItems.map { item in
            guard isChosenBundle(item.path), !helperCanReach(item.path) else { return item }
            switch item.reason {
            case .needsFullDiskAccess, .needsAdministrator, .unknown:
                return FailedDeletionItem(
                    path: item.path,
                    displayName: item.displayName,
                    reason: .moveInFinder,
                    sizeBytes: item.sizeBytes,
                    route: item.route
                )
            case .needsAdministratorAccount, .inUse, .systemProtected, .safetySkipped, .cacheInUse, .cacheNotChecked, .extraCopyKept, .keptForOtherApp,
                 .xcodeLicenseNotAccepted, .simulatorServiceNeedsRestart, .simulatorToolsMissing,
                 .moveInFinder:
                return item
            }
        }

        let candidates = failedItems.filter { item in
            let key = URL(fileURLWithPath: item.path).standardizedFileURL.path
            guard privilegedEligiblePaths.contains(key),
                  FileManager.default.fileExists(atPath: item.path),
                  helperCanReach(item.path) else { return false }
            switch item.reason {
            case .unknown:
                return true
            case .needsFullDiskAccess:
                return isChosenBundle(item.path)
            case .needsAdministrator, .needsAdministratorAccount, .inUse, .systemProtected, .safetySkipped, .cacheInUse, .cacheNotChecked, .extraCopyKept,
                 .keptForOtherApp, .xcodeLicenseNotAccepted, .simulatorServiceNeedsRestart,
                 .simulatorToolsMissing, .moveInFinder:
                return false
            }
        }
        guard !candidates.isEmpty else { return }

        let result = await privilegedMover(candidates.map { URL(fileURLWithPath: $0.path) })
        foldPrivilegedResult(
            result,
            candidateIDs: Set(candidates.map(\.id)),
            bytesMovedToTrash: &bytesMovedToTrash,
            deletedItems: &deletedItems,
            failedItems: &failedItems,
            ownershipWarningPaths: &ownershipWarningPaths,
            pathToDisplayName: pathToDisplayName,
            onProgress: onProgress
        )
    }

    /// Folds a helper result back into the run. Moved items are credited; an item
    /// the helper may still be finishing counts only if it is gone from disk. A
    /// candidate still present is a real failure when the helper tried, with the
    /// reason the helper gave, and one-time setup (`.needsAdministrator`) when it
    /// isn't on. Other failures pass through.
    private func foldPrivilegedResult(
        _ result: PrivilegedMoveResult,
        candidateIDs: Set<UUID>,
        bytesMovedToTrash: inout Int64,
        deletedItems: inout [DeletedItem],
        failedItems: inout [FailedDeletionItem],
        ownershipWarningPaths: inout [String],
        pathToDisplayName: [String: String],
        onProgress: (@Sendable (DeletionProgressEvent) -> Void)?
    ) {
        let movedPaths = Set(result.moved.map { $0.standardizedFileURL.path })
        let indeterminatePaths = Set(result.indeterminate.map { $0.standardizedFileURL.path })
        let ownershipIncompletePaths = Set(result.ownershipIncomplete.map { $0.standardizedFileURL.path })
        let failureCodes = Dictionary(
            result.failureCodes.map { ($0.key.standardizedFileURL.path, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )

        func replacing(_ item: FailedDeletionItem, with reason: CleanFailureReason) -> FailedDeletionItem {
            FailedDeletionItem(
                path: item.path,
                displayName: item.displayName,
                reason: reason,
                sizeBytes: item.sizeBytes,
                route: item.route
            )
        }

        // Records a moved item: credits its bytes, lists it as deleted, advances
        // progress, and carries forward any "emptying may ask for a password" note.
        func recordMoved(_ item: FailedDeletionItem, standardized: String) {
            bytesMovedToTrash += item.sizeBytes
            deletedItems.append(DeletedItem(
                path: item.path,
                sizeBytes: item.sizeBytes,
                displayName: pathToDisplayName[standardized] ?? item.displayName
            ))
            if ownershipIncompletePaths.contains(standardized) {
                ownershipWarningPaths.append(item.path)
            }
            onProgress?(.itemDeleted(sizeBytes: item.sizeBytes))
        }

        var stillFailed: [FailedDeletionItem] = []
        for item in failedItems {
            let standardized = URL(fileURLWithPath: item.path).standardizedFileURL.path
            if movedPaths.contains(standardized) {
                recordMoved(item, standardized: standardized)
            } else if indeterminatePaths.contains(standardized) {
                // The helper timed out and may still be finishing. If the source is
                // already gone, the move did land — credit it rather than leaving a
                // removal button stuck forever. If it is still on disk, keep the
                // honest original error and let the uncertainty stand. An app's
                // "needs Full Disk Access" was never the cause, so it reads as unknown.
                if FileManager.default.fileExists(atPath: item.path) {
                    stillFailed.append(item.reason == .needsFullDiskAccess ? replacing(item, with: .unknown) : item)
                } else {
                    recordMoved(item, standardized: standardized)
                }
            } else if candidateIDs.contains(item.id) {
                if result.helperAvailable {
                    // An enabled helper attempted the move and the item is still here:
                    // a real failure, not one-time setup, so the user never sees
                    // "Set Up" again. The row says what the helper ran into (#299).
                    stillFailed.append(replacing(item, with: Self.reasonAfterHelperFailure(
                        path: item.path,
                        code: failureCodes[standardized],
                        refusal: result.refusal
                    )))
                } else {
                    // Helper isn't enabled yet: present it as one-time setup.
                    stillFailed.append(replacing(item, with: .needsAdministrator))
                }
            } else {
                stillFailed.append(item)
            }
        }
        failedItems = stillFailed
    }

    /// The reason for an item an enabled helper tried and left in place, from what it
    /// said (#299). Never "needs Full Disk Access": the helper runs without it.
    /// - Parameter code: The item's errno from the helper, or
    ///   `PurgeHelperConstants.outsideAllowedLocationsCode`; `nil` when it gave none.
    static func reasonAfterHelperFailure(
        path: String,
        code: Int?,
        refusal: HelperMoveRefusal
    ) -> CleanFailureReason {
        switch refusal {
        case .notAdministrator:
            return .needsAdministratorAccount
        case .invalidTrash, .invalidPeer, .approvalUnavailable:
            return .unknown
        case .accepted:
            break
        }
        guard let code else { return .unknown }
        if code == Int(EBUSY) { return .inUse }
        // EPERM can come from a flag, SIP or a privacy check, so the flags are read
        // on disk before the row claims that macOS protects it.
        if code == Int(EPERM) || code == Int(EACCES),
           FileProtection.blocksRemoval(URL(fileURLWithPath: path)) {
            return .systemProtected
        }
        return .unknown
    }

    /// True when `deleteItems` removes this URL for good instead of moving it to the
    /// Trash: a simulator runtime whose path is in `simulatorRuntimePaths`, an Xcode
    /// component whose path is in `xcodeComponentPaths`, or a simulator device
    /// folder. Confirmations use the same rule as the engine.
    static func removesDirectly(
        _ url: URL,
        simulatorRuntimePaths: Set<String>,
        xcodeComponentPaths: Set<String> = []
    ) -> Bool {
        let path = url.standardizedFileURL.path
        if simulatorRuntimePaths.contains(path) || xcodeComponentPaths.contains(path) { return true }
        return coreSimulatorDeviceUDID(from: url) != nil
    }

    /// Returns the simulator UDID when `url` is exactly `…/CoreSimulator/Devices/{UUID}`.
    /// The link guard asks the same rule, so it lives in the policy (#422).
    private static func coreSimulatorDeviceUDID(from url: URL) -> String? {
        DeletionSafetyPolicy.simulatorDeviceUDID(from: url)
    }

    /// Deleting a large device is real disk work, so this is generous — but still bounded, so a
    /// wedged CoreSimulator cannot leave the delete run hanging forever.
    private static let simctlDeleteTimeout: TimeInterval = 120
    private static let simctlDeviceListTimeout: TimeInterval = 30

    /// `simctl delete` removes the folder and the list entry before it exits: 0.07 s
    /// for a new device on the dev Mac. The few extra checks only cover a slow disk.
    private static let simctlDeviceGoneChecks = 4

    /// Public on purpose: simctl's text is the only way to read a failed device
    /// delete from someone's log (#161).
    private static let simulatorLog = Logger(subsystem: "io.getpurge.app", category: "simulators")

    /// Public on purpose for the same reason: `xcodebuild`'s text is the only way
    /// to read a failed component delete from someone's log (#132).
    private static let xcodeComponentLog = Logger(subsystem: "io.getpurge.app", category: "xcode-components")

    /// Prefetched with a contents-only listing, so sizing a file costs no extra stat.
    private static let contentsEntryKeys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey
    ]

    /// The entries of a folder emptied entry by entry. Hidden ones are left out.
    static func visibleContents(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: contentsEntryKeys,
            options: [.skipsHiddenFiles]
        )
    }

    /// On-disk size of each entry about to be moved, counted the way the scan sized
    /// the row (#131): a file's or link's allocated size, or its share when it is a
    /// full APFS clone (`SharedBlocks`), and the folder walk for folders.
    ///
    /// A file with several hard links counts once across the whole list, as it
    /// does in the row, which one walk of the folder sized (#581). Telegram keeps
    /// much of its media under two names, and counting every name booked up to
    /// twice what the row showed. The file's bytes go to the first entry in
    /// `entries` that holds a name of it, a file at the top or a folder with it
    /// inside. Its other names count nothing, whichever of them moves. So when
    /// that first entry stays, its failed row keeps the bytes for a Retry, and
    /// the total booked falls short of the row. It never passes it. For the same
    /// reason a folder counts its 512-byte blocks as they are, not rounded up to
    /// a kilobyte as a row is.
    static func contentsEntrySizes(_ entries: [URL]) -> [URL: Int64] {
        var unreadable = Set<URL>()
        return contentsEntrySizes(entries, unreadable: &unreadable)
    }

    /// The same, and puts each entry that couldn't be measured in `unreadable`. Its
    /// size is 0 as well, which alone doesn't tell it from an empty one.
    static func contentsEntrySizes(_ entries: [URL], unreadable: inout Set<URL>) -> [URL: Int64] {
        let keys = Set(contentsEntryKeys)
        let values = entries.map { try? $0.resourceValues(forKeys: keys) }
        let isFolder = values.map { $0?.isDirectory == true && $0?.isSymbolicLink != true }
        let folders = zip(entries, isFolder).filter(\.1).map { $0.0.standardizedFileURL.path }
        var walked = FolderWalker.shared.sizesKeepingLinkedFilesApart(of: folders).makeIterator()

        var sizes: [URL: Int64] = [:]
        // The files at the top and the hard-linked files in folders that an
        // earlier entry has counted.
        var counted = Set<FileKey>()
        for (index, entry) in entries.enumerated() {
            if isFolder[index] {
                // nil for a folder that could not be read.
                guard let folder = walked.next() ?? nil else {
                    unreadable.insert(entry)
                    sizes[entry] = 0
                    continue
                }
                var blocks = folder.blocks
                for (file, fileBlocks) in folder.linkedFiles where counted.insert(file).inserted {
                    blocks += fileBlocks
                }
                sizes[entry] = blocks * 512
            } else {
                if values[index] == nil { unreadable.insert(entry) }
                let allocated = Int64(values[index]?.totalFileAllocatedSize ?? 0)
                guard allocated != 0, isFirstName(of: entry, counted: &counted) else {
                    sizes[entry] = 0
                    continue
                }
                sizes[entry] = SharedBlocks.countedBytes(ofFileAt: entry.path, allocated: allocated)
            }
        }
        return sizes
    }

    /// False for a file that is already in `counted`, which it joins otherwise.
    /// A file that can't be read is always a first name. The link itself is
    /// read, never its target.
    ///
    /// The link count is not asked. Telegram takes a download's `_partial` name
    /// away when it finishes, and a file whose other name went after an earlier
    /// entry counted it has one link by now. It is still the same file.
    static func isFirstName(of file: URL, counted: inout Set<FileKey>) -> Bool {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return true }
        return counted.insert(FileKey(device: info.st_dev, fileID: UInt64(info.st_ino))).inserted
    }

    /// Asks CoreSimulator to delete one device. It counts as removed only when the
    /// UDID is gone from `simctl list devices` and its folder is gone, whatever
    /// simctl's exit code said.
    static func removeSimulatorDevice(
        udid: String,
        folder: URL,
        runSimctl: Simctl.Runner = Simctl.run,
        folderExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        pollInterval: TimeInterval = 0.5
    ) -> SimulatorDeviceRemoval {
        guard let result = runSimctl(["delete", udid], simctlDeleteTimeout) else {
            return .failed(.fromSimctl(nil), detail: "could not launch simctl")
        }

        let checks = result.succeeded ? simctlDeviceGoneChecks : 1
        for check in 0..<checks {
            if check > 0 { Thread.sleep(forTimeInterval: pollInterval) }
            if isSimulatorDeviceListed(udid, runSimctl: runSimctl) == false, !folderExists(folder) {
                return .removed
            }
        }

        let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail: String
        if result.timedOut {
            detail = "timed out after \(Int(simctlDeleteTimeout))s"
        } else if result.status == 0 {
            detail = "exit 0, but the device is still listed or its folder is still there"
        } else {
            detail = "exit \(result.status): \(stderr.isEmpty ? "no error text" : stderr)"
        }
        // simctl said yes and the device is still there: nothing in its text names
        // a cause, so this stays unknown and a retry stays on offer.
        let reason: CleanFailureReason = result.succeeded ? .unknown : .fromSimctl(result)
        return .failed(reason, detail: detail)
    }

    /// `nil` when the list could not be read, which never counts as gone.
    private static func isSimulatorDeviceListed(_ udid: String, runSimctl: Simctl.Runner) -> Bool? {
        guard let listing = runSimctl(["list", "devices", "--json"], simctlDeviceListTimeout),
              listing.succeeded,
              let devices = SimulatorDeviceList.parse(listing.stdout)
        else { return nil }
        return devices.contains(udid: udid)
    }

    /// `simctl runtime delete` hands the work to simdiskimaged and returns at once
    /// with exit 0. The image is unmounted and dropped from the list a few seconds
    /// later, so success is the identifier vanishing from `runtime list`, not the
    /// exit code. Measured at 5 s for an 8 GB image; the budget leaves room for a
    /// slow disk and the unmount retries the daemon makes when the volume is busy.
    private static let simctlRuntimeDeleteTimeout: TimeInterval = 180
    private static let simctlRuntimeListTimeout: TimeInterval = 30
    private static let simctlRuntimePollInterval: TimeInterval = 1

    /// Apple removes a newer runtime's download in the seconds after the image
    /// leaves the list. One still there after this many more polls stayed.
    private static let runtimeDownloadGoneChecks = 10

    /// Asks CoreSimulator to remove one runtime image and waits for it to be gone.
    /// Then it reads what the volume gave back, and whether Apple kept the download
    /// the image came from: an older runtime is mounted from inside that download,
    /// so the space only comes back if the download goes too (#165).
    static func removeSimulatorRuntime(
        identifier: String,
        runSimctl: Simctl.Runner = Simctl.run,
        assetsRoot: URL = SimulatorRuntime.mobileAssetRoot,
        readAvailableBytes: @Sendable () -> Int64? = { VolumeCapacityReader.read()?.availableBytes },
        pollInterval: TimeInterval = simctlRuntimePollInterval,
        settleInterval: Duration = .seconds(1)
    ) async -> SimulatorRuntimeRemoval {
        // Read first: the build names the download, and the list forgets it once
        // the runtime goes.
        guard let list = simulatorRuntimeList(runSimctl: runSimctl) else {
            return .failed("Could not read simctl runtime list")
        }
        guard let entry = list[identifier] as? [String: Any] else {
            return .failed("simctl runtime list no longer names the runtime")
        }
        let build = entry["build"] as? String
        let kind = entry["kind"] as? String ?? ""
        let downloads = SimulatorRuntime.downloads(in: assetsRoot)

        // The scan's rule, read again from disk right before the delete, as the
        // other gates do.
        if SimulatorRuntime.isHeldByAppleDownload(kind: kind, build: build, downloadBuilds: downloads.map { Set($0.map(\.build)) }) {
            if let build, downloads != nil {
                return .refused("older runtime mounted from Apple's download of build \(build)")
            }
            return .refused("older runtime whose Apple download could not be checked")
        }
        let download = build.flatMap { build in
            downloads?.first { SimulatorRuntime.isSameBuild($0.build, build) }
        }
        let availableBefore = readAvailableBytes()

        guard let result = runSimctl(["runtime", "delete", identifier], simctlRuntimeDeleteTimeout) else {
            return .failed("Could not launch simctl")
        }
        if result.timedOut {
            return .failed("simctl runtime delete timed out after \(Int(simctlRuntimeDeleteTimeout))s")
        }
        if result.status != 0 {
            let errText = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(errText.isEmpty ? "simctl runtime delete failed (exit \(result.status))" : errText)
        }

        let deadline = Date().addingTimeInterval(simctlRuntimeDeleteTimeout)
        var listed: Bool? = true
        while Date() < deadline {
            // `nil`, a list that could not be read, never counts as gone.
            listed = simulatorRuntimeList(runSimctl: runSimctl).map { $0[identifier] != nil }
            if listed == false { break }
            try? await Task.sleep(for: .seconds(pollInterval))
        }
        guard listed == false else {
            return .failed("runtime still listed after \(Int(simctlRuntimeDeleteTimeout))s")
        }

        if let download {
            var checks = 0
            while FileManager.default.fileExists(atPath: download.folder.path), checks < runtimeDownloadGoneChecks {
                checks += 1
                try? await Task.sleep(for: .seconds(pollInterval))
            }
        }
        let freed = await VolumeCapacityReader.settle(
            since: availableBefore,
            interval: settleInterval,
            read: readAvailableBytes
        )
        let downloadAfter: RuntimeDownloadAfterRemoval
        if build == nil || downloads == nil {
            downloadAfter = .unknown
        } else if let download {
            downloadAfter = downloadAfterRemoval(download.folder)
        } else {
            downloadAfter = .notKept
        }
        return .removed(freed: freed, download: downloadAfter, isLegacyImage: SimulatorRuntime.isLegacyImage(kind: kind))
    }

    /// A download folder still there is kept. One `du` can't measure is kept
    /// without a size, unless it went while it was being measured.
    private static func downloadAfterRemoval(_ folder: URL) -> RuntimeDownloadAfterRemoval {
        guard FileManager.default.fileExists(atPath: folder.path) else { return .notKept }
        if let bytes = FolderSizing.directoryByteSizeIfMeasurable(at: folder) {
            return .kept(bytes: bytes)
        }
        return FileManager.default.fileExists(atPath: folder.path) ? .kept(bytes: nil) : .notKept
    }

    /// The bytes a removed runtime is booked at: what the volume gave back, never
    /// what `simctl` listed, which can be wrong either way (#165). A reading that
    /// settled under the noise floor books nothing. With no settled reading,
    /// `simctl`'s size stands only for a newer runtime whose download is known to
    /// be gone, since its image was that download.
    static func runtimeRemovedBytes(
        listed: Int64,
        freed: VolumeCapacityReader.SettledGain,
        download: RuntimeDownloadAfterRemoval,
        isLegacyImage: Bool
    ) -> Int64 {
        switch freed {
        case .gained(let bytes):
            return bytes
        case .belowNoiseFloor:
            return 0
        case .unknown:
            switch download {
            case .notKept:
                return isLegacyImage ? 0 : listed
            case .kept, .unknown:
                return 0
            }
        }
    }

    /// `simctl runtime list -j` by image identifier, `nil` when it could not be read.
    private static func simulatorRuntimeList(runSimctl: Simctl.Runner) -> [String: Any]? {
        guard let listing = runSimctl(["runtime", "list", "-j"], simctlRuntimeListTimeout),
              listing.succeeded
        else { return nil }
        return try? JSONSerialization.jsonObject(with: listing.stdout) as? [String: Any]
    }

    /// Retries one failed item through the route that tried it the first time, so
    /// the same gate decides again with the same flags (#174). A Large Files row
    /// retried through the cache route used to be refused there every time and
    /// vanish from the report, which left Retry on the screen for good.
    func retryDeleteItem(
        at url: URL,
        displayName: String?,
        expectedSizeBytes: Int64,
        route: DeletionRoute,
        simulatorRuntimeID: String? = nil,
        xcodeComponent: XcodeComponent.Kind? = nil,
        vnProject: TrashedCopy.Identity? = nil,
        duplicateKeeperCheck: DuplicateKeeperCheck? = nil
    ) async -> RetryOutcome {
        let key = url.standardizedFileURL.path
        // A runtime, device or Xcode component row's path is only a handle for
        // `simctl` or `xcodebuild`, so only a file row can be seen to be gone.
        let isToolHandle = simulatorRuntimeID != nil || xcodeComponent != nil
            || Self.coreSimulatorDeviceUDID(from: url) != nil
        // The cache route checks existence only after validating an added folder.
        if route != .cache, !isToolHandle, !Self.stillOnDisk(url) {
            return .alreadyGone
        }

        let names = [key: displayName ?? url.lastPathComponent]
        let sizes = [key: expectedSizeBytes]
        let report: DeletionReport
        do {
            switch route {
            case .cache:
                report = try await deleteItems(
                    at: [url],
                    pathToDisplayName: names,
                    pathToExpectedSizeBytes: sizes,
                    simulatorRuntimeIDsByPath: simulatorRuntimeID.map { [key: $0] } ?? [:],
                    xcodeComponentsByPath: xcodeComponent.map { [key: $0] } ?? [:],
                    vnProjectsByPath: vnProject.map { [key: $0] } ?? [:],
                    // Only a row the user confirmed can have failed.
                    movesClaudeSessions: true,
                    requireOnDisk: !isToolHandle
                )
            case .userSelected(let isAIModel, let privilegedEligible):
                report = try await deleteUserSelectedFiles(
                    at: [url],
                    pathToDisplayName: names,
                    pathToExpectedSizeBytes: sizes,
                    aiModelPaths: isAIModel ? [key] : [],
                    privilegedEligiblePaths: privilegedEligible ? [key] : [],
                    duplicateKeeperCheck: duplicateKeeperCheck
                )
            case .lockedUninstall:
                // A held app is finished bundle first by the store, never one path
                // at a time here. The row stays as it is.
                return .failed(.needsAdministrator)
            }
        } catch {
            return .failed(.unknown)
        }

        if !report.deletedItems.isEmpty {
            return .deleted(
                bytes: report.bytesMovedToTrash + report.bytesRemovedDirectly,
                movedToTrash: report.deletedItems.allSatisfy(\.movedToTrash),
                remaining: report.failedItems,
                keptRuntimeDownloads: report.keptRuntimeDownloads,
                worktreeEntryKept: report.skippedItems.contains { $0.reason == Self.worktreeEntryKeptReason },
                trashedCopies: report.trashedCopies
            )
        }
        if let failed = report.failedItems.first { return .failed(failed.reason) }
        if let skipped = report.skippedItems.first { return .failed(.skipped(skipped.reason)) }
        // The move found nothing there: it went some other way since the clean.
        return .alreadyGone
    }

    /// Whether something is still at `url`, the link itself for a symlink. Only a
    /// clear "no such file" counts as gone: a path that cannot be read at all is
    /// still a failure to show, not a row to drop.
    static func stillOnDisk(_ url: URL) -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        return !(errno == ENOENT || errno == ENOTDIR)
    }

    struct NotThePickedItem: Error {}

    /// Moves one item to the Trash. Returns where it landed, or nil when that
    /// can't be told for sure, and the item then stays in the Trash (#368).
    ///
    /// `picked` is the folder a VN project's row stands for (#591). Another folder
    /// at that path by now throws `NotThePickedItem` and nothing moves.
    func moveToTrash(_ url: URL, itemPath: String, sizeBytes: Int64, picked: TrashedCopy.Identity? = nil) throws -> TrashedCopy? {
        let source = TrashedCopy.Identity(at: url)
        if let picked, source != picked { throw NotThePickedItem() }
        guard let landed = try trash(url) else { return nil }
        return TrashedCopy(at: landed, source: source, itemPath: itemPath, sizeBytes: sizeBytes)
    }

    /// Probes Full Disk Access the first time a run needs to know, then reuses the
    /// answer. A folder whose contents all fail used to probe once per entry (#190).
    private func knownFullDiskAccess(cachedIn cached: inout Bool?) -> Bool {
        if let cached { return cached }
        let granted = fullDiskAccessGranted()
        cached = granted
        return granted
    }

    private func recordDeletionFailure(
        path: String,
        error: Error,
        displayName: String?,
        sizeBytes: Int64,
        route: DeletionRoute,
        failedItems: inout [FailedDeletionItem],
        fullDiskAccess: inout Bool?
    ) {
        guard let reason = CleanFailureReason.resolved(
            from: error,
            path: path,
            fullDiskAccessGranted: knownFullDiskAccess(cachedIn: &fullDiskAccess)
        ) else {
            NSLog("Purge: item already gone, skipping %@", path)
            return
        }
        NSLog("Purge: failed to delete %@ — %@", path, error.localizedDescription)
        failedItems.append(FailedDeletionItem(
            path: path,
            displayName: displayName,
            reason: reason,
            sizeBytes: sizeBytes,
            route: route
        ))
    }
}
