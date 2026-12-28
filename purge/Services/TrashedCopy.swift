import Darwin
import Foundation

/// Settings' switch for the finished screen's offer to delete a clean's items
/// from the Trash (#368). Missing means off. With it off nothing is offered,
/// and nothing offered before is deleted.
nonisolated enum PermanentDeletionOffer {
    static let userDefaultsKey = "cleanup.offerPermanentDeletion"

    static func isEnabled(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.bool(forKey: userDefaultsKey)
    }
}

/// One file or folder a clean moved to the Trash: where it landed, and what it
/// was then, so it can be told from anything else in the Trash later (#368).
nonisolated struct TrashedCopy: Equatable, Sendable {
    /// What `lstat` says about a file that stays the same while it exists.
    struct Identity: Hashable, Sendable {
        let device: Int32
        let inode: UInt64
        let created: Timestamp

        init?(at url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            self.init(info)
        }

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            created = Timestamp(info.st_birthtimespec)
        }
    }

    struct Timestamp: Comparable, Hashable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ time: timespec) {
            seconds = time.tv_sec
            nanoseconds = time.tv_nsec
        }

        static func < (a: Timestamp, b: Timestamp) -> Bool {
            (a.seconds, a.nanoseconds) < (b.seconds, b.nanoseconds)
        }
    }

    /// Where it is in the Trash. It changes only when a copy that couldn't be
    /// deleted goes back under another name, because its own was taken.
    private(set) var url: URL
    let identity: Identity
    /// The cleaned item this came from. A folder emptied entry by entry has one
    /// copy per entry.
    let itemPath: String
    let sizeBytes: Int64
    /// True when a retry on the finished screen moved it, not the clean itself.
    var movedByRetry = false

    /// How much of the progress bar this copy is. An empty one still counts.
    var progressWeight: Int64 { max(sizeBytes, 1) }

    /// Nil when the copy can't be read, or isn't the file that `source` was read
    /// from before the move. It then stays in the Trash and is never offered.
    init?(at url: URL, source: Identity?, itemPath: String, sizeBytes: Int64) {
        var info = stat()
        guard let source, lstat(url.path, &info) == 0, Identity(info) == source else { return nil }
        self.url = url
        identity = source
        self.itemPath = itemPath
        self.sizeBytes = sizeBytes
    }

    /// The same copy at another place in the Trash.
    func moved(to url: URL) -> TrashedCopy {
        var copy = self
        copy.url = url
        return copy
    }
}

/// A cleaned item that stayed in the Trash when the user asked to delete it,
/// and why (#368).
nonisolated struct KeptInTrash: Identifiable, Equatable, Sendable {
    let itemPath: String
    let reason: TrashedCopyRemover.KeptReason

    var id: String { itemPath }
    var displayName: String { URL(fileURLWithPath: itemPath).lastPathComponent }

    /// One reason for an item with several copies. A stranded copy comes
    /// first, because its row is the only place that names the folder it is in.
    /// Then a locked one, which a retry can't change either.
    static func merged(_ reasons: [TrashedCopyRemover.KeptReason]) -> TrashedCopyRemover.KeptReason {
        func rank(_ reason: TrashedCopyRemover.KeptReason) -> Int {
            switch reason {
            case .stranded: 0
            case .locked, .keptCopyChanged: 1
            case .failed: 2
            }
        }
        return reasons.min { rank($0) < rank($1) } ?? .failed
    }
}

