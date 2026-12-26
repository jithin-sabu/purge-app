import Foundation

/// Where the store's scans get their access and their results.
///
/// The app always uses `live`. Tests pass their own so the scan queue can be driven
/// end to end, with scans that stay open until the test lets them finish, without
/// walking this Mac's disk or asking macOS about access.
struct ScanSources {
    /// Whether Purge has Full Disk Access right now.
    var fullDiskAccess: () -> Bool
    /// The App Caches scan.
    var general: (ScanAccess) -> AsyncStream<CacheScanEvent>
    /// The Dev Tools scan, before project discovery.
    var developer: (ScanAccess) -> AsyncStream<DeveloperScanEvent>
    /// Project discovery, which carries Dev Tools on after `developer` ends.
    var projects: (ScanAccess) -> AsyncStream<DeveloperScanEvent>
    /// The Large Files walk, with its size and age thresholds. Ends with `.finished`.
    var largeFiles: (_ minBytes: Int64, _ staleDays: Int) -> AsyncStream<LargeFileScanEvent>
    /// The AI model rows Large Files lists ahead of and beside the walk (#157).
    var aiModels: (_ minBytes: Int64, _ staleDays: Int, ScanAccess, AIModelScanner.Pass) -> AsyncStream<LargeFile>
    /// Runs a Large Files, apps or leftovers step for the queue. Nil runs the real scan.
    var fullAccessStep: ((ScanStep, _ forced: Bool) async -> Void)?
    /// The Everything else walk (#220), with the access it may read with.
    /// The walk, given the access and the folders the other tabs already sized
    /// (path to bytes), which it counts without reading.
    var everythingElse: (ScanAccess, [String: Int64]) -> AsyncStream<EverythingElseMeasureEvent>
    /// One folder opened on the Everything else map (#437): the folders inside
    /// it, sized. Nil when it can't be read or the caller was cancelled.
    var everythingElseFolder: (URL, EverythingElseGroup, ScanAccess, @escaping @Sendable (Double) -> Void) async -> EverythingElseFolderContents?
    /// The uninstaller's Command-line tools scan (#225).
    var commandLineTools: () async -> CommandLineToolScanResult
    /// Git status for the rows a scan found, keyed by standardized path. A clean
    /// asks `GitStatusChecker` again for each path before it moves anything, and
    /// never reads this.
    var gitStatuses: ([URL]) async -> [String: GitWorktreeStatus]
    /// Runs before a full scan starts its parts side by side. The live one
    /// lists every app container's caches folder alone first (see
    /// `PurgeStore.runFullScan`); tests leave it nil or pass a hook, and read
    /// none of the user's folders.
    var prepareFullScan: ((ScanAccess) async -> Void)? = nil
    /// Watches the outermost folder open on the Everything else map and
    /// everything under it (#527), calling back with what changed. Nil
    /// watches nothing; the live one uses FSEvents. It returns nil when the
    /// watch could not start.
    var watchFolder: ((URL, @escaping (EverythingElseFolderChanges) -> Void) -> FolderChangeWatch?)? = nil
    /// Whether an open Everything else folder is still a folder on disk, asked only
    /// when the folder that holds it changed (#527). Nil counts every folder
    /// as there.
    var folderExists: ((URL) -> Bool)? = nil
    /// Whether a folder on the whole Everything else map is gone from disk,
    /// asked when the Trash figure moves or Purge comes back to the front
    /// (#527). Only a missing path, or a file in its place, counts as gone: a
    /// folder that can't be looked at is not. Called off the main actor. Nil
    /// counts every folder as there.
    var folderIsGone: (@Sendable (URL) -> Bool)? = nil
    /// The names at the top of every Trash `TrashStore` counts, lowercased
    /// (#527). Empty when none can be read. Called off the main actor. Nil
    /// finds nothing in the Trash.
    var trashEntryNames: (@Sendable () -> Set<String>)? = nil
    /// Whether any part of Purge's window can be seen. An open Everything else
    /// folder that keeps changing on disk is not read again while it can't.
    /// Nil counts the window as in sight.
    var isAppWindowVisible: (() -> Bool)? = nil
    /// The apps the uninstaller lists, one at a time as its scan finds them.
    /// Nil, as in the app, reads the app folders.
    var installedApps: (() -> AsyncStream<InstalledApp>)? = nil
    /// One app's bundle and leftovers, for the total on its tile. Nil, as in
    /// the app, looks in the Library folders.
    var appLeftovers: ((InstalledApp) -> AsyncStream<UninstallItem>)? = nil
    /// The leftovers of removed apps, one at a time as their scan finds them.
    /// Nil, as in the app, looks in the Library folders.
    var orphanLeftovers: (() -> AsyncStream<UninstallItem>)? = nil

