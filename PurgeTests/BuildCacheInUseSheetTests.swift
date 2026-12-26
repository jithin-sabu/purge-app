import Foundation
import os
import Testing
@testable import Purge

/// The confirm sheet names what is using a build cache and offers to quit a
/// normal app (#567). Every process list here is made up, and cleans go through
/// a fake Trash that moves nothing. No test asks a real app to quit.
@MainActor
@Suite("Build cache in use on the confirm sheet")
struct BuildCacheInUseSheetTests {
    private static let home = "/Users/a"
    private static let derivedData = URL(fileURLWithPath: "/Users/a/Library/Developer/Xcode/DerivedData", isDirectory: true)
    private static let npx = URL(fileURLWithPath: "/Users/a/.npm/_npx", isDirectory: true)

    private static let xcode = BuildCacheInUseOwners.RunningApp(
        pid: 10, name: "Xcode", bundlePath: "/Applications/Xcode.app", canBeAskedToQuit: true
    )
    private static let xcodeOwner = InUseOwner.app(name: "Xcode", pid: 10, bundlePath: "/Applications/Xcode.app")

    private func command(_ line: String, pid: pid_t, program: String? = nil) -> BuildCacheInUseCheck.RunningCommand {
        .init(line: line, program: program ?? String(line.split(separator: " ")[0]), pid: pid)
    }

    private func usage(
        of folder: URL,
        commands: [BuildCacheInUseCheck.RunningCommand]?,
        openFiles: String? = "p1\ncNotes\nfcwd\nn/"
    ) -> BuildCacheInUseCheck.Usage {
        BuildCacheInUseCheck.usage(of: folder, home: Self.home, openFiles: { openFiles }, commands: { commands })
    }

    // MARK: The processes behind the answer

