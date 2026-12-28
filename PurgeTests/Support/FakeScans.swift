import Foundation
@testable import Purge

/// Scans that record what they were asked for. App Caches scans, project discovery,
/// the git status check and the Full Disk Access steps can be held open until the
/// test finishes them.
///
/// Exclusions and safety choices the store saves go to the test run's scratch
/// folder (`TestHost.supportDirectory()`), which every test in the run shares, so
/// use paths no other test uses.
@MainActor
final class FakeScans {
    var hasAccess = false
    var holdsGeneral = false
    var holdsDeveloper = false
    var holdsProjects = false
    var holdsLargeFiles = false
    var holdsGitStatus = false
    var holdsFullAccessSteps = false
    var holdsEverythingElse = false
    /// Yielded by an Everything else walk as soon as it starts. A held walk then
    /// stays open until it is let go.
    var everythingElseEvents: [EverythingElseMeasureEvent] = []
    /// What the Command-line tools scan returns (#225).
    var commandLineTools = CommandLineToolScanResult()
    /// The apps an uninstaller scan finds and what each app's total counts.
    /// Nil runs the real scan, so a test that calls `scanInstalledApps` sets both.
    var installedApps: (() -> AsyncStream<InstalledApp>)?
    var appLeftovers: ((InstalledApp) -> AsyncStream<UninstallItem>)?
    /// The leftovers of removed apps. Nil runs the real scan, so a test that calls
    /// `scanOrphanLeftovers` sets it.
    var orphanLeftovers: (() -> AsyncStream<UninstallItem>)?
    /// Large Files events sent by the test one at a time, in place of
    /// `largeFileEvents`.
    var largeFileList: HeldList<LargeFileScanEvent>?
    private(set) var everythingElseAccesses: [ScanAccess] = [] { didSet { scanStarted() } }
    /// The sizes each walk was handed as already measured, in call order.
    private(set) var everythingElseKnownSizes: [[String: Int64]] = []
    /// What opening a folder on the Everything else map finds (#437), by
    /// normalized path. A path with no entry can't be read.
    var everythingElseFolders: [String: EverythingElseFolderContents] = [:]
    /// Holds each folder sizing open until `finishHeldEverythingElseFolders`.
    var holdsEverythingElseFolders = false
    /// Holds each sizing of these folders, by normalized path, until
    /// `finishHeldEverythingElseFolder(_:)` lets the oldest one go.
    var holdsEverythingElseFolderPaths: Set<String> = []
    /// Every folder sizing asked for, in order, with the access it was given.
    private(set) var everythingElseFolderRequests: [(path: String, access: ScanAccess)] = [] { didSet { scanStarted() } }
    /// When each of `everythingElseFolderRequests` came in, so a test of the gap
    /// between two sizings measures the gap itself. Checking that nothing has
    /// happened "yet" fails when the machine stalls past the gap.
    private(set) var everythingElseFolderRequestTimes: [ContinuousClock.Instant] = []
    /// Every folder the Everything else map asked to watch (#527), in order.
    private(set) var watchedFolderRequests: [String] = []
    /// Makes the next folder watches fail to start, as FSEvents can.
    var failsFolderWatch = false
    /// Folders the store is told are gone from disk, by normalized path.
    var missingFolders: Set<String> = []
    /// Whole-map folders the store is told are gone from disk (#527), by
    /// normalized path. Read off the main actor, so it has its own lock.
    let goneTiles = LockedPaths()
    /// The names at the top of the Trash (#527), lowercased.
    let trashNames = LockedPaths()
    /// The watch running now, if any. `sendFolderChanges` reaches it.
    private(set) var activeFolderWatch: FakeFolderWatch?

