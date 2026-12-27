import Combine
import Foundation

/// Per-item progress emitted by `FileDeleter` while a deletion run executes off the main actor.
enum DeletionProgressEvent: Sendable {
    case itemStarted(name: String)
    /// One entry of the current item moved, with that entry's own size. Folders
    /// emptied one entry at a time send these so the total keeps moving instead of
    /// waiting for the last file.
    case itemPartlyDeleted(sizeBytes: Int64)
    /// The item finished. `sizeBytes` is whatever its partial events did not
    /// already report: the whole size for a single move, 0 for an emptied folder.
    case itemDeleted(sizeBytes: Int64)
}

/// Lock-protected accumulator between the deletion engine and the UI.
/// The engine writes per item; a main-actor poller reads a snapshot every
/// ~120ms so `@Published` state is never updated per item.
final class DeletionProgressBuffer: @unchecked Sendable {
    struct Snapshot: Equatable {
        /// Running sum of sizes moved to the trash, not space reclaimed.
        var bytesMovedToTrash: Int64 = 0
        var itemsCompleted: Int = 0
        var currentItemName: String?
    }

    private let lock = NSLock()
    private var current = Snapshot()

    func ingest(_ event: DeletionProgressEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .itemStarted(let name):
            current.currentItemName = name
        case .itemPartlyDeleted(let sizeBytes):
            current.bytesMovedToTrash += sizeBytes
        case .itemDeleted(let sizeBytes):
            current.bytesMovedToTrash += sizeBytes
            current.itemsCompleted += 1
        }
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

/// Drives `SafeCleanupCelebrationOverlay` through its cleaning and complete phases.
///
/// A live run starts in `.cleaning` when the user confirms deletion and flips to
/// `.complete` when the engine finishes — no navigation happens at completion.
/// Flows with their own progress choreography (safe cleanup, onboarding) create
/// an already-`.complete` session via `completed(...)`.
@MainActor
final class DeletionSession: ObservableObject, Identifiable {
    enum Phase {
        case cleaning
        case complete
    }

    let totalBytes: Int64
    let totalItems: Int
    /// `true` when the session was created in `.cleaning` to track a live engine run.
    let isLiveRun: Bool
    /// Wall-clock anchor when the user started the cleanup (tap/confirm).
    let startedAt: Date?
    /// True for a clean confirmed on the sheet without Clean Anyway (#567). Its
    /// Retry then asks again whether a build cache is in use, so a retry never
    /// moves what the clean itself would have left.
    var checksBuildCachesInUse = false
    /// The folder each VN project in this clean stood for when the user picked it,
    /// so a Retry moves that one or nothing (#591).
    var vnProjectsByPath: [String: TrashedCopy.Identity] = [:]
    /// Set for Delete extra copies. A Retry and Delete Now… can come long after
    /// the clean, so they look at the kept copy again too.
    var duplicateKeeperCheck: DuplicateKeeperCheck?

    @Published private(set) var phase: Phase
    @Published private(set) var bytesMovedToTrash: Int64 = 0
    @Published private(set) var itemsCompleted: Int = 0
    @Published private(set) var currentItemName: String?

    /// Final engine results — valid once `phase == .complete`. The displayed
    /// total is exactly `finalBytesMovedToTrash`; nothing is recomputed in the view.
    /// This is what was moved to the trash, never a claim about reclaimed space.
    private(set) var finalBytesMovedToTrash: Int64 = 0
    private(set) var elapsedSeconds: Double = 0
    private(set) var failedCount: Int = 0
    private(set) var movedToTrashCount: Int = 0
    /// Items that went outright rather than to the Trash: simulators, runtimes
    /// and cask apps Homebrew removed. Their bytes are inside
    /// `finalBytesMovedToTrash`, which is the one figure the screen shows; this
    /// count is what lets the screen say "deleted permanently" about them (#162).
    private(set) var removedPermanentlyCount: Int = 0
    @Published private(set) var failedItems: [CleanFailureItem] = []
    /// `true` when at least one item was moved to the Trash by the privileged helper
    /// but could not be fully handed back to the user, so emptying the Trash may ask
    /// for a password. Drives one honest line on the completion screen; `false` for
    /// every ordinary removal.
    @Published private(set) var trashOwnershipWarning = false

    /// Raises the Trash-ownership note. Safe to call more than once.
    func noteTrashOwnershipWarning() { trashOwnershipWarning = true }

    /// Why the completion screen asks for a restart after startup items were
    /// stopped or moved (#462), or nil.
    @Published private(set) var startupRestart: StartupItemCleanup.RestartReason?

