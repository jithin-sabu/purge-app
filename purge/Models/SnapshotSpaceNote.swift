import Foundation

/// What the finished screen says about Time Machine's local snapshots (#608). One
/// taken before a clean still holds the files the clean removed, so emptying the
/// Trash, or Delete Now, may not free their space until the snapshot goes.
///
/// Every note says "may": nothing reports how much a snapshot holds.
nonisolated enum SnapshotSpaceNote: Equatable, Sendable {
    /// Files went to the Trash while older snapshots were on the disk.
    case mayHoldTrashedFiles
    /// Files were deleted permanently, and the disk gave back less than half.
    case gaveBackLess

    /// A smaller clean says nothing: nobody looks for the space it freed.
    static let minimumBytes: Int64 = 1_000_000_000

    /// The note above the Trash line. `snapshots` is the list from when the clean
    /// began, so all of them are older than it. None is shown when Purge could
    /// remove none of them: the card would lead to a row with nothing to do.
    static func whileInTrash(trashedBytes: Int64, snapshots: LocalSnapshots?) -> SnapshotSpaceNote? {
        guard trashedBytes >= minimumBytes, let snapshots, !snapshots.removable.isEmpty else { return nil }
        return .mayHoldTrashedFiles
    }

    var title: String {
        switch self {
        case .mayHoldTrashedFiles: String(localized: "This space may not come back right away")
        case .gaveBackLess: String(localized: "The disk gave back less than was deleted")
        }
    }

    var detail: String {
        switch self {
        case .mayHoldTrashedFiles: String(localized: "Time Machine snapshots may still hold it")
        case .gaveBackLess: String(localized: "Time Machine snapshots may hold the rest")
        }
    }
}

/// What the disk did after files were deleted permanently.
nonisolated enum FreedSpaceVerdict: Equatable, Sendable {
    /// At least half of it came back.
    case gaveBack
    /// Less than half came back, and a snapshot from before the delete is still there.
    case heldBySnapshots
    /// Too little to judge, no snapshots, or no reading that settled.
    case unknown
}

extension DeletionReport {
    /// What went to the startup disk's Trash. A file on another drive goes to that
    /// drive's own Trash, and Purge reads only the startup disk's snapshots.
    var bytesTrashedOnStartupDisk: Int64 {
        deletedItems.reduce(Int64(0)) {
            $1.movedToTrash && !$1.path.hasPrefix("/Volumes/") ? $0 + $1.sizeBytes : $0
        }
    }
}
