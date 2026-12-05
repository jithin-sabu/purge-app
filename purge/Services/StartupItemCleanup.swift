import Darwin
import Foundation

/// What happens around moving an app's startup items to the Trash (#462).
///
/// A job in `~/Library/LaunchAgents` or `/Library/LaunchAgents` runs in the
/// user's own launchd domain, so Purge stops it with `launchctl bootout`
/// before its plist moves, as command-line tool removal does (#225), with no
/// password. Only when launchd loaded the job from that plist: a stale plist
/// can share its label with a live job loaded from elsewhere
/// (`LaunchAgentStopper.stop(label:loadedFrom:)`). A job that stays where it
/// was, because its move failed or was held back, is started again. A daemon in `/Library/LaunchDaemons` runs in
/// the system domain, which only root can change. Purge doesn't stop it: the
/// plist and its helper tool move, and the daemon ends at the next restart.
///
/// Purge never edits the Background Task Management database and never runs
/// `sfltool resetbtm`. System Settings can go on listing a removed item until
/// the Mac restarts, which the completion note says.
nonisolated enum StartupItemCleanup {
    typealias Stopper = @Sendable (_ job: LaunchAgentJob) -> LaunchAgentStopper.Outcome
    typealias Starter = @Sendable (_ plist: URL) -> Bool

    static let liveStopper: Stopper = { LaunchAgentStopper.stop(label: $0.label, loadedFrom: $0.plist) }
    static let liveStarter: Starter = { LaunchAgentStopper.start(plist: $0) }

    /// The folders whose jobs run in the user's launchd domain.
    static func userDomainRoots(home: URL) -> [String] {
        [
            home.appendingPathComponent("Library/LaunchAgents", isDirectory: true).standardizedFileURL.path,
            "/Library/LaunchAgents"
        ]
    }

    /// The jobs among `urls` that Purge can stop: a plist directly in a
    /// user-domain root, read from disk now, with a label. Never a label of
    /// Apple's or Purge's own, whatever the plist is named: `bootout` acts on
    /// the label, and a plist can claim any label.
    static func userDomainJobs(among urls: [URL], home: URL) -> [LaunchAgentJob] {
        let roots = Set(userDomainRoots(home: home))
        return urls.compactMap { url in
            let std = url.standardizedFileURL
            guard roots.contains(std.deletingLastPathComponent().path),
                  let label = LaunchJobPlist.read(at: std)?.label,
                  !label.isEmpty, !isNeverStopped(label) else { return nil }
            return LaunchAgentJob(label: label, plist: std)
        }
    }

    /// Apple's labels and Purge's own.
    static func isNeverStopped(_ label: String) -> Bool {
        let lower = label.lowercased()
        return ["com.apple", "io.getpurge"].contains { lower == $0 || lower.hasPrefix($0 + ".") }
    }

    /// Stops each job and returns the ones launchd had loaded and stopped. A
    /// job launchd doesn't have is skipped. A job that won't stop doesn't hold
    /// the move back: once its plist is gone it doesn't start again, and the
    /// completion note asks for a restart.
    static func stop(_ jobs: [LaunchAgentJob], stopper: Stopper = liveStopper) -> [LaunchAgentJob] {
        jobs.filter { stopper($0) == .stopped }
    }

    /// Starts again each stopped job whose plist is still where it was.
    /// Returns the labels that would not start.
    @discardableResult
    static func restartUnmoved(_ stopped: [LaunchAgentJob], starter: Starter = liveStarter) -> [String] {
        stopped.filter { job in
            var info = stat()
            guard lstat(job.plist.path, &info) == 0 else { return false }
            return !starter(job.plist)
        }.map(\.label)
    }

    /// Whether any of `paths` was a startup item or a helper tool.
    static func includesStartupItems(_ paths: [String], home: URL) -> Bool {
        paths.contains { path in
            switch AppUninstallScanPolicy.leftoverCategory(for: URL(fileURLWithPath: path), home: home) {
            case .launchAgents, .launchDaemons, .helperTools:
                return true
            case .bundle, .applicationSupport, .caches, .preferences, .containers, .groupContainers,
                 .applicationScripts, .webData, .savedState, .logs, .homeFolderData, .other, nil:
                return false
            }
        }
    }

    /// Why the completion screen asks for a restart, in one line under the
    /// Trash line. A restart settles both: a moved item's job ends, a job
    /// that wouldn't start again starts, and Login Items stops listing the
    /// app once the Trash is empty.
    nonisolated enum RestartReason: Int, Comparable, Sendable {
        /// Jobs Purge stopped would not start again after their plists stayed.
        case startPaused
        /// Startup items or helper tools moved to the Trash. Outranks
        /// `startPaused`, whose fix is the same restart.
        case finishRemoving

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var line: String {
            switch self {
            case .startPaused:
                return String(localized: "Restart your Mac to start paused startup items again.")
            case .finishRemoving:
                return String(localized: "Restart your Mac to finish removing startup items.")
            }
        }
    }
}
