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
    /// Set when a checked copy is on the drive although the original stayed,
    /// so the sheet can say both are there.
    var copyPath: String?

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

    init(
        isEligible: @escaping IsEligible = { LargeFileScanPolicy.isEligibleForDeletion($0) },
        listOpenFiles: @escaping OpenFileCheck.Lister = OpenFileCheck.liveListing,
        trash: @escaping Trash,
        availableBytes: @escaping @Sendable (URL) -> Int64? = { LargeFileMovePolicy.availableBytes(at: $0) },
        destinationRefusal: @escaping @Sendable (URL, URL) -> String? = {
            LargeFileMovePolicy.destinationRefusalKey(for: $0, sources: [$1])
        },
        now: @escaping @Sendable () -> Date = { Date() },
        chunkBytes: Int = 8 * 1024 * 1024
    ) {
        self.isEligible = isEligible
        self.listOpenFiles = listOpenFiles
        self.trash = trash
        self.availableBytes = availableBytes
        self.destinationRefusal = destinationRefusal
        self.now = now
        self.chunkBytes = max(chunkBytes, 1)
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
        func skip(_ key: String, copy: URL? = nil) -> Outcome {
            .skipped(LargeFileMoveSkip(path: source.path, reasonKey: key, copyPath: copy?.path))
        }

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

        let partial = folder.appendingPathComponent(".purge-move-\(UUID().uuidString).partial", isDirectory: false)
        let made: PartialFile
        switch copy(source, to: partial, counter: counter) {
        case .copied(let file):
            made = file
        case .stopped:
            return skip(Self.stoppedKey)
        case .failed(let key):
            return skip(key)
        }
        // The copy is Purge's own hidden file, but it is checked as the
        // original is: changed anywhere after the read-back, it is not proof.
        // A file that took its place is not Purge's, and is left alone.
        guard let copied = MoveSourceIdentity(partial), made.matches(copied) else {
            return skip(Self.mismatchKey)
        }

        switch compare(source, partial, counter: counter) {
        case .same:
            break
        case .stopped:
            Self.removePartial(partial, made)
            return skip(Self.stoppedKey)
        case .different:
            Self.removePartial(partial, made)
            return skip(MoveSourceIdentity(source) == before ? Self.mismatchKey : Self.changedKey)
        case .unreadable:
            Self.removePartial(partial, made)
            return skip(Self.copyFailedKey)
        }

        guard MoveSourceIdentity(partial) == copied else {
            Self.removePartial(partial, made)
            return skip(Self.mismatchKey)
        }
        // The original must be the same file it was when the copy started.
        guard MoveSourceIdentity(source) == before else {
            Self.removePartial(partial, made)
            return skip(Self.changedKey)
        }
        // An app that opened it meanwhile may be about to save it.
        if let openKey = openFileRefusal(source) {
            Self.removePartial(partial, made)
            return skip(openKey)
        }

        guard MoveSourceIdentity(partial) == copied,
              let copy = giveRealName(partial, name: source.lastPathComponent, in: folder) else {
            Self.removePartial(partial, made)
            return skip(Self.copyFailedKey)
        }

        // Asked again inside the Trash step, right before the move: an app
        // that saves by writing a new file and renaming it over this one
        // keeps nothing open, so only the file's identity shows it.
        // The copy too: its name changed, so its change time did, and on
        // exFAT its file number may have; size and modified date may not.
        // On a drive whose renames keep the file number, the named copy
        // must be the same file too. exFAT and FAT may number it anew.
        guard let named = MoveSourceIdentity(copy), named.size == copied.size,
              named.modifiedSeconds == copied.modifiedSeconds,
              named.modifiedNanoseconds == copied.modifiedNanoseconds,
              !Self.renameKeepsFileNumber(in: folder) || made.matches(named) else {
            return skip(Self.copyChangedKey, copy: copy)
        }
        let stillChecked: StillChecked = { url in
            LargeFileMovePolicy.isMovableFile(url) && MoveSourceIdentity(url) == before
                && MoveSourceIdentity(copy) == named
        }
        guard let trashed = await trash(source, size, stillChecked) else {
            return skip(Self.trashFailedKey, copy: copy)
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
        case copied(PartialFile)
        case stopped
        case failed(String)
    }

    /// Copies the data in chunks, cache off on the copy, then its metadata,
    /// then syncs it to the drive. Removes the partial copy on any failure.
    private func copy(_ source: URL, to partial: URL, counter: ProgressCounter) -> CopyResult {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard input >= 0 else { return .failed(Self.copyFailedKey) }
        defer { close(input) }
        let output = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else { return .failed(Self.copyFailedKey) }
        var made: PartialFile?
        var keep = false
        defer {
            if !keep, let made { Self.removePartial(partial, made) }
            close(output)
        }
        var info = stat()
        guard fstat(output, &info) == 0 else { return .failed(Self.copyFailedKey) }
        made = PartialFile(device: info.st_dev, inode: info.st_ino)
        _ = fcntl(output, F_NOCACHE, 1)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 16)
        defer { buffer.deallocate() }
        var done: Int64 = 0
        while true {
            if Task.isCancelled { return .stopped }
            let count = read(input, buffer, chunkBytes)
            if count < 0 {
                if errno == EINTR { continue }
                return .failed(Self.copyFailedKey)
            }
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = write(output, buffer + written, count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    return .failed(errno == ENOSPC ? Self.noSpaceKey : Self.copyFailedKey)
                }
                written += result
            }
            done += Int64(count)
            counter.report(.copying, done: done)
        }

        // Permissions, dates and extended attributes. A drive that can't keep
        // some of them (exFAT has no ACLs) still gets the data, which is what
        // the check compares.
        let metadataCopied = fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_ACL | COPYFILE_XATTR)) == 0
        // Some content lives in extended attributes, a resource fork above
        // all. When the drive didn't keep every one, the copy is not the
        // file, whatever the data comparison says.
        // A list that can't be read is no proof the original has none.
        guard let attributes = Self.extendedAttributeNames(input) else { return .failed(Self.copyFailedKey) }
        if !attributes.isEmpty, !metadataCopied || !Self.extendedAttributesMatch(input, output) {
            return .failed(Self.copyFailedKey)
        }
        // Onto the drive itself, not only its write cache, before the original
        // can go. A drive that refuses the full sync gets an ordinary one.
        if fcntl(output, F_FULLFSYNC) != 0, fsync(output) != 0 {
            return .failed(Self.copyFailedKey)
        }
        keep = true
        return made.map { .copied($0) } ?? .failed(Self.copyFailedKey)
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
    /// appeared since the name was picked.
    ///
    /// exFAT and FAT don't support `RENAME_EXCL`. There the name is first
    /// taken with an empty file made with `O_EXCL`, which fails if anything
    /// has the name, and the copy is renamed over that file, Purge's own.
    private func giveRealName(_ partial: URL, name: String, in folder: URL) -> URL? {
        for _ in 0..<20 {
            let target = LargeFileMovePolicy.freeName(for: name, in: folder)
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            switch errno {
            case EEXIST:
                continue
            case ENOTSUP, EINVAL:
                let placeholder = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                if placeholder < 0 {
                    if errno == EEXIST { continue }
                    return nil
                }
                defer { close(placeholder) }
                // Held open, so the name can be checked to still be this
                // empty file, the one made above, right before the rename and
                // before any cleanup. Anything else there is left alone.
                func stillPlaceholder() -> Bool {
                    var held = stat(), named = stat()
                    guard fstat(placeholder, &held) == 0, lstat(target.path, &named) == 0 else { return false }
                    return held.st_dev == named.st_dev && held.st_ino == named.st_ino
                        && (named.st_mode & S_IFMT) == S_IFREG && named.st_size == 0
                }
                guard stillPlaceholder() else { return nil }
                if rename(partial.path, target.path) == 0 { return target }
                if stillPlaceholder() { unlink(target.path) }
                return nil
            default:
                return nil
            }
        }
        return nil
    }

    /// Removes Purge's own partial copy: only while the path is still the
    /// file it made with `O_EXCL`, by device and file number. Anything else
    /// there is left alone. Clears its flags first, in case the original's
    /// carried over.
    static func removePartial(_ partial: URL, _ made: PartialFile) {
        guard let now = MoveSourceIdentity(partial), made.matches(now) else { return }
        _ = lchflags(partial.path, 0)
        unlink(partial.path)
    }

    /// Whether a rename on the drive that holds `folder` keeps a file's
    /// number. APFS and HFS+ do; exFAT and FAT may give it a new one.
    static func renameKeepsFileNumber(in folder: URL) -> Bool {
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
    static let mismatchKey = "The copy on the drive didn't match the original, so Purge removed the copy."
    static let changedKey = "This file changed while Purge copied it, so it stays."
    static let copyChangedKey = "The copy on the drive changed after Purge checked it, so the original stays."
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
