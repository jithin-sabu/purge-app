import Foundation
import Testing
@testable import Purge

/// Running a package manager's own uninstall (#225), with the runner faked:
/// the exact command and environment, success only when the tool is gone, and
/// the manager's own words when it refuses.
@Suite("Package-manager uninstaller")
struct PackageManagerUninstallerTests {
    private let fm = FileManager.default

    private func makeTool(executable: URL? = URL(fileURLWithPath: "/opt/homebrew/bin/brew"),
                          name: String = "jq") throws -> (PackageManagerTool, URL) {
        let folder = fm.temporaryDirectory
            .appendingPathComponent("PackageManagerUninstallerTests-\(UUID().uuidString)/Cellar/\(name)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tool = PackageManagerTool(
            manager: .homebrew, name: name, locations: [folder], context: nil, executable: executable,
            arguments: ["uninstall", "--formula", name], environment: ["PATH": "/opt/homebrew/bin:/usr/bin:/bin"]
        )
        return (tool, folder)
    }

    private func output(_ status: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false)
        -> ProcessRunner.Output {
        ProcessRunner.Output(status: status, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), timedOut: timedOut)
    }

    @Test
    func runsTheExactCommandAndChecksTheToolIsGone() async throws {
        let (tool, folder) = try makeTool()
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        let seen = Recorder()
        let outcome = await PackageManagerUninstaller.uninstall(tool) { path, arguments, environment in
            seen.record(path, arguments, environment)
            try? FileManager.default.removeItem(at: folder)
            return output(0, stdout: "Uninstalling /opt/homebrew/Cellar/jq/1.7.1... (20 files, 1.4MB)")
        }
        #expect(outcome == .removed)
        #expect(seen.path == "/opt/homebrew/bin/brew")
        #expect(seen.arguments == ["uninstall", "--formula", "jq"])
        #expect(seen.environment == ["PATH": "/opt/homebrew/bin:/usr/bin:/bin"])
    }

    @Test
    func managerRefusalShowsItsOwnMessage() async throws {
        let (tool, folder) = try makeTool()
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        let message = "Error: Refusing to uninstall /opt/homebrew/Cellar/jq/1.7.1\nbecause it is required by yq, which is currently installed."
        let outcome = await PackageManagerUninstaller.uninstall(tool) { _, _, _ in output(1, stderr: message + "\n\n") }
        #expect(outcome == .failed(message))
    }

    /// `bin/brew` loads its settings files after the environment Purge passes,
    /// so one line there would bring autoremove back. Checked on Homebrew 7.0.22.
    @Test(arguments: [PackageManager.homebrew, .homebrewCask], ["", "0", "False", "no", "off", "nil"])
    func nothingRunsWhileHomebrewsSettingsTurnAutoremoveOn(manager: PackageManager, value: String) async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("PackageManagerUninstallerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let installed = prefix.appendingPathComponent("installed", isDirectory: true)
        try fm.createDirectory(at: installed, withIntermediateDirectories: true)
        let tool = PackageManagerTool(
            manager: manager, name: "jq", locations: [installed], context: nil,
            executable: prefix.appendingPathComponent("bin/brew"), arguments: ["uninstall", "jq"],
            environment: PackageManagerToolScanner.homebrewEnvironment(prefix: prefix, home: home)
        )
        func settings(_ text: String, at file: URL) throws {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let ran = Recorder()
        func uninstall() async -> PackageManagerUninstaller.Outcome {
            await PackageManagerUninstaller.uninstall(tool) { path, arguments, environment in
                ran.record(path, arguments, environment)
                return output(0)
            }
        }

        let elsewhere = root.appendingPathComponent("xdg", isDirectory: true)
        let prefixFile = prefix.appendingPathComponent("etc/homebrew/brew.env")
        for file in [prefixFile, home.appendingPathComponent(".homebrew/brew.env"), elsewhere.appendingPathComponent("homebrew/brew.env")] {
            try settings("# mine\nHOMEBREW_NO_ANALYTICS=1\n  HOMEBREW_NO_AUTOREMOVE=\(value)\n", at: file)
            if file.path.hasPrefix(elsewhere.path) {
                try settings("HOMEBREW_XDG_CONFIG_HOME=\(elsewhere.path)\n", at: prefixFile)
            }
            guard case .failed(let message) = await uninstall() else {
                Issue.record("ran with \(file.path)")
                return
            }
            #expect(message.contains(file.path))
            #expect(ran.path == nil)
            try fm.removeItem(at: file)
        }

        // With the other folder named, the usual one still counts: Homebrew
        // goes back to it when a later line empties the name.
        let usual = home.appendingPathComponent(".homebrew/brew.env")
        for line in ["HOMEBREW_XDG_CONFIG_HOME=\(elsewhere.path)\nHOMEBREW_XDG_CONFIG_HOME=\n", "HOMEBREW_XDG_CONFIG_HOME=\(elsewhere.path)"] {
            try settings(line, at: prefixFile)
            try settings("HOMEBREW_NO_AUTOREMOVE=\(value)\n", at: usual)
            guard case .failed = await uninstall() else {
                Issue.record("ran with \(line)")
                return
            }
        }
        #expect(ran.path == nil)

        // A file that leaves it off, or only mentions it, stops nothing.
        try fm.removeItem(at: prefixFile)
        try settings("#HOMEBREW_NO_AUTOREMOVE=0\nHOMEBREW_NO_AUTOREMOVE=1\n", at: usual)
        #expect(await uninstall() == .stillPresent)
        #expect(ran.path != nil)
    }

    @Test
    func theSystemWideHomebrewSettingsCountToo() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("PackageManagerUninstallerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let system = root.appendingPathComponent("brew.env")
        func found() -> URL? {
            PackageManagerToolScanner.homebrewFileTurningAutoremoveOn(prefix: root, home: root, systemFile: system)
        }
        #expect(found() == nil)
        try Data("HOMEBREW_NO_AUTOREMOVE=0\n".utf8).write(to: system)
        #expect(found() == system)
    }

    @Test
    func successWithTheToolStillThereIsNotRemoved() async throws {
        let (tool, folder) = try makeTool()
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        #expect(await PackageManagerUninstaller.uninstall(tool) { _, _, _ in output(0) } == .stillPresent)
    }

    @Test
    func timeoutAndLaunchFailureAreFailures() async throws {
        let (tool, folder) = try makeTool()
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        if case .failed = await PackageManagerUninstaller.uninstall(tool, runner: { _, _, _ in output(-1, timedOut: true) }) {} else {
            Issue.record("A timed-out run must be a failure")
        }
        if case .failed = await PackageManagerUninstaller.uninstall(tool, runner: { _, _, _ in nil }) {} else {
            Issue.record("A run that could not start must be a failure")
        }
    }

    @Test
    func nothingRunsWithoutAManagerOrWhenTheToolIsGone() async throws {
        let (missing, folder) = try makeTool(executable: nil)
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
        let seen = Recorder()
        let runner: PackageManagerUninstaller.Runner = { path, arguments, environment in
            seen.record(path, arguments, environment)
            return output(0)
        }
        #expect(await PackageManagerUninstaller.uninstall(missing, runner: runner) == .managerMissing)
        let (present, _) = try makeTool()
        try fm.removeItem(at: present.locations[0])
        #expect(await PackageManagerUninstaller.uninstall(present, runner: runner) == .gone)
        #expect(seen.path == nil)
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (String, [String], [String: String])?

    func record(_ path: String, _ arguments: [String], _ environment: [String: String]) {
        lock.lock()
        defer { lock.unlock() }
        values = (path, arguments, environment)
    }

    var path: String? { lock.lock(); defer { lock.unlock() }; return values?.0 }
    var arguments: [String]? { lock.lock(); defer { lock.unlock() }; return values?.1 }
    var environment: [String: String]? { lock.lock(); defer { lock.unlock() }; return values?.2 }
}
