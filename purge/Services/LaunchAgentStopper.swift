import Darwin
import Foundation

/// Stops a command-line tool's background job before its folder goes (#225),
/// the way the uninstaller quits an app before removing it. Only the jobs the
/// scan paired with the folder are ever stopped, in the user's own launchd
/// domain, with no password.
nonisolated enum LaunchAgentStopper {
    nonisolated enum Outcome: Equatable, Sendable {
        case stopped
        /// launchd had no such job loaded, so there was nothing to stop.
        case notLoaded
        case failed(String)
    }

    typealias Runner = @Sendable (_ executablePath: String, _ arguments: [String]) -> ProcessRunner.Output?

    static let launchctlPath = "/bin/launchctl"

    /// `launchctl bootout` answers 3 ("No such process") for a job that is not
    /// loaded; `print` answers 113 for one it cannot find.
    static let notLoadedStatuses: Set<Int32> = [3, 113]

    static func stop(label: String, uid: uid_t = getuid(), runner: Runner = liveRunner) -> Outcome {
        guard let output = runner(launchctlPath, ["bootout", "gui/\(uid)/\(label)"]) else {
            return .failed(String(localized: "Purge couldn't run launchctl."))
        }
        if output.succeeded { return .stopped }
        if !output.timedOut, notLoadedStatuses.contains(output.status) { return .notLoaded }
        let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? String(localized: "launchctl stopped with an error.") : message)
    }

    /// Stops the job `label` only when launchd loaded it from `plist` (#462).
    /// A plist can claim any label, and a stale one can share its label with
    /// a live job loaded from somewhere else, such as an app's `SMAppService`
    /// agent inside its bundle. `launchctl print` names the plist a loaded job
    /// came from, and a job loaded from another plist, or from none, counts as
    /// not loaded: this plist's job isn't running.
    static func stop(label: String, loadedFrom plist: URL, uid: uid_t = getuid(), runner: Runner = liveRunner) -> Outcome {
        guard let output = runner(launchctlPath, ["print", "gui/\(uid)/\(label)"]) else {
            return .failed(String(localized: "Purge couldn't run launchctl."))
        }
        if !output.succeeded {
            if !output.timedOut, notLoadedStatuses.contains(output.status) { return .notLoaded }
            let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? String(localized: "launchctl stopped with an error.") : message)
        }
        guard let loaded = loadedPlistPath(fromPrint: output.stdoutText),
              isSameFile(loaded, plist.path) else { return .notLoaded }
        return stop(label: label, uid: uid, runner: runner)
    }

    /// The `path = …` line at the top level of `launchctl print` output: the
    /// plist the job was loaded from. Nested blocks are indented further and
    /// never count.
    static func loadedPlistPath(fromPrint text: String) -> String? {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("\tpath = "), !line.hasPrefix("\t\t") else { continue }
            let path = line.dropFirst("\tpath = ".count).trimmingCharacters(in: .whitespaces)
            return path.isEmpty ? nil : path
        }
        return nil
    }

    /// Whether two paths name the same file on disk: the same device and
    /// file number, links followed. So two spellings of one file on a
    /// case-insensitive disk match, and two files whose names differ only in
    /// case on a case-sensitive one don't. False when either can't be read.
    static func isSameFile(_ lhs: String, _ rhs: String) -> Bool {
        var left = stat()
        var right = stat()
        guard stat(lhs, &left) == 0, stat(rhs, &right) == 0 else { return false }
        return left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    /// Starts a job Purge stopped again, from its plist, when the removal it
    /// was stopped for did not go ahead. True when launchd took it.
    static func start(plist: URL, uid: uid_t = getuid(), runner: Runner = liveRunner) -> Bool {
        runner(launchctlPath, ["bootstrap", "gui/\(uid)", plist.path])?.succeeded == true
    }

    static let liveRunner: Runner = { path, arguments in
        ProcessRunner.run(executablePath: path, arguments: arguments, timeout: 15)
    }
}
