import Combine
import Foundation

/// What Remove did.
nonisolated enum SnapshotRemovalOutcome: Equatable, Sendable {
    /// Every snapshot it meant to remove went. `freedBytes` is nil unless the volume's
    /// free space settled above the noise floor, so no amount is claimed otherwise.
    case removed(count: Int, freedBytes: Int64?)
    case someLeft(removed: Int, left: Int)
    case noneRemoved
    /// The list couldn't be read afterwards, so Purge can't say what went.
    case unverified
    /// Time Machine was backing up, so nothing was removed: a backup reads from its
    /// snapshots while it runs.
    case backupRunning
    /// The list, or whether a backup was running, couldn't be read beforehand, so
    /// nothing was removed.
    case notChecked
    /// Some went, then whether a backup was running couldn't be read, so the rest
    /// were never tried. Not `someLeft`: nothing failed to go.
    case stoppedUnchecked(removed: Int)

    /// Judged by which of the targeted snapshots are still listed, not by `diskutil`'s
    /// exit status: only the list says what is still on the disk.
    /// `stoppedUnchecked` says the run ended early because the backup phase couldn't
    /// be read, so the ones still listed were never tried.
    static func judge(
        targeted: [LocalSnapshot],
        after: LocalSnapshots?,
        freedBytes: Int64?,
        stoppedUnchecked: Bool = false
    ) -> SnapshotRemovalOutcome {
        guard let after else { return .unverified }
        let remaining = Set(after.all.map(\.uuid))
        let left = targeted.filter { remaining.contains($0.uuid) }.count
        let removed = targeted.count - left
        if removed == 0 { return .noneRemoved }
        if left > 0 {
            return stoppedUnchecked ? .stoppedUnchecked(removed: removed) : .someLeft(removed: removed, left: left)
        }
        return .removed(count: removed, freedBytes: freedBytes)
    }
}

/// The local Time Machine snapshots the Overview shows, read again whenever the page
/// appears or Purge comes back to the front: macOS takes and drops them on its own.
/// Shared, so what Remove did is still there after visiting another tab.
@MainActor
final class LocalSnapshotStore: ObservableObject {
    static let shared = LocalSnapshotStore()

    /// Nil until the first reading lands, or when `diskutil` never answered.
    @Published private(set) var snapshots: LocalSnapshots?
    /// Whether a reading has been tried, so "checking" and "couldn't check" differ.
    @Published private(set) var hasTriedReading = false
    @Published private(set) var isRemoving = false
    /// The last removal and the snapshots listed after it, so the row stops showing it
    /// once the list changes.
    @Published private(set) var lastRemoval: (outcome: SnapshotRemovalOutcome, listed: [String])? {
        didSet { removalRecord += 1 }
    }
    /// Counts every change to `lastRemoval`, so code that waits can tell whether the
    /// record it looked at is still the one there.
    private var removalRecord = 0

    /// Every reading takes a number; only the latest one started may land, so a slow
    /// reading never replaces a newer one.
    private var latestPass = 0

    private let readSnapshots: @Sendable () async -> LocalSnapshots?
    private let backupIsRunning: @Sendable () async -> Bool?
    private let deleteTargets: @Sendable ([LocalSnapshot], LocalSnapshots) async -> Void
    private let readCapacity: @Sendable () -> VolumeCapacity?

    /// `diskutil`, `tmutil` and the startup volume by default; tests pass their own.
    init(
        read: @escaping @Sendable () async -> LocalSnapshots? = { await LocalSnapshotReader.read() },
        backupIsRunning: @escaping @Sendable () async -> Bool? = { await LocalSnapshotReader.backupIsRunning() },
        delete: @escaping @Sendable ([LocalSnapshot], LocalSnapshots) async -> Void = { await LocalSnapshotReader.delete($0, from: $1) },
        readCapacity: @escaping @Sendable () -> VolumeCapacity? = { VolumeCapacityReader.read() }
    ) {
        readSnapshots = read
        self.backupIsRunning = backupIsRunning
        deleteTargets = delete
        self.readCapacity = readCapacity
    }

