import Foundation
import os
import Testing
@testable import Purge

/// The Quit and Stop buttons on the command-line tool removal sheet (#567).
/// Stop is pressed only on processes a test starts itself, no app is asked to
/// quit, and no test reaches a delete.
@MainActor
@Suite("Command-line tool in use on the removal sheet")
struct CommandLineToolInUseTests {
    private typealias User = BuildCacheInUseCheck.User
    private typealias Owners = BuildCacheInUseOwners

    private static let claude = Owners.RunningApp(
        pid: 200, name: "Claude", bundlePath: "/Applications/Claude.app", canBeAskedToQuit: true
    )
    private static let claudeOwner = InUseOwner.app(name: "Claude", pid: 200, bundlePath: "/Applications/Claude.app")
    private static let hermes = ToolProcess(pid: 700, path: "/Users/a/.hermes/bin/hermes", startedAt: 7)

    // MARK: Names and buttons

    /// The message and the buttons agree: an app and a tool with Stop go by
    /// name, and what has no button keeps its process id.
    @Test func theMessageNamesWhatTheButtonsActOn() {
        let paths: [pid_t: String] = [101: "/opt/homebrew/bin/node", 700: Self.hermes.path, 500: "/Users/a/.cargo/bin/cargo", 510: "/bin/zsh"]
        let starts: [pid_t: UInt64] = [200: 1, 101: 6, 700: 7, 500: 5, 510: 5]
        let found = Owners.holding(
            [
                User(pid: 101, program: "node", tool: nil, startedAt: 6),
                User(pid: 700, program: "hermes", tool: nil, startedAt: 7),
                User(pid: 500, program: "cargo", tool: nil, startedAt: 5),
                User(pid: 510, program: "zsh", tool: nil, startedAt: 5),
            ],
            apps: [Self.claude], executablePath: { paths[$0] },
            parent: { [101: 200, 700: 1, 500: 1, 510: 1][$0] }, startTime: { starts[$0] }
        )
        #expect(found.names == ["Claude", "hermes", "cargo (500)", "zsh (510)"])
        #expect(found.owners == [Self.claudeOwner, .build, .tool(name: "hermes", stops: [Self.hermes]), .tool(name: "zsh")])
    }

    /// A tool that ends with the one that started it has no name of its own in
    /// the message, because it has no button of its own.
    @Test func aToolThatEndsWithItsParentIsLeftOut() {
        let paths: [pid_t: String] = [700: Self.hermes.path, 701: "/opt/homebrew/bin/node"]
        let found = Owners.holding(
            [User(pid: 701, program: "node", tool: nil, startedAt: 8), User(pid: 700, program: "hermes", tool: nil, startedAt: 7)],
            apps: [], executablePath: { paths[$0] }, parent: { [701: 700, 700: 1][$0] }, startTime: { [700: 7, 701: 8][$0] }
        )
        #expect(found.names == ["hermes"])
        #expect(found.owners == [.tool(name: "hermes", stops: [Self.hermes])])

        // The same when the child started during the listing, so it has no
        // start time and would have no button of its own.
        let late = Owners.holding(
            [User(pid: 701, program: "node", tool: nil), User(pid: 700, program: "hermes", tool: nil, startedAt: 7)],
            apps: [], executablePath: { paths[$0] }, parent: { [701: 700, 700: 1][$0] }, startTime: { [700: 7, 701: 8][$0] }
        )
        #expect(late.names == ["hermes"])
        #expect(late.owners == [.tool(name: "hermes", stops: [Self.hermes])])
    }

