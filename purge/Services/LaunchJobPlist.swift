import Darwin
import Foundation

/// What a launchd job's property list says about where it came from (#462):
/// its label, the program it starts, and the apps it names as its owners.
/// The uninstaller pairs a startup item with an app by these, not only by the
/// file's name, because updaters and helpers are often named after something
/// other than the app's bundle id (`us.zoom.updater.plist` for `us.zoom.xos`).
///
/// Only the program's path counts, never its arguments: a job that runs
/// `/bin/bash` on a script names bash, and a path given to an option says
/// nothing about who owns the job. Read straight from disk each time it is
/// asked, so a delete-time check never trusts what the scan saw.
nonisolated struct LaunchJobPlist: Equatable, Sendable {
    let label: String?
    /// `Program`, or the first of `ProgramArguments`, as written. Nil when
    /// the plist names neither.
    let program: String?
    /// `AssociatedBundleIdentifiers`, lowercased: the apps System Settings
    /// shows the job under in Login Items & Extensions.
    let associatedBundleIDs: [String]

    /// The roots under `/Library` that hold launchd jobs.
    static let systemRoots = [
        URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true),
        URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)
    ]

    /// Where helper tools installed with `SMJobBless` live. Each one is started
    /// by a job in `/Library/LaunchDaemons`.
    static let privilegedHelperToolsRoot = URL(fileURLWithPath: "/Library/PrivilegedHelperTools", isDirectory: true)

    /// The plist at `url`, read without following a link. Nil for a link, a
    /// folder, a file that is not a property list, or a missing file.
    static func read(at url: URL) -> LaunchJobPlist? {
        guard url.pathExtension.lowercased() == "plist" else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return LaunchJobPlist(plist: plist)
    }

    init(plist: [String: Any]) {
        label = plist["Label"] as? String
        program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
        let associated: [String]
        if let one = plist["AssociatedBundleIdentifiers"] as? String {
            associated = [one]
        } else {
            associated = plist["AssociatedBundleIdentifiers"] as? [String] ?? []
        }
        associatedBundleIDs = associated.map { $0.lowercased() }.filter { !$0.isEmpty }
    }

    init(label: String?, program: String?, associatedBundleIDs: [String] = []) {
        self.label = label
        self.program = program
        self.associatedBundleIDs = associatedBundleIDs.map { $0.lowercased() }
    }

    /// The program as a file URL, only when it is written as an absolute path.
    /// A bare name (`node`) is looked up on a `PATH` this plist doesn't set,
    /// so it names no file.
    var programURL: URL? {
        guard let program, program.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: program).standardizedFileURL
    }

    /// Whether the program is somewhere inside `bundle`, compared without case
    /// as the startup disk compares names.
    func startsProgram(inside bundle: URL) -> Bool {
        guard let path = programURL?.path.lowercased() else { return false }
        let bundlePath = bundle.standardizedFileURL.path.lowercased()
        return path.hasPrefix(bundlePath + "/")
    }

    /// Whether the job names `bundleID` as an owner.
    func names(bundleID: String) -> Bool {
        associatedBundleIDs.contains(bundleID.lowercased())
    }

    /// Whether the program is gone from this Mac (#462). Only an absolute path
    /// counts, and only when nothing at all is there, a broken link included.
    /// A program on another volume (`/Volumes/…`) is never gone: the drive
    /// may only be unplugged.
    var programIsMissing: Bool {
        guard let url = programURL else { return false }
        let path = url.path
        if path.hasPrefix("/Volumes/") { return false }
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    /// The plists directly in `roots` whose job starts the program at
    /// `program`, read now. Hidden plists are read too.
    static func plists(
        startingProgramAt program: URL,
        in roots: [URL] = systemRoots
    ) -> [(url: URL, job: LaunchJobPlist)] {
        let target = program.standardizedFileURL.path.lowercased()
        var result: [(url: URL, job: LaunchJobPlist)] = []
        for root in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: []
            )) ?? []
            for entry in entries {
                guard let job = read(at: entry), job.programURL?.path.lowercased() == target else { continue }
                result.append((url: entry, job: job))
            }
        }
        return result
    }
}