    /// The last removal's outcome while the list is still the one it saw.
    var currentRemovalOutcome: SnapshotRemovalOutcome? {
        guard let lastRemoval, lastRemoval.listed == listedNow else { return nil }
        return lastRemoval.outcome
    }

    /// The snapshots listed now, by identifier: a new snapshot under an old name is
    /// a different list.
    private var listedNow: [String] { snapshots?.all.map(\.uuid) ?? [] }

    /// Reads the list again. A "backing up" message from an earlier Remove is dropped
    /// once the backup is over: the list often hasn't changed by then, and the
    /// message would go on describing a backup that has ended.
    func refresh() async {
        _ = await readLatest()
        guard lastRemoval?.outcome == .backupRunning else { return }
        // A retry can finish while the phase is being asked. Only the record this
        // refresh looked at is dropped, never a newer one.
        let inspected = removalRecord
        if await backupIsRunning() == false, removalRecord == inspected {
            lastRemoval = nil
        }
    }

    /// Reads the list and applies it if no newer reading started meanwhile. Returns the
    /// reading either way, for a caller that needs this exact one.
    private func readLatest() async -> LocalSnapshots? {
        latestPass += 1
        let pass = latestPass
        let reading = await readSnapshots()
        hasTriedReading = true
        // A failed reading keeps the last good one.
        if pass == latestPass, let reading {
            snapshots = reading
        }
        return reading
    }

    /// Deletes the snapshots the confirmation showed, each by its own identifier.
    /// Nothing goes while Time Machine is backing up, or when that can't be told. The
    /// list is read again first and anything it now says to keep is spared, so a
    /// snapshot that became the newest while the dialog was open, one that is now
    /// mounted, or one that has already gone, is left alone. The reader is handed the
    /// same fresh reading and checks each target against it again.
    func remove(_ planned: [LocalSnapshot]) async {
        guard !isRemoving, !planned.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }

        guard let backingUp = await backupIsRunning() else {
            lastRemoval = (.notChecked, listedNow)
            return
        }
        guard !backingUp else {
            lastRemoval = (.backupRunning, listedNow)
            return
        }
        guard let fresh = await readLatest() else {
            lastRemoval = (.notChecked, listedNow)
            return
        }
        let targeted = fresh.targets(of: planned)
        guard !targeted.isEmpty else {
            // Nothing to do, so nothing to report. An earlier "backing up" or
            // "couldn't check" message goes too: it would sit under a list with no
            // Remove button, about a try that is over.
            lastRemoval = nil
            return
        }

        let capacityBefore = readCapacity()
        // One at a time, asking about the backup before each: a delete can take a
        // while, and a backup that starts partway stops the rest.
        var asked = 0
        var backupStarted = false
        var phaseUnreadable = false
        for snapshot in targeted {
            guard let backingUp = await backupIsRunning() else {
                phaseUnreadable = true
                break
            }
            guard !backingUp else {
                backupStarted = true
                break
            }
            await deleteTargets([snapshot], fresh)
            asked += 1
        }
        let freed = asked > 0 ? await freedBytes(since: capacityBefore) : nil

        let reading = await readLatest()
        if backupStarted {
            // Whatever went before the backup started stays gone, and the list
            // shows it. The row says why the rest are still there.
            lastRemoval = (.backupRunning, listedNow)
            return
        }
        if phaseUnreadable, asked == 0 {
            lastRemoval = (.notChecked, listedNow)
            return
        }
        let outcome = SnapshotRemovalOutcome.judge(
            targeted: targeted, after: reading, freedBytes: freed, stoppedUnchecked: phaseUnreadable
        )
        lastRemoval = (outcome, listedNow)
    }

    /// APFS gives the space back over a few seconds after a snapshot goes, so the
    /// volume is read until two readings a second apart agree. The figure still covers
    /// everything else written meanwhile, so it is only claimed once it has settled and
    /// clears the noise floor; a figure still moving is not claimed at all.
    private func freedBytes(since before: VolumeCapacity?) async -> Int64? {
        let readCapacity = self.readCapacity
        return await VolumeCapacityReader.settledGain(since: before?.availableBytes) {
            readCapacity()?.availableBytes
        }
    }
}