    static func live(
        cacheScanner: CacheScanner,
        devScanner: DevScanner,
        gitChecker: GitStatusChecker,
        largeFileScanner: LargeFileScanner,
        aiModelScanner: AIModelScanner,
        everythingElseMeasurer: EverythingElseMeasurer
    ) -> ScanSources {
        ScanSources(
            fullDiskAccess: { PermissionChecker().hasFullDiskAccess() },
            general: { cacheScanner.scanGeneralStream(access: $0) },
            developer: { devScanner.scanDevToolsStream(access: $0) },
            projects: { devScanner.discoverProjectsStream(access: $0) },
            largeFiles: { largeFileScanner.scanEvents(minBytes: $0, staleDays: $1) },
            aiModels: { aiModelScanner.scanStream(minBytes: $0, staleDays: $1, access: $2, pass: $3) },
            fullAccessStep: nil,
            everythingElse: { everythingElseMeasurer.measureStream(access: $0, knownSizes: $1) },
            everythingElseFolder: { url, group, access, progress in
                let home = FileManager.default.homeDirectoryForCurrentUser
                let task = Task.detached(priority: .userInitiated) {
                    EverythingElseFolderSizer.contents(of: url, group: group, access: access, home: home, progress: progress)
                }
                return await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            },
            commandLineTools: { await CommandLineToolScanner().scan() },
            gitStatuses: { await gitChecker.cleanupStatuses(for: $0) },
            prepareFullScan: { access in
                guard access == .full else { return }
                await Task.detached(priority: .userInitiated) {
                    CacheDiscoveryPaths.touchContainerCaches(home: FileManager.default.homeDirectoryForCurrentUser)
                }.value
            },
            watchFolder: { url, onChange in EverythingElseFolderWatcher(folder: url, onChange: onChange) },
            // A folder, through any link: a file left at the path counts as gone.
            folderExists: { url in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
            },
            folderIsGone: { ScanSources.isFolderGone($0) },
            trashEntryNames: { ScanSources.trashEntryNames(in: TrashStore.trashDirectories()) },
            isAppWindowVisible: { MainWindowLocator.isAppWindowVisible }
        )
    }

    /// The names directly in each of `trashes`, lowercased. A Trash that
    /// can't be listed adds nothing.
    nonisolated static func trashEntryNames(in trashes: [URL]) -> Set<String> {
        var names: Set<String> = []
        for trash in trashes {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: trash.path) else { continue }
            names.formUnion(entries.map { $0.lowercased() })
        }
        return names
    }

    /// Whether a Trash holds an item that came from a folder named `name`:
    /// one of that name, or that name and a space, which is how Finder names
    /// an item whose name the Trash already holds. APFS ignores case, so this
    /// does too. `entries` are lowercased.
    nonisolated static func trashHolds(_ name: String, in entries: Set<String>) -> Bool {
        let name = name.lowercased()
        if entries.contains(name) { return true }
        let prefix = name + " "
        return entries.contains { $0.hasPrefix(prefix) }
    }

    /// Whether nothing is at `url` any more, or a file took the folder's
    /// place (#527). `fileExists` reads a refusal as gone, which would drop a
    /// tile the walk measured whenever access is lost, so only ENOENT and
    /// ENOTDIR count. Follows links, as the walk sized them.
    nonisolated static func isFolderGone(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR }
        return (info.st_mode & S_IFMT) != S_IFDIR
    }
}
