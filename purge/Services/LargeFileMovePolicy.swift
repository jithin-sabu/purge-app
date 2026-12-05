import Darwin
import Foundation

/// The rules for Move to… in Large Files (#434): copy the user's files to a
/// folder on another drive, check each copy, then move each original to the
/// Trash. Nothing here deletes anything: the original goes to the Trash only
/// through `FileDeleter.deleteUserSelectedFiles`, which asks
/// `LargeFileScanPolicy.isEligibleForDeletion` again, the same gate Move to
/// Trash uses.
///
/// Only the user's own picks reach this, after they chose a folder and
/// confirmed. Clean Safe Items and scheduled cleans never do.
nonisolated enum LargeFileMovePolicy {
    /// Why a folder can't take the files, as an English key translated when
    /// shown. Nil when it can.
    static func destinationRefusalKey(
        for destination: URL,
        sources: [URL],
        volumeID: (URL) -> AnyHashable? = Self.volumeIdentifier,
        containerID: (URL) -> String? = Self.containerIdentifier,
        isReadOnly: (URL) -> Bool = Self.isReadOnlyVolume,
        isLocalDisk: (URL) -> Bool = { AppFolders.isOnLocalDisk($0) }
    ) -> String? {
        let fm = FileManager.default
        let real = destination.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: real.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return missingDestinationKey
        }
        let components = real.pathComponents
        if components.contains(".Trash") || components.contains(".Trashes") {
            return trashDestinationKey
        }
        // A network share or a macFUSE mount can take the write and the sync,
        // answer the read-back from its own cache, and fail to store the file
        // later, after the original went to the Trash. Only a disk plugged
        // into this Mac, of a file system macOS keeps itself, proves the copy.
        guard isLocalDisk(real) else { return notLocalDiskKey }
        if isReadOnly(real) || access(real.path, W_OK) != 0 {
            return readOnlyDestinationKey
        }
        // A copy on the same disk frees nothing, and a copy inside a folder
        // being moved would be moved with it. APFS volumes in one container
        // share its free space, so another volume there frees nothing either.
        guard let destinationVolume = volumeID(real) else { return missingDestinationKey }
        let destinationContainer = containerID(real)
        for source in sources {
            // The nearest folder that exists, so a file whose folder is gone
            // still counts as on its disk, never as on no disk.
            let folder = nearestExistingFolder(above: source)
            // A disk that can't be named can't be shown to be another one.
            guard let sourceVolume = volumeID(folder) else { return unknownSourceDiskKey }
            if sourceVolume == destinationVolume { return sameDiskKey }
            if let destinationContainer, let sourceContainer = containerID(folder),
               sourceContainer == destinationContainer {
                return sameDiskKey
            }
        }
        return nil
    }

    /// The whole disk a volume lives on, such as `disk3` for `/dev/disk3s5`
    /// or for the snapshot `/dev/disk3s1s1`. APFS names each volume after its
    /// container's disk, so two volumes in one container give the same name.
    /// Nil for a mount that isn't a disk device.
    static func containerIdentifier(_ url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        let device = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return wholeDisk(ofDevice: device)
    }

    /// `disk3` from `/dev/disk3s5`, `/dev/disk3s1s1` or `/dev/rdisk3s2`.
    static func wholeDisk(ofDevice device: String) -> String? {
        guard device.hasPrefix("/dev/") else { return nil }
        var name = device.dropFirst("/dev/".count)
        if name.hasPrefix("r") { name = name.dropFirst() }
        guard name.hasPrefix("disk") else { return nil }
        let digits = name.dropFirst("disk".count).prefix { $0.isNumber }
        return digits.isEmpty ? nil : "disk" + digits
    }

    /// `url`'s folder, or the first folder above it that exists, links resolved.
    static func nearestExistingFolder(above url: URL) -> URL {
        var folder = url.deletingLastPathComponent().standardizedFileURL
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) {
            folder = folder.deletingLastPathComponent()
        }
        return folder.resolvingSymlinksInPath()
    }

    /// Whether `file` is something Move to… takes: one regular file with one
    /// name, not locked. A link would be copied as a link and free nothing,
    /// and trashing one name of a hard-linked file frees nothing either. A
    /// locked file's flags would carry over to the copy and stop it taking
    /// its name, and the user locked it to keep it where it is.
    static func isMovableFile(_ file: URL) -> Bool {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return false }
        let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1 && info.st_flags & locked == 0
    }

    /// A name in `folder` that nothing has yet, Finder style: `Film.mov`,
    /// then `Film 2.mov`, `Film 3.mov`. Never an existing file's name, so a
    /// move never replaces anything on the drive.
    static func freeName(for name: String, in folder: URL, exists: (URL) -> Bool = Self.anythingExists) -> URL {
        let first = folder.appendingPathComponent(name, isDirectory: false)
        guard exists(first) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let url = folder.appendingPathComponent(candidate, isDirectory: false)
            if !exists(url) { return url }
            number += 1
        }
    }

    /// Free space on the drive that holds `folder`, or nil when it can't be read.
    static func availableBytes(at folder: URL) -> Int64? {
        let values = try? fresh(folder).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// The drive's name as Finder shows it, such as "Backup Drive".
    static func volumeName(of folder: URL) -> String? {
        let values = try? fresh(folder).resourceValues(forKeys: [.volumeLocalizedNameKey])
        return values?.volumeLocalizedName
    }

    static func volumeIdentifier(_ url: URL) -> AnyHashable? {
        let values = try? fresh(url).resourceValues(forKeys: [.volumeIdentifierKey])
        return (values?.volumeIdentifier as? NSObject).map(AnyHashable.init)
    }

    static func isReadOnlyVolume(_ url: URL) -> Bool {
        let values = try? fresh(url).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly ?? true
    }

    /// A new URL for the same path. Foundation caches resource values on a
    /// URL, so a drive unplugged since, or space used since, would otherwise
    /// read as it was.
    private static func fresh(_ url: URL) -> URL {
        URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
    }

    static func anythingExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    static let missingDestinationKey = "Purge can't find this folder. Pick another one."
    static let trashDestinationKey = "This folder is in the Trash. Pick another one."
    static let readOnlyDestinationKey = "Purge can't write to this folder. Pick another one."
    static let notLocalDiskKey = "This folder is on a network or virtual drive, so Purge can't be sure the copy is stored. Pick a folder on a drive connected to this Mac."
    static let unknownSourceDiskKey = "Purge can't tell which disk these files are on, so it can't be sure moving them frees space."
    static let sameDiskKey = "This folder is on the same disk as the files, so moving them frees no space. Pick a folder on another drive."
}
