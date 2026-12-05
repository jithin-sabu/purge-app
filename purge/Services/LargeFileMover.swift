import Darwin
import Foundation

/// One file Move to… moved: its copy is on the drive, checked, and the
/// original is in the Trash.
nonisolated struct LargeFileMoveItem: Hashable, Sendable {
    let sourcePath: String
    /// The copy's path on the drive. Its name differs from the original's
    /// when the folder already had a file of that name.
    let copyPath: String
    let sizeBytes: Int64
    /// What the Trash took, as `FileDeleter` booked it.
    let bytesMovedToTrash: Int64
}

/// A file Move to… left on this Mac, and why.
nonisolated struct LargeFileMoveSkip: Hashable, Sendable {
    let path: String
    /// English, translated when shown.
    let reasonKey: String
    /// Where a file of this move may still be on the drive: a checked copy,
    /// or one Purge couldn't confirm or clear away.
    var copyPath: String?
    /// True only when the copy was found, just now, exactly as it was
    /// checked. Otherwise a file may or may not be at `copyPath`.
    var copyConfirmed = false

    var localizedReason: String {
        Bundle.main.localizedString(forKey: reasonKey, value: reasonKey, table: nil)
    }
}

nonisolated struct LargeFileMoveReport: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let destination: URL
    let moved: [LargeFileMoveItem]
    let skipped: [LargeFileMoveSkip]

    var bytesMoved: Int64 { moved.reduce(Int64(0)) { $0 + $1.sizeBytes } }
    var bytesMovedToTrash: Int64 { moved.reduce(Int64(0)) { $0 + $1.bytesMovedToTrash } }
}

nonisolated struct LargeFileMoveProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case copying
        case checking
    }

    let phase: Phase
    /// 1-based.
    let fileNumber: Int
    let fileCount: Int
    let fileName: String
    /// Copying and checking each count once, so the bar reaches the end only
    /// when the last copy is checked.
    let workDone: Int64
    let workTotal: Int64

    var fraction: Double {
        workTotal > 0 ? min(1, Double(workDone) / Double(workTotal)) : 0
    }
}

