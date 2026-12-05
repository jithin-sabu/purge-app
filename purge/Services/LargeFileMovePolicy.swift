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
        isReadOnly: (URL) -> Bool = Self.isReadOnlyVolume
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
        if isReadOnly(real) || access(real.path, W_OK) != 0 {
            return readOnlyDestinationKey
        }
        // A copy on the same disk frees nothing, and a copy inside a folder
        // being moved would be moved with it.
        guard let destinationVolume = volumeID(real) else { return missingDestinationKey }
        for source in sources {
            // The nearest folder that exists, so a file whose folder is gone
            // still counts as on its disk, never as on no disk.
            let folder = nearestExistingFolder(above: source)
            guard let sourceVolume = volumeID(folder) else { continue }
            if sourceVolume == destinationVolume { return sameDiskKey }
        }
        return nil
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
    /// name. A link would be copied as a link and free nothing, and trashing
    /// one name of a hard-linked file frees nothing either.
    static func isMovableFile(_ file: URL) -> Bool {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1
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
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// The drive's name as Finder shows it, such as "Backup Drive".
    static func volumeName(of folder: URL) -> String? {
        let values = try? folder.resourceValues(forKeys: [.volumeLocalizedNameKey])
        return values?.volumeLocalizedName
    }

    static func volumeIdentifier(_ url: URL) -> AnyHashable? {
        let values = try? url.resourceValues(forKeys: [.volumeIdentifierKey])
        return (values?.volumeIdentifier as? NSObject).map(AnyHashable.init)
    }

    static func isReadOnlyVolume(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly ?? true
    }

    static func anythingExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    static let missingDestinationKey = "Purge can't find this folder. Pick another one."
    static let trashDestinationKey = "This folder is in the Trash. Pick another one."
    static let readOnlyDestinationKey = "Purge can't write to this folder. Pick another one."
    static let sameDiskKey = "This folder is on the same disk as the files, so moving them frees no space. Pick a folder on another drive."
}