    /// Keeps the stronger of the reasons given.
    func noteStartupRestart(_ reason: StartupItemCleanup.RestartReason) {
        startupRestart = max(startupRestart ?? reason, reason)
    }

    /// Plain lines the completion screen shows under the total: what Homebrew
    /// said when it could not remove a cask app and Purge trashed it instead
    /// (#254), and a simulator runtime download macOS kept (#165). Empty for
    /// every ordinary run.
    @Published private(set) var notes: [String] = []

    func addNote(_ note: String) { notes.append(note) }

    init(totalBytes: Int64, totalItems: Int, startedAt: Date = Date()) {
        self.totalBytes = totalBytes
        self.totalItems = totalItems
        self.isLiveRun = true
        self.startedAt = startedAt
        self.phase = .cleaning
    }

    private init(movedBytes: Int64, startedAt: Date?) {
        self.totalBytes = movedBytes
        self.totalItems = 0
        self.isLiveRun = false
        self.startedAt = startedAt
        self.phase = .complete
    }

    static func completed(
        bytesMovedToTrash: Int64,
        elapsedSeconds: Double,
        movedToTrashCount: Int,
        removedPermanentlyCount: Int = 0,
        failedItems: [CleanFailureItem],
        startedAt: Date? = nil
    ) -> DeletionSession {
        let session = DeletionSession(movedBytes: bytesMovedToTrash, startedAt: startedAt)
        session.finalBytesMovedToTrash = bytesMovedToTrash
        session.elapsedSeconds = elapsedSeconds
        session.movedToTrashCount = movedToTrashCount
        session.removedPermanentlyCount = removedPermanentlyCount
        session.failedItems = failedItems
        session.failedCount = failedItems.count
        return session
    }

    /// How often a live run's progress reaches the overlay.
    static let progressPollInterval: Duration = .milliseconds(120)