    /// A process id that changed hands during the listing may now belong to an
    /// app that never touched the tool. It gets no Quit, as the app itself or
    /// through an app above it, and the message keeps the name `lsof` gave.
    @Test func aProcessWithNoStartTimeEarnsNoQuit() {
        for (paths, parents) in [
            ([700: "/Applications/Claude.app/Contents/MacOS/Claude"], [:]),
            ([700: "/opt/homebrew/bin/node"], [700: 200]),
        ] as [([pid_t: String], [pid_t: pid_t])] {
            let app = Owners.RunningApp(
                pid: parents.isEmpty ? 700 : 200, name: "Claude", bundlePath: "/Applications/Claude.app", canBeAskedToQuit: true
            )
            let found = Owners.holding(
                [User(pid: 700, program: "hermes", tool: nil)],
                apps: [app], executablePath: { paths[$0] }, parent: { parents[$0] }, startTime: { _ in 9 }
            )
            #expect(found.names == ["hermes (700)"])
            #expect(found.owners == [.tool(name: "hermes")])
        }
    }

    /// A helper can live on after its app quits. A copy of the app opened later
    /// didn't start it, so that copy is named and never asked to quit.
    @Test func aCopyOfTheAppOpenedLaterGetsNoQuit() {
        let helper = User(pid: 210, program: "Helper", tool: nil, startedAt: 5)
        func found(appOpened: UInt64?) -> (names: [String], owners: [InUseOwner]) {
            Owners.holding(
                [helper], apps: [Self.claude],
                executablePath: { [210: "/Applications/Claude.app/Contents/XPCServices/Helper"][$0] },
                parent: { [210: 1][$0] }, startTime: { $0 == 210 ? 5 : appOpened }
            )
        }
        #expect(found(appOpened: 4).owners == [Self.claudeOwner])
        #expect(found(appOpened: 6).owners == [.tool(name: "Claude")])
        #expect(found(appOpened: nil).owners == [.tool(name: "Claude")])
        #expect(found(appOpened: 6).names == ["Claude"])
    }

    /// When everything ended before it could be named, the message still says
    /// what was using the tool.
    @Test func theMessageIsNeverEmpty() {
        let found = Owners.holding(
            [User(pid: 700, program: "hermes", tool: nil, startedAt: 7)],
            apps: [], executablePath: { _ in nil }, parent: { _ in nil }, startTime: { _ in nil }
        )
        #expect(found.names == ["hermes (700)"])
        #expect(found.owners.isEmpty)
    }

    /// Only a process that was running before the listing began is surely the
    /// one listed. A later one may have taken over the id.
    @Test func aProcessThatStartedDuringTheListingGetsNoStop() {
        let began = Date(timeIntervalSince1970: 100)
        let users = Owners.users(
            for: [.init(pid: 1, command: "old"), .init(pid: 2, command: "new"), .init(pid: 3, command: "ended")],
            listedFrom: began, startTime: { [1: 99_999_999, 2: 100_000_001][$0] }
        )
        #expect(users.map(\.startedAt) == [99_999_999, nil, nil])
    }

    @Test func theSheetShowsAButtonForEachOwnerAndWhatStayed() {
        var plan = CommandLineToolRemovalPlan(tools: [], managed: [])
        #expect(CommandLineToolReviewSheet.quitLines(for: plan).isEmpty)
        #expect(CommandLineToolReviewSheet.inUseDetail(for: plan) == nil)

        plan.inUse = CommandLineToolsInUse(users: [], owners: [Self.claudeOwner, .build, .tool(name: "zsh")])
        #expect(CommandLineToolReviewSheet.quitLines(for: plan).map(\.quitTitle) == ["Quit Claude"])
        #expect(CommandLineToolReviewSheet.inUseDetail(for: plan) == nil)
        plan.inUse?.asked = Set(Self.claudeOwner.actionKeys)
        #expect(CommandLineToolReviewSheet.quitLines(for: plan).map(\.isQuitting) == [true])
        plan.inUse?.asked = []
        plan.inUse?.stayed = Set(Self.claudeOwner.actionKeys)
        #expect(CommandLineToolReviewSheet.inUseDetail(for: plan) == "Claude is still open.")

        let tool = InUseOwner.tool(name: "hermes", stops: [Self.hermes])
        plan.inUse = CommandLineToolsInUse(users: [], owners: [tool])
        #expect(CommandLineToolReviewSheet.quitLines(for: plan).map(\.quitTitle) == ["Stop hermes"])
        #expect(CommandLineToolReviewSheet.inUseDetail(for: plan) == DeletionConfirmSheet.stopWarning)
        plan.inUse?.stayed = [Self.hermes.actionKey]
        #expect(CommandLineToolReviewSheet.inUseDetail(for: plan) == "hermes is still running. " + DeletionConfirmSheet.stopWarning)
    }