/// Moves files the user picked in Large Files to a folder on another drive
/// (#434). For each file, in order:
///
/// 1. It must still be one regular file with one name, pass
///    `LargeFileScanPolicy.isEligibleForDeletion`, and be open in no app.
/// 2. It is copied to a hidden name in the folder, with the cache off so the
///    data really goes to the drive, then synced with `F_FULLFSYNC`.
/// 3. The copy is read back, cache off, and compared with the original byte
///    for byte. The original must still be the same file, unchanged.
/// 4. The copy takes its real name, never replacing a file on the drive.
/// 5. The original goes to the Trash through `trash`, which the store wires
///    to `FileDeleter.deleteUserSelectedFiles` and its gate.
///
/// Any failure before step 5 leaves the original where it was. The one file
/// Purge ever removes is its own half-written copy from step 2, by the exact
/// path it created with `O_EXCL` in this run. Nothing else on the drive is
/// touched. If step 5 fails, both the checked copy and the original stay.
///
/// Only `PurgeStore.confirmLargeFileMove` calls this, after the user picked
/// the rows, the folder, and confirmed. Clean Safe Items and scheduled cleans
/// never do.
nonisolated final class LargeFileMover: Sendable {
    /// Moves one original to the Trash. Returns the bytes booked, or nil
    /// when it stayed. The third value answers whether the file is still the
    /// one whose copy was checked; the Trash step asks it right before the
    /// move and leaves the file when it says no.
    typealias Trash = @Sendable (URL, Int64, @escaping StillChecked) async -> Int64?
    typealias StillChecked = @Sendable (URL) -> Bool
    typealias IsEligible = @Sendable (URL) -> Bool
    typealias Progress = @Sendable (LargeFileMoveProgress) -> Void

    private let isEligible: IsEligible
    private let listOpenFiles: OpenFileCheck.Lister
    private let trash: Trash
    private let availableBytes: @Sendable (URL) -> Int64?
    /// Why the folder can't take `source` right now. Tests on one disk swap
    /// this, since the live rule refuses a folder on the files' own disk.
    private let destinationRefusal: @Sendable (URL, URL) -> String?
    private let now: @Sendable () -> Date
    private let chunkBytes: Int
    /// Moves a copy Purge gives up on to the Trash on its drive. Tests swap
    /// it, so nothing they make reaches a real Trash.
    private let trashCopy: @Sendable (URL) -> Bool

    init(
        isEligible: @escaping IsEligible = { LargeFileScanPolicy.isEligibleForDeletion($0) },
        listOpenFiles: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        trash: @escaping Trash,
        availableBytes: @escaping @Sendable (URL) -> Int64? = { LargeFileMovePolicy.availableBytes(at: $0) },
        destinationRefusal: @escaping @Sendable (URL, URL) -> String? = {
            LargeFileMovePolicy.destinationRefusalKey(for: $0, sources: [$1])
        },
        now: @escaping @Sendable () -> Date = { Date() },
        chunkBytes: Int = 8 * 1024 * 1024,
        trashCopy: @escaping @Sendable (URL) -> Bool = { url in
            (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil
        }
    ) {
        self.isEligible = isEligible
        self.listOpenFiles = listOpenFiles
        self.trash = trash
        self.availableBytes = availableBytes
        self.destinationRefusal = destinationRefusal
        self.now = now
        self.chunkBytes = max(chunkBytes, 1)
        self.trashCopy = trashCopy
    }

    @concurrent func move(
        _ files: [URL],
        to destination: URL,
        onProgress: @escaping Progress = { _ in }
    ) async -> LargeFileMoveReport {
        let folder = destination.resolvingSymlinksInPath().standardizedFileURL
        var seen = Set<String>()
        let sources = files.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
        let sizes = sources.map { Self.fileSize(at: $0) ?? 0 }
        let workTotal = sizes.reduce(Int64(0), +) * 2
        var workBefore: Int64 = 0
        var moved: [LargeFileMoveItem] = []
        var skipped: [LargeFileMoveSkip] = []

        for (index, source) in sources.enumerated() {
            if Task.isCancelled {
                skipped.append(contentsOf: sources[index...].map {
                    LargeFileMoveSkip(path: $0.path, reasonKey: Self.stoppedKey)
                })
                break
            }
            let size = sizes[index]
            let counter = ProgressCounter(
                fileNumber: index + 1,
                fileCount: sources.count,
                fileName: source.lastPathComponent,
                fileSize: size,
                workBefore: workBefore,
                workTotal: workTotal,
                report: onProgress
            )
            let outcome = await moveOne(source, size: size, to: folder, counter: counter)
            switch outcome {
            case .moved(let item):
                moved.append(item)
            case .skipped(let skip):
                skipped.append(skip)
            }
            workBefore += size * 2
        }
        return LargeFileMoveReport(date: now(), destination: folder, moved: moved, skipped: skipped)
    }

    private enum Outcome {
        case moved(LargeFileMoveItem)
        case skipped(LargeFileMoveSkip)
    }

    private func moveOne(_ source: URL, size estimate: Int64, to folder: URL, counter: ProgressCounter) async -> Outcome {
        func skip(_ key: String, copy: URL? = nil, confirmed: Bool = false) -> Outcome {
            .skipped(LargeFileMoveSkip(path: source.path, reasonKey: key, copyPath: copy?.path, copyConfirmed: confirmed))
        }
        // The drive the folder is on as this file starts, to tell later
        // whether a missing copy is really gone or its drive went away.
        let destinationVolume = LargeFileMovePolicy.volumeIdentifier(folder)

        // The drive can be unplugged or fill up between files.
        if let refusal = destinationRefusal(folder, source) {
            return skip(refusal == LargeFileMovePolicy.missingDestinationKey ? Self.driveGoneKey : refusal)
        }
        guard LargeFileMovePolicy.anythingExists(source) else { return skip(Self.missingKey) }
        guard LargeFileMovePolicy.isMovableFile(source) else { return skip(Self.notMovableKey) }
        guard isEligible(source) else { return skip(Self.notEligibleKey) }
        if let openKey = openFileRefusal(source) { return skip(openKey) }
        guard let before = MoveSourceIdentity(source) else { return skip(Self.missingKey) }
        // The size now, not the scan's: the file may have changed since,
        // and the copy takes every byte of it, clones included.
        let size = before.size
        if let free = availableBytes(folder), free < size { return skip(Self.noSpaceKey) }

        // exFAT and FAT have no rename that refuses to replace a file, so
        // there the copy is written straight to its own name, taken with
        // `O_EXCL`, and kept hidden until it is checked. Elsewhere it goes to
        // a hidden name and takes its own with `RENAME_EXCL`. Either way
        // nothing on the drive is ever replaced.
        let direct = !Self.supportsExclusiveRename(in: folder)
        var partial = folder
        var made: PartialFile?
        var checkedCopy: MoveSourceIdentity?
        for _ in 0..<20 {
            let target = direct
                ? LargeFileMovePolicy.freeName(for: source.lastPathComponent, in: folder)
                : folder.appendingPathComponent(".purge-move-\(UUID().uuidString).partial", isDirectory: false)
            switch copy(source, to: target, hidden: direct, counter: counter) {
            case .copied(let written):
                partial = target
                made = PartialFile(device: written.device, inode: written.inode)
                checkedCopy = written
            case .nameTaken:
                continue
            case .stopped(let leftover):
                return skip(Self.stoppedKey, copy: leftover)
            case .failed(let key, let leftover):
                return skip(key, copy: leftover)
            }
            break
        }
        guard let made else { return skip(Self.copyFailedKey) }

        // Removes the copy when it is still Purge's own file. A copy that
        // can't be removed that way is reported, so the user can find it.
        func discard(_ key: String) -> Outcome {
            skip(key, copy: removePartial(partial, made) ? nil : partial)
        }

        // The copy is Purge's own file, but it is checked as the original
        // is: changed anywhere after the read-back, it is not proof. A file
        // that took its place is not Purge's, and is left alone.
        // Exactly as it stood when its attributes were checked: an attribute
        // changed since moves its change time.
        let found = MoveSourceIdentity(partial)
        guard let copied = found, copied == checkedCopy else {
            // Reported unless it is certainly gone.
            return skip(Self.mismatchKey, copy: found == nil && Self.isGone(partial) ? nil : partial)
        }

        switch compare(source, partial, counter: counter) {
        case .same:
            break
        case .stopped:
            return discard(Self.stoppedKey)
        case .different:
            return discard(MoveSourceIdentity(source) == before ? Self.mismatchKey : Self.changedKey)
        case .unreadable:
            return discard(Self.copyFailedKey)
        }

        guard MoveSourceIdentity(partial) == copied else { return discard(Self.mismatchKey) }
        // The original must be the same file it was when the copy started.
        guard MoveSourceIdentity(source) == before else { return discard(Self.changedKey) }
        // An app that opened it meanwhile may be about to save it.
        if let openKey = openFileRefusal(source) { return discard(openKey) }

        let copy: URL
        if direct {
            guard MoveSourceIdentity(partial) == copied, Self.unhide(partial, made) else {
                return discard(Self.copyFailedKey)
            }
            copy = partial
        } else {
            guard MoveSourceIdentity(partial) == copied,
                  let named = giveRealName(partial, name: source.lastPathComponent, in: folder) else {
                return discard(Self.copyFailedKey)
            }
            copy = named
        }
        // The folder too, so the copy's name is on the drive before the
        // original can go, not only its data.
        guard Self.syncFolder(folder) else { return skip(Self.copyFailedKey, copy: copy) }

        // The copy as it now stands must be the file that was checked: same
        // file number, size and modified date. Taking its name or showing it
        // changed only its change time.
        // The reason for a copy that is no longer as checked says only what
        // is known: it is gone, it can't be read, or it changed.
        func copyProblem() -> Outcome {
            // Gone only while its folder is still there on the same drive: an
            // unplugged drive takes the path with it, and a mount point's
            // folder can stay behind on the Mac, empty.
            if Self.isGone(copy) {
                let sameDrive = destinationVolume != nil && LargeFileMovePolicy.anythingExists(folder)
                    && LargeFileMovePolicy.volumeIdentifier(folder) == destinationVolume
                return sameDrive ? skip(Self.copyGoneKey) : skip(Self.copyUnconfirmedKey, copy: copy)
            }
            return skip(MoveSourceIdentity(copy) == nil ? Self.copyUnconfirmedKey : Self.copyChangedKey, copy: copy)
        }
        guard let named = MoveSourceIdentity(copy), made.matches(named), named.size == copied.size,
              named.modifiedSeconds == copied.modifiedSeconds,
              named.modifiedNanoseconds == copied.modifiedNanoseconds else {
            return copyProblem()
        }
        // Asked again inside the Trash step, right before the move: an app
        // that saves by writing a new file and renaming it over this one
        // keeps nothing open, so only the file's identity shows it.
        let stillChecked: StillChecked = { url in
            LargeFileMovePolicy.isMovableFile(url) && MoveSourceIdentity(url) == before
                && MoveSourceIdentity(copy) == named
        }
        guard let trashed = await trash(source, size, stillChecked) else {
            // Said only while the checked copy is still there as it was.
            if MoveSourceIdentity(copy) == named { return skip(Self.trashFailedKey, copy: copy, confirmed: true) }
            return copyProblem()
        }
        return .moved(LargeFileMoveItem(
            sourcePath: source.path,
            copyPath: copy.path,
            sizeBytes: size,
            bytesMovedToTrash: trashed
        ))
    }

    private func openFileRefusal(_ source: URL) -> String? {
        guard let listing = listOpenFiles() else { return Self.openCheckUnavailableKey }
        let spellings = Set(OpenFileCheck.spellings(of: source))
        return OpenFileCheck.holders(in: listing, folders: spellings).isEmpty ? nil : Self.openInAppKey
    }

    // MARK: Copy

    private enum CopyResult {
        /// The copy's identity as it stood once written, synced and its
        /// extended attributes checked, read from the open file.
        case copied(MoveSourceIdentity)
        /// The name was taken first: pick the next.
        case nameTaken
        /// Each carries the copy when it is left on the drive: it could not
        /// be removed as Purge's own file.
        case stopped(leftover: URL?)
        case failed(String, leftover: URL?)
    }

    /// Copies the data in chunks, cache off on the copy, then its metadata,
    /// then syncs it to the drive. Removes the partial copy on any failure.
    /// `hidden` keeps the copy hidden while it is written, for a copy made
    /// under its own name.
    private func copy(_ source: URL, to partial: URL, hidden: Bool, counter: ProgressCounter) -> CopyResult {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard input >= 0 else { return .failed(Self.copyFailedKey, leftover: nil) }
        defer { close(input) }
        let output = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else {
            return errno == EEXIST ? .nameTaken : .failed(Self.copyFailedKey, leftover: nil)
        }
        defer { close(output) }
        // The copy's number, read from the open file when it is needed: exFAT
        // and FAT number a file by its first cluster, so an empty file and the
        // written one differ. Nil when it can't be read, and then the copy is
        // not removable as Purge's own.
        func current() -> PartialFile? {
            var info = stat()
            guard fstat(output, &info) == 0 else { return nil }
            return PartialFile(device: info.st_dev, inode: info.st_ino)
        }
        func hide() {
            var now = stat()
            if hidden, fstat(output, &now) == 0 { _ = fchflags(output, now.st_flags | UInt32(UF_HIDDEN)) }
        }
        func remove() -> URL? {
            guard let made = current() else { return partial }
            return removePartial(partial, made) ? nil : partial
        }
        func fail(_ key: String) -> CopyResult {
            .failed(key, leftover: remove())
        }
        hide()
        _ = fcntl(output, F_NOCACHE, 1)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 16)
        defer { buffer.deallocate() }
        var done: Int64 = 0
        while true {
            if Task.isCancelled {
                return .stopped(leftover: remove())
            }
            let count = read(input, buffer, chunkBytes)
            if count < 0 {
                if errno == EINTR { continue }
                return fail(Self.copyFailedKey)
            }
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = write(output, buffer + written, count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    return fail(errno == ENOSPC ? Self.noSpaceKey : Self.copyFailedKey)
                }
                written += result
            }
            done += Int64(count)
            counter.report(.copying, done: done)
        }

        // Permissions, dates and extended attributes. A drive that can't keep
        // some of them (exFAT has no ACLs) still gets the data, which is what
        // the check compares. The flags come over too, so it is hidden again.
        let metadataCopied = fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_ACL | COPYFILE_XATTR)) == 0
        hide()
        // Some content lives in extended attributes, a resource fork above
        // all. When the drive didn't keep every one, the copy is not the
        // file, whatever the data comparison says. A list that can't be read
        // is no proof the original has none.
        // Onto the drive itself, not only its write cache, before the original
        // can go. A drive that refuses the full sync gets an ordinary one.
        if fcntl(output, F_FULLFSYNC) != 0, fsync(output) != 0 {
            return fail(Self.copyFailedKey)
        }
        // The identity first, read once the data and its clusters are
        // written, then the attributes, then the identity again: an
        // attribute changed in between moves the change time.
        guard let written = MoveSourceIdentity(descriptor: output) else {
            return .failed(Self.copyFailedKey, leftover: partial)
        }
        guard let attributes = Self.extendedAttributeNames(input) else { return fail(Self.copyFailedKey) }
        if !attributes.isEmpty, !metadataCopied || !Self.extendedAttributesMatch(input, output) {
            return fail(Self.copyFailedKey)
        }
        guard MoveSourceIdentity(descriptor: output) == written else { return fail(Self.copyFailedKey) }
        return .copied(written)
    }

    private enum CompareResult {
        case same
        case different
        case unreadable
        case stopped
    }

    /// Reads both files with the cache off and compares every byte.
    private func compare(_ source: URL, _ copy: URL, counter: ProgressCounter) -> CompareResult {
        let left = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard left >= 0 else { return .unreadable }
        defer { close(left) }
        let right = open(copy.path, O_RDONLY | O_NOFOLLOW)
        guard right >= 0 else { return .unreadable }
        defer { close(right) }
        _ = fcntl(left, F_NOCACHE, 1)
        _ = fcntl(right, F_NOCACHE, 1)

        let a = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 16)
        defer { a.deallocate() }
        let b = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 16)
        defer { b.deallocate() }
        var done: Int64 = 0
        while true {
            if Task.isCancelled { return .stopped }
            guard let leftCount = Self.readFully(left, a, chunkBytes),
                  let rightCount = Self.readFully(right, b, chunkBytes) else { return .unreadable }
            if leftCount != rightCount { return .different }
            if leftCount == 0 { return .same }
            if memcmp(a, b, leftCount) != 0 { return .different }
            done += Int64(leftCount)
            counter.report(.checking, done: done)
        }
    }

    /// Fills the buffer unless the file ends first. Nil on a read error.
    private static func readFully(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ capacity: Int) -> Int? {
        var total = 0
        while total < capacity {
            let count = read(fd, buffer + total, capacity - total)
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            total += count
        }
        return total
    }

    /// Renames the checked copy to the original's name, or the next free one.
    /// `RENAME_EXCL` makes the rename fail rather than replace a file that
    /// appeared since the name was picked. Only asked on a drive that has it.
    private func giveRealName(_ partial: URL, name: String, in folder: URL) -> URL? {
        for _ in 0..<20 {
            let target = LargeFileMovePolicy.freeName(for: name, in: folder)
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            if errno != EEXIST { return nil }
        }
        return nil
    }

    /// Gives up on Purge's own copy: moves it to the Trash on its drive, only
    /// while the path is still the file it made with `O_EXCL`, by device and
    /// file number. Anything else there is left alone. The check and the move
    /// are two steps, so a file swapped in between could still be moved, but
    /// only to the Trash, where it can be put back. Purge deletes nothing
    /// here. Returns whether Purge's copy is gone from its folder.
    @discardableResult
    func removePartial(_ partial: URL, _ made: PartialFile) -> Bool {
        guard let now = MoveSourceIdentity(partial) else { return Self.isGone(partial) }
        guard made.matches(now) else { return false }
        return trashCopy(partial) || Self.isGone(partial)
    }

    /// Syncs a folder's entries to the drive, so a name given in it lasts.
    /// A drive that refuses the full sync gets an ordinary one.
    static func syncFolder(_ folder: URL) -> Bool {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0
    }

    /// Whether nothing is at `url`. Only "no such file" says so: a path that
    /// can't be read for another reason may still hold the copy.
    static func isGone(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }

    /// Shows a copy that was kept hidden while it was written and checked,
    /// while it is still Purge's own file.
    static func unhide(_ copy: URL, _ made: PartialFile) -> Bool {
        var info = stat()
        guard lstat(copy.path, &info) == 0, info.st_dev == made.device, info.st_ino == made.inode else { return false }
        guard info.st_flags & UInt32(UF_HIDDEN) != 0 else { return true }
        return lchflags(copy.path, info.st_flags & ~UInt32(UF_HIDDEN)) == 0
    }

    /// Whether the drive that holds `folder` has a rename that refuses to
    /// replace a file (`RENAME_EXCL`). APFS and HFS+ do; exFAT and FAT don't.
    static func supportsExclusiveRename(in folder: URL) -> Bool {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return true }
        let type = withUnsafePointer(to: &info.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
        return !["exfat", "msdos"].contains(type)
    }

    /// The names of a file's extended attributes, less the ones macOS keeps
    /// for itself and sets on a copy on its own. Nil when the list can't be
    /// read; empty only when the file has none.
    static func extendedAttributeNames(_ fd: Int32) -> Set<String>? {
        let size = flistxattr(fd, nil, 0, 0)
        guard size >= 0 else { return nil }
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        let read = flistxattr(fd, &buffer, size, 0)
        guard read >= 0 else { return nil }
        guard read > 0 else { return [] }
        let names = buffer[..<read].split(separator: 0).map {
            String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return Set(names).subtracting(systemManagedAttributes)
    }

    /// Whether the copy holds every extended attribute of the original, each
    /// with the same value.
    /// A list or a value that can't be read counts as a mismatch.
    static func extendedAttributesMatch(_ source: Int32, _ copy: Int32) -> Bool {
        guard let names = extendedAttributeNames(source), let copied = extendedAttributeNames(copy),
              names.isSubset(of: copied) else { return false }
        return names.allSatisfy { name in
            guard let original = attributeValue(source, name), let copy = attributeValue(copy, name) else { return false }
            return original == copy
        }
    }

    private static func attributeValue(_ fd: Int32, _ name: String) -> [UInt8]? {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        guard size >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard size == 0 || fgetxattr(fd, name, &buffer, size, 0, 0) == size else { return nil }
        return buffer
    }

    /// Set by macOS itself, on the copy as on any new file.
    static let systemManagedAttributes: Set<String> = ["com.apple.provenance"]

    static func fileSize(at url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Int64(info.st_size)
    }

    static let stoppedKey = "You stopped the move before this file was done."
    static let missingKey = "Purge can't find this file anymore."
    static let notMovableKey = "Purge moves only single files, so this one stays."
    static let notEligibleKey = "Purge skipped this file for safety, so it stays."
    static let noSpaceKey = "There isn't enough space on the drive for this file."
    static let copyFailedKey = "Purge couldn't copy this file to the drive."
    static let mismatchKey = "The copy on the drive didn't match the original, so the original stays."
    static let changedKey = "This file changed while Purge copied it, so it stays."
    static let copyChangedKey = "The copy on the drive changed after Purge checked it, so the original stays."
    static let copyUnconfirmedKey = "Purge couldn't confirm the copy on the drive, so the original stays."
    static let copyGoneKey = "The copy on the drive is gone, so the original stays."
    static let trashFailedKey = "The copy is on the drive, but the original couldn't be moved to the Trash."
    static let driveGoneKey = "Purge can't reach the folder on the drive. Check that the drive is still connected."
    static let openInAppKey = ICloudDownloadRemover.openInAppReasonKey
    static let openCheckUnavailableKey = ICloudDownloadRemover.openCheckUnavailableReasonKey
}