    /// Copies the engine's progress from `buffer` into this session until the run
    /// completes or the task is cancelled. Every clean that shows the overlay
    /// while it runs starts one (#185).
    func pollProgress(from buffer: DeletionProgressBuffer) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.progressPollInterval)
                guard let self, self.phase == .cleaning else { return }
                self.applyProgress(buffer.snapshot())
            }
        }
    }

    func applyProgress(_ snapshot: DeletionProgressBuffer.Snapshot) {
        guard phase == .cleaning else { return }
        if bytesMovedToTrash != snapshot.bytesMovedToTrash { bytesMovedToTrash = snapshot.bytesMovedToTrash }
        if itemsCompleted != snapshot.itemsCompleted { itemsCompleted = snapshot.itemsCompleted }
        if currentItemName != snapshot.currentItemName { currentItemName = snapshot.currentItemName }
    }

    func completeRun(
        bytesMovedToTrash finalBytes: Int64,
        elapsedSeconds engineElapsed: Double,
        failedItems: [CleanFailureItem],
        movedToTrashCount: Int,
        removedPermanentlyCount: Int = 0,
        bytesTrashedOnStartupDisk: Int64 = 0
    ) {
        guard phase == .cleaning else { return }
        finalBytesMovedToTrash = finalBytes
        self.bytesTrashedOnStartupDisk = bytesTrashedOnStartupDisk
        if let startedAt {
            elapsedSeconds = Date().timeIntervalSince(startedAt)
        } else {
            elapsedSeconds = engineElapsed
        }
        self.failedItems = failedItems
        self.failedCount = failedItems.count
        self.movedToTrashCount = movedToTrashCount
        self.removedPermanentlyCount = removedPermanentlyCount
        phase = .complete
    }

    /// The snapshots on the disk when the clean began, so all are older than it
    /// (#608). Nil until they are read, or when they couldn't be.
    @Published private(set) var snapshotsBefore: LocalSnapshots?
    private(set) var snapshotRead: Task<LocalSnapshots?, Never>?
    /// What this clean has in the startup disk's Trash, for the snapshot note.
    @Published private var bytesTrashedOnStartupDisk: Int64 = 0
    /// Something was deleted permanently and snapshots keep most of it.
    @Published private var gaveBackLess = false
    /// The check that runs after something was deleted permanently.
    var freedSpaceCheck: Task<Void, Never>?

    /// Read as the clean starts, so the note is there when the finished screen
    /// appears and nothing on it moves.
    func readSnapshots(with reader: SnapshotSpaceReader) {
        let read = Task { await reader.snapshots() }
        snapshotRead = read
        Task { [weak self] in
            let snapshots = await read.value
            self?.snapshotsBefore = snapshots
        }
    }

    /// For a session made after its clean (setup's), with what the clean read when
    /// it began. `snapshots` is that reading once it has landed, so the note is on
    /// the screen from the start.
    func adoptSnapshots(_ snapshots: LocalSnapshots?, read: Task<LocalSnapshots?, Never>?, trashedBytes: Int64) {
        bytesTrashedOnStartupDisk = trashedBytes
        snapshotRead = read
        snapshotsBefore = snapshots
        guard snapshots == nil, let read else { return }
        Task { [weak self] in
            let snapshots = await read.value
            self?.snapshotsBefore = snapshots
        }
    }

    /// What was picked for the startup disk's Trash. While the clean runs the note
    /// answers for this, so the hidden footer keeps room for the card only when it
    /// is going to show and the header doesn't move when the clean ends.
    var expectedTrashBytes: Int64 = 0

    var snapshotNote: SnapshotSpaceNote? {
        if gaveBackLess { return .gaveBackLess }
        return .whileInTrash(
            trashedBytes: phase == .complete ? bytesTrashedOnStartupDisk : expectedTrashBytes,
            snapshots: snapshotsBefore
        )
    }

    /// `leftTrash` is what the clean moved to the Trash and is no longer there. The
    /// note about the Trash stops counting it whatever the verdict is.
    func noteFreedSpace(_ verdict: FreedSpaceVerdict, leftTrash bytes: Int64) {
        bytesTrashedOnStartupDisk = max(0, bytesTrashedOnStartupDisk - bytes)
        switch verdict {
        case .heldBySnapshots: gaveBackLess = true
        case .notHeld, .unknown: break
        }
    }

    /// What this clean moved to the Trash and can still delete from there (#368).
    @Published private(set) var trashedCopies: [TrashedCopy] = []
    @Published private(set) var isDeletingTrashedCopies = false
    /// How far Delete Now is. It keeps its last value until the next one starts,
    /// so the bar is full while it leaves the screen.
    @Published private(set) var trashDeletionProgress = TrashDeletionProgress()
    /// Whether this Delete Now got as far as deleting an item.
    private var startedDeletingTrashedCopies = false
    /// The items that stayed in the Trash when the user asked to delete them,
    /// each with the reason, in the order they were found.
    @Published private(set) var keptInTrash: [KeptInTrash] = []
    var someTrashedCopiesStayed: Bool { !keptInTrash.isEmpty }
    /// Some items had left the Trash before the user asked to delete them.
    @Published private(set) var someTrashedCopiesWereGone = false
    /// Items found to have left the Trash whole, though this run put them there.
    @Published private(set) var goneFromTrashCount = 0
    /// Whether the finished screen may offer to delete for good. Only a clean the
    /// user started and confirmed sets it, and a retry on that screen keeps it.
    private(set) var offersPermanentDeletion = false
    /// The clean's entry in Cleanup History.
    private(set) var historyEntryID: UUID?

    /// The items the button would delete. A folder emptied entry by entry is one.
    var offeredItemCount: Int { Set(trashedCopies.map(\.itemPath)).count }
    var offeredBytes: Int64 { trashedCopies.reduce(0) { $0 + $1.sizeBytes } }

    func allowPermanentDeletion(historyEntryID: UUID?) {
        offersPermanentDeletion = true
        self.historyEntryID = historyEntryID
    }

    func offerTrashedCopies(_ copies: [TrashedCopy]) {
        guard offersPermanentDeletion else { return }
        trashedCopies += copies
    }

    /// Returns what to delete.
    func beginDeletingTrashedCopies() -> [TrashedCopy] {
        isDeletingTrashedCopies = true
        trashDeletionProgress = TrashDeletionProgress()
        startedDeletingTrashedCopies = false
        someTrashedCopiesWereGone = false
        return trashedCopies
    }

    /// Counts an item as deleted for good when none of it is left in the Trash.
    /// One that had only left the Trash some other way keeps counting as moved.
    /// An item that stayed is listed with its reason. It is offered again only
    /// when a second try can end differently, such as after its app quits: a
    /// changed or locked one would end the same way.
    func noteDeletedTrashedCopies(_ result: TrashedCopyRemover.Result) {
        let handled = Set((result.deleted + result.remaining + result.noLongerThere).map(\.itemPath))
        let left = handled.subtracting(result.remaining.map(\.itemPath))
        let deleted = left.intersection(result.deleted.map(\.itemPath))
        if !result.noLongerThere.isEmpty { someTrashedCopiesWereGone = true }

        // A row a second try can't change stays through later tries: only the
        // copies that can be tried again are in them, and they say nothing
        // about the part of the item that is stuck.
        let settled = keptInTrash.filter { handled.contains($0.itemPath) && !$0.reason.canRetry }
        var reasons = Dictionary(uniqueKeysWithValues: settled.map { ($0.itemPath, [$0.reason]) })
        for copy in result.remaining {
            reasons[copy.itemPath, default: []].append(result.reasons[copy.url] ?? .failed)
        }
        let kept = reasons
            .map { KeptInTrash(itemPath: $0.key, reason: KeptInTrash.merged($0.value)) }
            .sorted { $0.itemPath < $1.itemPath }
        // Offered again copy by copy: one that went back can be tried again
        // even when another copy of the same item is locked or stranded.
        let stillOffered = result.remaining.filter { result.reasons[$0.url]?.canRetry ?? false }
        trashedCopies.removeAll { handled.contains($0.itemPath) }
        trashedCopies += stillOffered
        keptInTrash.removeAll { handled.contains($0.itemPath) }
        keptInTrash += kept

        // An item with a part still in the Trash is not deleted permanently,
        // whatever a later try did with its other copies.
        let whole = deleted.subtracting(kept.map(\.itemPath))
        let deletedCount = min(whole.count, movedToTrashCount)
        movedToTrashCount -= deletedCount
        removedPermanentlyCount += deletedCount
        goneFromTrashCount += left.subtracting(deleted).count
    }

    /// The bar waits at the start until an item goes, so items that had to stay
    /// never move it on their own.
    func noteTrashDeletionProgress(itemPath: String?, fraction: Double) {
        if itemPath != nil { startedDeletingTrashedCopies = true }
        guard startedDeletingTrashedCopies else { return }
        trashDeletionProgress = TrashDeletionProgress(
            itemName: itemPath.map { URL(fileURLWithPath: $0).lastPathComponent },
            fraction: min(1, max(trashDeletionProgress.fraction, fraction)))
    }

    /// The bar fills, unless no delete started because every item had to stay.
    func endDeletingTrashedCopies() {
        if startedDeletingTrashedCopies { trashDeletionProgress.fraction = 1 }
        isDeletingTrashedCopies = false
    }

    /// Everything the run and its retries removed, to the Trash or outright.
    var removedCount: Int { movedToTrashCount + removedPermanentlyCount }

    /// What the run set out to remove: what went plus what is still listed. A
    /// retry moves a row from one side to the other, so the sum holds.
    var attemptedCount: Int { removedCount + failedItems.count }

    /// Which screen this run gets (#162). Only meaningful once `phase == .complete`.
    var outcome: CleanOutcome {
        CleanOutcome.resolve(removedCount: removedCount, failedItems: failedItems)
    }

    /// The line under the figure. Trash moves keep the wording that reminds the
    /// user nothing is reclaimed yet; items removed outright are gone, and the
    /// screen must say so (#136, #162). A mixed run names both by count.
    var removalWording: String {
        if removedPermanentlyCount == 0 {
            return String(localized: "moved to trash, not yet reclaimed")
        }
        if movedToTrashCount == 0 {
            return String(localized: "deleted permanently")
        }
        return String(localized: "\(movedToTrashCount) moved to trash, \(removedPermanentlyCount) deleted permanently")
    }

    func removeResolvedFailure(id: UUID, additionalMovedBytes: Int64) {
        failedItems.removeAll { $0.id == id }
        failedCount = failedItems.count
        finalBytesMovedToTrash += additionalMovedBytes
    }

    /// Counts items a retry moved to the Trash after the run finished, so a run that
    /// moved nothing at first still shows the "Empty your Trash" line once a retry
    /// does (#174). Items removed outright are not counted.
    func noteMovedToTrash(count: Int) {
        guard count > 0 else { return }
        movedToTrashCount += count
    }

    /// Counts a simulator, runtime or cask app a retry removed outright, so the
    /// outcome and the wording under the figure follow the retry (#162).
    func noteRemovedPermanently(count: Int) {
        guard count > 0 else { return }
        removedPermanentlyCount += count
    }

    /// Credits bytes from a partial retry while leaving its unresolved failure visible.
    func addRetriedMovedBytes(_ bytes: Int64) {
        guard bytes > 0 else { return }
        finalBytesMovedToTrash += bytes
    }

    /// Replaces one grouped failure with the exact items that remain after a partial
    /// uninstall. This keeps leftover failures visible after the app bundle moved.
    func replaceFailure(id: UUID, with replacements: [CleanFailureItem]) {
        guard let index = failedItems.firstIndex(where: { $0.id == id }) else { return }
        failedItems.remove(at: index)
        failedItems.insert(contentsOf: replacements, at: index)
        failedCount = failedItems.count
    }
}

/// Where Delete Now is (#368). No name while Purge checks the items, before the
/// next ones go.
struct TrashDeletionProgress: Equatable {
    var itemName: String?
    var fraction: Double = 0
}
