import Darwin
import Foundation

/// Skip build folders in Time Machine (#560).
///
/// Purge sets the sticky backup exclusion that `tmutil addexclusion` sets on
/// build folders Dev Projects found:
/// only folders a Safe rule in `ProjectArtifactCatalog` names, so nothing that
/// can hold state the user would want back. The mark is metadata on the folder.
/// Nothing is moved or deleted, and no admin password is needed.
///
/// Purge keeps a list of the folders it marked, by device and inode, so turning
/// the switch off takes away only its own marks. A folder the user had already
/// excluded is never listed, and a folder that was replaced since (a fresh
/// `npm install`) is dropped from the list without being touched.
///
/// It doesn't shrink local snapshots, which hold the whole volume.
nonisolated enum BuildFolderBackupExclusion {
    /// The switch in Settings. Off unless the user turns it on.
    static let userDefaultsKey = "skipBuildFoldersInTimeMachine"

    /// One folder Purge marked.
    struct Mark: Codable, Sendable, Equatable {
        let device: UInt64
        let inode: UInt64
        let markedAt: Date
    }

    typealias Ledger = JSONPathStore<Mark>

    /// The list in Purge's Application Support folder (a scratch folder under
    /// the test host).
    static func liveLedger() -> Ledger {
        Ledger(fileName: "backup-exclusions.json")
    }

    // MARK: - Which folders

    /// Whether `artifact` is a folder a Safe catalog rule names for its project:
    /// the project root plus the rule's folder, spelled the same. Check First
    /// rules (`.terraform`, Unity's `Library` and the like) never qualify, nor
    /// does a row shown as Check First, nor a folder whose project has no
    /// lockfile: without one, a restore can't bring back the same versions.
    static func isEligible(_ artifact: ProjectCacheArtifact) -> Bool {
        guard artifact.safetyInfo.level == .safe else { return false }
        switch artifact.reinstallSafety {
        case .reinstallable, .notApplicable: break
        case .missingLockfile: return false
        }
        let path: String = artifact.path.standardizedFileURL.path
        let rules: [ProjectArtifactRule] = ProjectArtifactCatalog.rules(forKind: artifact.kind)
        for rule in rules where rule.level == .safe {
            let expected: URL = artifact.projectRoot.appendingPathComponent(rule.folder, isDirectory: true)
            if expected.standardizedFileURL.path == path { return true }
        }
        return false
    }

    /// The paths of the eligible folders in `artifacts`, once each.
    static func candidatePaths(_ artifacts: [ProjectCacheArtifact]) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for artifact in artifacts where isEligible(artifact) {
            let path = artifact.path.standardizedFileURL.path
            if seen.insert(path).inserted { paths.append(path) }
        }
        return paths
    }

    // MARK: - Marking

    struct MarkResult: Equatable, Sendable {
        /// Folders marked in this pass.
        var marked = 0
        /// Folders on Purge's list after the pass.
        var listed = 0
        /// The list could not be saved.
        var saveFailed = false
        /// The list on disk could not be read, so nothing was marked or written.
        var listUnreadable = false
    }

    /// Marks each folder in `paths` that is a real folder, not a link, and not
    /// already excluded, and lists it. Drops entries whose folder is gone or
    /// was replaced. Blocking: call it off the main actor.
    ///
    /// The list is saved before any mark is set, so a mark is never on disk
    /// without its entry. When that save fails nothing is marked. A list that
    /// can't be read is never written over, since that would lose the marks on
    /// it.
    static func mark(_ paths: [String], ledger: Ledger, now: Date = Date()) -> MarkResult {
        var result = MarkResult()
        guard ledger.fileIsReadable else {
            result.listUnreadable = true
            result.listed = ledger.read { $0.count }
            return result
        }
        let listed = ledger.read { $0 }
        var intended: [String: Mark] = [:]
        for path in paths {
            guard let identity = folderIdentity(path) else { continue }
            if let mark = listed[path], mark.device == identity.device, mark.inode == identity.inode,
               isExcluded(path) == true {
                continue
            }
            // Excluded by the user or another app: theirs, so not listed.
            guard isExcluded(path) == false else { continue }
            intended[path] = Mark(device: identity.device, inode: identity.inode, markedAt: now)
        }
        if !intended.isEmpty {
            let saved = ledger.update { entries in
                for (path, mark) in intended { entries[path] = mark }
                return true
            }
            guard saved else {
                result.saveFailed = true
                result.listed = ledger.read { $0.count }
                return result
            }
        }
        var marked = Set<String>()
        for (path, mark) in intended.sorted(by: { $0.key < $1.key }) {
            guard setExcluded(true, path: path) else { continue }
            // Swapped while it was being marked: take the mark off again.
            guard folderIdentity(path) == Identity(device: mark.device, inode: mark.inode) else {
                _ = setExcluded(false, path: path)
                continue
            }
            marked.insert(path)
        }
        result.marked = marked.count
        // Drops entries for folders that are gone, replaced or unmarked,
        // including any this pass listed but couldn't mark.
        let saved = ledger.update { entries in
            var changed = false
            for (path, mark) in entries where !marked.contains(path) && !stillOurs(path, mark) {
                entries.removeValue(forKey: path)
                changed = true
            }
            return changed
        }
        result.saveFailed = !saved
        result.listed = ledger.read { $0.count }
        return result
    }

    struct ClearResult: Equatable, Sendable {
        /// Marks taken away.
        var cleared = 0
        /// Folders whose mark could not be taken away. They stay listed so a
        /// later try can clear them.
        var failedPaths: [String] = []
        var saveFailed = false
        /// The list on disk could not be read, so nothing was cleared or written.
        var listUnreadable = false
    }

    /// Takes away every mark on Purge's list from a folder that is still the
    /// one Purge marked, and empties the list except for the ones that failed.
    /// A list that can't be read is left alone, so a later try can still use
    /// it. Blocking: call it off the main actor.
    static func clearAll(ledger: Ledger) -> ClearResult {
        var result = ClearResult()
        guard ledger.fileIsReadable else {
            result.listUnreadable = true
            return result
        }
        let listed = ledger.read { $0 }
        var failed: [String: Mark] = [:]
        for (path, mark) in listed.sorted(by: { $0.key < $1.key }) {
            guard stillOurs(path, mark) else { continue }
            if setExcluded(false, path: path) {
                result.cleared += 1
            } else {
                failed[path] = mark
            }
        }
        result.failedPaths = failed.keys.sorted()
        let saved = ledger.update { entries in
            guard entries != failed else { return false }
            entries = failed
            return true
        }
        result.saveFailed = !saved
        return result
    }

    /// How many folders are on the list.
    static func listedCount(ledger: Ledger) -> Int {
        ledger.read { $0.count }
    }

    // MARK: - File system

    struct Identity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    /// The folder's device and inode, by `lstat`, so a link is never followed.
    /// Nil unless `path` is a real folder.
    static func folderIdentity(_ path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    /// Whether the folder at `path` is still the one in `mark`, and still marked.
    static func stillOurs(_ path: String, _ mark: Mark) -> Bool {
        folderIdentity(path) == Identity(device: mark.device, inode: mark.inode) && isExcluded(path) == true
    }

    /// Where the sticky exclusion lives on the item itself: the attribute
    /// `tmutil addexclusion`, `CSBackupSetItemExcluded` and
    /// `isExcludedFromBackup` set, holding the binary plist of
    /// "com.apple.backupd". `tmutil isexcluded` reads a folder marked here as
    /// excluded.
    static let exclusionAttribute = "com.apple.metadata:com_apple_backup_excludeItem"

    private static let exclusionValue: Data = {
        // A string always serializes.
        (try? PropertyListSerialization.data(fromPropertyList: "com.apple.backupd", format: .binary, options: 0)) ?? Data()
    }()

    /// Whether the folder itself carries the exclusion, read from disk. Not
    /// `CSBackupIsItemExcluded`, which also answers for the folders above.
    /// Nil when it can't be read.
    static func isExcluded(_ path: String) -> Bool? {
        if getxattr(path, exclusionAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return true }
        return errno == ENOATTR ? false : nil
    }

    /// Sets or removes the attribute with one call each, never through a link,
    /// then reads it back. Not `setResourceValues` or `CSBackupSetItemExcluded`:
    /// in the test host both left a mark on disk after reporting it gone.
    private static func setExcluded(_ excluded: Bool, path: String) -> Bool {
        let status: Int32
        if excluded {
            guard !exclusionValue.isEmpty else { return false }
            status = exclusionValue.withUnsafeBytes { bytes in
                setxattr(path, exclusionAttribute, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
        } else {
            status = removexattr(path, exclusionAttribute, XATTR_NOFOLLOW)
            if status != 0, errno == ENOATTR { return true }
        }
        return status == 0 && isExcluded(path) == excluded
    }
}