    /// Delivers changes to the running folder watch, as FSEvents would.
    func sendFolderChanges(_ changes: EverythingElseFolderChanges) {
        activeFolderWatch?.deliver(changes)
    }
    /// Yielded by an App Caches scan as soon as it starts. A held scan then stays
    /// open until it is let go.
    var generalEvents: [CacheScanEvent] = []
    /// Yielded by a Dev Tools scan that is not held, before it finishes.
    var developerEvents: [DeveloperScanEvent] = []
    /// Runs where a full scan prepares, before its halves start (#370). It
    /// runs on the main actor without a pause, so a task it starts gets its
    /// turn after the halves are started and before either has run.
    var onPrepareFullScan: (() -> Void)?
    /// Yielded by project discovery as soon as it starts. A held discovery then
    /// stays open until it is let go.
    var projectEvents: [DeveloperScanEvent] = []
    /// Yielded by a Large Files walk as soon as it starts. A held walk then stays
    /// open until it is let go; one that is not held ends with `.finished`.
    var largeFileEvents: [LargeFileScanEvent] = []
    /// How many Large Files walks have started. The AI model passes list nothing.
    private(set) var largeFileScanCount = 0 { didSet { scanStarted() } }
    /// What the git status check answers, by standardized path, once it returns.
    /// A path with no answer comes back clean, as a folder outside any repository does.
    var gitAnswers: [String: GitWorktreeStatus] = [:]
    /// When set, the store's git status checks go to this real checker instead of
    /// `gitAnswers`, so a test can see what its session cache does to them.
    var gitStatusChecker: GitStatusChecker?
    private(set) var generalAccesses: [ScanAccess] = []
    private(set) var developerAccesses: [ScanAccess] = []
    private(set) var projectScanCount = 0
    /// The paths of every git status check, in the order the checks started.
    private(set) var gitStatusRequests: [[URL]] = []
    /// Git status checks that have returned their answers to the store.
    private(set) var gitStatusAnswerCount = 0
    /// Full Disk Access steps as they start, plus anything a test adds.
    var log: [String] = []
    /// Runs as each Full Disk Access step starts, so a test can change what the
    /// store holds the way the real step would.
    var onFullAccessStep: ((ScanStep) -> Void)?
    /// Every scan in the order it started: App Caches with its access, and the steps.
    private(set) var events: [String] = []