    @Test func everySignNamesItsProcess() {
        let found = usage(
            of: Self.derivedData,
            commands: [
                command("/sbin/launchd", pid: 1),
                command("/Applications/Xcode.app/Contents/MacOS/Xcode", pid: 10),
                command("/usr/bin/du -sh /Users/a/Library/Developer/Xcode/DerivedData", pid: 11),
            ],
            openFiles: "p12\ncSourceKitService\nf3\nn/Users/a/Library/Developer/Xcode/DerivedData/App/index.db"
        )
        #expect(found == .inUse([
            .init(pid: 10, program: "/Applications/Xcode.app/Contents/MacOS/Xcode", tool: "xcode"),
            .init(pid: 11, program: "/usr/bin/du", tool: nil),
            .init(pid: 12, program: "SourceKitService", tool: nil),
        ]))
    }

    /// A process both lists show is named once, by the path it was started from.
    @Test func aProcessInBothListsIsNamedOnce() {
        let server = command("node /Users/a/.npm/_npx/5f/bin/serve", pid: 20, program: "node")
        let found = usage(
            of: Self.npx,
            commands: [server],
            openFiles: "p20\ncnode\nfcwd\nn/Users/a/.npm/_npx/5f"
        )
        #expect(found == .inUse([.init(pid: 20, program: "node", tool: nil)]))
    }

    /// An interpreter whose arguments can't be read must not hide a process
    /// the open files do show. A confirmed clean goes ahead when the answer
    /// is "can't tell", so proof from either list has to win.
    @Test func openFilesStillCountWhenArgumentsCantBeRead() {
        let hidden = BuildCacheInUseCheck.RunningCommand(line: "/usr/bin/python3", program: "/usr/bin/python3", argumentsAreMissing: true, pid: 6)
        let holder = "p7\ncclang\nf3\nn/Users/a/Library/Developer/Xcode/DerivedData/x"
        #expect(usage(of: Self.derivedData, commands: [hidden], openFiles: holder) == .inUse([.init(pid: 7, program: "clang", tool: nil)]))
        #expect(BuildCacheInUseCheck.check(Self.derivedData, home: Self.home, openFiles: { holder }, commands: { [hidden] }) == .inUse)
        // With nothing open there it still can't be ruled out.
        #expect(usage(of: Self.derivedData, commands: [hidden]) == .unavailable)
        #expect(usage(of: Self.derivedData, commands: [hidden], openFiles: nil) == .unavailable)
    }

    /// When a process id changes hands while its command is read, the command
    /// is kept: it may be the new process's, and that process may be using a
    /// cache. Dropping it once let a cache read as free. Only the start time
    /// is left out when the reads never agree.
    @Test func aCommandReadWhileTheIDChangedHandsIsKept() {
        let server = BuildCacheInUseCheck.RunningCommand(line: "node /Users/a/.npm/_npx/5f/bin/serve", program: "node")
        func record(times: [UInt64?], commands: [BuildCacheInUseCheck.RunningCommand?]) -> BuildCacheInUseCheck.RunningCommand? {
            var times = times[...]
            var commands = commands[...]
            return BuildCacheInUseCheck.record(of: 101, startTime: { _ in times.popFirst() ?? nil }, read: { commands.popFirst() ?? nil })
        }

        // Nothing changed: the command carries its start time.
        let steady = record(times: [6, 6], commands: [server])
        #expect(steady?.startedAt == 6)
        #expect(steady?.pid == 101)

        // The id changed hands once. The second read agrees with the new
        // process, whose command and start time are kept together.
        let replaced = record(times: [6, 9, 9], commands: [server, server])
        #expect(replaced?.startedAt == 9)

        // The reads never agree: the command stays, with no start time.
        let churning = record(times: [1, 2, 3, 4], commands: [server, server, server])
        #expect(churning?.line == server.line)
        #expect(churning?.startedAt == nil)

        // A start time that can't be read keeps the command, with none.
        #expect(record(times: [nil, nil], commands: [server]) == .init(line: server.line, program: "node", pid: 101))
        // A process that has ended has no command, and uses nothing.
        #expect(record(times: [6], commands: [nil]) == nil)

        // The kept command still counts as using the cache.
        let kept = try? #require(churning)
        #expect(usage(of: Self.npx, commands: kept.map { [$0] }) == .inUse([.init(pid: 101, program: "node", tool: nil)]))
    }

    /// `check` and `usage` must never disagree: one feeds the sheet, the other
    /// decides at the move.
    @Test func theSheetAndTheMoveGiveTheSameAnswer() {
        let openInside = "p7\ncclang\nf3\nn/Users/a/Library/Developer/Xcode/DerivedData/x"
        let cases: [([BuildCacheInUseCheck.RunningCommand]?, String?)] = [
            (nil, nil),
            ([], "p1\ncNotes\nfcwd\nn/"),
            ([command("/sbin/launchd", pid: 1)], "p1\ncNotes\nfcwd\nn/"),
            ([command("/sbin/launchd", pid: 1)], nil),
            ([command("/sbin/launchd", pid: 1)], openInside),
            ([command("/usr/bin/xcodebuild build", pid: 5)], nil),
            ([command("/usr/bin/xcodebuild build", pid: 5)], openInside),
            ([.init(line: "/usr/bin/python3", program: "/usr/bin/python3", argumentsAreMissing: true, pid: 6)], openInside),
        ]
        for (commands, openFiles) in cases {
            let named = usage(of: Self.derivedData, commands: commands, openFiles: openFiles)
            let answer = BuildCacheInUseCheck.check(
                Self.derivedData, home: Self.home, openFiles: { openFiles }, commands: { commands }
            )
            switch named {
            case .free: #expect(answer == .free)
            case .inUse(let users):
                #expect(answer == .inUse)
                #expect(!users.isEmpty)
            case .unavailable: #expect(answer == .unavailable)
            }
        }
    }

    // MARK: Who the sheet names

    private func owners(
        _ users: [BuildCacheInUseCheck.User],
        apps: [BuildCacheInUseOwners.RunningApp] = [xcode],
        paths: [pid_t: String] = [:],
        parents: [pid_t: pid_t] = [:],
        starts: [pid_t: UInt64] = [:]
    ) -> [InUseOwner] {
        // As the live list does: each process carries the start time read
        // with it. A test that needs one with none calls `owners` itself.
        let seen = users.map { user in
            var user = user
            if user.startedAt == nil { user.startedAt = starts[user.pid] }
            return user
        }
        return BuildCacheInUseOwners.owners(
            of: seen, apps: apps, executablePath: { paths[$0] }, parent: { parents[$0] }, startTime: { starts[$0] }
        )
    }

    // MARK: Step 2: the app that started a tool, and Stop

    private static let claude = BuildCacheInUseOwners.RunningApp(
        pid: 200, name: "Claude", bundlePath: "/Applications/Claude.app", canBeAskedToQuit: true
    )
    private static let terminal = BuildCacheInUseOwners.RunningApp(
        pid: 300, name: "Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app", canBeAskedToQuit: true
    )
    private static let npxServer: [BuildCacheInUseCheck.User] = [
        .init(pid: 100, program: "npm exec serve", tool: "npm"),
        .init(pid: 101, program: "node", tool: nil),
    ]
    private static let npxPaths: [pid_t: String] = [100: "/opt/homebrew/bin/node", 101: "/opt/homebrew/bin/node"]

    /// An `npx` server an app started is shown as that app. Stopping node
    /// directly would break the app's tools with no explanation.
    @Test func aToolAnAppStartedIsShownAsTheApp() {
        let found = owners(
            Self.npxServer, apps: [Self.claude], paths: Self.npxPaths,
            parents: [101: 100, 100: 150, 150: 200], starts: [100: 5, 101: 6]
        )
        #expect(found == [.app(name: "Claude", pid: 200, bundlePath: "/Applications/Claude.app")])
    }

    /// Quitting a terminal closes every tab, so a tool started in one is named
    /// and offered Stop. The node that npm started is npm's: one button.
    @Test func aToolStartedInATerminalGetsStop() {
        let found = owners(
            Self.npxServer, apps: [Self.terminal], paths: Self.npxPaths,
            parents: [101: 100, 100: 310, 310: 300], starts: [100: 5, 101: 6]
        )
        #expect(found == [.tool(name: "npm", stops: [.init(pid: 100, path: "/opt/homebrew/bin/node", startedAt: 5)])])
        #expect(BuildCacheInUseOwners.isTerminal(Self.terminal))
        #expect(!BuildCacheInUseOwners.isTerminal(Self.claude))
    }

    /// A terminal that is not on the list still starts each tab with `login`.
    /// A tool under it is named and offered Stop, not Quit for the whole app.
    @Test func anUnlistedTerminalIsToldByItsLoginProcess() {
        let other = BuildCacheInUseOwners.RunningApp(pid: 300, name: "NewTerm", bundlePath: "/Applications/NewTerm.app", canBeAskedToQuit: true)
        var paths = Self.npxPaths
        paths[320] = "/usr/bin/login"
        paths[310] = "/bin/zsh"
        let found = owners(
            Self.npxServer, apps: [other], paths: paths,
            parents: [101: 100, 100: 310, 310: 320, 320: 300], starts: [100: 5, 101: 6]
        )
        #expect(found == [.tool(name: "npm", stops: [.init(pid: 100, path: "/opt/homebrew/bin/node", startedAt: 5)])])
        // With no login in between, the same app is an ordinary app.
        #expect(owners(Self.npxServer, apps: [other], paths: paths, parents: [101: 100, 100: 310, 310: 300], starts: [100: 5, 101: 6])
            == [.app(name: "NewTerm", pid: 300, bundlePath: "/Applications/NewTerm.app")])
    }

    /// The walk ends at a terminal even when it can't be asked to quit, as
    /// Terminal in /System can't. An app further up never gets Quit for it.
    @Test func aTerminalEndsTheWalkEvenWhenItCantBeQuit() {
        let system = BuildCacheInUseOwners.RunningApp(
            pid: 300, name: "Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app", canBeAskedToQuit: false
        )
        let found = owners(
            Self.npxServer, apps: [system, Self.claude], paths: Self.npxPaths,
            parents: [101: 100, 100: 310, 310: 300, 300: 200], starts: [100: 5, 101: 6]
        )
        #expect(found == [.tool(name: "npm", stops: [.init(pid: 100, path: "/opt/homebrew/bin/node", startedAt: 5)])])
    }

    /// A tool whose parent has exited belongs to launchd. With no app to quit
    /// it gets Stop.
    @Test func aToolWithNoAppAboveItGetsStop() {
        let orphan = BuildCacheInUseCheck.User(pid: 101, program: "node", tool: nil)
        let found = owners([orphan], apps: [Self.claude], paths: Self.npxPaths, parents: [101: 1], starts: [101: 6])
        #expect(found == [.tool(name: "node", stops: [.init(pid: 101, path: "/opt/homebrew/bin/node", startedAt: 6)])])
    }

    /// macOS's own background programs, Purge and a process that has ended
    /// never get Stop.
    @Test(.tags(.goodTest)) func aSystemProgramOrPurgeIsNeverStopped() {
        func stops(_ pid: pid_t, _ path: String, started: UInt64? = 1) -> [ToolProcess] {
            let found = owners(
                [.init(pid: pid, program: path, tool: nil)], apps: [], paths: [pid: path],
                starts: started.map { [pid: $0] } ?? [:]
            )
            guard case .tool(_, let stops)? = found.first else { return [] }
            return stops
        }
        #expect(stops(400, "/usr/libexec/secd").isEmpty)
        #expect(stops(401, "/System/Library/CoreServices/mdworker").isEmpty)
        #expect(stops(getpid(), "/opt/homebrew/bin/node").isEmpty)
        #expect(stops(402, Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/helper").path).isEmpty)
        #expect(stops(403, "/opt/homebrew/bin/node", started: nil).isEmpty)
        #expect(stops(404, "/opt/homebrew/bin/node").count == 1)
        #expect(!BuildCacheInUseOwners.canBeStopped(1, at: "/sbin/launchd"))
    }

    /// A build ends by itself, so it never gets a button, whoever started it.
    @Test func aBuildAnAppStartedIsStillABuild() {
        let cargo = BuildCacheInUseCheck.User(pid: 500, program: "/Users/a/.cargo/bin/cargo", tool: "cargo")
        #expect(owners([cargo], apps: [Self.claude], parents: [500: 200], starts: [500: 1]) == [.build])
    }

    /// The Stop button acts only while the process is the one the sheet found.
    @Test func aReusedProcessIDIsNotTheSameProcess() {
        let process = ToolProcess(pid: 600, path: "/opt/homebrew/bin/node", startedAt: 10)
        func still(path: String?, started: UInt64?) -> Bool {
            BuildCacheInUseOwners.isStillRunning(process, executablePath: { _ in path }, startTime: { _ in started })
        }
        #expect(still(path: "/opt/homebrew/bin/node", started: 10))
        #expect(!still(path: "/opt/homebrew/bin/node", started: 11))
        #expect(!still(path: "/usr/bin/ruby", started: 10))
        #expect(!still(path: nil, started: nil))
    }

    @Test func aToolWithStopHasItsLineAndWarning() throws {
        let tool = InUseOwner.tool(name: "node", stops: [.init(pid: 101, path: "/opt/homebrew/bin/node", startedAt: 6)])
        let line = try #require(DeletionConfirmSheet.inUseLines(for: [tool]).first)
        #expect(line.text == "In use by node.")
        #expect(line.quitTitle == "Stop node")
        #expect(line.quits == tool)
        let waiting = try #require(DeletionConfirmSheet.inUseLines(for: [tool], quittingApps: ["pid:101:6"]).first)
        #expect(waiting.isQuitting)
        let stayed = try #require(DeletionConfirmSheet.inUseLines(for: [tool], stillOpenApps: ["pid:101:6"]).first)
        #expect(stayed.text == "node is still running.")
        let note = try #require(DeletionConfirmSheet.inUseNote([("npx Package Cache", [tool])], stillOpenApps: ["pid:101:6"]))
        #expect(note.lead == "node is still running, so npx Package Cache stays.")
        #expect(DeletionConfirmSheet.stopWarning == "Stop ends a tool at once. Work it hasn't saved may be lost.")
        // A tool with nothing to stop has no button.
        #expect(DeletionConfirmSheet.inUseLines(for: [.tool(name: "node")]).first?.quits == nil)
    }

    /// The same tool on two picks is two owners. A Stop on one must not mark
    /// the other as waiting or as still running.
    @Test func theSameToolOnTwoPicksKeepsItsOwnState() throws {
        let first = InUseOwner.tool(name: "node", stops: [.init(pid: 101, path: "/opt/homebrew/bin/node", startedAt: 6)])
        let second = InUseOwner.tool(name: "node", stops: [.init(pid: 102, path: "/opt/homebrew/bin/node", startedAt: 7)])
        #expect(first.actionKeys == ["pid:101:6"])
        #expect(second.actionKeys == ["pid:102:7"])
        let lines = DeletionConfirmSheet.inUseLines(for: [first, second], quittingApps: ["pid:101:6"], stillOpenApps: [])
        #expect(lines.map(\.isQuitting) == [true, false])
        let stayed = DeletionConfirmSheet.inUseLines(for: [first, second], stillOpenApps: ["pid:101:6"])
        #expect(stayed.map(\.text) == ["node is still running.", "In use by node."])
    }

    /// The start time read with the process list is the one that counts. If
    /// the id belongs to another process by the time its path is read, the
    /// tool is named with no Stop.
    @Test func aProcessIDReusedDuringTheScanGetsNoStop() {
        let seen = BuildCacheInUseCheck.User(pid: 101, program: "node", tool: nil, startedAt: 6)
        let path: [pid_t: String] = [101: "/opt/homebrew/bin/node"]
        #expect(owners([seen], apps: [], paths: path, starts: [101: 6])
            == [.tool(name: "node", stops: [.init(pid: 101, path: "/opt/homebrew/bin/node", startedAt: 6)])])
        // Reused, or ended: the process that used the cache is gone, so
        // nothing is said about it.
        #expect(owners([seen], apps: [], paths: path, starts: [101: 99]).isEmpty)
        #expect(owners([seen], apps: [], paths: path).isEmpty)
        // A reused id under an app never puts Quit on that app.
        #expect(owners([seen], apps: [Self.claude], paths: path, parents: [101: 200], starts: [101: 99]).isEmpty)
        #expect(owners([seen], apps: [Self.claude], paths: path, parents: [101: 200], starts: [101: 6])
            == [.app(name: "Claude", pid: 200, bundlePath: "/Applications/Claude.app")])
    }

    /// A process whose start time was not read with the list is named, to
    /// keep its cache, and never offered Stop: a start time read later could
    /// be another process's.
    @Test func aProcessWithNoStartTimeFromTheScanGetsNoStop() {
        let unseen = BuildCacheInUseCheck.User(pid: 101, program: "node", tool: nil)
        let found = BuildCacheInUseOwners.owners(
            of: [unseen], apps: [], executablePath: { _ in "/opt/homebrew/bin/node" }, parent: { _ in 1 }, startTime: { _ in 6 }
        )
        #expect(found == [.tool(name: "node")])
    }

    /// Two copies of one app can both be on the sheet. Asking one to quit
    /// marks only that one.
    @Test func twoCopiesOfAnAppKeepTheirOwnQuitState() {
        let first = InUseOwner.app(name: "Claude", pid: 200, bundlePath: "/Applications/Claude.app")
        let second = InUseOwner.app(name: "Claude", pid: 201, bundlePath: "/Applications/Claude.app")
        #expect(first.actionKeys == ["/Applications/Claude.app#200"])
        let lines = DeletionConfirmSheet.inUseLines(for: [first, second], quittingApps: Set(first.actionKeys))
        #expect(lines.map(\.isQuitting) == [true, false])
        let stayed = DeletionConfirmSheet.inUseLines(for: [first, second], stillOpenApps: Set(first.actionKeys))
        #expect(stayed.map(\.text) == ["Claude is still open.", "In use by Claude."])
    }

    /// Only the system's own login marks a terminal. A helper an app ships
    /// under that name does not, so its tool is still the app's.
    @Test func aHelperCalledLoginIsNotATerminal() {
        var paths = Self.npxPaths
        paths[150] = "/Applications/Claude.app/Contents/Helpers/login"
        let found = owners(
            Self.npxServer, apps: [Self.claude], paths: paths,
            parents: [101: 100, 100: 150, 150: 200], starts: [100: 5, 101: 6]
        )
        #expect(found == [.app(name: "Claude", pid: 200, bundlePath: "/Applications/Claude.app")])
    }

    /// The names in the tool-removal message. Every process started at the
    /// same time.
    private func toolRemovalNames(
        _ holders: [OpenFileCheck.Holder],
        apps: [BuildCacheInUseOwners.RunningApp],
        executablePath: BuildCacheInUseOwners.ExecutablePath,
        parent: BuildCacheInUseOwners.ParentProcess
    ) -> [String] {
        BuildCacheInUseOwners.holding(
            BuildCacheInUseOwners.users(for: holders, listedFrom: Date(), startTime: { _ in 1 }),
            apps: apps, executablePath: executablePath, parent: parent, startTime: { _ in 1 }
        ).names
    }

    /// An app that can't be asked to quit is still named like an app in the
    /// tool-removal message, with no process id.
    @Test func theToolRemovalMessageNamesAnAppThatCantQuitWithoutAnID() {
        let finder = BuildCacheInUseOwners.RunningApp(
            pid: 50, name: "Finder", bundlePath: "/System/Library/CoreServices/Finder.app", canBeAskedToQuit: false
        )
        let names = toolRemovalNames(
            [OpenFileCheck.Holder(pid: 50, command: "Finder"), OpenFileCheck.Holder(pid: 700, command: "hermes")],
            apps: [finder],
            executablePath: { [50: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", 700: "/Users/a/.hermes/bin/hermes"][$0] },
            parent: { _ in 1 }
        )
        #expect(names == ["Finder", "hermes"])

        // A shell that shares the name of an unrelated running app is still a
        // shell with no button, and keeps its id.
        let namesake = BuildCacheInUseOwners.RunningApp(pid: 60, name: "fish", bundlePath: "/Applications/fish.app", canBeAskedToQuit: true)
        let withNamesake = toolRemovalNames(
            [OpenFileCheck.Holder(pid: 700, command: "fish")],
            apps: [finder, namesake],
            executablePath: { [700: "/opt/homebrew/bin/fish"][$0] },
            parent: { _ in 1 }
        )
        #expect(withNamesake == ["fish (700)"])
    }

    /// Stop state is kept per process. When one of two node servers ends, the
    /// button's list shrinks, and the one that stayed keeps its line.
    @Test func aProcessThatStayedKeepsItsLineWhenItsGroupShrinks() throws {
        let stayed = ToolProcess(pid: 102, path: "/opt/homebrew/bin/node", startedAt: 7)
        let after = InUseOwner.tool(name: "node", stops: [stayed])
        let line = try #require(DeletionConfirmSheet.inUseLines(for: [after], stillOpenApps: [stayed.actionKey]).first)
        #expect(line.text == "node is still running.")
        let waiting = try #require(DeletionConfirmSheet.inUseLines(for: [after], quittingApps: [stayed.actionKey]).first)
        #expect(waiting.isQuitting)
        // A later process with the same id is not that process.
        let reused = InUseOwner.tool(name: "node", stops: [.init(pid: 102, path: stayed.path, startedAt: 99)])
        #expect(DeletionConfirmSheet.inUseLines(for: [reused], stillOpenApps: [stayed.actionKey]).first?.text == "In use by node.")
    }

    /// A shell is told by its real program. `bash -c 'npm exec serve'` is
    /// labelled npm and is still a shell, so it gets no Stop.
    @Test func aShellLabelledAsAToolGetsNoStop() {
        let wrapper = BuildCacheInUseCheck.User(pid: 530, program: "/bin/bash", tool: "npm")
        #expect(owners([wrapper], apps: [], paths: [530: "/bin/bash"], starts: [530: 5]) == [.tool(name: "npm")])
        // The same label on a real npm process gets it.
        #expect(owners([wrapper], apps: [], paths: [530: "/opt/homebrew/bin/node"], starts: [530: 5])
            == [.tool(name: "npm", stops: [.init(pid: 530, path: "/opt/homebrew/bin/node", startedAt: 5)])])
    }

    /// One button can end several processes of one name. It says how many.
    @Test func stopSaysHowManyProcessesItEnds() throws {
        let two = owners(
            [.init(pid: 101, program: "node", tool: nil), .init(pid: 102, program: "node", tool: nil)],
            apps: [], paths: [101: "/opt/homebrew/bin/node", 102: "/opt/homebrew/bin/node"], starts: [101: 6, 102: 7]
        )
        let line = try #require(DeletionConfirmSheet.inUseLines(for: two).first)
        #expect(two.count == 1)
        #expect(line.quitTitle == "Stop node (2)")
        #expect(two.first?.actionKeys == ["pid:101:6", "pid:102:7"])
    }

    /// A tool is folded into what started it only when the sheet offers
    /// something that ends that parent. Under a build, a shell or a parent
    /// with no button it keeps its own Stop.
    @Test func aToolUnderAParentWithNoButtonKeepsItsOwnStop() {
        let server = BuildCacheInUseCheck.User(pid: 101, program: "node", tool: nil)
        let stop = ToolProcess(pid: 101, path: "/opt/homebrew/bin/node", startedAt: 6)
        let starts: [pid_t: UInt64] = [101: 6, 500: 5, 510: 5, 520: 5]

        // Started by `cargo run`: the build line stays, and the server gets Stop.
        let cargo = BuildCacheInUseCheck.User(pid: 500, program: "cargo", tool: "cargo")
        #expect(owners([cargo, server], apps: [], paths: [101: stop.path, 500: "/Users/a/.cargo/bin/cargo"], parents: [101: 500], starts: starts)
            == [.build, .tool(name: "node", stops: [stop])])

        // Under an interactive shell whose folder is in the cache: the shell is
        // only named, because it ignores the request.
        let shell = BuildCacheInUseCheck.User(pid: 510, program: "-zsh", tool: nil)
        #expect(owners([shell, server], apps: [], paths: [101: stop.path, 510: "/bin/zsh"], parents: [101: 510], starts: starts)
            == [.tool(name: "node", stops: [stop]), .tool(name: "zsh")])

        // Under one of macOS's own programs, which never gets Stop.
        let system = BuildCacheInUseCheck.User(pid: 520, program: "helperd", tool: nil)
        #expect(owners([system, server], apps: [], paths: [101: stop.path, 520: "/usr/libexec/helperd"], parents: [101: 520], starts: starts)
            == [.tool(name: "helperd"), .tool(name: "node", stops: [stop])])
    }

    /// Every holder gets a name in the tool-removal message, a build by its
    /// program, so it never reads "Quit  first." with nothing to quit.
    @Test func theToolRemovalMessageNamesBuildsToo() {
        let holders = [OpenFileCheck.Holder(pid: 500, command: "cargo"), OpenFileCheck.Holder(pid: 501, command: "rustc")]
        let names = toolRemovalNames(
            holders, apps: [Self.claude],
            executablePath: { [500: "/Users/a/.cargo/bin/cargo", 501: "/Users/a/.rustup/toolchains/stable/bin/rustc"][$0] },
            parent: { [500: 1, 501: 500][$0] }
        )
        #expect(names == ["cargo (500)", "rustc (501)"])
    }

    /// The command-line tool removal message uses the same names.
    @Test func theToolRemovalMessageNamesTheAppThatStartedATool() {
        let holders = [OpenFileCheck.Holder(pid: 101, command: "node"), OpenFileCheck.Holder(pid: 700, command: "hermes")]
        let names = toolRemovalNames(
            holders, apps: [Self.claude],
            executablePath: { [101: "/opt/homebrew/bin/node", 700: "/Users/a/.hermes/bin/hermes"][$0] },
            parent: { [101: 200, 700: 1][$0] }
        )
        #expect(names == ["Claude", "hermes"])
    }

    /// Stop against real processes this test starts: one that ends on SIGTERM
    /// and one that ignores it. Nothing else on the Mac is signalled.
    @Test func stopEndsAToolThatListensAndReportsOneThatDoesNot() async throws {
        func run(_ program: String, _ arguments: [String], readyFile: URL? = nil, endsOnTerm: Bool) async throws {
            let name = (program as NSString).lastPathComponent
            let child = Process()
            child.executableURL = URL(fileURLWithPath: program)
            child.arguments = arguments
            try child.run()
            let pid = child.processIdentifier
            // Only while it is still this test's child: once it has ended, the
            // id could belong to another process.
            defer { if child.isRunning { kill(pid, SIGKILL) } }
            #expect(await eventually { BuildCacheInUseOwners.liveStartTime(pid) != nil })
            if let readyFile {
                try #require(await eventually { FileManager.default.fileExists(atPath: readyFile.path) })
            }
            let path = try #require(BuildCacheInUseOwners.liveExecutablePath(pid))
            let started = try #require(BuildCacheInUseOwners.liveStartTime(pid))
            let tool = InUseOwner.tool(name: name, stops: [.init(pid: pid, path: path, startedAt: started)])

            let (busy, free) = cacheRows()
            let scans = FakeScans()
            scans.hasAccess = true
            defer { scans.cleanUp() }
            let store = makeStore(scans, trash: FakeTrash(), busy: busy, free: free, owners: .init(initialState: [tool]))
            store.presentSelectedDeletionSheet()
            #expect(await eventually { !store.deletionSheetInUse.isEmpty })

            store.askToFreeBuildCache(tool)
            let key = try #require(tool.actionKeys.first)
            #expect(key == "pid:\(pid):\(started)")
            #expect(store.deletionSheetQuittingApps == [key])
            #expect(await eventually { store.deletionSheetQuittingApps.isEmpty })
            #expect(child.isRunning == !endsOnTerm)
            #expect(store.deletionSheetStillOpenApps.contains(key) == !endsOnTerm)
            store.dismissDeletionSheet()
        }
        try await run("/bin/sleep", ["600"], endsOnTerm: true)
        // Not /bin/sh: it starts another shell in its place, and Stop is right
        // to leave a process whose program changed.
        // It says when it has started ignoring TERM: a Stop sent before that
        // ends it.
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ready-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ready) }
        try await run(
            "/bin/bash",
            ["-c", "trap '' TERM; : > \"$0\"; while :; do /bin/sleep 1; done", ready.path],
            readyFile: ready,
            endsOnTerm: false
        )
    }

    @Test func anAppsOwnProcessAndItsHelpersAreTheApp() {
        let found = owners(
            [
                .init(pid: 10, program: "/Applications/Xcode.app/Contents/MacOS/Xcode", tool: "xcode"),
                .init(pid: 30, program: "SWBBuildService", tool: "swbbuildservice"),
            ],
            paths: [30: "/Applications/Xcode.app/Contents/SharedFrameworks/SwiftBuild.framework/SWBBuildService"],
            parents: [30: 10]
        )
        #expect(found == [Self.xcodeOwner])
    }

    /// `xcodebuild` and `swift build` in a terminal run from inside Xcode.app.
    /// Quitting Xcode would not stop them, so with Xcode open they are still a
    /// build, and so is the build service and compiler they start.
    @Test func aTerminalBuildIsABuildEvenWithXcodeOpen() {
        let developer = "/Applications/Xcode.app/Contents/Developer"
        let users: [BuildCacheInUseCheck.User] = [
            .init(pid: 70, program: "xcodebuild", tool: "xcodebuild"),
            .init(pid: 71, program: "SWBBuildService", tool: "swbbuildservice"),
            .init(pid: 72, program: "clang", tool: "clang"),
        ]
        let paths: [pid_t: String] = [
            70: "\(developer)/usr/bin/xcodebuild",
            71: "/Applications/Xcode.app/Contents/SharedFrameworks/SwiftBuild.framework/SWBBuildService",
            72: "\(developer)/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang",
        ]
        // zsh (60) started xcodebuild, which started the service and the compiler.
        #expect(owners(users, paths: paths, parents: [70: 60, 71: 70, 72: 71, 60: 1]) == [.build])
        // A parent that can't be read proves nothing, so it is a build too.
        #expect(owners(users, paths: paths) == [.build])
        // The same compiler under Xcode's own build service is Xcode's.
        #expect(owners([users[2]], paths: paths, parents: [72: 71, 71: 10]) == [Self.xcodeOwner])
        // Xcode open as well: the sheet names both.
        let both = owners(
            users + [.init(pid: 10, program: "Xcode", tool: "xcode")], paths: paths, parents: [70: 60, 71: 70, 72: 71]
        )
        #expect(both == [Self.xcodeOwner, .build])
    }

    /// A compiler that started after the process list was read is seen only
    /// in the open files, with no tool. Its program's name still marks it.
    @Test func aBuilderSeenOnlyInTheOpenFilesIsStillABuild() {
        let clang = BuildCacheInUseCheck.User(pid: 75, program: "clang", tool: nil)
        let path: [pid_t: String] = [75: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"]
        #expect(owners([clang], paths: path, parents: [75: 60]) == [.build])
        #expect(owners([clang], paths: path, parents: [75: 10]) == [Self.xcodeOwner])
    }

    /// Two copies of one app open at once share a bundle. A helper is the
    /// copy's that started it. With no copy above it, the app is named and
    /// Quit is withheld, so it never goes to the wrong copy.
    @Test func twoCopiesOfAnAppNeverGetAGuessedQuit() {
        let second = BuildCacheInUseOwners.RunningApp(pid: 12, name: "Xcode", bundlePath: "/Applications/Xcode.app", canBeAskedToQuit: true)
        let helper = BuildCacheInUseCheck.User(pid: 80, program: "SourceKitService", tool: nil)
        let path: [pid_t: String] = [80: "/Applications/Xcode.app/Contents/SharedFrameworks/SourceKit.framework/XPCServices/SourceKitService"]
        #expect(owners([helper], apps: [Self.xcode, second], paths: path, parents: [80: 1]) == [.tool(name: "Xcode")])
        #expect(owners([helper], apps: [Self.xcode, second], paths: path, parents: [80: 12])
            == [.app(name: "Xcode", pid: 12, bundlePath: "/Applications/Xcode.app")])
        // Each copy's own process is still that copy.
        let own = BuildCacheInUseCheck.User(pid: 12, program: "Xcode", tool: "xcode")
        #expect(owners([own], apps: [Self.xcode, second]) == [.app(name: "Xcode", pid: 12, bundlePath: "/Applications/Xcode.app")])
    }

    /// macOS starts an app's XPC services itself, so their parent is launchd.
    /// One that is no builder is still the app's.
    @Test func aHelperStartedByLaunchdIsStillTheApps() {
        let found = owners(
            [.init(pid: 80, program: "SourceKitService", tool: nil)],
            paths: [80: "/Applications/Xcode.app/Contents/SharedFrameworks/SourceKit.framework/XPCServices/SourceKitService"],
            parents: [80: 1]
        )
        #expect(found == [Self.xcodeOwner])
    }

    /// A process tree read while it changes can point back at itself.
    @Test func aLoopInTheProcessTreeEnds() {
        let build = BuildCacheInUseCheck.User(pid: 90, program: "clang", tool: "clang")
        let path: [pid_t: String] = [90: "/Applications/Xcode.app/Contents/Developer/usr/bin/clang"]
        #expect(owners([build], paths: path, parents: [90: 91, 91: 90]) == [.build])
    }

    /// `xcodebuild` in a terminal lives inside Xcode.app. With Xcode closed there
    /// is no app to quit, so it is a build.
    @Test func aBuildToolWithNoAppOpenIsABuild() {
        let build = BuildCacheInUseCheck.User(
            pid: 31, program: "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", tool: "xcodebuild"
        )
        #expect(owners([build], apps: []) == [.build])
        #expect(owners([.init(pid: 32, program: "/Users/a/.cargo/bin/cargo", tool: "cargo")]) == [.build])
    }

    /// A package runner can serve all day, so it is named, not called a build.
    /// Step 2 of #567 will show it as the app that started it.
    @Test func aRunnerOrAnyOtherProcessIsNamedWithNoButton() {
        let found = owners([
            .init(pid: 40, program: "npm exec serve", tool: "npm"),
            .init(pid: 41, program: "node", tool: nil),
            .init(pid: 42, program: "/usr/bin/du", tool: nil),
        ], paths: [41: "/opt/homebrew/bin/node"])
        #expect(found == [.tool(name: "du"), .tool(name: "node"), .tool(name: "npm")])
    }

    /// Purge, macOS's own apps and apps with no Dock icon never get a button.
    @Test func anAppThatCantBeAskedToQuitIsOnlyNamed() {
        let finder = BuildCacheInUseOwners.RunningApp(
            pid: 50, name: "Finder", bundlePath: "/System/Library/CoreServices/Finder.app", canBeAskedToQuit: false
        )
        #expect(owners([.init(pid: 50, program: "Finder", tool: nil)], apps: [finder]) == [.tool(name: "Finder")])
    }

    /// Simulator sits inside Xcode's bundle. Its own processes are Simulator's.
    @Test func theDeepestBundleWins() {
        let simulatorPath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"
        let simulator = BuildCacheInUseOwners.RunningApp(pid: 60, name: "Simulator", bundlePath: simulatorPath, canBeAskedToQuit: true)
        let found = owners(
            [.init(pid: 61, program: "helper", tool: nil)],
            apps: [Self.xcode, simulator],
            paths: [61: "\(simulatorPath)/Contents/XPCServices/helper"]
        )
        #expect(found == [.app(name: "Simulator", pid: 60, bundlePath: simulatorPath)])
    }

    /// One read of each list serves every folder on the sheet, and a folder
    /// that is no build cache is never looked at.
    @Test func theListsAreReadOnceForTheWholeSheet() async {
        // Each read is noted in order, to show the apps are read last.
        let reads = OSAllocatedUnfairLock(initialState: [String]())
        let running = [command("/Applications/Xcode.app/Contents/MacOS/Xcode", pid: 10)]
        let found = await BuildCacheInUseOwners.owners(
            ofFolders: [Self.derivedData, Self.npx, URL(fileURLWithPath: "/Users/a/Library/Caches/com.google.Chrome")],
            apps: {
                reads.withLock { $0.append("apps") }
                return [Self.xcode]
            },
            home: Self.home,
            openFiles: {
                reads.withLock { $0.append("files") }
                return "p1\ncNotes\nfcwd\nn/"
            },
            commands: {
                reads.withLock { $0.append("commands") }
                return running
            },
            executablePath: { _ in nil }
        )
        #expect(found == [Self.derivedData.path: [Self.xcodeOwner]])
        // A copy of an app that starts while the lists are read is in the
        // answer only when the apps are read after them.
        #expect(reads.withLock { $0 } == ["commands", "files", "apps"])

        let none = await BuildCacheInUseOwners.owners(
            ofFolders: [URL(fileURLWithPath: "/Users/a/Library/Caches/com.google.Chrome")],
            apps: { [] }, home: Self.home, openFiles: { nil }, commands: { nil }
        )
        #expect(none.isEmpty)
    }

    /// The program a process reports is its own first argument. When the
    /// kernel can't give its real path, as for a process that has ended, that
    /// name may label it but never ties it to an app, so it earns no Quit.
    @Test func aReportedPathNeverEarnsAQuitButton() {
        let claimed = BuildCacheInUseCheck.User(pid: 85, program: "/Applications/Xcode.app/Contents/MacOS/helper", tool: nil)
        #expect(owners([claimed]) == [.tool(name: "helper")])
        #expect(owners([claimed], paths: [85: "/Applications/Xcode.app/Contents/MacOS/helper"]) == [Self.xcodeOwner])
    }

    // MARK: The sheet's wording

    private func candidate(_ url: URL, level: SafetyLevel = .safe) -> PurgeStore.DeletionCandidate {
        PurgeStore.DeletionCandidate(
            title: url.lastPathComponent,
            path: url,
            sizeBytes: 1_000,
            safetyInfo: SafetyInfo(level: level, headline: url.lastPathComponent, explanation: "", recoverySteps: "", reinstallCommand: nil),
            reinstallCommand: nil,
            subtitle: nil,
            reinstallSafety: .notApplicable,
            gitStatus: .clean
        )
    }

    @Test func eachOwnerHasItsLine() {
        let lines = DeletionConfirmSheet.inUseLines(for: [Self.xcodeOwner, .build, .tool(name: "node")])
        #expect(lines.map(\.text) == [
            "In use by Xcode.",
            "A build is running. Try again when it finishes.",
            "In use by node.",
        ])
        #expect(lines.map(\.quitTitle) == ["Quit Xcode", nil, nil])
        #expect(lines.map(\.quits) == [Self.xcodeOwner, nil, nil])
    }

    @Test func anAppThatStayedOpenSaysSo() {
        let waiting = DeletionConfirmSheet.inUseLines(for: [Self.xcodeOwner], quittingApps: ["/Applications/Xcode.app#10"])
        #expect(waiting.first?.isQuitting == true)
        let stayed = DeletionConfirmSheet.inUseLines(for: [Self.xcodeOwner], stillOpenApps: ["/Applications/Xcode.app#10"])
        #expect(stayed.map(\.text) == ["Xcode is still open."])
        #expect(stayed.first?.quitTitle == "Quit Xcode")
    }

    /// The note sits above the list, so it names the pick. One pick with one
    /// user is one sentence.
    @Test func oneUserOfOnePickIsOneSentence() throws {
        func lead(_ owner: InUseOwner, stillOpen: Set<String> = []) throws -> String {
            let note = try #require(DeletionConfirmSheet.inUseNote([("Xcode Build Files", [owner])], stillOpenApps: stillOpen))
            #expect(note.points.isEmpty)
            return note.lead
        }
        #expect(try lead(Self.xcodeOwner) == "Xcode is using Xcode Build Files, so it stays.")
        #expect(try lead(Self.xcodeOwner, stillOpen: ["/Applications/Xcode.app#10"]) == "Xcode is still open, so Xcode Build Files stays.")
        #expect(try lead(.build) == "A build is using Xcode Build Files, so it stays. Try again when it finishes.")
        #expect(try lead(.tool(name: "node")) == "node is using Xcode Build Files, so it stays.")
        #expect(DeletionConfirmSheet.inUseNote([]) == nil)
    }

    @Test func moreUsersOrPicksAreAHeadingOverARowEach() throws {
        let note = try #require(DeletionConfirmSheet.inUseNote([
            ("Xcode Build Files", [Self.xcodeOwner, .build]),
            ("npx Package Cache", [.tool(name: "node")]),
        ]))
        #expect(note.lead == "Left alone while in use")
        #expect(note.points.map(\.names) == ["Xcode Build Files", "npx Package Cache"])
        #expect(note.points.map(\.outcome) == [
            "In use by Xcode. A build is running. Try again when it finishes.",
            "In use by node.",
        ])
    }

    /// With Xcode open, several of its caches are in use at once. They share
    /// one row, so the note stays short however many there are.
    @Test func picksTheSameThingsUseShareOneRow() throws {
        let titles = ["Xcode Build Files", "Swift Package Cache", "Xcode Documentation Cache", "Simulator Caches"]
        let busy = titles.map { (title: $0, owners: [Self.xcodeOwner]) } + [(title: "npx Package Cache", owners: [InUseOwner.tool(name: "node")])]
        let note = try #require(DeletionConfirmSheet.inUseNote(busy))
        #expect(note.points.map(\.names) == ["Xcode Build Files, Swift Package Cache and 2 more", "npx Package Cache"])
        #expect(note.points.map(\.outcome) == ["In use by Xcode.", "In use by node."])
    }

    /// An app using two picks gets one Quit button, and a build or tool none.
    @Test func eachAppHasOneQuitButton() {
        let first = candidate(Self.derivedData)
        let second = candidate(Self.npx)
        let sheet = DeletionConfirmSheet(
            candidates: [first, second], permanentIDs: [],
            inUse: [first.id: [Self.xcodeOwner, .build], second.id: [Self.xcodeOwner, .tool(name: "node")]],
            onCancel: {}, onConfirm: {}
        )
        #expect(sheet.quitLines.map(\.quitTitle) == ["Quit Xcode"])
    }

    /// The main button counts only what it moves.
    @Test func theMainButtonLeavesOutWhatIsInUse() {
        let busy = candidate(Self.derivedData)
        let free = candidate(Self.npx)
        let sheet = DeletionConfirmSheet(
            candidates: [busy, free], permanentIDs: [], inUse: [busy.id: [Self.xcodeOwner]], onCancel: {}, onConfirm: {}
        )
        #expect(sheet.freeCandidates == [free])
        #expect(sheet.primaryButtonTitle == "Move 1 to Trash")

        let plain = DeletionConfirmSheet(candidates: [busy, free], permanentIDs: [], onCancel: {}, onConfirm: {})
        #expect(plain.primaryButtonTitle == "Move 2 to Trash")
        #expect(sheet.sizeLine != plain.sizeLine)

        // With every pick in use only Clean Anyway is left, which moves them all.
        let allBusy = DeletionConfirmSheet(
            candidates: [busy, free], permanentIDs: [],
            inUse: [busy.id: [Self.xcodeOwner], free.id: [.build]], onCancel: {}, onConfirm: {}
        )
        #expect(allBusy.freeCandidates.isEmpty)
        #expect(allBusy.sizeLine == plain.sizeLine)
    }

    // MARK: The store

    private static let safeInfo = SafetyInfo(level: .safe, headline: "Cache", explanation: "", recoverySteps: "", reinstallCommand: nil)

    /// Folders under `~/Library/Caches` that are never made, with `.ShipIt`
    /// names the tier list rates, as in `KeyboardDeletionStoreTests`.
    private func cacheRows() -> (busy: CacheItem, free: CacheItem) {
        let caches = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath).appendingPathComponent("Library/Caches", isDirectory: true)
        func row(_ name: String) -> CacheItem {
            let path = caches.appendingPathComponent("com.purge.test.\(name)-\(UUID().uuidString).ShipIt", isDirectory: true)
            return CacheItem(
                definitionKey: nil,
                location: CacheLocation(path: path, sizeBytes: 1_000, lastModified: .distantPast, folderName: path.lastPathComponent),
                appName: path.lastPathComponent,
                safetyInfo: Self.safeInfo,
                gitStatus: .clean
            )
        }
        return (row("busy"), row("free"))
    }

    /// A store whose sheet finds `busy` in use by Xcode until `owners` is emptied.
    private func makeStore(
        _ scans: FakeScans,
        trash: FakeTrash,
        busy: CacheItem,
        free: CacheItem,
        owners: OSAllocatedUnfairLock<[InUseOwner]>
    ) -> PurgeStore {
        let store = scans.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
        let busyPath = busy.path.standardizedFileURL.path
        store.deletionSheetInUseReader = { folders in
            let found = owners.withLock { $0 }
            guard !found.isEmpty, folders.contains(where: { $0.standardizedFileURL.path == busyPath }) else { return [:] }
            return [busyPath: found]
        }
        store.deletionSheetInUseInterval = .milliseconds(10)
        store.cacheItems = [busy, free]
        store.setCacheSelected(id: busy.id, isSelected: true)
        store.setCacheSelected(id: free.id, isSelected: true)
        return store
    }

    @Test func aPickInUseStaysAndTheRestMove() async throws {
        let (busy, free) = cacheRows()
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash, busy: busy, free: free, owners: .init(initialState: [Self.xcodeOwner]))

        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        #expect(store.deletionSheetInUse.values.map { $0 } == [[Self.xcodeOwner]])
        #expect(store.deletionSheetFreeCandidates.map(\.path) == [free.path])

        store.userConfirmedDeletionFromPrimarySheet()
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(trash.trashedPaths == [free.path.standardizedFileURL.path])
        #expect(store.deletionSheetInUse.isEmpty)
    }

    @Test func cleanAnywayMovesEveryPickWithNoSecondLook() async throws {
        let (busy, free) = cacheRows()
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash, busy: busy, free: free, owners: .init(initialState: [Self.xcodeOwner]))
        store.confirmedCleanInUseCheck = { _ in .inUse }

        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        store.userConfirmedDeletionFromPrimarySheet(cleaningAnyway: true)
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(Set(trash.trashedPaths) == [busy.path.standardizedFileURL.path, free.path.standardizedFileURL.path])
    }

    /// A VN project in use stays with Clean Anyway too, because the sheet said so,
    /// even if VN quits before the engine looks (#591). The engine never gets it:
    /// it would refuse this made-up folder too, and say so as a skipped item.
    @Test func cleanAnywayLeavesAVNProjectThatIsInUse() async throws {
        let (row, free) = cacheRows()
        let identity = try #require(TrashedCopy.Identity(at: FileManager.default.temporaryDirectory))
        let project = row.withLocations([
            CacheLocation(path: row.path, sizeBytes: 1_000, lastModified: .distantPast, folderName: row.bundleID, vnProject: identity),
        ])
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash, busy: project, free: free, owners: .init(initialState: [Self.xcodeOwner]))

        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        store.userConfirmedDeletionFromPrimarySheet(cleaningAnyway: true)
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(trash.trashedPaths == [free.path.standardizedFileURL.path])
        #expect(store.lastDeletionReport?.skippedItems.isEmpty == true)
    }

    /// Some tools start again by themselves. A pick the sheet showed as free is
    /// asked about once more right before it moves, and stays when it is in use.
    @Test func aPickThatIsInUseAtTheMoveStays() async throws {
        let (busy, free) = cacheRows()
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash, busy: busy, free: free, owners: .init(initialState: []))
        let busyPath = busy.path.standardizedFileURL.path
        store.confirmedCleanInUseCheck = { $0.standardizedFileURL.path == busyPath ? .inUse : .free }

        store.presentSelectedDeletionSheet()
        store.userConfirmedDeletionFromPrimarySheet()
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(trash.trashedPaths == [free.path.standardizedFileURL.path])
        let skipped = try #require(store.lastDeletionReport?.skippedItems)
        #expect(skipped.map(\.reason) == [BuildCacheInUseCheck.inUseReasonKey])
    }

    /// The line goes away once the app has closed, and closing the sheet
    /// forgets everything it found.
    @Test func theLineGoesAwayWhenTheAppHasClosed() async throws {
        let (busy, free) = cacheRows()
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let owners = OSAllocatedUnfairLock<[InUseOwner]>(initialState: [Self.xcodeOwner])
        let store = makeStore(scans, trash: FakeTrash(), busy: busy, free: free, owners: owners)

        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        owners.withLock { $0 = [] }
        #expect(await eventually { store.deletionSheetInUse.isEmpty })

        owners.withLock { $0 = [Self.xcodeOwner] }
        store.dismissDeletionSheet()
        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        store.showDeletionSheet = false
        #expect(store.deletionSheetInUse.isEmpty)
    }

    /// Quit and Stop act only on what the sheet lists. The tool here is a real
    /// process that Stop would end, so the test fails if the check goes.
    @Test func stopLeavesAToolTheSheetDoesNotList() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["600"]
        try child.run()
        let pid = child.processIdentifier
        defer { if child.isRunning { kill(pid, SIGKILL) } }
        #expect(await eventually { BuildCacheInUseOwners.liveStartTime(pid) != nil })
        let tool = InUseOwner.tool(name: "sleep", stops: [.init(
            pid: pid,
            path: try #require(BuildCacheInUseOwners.liveExecutablePath(pid)),
            startedAt: try #require(BuildCacheInUseOwners.liveStartTime(pid))
        )])

        let (busy, free) = cacheRows()
        let scans = FakeScans()
        scans.hasAccess = true
        defer { scans.cleanUp() }
        let store = makeStore(scans, trash: FakeTrash(), busy: busy, free: free, owners: .init(initialState: [.build]))

        store.askToFreeBuildCache(tool)
        #expect(store.deletionSheetQuittingApps.isEmpty)
        store.presentSelectedDeletionSheet()
        #expect(await eventually { !store.deletionSheetInUse.isEmpty })
        store.askToFreeBuildCache(tool)
        #expect(store.deletionSheetQuittingApps.isEmpty)
        #expect(BuildCacheInUseOwners.liveStartTime(pid) != nil)
        store.dismissDeletionSheet()
    }
}
