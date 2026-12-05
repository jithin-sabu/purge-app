import Foundation
import Testing
@testable import Purge

/// The in-use check before a command-line tool's folder goes (#225), and the
/// background job stop that comes before it.
@Suite("Command-line tool in-use check")
struct OpenFileCheckTests {
    private let listing = """
        p100
        cloginwindow
        fcwd
        n/
        p200
        chermes
        ftxt
        n/Users/a/.hermes/hermes-agent/.hermes/bin/python3
        f3
        n/Users/a/.hermes/state.db
        p300
        cgrok
        fcwd
        n/Users/a/.hermes-other/x
        """

    @Test
    func processWithAFileInsideTheFolderIsAHolder() {
        let holders = OpenFileCheck.holders(in: listing, folders: ["/Users/a/.hermes"])
        #expect(holders == [OpenFileCheck.Holder(pid: 200, command: "hermes")])
    }

    @Test
    func listingThatCouldNotBeReadRefuses() {
        let folder = URL(fileURLWithPath: "/Users/a/.hermes")
        #expect(OpenFileCheck.check(folders: [folder], lister: { nil }) == .unavailable)
        #expect(OpenFileCheck.check(folders: [URL(fileURLWithPath: "/Users/a/.nothing")], lister: { listing }) == .free)
    }

    /// A real process with a file open in the folder refuses the removal.
    @Test
    func runningProcessWithAnOpenFileRefusesTheRemoval() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("OpenFileCheckTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("log.txt")
        try Data("x\n".utf8).write(to: file)

        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", file.path]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }

        var result = OpenFileCheck.Result.free
        for _ in 0..<20 {
            result = await Task.detached { OpenFileCheck.check(folders: [folder]) }.value
            if case .inUse = result { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(result == .inUse([OpenFileCheck.Holder(pid: tail.processIdentifier, command: "tail")]))
    }

    // MARK: launchctl

    private func output(_ status: Int32, stderr: String = "") -> ProcessRunner.Output {
        ProcessRunner.Output(status: status, stdout: Data(), stderr: Data(stderr.utf8), timedOut: false)
    }

    @Test
    func stopBootsOutTheOneJobInTheUsersDomain() {
        let calls = CallLog()
        let outcome = LaunchAgentStopper.stop(label: "com.example.daemon", uid: 501) { path, arguments in
            calls.append(path, arguments)
            return output(0)
        }
        #expect(outcome == .stopped)
        #expect(calls.entries == [["/bin/launchctl", "bootout", "gui/501/com.example.daemon"]])
    }

    /// A job stopped for a removal that was then refused is started again
    /// from its plist, in the same domain.
    @Test
    func startBootstrapsThePlistInTheUsersDomain() {
        let calls = CallLog()
        let plist = URL(fileURLWithPath: "/Users/a/Library/LaunchAgents/com.example.daemon.plist")
        let started = LaunchAgentStopper.start(plist: plist, uid: 501) { path, arguments in
            calls.append(path, arguments)
            return output(0)
        }
        #expect(started)
        #expect(calls.entries == [["/bin/launchctl", "bootstrap", "gui/501", plist.path]])
        #expect(!LaunchAgentStopper.start(plist: plist, uid: 501) { _, _ in output(5) })
    }

    /// A stale plist can carry the label of a live job loaded from another
    /// plist, such as an app's `SMAppService` agent (#462). Only the job
    /// launchd loaded from this plist is booted out.
    @Test
    func stopsOnlyTheJobLoadedFromThisPlist() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("loaded-from-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plist = folder.appendingPathComponent("com.example.helper.plist")
        try Data("<plist/>".utf8).write(to: plist)
        let other = folder.appendingPathComponent("other.plist")
        try Data("<plist/>".utf8).write(to: other)
        func printing(_ loadedFrom: String) -> String {
            """
            gui/501/com.example.helper = {
            	active count = 1
            	path = \(loadedFrom)
            	type = LaunchAgent
            	environment = {
            		path = /elsewhere.plist
            	}
            }
            """
        }
        func run(loadedFrom: String) -> (LaunchAgentStopper.Outcome, [[String]]) {
            let calls = CallLog()
            let outcome = LaunchAgentStopper.stop(label: "com.example.helper", loadedFrom: plist, uid: 501) { path, arguments in
                calls.append(path, arguments)
                let stdout = arguments.first == "print" ? Data(printing(loadedFrom).utf8) : Data()
                return ProcessRunner.Output(status: 0, stdout: stdout, stderr: Data(), timedOut: false)
            }
            return (outcome, calls.entries)
        }

        let same = run(loadedFrom: plist.path)
        #expect(same.0 == .stopped)
        #expect(same.1 == [
            ["/bin/launchctl", "print", "gui/501/com.example.helper"],
            ["/bin/launchctl", "bootout", "gui/501/com.example.helper"]
        ])
        // The same file under another spelling, as the case-insensitive
        // startup disk finds it.
        let respelled = folder.path + "/COM.example.helper.plist"
        if FileManager.default.fileExists(atPath: respelled) {
            #expect(run(loadedFrom: respelled).0 == .stopped)
        }

        // Another file, or one inside an app's bundle that isn't there.
        let elsewhere = run(loadedFrom: other.path)
        #expect(elsewhere.0 == .notLoaded)
        #expect(elsewhere.1 == [["/bin/launchctl", "print", "gui/501/com.example.helper"]])
        #expect(run(loadedFrom: "/Applications/Example.app/Contents/Library/LaunchAgents/com.example.helper.plist").0 == .notLoaded)

        // Not loaded at all, or a print with no path: nothing is booted out.
        #expect(LaunchAgentStopper.stop(label: "x", loadedFrom: plist, uid: 501) { _, _ in output(113) } == .notLoaded)
        #expect(LaunchAgentStopper.stop(label: "x", loadedFrom: plist, uid: 501) { _, _ in output(0) } == .notLoaded)
        // A print that fails for another reason is a failure, and nothing is booted out.
        let failed = LaunchAgentStopper.stop(label: "x", loadedFrom: plist, uid: 501) { _, _ in output(5) }
        #expect(failed != .stopped && failed != .notLoaded)
    }

    @Test
    func loadedPathIsTheTopLevelLine() {
        #expect(LaunchAgentStopper.loadedPlistPath(fromPrint: "x = {\n\t\tpath = /nested\n\tpath = /top.plist\n}") == "/top.plist")
        #expect(LaunchAgentStopper.loadedPlistPath(fromPrint: "x = {\n\ttype = LaunchAgent\n}") == nil)
    }

    @Test
    func jobThatIsNotLoadedCountsAsStopped() {
        #expect(LaunchAgentStopper.stop(label: "x", uid: 501) { _, _ in output(3) } == .notLoaded)
        #expect(LaunchAgentStopper.stop(label: "x", uid: 501) { _, _ in output(113) } == .notLoaded)
    }

    @Test
    func otherFailuresRefuse() {
        #expect(LaunchAgentStopper.stop(label: "x", uid: 501) { _, _ in output(5, stderr: "Boot-out failed: 5: Input/output error") }
            == .failed("Boot-out failed: 5: Input/output error"))
        if case .failed = LaunchAgentStopper.stop(label: "x", uid: 501, runner: { _, _ in nil }) {} else {
            Issue.record("A launchctl that could not run must refuse")
        }
    }
}

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []

    func append(_ path: String, _ arguments: [String]) {
        lock.lock()
        defer { lock.unlock() }
        calls.append([path] + arguments)
    }

    var entries: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}