    // MARK: The store

    private let fm = FileManager.default

    /// A folder with one file, and a process this test starts that holds it open.
    private func withHeldFolder(
        _ program: String,
        _ arguments: (_ file: String) -> [String],
        _ body: (_ store: PurgeStore, _ child: Process, _ folder: URL) async throws -> Void
    ) async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("CommandLineToolInUseTests-\(UUID().uuidString)")
        let folder = root.appendingPathComponent(".tool", isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = folder.appendingPathComponent("log.txt")
        try Data("x\n".utf8).write(to: file)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: program)
        child.arguments = arguments(file.path)
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        let pid = child.processIdentifier
        // Only while it is still this test's child: once it has ended, the id
        // could belong to another process.
        defer { if child.isRunning { kill(pid, SIGKILL) } }
        // Off the main thread: `ProcessRunner` refuses to run there.
        let isHeld = await Task.detached {
            for _ in 0..<100 {
                if case .inUse = OpenFileCheck.check(folders: [folder]) { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }.value
        try #require(isHeld)

        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.commandLineTools = CommandLineToolScanResult(
            standalone: [StandaloneCommandLineTool(
                install: CommandLineToolInstall(name: "tool", folder: folder, shims: [], launchAgents: [], kept: [], source: .shim),
                sizeBytes: 4_000, settingsFiles: []
            )],
            managed: []
        )
        let store = fake.makeStore()
        store.commandLineToolInUseInterval = .milliseconds(50)
        await store.scanCommandLineTools()
        store.toggleCommandLineToolSelected(id: folder.path)
        store.requestCommandLineToolRemoval()
        try await body(store, child, folder)
        store.closeCommandLineToolRemoval()
    }

    /// Stop ends the tool, the refusal goes away, and nothing is removed until
    /// Remove is clicked again.
    @Test func stopEndsTheToolAndClearsTheRefusal() async throws {
        try await withHeldFolder("/usr/bin/tail", { ["-f", $0] }) { store, child, folder in
            await store.confirmCommandLineToolRemoval()
            let owner = try #require(store.commandLineToolRemovalPlan?.inUse?.owners.first)
            guard case .tool("tail", let stops) = owner else {
                Issue.record("tail has no Stop: \(owner)")
                return
            }
            #expect(stops.map(\.pid) == [child.processIdentifier])
            #expect(store.commandLineToolRemovalPlan?.refusal == PurgeStore.commandLineToolInUseMessage(["tail"]))

            store.askToFreeCommandLineTools(owner)
            #expect(await eventually { !child.isRunning })
            #expect(await eventually { store.commandLineToolRemovalPlan?.inUse == nil })
            #expect(store.commandLineToolRemovalPlan?.refusal == nil)
            #expect(store.commandLineToolRemovalPlan?.phase == .review)
            #expect(fm.fileExists(atPath: folder.path))
            #expect(!store.isDeleting)
        }
    }

    /// A tool that ignores the request is reported as still running, keeps its
    /// button, and is never killed.
    @Test func aToolThatIgnoresStopIsReported() async throws {
        let script = "$SIG{TERM}='IGNORE'; open(F,'<',$ARGV[0]); sleep 600;"
        try await withHeldFolder("/usr/bin/perl", { ["-e", script, $0] }) { store, child, _ in
            await store.confirmCommandLineToolRemoval()
            let owner = try #require(store.commandLineToolRemovalPlan?.inUse?.owners.first)
            let key = try #require(owner.actionKeys.first)

            store.askToFreeCommandLineTools(owner)
            #expect(store.commandLineToolRemovalPlan?.inUse?.asked == [key])
            #expect(await eventually { store.commandLineToolRemovalPlan?.inUse?.stayed == [key] })
            #expect(store.commandLineToolRemovalPlan?.inUse?.asked.isEmpty == true)
            #expect(child.isRunning)
            #expect(store.commandLineToolRemovalPlan?.refusal != nil)
        }
    }

    /// After a refusal only the processes it found count. A background job
    /// Purge started again holds the files too, and must not get Stop.
    ///
    /// So a cleared message is no proof the files are free. Remove checks them
    /// again, and refuses while a process the message never named holds them.
    @Test func aProcessThatCameAfterTheRefusalIsNotListed() async throws {
        try await withHeldFolder("/usr/bin/tail", { ["-f", $0] }) { store, child, folder in
            let holders = OSAllocatedUnfairLock(initialState: [OpenFileCheck.Holder(pid: child.processIdentifier, command: "tail")])
            store.commandLineToolOpenFileCheck = { _ in
                let now = holders.withLock { $0 }
                return now.isEmpty ? .free : .inUse(now)
            }
            await store.confirmCommandLineToolRemoval()
            let before = try #require(store.commandLineToolRemovalPlan?.inUse)
            #expect(before.owners.count == 1)

            // This process stands in for the job. It never joins the list.
            holders.withLock { $0.append(.init(pid: getpid(), command: "job")) }
            try await Task.sleep(for: .milliseconds(300))
            #expect(store.commandLineToolRemovalPlan?.inUse?.users == before.users)

            holders.withLock { _ = $0.removeFirst() }
            #expect(await eventually { store.commandLineToolRemovalPlan?.inUse == nil })
            #expect(store.commandLineToolRemovalPlan?.refusal == nil)

            await store.confirmCommandLineToolRemoval()
            #expect(store.commandLineToolRemovalPlan?.phase == .review)
            #expect(store.commandLineToolRemovalPlan?.refusal != nil)
            #expect(store.commandLineToolRemovalPlan?.inUse?.users.map(\.pid) == [getpid()])
            #expect(fm.fileExists(atPath: folder.path))
        }
    }

    /// Closing the sheet ends the watch: no other listing starts.
    @Test func closingTheSheetStopsTheWatch() async throws {
        try await withHeldFolder("/usr/bin/tail", { ["-f", $0] }) { store, child, _ in
            let pid = child.processIdentifier
            let listings = OSAllocatedUnfairLock(initialState: 0)
            store.commandLineToolOpenFileCheck = { _ in
                listings.withLock { $0 += 1 }
                return .inUse([.init(pid: pid, command: "tail")])
            }
            await store.confirmCommandLineToolRemoval()
            #expect(await eventually { listings.withLock { $0 } > 2 })
            store.closeCommandLineToolRemoval()
            // One listing may be under way. None starts after it.
            try await Task.sleep(for: .milliseconds(200))
            let seen = listings.withLock { $0 }
            try await Task.sleep(for: .milliseconds(400))
            #expect(listings.withLock { $0 } == seen)
        }
    }

    /// The buttons act only on an owner the open sheet lists.
    @Test func anOwnerTheSheetDoesNotListIsLeftAlone() async throws {
        try await withHeldFolder("/usr/bin/tail", { ["-f", $0] }) { store, child, _ in
            let pid = child.processIdentifier
            let tail = InUseOwner.tool(name: "tail", stops: [ToolProcess(
                pid: pid, path: try #require(Owners.liveExecutablePath(pid)), startedAt: try #require(Owners.liveStartTime(pid))
            )])
            // Before any refusal the sheet lists nothing.
            store.askToFreeCommandLineTools(tail)
            // An answer that can't be read refuses with no names and no buttons.
            store.commandLineToolOpenFileCheck = { _ in .unavailable }
            await store.confirmCommandLineToolRemoval()
            #expect(store.commandLineToolRemovalPlan?.refusal != nil)
            #expect(store.commandLineToolRemovalPlan?.inUse == nil)
            store.askToFreeCommandLineTools(tail)
            try await Task.sleep(for: .milliseconds(200))
            #expect(child.isRunning)
        }
    }
}
