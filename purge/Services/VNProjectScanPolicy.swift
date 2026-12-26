import Darwin
import Foundation

/// Projects in the VN video editor (#591).
///
/// VN keeps each project in its own container, in
/// `Data/Documents/FRVideoEditor/Draft/<number>`, and copies the clips a project
/// uses into it. A finished project stays there until the user deletes it in VN.
/// Measured on one Mac on 2026-12-22: 18.7 GB in one project, 0.4 GB of caches.
///
/// A project is the user's own work and nothing rebuilds it, so:
///
/// - each project is a Check First row of its own in App Caches, never ticked
///   by default and never part of Clean Safe Items or a scheduled clean;
/// - only a numbered folder directly in `Draft` counts, reached through no link,
///   with VN's `brief.json` in it. Never `Draft` itself, nothing inside a
///   project, and nothing else in the container. VN's material folders
///   (`MaterialMacOS`) are left out because Purge can't tell which project
///   still uses a clip there;
/// - nothing moves while VN is open, or while any process has a file in the
///   project open. The confirm sheet offers to quit VN;
/// - a folder the user excluded inside the project keeps the whole project;
/// - the folder must be the one the user picked. VN can reuse the number of a
///   deleted project, so the scan reads the folder's identity and the move
///   compares it, Retry included. A path that comes without one is refused, so no
///   clean that isn't picked by hand can move a project.
///
/// A project has no title in `brief.json`. VN's own list shows a date where a name
/// would be, and the row does the same.
nonisolated enum VNProjectScanPolicy {
    /// Key in `explanations.json`.
    static let explanationKey = "vn-project"
    /// `CacheLocation.folderName` of a project row, and the entry's alias.
    static let folderName = "VN Project"

    /// The Mac app from the App Store. Its container has the same name.
    static let bundleID = "maccatalyst.com.frontrow.vlog"

    /// The folders from home to `Draft`.
    static let draftsRelative = "Library/Containers/\(bundleID)/Data/Documents/FRVideoEditor/Draft"

    static let briefName = "brief.json"
    /// `brief.json` was under 4 KB in both projects seen. Anything this big is not one.
    static let briefSizeLimit = 4 * 1024 * 1024

    static func draftsFolder(home: String) -> String { "\(home)/\(draftsRelative)" }

    // MARK: Shape

    /// Whether `path` is a project folder by its place and name alone: a plain
    /// number directly in `Draft`. False for `Draft`, for everything inside a
    /// project, and for VN's `config` beside them.
    static func isProjectPath(_ path: String, home: String) -> Bool {
        guard let name = OldToolVersionScanPolicy.onlyChild(path, of: draftsFolder(home: home)) else { return false }
        return isProjectName(name)
    }

    static func isProjectName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 18 && name.utf8.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    // MARK: What a project says about itself

    struct Facts: Equatable, Sendable {
        var edited: Date?
        var clips: Int?
    }

    /// The project's own `brief.json`, or nil when the folder isn't a project:
    /// the file is missing, a link, too big, or not a JSON object. A field that is
    /// missing or odd is nil, and the project still counts.
    static func facts(ofProject path: String) -> Facts? {
        guard let data = briefData("\(path)/\(briefName)"),
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return Facts(
            edited: date(fields["lastModifiedTimeMs"]),
            clips: number(fields["clipCount"]).flatMap { $0 >= 0 && $0 < 100_000 ? Int($0) : nil }
        )
    }

    /// The file's bytes, read through one descriptor, so what is checked is what
    /// is read. Never follows a link, never waits on a pipe, and never reads
    /// more than the limit, even when the file grows meanwhile.
    private static func briefData(_ path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= briefSizeLimit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer[..<count])
            guard data.count <= briefSizeLimit else { return nil }
        }
    }

    private static func number(_ value: Any?) -> Double? {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Milliseconds since 1970. A time before 2015, when VN did not exist, or far
    /// ahead of now is not one.
    private static func date(_ value: Any?) -> Date? {
        guard let milliseconds = number(value) else { return nil }
        let date = Date(timeIntervalSince1970: milliseconds / 1000)
        guard date.timeIntervalSince1970 > 1_420_070_400, date.timeIntervalSinceNow < 7 * 24 * 60 * 60 else { return nil }
        return date
    }

    // MARK: Gate

    /// Whether the folder is a project as VN writes it: real, with a regular
    /// `brief.json`. Two `lstat`s, so the main-thread filter can ask it.
    /// `DeletionSafetyPolicy.shapeLinkRefusesDeletion` refuses a link above it.
    static func isProject(_ path: String, home: String) -> Bool {
        isProjectPath(path, home: home)
            && OldToolVersionScanPolicy.isRealFolder(path)
            && OldToolVersionScanPolicy.isRegularFile("\(path)/\(briefName)")
    }

    /// For `isOfferedForCleanup`. False for every path that isn't shaped like a
    /// project. The on-screen filter asks on the main thread on every scan flush,
    /// so there it takes the scan's own answer from the last few seconds instead
    /// of reading VN's container again. A move asks off the main thread and
    /// always reads it.
    static func refusesDeletion(
        _ url: URL,
        home: String = DeletionSafetyPolicy.cachedHomePath,
        reuseRecentRead: Bool = Thread.isMainThread
    ) -> Bool {
        let path = url.standardizedFileURL.path
        guard isProjectPath(path, home: home) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if reuseRecentRead {
            recentLock.lock()
            let recent = recentAnswers[path]
            recentLock.unlock()
            if let recent, now - recent.at < DeletionSafetyPolicy.linkReadLifetime { return recent.refuses }
        }
        let refuses = !isProject(path, home: home)
        recentLock.lock()
        if recentAnswers.count >= 1_000 { recentAnswers.removeAll(keepingCapacity: true) }
        recentAnswers[path] = (now, refuses)
        recentLock.unlock()
        return refuses
    }

    private static let recentLock = NSLock()
    private nonisolated(unsafe) static var recentAnswers: [String: (at: TimeInterval, refuses: Bool)] = [:]

    struct Context: Sendable {
        var isVNRunning: @Sendable () -> Bool
        var openFiles: OpenFileCheck.Lister
        var excludedPaths: @Sendable () -> Set<String>

        static func current() -> Context {
            Context(
                isVNRunning: { DeletionSafetyPolicy.isAppRunning(bundleID: VNProjectScanPolicy.bundleID) },
                openFiles: OpenFileCheck.liveListing,
                excludedPaths: { ExcludedPathsStore.allExcludedPaths() }
            )
        }
    }

    /// Why a project can't move now, as a localization key, or nil when it may.
    /// `FileDeleter` asks this right before the move and shows the answer on the
    /// skipped row, so the reason is always the one that stopped it. Every rule is
    /// read again: the folder is the one the user picked (`reviewed`), VN is
    /// closed, and nothing in the project is open. When the open files can't be
    /// read the project stays. `lsof` lists only the user's own processes, so a file
    /// another account has open is not seen. Nil for every other path, which other
    /// rules judge.
    static func moveRefusal(
        _ url: URL,
        reviewed: TrashedCopy.Identity?,
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        context: Context? = nil
    ) -> String? {
        let path = url.standardizedFileURL.path
        guard isProjectPath(path, home: home) else { return nil }
        let context = context ?? .current()
        guard isProject(path, home: home),
              !PathContainment.containsSymlinkComponent(url, home: home),
              let reviewed, TrashedCopy.Identity(at: url) == reviewed,
              !holdsExclusion(path, excluded: context.excludedPaths()) else { return skippedReasonKey }
        if context.isVNRunning() { return BuildCacheInUseCheck.inUseReasonKey }
        switch OpenFileCheck.check(folders: [url], lister: context.openFiles) {
        // Listing the open files takes a moment, and VN could have opened or the
        // folder could have been replaced in it, so both are asked once more.
        case .free:
            guard TrashedCopy.Identity(at: url) == reviewed else { return skippedReasonKey }
            return context.isVNRunning() ? BuildCacheInUseCheck.inUseReasonKey : nil
        case .inUse: return BuildCacheInUseCheck.inUseReasonKey
        case .unavailable: return BuildCacheInUseCheck.unavailableReasonKey
        }
    }

    static let skippedReasonKey = "This file was skipped for safety"

    /// Whether the user excluded something inside the project.
    static func holdsExclusion(_ path: String, excluded: Set<String>) -> Bool {
        guard !excluded.isEmpty else { return false }
        let spellings = OpenFileCheck.spellings(of: URL(fileURLWithPath: path, isDirectory: true))
        return excluded.contains { key in spellings.contains { PathContainment.isInside(key, $0) } }
    }

    // MARK: Scan

    /// The row for one project. The level is Check First here, whatever `text`,
    /// the entry in `explanations.json`, says: a project is never Safe. No
    /// definition key, or the projects would merge into one row and one tick
    /// would take them all.
    static func row(for project: URL, facts: Facts, identity: TrashedCopy.Identity, folderDate: Date, text: SafetyInfo) -> CacheItem {
        let edited = facts.edited ?? folderDate
        let title = title(edited: edited, clips: facts.clips)
        return CacheItem(
            definitionKey: nil,
            location: CacheLocation(
                path: project,
                sizeBytes: 0,
                lastModified: edited,
                folderName: folderName,
                vnProject: identity
            ),
            appName: title,
            safetyInfo: SafetyInfo(
                level: .medium,
                headline: title,
                explanation: text.explanation,
                recoverySteps: text.recoverySteps,
                reinstallCommand: nil
            )
        )
    }

    /// The project folders on this Mac, by number. Read only with full access:
    /// macOS asks about another app's container otherwise.
    static func projectFolders(home: URL, access: ScanAccess) -> [URL] {
        guard access == .full else { return [] }
        let homePath = home.standardizedFileURL.path
        let drafts = draftsFolder(home: homePath)
        return ContainerAccessGate.access(drafts) {
            guard OldToolVersionScanPolicy.isRealFolder(drafts),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: drafts) else { return [] }
            return names.filter(isProjectName)
                .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
                .map { "\(drafts)/\($0)" }
                .filter { isProject($0, home: homePath) }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
    }

    /// "VN Project, edited Dec 13, 2026 (4 clips)". The last edit is how the user
    /// tells a finished project from one still in work. It is in the title, not on
    /// a line of its own, so the card is as tall as every other one.
    static func title(edited: Date, clips: Int?) -> String {
        let day = edited.formatted(date: .abbreviated, time: .omitted)
        guard let clips, clips > 0 else { return String(localized: "VN Project, edited \(day)") }
        return String(localized: "VN Project, edited \(day) (\(clips) clips)")
    }

    /// `Draft/10`, for the confirm sheet: the name the folder has in the Trash.
    static func sheetLabel(_ project: URL) -> String { "Draft/\(project.lastPathComponent)" }

    /// "VN Project 10", for Cleanup History, which keeps only the path. Its folder
    /// is named "10", which says nothing there. Nil for any other path.
    static func historyTitle(path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> String? {
        guard isProjectPath(path, home: home) else { return nil }
        return String(localized: "VN Project \((path as NSString).lastPathComponent)")
    }
}
