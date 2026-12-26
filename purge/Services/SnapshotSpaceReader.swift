import Darwin
import Foundation
import os

/// Finds out whether local snapshots keep the space of what a clean removed (#608).
/// It only reads: the list of snapshots, and what APFS says about the files.
/// Removing snapshots stays with the Overview's row.
///
/// It asks about the files and not about the disk's free space. Everything else on
/// the Mac moves that figure too: in a test with a snapshot that held a whole
/// deleted file, it rose anyway and hid the shortfall.
nonisolated struct SnapshotSpaceReader: Sendable {
    /// Nil when the list couldn't be read, or says nothing about the user's files.
    var snapshots: @Sendable () async -> LocalSnapshots?
    /// How much of each item a snapshot keeps when the item is deleted, by path.
    /// `sizes` is what each item counts for. It can only be asked before the delete.
    var heldBytes: @Sendable (_ sizes: [String: Int64]) -> [String: Int64] = { SnapshotHeldBytes.read($0) }
    /// The wait before the card changes, so the finished screen has played what
    /// Delete Now changes on it.
    var delay: Duration = .seconds(2)
    /// How long a delete waits for the list. It takes about 0.05 s; `diskutil` may
    /// take 10 before it gives up, and no delete waits for that.
    var listLimit: Duration = .seconds(1)

    static let live = SnapshotSpaceReader(snapshots: {
        guard homeIsOnStartupDisk() else { return nil }
        return await LocalSnapshotReader.read()
    })

    /// Reads nothing. The unit-test host uses it, so no test runs `diskutil` (#206).
    static let idle = SnapshotSpaceReader(snapshots: { nil })

    /// Something deleted permanently.
    struct Deletion: Equatable, Sendable {
        var bytes: Int64 = 0
        /// The part of `bytes` that snapshots held when it was deleted.
        var heldBytes: Int64 = 0
        /// Snapshots from before the delete.
        var snapshots = LocalSnapshots(all: [])
    }

    /// The list as it is right before a delete. Nil when it takes too long.
    func snapshotsBeforeDelete() async -> LocalSnapshots? {
        await list(from: Task { await snapshots() })
    }

    /// What `read` finds, or nil when it takes longer than a delete waits.
    func list(from read: Task<LocalSnapshots?, Never>) async -> LocalSnapshots? {
        await withCheckedContinuation { continuation in
            let answered = OSAllocatedUnfairLock(initialState: false)
            @Sendable func answer(_ snapshots: LocalSnapshots?) {
                let isFirst = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if isFirst { continuation.resume(returning: snapshots) }
            }
            Task { answer(await read.value) }
            Task {
                try? await Task.sleep(for: listLimit)
                answer(nil)
            }
        }
    }

    @concurrent func readHeldBytes(of sizes: [String: Int64]) async -> [String: Int64] {
        heldBytes(sizes)
    }

    /// Snapshots are named only when they held at least half of what was deleted and
    /// all of them are still on the disk. APFS doesn't say which one holds a file, so
    /// once one has gone, the ones left prove nothing. Space can stay away for other reasons, such
    /// as a clone or a second name elsewhere, and those are never put on them.
    @concurrent func verdict(on deletion: Deletion) async -> FreedSpaceVerdict {
        guard deletion.bytes >= SnapshotSpaceNote.minimumBytes, !deletion.snapshots.all.isEmpty else { return .unknown }
        guard deletion.heldBytes >= deletion.bytes / 2 else { return .notHeld }
        guard let now = await snapshots() else { return .unknown }
        let listed = Set(now.all.map(\.uuid))
        let left = deletion.snapshots.all.filter { listed.contains($0.uuid) }.count
        if left == deletion.snapshots.count { return .heldBySnapshots }
        return left == 0 ? .notHeld : .unknown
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

/// Asks APFS how much of a file only a snapshot keeps (#608).
///
/// `ATTR_CMNEXT_PRIVATESIZE` is what deleting the file would free at once: the
/// bytes "not trapped inside a clone or snapshot". So a file that has no clone and
/// no second name, and still would free less than it takes up, is in a snapshot.
/// Checked on macOS 27.0: a 200 MB file read 200 MB, then 0 once a snapshot was
/// taken, then 200 MB again after the snapshot went.
nonisolated enum SnapshotHeldBytes {
    /// One file takes about 25 µs, so 100,000 take a few seconds. The rest is left
    /// out then, which can only keep the note away.
    static let timeLimit: Duration = .seconds(2)

    static func read(_ sizes: [String: Int64], timeLimit: Duration = timeLimit) -> [String: Int64] {
        let deadline = ContinuousClock.now + timeLimit
        // The largest first: they decide the answer if the time runs out.
        return sizes.sorted { $0.value > $1.value }.reduce(into: [:]) { held, item in
            held[item.key] = heldBytes(under: item.key, enough: item.value, deadline: deadline)
        }
    }

    /// Stops once `enough` is found. Never follows a link or leaves the volume.
    private static func heldBytes(under root: String, enough: Int64, deadline: ContinuousClock.Instant) -> Int64 {
        guard let path = strdup(root) else { return 0 }
        defer { free(path) }
        var roots: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(stream) }
        var held: Int64 = 0
        while held < enough, ContinuousClock.now < deadline, let entry = fts_read(stream) {
            guard Int32(entry.pointee.fts_info) == FTS_F, let info = entry.pointee.fts_statp?.pointee,
                  info.st_nlink == 1, info.st_blocks > 0, let file = entry.pointee.fts_accpath else { continue }
            held += heldBytes(ofFileAt: file, allocated: Int64(info.st_blocks) * 512)
        }
        return min(held, enough)
    }

    /// 0 when the file may share blocks with a clone, since APFS then doesn't say
    /// which of the two keeps them, and when the volume reports neither.
    private static func heldBytes(ofFileAt path: UnsafePointer<CChar>, allocated: Int64) -> Int64 {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        let wanted = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        list.forkattr = wanted
        var buffer = [UInt8](repeating: 0, count: 64)
        let options = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        guard buffer.withUnsafeMutableBytes({ getattrlist(path, &list, $0.baseAddress!, $0.count, options) }) == 0
        else { return 0 }
        // Length, returned set, then the size and the flags.
        return buffer.withUnsafeBytes { raw in
            let returned = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & wanted == wanted else { return 0 }
            let field = 4 + MemoryLayout<attribute_set_t>.size
            let freed = raw.loadUnaligned(fromByteOffset: field, as: Int64.self)
            let flags = raw.loadUnaligned(fromByteOffset: field + 8, as: UInt64.self)
            guard flags & UInt64(EF_MAY_SHARE_BLOCKS) == 0 else { return 0 }
            return max(0, allocated - freed)
        }
    }
}
