import Foundation
import Testing
@testable import Purge

/// Whether a running app or tool is using a folder an agent asked to clean
/// (#327). Every list here is made up, except in the one test that starts a
/// process of its own.
@Suite("Agent clean in-use check")
struct AgentCleanInUseCheckTests {
    private static let home = "/Users/a"
    private static let idle = "/sbin/launchd\n/Applications/Notes.app/Contents/MacOS/Notes"

    private func check(
        _ path: String,
        openFiles: String? = "p1\ncNotes\nfcwd\nn/",
        commands: String? = idle
    ) -> AgentCleanInUseCheck.Result {
        AgentCleanInUseCheck.check(
            URL(fileURLWithPath: path, isDirectory: true),
            home: Self.home,
            openFiles: { openFiles },
            commands: { commands }
        )
    }

    @Test func aFolderNothingUsesIsFree() {
        #expect(check("/Users/a/.npm/_npx") == .free)
        #expect(check("/Users/a/Library/Developer/Xcode/DerivedData") == .free)
    }

    @Test func anOpenFileInsideCounts() {
        let listing = "p7\ncSWBBuildService\nf3\nn/Users/a/Library/Developer/Xcode/DerivedData/App-x/Build/build.db"
        #expect(check("/Users/a/Library/Developer/Xcode/DerivedData", openFiles: listing) == .inUse)
    }

    /// Node closes a script once it has read it, so a server started with `npx`
    /// has nothing open in the cache it runs from. Only its command line names it.
    @Test func anNpxServerCountsWithNothingOpen() {
        let server = "node /Users/a/.npm/_npx/5f1c/node_modules/.bin/mcp-server-files /Users/a/work"
        #expect(check("/Users/a/.npm/_npx", commands: server) == .inUse)
        // The download cache beside it is not what the server runs from.
        #expect(check("/Users/a/.npm/_cacache", commands: server) == .free)
    }

    @Test func aFolderWhoseNameOnlyStartsTheSameIsNotNamed() {
        #expect(check("/Users/a/Library/Caches/Foo", commands: "/bin/cat /Users/a/Library/Caches/Foo2/x") == .free)
        #expect(check("/Users/a/Library/Caches/Foo", commands: "/bin/cat /Users/a/Library/Caches/Foo2 /Users/a/Library/Caches/Foo/x") == .inUse)
        #expect(check("/Users/a/Library/Caches/Foo", commands: "du -sh /Users/a/library/caches/foo") == .inUse)
    }

    /// Between two files a build has nothing open in its cache, and no path on
    /// its command line.
    @Test(arguments: [
        ("/Users/a/Library/Developer/Xcode/DerivedData", "xcodebuild -scheme App build"),
        ("/Users/a/Library/Developer/Xcode/DerivedData", "/Applications/Xcode.app/Contents/MacOS/Xcode"),
        ("/Users/a/Library/Caches/org.swift.swiftpm", "/usr/bin/swift-build -c release"),
        ("/Users/a/.npm/_cacache", "npm install"),
        ("/Users/a/.npm/_cacache", "node /opt/homebrew/bin/npm ci"),
        ("/Users/a/.npm/_npx", "node /opt/homebrew/lib/node_modules/npm/bin/npx-cli.js -y some-server"),
        ("/Users/a/Library/Caches/go-build", "go test ./..."),
        ("/Users/a/.cargo/registry", "/Users/a/.cargo/bin/cargo build"),
        ("/Users/a/.gradle/caches", "/usr/bin/java -Xmx512m -cp /x/launcher.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.9"),
        ("/Users/a/Library/Caches/Homebrew", "/bin/bash -p /opt/homebrew/bin/brew upgrade"),
        ("/Users/a/Library/Caches/pip", "/usr/bin/python3.12 -m pip install x"),
    ])
    func aRunningBuildToolKeepsItsCache(folder: String, command: String) {
        #expect(check(folder, commands: command) == .inUse)
    }

    @Test func aToolKeepsOnlyItsOwnCache() {
        #expect(check("/Users/a/Library/Caches/go-build", commands: "npm install") == .free)
        #expect(check("/Users/a/Library/Caches/Foo", commands: "xcodebuild build") == .free)
        // A word among a program's arguments is not a program it runs.
        #expect(check("/Users/a/Library/Caches/go-build", commands: "/usr/bin/vim go") == .free)
    }

    /// Rows for an app's own cache, which the app keeps open while it runs.
    private static let appCacheLabels: Set<String> = [
        "VS Code Cache", "Cursor Cache", "JetBrains Cache", "Zed Cache", "Electron App Caches",
        // Shell state, read once at login. No build uses it.
        "Oh My Zsh Cache", "Zsh Cache",
    ]

