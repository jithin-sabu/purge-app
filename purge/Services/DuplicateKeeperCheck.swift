import Foundation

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

    init(sets: [DuplicateCopySet], keeperByGroupID: [String: String]) {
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
        guard let pair = pairs[copy] else { return false }
        return Self.stillHolds(pair.keeper, pair.keeperStamp, digest: pair.digest)
            && Self.stillHolds(copy, pair.copyStamp, digest: pair.digest)
            && Self.areTwoFiles(pair.keeper, copy)
    }

    /// The same about the kept file alone, for a copy already in the Trash.
    /// Blocking, as `mayTrash`.
    func mayDelete(_ trashed: TrashedCopy) -> Bool {
        guard let pair = pairs[URL(fileURLWithPath: trashed.itemPath).standardizedFileURL.path] else { return false }
        return Self.stillHolds(pair.keeper, pair.keeperStamp, digest: pair.digest)
            && Self.areTwoFiles(pair.keeper, trashed.url.path)
    }

    /// When only the change time moved, it may be a Finder tag, or an edit that
    /// put the date back. Reading the file again tells the two apart.
    private static func stillHolds(_ path: String, _ stamp: DuplicateFileStamp, digest: String) -> Bool {
        guard let now = DuplicateFileStamp(path: path), now.hasSameSizeAndDate(as: stamp) else { return false }
        return now == stamp || DuplicateFileDetector.contentDigest(of: URL(fileURLWithPath: path)) == digest
    }

    private static func areTwoFiles(_ one: String, _ other: String) -> Bool {
        guard let one = FileIdentity(path: one), let other = FileIdentity(path: other) else { return false }
        return one != other
    }
}
