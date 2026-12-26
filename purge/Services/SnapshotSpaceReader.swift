import Darwin
import Foundation

/// Finds out whether local snapshots keep the space of what a clean removed (#608).
/// It only reads: the list of snapshots and the disk's free space. Removing
/// snapshots stays with the Overview's row.
nonisolated struct SnapshotSpaceReader: Sendable {
    /// Nil when the list couldn't be read, or says nothing about the user's files.
    var snapshots: @Sendable () async -> LocalSnapshots?
    /// Free space on the disk that holds the user's Trash.
    var availableBytes: @Sendable () -> Int64?
    /// The wait between two readings that must agree.
    var settleInterval: Duration = .seconds(1)
    /// The wait before a low figure is measured again.
    var recheckDelay: Duration = .seconds(3)

    static let live = SnapshotSpaceReader(
        snapshots: {
            guard homeIsOnStartupDisk() else { return nil }
            return await LocalSnapshotReader.read()
        },
        availableBytes: { VolumeCapacityReader.read()?.availableBytes }
    )

    /// Reads nothing. The unit-test host uses it, so no test runs `diskutil` (#206).
    static let idle = SnapshotSpaceReader(snapshots: { nil }, availableBytes: { nil })

    /// How many times a low figure is measured before snapshots are named. APFS can
    /// take seconds to give space back, and a figure read too early is low as well.
    private static let measurements = 3

    /// The disk just before something is deleted permanently.
    struct Before: Sendable {
        let availableBytes: Int64?
        /// Read beside the delete, so a slow `diskutil` never holds it up.
        let snapshots: Task<LocalSnapshots?, Never>
    }

    @concurrent func readBefore() async -> Before {
        let available = availableBytes()
        return Before(availableBytes: available, snapshots: Task { await snapshots() })
    }

    /// Compares what the disk gave back with what was deleted. Snapshots are named
    /// only when most of it is missing after several readings and one from before the
    /// delete is still on the disk.
    @concurrent func verdict(deletedBytes: Int64, since before: Before) async -> FreedSpaceVerdict {
        guard deletedBytes >= SnapshotSpaceNote.minimumBytes,
              let older = await before.snapshots.value, !older.all.isEmpty else { return .unknown }
        for measurement in 0..<Self.measurements {
            if measurement > 0 { try? await Task.sleep(for: recheckDelay) }
            switch await VolumeCapacityReader.settle(
                since: before.availableBytes, interval: settleInterval, read: availableBytes
            ) {
            case .gained(let bytes) where bytes >= deletedBytes / 2: return .gaveBack
            case .gained, .belowNoiseFloor: continue
            case .unknown: return .unknown
            }
        }
        guard let now = await snapshots() else { return .unknown }
        let listed = Set(now.all.map(\.uuid))
        return older.all.contains { listed.contains($0.uuid) } ? .heldBySnapshots : .unknown
    }

    /// Whether the home folder, and so the user's Trash, is on the disk whose
    /// snapshots `LocalSnapshotReader` lists.
    private static func homeIsOnStartupDisk() -> Bool {
        var home = stat()
        var startup = stat()
        return stat(FileManager.default.homeDirectoryForCurrentUser.path, &home) == 0
            && stat(LocalSnapshotReader.startupDataVolume, &startup) == 0
            && home.st_dev == startup.st_dev
    }
}