    /// A Safe Dev Tools cache with no row in the table is protected only by
    /// `lsof` and `ps`, and a build between two files shows in neither.
    @MainActor
    @Test func everySafeToolCacheHasARow() throws {
        struct Entry: Decodable { let key: String; let tag: String }
        let url = try #require(Bundle.main.url(forResource: "explanations", withExtension: "json"))
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        let checkFirst = Set(entries.filter { $0.tag == "medium" }.map(\.key))
        let browsers = Set(DeletionSafetyPolicy.chromiumUserDataStores.map(\.label))

        let definitions = DevScanner.globalCacheDefinitions(home: URL(fileURLWithPath: Self.home, isDirectory: true))
        #expect(definitions.count > 40)
        for definition in definitions {
            if let key = DevScanner.toolExplanationKeys[definition.label], checkFirst.contains(key) { continue }
            if Self.appCacheLabels.contains(definition.label) || browsers.contains(definition.label) { continue }
            for path in definition.paths {
                #expect(
                    !AgentCleanInUseCheck.toolsKeepingACache(at: path.path, home: Self.home).isEmpty,
                    "\(definition.label): \(path.path) has no row in toolsByCacheFolder"
                )
            }
        }
    }

    /// An unreadable or empty list proves nothing, so the folder stays.
    @Test func aListThatCannotBeReadIsNeverFree() {
        #expect(check("/Users/a/Library/Caches/Foo", openFiles: nil) == .unavailable)
        #expect(check("/Users/a/Library/Caches/Foo", commands: nil) == .unavailable)
        #expect(check("/Users/a/Library/Caches/Foo", commands: "") == .unavailable)
        #expect(AgentCleanInUseCheck.Result.unavailable.skipReason != nil)
        #expect(AgentCleanInUseCheck.Result.inUse.skipReason != nil)
        #expect(AgentCleanInUseCheck.Result.free.skipReason == nil)
    }

    /// The real `ps` and `lsof`: a process that has read its script and closed
    /// it, as Node does, still keeps the folder the script is in.
    @Test func aRealProcessRunningFromTheFolderKeepsIt() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("AgentCleanTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }

        #expect(await Task.detached { AgentCleanInUseCheck.check(folder) }.value == .free)

        // A shell that waits for input: it never opens the path, which is only
        // on its command line.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read line", folder.appendingPathComponent("server.js").path]
        process.standardInput = Pipe()
        try process.run()
        defer { process.terminate() }

        var result = AgentCleanInUseCheck.Result.free
        for _ in 0..<20 where result == .free {
            result = await Task.detached { AgentCleanInUseCheck.check(folder) }.value
            if result == .free { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        #expect(result == .inUse)
    }
}

/// A clean an AI agent asked for (#327): which rows it may move, and what it
/// must leave as the user had it. The rows are folders that are never made, and
/// the Trash is fake, as in `UnattendedSafeCleanTests`.
@MainActor
@Suite("Agent clean")
struct AgentCleanTests {
    private static func row(_ level: SafetyLevel, path existing: CacheItem? = nil) -> CacheItem {
        let folder = existing?.path.lastPathComponent ?? "com.purge.test.agent-\(UUID().uuidString).ShipIt"
        return CacheItem(
            definitionKey: folder,
            location: CacheLocation(
                path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                    .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                sizeBytes: 1_000_000,
                lastModified: .distantPast,
                folderName: folder
            ),
            appName: folder,
            safetyInfo: SafetyInfo(level: level, headline: folder, explanation: "", recoverySteps: "", reinstallCommand: nil),
            gitStatus: .clean
        )
    }

    private static func path(_ row: CacheItem) -> String {
        row.path.standardizedFileURL.path
    }

    private func makeStore(_ scans: FakeScans, trash: FakeTrash) -> PurgeStore {
        scans.hasAccess = true
        return scans.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
    }

    private static func historyEntry(for row: CacheItem) -> CleanupHistoryEntry? {
        CleanupHistoryStore.shared.archive.entries.first { entry in
            entry.deletedItems.contains { $0.path == path(row) } || entry.skippedItems.contains { $0.path == path(row) }
        }
    }

    /// Asked for everything, it still moves only the Safe row, and never one the
    /// agent did not ask for.
    @Test func itMovesOnlyTheSafeRowsItWasAskedFor() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let safe = Self.row(.safe)
        let checkFirst = Self.row(.medium)
        let notAsked = Self.row(.safe)
        store.cacheItems = [safe, checkFirst, notAsked]

        let summary = await store.performAgentClean(
            paths: [Self.path(safe), Self.path(checkFirst), "/Users/a/Documents"],
            inUseCheck: { _ in .free }
        )

        #expect(trash.trashedPaths == [Self.path(safe)])
        #expect(summary.deletedCount == 1)
        #expect(summary.skippedItems.isEmpty)
        // It worked from the rows on the list and started no scan.
        #expect(scans.developerAccesses.isEmpty)
        #expect(Self.historyEntry(for: safe)?.trigger == .agent)
    }

    @Test func aRowInUseStaysAndSaysWhy() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let free = Self.row(.safe)
        let busy = Self.row(.safe)
        let unknown = Self.row(.safe)
        store.cacheItems = [free, busy, unknown]
        let busyPath = Self.path(busy)
        let unknownPath = Self.path(unknown)

        let summary = await store.performAgentClean(paths: [Self.path(free), busyPath, unknownPath]) { url in
            switch url.standardizedFileURL.path {
            case busyPath: return .inUse
            case unknownPath: return .unavailable
            default: return .free
            }
        }

        #expect(trash.trashedPaths == [Self.path(free)])
        let reasons = Dictionary(uniqueKeysWithValues: summary.skippedItems.map { ($0.path, $0.reason) })
        #expect(reasons == [
            busyPath: AgentCleanInUseCheck.inUseReasonKey,
            unknownPath: AgentCleanInUseCheck.unavailableReasonKey,
        ])
        #expect(Set(store.cacheItems.map(Self.path)) == [busyPath, unknownPath])
    }

    /// An agent may ask again and again while its build runs.
    @Test func aCleanWhereEverythingWasInUseLeavesNoHistory() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let busy = Self.row(.safe)
        store.cacheItems = [busy]

        let summary = await store.performAgentClean(paths: [Self.path(busy)], inUseCheck: { _ in .inUse })

        #expect(trash.trashedPaths.isEmpty)
        #expect(summary.skippedItems.count == 1)
        #expect(!summary.failed)
        #expect(Self.historyEntry(for: busy) == nil)
    }

    /// A clean the user started asks nothing new.
    @Test func theUsersOwnCleanIsNotHeldByTheInUseCheck() async throws {
        let deleter = FakeTrash()
        let row = Self.row(.safe)
        let report = try await FileDeleter(trash: deleter.trash).deleteItems(at: [row.path])
        #expect(report.skippedItems.isEmpty)
        #expect(deleter.trashedPaths == [Self.path(row)])
    }

    // MARK: Staying out of the user's way

    @Test func itWaitsWhileAReviewIsOpen() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let safe = Self.row(.safe)
        store.cacheItems = [safe]

        store.showDeletionSheet = true
        let held = await store.performAgentClean(paths: [Self.path(safe)], inUseCheck: { _ in .free })
        #expect(held.skippedForAnotherClean)
        #expect(trash.trashedPaths.isEmpty)
        #expect(store.showDeletionSheet)

        store.showDeletionSheet = false
        let moved = await store.performAgentClean(paths: [Self.path(safe)], inUseCheck: { _ in .free })
        #expect(!moved.skippedForAnotherClean)
        #expect(trash.trashedPaths == [Self.path(safe)])
    }

    /// The review opens while the clean reads git, after its first look.
    @Test func itWaitsForAReviewThatOpensWhileItPrepares() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let safe = Self.row(.safe)
        store.cacheItems = [safe]

        // The clean starts, finds no review, and pauses for its git check. The
        // test's turn comes before the check's answer.
        let clean = Task { await store.performAgentClean(paths: [Self.path(safe)], inUseCheck: { _ in .free }) }
        await Task.yield()
        store.showDeletionSheet = true
        let summary = await clean.value

        #expect(summary.skippedForAnotherClean)
        #expect(trash.trashedPaths.isEmpty)
        store.showDeletionSheet = false
    }

    @Test func itWaitsForAnotherClean() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let safe = Self.row(.safe)
        store.cacheItems = [safe]
        store.isDeleting = true

        let summary = await store.performAgentClean(paths: [Self.path(safe)], inUseCheck: { _ in .free })

        #expect(summary.skippedForAnotherClean)
        #expect(trash.trashedPaths.isEmpty)
        #expect(store.isDeleting)
        store.isDeleting = false
    }

    /// The menu bar's Clean clears every tick when it ends. An agent's must not.
    @Test func itKeepsTheUsersTicksAndAlert() async {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let trash = FakeTrash()
        let store = makeStore(scans, trash: trash)
        let safe = Self.row(.safe)
        let ticked = Self.row(.medium)
        store.cacheItems = [safe, ticked]
        store.setCacheSelected(id: ticked.id, isSelected: true)
        store.errorMessage = "The user hasn't read this yet"

        _ = await store.performAgentClean(paths: [Self.path(safe)], inUseCheck: { _ in .free })

        #expect(trash.trashedPaths == [Self.path(safe)])
        #expect(store.scanSelection.cacheIDs == [ticked.id])
        #expect(store.errorMessage == "The user hasn't read this yet")
    }
}
