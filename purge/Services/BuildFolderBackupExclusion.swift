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
        /// Saved before the mark is set, and cleared once Purge's own write
        /// succeeded. While it is set, a mark on the folder may be someone
        /// else's, so clearing never removes it.
        var provisional: Bool? = nil
    }

    typealias Ledger = JSONPathStore<Mark>

    /// The list in Purge's Application Support folder (a scratch folder under
    /// the test host).
    static func liveLedger() -> Ledger {
        ledger(fileName: "backup-exclusions.json")
    }

    /// A list that is never cached as empty or written over when its file
    /// can't be read, since its entries can't be rebuilt.
    static func ledger(fileName: String) -> Ledger {
        Ledger(fileName: fileName, keepsUnreadableFile: true)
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

    /// A folder to mark, with the folder its link check starts from.
    struct Candidate: Hashable, Sendable {
        let path: String
        /// The trusted folder the walk starts from. No folder below it, down to
        /// `path`, may be a link. Home for a project inside it. For one in a
        /// folder added in Settings, the folder above the added one, so the
        /// added folder itself is opened without following a link. Otherwise
        /// the folder above the one that holds the project, so that folder is
        /// checked too.
        let linkBoundary: String
    }

    /// The eligible folders in `artifacts`, once each.
    static func candidates(
        _ artifacts: [ProjectCacheArtifact],
        home: String = DeletionSafetyPolicy.cachedHomePath,
        addedFolders: [String] = ScanFolders.savedSnapshot
    ) -> [Candidate] {
        var seen = Set<String>()
        var result: [Candidate] = []
        for artifact in artifacts where isEligible(artifact) {
            let path = artifact.path.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            let boundary: String
            if PathContainment.isInside(path, home) {
                boundary = home
            } else if let added = addedFolders
                .filter({ PathContainment.isInside(path, $0) })
                .max(by: { $0.utf8.count < $1.utf8.count }) {
                boundary = PathContainment.parentFolder(of: added)
            } else {
                boundary = artifact.projectRoot.standardizedFileURL
                    .deletingLastPathComponent().deletingLastPathComponent().path
            }
            result.append(Candidate(path: path, linkBoundary: boundary))
        }
        return result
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

    /// Marks each candidate that is a real folder with no link on its way from
    /// the candidate's boundary, and not already excluded, and lists it. Drops
    /// entries whose folder is gone, replaced or no longer marked; keeps an
    /// entry whose folder can't be read right now. Blocking: call it off the
    /// main actor.
    ///
    /// The list is saved before any mark is set, so a mark is never on disk
    /// without its entry. When that save fails nothing is marked. A list that
    /// can't be read is never written over, since that would lose the marks on
    /// it.
    /// `beforeWrite` runs for each folder after the list is saved and before
    /// its mark is written. Tests use it to stand in for another app.
    static func mark(
        _ candidates: [Candidate],
        ledger: Ledger,
        now: Date = Date(),
        beforeWrite: (String) -> Void = { _ in }
    ) -> MarkResult {
        var result = MarkResult()
        guard let listed = ledger.reload() else {
            result.listUnreadable = true
            result.listed = ledger.read { $0.count }
            return result
        }
        var intended: [String: Mark] = [:]
        var boundaries: [String: String] = [:]
        for candidate in candidates {
            let path = candidate.path
            // Opened through the boundary, refusing every link on the way,
            // and judged by what was opened, never by the path again.
            let descriptor = openFolder(path, below: candidate.linkBoundary)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            guard let identity = descriptorIdentity(descriptor) else { continue }
            let excluded = isExcluded(descriptor: descriptor)
            if let mark = listed[path], mark.device == identity.device, mark.inode == identity.inode,
               excluded == true {
                continue
            }
            // Excluded by the user or another app: theirs, so not listed.
            guard excluded == false else { continue }
            // Whole seconds, as the list stores them, so the entry compares
            // equal once it is read back.
            let stamp = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            intended[path] = Mark(device: identity.device, inode: identity.inode, markedAt: stamp, provisional: true)
            boundaries[path] = candidate.linkBoundary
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
        var theirs = Set<String>()
        for (path, mark) in intended.sorted(by: { $0.key < $1.key }) {
            beforeWrite(path)
            switch setExcluded(
                true,
                path: path,
                identity: Identity(device: mark.device, inode: mark.inode),
                linkBoundary: boundaries[path]
            ) {
            case .done: marked.insert(path)
            case .alreadyExcluded: theirs.insert(path)
            case .replaced, .failed: break
            }
        }
        result.marked = marked.count
        // Drops entries for folders that are gone, replaced or unmarked,
        // including any this pass listed but couldn't mark, and the ones it
        // listed for a folder someone else marked meanwhile: that mark looks
        // like Purge's own, so its entry must not stay.
        let saved = ledger.update { entries in
            var changed = false
            // Only entries still as this pass saved them. Purge's own write
            // succeeded for `marked`, so those are confirmed.
            for path in marked.union(theirs) {
                guard var entry = entries[path], let mine = intended[path],
                      entry.device == mine.device, entry.inode == mine.inode,
                      entry.provisional == true
                else { continue }
                if marked.contains(path) {
                    entry.provisional = nil
                    entries[path] = entry
                } else {
                    entries.removeValue(forKey: path)
                }
                changed = true
            }
            for (path, mark) in entries where !marked.contains(path) {
                switch ownership(path, mark) {
                case .notOurs:
                    entries.removeValue(forKey: path)
                    changed = true
                case .ours, .unknown:
                    break
                }
            }
            return changed
        }
        result.saveFailed = !saved
        result.listed = ledger.read { $0.count }
        return result
    }

    /// v1.22.0 also marked a `bin` or `obj` beside a lone `.sln`, which can hold
    /// the user's own files, and those then stayed out of backups. Takes the mark
    /// off each listed one that no project file vouches for, so Time Machine
    /// keeps it again, and returns those. Without Full Disk Access it looks only
    /// where a limited scan may; the rest waits for a full one. Blocking: call
    /// it off the main actor.
    static func clearMarksOnUnprovenBuildOutput(
        ledger: Ledger,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        access: () -> ScanAccess
    ) -> Set<String> {
        guard let listed = ledger.reload()?.filter({ ["bin", "obj"].contains(($0.key as NSString).lastPathComponent) }),
              !listed.isEmpty else { return [] }
        let access = access()
        var cleared: [String: Mark] = [:]
        for (path, mark) in listed {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let project = url.deletingLastPathComponent()
            guard access == .full || (PathContainment.isInside(path, home.path)
                      && ProtectedLocations.resolvedStayingInside(path, root: home) != nil),
                  ProtectedLocations.isReadable(url, access: access, home: home),
                  // A folder that can't be listed may still hold a project file.
                  (try? FileManager.default.contentsOfDirectory(atPath: project.path)) != nil,
                  let rules = ProjectArtifactCatalog.rulesByFolderName[url.lastPathComponent],
                  !rules.contains(where: { $0.matchesRoot(project) }),
                  case .ours(let identity) = ownership(path, mark),
                  setExcluded(false, path: path, identity: identity) == .done else { continue }
            cleared[path] = mark
        }
        guard !cleared.isEmpty else { return [] }
        _ = ledger.update { entries in
            for (path, mark) in cleared where entries[path] == mark { entries.removeValue(forKey: path) }
            return true
        }
        return Set(cleared.keys)
    }

    struct ClearResult: Equatable, Sendable {
        /// Marks taken away.
        var cleared = 0
        /// Folders whose mark could not be taken away, whose folder couldn't
        /// be read, or that joined the list on disk while the pass ran. They
        /// stay listed so a later try can clear them.
        var failedPaths: [String] = []
        var saveFailed = false
        /// The list on disk could not be read, so nothing was cleared or written.
        var listUnreadable = false
    }

    /// Takes away every mark on Purge's list from a folder that is still the
    /// one Purge marked, and empties the list except for the ones that failed
    /// or couldn't be read. A list that can't be read is left alone, so a later
    /// try can still use it. Blocking: call it off the main actor.
    static func clearAll(ledger: Ledger) -> ClearResult {
        var result = ClearResult()
        // Read from disk, not the cache, so a list restored since Purge last
        // read it is cleared too.
        guard let listed = ledger.reload() else {
            result.listUnreadable = true
            return result
        }
        var failed: [String: Mark] = [:]
        for (path, mark) in listed.sorted(by: { $0.key < $1.key }) {
            switch ownership(path, mark) {
            case .notOurs:
                continue
            case .unknown:
                failed[path] = mark
            case .ours(let identity):
                switch setExcluded(false, path: path, identity: identity) {
                case .done: result.cleared += 1
                case .replaced: continue
                // Not returned when clearing; kept to be safe.
                case .alreadyExcluded: failed[path] = mark
                case .failed: failed[path] = mark
                }
            }
        }
        result.failedPaths = failed.keys.sorted()
        let saved = ledger.update { entries in
            // Drops only what this pass looked at and dealt with. An entry
            // added or changed on disk since it read the list stays, so a
            // later try can clear it, and is reported with the failures so
            // Settings says one is needed.
            var kept = entries.filter { path, mark in listed[path] != mark }
            kept.merge(failed) { onDisk, _ in onDisk }
            result.failedPaths = kept.keys.sorted()
            guard entries != kept else { return false }
            entries = kept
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

    /// The folder's device and inode, by `lstat`, so a link at `path` itself is
    /// never followed. Nil unless `path` is a real folder. Links above it are
    /// the caller's to refuse.
    static func folderIdentity(_ path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    enum Ownership: Equatable {
        /// The same folder Purge marked, and still marked.
        case ours(Identity)
        /// Gone, replaced, or no longer marked.
        case notOurs
        /// The folder or its mark can't be read right now.
        case unknown
    }

    /// Whether the folder at `path` is still the one in `mark`, and still marked.
    static func ownership(_ path: String, _ mark: Mark) -> Ownership {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .notOurs : .unknown
        }
        let identity = Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              identity == Identity(device: mark.device, inode: mark.inode)
        else { return .notOurs }
        // Marked, but maybe not by Purge: its write never confirmed. Leave the
        // mark; a build folder that skips backups loses nothing.
        let confirmed = mark.provisional != true
        switch isExcluded(path) {
        case true?: return confirmed ? .ours(identity) : .notOurs
        case false?: return .notOurs
        case nil: return .unknown
        }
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

    enum ChangeOutcome: Equatable {
        case done
        /// `path` is no longer the folder that was checked. Nothing was changed.
        case replaced
        /// Only when marking: the mark was already there, set by the user or
        /// another app since the check. Theirs, so nothing was changed.
        case alreadyExcluded
        case failed
    }

    /// Sets or removes the attribute on the folder at `path` only while it is
    /// still `identity`: the folder is opened once, without following a link,
    /// checked by its descriptor, and changed and read back through that same
    /// descriptor, so a folder swapped in after the check is never touched. Not
    /// `setResourceValues` or `CSBackupSetItemExcluded`: in the test host both
    /// left a mark on disk after reporting it gone.
    ///
    /// Marking opens the folder through `linkBoundary`, refusing a link at
    /// every step, so a project swapped for a link after the scan can't lead
    /// the mark outside it. Clearing passes nil and opens the folder itself:
    /// an earlier link can only lead to a different folder, which the identity
    /// check then leaves alone.
    static func setExcluded(
        _ excluded: Bool,
        path: String,
        identity: Identity,
        linkBoundary: String? = nil
    ) -> ChangeOutcome {
        let descriptor = linkBoundary.map { openFolder(path, below: $0) }
            ?? open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .replaced : .failed
        }
        defer { close(descriptor) }
        // A stat that fails proves nothing about the folder, so the entry stays.
        guard let opened = descriptorIdentity(descriptor) else { return .failed }
        guard opened == identity else { return .replaced }
        let status: Int32
        if excluded {
            guard !exclusionValue.isEmpty else { return .failed }
            status = exclusionValue.withUnsafeBytes { bytes in
                // Create only: never take over a mark someone else set.
                fsetxattr(descriptor, exclusionAttribute, bytes.baseAddress, bytes.count, 0, XATTR_CREATE)
            }
        } else {
            status = fremovexattr(descriptor, exclusionAttribute, 0)
            if status != 0, errno == ENOATTR { return .done }
        }
        if status != 0, excluded, errno == EEXIST { return .alreadyExcluded }
        guard status == 0 else { return .failed }
        return isExcluded(descriptor: descriptor) == excluded ? .done : .failed
    }

    /// Opens the folder at `path` one name at a time from `boundary`, with
    /// `O_NOFOLLOW` at every step, so a link anywhere below the boundary is
    /// refused while the folder is opened, not checked beforehand. Returns -1
    /// with `errno` set (`ELOOP` for a link) when it can't. The boundary
    /// itself may be reached through a link (`/var` is one).
    static func openFolder(_ path: String, below boundary: String) -> Int32 {
        // Split by byte, like `PathContainment`, so a name that starts with a
        // combining mark is never joined to the `/` in front of it (#422).
        guard let separator = PathContainment.separatorIndex(after: boundary, in: path) else {
            errno = ENOENT
            return -1
        }
        let names = path.utf8[separator...].split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
        let anchor = String(path[..<separator])
        var descriptor = open(anchor.isEmpty ? "/" : anchor, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return -1 }
        for name in names {
            guard name != "..", name != "." else {
                close(descriptor)
                errno = ENOENT
                return -1
            }
            let next = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let error = errno
            close(descriptor)
            guard next >= 0 else {
                errno = error
                return -1
            }
            descriptor = next
        }
        return descriptor
    }

    static func descriptorIdentity(_ descriptor: Int32) -> Identity? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    /// `isExcluded`, read through an open folder.
    static func isExcluded(descriptor: Int32) -> Bool? {
        if fgetxattr(descriptor, exclusionAttribute, nil, 0, 0, 0) >= 0 { return true }
        return errno == ENOATTR ? false : nil
    }
}
