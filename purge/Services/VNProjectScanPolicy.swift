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
/// - a folder the user excluded inside the project keeps the whole project.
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
        let brief = "\(path)/\(briefName)"
        var info = stat()
        guard lstat(brief, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= briefSizeLimit,
              let data = FileManager.default.contents(atPath: brief),
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return Facts(
            edited: date(fields["lastModifiedTimeMs"]),
            clips: number(fields["clipCount"]).flatMap { $0 >= 0 && $0 < 100_000 ? Int($0) : nil }
        )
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

    /// For `isOfferedForCleanup`. False for every path that isn't shaped like a project.
    static func refusesDeletion(_ url: URL, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        let path = url.standardizedFileURL.path
        guard isProjectPath(path, home: home) else { return false }
        return !isProject(path, home: home)
    }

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

    /// `FileDeleter`'s last check before it moves a project: every rule again,
    /// VN closed, and nothing in the project open. When the open files can't be
    /// read the project stays. True for every other path, which other rules judge.
    static func passesImmediateTrashBoundary(
        _ url: URL,
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        context: Context? = nil
    ) -> Bool {
        moveRefusal(url, home: home, context: context) == nil
    }

    /// Why a project can't move now, as a localization key, or nil when it may.
    /// Nil for every other path too. `FileDeleter` shows it for the skipped row.
    static func moveRefusal(
        _ url: URL,
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        context: Context? = nil
    ) -> String? {
        let path = url.standardizedFileURL.path
        guard isProjectPath(path, home: home) else { return nil }
        let context = context ?? .current()
        guard isProject(path, home: home),
              !PathContainment.containsSymlinkComponent(url, home: home),
              !holdsExclusion(path, excluded: context.excludedPaths()) else { return skippedReasonKey }
        if context.isVNRunning() { return BuildCacheInUseCheck.inUseReasonKey }
        switch OpenFileCheck.check(folders: [url], lister: context.openFiles) {
        case .free: return nil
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

    /// When the project was last edited in VN, for the row's title and sort. Nil for a path
    /// that isn't a project, so the scanner can ask about any folder.
    static func lastEdited(_ url: URL, home: String = DeletionSafetyPolicy.cachedHomePath) -> Date? {
        let path = url.standardizedFileURL.path
        guard isProjectPath(path, home: home) else { return nil }
        return ContainerAccessGate.access(path) { facts(ofProject: path)?.edited }
    }
}
