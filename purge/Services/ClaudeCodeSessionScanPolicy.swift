import Darwin
import Foundation
import os

/// Past Claude Code sessions, one row per project (#597).
///
/// Claude Code keeps every session's transcript in
/// `~/.claude/projects/<slug>/<session id>.jsonl`, with that session's subagents
/// and tool output in a folder of the same name beside it. The project's
/// `memory` folder sits there too and holds notes the user wants to keep.
///
/// Sessions are history and nothing rebuilds them, so:
///
/// - each project is a Check First row of its own, never ticked by default and
///   never part of Clean Safe Items or a scheduled clean;
/// - only a transcript named by a session id, and the folder of the same name
///   beside it, ever move. The project's folder is emptied session by session and
///   never moved itself, so `memory` and anything else in it stays;
/// - a project is offered only when its folder is proven gone and its sessions
///   have rested for a day, or when neither its sessions nor the project itself
///   were used for as long as "Projects count as stale after" says;
/// - a project a Claude Code session, or any process, is working in stays, and so
///   does one with a session file open. When that can't be read it stays too;
/// - `FileDeleter` asks all of it again right before the move, Retry included.
///
/// The slug is the project's path with every character but ASCII letters and
/// digits turned into `-`, so it can't be read back: `a-b` and `a/b` give the
/// same one. The folder comes from the `cwd` the transcripts record. A project
/// with a transcript that names no matching folder is not offered, and when they
/// name several, each has to be gone or unused.
nonisolated enum ClaudeCodeSessionScanPolicy {
    /// Key in `explanations.json`.
    static let explanationKey = "claude-code-sessions"

    /// One row per project, labelled with this prefix and the path of its folder
    /// in `~/.claude/projects`. The label is the row's definition key, so the rows
    /// stay apart.
    static let labelPrefix = "Claude Code Sessions "

    static let projectsRelative = ".claude/projects"
    /// Where Claude Code lists its running sessions, one `<pid>.json` each.
    static let runningRelative = ".claude/sessions"

    /// How long a project's sessions must have rested when its folder is gone. A
    /// session can go on after its worktree was removed.
    static let restTime: TimeInterval = 24 * 60 * 60

    static func projectsFolder(home: String) -> String { "\(home)/\(projectsRelative)" }

    // MARK: Shape

    /// A project's folder by its place and name alone. Claude Code's names start
    /// with `-`, for the path's first `/`.
    static func isProjectPath(_ path: String, home: String) -> Bool {
        guard let name = OldToolVersionScanPolicy.onlyChild(path, of: projectsFolder(home: home)) else { return false }
        return isSlug(name)
    }

    /// The project's folder and the session's id when `path` is a transcript or a
    /// session's own folder by its place and name alone. Nil for `memory` and
    /// every other name, and for anything inside a session's folder.
    static func session(at path: String, home: String) -> (project: String, id: String)? {
        let project = PathContainment.parentFolder(of: path)
        guard isProjectPath(project, home: home),
              let name = OldToolVersionScanPolicy.onlyChild(path, of: project) else { return nil }
        let id = name.hasSuffix(transcriptSuffix) ? String(name.dropLast(transcriptSuffix.count)) : name
        return isSessionID(id) ? (project, id) : nil
    }

    /// Everything of this policy's `evaluate` may allow, by text alone.
    static func isWhitelistedPath(_ path: String, home: String) -> Bool {
        isProjectPath(path, home: home) || session(at: path, home: home) != nil
    }

    static let transcriptSuffix = ".jsonl"

    static func isSlug(_ name: String) -> Bool {
        let bytes = name.utf8
        return bytes.count > 1 && bytes.first == UInt8(ascii: "-") && bytes.allSatisfy {
            isASCIIAlphanumeric($0) || $0 == UInt8(ascii: "-")
        }
    }

    /// A UUID as Claude Code writes it, in lower case.
    static func isSessionID(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard bytes.count == 36 else { return false }
        return bytes.enumerated().allSatisfy { index, byte in
            switch index {
            case 8, 13, 18, 23: byte == UInt8(ascii: "-")
            default: (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
            }
        }
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    /// The name Claude Code gives a project's folder. It works in UTF-16 units, as
    /// JavaScript does. It also shortens very long names and adds a hash, which
    /// this doesn't copy, so such a project matches nothing and isn't offered.
    static func slug(of folder: String) -> String {
        String(decoding: folder.utf16.map { unit -> UInt8 in
            guard let byte = UInt8(exactly: unit), isASCIIAlphanumeric(byte) else { return UInt8(ascii: "-") }
            return byte
        }, as: UTF8.self)
    }

    // MARK: Sessions on disk

    struct Session: Equatable, Sendable {
        let id: String
        let transcript: URL
        /// The session's own folder, when it has one.
        let folder: URL?

        /// In the order they move: the folder first, so a session whose folder
        /// can't move keeps its transcript, and can be retried whole.
        var items: [URL] { [folder, transcript].compactMap { $0 } }
    }

    /// The sessions directly in a project's folder, by id. A transcript counts only
    /// as a regular file, and a folder only as a real one with its transcript
    /// beside it. Nil when the folder is not a real folder or can't be read.
    static func sessions(inProject project: String) -> [Session]? {
        guard OldToolVersionScanPolicy.isRealFolder(project),
              let names = try? FileManager.default.contentsOfDirectory(atPath: project) else { return nil }
        return names.filter { $0.hasSuffix(transcriptSuffix) }.sorted().compactMap { name in
            session(id: String(name.dropLast(transcriptSuffix.count)), inProject: project)
        }
    }

    static func session(id: String, inProject project: String) -> Session? {
        let transcript = "\(project)/\(id)\(transcriptSuffix)"
        let folder = "\(project)/\(id)"
        guard isSessionID(id), OldToolVersionScanPolicy.isRegularFile(transcript) else { return nil }
        return Session(
            id: id,
            transcript: URL(fileURLWithPath: transcript, isDirectory: false),
            folder: OldToolVersionScanPolicy.isRealFolder(folder) ? URL(fileURLWithPath: folder, isDirectory: true) : nil
        )
    }

    /// When anything in the session was last written. Nil when some of it can't be
    /// read, which is never proof that it rested.
    static func lastWritten(_ session: Session) -> Date? {
        guard var latest = modified(session.transcript.path) else { return nil }
        guard let folder = session.folder else { return latest }
        guard let own = modified(folder.path) else { return nil }
        latest = max(latest, own)
        var failed = false
        guard let walk = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in failed = true; return false }
        ) else { return nil }
        for case let entry as URL in walk {
            guard let date = modified(entry.path) else { return nil }
            latest = max(latest, date)
        }
        return failed ? nil : latest
    }

    private static func modified(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    // MARK: The folder a transcript names

    private static let edgeBytes = 256 * 1024
    private static let blockBytes = 4 * 1024 * 1024
    /// Longer than any path as JSON, so a `cwd` cut off at the end of one read is
    /// whole in the next.
    private static let overlapBytes = 16 * 1024
    private static let cwdKey = Array(#""cwd":""#.utf8)

    /// Hands `visit` each folder in a transcript whose slug is `slug`, once. True
    /// when the whole file was read and `visit` accepted every one of them.
    ///
    /// A session can start in one folder and go on in another, such as a worktree
    /// it made, and Claude Code then moves its transcript. So the first `cwd` is
    /// often another project's, and one session can name two folders that share a
    /// slug, `a-b` and `a/b`. The whole file is read for that. The start and the
    /// end come first, which found a folder in 88 of 89 transcripts on one Mac, so
    /// a project still in use is settled without reading the rest.
    static func visitFolders(
        inTranscript path: String, slug: String, isCancelled: () -> Bool = { false }, visit: (String) -> Bool
    ) -> Bool {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        let size = Int(info.st_size)
        // The text between the quotes, as written, so the thousands of lines that
        // repeat one folder are decoded once.
        var seen = Set<Data>()
        func read(at offset: Int, count: Int) -> Bool {
            visitFolders(in: descriptor, at: offset, count: count, slug: slug, seen: &seen, visit: visit)
        }

        guard read(at: 0, count: edgeBytes) else { return false }
        guard size > edgeBytes else { return true }
        guard read(at: max(0, size - edgeBytes), count: edgeBytes) else { return false }
        var offset = edgeBytes - overlapBytes
        while offset < size {
            guard !isCancelled(), read(at: offset, count: blockBytes) else { return false }
            offset += blockBytes - overlapBytes
        }
        return true
    }

    /// False when `visit` refused a folder, or the bytes couldn't be read.
    private static func visitFolders(
        in descriptor: Int32, at offset: Int, count: Int, slug: String, seen: inout Set<Data>, visit: (String) -> Bool
    ) -> Bool {
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let read = buffer.withUnsafeMutableBytes {
                pread(descriptor, $0.baseAddress! + filled, count - filled, off_t(offset + filled))
            }
            if read < 0, errno == EINTR { continue }
            guard read >= 0 else { return false }
            if read == 0 { break }
            filled += read
        }
        return buffer.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            var position = 0
            while position < filled,
                  let hit = memmem(base + position, filled - position, cwdKey, cwdKey.count) {
                let start = base.distance(to: UnsafeRawPointer(hit)) + cwdKey.count
                var end = start
                while end < filled, bytes[end] != UInt8(ascii: "\"") {
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                // Cut off by the end of this read. The next one has it whole.
                guard end < filled else { return true }
                position = end
                let raw = Data(bytes[start..<end])
                guard seen.insert(raw).inserted, let folder = absoluteFolder(json: raw),
                      self.slug(of: folder) == slug else { continue }
                guard visit(folder) else { return false }
            }
            return true
        }
    }

    /// A path from inside a JSON string, or nil when it is not a plain absolute one.
    private static func absoluteFolder(json raw: Data) -> String? {
        let quoted = Data("\"".utf8) + raw + Data("\"".utf8)
        guard let path = (try? JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed)) as? String,
              path.hasPrefix("/"), path.utf8.count > 1, !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    // MARK: What is running

    struct RunningSession: Equatable, Sendable {
        let id: String?
        let folder: String
    }

    /// What the machine is doing, read once for a scan. Nil for a list that could
    /// not be read, and then nothing is offered.
    struct Live: Sendable {
        var sessions: [RunningSession]?
        var workingDirectories: Set<String>?
        /// `lsof -F pcn` output.
        var openFiles: String?
    }

    struct Context: Sendable {
        var live: @Sendable (_ home: String) -> Live
        var excludedPaths: @Sendable () -> Set<String>
        var staleDays: @Sendable () -> Int
        var now: @Sendable () -> Date = { Date() }
        var shares: @Sendable () -> Set<String> = { AppFolders.nonLocalMountPaths() }

        static let current = Context(
            live: { home in
                Live(
                    sessions: runningSessions(home: home),
                    workingDirectories: ProcessWorkingDirectories.allDirectoriesIfReadable(),
                    openFiles: OpenFileCheck.liveListing()
                )
            },
            excludedPaths: { ExcludedPathsStore.allExcludedPaths() },
            staleDays: { DevToolsStalenessOption.currentThresholdDays() }
        )
    }

    /// The Claude Code sessions running now, from `~/.claude/sessions/<pid>.json`.
    /// An entry whose process is gone counts for nothing. Empty when there is no
    /// such folder, as with older versions. Nil when it can't be read, or a running
    /// process's entry can't be: which project it works in is then not known.
    static func runningSessions(
        home: String,
        isRunning: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
    ) -> [RunningSession]? {
        let folder = "\(home)/\(runningRelative)"
        var info = stat()
        guard lstat(folder, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? [] : nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        var result: [RunningSession] = []
        for name in names where name.hasSuffix(".json") {
            guard let pid = pid_t(name.dropLast(5)), pid > 0, isRunning(pid) else { continue }
            guard let data = RegularFile.contents(atPath: "\(folder)/\(name)") else {
                // The session ended while the list was read.
                if EditorWorkspaceStoragePolicy.isConfirmedMissing("\(folder)/\(name)") { continue }
                return nil
            }
            guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let cwd = fields["cwd"] as? String else { return nil }
            result.append(RunningSession(id: fields["sessionId"] as? String, folder: cwd))
        }
        return result
    }

    // MARK: Judging a project

    enum Part: Hashable, CaseIterable, Sendable {
        /// The project's folder is no longer on this Mac.
        case folderGone
        /// The folder is here, and nothing in it was used lately.
        case unused
    }

    struct Facts: Equatable, Sendable {
        /// The project's folder, as its transcripts name it.
        let folder: String
        var sessionCount: Int
        var lastUsed: Date
        let part: Part
    }

    enum Refusal: Error, Equatable {
        /// It doesn't meet the rules, or no longer does.
        case notOffered
        case inUse
        /// Purge couldn't check what is using it.
        case unavailable
    }

    /// Whether a project may be offered or moved now, read from disk. The cheap
    /// reads come first: most projects were used today and cost one listing.
    static func judge(
        _ project: String,
        home: String,
        access: ScanAccess,
        context: Context,
        live: () -> Live,
        isCancelled: () -> Bool = { false }
    ) -> Result<(facts: Facts, found: Found), Refusal> {
        guard isProjectPath(project, home: home),
              mayTouch(project, home: home, context: context),
              let sessions = sessions(inProject: project), !sessions.isEmpty else { return .failure(.notOffered) }

        let now = context.now()
        let rested = now.addingTimeInterval(-restTime)
        var lastUsed = Date.distantPast
        for session in sessions {
            guard let written = lastWritten(session), written < rested else { return .failure(.notOffered) }
            lastUsed = max(lastUsed, written)
        }

        // "Show all" is 0 days. Like Leftovers, sessions keep a 30-day floor.
        let days = max(context.staleDays(), OrphanLeftoverScanPolicy.minimumStaleDaysFloor)
        let cutoff = now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        let slug = (project as NSString).lastPathComponent
        var folders: [String: EditorWorkspaceStoragePolicy.Presence] = [:]
        for session in sessions {
            var namesFolder = false
            let isSettled = visitFolders(inTranscript: session.transcript.path, slug: slug, isCancelled: isCancelled) { folder in
                namesFolder = true
                guard folders[folder] == nil else { return true }
                let presence = presence(of: folder, access: access, home: homeURL, shares: context.shares)
                folders[folder] = presence
                // Stops at the first folder that settles it, before the rest is read.
                return presence == .gone || (presence == .here && lastUsed < cutoff)
            }
            guard isSettled, namesFolder, !isCancelled() else { return .failure(.notOffered) }
        }

        let found = Found(sessions: sessions, folders: folders, cutoff: cutoff)
        if case .failure(let refusal) = check(project, found, home: home, access: access, context: context, live: live) {
            return .failure(refusal)
        }

        let gone = folders.values.allSatisfy { $0 == .gone }
        // One folder unless two share the slug. Then a folder that is here names it.
        let named = folders.filter { gone || $0.value == .here }.keys.sorted().first ?? ""
        return .success((Facts(
            folder: named, sessionCount: sessions.count, lastUsed: lastUsed, part: gone ? .folderGone : .unused
        ), found))
    }

    /// What reading the transcripts gave.
    struct Found: Equatable, Sendable {
        let sessions: [Session]
        /// Every folder the transcripts name for the project, since two paths can
        /// share a slug, and whether each was gone or here.
        let folders: [String: EditorWorkspaceStoragePolicy.Presence]
        /// The project must be unused since.
        let cutoff: Date
    }

    /// Everything about a project that can change after its transcripts were read:
    /// where its folders are, what is using it, and whether it was worked on. The
    /// scan asks this, and so does the clean right before each session moves, so
    /// the two can't drift apart.
    private static func check(
        _ project: String, _ found: Found, home: String, access: ScanAccess, context: Context, live: () -> Live
    ) -> Result<Void, Refusal> {
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        guard mayTouch(project, home: home, context: context),
              // The same as when it was read. A drive that went away since turns
              // "gone" into "can't tell".
              found.folders.allSatisfy({
                  presence(of: $0.key, access: access, home: homeURL, shares: context.shares) == $0.value
              }) else { return .failure(.notOffered) }

        let read = live()
        if case .failure(let refusal) = checkNotInUse(
            project, sessions: found.sessions, folders: Set(found.folders.keys), live: read
        ) { return .failure(refusal) }

        for (folder, presence) in found.folders where presence == .here {
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            // Home, or a folder above it, holds everything else on the Mac, so
            // Purge can't say it is unused. Nor for a link, whose files the walk
            // doesn't follow, or for anything the walk couldn't read.
            guard !PathContainment.isSameOrInside(home.lowercased(), folder.lowercased()),
                  OldToolVersionScanPolicy.isRealFolder(folder),
                  ProjectActivityPolicy.activity(
                    since: found.cutoff, projectRoot: root, artifactPaths: [], access: access, home: homeURL, needsProof: true
                  ) == .none else { return .failure(.notOffered) }
            // The processes, by the folder's real path too, and git's locks.
            if ProjectActivityPolicy.isInUse(
                projectRoot: root, live: .init(workingDirectories: read.workingDirectories ?? []),
                access: access, home: homeURL, needsProof: true
            ) { return .failure(.inUse) }
        }
        return .success(())
    }

    /// Reached through no link, with nothing the user excluded in it.
    private static func mayTouch(_ project: String, home: String, context: Context) -> Bool {
        !PathContainment.reachesThroughLink(project, home: home)
            && !VNProjectScanPolicy.holdsExclusion(project, excluded: context.excludedPaths())
    }

    /// Fails when something uses the project or its sessions, by lists already read,
    /// or when one of the lists couldn't be read.
    private static func checkNotInUse(
        _ project: String, sessions: [Session], folders: Set<String>, live: Live
    ) -> Result<Void, Refusal> {
        guard let running = live.sessions, let directories = live.workingDirectories, let openFiles = live.openFiles else {
            return .failure(.unavailable)
        }
        let ids = Set(sessions.map(\.id))
        for session in running {
            if let id = session.id, ids.contains(id) { return .failure(.inUse) }
            if folders.contains(where: { isSameOrInside(session.folder, $0) }) { return .failure(.inUse) }
        }
        if directories.contains(where: { directory in folders.contains { isSameOrInside(directory, $0) } }) {
            return .failure(.inUse)
        }
        let spellings = Set(OpenFileCheck.spellings(of: URL(fileURLWithPath: project, isDirectory: true)))
        // purgemac.com's safety page quotes this line.
        guard OpenFileCheck.holders(in: openFiles, folders: spellings).isEmpty else { return .failure(.inUse) }
        return .success(())
    }

    /// Ignores case, like the default APFS volume. On a case-sensitive one this
    /// only errs toward keeping a project.
    private static func isSameOrInside(_ path: String, _ root: String) -> Bool {
        PathContainment.isSameOrInside(path.lowercased(), root.lowercased())
    }

    /// `EditorWorkspaceStoragePolicy.presence`, plus one case it can't settle: a
    /// removed worktree in `<repository>/.claude/worktrees`. With the last one
    /// gone that folder is empty, which reads like the empty mount point of an
    /// absent drive. While the repository it belongs to is here, it isn't one.
    static func presence(
        of folder: String, access: ScanAccess, home: URL, shares: () -> Set<String>
    ) -> EditorWorkspaceStoragePolicy.Presence {
        func ask(_ path: String) -> EditorWorkspaceStoragePolicy.Presence {
            EditorWorkspaceStoragePolicy.presence(
                of: URL(fileURLWithPath: path, isDirectory: true), access: access, home: home, shares: shares
            )
        }
        let presence = ask(folder)
        guard presence == .unknown, let worktree = worktree(folder), ask(worktree.repository) == .here,
              EditorWorkspaceStoragePolicy.isConfirmedMissing(folder) else { return presence }
        var repository = stat()
        var git = stat()
        guard lstat(worktree.repository, &repository) == 0, (repository.st_mode & S_IFMT) == S_IFDIR,
              lstat("\(worktree.repository)/.git", &git) == 0 else { return .unknown }
        // Real folders on the repository's own disk, or not there at all.
        for step in ["\(worktree.repository)/.claude", "\(worktree.repository)/\(AgentWorktreeScanPolicy.projectRelativeRoot)"] {
            var info = stat()
            if lstat(step, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_dev == repository.st_dev else { return .unknown }
            } else if !EditorWorkspaceStoragePolicy.isConfirmedMissing(step) {
                return .unknown
            }
        }
        return .gone
    }

    /// The repository and name when `folder` is one of Claude Code's worktrees.
    static func worktree(_ folder: String) -> (repository: String, name: String)? {
        guard let range = folder.range(of: "/\(AgentWorktreeScanPolicy.projectRelativeRoot)/", options: .backwards) else { return nil }
        let name = String(folder[range.upperBound...])
        let repository = String(folder[..<range.lowerBound])
        guard !name.isEmpty, !name.contains("/"), !repository.isEmpty else { return nil }
        return (repository, name)
    }

    // MARK: Scan

    /// One row per project that may be offered, with the project's folder in
    /// `~/.claude/projects` as its path.
    static func definitions(
        home: URL,
        access: ScanAccess,
        context: Context = .current,
        isCancelled: () -> Bool = { false }
    ) -> [(label: String, paths: [URL])] {
        let homePath = home.standardizedFileURL.path
        let root = projectsFolder(home: homePath)
        guard ProtectedLocations.isReadable(URL(fileURLWithPath: root, isDirectory: true), access: access, home: home),
              !PathContainment.reachesThroughLink(root, home: homePath),
              let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        // Read when the first project needs it, and once for all of them.
        var shared: Live?
        func live() -> Live {
            if let shared { return shared }
            var read = context.live(homePath)
            read.openFiles = read.openFiles.map(linesAboutSessions)
            shared = read
            return read
        }
        var rows: [(label: String, paths: [URL])] = []
        for name in names.filter(isSlug).sorted() {
            guard !isCancelled() else { return [] }
            let project = "\(root)/\(name)"
            guard case .success(let (facts, _)) = judge(
                project, home: homePath, access: access, context: context, live: live, isCancelled: isCancelled
            ) else { continue }
            record(facts, ofProject: project)
            rows.append((labelPrefix + project, [URL(fileURLWithPath: project, isDirectory: true)]))
        }
        return rows
    }

    /// An `lsof -F pcn` listing without the names outside `~/.claude/projects`, so
    /// each project doesn't go through every open file on the Mac.
    static func linesAboutSessions(_ listing: String) -> String {
        listing.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { $0.first != "n" || $0.contains("/\(projectsRelative)/") }
            .joined(separator: "\n")
    }

    /// The bytes a clean of this project moves: its sessions and nothing else.
    static func sizeBytes(ofProject project: String) -> Int64 {
        FileDeleter.contentsEntrySizes((sessions(inProject: project) ?? []).flatMap(\.items)).values.reduce(0, +)
    }

    /// What a clean that didn't take every session left.
    enum Remaining: Equatable, Sendable {
        case sessions(sizeBytes: Int64, count: Int, lastUsed: Date)
        case none
        /// Sessions may be left. The folder, or a transcript in it, can't be read.
        case unreadable
    }

    /// For the project's row. Reads the disk, so never on the main thread.
    ///
    /// Size, count and day have to be of the same sessions, and a Retry can take
    /// one while they are read. Two sessions can also share a file, whose bytes
    /// go to the first, so leaving out the size of one that went isn't enough.
    /// The sessions are looked at before and after they are measured, and the
    /// answer counts only when both looks agree. After a few tries that didn't,
    /// the row keeps what it had. `measure` is for tests.
    static func remaining(
        inProject project: String,
        measure: ([URL], inout Set<URL>) -> [URL: Int64] = { FileDeleter.contentsEntrySizes($0, unreadable: &$1) }
    ) -> Remaining {
        for _ in 0..<3 {
            let look = look(atProject: project)
            guard case .sessions(let sessions) = look else { return look == .none ? .none : .unreadable }
            var unreadable = Set<URL>()
            let sizes = measure(sessions.flatMap(\.session.items), &unreadable)
            guard unreadable.isEmpty, self.look(atProject: project) == look else { continue }
            return .sessions(
                sizeBytes: sizes.values.reduce(0, +), count: sessions.count, lastUsed: sessions.map(\.written).max() ?? .distantPast
            )
        }
        return .unreadable
    }

    private struct DatedSession: Equatable {
        let session: Session
        let written: Date
    }

    private enum Look: Equatable {
        /// At least one.
        case sessions([DatedSession])
        case none
        case unreadable
    }

    /// The sessions in a project now, each with the day it was last written.
    private static func look(atProject project: String) -> Look {
        guard let listed = sessions(inProject: project) else {
            return EditorWorkspaceStoragePolicy.isConfirmedMissing(project) ? .none : .unreadable
        }
        var dated: [DatedSession] = []
        for session in listed {
            if let written = lastWritten(session) {
                dated.append(DatedSession(session: session, written: written))
            } else if !EditorWorkspaceStoragePolicy.isConfirmedMissing(session.transcript.path) {
                return .unreadable
            }
        }
        if !dated.isEmpty { return .sessions(dated) }
        // A folder can be listed while nothing in it can be looked at.
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: project) else { return .unreadable }
        let isUnclear = names.contains { name in
            guard name.hasSuffix(transcriptSuffix), isSessionID(String(name.dropLast(transcriptSuffix.count))) else { return false }
            let path = "\(project)/\(name)"
            var info = stat()
            return lstat(path, &info) != 0 && !EditorWorkspaceStoragePolicy.isConfirmedMissing(path)
        }
        return isUnclear ? .unreadable : .none
    }

    static func projectPath(inLabel label: String) -> String? {
        guard label.hasPrefix(labelPrefix) else { return nil }
        let path = String(label.dropFirst(labelPrefix.count))
        return path.hasPrefix("/") ? path : nil
    }

    // MARK: Text

    /// What the last scan found out about each project, for the views, which ask
    /// on every render.
    private static let facts = OSAllocatedUnfairLock<[String: Facts]>(initialState: [:])

    static func facts(ofProject path: String) -> Facts? {
        facts.withLock { $0[path] }
    }

    static func record(_ found: Facts, ofProject path: String) {
        facts.withLock { $0[path] = found }
    }

    /// `safety-fixes`, or `safety-fixes (purge)` for a worktree of `purge`.
    static func displayName(ofFolder folder: String) -> String {
        guard let worktree = worktree(folder) else { return (folder as NSString).lastPathComponent }
        return "\(worktree.name) (\((worktree.repository as NSString).lastPathComponent))"
    }

    /// "3 sessions, last one Dec 20, 2026".
    static func detail(of facts: Facts) -> String {
        let day = facts.lastUsed.formatted(date: .abbreviated, time: .omitted)
        return String(localized: "\(facts.sessionCount) sessions, last one \(day)")
    }

    /// The row's text. The level is Check First here, whatever the entry in
    /// `explanations.json` says: a conversation is never Safe.
    static func safetyInfo(forProject path: String) -> SafetyInfo {
        let base = SafetyInfo.fromExplanationDatabase(key: explanationKey, friendlyFallback: labelPrefix + path)
        let name = facts(ofProject: path).map { displayName(ofFolder: $0.folder) } ?? shortName(ofProject: path)
        return SafetyInfo(
            level: .medium,
            headline: String(localized: "Claude Code Sessions in \(name)"),
            explanation: base.explanation,
            recoverySteps: base.recoverySteps,
            reinstallCommand: nil
        )
    }

    /// The best name the slug alone gives: a worktree's own name, else the slug
    /// without the home folder in front. Cleanup History keeps only the path.
    static func shortName(ofProject path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> String {
        let name = (path as NSString).lastPathComponent
        if let range = name.range(of: "--claude-worktrees-", options: .backwards), range.upperBound < name.endIndex {
            return String(name[range.upperBound...])
        }
        let homeSlug = slug(of: home) + "-"
        guard name.hasPrefix(homeSlug), name.count > homeSlug.count else { return name }
        return String(name.dropFirst(homeSlug.count))
    }

    /// For Cleanup History, which would otherwise show the slug or a session's id.
    /// Nil for any other path.
    static func historyTitle(path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> String? {
        let project = isProjectPath(path, home: home) ? path : session(at: path, home: home)?.project
        return project.map { String(localized: "Claude Code Sessions in \(shortName(ofProject: $0, home: home))") }
    }

    // MARK: Gate

    /// For `isOfferedForCleanup`. False for every path that isn't this policy's. A
    /// project must still hold a session, and a session its transcript. Whether the
    /// project may go at all is `moveRefusal`'s to say, since that reads
    /// transcripts and `lsof` and this runs on the main thread for the on-screen
    /// filter, which may reuse an answer from the last few seconds.
    static func refusesDeletion(
        _ url: URL,
        home: String = DeletionSafetyPolicy.cachedHomePath,
        reuseRecentRead: Bool = Thread.isMainThread
    ) -> Bool {
        let path = url.standardizedFileURL.path
        guard isWhitelistedPath(path, home: home) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if reuseRecentRead, let recent = recentAnswers.withLock({ $0[path] }),
           now - recent.at < DeletionSafetyPolicy.linkReadLifetime { return recent.refuses }
        let refuses = if let session = session(at: path, home: home) {
            self.session(id: session.id, inProject: session.project)?.items.contains { $0.path == path } != true
        } else {
            sessions(inProject: path)?.isEmpty ?? true
        }
        recentAnswers.withLock {
            if $0.count >= 1_000 { $0.removeAll(keepingCapacity: true) }
            $0[path] = (now, refuses)
        }
        return refuses
    }

    private static let recentAnswers = OSAllocatedUnfairLock<[String: (at: TimeInterval, refuses: Bool)]>(initialState: [:])

    /// What `FileDeleter` may move, and what `refusalNow` looks at again.
    struct Cleared: Sendable {
        let project: String
        /// The ones to move. A Retry has one of the project's.
        let sessions: [Session]
        let found: Found
    }

    /// What `FileDeleter` may move for `url` now, or why nothing may, as a
    /// localization key for the skipped row. A project gives all its sessions and
    /// one session's path, which a Retry has, gives that session. Every rule is
    /// read again, for the whole project either way.
    static func sessionsToMove(
        _ url: URL, home: String, access: ScanAccess, context: Context = .current
    ) -> Result<Cleared, MoveRefusal> {
        let path = url.standardizedFileURL.path
        let one = session(at: path, home: home)
        let project = one?.project ?? path
        switch judge(project, home: home, access: access, context: context, live: { context.live(home) }) {
        case .failure(let refusal): return .failure(MoveRefusal(refusal))
        case .success(let (_, found)):
            let picked = found.sessions.filter { one == nil || $0.id == one?.id }
            guard !picked.isEmpty else { return .failure(MoveRefusal(.notOffered)) }
            return .success(Cleared(project: project, sessions: picked, found: found))
        }
    }

    struct MoveRefusal: Error, Equatable {
        let reasonKey: String

        init(_ refusal: Refusal) {
            reasonKey = switch refusal {
            case .notOffered: ClaudeCodeSessionScanPolicy.skippedReasonKey
            case .inUse: BuildCacheInUseCheck.inUseReasonKey
            case .unavailable: BuildCacheInUseCheck.unavailableReasonKey
            }
        }
    }

    static let skippedReasonKey = "This file was skipped for safety"

    /// Asked right before each session moves. Sizing and moving the others takes
    /// time, and in it Claude Code can start in the project, someone can save a
    /// file there, or its folder can come back. All of `check` runs again for every
    /// session. Nil when the project may still go.
    static func refusalNow(_ cleared: Cleared, home: String, access: ScanAccess, context: Context) -> MoveRefusal? {
        guard case .failure(let refusal) = check(
            cleared.project, cleared.found, home: home, access: access, context: context, live: { context.live(home) }
        ) else { return nil }
        return MoveRefusal(refusal)
    }

    /// Whether nothing in this one session was written since it rested.
    static func hasRested(_ session: Session, context: Context) -> Bool {
        guard let written = lastWritten(session) else { return false }
        return written < context.now().addingTimeInterval(-restTime)
    }
}
