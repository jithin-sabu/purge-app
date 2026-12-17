import Darwin
import Foundation

/// One file or folder a clean moved to the Trash: where it landed, and what it
/// was then, so it can be told from anything else in the Trash later (#368).
nonisolated struct TrashedCopy: Equatable, Sendable {
    /// What `lstat` says about a file that stays the same while it exists.
    struct Identity: Equatable, Sendable {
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

    struct Timestamp: Comparable, Sendable {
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

    let url: URL
    let identity: Identity
    /// When the file was last written, or something was last added to or taken
    /// from the top of the folder. Moving it leaves this alone.
    let contentsChanged: Timestamp
    /// The move to the Trash, by the disk's own clock. What changed inside the
    /// copy later is not what the clean moved.
    let landed: Timestamp
    /// The cleaned item this came from. A folder emptied entry by entry has one
    /// copy per entry.
    let itemPath: String
    let sizeBytes: Int64
    /// True when a retry on the finished screen moved it, not the clean itself.
    var movedByRetry = false

    /// Nil when the copy can't be read, or isn't the file that `source` was read
    /// from before the move. It then stays in the Trash and is never offered.
    init?(at url: URL, source: Identity?, itemPath: String, sizeBytes: Int64) {
        var info = stat()
        guard let source, lstat(url.path, &info) == 0, Identity(info) == source else { return nil }
        self.url = url
        identity = source
        contentsChanged = Timestamp(info.st_mtimespec)
        landed = Timestamp(info.st_ctimespec)
        self.itemPath = itemPath
        self.sizeBytes = sizeBytes
    }
}

/// Deletes what one clean moved to the Trash, and nothing else there (#368).
/// It never lists or empties the Trash.
nonisolated struct TrashedCopyRemover: Sendable {
    /// The user's own Trash on the startup disk. iCloud Drive's Trash is left
    /// out, because deleting there removes the file from every device, and so
    /// are other drives' ones.
    let trashFolder: URL
    /// Deletes one copy for good. Tests hand in one that fails.
    private let delete: @Sendable (URL) throws -> Void

    static func userTrash() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    init(
        trashFolder: URL = TrashedCopyRemover.userTrash(),
        delete: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) {
        self.trashFolder = trashFolder
        self.delete = delete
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

    /// Each copy first moves to a new folder in the Trash that only this run
    /// knows. What arrived there is checked, so a file that took the copy's name
    /// at the last moment goes back instead of being deleted.
    @concurrent func remove(_ copies: [TrashedCopy]) async -> Result {
        var result = Result()
        guard !copies.isEmpty else { return result }
        guard let trash = openTrash() else {
            result.remaining = copies
            return result
        }
        defer { close(trash) }
        let stagingName = "Purge \(UUID().uuidString)"
        guard mkdirat(trash, stagingName, 0o700) == 0 else {
            result.remaining = copies
            return result
        }
        defer { unlinkat(trash, stagingName, AT_REMOVEDIR) }
        let staging = openat(trash, stagingName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else {
            result.remaining = copies
            return result
        }
        defer { close(staging) }
        let stagingURL = trashFolder.appendingPathComponent(stagingName, isDirectory: true)

        for copy in copies {
            guard isDirectlyInTrash(copy.url), TrashedCopy.Identity(at: copy.url) == copy.identity else {
                result.noLongerThere.append(copy)
                continue
            }
            let name = copy.url.lastPathComponent
            guard renameatx_np(trash, name, staging, name, UInt32(RENAME_EXCL)) == 0 else {
                if errno == ENOENT {
                    result.noLongerThere.append(copy)
                } else {
                    result.remaining.append(copy)
                }
                continue
            }
            let staged = stagingURL.appendingPathComponent(name)
            let isTheCopy = TrashedCopy.Identity(at: staged) == copy.identity
            if isTheCopy, isUnchanged(copy, at: staged), (try? delete(staged)) != nil {
                result.deleted.append(copy)
                continue
            }
            putBack(name, from: staging, to: trash)
            if isTheCopy {
                result.remaining.append(copy)
            } else {
                result.noLongerThere.append(copy)
            }
        }
        return result
    }

    struct Result: Equatable, Sendable {
        var deleted: [TrashedCopy] = []
        /// Still in the Trash. A folder that couldn't be deleted whole is here too.
        var remaining: [TrashedCopy] = []
        /// Put back or deleted by someone else since the clean.
        var noLongerThere: [TrashedCopy] = []
    }

    /// Returns a staged file to the Trash, under another name when its own was
    /// taken meanwhile. Nothing there is ever replaced.
    private func putBack(_ name: String, from staging: Int32, to trash: Int32) {
        guard renameatx_np(staging, name, trash, name, UInt32(RENAME_EXCL)) != 0 else { return }
        renameatx_np(staging, name, trash, "\(UUID().uuidString.prefix(8)) \(name)", UInt32(RENAME_EXCL))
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

    /// Whether the copy holds only what the clean moved, and all of it can go.
    /// It is refused when a file was written to or a folder gained or lost
    /// something since, or when another disk is mounted inside it. So is a folder
    /// with a part that is locked or that the user may not delete, or a folder
    /// inside it that can't be read: deleting would stop halfway.
    private func isUnchanged(_ copy: TrashedCopy, at staged: URL) -> Bool {
        guard let path = strdup(staged.path) else { return false }
        defer { free(path) }
        var roots: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let stream = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(stream) }
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_NOUNLINK)
        errno = 0
        while let entry = fts_read(stream) {
            let kind = Int32(entry.pointee.fts_info)
            if kind == FTS_DP { continue }
            guard kind != FTS_DNR, kind != FTS_ERR, kind != FTS_NS, let info = entry.pointee.fts_statp?.pointee,
                  info.st_dev == copy.identity.device, info.st_flags & locked == 0 else { return false }
            let written = TrashedCopy.Timestamp(info.st_mtimespec)
            let changed = TrashedCopy.Timestamp(info.st_ctimespec)
            let isUntouched = if entry.pointee.fts_level == FTS_ROOTLEVEL {
                written == copy.contentsChanged
            } else if kind == FTS_D {
                changed <= copy.landed
            } else {
                min(written, changed) <= copy.landed
            }
            guard isUntouched,
                  faccessat(AT_FDCWD, entry.pointee.fts_accpath, Self.mayDelete, AT_SYMLINK_NOFOLLOW) == 0
            else { return false }
            if kind == FTS_D, access(entry.pointee.fts_accpath, W_OK | X_OK) != 0 { return false }
            errno = 0
        }
        return errno == 0
    }
}