/// The partial copy Purge made, by device and file number, so cleanup only
/// ever removes that file.
nonisolated struct PartialFile: Equatable, Sendable {
    let device: Int32
    let inode: UInt64

    func matches(_ identity: MoveSourceIdentity) -> Bool {
        identity.device == device && identity.inode == inode
    }
}

/// What identifies the original between the copy and the Trash: the same
/// file, the same size, not written since.
nonisolated struct MoveSourceIdentity: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    /// Changes on every write, rename and attribute change, and can't be set
    /// back by hand the way the modified date can.
    let changedSeconds: Int
    let changedNanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    /// From an open file, as it stands at that moment.
    init?(descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(info)
    }

    private init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = Int64(info.st_size)
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

/// Reports progress at most ten times a second, so a fast drive doesn't flood
/// the main thread. Each file counts twice: once copied, once checked.
nonisolated private final class ProgressCounter: @unchecked Sendable {
    let fileNumber: Int
    let fileCount: Int
    let fileName: String
    let fileSize: Int64
    let workBefore: Int64
    let workTotal: Int64
    let send: LargeFileMover.Progress
    private var lastSent: TimeInterval = 0
    private var lastPhase: LargeFileMoveProgress.Phase?

    init(
        fileNumber: Int,
        fileCount: Int,
        fileName: String,
        fileSize: Int64,
        workBefore: Int64,
        workTotal: Int64,
        report: @escaping LargeFileMover.Progress
    ) {
        self.fileNumber = fileNumber
        self.fileCount = fileCount
        self.fileName = fileName
        self.fileSize = fileSize
        self.workBefore = workBefore
        self.workTotal = workTotal
        self.send = report
    }

    func report(_ phase: LargeFileMoveProgress.Phase, done: Int64) {
        let time = ProcessInfo.processInfo.systemUptime
        guard phase != lastPhase || time - lastSent >= 0.1 else { return }
        lastSent = time
        lastPhase = phase
        let fileWork = phase == .copying ? min(done, fileSize) : fileSize + min(done, fileSize)
        send(LargeFileMoveProgress(
            phase: phase,
            fileNumber: fileNumber,
            fileCount: fileCount,
            fileName: fileName,
            workDone: workBefore + fileWork,
            workTotal: workTotal
        ))
    }
}
