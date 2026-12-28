import Foundation
import os

/// The last check before Delete extra copies moves a file, and before Delete Now…
/// deletes one it moved: the copy that is kept is still there, and still the file
/// whose contents were compared.
///
/// The comparison can be days old by then. Without this, deleting or editing the
/// kept copy in Finder and then running the review sent the last good copy to
/// the Trash.
nonisolated struct DuplicateKeeperCheck: Sendable {
    /// The skipped item's reason, and its key in `Localizable.strings`.
    static let reasonKey = "One of these copies is missing or has changed since the scan, so Purge left this one alone. Scan again to compare them."

    private struct Pair: Sendable {
        let keeper: String
        let keeperStamp: DuplicateFileStamp
        let copyStamp: DuplicateFileStamp
        /// Of the contents both files had.
        let digest: String
    }

    /// By the standardized path of each copy that is to go.
    private let pairs: [String: Pair]
    private let digest: @Sendable (URL) -> String?
    private let keepsChangeTime: @Sendable (String) -> Bool
    /// What each file read again turned out to be, by path, with the stamp it
    /// had. Every copy in a set shares one kept file, which can be 20 GB.
    private let answers = OSAllocatedUnfairLock(initialState: [String: (stamp: DuplicateFileStamp, holds: Bool)]())

    /// Tests hand in their own `digest` and `keepsChangeTime`.
    init(
        sets: [DuplicateCopySet], keeperByGroupID: [String: String],
        digest: @escaping @Sendable (URL) -> String? = { DuplicateFileDetector.contentDigest(of: $0) },
        keepsChangeTime: @escaping @Sendable (String) -> Bool = { Self.driveKeepsChangeTime($0) }
    ) {
        self.digest = digest
        self.keepsChangeTime = keepsChangeTime
        var pairs: [String: Pair] = [:]
        for set in sets {
            let keeper = keeperByGroupID[set.id] ?? set.suggestedKeeperID
            for copy in set.copies where copy.id != keeper {
                guard let keeperStamp = set.stamps[keeper], let copyStamp = set.stamps[copy.id] else { continue }
                pairs[copy.id] = Pair(keeper: keeper, keeperStamp: keeperStamp, copyStamp: copyStamp, digest: set.id)
            }
        }
        self.pairs = pairs
    }

    /// Whether the copy at `url` may go. False when either file changed, when the
    /// kept one is gone, only in iCloud or on a drive that is unplugged, when both
    /// paths have come to name one file, or when nothing is known about the pair.
    /// Blocking: it can read a whole file.
    func mayTrash(_ url: URL) -> Bool {
        let copy = url.standardizedFileURL.path
        // The kept file last. Each check can read a whole file, so both are
        // looked at once more after. On exFAT and FAT that last look misses an
        // edit to the copy which puts the date back while the kept file is read.
        guard let pair = pairs[copy],
              let copyNow = stampIfItHolds(copy, pair.copyStamp, digest: pair.digest),
              let keeperNow = stampIfItHolds(pair.keeper, pair.keeperStamp, digest: pair.digest) else { return false }
        return DuplicateFileStamp(path: copy) == copyNow
            && DuplicateFileStamp(path: pair.keeper) == keeperNow
            && Self.areTwoFiles(pair.keeper, copy)
    }

    /// The same about the kept file alone, for a copy already in the Trash.
    /// Blocking, as `mayTrash`.
    func mayDelete(_ trashed: TrashedCopy) -> Bool {
        guard let pair = pairs[URL(fileURLWithPath: trashed.itemPath).standardizedFileURL.path],
              let keeperNow = stampIfItHolds(pair.keeper, pair.keeperStamp, digest: pair.digest) else { return false }
        return DuplicateFileStamp(path: pair.keeper) == keeperNow
            && Self.areTwoFiles(pair.keeper, trashed.url.path)
    }

    /// The file's stamp now, when it still holds what was compared. When only
    /// the change time moved, it may be a Finder tag, or an edit that put the
    /// date back. Reading the file again tells the two apart. The answer stands
    /// while the stamp does. On a drive that keeps no change time such an edit
    /// leaves no trace, so there the file is read every time.
    private func stampIfItHolds(_ path: String, _ stamp: DuplicateFileStamp, digest expected: String) -> DuplicateFileStamp? {
        guard let now = DuplicateFileStamp(path: path), now.hasSameSizeAndDate(as: stamp) else { return nil }
        let showsEveryWrite = keepsChangeTime(path)
        if showsEveryWrite {
            if now == stamp { return now }
            if let answer = answers.withLock({ $0[path] }), answer.stamp == now { return answer.holds ? now : nil }
        }
        // A read that failed says nothing about the file, so it isn't kept.
        guard let read = digest(URL(fileURLWithPath: path)), DuplicateFileStamp(path: path) == now else { return nil }
        let holds = read == expected
        if showsEveryWrite { answers.withLock { $0[path] = (now, holds) } }
        return holds ? now : nil
    }

    /// False on exFAT and FAT, where macOS gives the modified time as the change
    /// time, and when the drive can't be asked.
    static func driveKeepsChangeTime(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        let type = withUnsafeBytes(of: info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return !["exfat", "msdos"].contains(type)
    }

    private static func areTwoFiles(_ one: String, _ other: String) -> Bool {
        guard let one = FileIdentity(path: one), let other = FileIdentity(path: other) else { return false }
        return one != other
    }
}