/// Deletes what one clean moved to the Trash, and nothing else there (#368).
/// It never lists or empties the Trash.
nonisolated struct TrashedCopyRemover: Sendable {
    /// The user's own Trash on the startup disk. iCloud Drive's Trash is left
    /// out, because deleting there removes the file from every device, and so
    /// are other drives' ones.
    let trashFolder: URL
    /// Deletes one copy for good, and calls back for each file and folder in it
    /// as it goes. Tests hand in one that fails.
    private let delete: @Sendable (URL, @escaping () -> Void) throws -> Void
    /// The least time between two reports from inside one copy.
    private let progressInterval: Duration

    static func userTrash() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    init(
        trashFolder: URL = TrashedCopyRemover.userTrash(),
        progressInterval: Duration = .milliseconds(100),
        delete: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.trashFolder = trashFolder
        self.progressInterval = progressInterval
        self.delete = { url, onEntry in
            if let delete { return try delete(url) }
            let counter = RemovalCounter(onEntry: onEntry)
            let manager = FileManager()
            manager.delegate = counter
            try withExtendedLifetime(counter) { try manager.removeItem(at: url) }
        }
    }

    /// `FileManager` asks its delegate about each file and folder right before it
    /// removes it. This one always says yes, and counts.
    private final class RemovalCounter: NSObject, FileManagerDelegate {
        private let onEntry: () -> Void

        init(onEntry: @escaping () -> Void) {
            self.onEntry = onEntry
        }

        func fileManager(_ fileManager: FileManager, shouldRemoveItemAtPath path: String) -> Bool {
            onEntry()
            return true
        }
    }

    /// How far a `remove` is: the copy it is deleting, and how much of the
    /// copies' `progressWeight` is behind it.
    struct Progress: Equatable, Sendable {
        /// Nil while the copies are checked, before the first one goes.
        let itemPath: String?
        let settledWeight: Int64
    }

    /// The copies that can be offered. An item counts only when every copy of it
    /// qualifies, so the screen never says an item went while part of it stayed.
    /// Empty when the Trash can't be read, such as without Full Disk Access.
    @concurrent func offered(_ copies: [TrashedCopy]) async -> [TrashedCopy] {
        guard !copies.isEmpty, let trash = openTrash() else { return [] }
        defer { close(trash) }
        let refused = Set(copies.filter {
            !isDirectlyInTrash($0.url) || TrashedCopy.Identity(at: $0.url) != $0.identity
        }.map(\.itemPath))
        return copies.filter { !refused.contains($0.itemPath) }
    }

    /// Deletes every copy the clean moved, as Empty Trash would: one an app
    /// still has open goes, and so does one written to since the clean. The user
    /// asked for these items to be deleted and confirmed it, so what is checked
    /// is only that each copy is the file the clean moved, and that it can go
    /// whole.
    ///
    /// A copy with a part that is locked or not the user's to delete is found
    /// before anything moves, and never leaves its place: deleting it would stop
    /// halfway. Each other copy first moves to a new folder in the Trash that
    /// only this run knows. What arrived there is checked, so a file that took
    /// the copy's name at the last moment goes back instead of being deleted.
    ///
    /// `onProgress` hears when the check starts, about each copy as its delete starts and, inside a large
    /// folder, about ten times a second, measured by how many of its files went.
    ///
    /// `mayDelete` is asked about each copy right before it moves out of its
    /// place, and a no leaves it in the Trash. Delete extra copies uses it to
    /// look at the file it kept once more, since nothing deleted here comes back.
    @concurrent func remove(
        _ copies: [TrashedCopy],
        mayDelete: (@Sendable (TrashedCopy) -> Bool)? = nil,
        onProgress: (@Sendable (Progress) -> Void)? = nil
    ) async -> Result {
        var result = Result()
        guard !copies.isEmpty else { return result }
        guard let trash = openTrash() else {
            result.keep(copies, .failed)
            return result
        }
        defer { close(trash) }
        onProgress?(Progress(itemPath: nil, settledWeight: 0))

        var movable: [(copy: TrashedCopy, entries: Int)] = []
        for copy in copies {
            guard isDirectlyInTrash(copy.url), TrashedCopy.Identity(at: copy.url) == copy.identity else {
                result.noLongerThere.append(copy)
                continue
            }
            switch inspect(copy) {
            case .refused(let reason): result.keep([copy], reason)
            case .deletable(let entries): movable.append((copy, entries))
            }
        }
        guard !movable.isEmpty else { return result }

        let stagingName = "Purge \(UUID().uuidString)"
        guard mkdirat(trash, stagingName, 0o700) == 0 else {
            result.keep(movable.map(\.copy), .failed)
            return result
        }
        defer { unlinkat(trash, stagingName, AT_REMOVEDIR) }
        let staging = openat(trash, stagingName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else {
            result.keep(movable.map(\.copy), .failed)
            return result
        }
        defer { close(staging) }
        let stagingURL = trashFolder.appendingPathComponent(stagingName, isDirectory: true)

        var settled = copies.reduce(Int64(0)) { $0 + $1.progressWeight }
            - movable.reduce(Int64(0)) { $0 + $1.copy.progressWeight }
        for (copy, entries) in movable {
            defer { settled += copy.progressWeight }
            guard mayDelete?(copy) ?? true else {
                result.keep([copy], .keptCopyChanged)
                continue
            }
            let name = copy.url.lastPathComponent
            guard renameatx_np(trash, name, staging, name, UInt32(RENAME_EXCL)) == 0 else {
                if errno == ENOENT {
                    result.noLongerThere.append(copy)
                } else {
                    result.keep([copy], .failed)
                }
                continue
            }
            let stagedCopy = stagingURL.appendingPathComponent(name)
            guard TrashedCopy.Identity(at: stagedCopy) == copy.identity else {
                // Something else took the name at the last moment. It goes
                // back untouched. If it can't, the row says where it is.
                if putBack(name, from: staging, to: trash) != nil {
                    result.noLongerThere.append(copy)
                } else {
                    result.keep([copy.moved(to: stagedCopy)], .stranded(folder: stagingName))
                }
                continue
            }
            onProgress?(Progress(itemPath: copy.itemPath, settledWeight: settled))
            let before = settled
            var removed = 0
            var reported = ContinuousClock.now
            let onEntry = {
                removed += 1
                guard let onProgress, ContinuousClock.now - reported >= progressInterval else { return }
                reported = .now
                let share = min(1, Double(removed) / Double(entries))
                onProgress(Progress(
                    itemPath: copy.itemPath,
                    settledWeight: before + Int64(Double(copy.progressWeight) * share)))
            }
            if (try? delete(stagedCopy, onEntry)) != nil {
                result.deleted.append(copy)
            } else {
                // Kept under the name it went back to, so a second try finds
                // this copy and not whatever took its old name.
                // One that couldn't go back is recorded where it is, in this
                // run's folder, with a reason of its own that is not retried.
                if let landed = putBack(name, from: staging, to: trash) {
                    result.keep([copy.moved(to: trashFolder.appendingPathComponent(landed))], .failed)
                } else {
                    result.keep([copy.moved(to: stagedCopy)], .stranded(folder: stagingName))
                }
            }
        }
        return result
    }

    /// Why a copy stayed in the Trash, for the finished screen to say.
    enum KeptReason: Equatable, Sendable {
        /// Locked, not the user's to delete, unreadable, or on another disk.
        case locked
        /// The delete itself failed, or the Trash refused the move.
        case failed
        /// The delete failed and the copy couldn't go back to its place. It is
        /// in this run's folder inside the Trash, which has this name.
        case stranded(folder: String)
        /// An extra copy whose kept file is gone or has changed, so this may be
        /// the last good one.
        case keptCopyChanged

        /// Trying later can change a failure. A locked copy would end the same way.
        var canRetry: Bool {
            switch self {
            case .failed: true
            // A second try looks only directly in the Trash, so it would not
            // find a stranded copy.
            case .locked, .stranded, .keptCopyChanged: false
            }
        }
    }

    struct Result: Equatable, Sendable {
        var deleted: [TrashedCopy] = []
        /// Still in the Trash. A folder that couldn't be deleted whole is here too.
        var remaining: [TrashedCopy] = []
        /// Put back or deleted by someone else since the clean.
        var noLongerThere: [TrashedCopy] = []
        /// Why each of `remaining` stayed, by where it is in the Trash.
        var reasons: [URL: KeptReason] = [:]

        fileprivate mutating func keep(_ copies: [TrashedCopy], _ reason: KeptReason) {
            remaining += copies
            for copy in copies { reasons[copy.url] = reason }
        }
    }

    /// Returns a staged file to the Trash, under another name when its own was
    /// taken meanwhile. Nothing there is ever replaced.
    /// Returns the name it went back under, or nil when it couldn't go back.
    /// It then stays in this run's folder inside the Trash, which is left in
    /// place for it, so it is still in the Trash and nothing is lost.
    private func putBack(_ name: String, from staging: Int32, to trash: Int32) -> String? {
        if renameatx_np(staging, name, trash, name, UInt32(RENAME_EXCL)) == 0 { return name }
        for _ in 0..<3 {
            let other = Self.fallbackName(for: name)
            if renameatx_np(staging, name, trash, other, UInt32(RENAME_EXCL)) == 0 { return other }
        }
        return nil
    }

    /// Another name for a copy whose own was taken: eight random characters
    /// and a space before it. A name too long to take that prefix loses its
    /// start, so its extension stays and the whole still fits in 255 bytes.
    static func fallbackName(for name: String) -> String {
        let prefix = "\(UUID().uuidString.prefix(8)) "
        var kept = Substring(name)
        while prefix.utf8.count + kept.utf8.count > Int(NAME_MAX), !kept.isEmpty {
            kept = kept.dropFirst()
        }
        return prefix + kept
    }

    /// Needs to list the folder, which macOS refuses without Full Disk Access
    /// even where it lets `lstat` through. Deleting would fail there too.
    private func openTrash() -> Int32? {
        let descriptor = open(trashFolder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return descriptor >= 0 ? descriptor : nil
    }

    private func isDirectlyInTrash(_ url: URL) -> Bool {
        let components = url.pathComponents
        return !components.contains("..") && !components.contains(".")
            && url.deletingLastPathComponent().path == trashFolder.path
    }

    /// `_DELETE_OK` from `<sys/unistd.h>`, which Swift does not import. It asks
    /// about access lists too, which the permission bits leave out.
    private static let mayDelete: Int32 = 1 << 12

    private enum Inspection {
        case refused(KeptReason)
        /// All of it can go: the copy itself and everything in it, counted.
        case deletable(entries: Int)
    }

    /// Whether all of the copy can go. `.locked` when another disk is mounted
    /// inside it, a part is locked or not the user's to delete, or a folder
    /// inside can't be read: deleting would stop halfway. What was written or
    /// added since the clean is not looked at.
    private func inspect(_ copy: TrashedCopy) -> Inspection {
        guard let path = strdup(copy.url.path) else { return .refused(.failed) }
        defer { free(path) }
        var roots: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return .refused(.failed) }
        defer { fts_close(stream) }
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_NOUNLINK)
        var entries = 0
        errno = 0
        while let entry = fts_read(stream) {
            let kind = Int32(entry.pointee.fts_info)
            if kind == FTS_DP { continue }
            guard kind != FTS_DNR, kind != FTS_ERR, kind != FTS_NS, let info = entry.pointee.fts_statp?.pointee,
                  info.st_dev == copy.identity.device, info.st_flags & locked == 0,
                  faccessat(AT_FDCWD, entry.pointee.fts_accpath, Self.mayDelete, AT_SYMLINK_NOFOLLOW) == 0
            else { return .refused(.locked) }
            if kind == FTS_D, access(entry.pointee.fts_accpath, W_OK | X_OK) != 0 { return .refused(.locked) }
            entries += 1
            errno = 0
        }
        return errno == 0 ? .deletable(entries: max(entries, 1)) : .refused(.locked)
    }
}