    private var heldGeneral: [AsyncStream<CacheScanEvent>.Continuation] = []
    private var heldDeveloper: [AsyncStream<DeveloperScanEvent>.Continuation] = []
    private var heldProjects: [AsyncStream<DeveloperScanEvent>.Continuation] = []
    private var heldLargeFiles: [AsyncStream<LargeFileScanEvent>.Continuation] = []
    private var heldGitStatus: [CheckedContinuation<Void, Never>] = []
    private var heldSteps: [CheckedContinuation<Void, Never>] = []
    private var heldEverythingElse: [AsyncStream<EverythingElseMeasureEvent>.Continuation] = []
    private var heldEverythingElseFolders: [CheckedContinuation<Void, Never>] = []
    private var heldEverythingElseFolderPaths: [String: [CheckedContinuation<Void, Never>]] = [:]
    private let suite = ThrowawayDefaults()
    private var scanWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once `condition` holds. It is checked again each time a Large
    /// Files walk, an Everything else walk or a folder sizing starts here, so a
    /// test waits for that moment itself rather than polling against a clock.
    func until(_ condition: () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { scanWaiters.append($0) }
        }
    }

    private func scanStarted() {
        let waiters = scanWaiters
        scanWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// `gitChecker` is the one a clean asks before it moves anything. `fileDeleter`
    /// is the engine a clean or a retry runs; pass one with a `FakeTrash` so a test
    /// moves nothing real.
    /// `lastScanStore` is the saved-scan file (#283); pass one on a temporary file
    /// to test it. Without one the store reads and writes no saved scan.
    func makeStore(
        gitChecker: GitStatusChecker = GitStatusChecker(),
        fileDeleter: FileDeleter = FileDeleter(),
        trashedCopyRemover: TrashedCopyRemover = TrashedCopyRemover(),
        lastScanStore: LastScanStore? = nil,
        uninstallScanner: AppUninstallScanner = AppUninstallScanner()
    ) -> PurgeStore {
        let store = PurgeStore(
            defaults: defaults,
            scanSources: sources,
            gitChecker: gitChecker,
            fileDeleter: fileDeleter,
            trashedCopyRemover: trashedCopyRemover,
            lastScanStore: lastScanStore,
            scanRecordStore: scanRecordStore,
            uninstallScanner: uninstallScanner
        )
        // No test stops or starts a real launchd job (#462).
        store.startupJobStopper = { _ in .notLoaded }
        store.startupJobStarter = { _ in true }
        store.refreshPermission()
        return store
    }

    /// The throwaway defaults the store reads and writes.
    var defaults: UserDefaults { suite.defaults }

    /// The scan records the store saves and reads at launch, for seeding and
    /// reading back. Kept in memory, so a read gives exactly the last write.
    var scanRecordStore: ScanRecordStore { ScanRecordStore(storage: scanRecordStorage) }
    /// The bytes behind `scanRecordStore`, by defaults key.
    let scanRecordStorage = MemoryScanRecordStorage()

    func finishHeldSteps() {
        let steps = heldSteps
        heldSteps = []
        steps.forEach { $0.resume() }
    }

    func finishHeldGeneral() {
        let held = heldGeneral
        heldGeneral = []
        held.forEach { $0.finish() }
    }

    /// Sends more events to every held App Caches scan, which stays open.
    func yieldGeneral(_ events: [CacheScanEvent]) {
        for continuation in heldGeneral {
            events.forEach { continuation.yield($0) }
        }
    }

    /// Sends events to every held Dev Tools scan, which stays open.
    func yieldDeveloper(_ events: [DeveloperScanEvent]) {
        for continuation in heldDeveloper {
            events.forEach { continuation.yield($0) }
        }
    }

    func finishHeldProjects() {
        let held = heldProjects
        heldProjects = []
        held.forEach { $0.finish() }
    }

    /// Lets every held Large Files walk run to its end.
    func finishHeldLargeFiles() {
        let held = heldLargeFiles
        heldLargeFiles = []
        for continuation in held {
            continuation.yield(.finished(LargeFileScanSummary(minBytes: 0)))
            continuation.finish()
        }
    }

    /// Sends more events to a held Everything else walk.
    func yieldEverythingElse(_ events: [EverythingElseMeasureEvent]) {
        for continuation in heldEverythingElse {
            events.forEach { continuation.yield($0) }
        }
    }

    func finishHeldEverythingElse() {
        let held = heldEverythingElse
        heldEverythingElse = []
        held.forEach { $0.finish() }
    }

    /// Lets every held folder sizing return, with `everythingElseFolders` as it is now.
    func finishHeldEverythingElseFolders() {
        let held = heldEverythingElseFolders
        heldEverythingElseFolders = []
        held.forEach { $0.resume() }
    }

    /// Lets the oldest held sizing of `path` return, with `everythingElseFolders`
    /// as it is now.
    func finishHeldEverythingElseFolder(_ path: String) {
        guard var held = heldEverythingElseFolderPaths[path], !held.isEmpty else { return }
        let first = held.removeFirst()
        heldEverythingElseFolderPaths[path] = held
        first.resume()
    }

    /// Lets every held git status check return, with `gitAnswers` as they are now.
    func finishHeldGitStatus() {
        let held = heldGitStatus
        heldGitStatus = []
        held.forEach { $0.resume() }
    }

    /// Releases every held scan and stops holding new ones, so a scan that starts
    /// after this call cannot hang the test either.
    func cleanUp() {
        holdsGeneral = false
        holdsDeveloper = false
        holdsProjects = false
        holdsLargeFiles = false
        holdsGitStatus = false
        holdsFullAccessSteps = false
        holdsEverythingElse = false
        holdsEverythingElseFolders = false
        holdsEverythingElseFolderPaths = []
        finishHeldEverythingElse()
        finishHeldEverythingElseFolders()
        let heldPaths = heldEverythingElseFolderPaths
        heldEverythingElseFolderPaths = [:]
        heldPaths.values.joined().forEach { $0.resume() }
        finishHeldGeneral()
        heldDeveloper.forEach { $0.finish() }
        finishHeldProjects()
        finishHeldLargeFiles()
        finishHeldGitStatus()
        finishHeldSteps()
        suite.remove()
    }

    private var sources: ScanSources {
        ScanSources(
            fullDiskAccess: { self.hasAccess },
            general: { access in
                self.generalAccesses.append(access)
                self.events.append("general \(access)")
                let (stream, continuation) = AsyncStream<CacheScanEvent>.makeStream()
                self.generalEvents.forEach { continuation.yield($0) }
                if self.holdsGeneral {
                    self.heldGeneral.append(continuation)
                } else {
                    continuation.finish()
                }
                return stream
            },
            developer: { access in
                self.developerAccesses.append(access)
                let (stream, continuation) = AsyncStream<DeveloperScanEvent>.makeStream()
                if self.holdsDeveloper {
                    self.heldDeveloper.append(continuation)
                } else {
                    self.developerEvents.forEach { continuation.yield($0) }
                    continuation.finish()
                }
                return stream
            },
            projects: { _ in
                self.projectScanCount += 1
                let (stream, continuation) = AsyncStream<DeveloperScanEvent>.makeStream()
                self.projectEvents.forEach { continuation.yield($0) }
                if self.holdsProjects {
                    self.heldProjects.append(continuation)
                } else {
                    continuation.finish()
                }
                return stream
            },
            largeFiles: { minBytes, _ in
                self.largeFileScanCount += 1
                self.events.append("largeFiles")
                if let list = self.largeFileList { return list.stream() }
                let (stream, continuation) = AsyncStream<LargeFileScanEvent>.makeStream()
                self.largeFileEvents.forEach { continuation.yield($0) }
                if self.holdsLargeFiles {
                    self.heldLargeFiles.append(continuation)
                } else {
                    continuation.yield(.finished(LargeFileScanSummary(minBytes: minBytes)))
                    continuation.finish()
                }
                return stream
            },
            aiModels: { _, _, _, _ in
                let (stream, continuation) = AsyncStream<LargeFile>.makeStream()
                continuation.finish()
                return stream
            },
            fullAccessStep: { step, _ in
                self.log.append("step \(step.rawValue)")
                self.events.append("step \(step.rawValue)")
                self.onFullAccessStep?(step)
                if self.holdsFullAccessSteps {
                    await withCheckedContinuation { self.heldSteps.append($0) }
                }
            },
            everythingElse: { access, knownSizes in
                self.everythingElseAccesses.append(access)
                self.everythingElseKnownSizes.append(knownSizes)
                self.events.append("everythingElse \(access)")
                let (stream, continuation) = AsyncStream<EverythingElseMeasureEvent>.makeStream()
                self.everythingElseEvents.forEach { continuation.yield($0) }
                if self.holdsEverythingElse {
                    self.heldEverythingElse.append(continuation)
                } else {
                    continuation.finish()
                }
                return stream
            },
            everythingElseFolder: { url, _, access, progress in
                let path = OverviewSizedItem.normalized(url.standardizedFileURL.path)
                self.everythingElseFolderRequestTimes.append(.now)
                self.everythingElseFolderRequests.append((path, access))
                if self.holdsEverythingElseFolders {
                    progress(0.5)
                    await withCheckedContinuation { self.heldEverythingElseFolders.append($0) }
                } else if self.holdsEverythingElseFolderPaths.contains(path) {
                    await withCheckedContinuation { self.heldEverythingElseFolderPaths[path, default: []].append($0) }
                }
                return self.everythingElseFolders[path]
            },
            commandLineTools: {
                self.events.append("commandLineTools")
                return self.commandLineTools
            },
            gitStatuses: { urls in
                self.gitStatusRequests.append(urls)
                if let checker = self.gitStatusChecker {
                    return await checker.cleanupStatuses(for: urls)
                }
                if self.holdsGitStatus {
                    await withCheckedContinuation { self.heldGitStatus.append($0) }
                }
                var answers: [String: GitWorktreeStatus] = [:]
                for url in urls {
                    let key = url.standardizedFileURL.path
                    answers[key] = self.gitAnswers[key] ?? .clean
                }
                self.gitStatusAnswerCount += 1
                return answers
            },
            prepareFullScan: { _ in self.onPrepareFullScan?() },
            watchFolder: { url, onChange in
                let path = OverviewSizedItem.normalized(url.standardizedFileURL.path)
                self.watchedFolderRequests.append(path)
                if self.failsFolderWatch { return nil }
                let watch = FakeFolderWatch(path: path, onChange: onChange) { [weak self] stopped in
                    if self?.activeFolderWatch === stopped { self?.activeFolderWatch = nil }
                }
                self.activeFolderWatch = watch
                return watch
            },
            folderExists: { url in
                !self.missingFolders.contains(OverviewSizedItem.normalized(url.standardizedFileURL.path))
            },
            folderIsGone: { [goneTiles] url in
                goneTiles.contains(OverviewSizedItem.normalized(url.standardizedFileURL.path))
            },
            trashEntryNames: { [trashNames] in trashNames.all() },
            installedApps: installedApps,
            appLeftovers: appLeftovers,
            orphanLeftovers: orphanLeftovers
        )
    }
}

/// A set of paths that a scan source reads off the main actor.
nonisolated final class LockedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []

    func set(_ new: Set<String>) {
        lock.withLock { paths = new }
    }

    func contains(_ path: String) -> Bool {
        lock.withLock { paths.contains(path) }
    }

    func all() -> Set<String> {
        lock.withLock { paths }
    }
}

/// A folder watch that only reports what a test sends it (#527).
@MainActor
final class FakeFolderWatch: FolderChangeWatch {
    let path: String
    private(set) var isStopped = false
    private let onChange: (EverythingElseFolderChanges) -> Void
    private let onStop: (FakeFolderWatch) -> Void

    init(path: String, onChange: @escaping (EverythingElseFolderChanges) -> Void, onStop: @escaping (FakeFolderWatch) -> Void) {
        self.path = path
        self.onChange = onChange
        self.onStop = onStop
    }

    func deliver(_ changes: EverythingElseFolderChanges) {
        guard !isStopped else { return }
        onChange(changes)
    }

    func stop() {
        isStopped = true
        onStop(self)
    }
}
