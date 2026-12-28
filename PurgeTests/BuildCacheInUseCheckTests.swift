import Foundation
import Testing
@testable import Purge

/// Whether a running tool is using a build cache a scheduled clean is about to
/// move. Every list here is made up, except in the one test that starts a
/// process of its own.
@Suite("Build cache in-use check")
struct BuildCacheInUseCheckTests {
    private static let home = "/Users/a"
    private static let idle = "/sbin/launchd\n/Applications/Notes.app/Contents/MacOS/Notes"

    private func check(
        _ path: String,
        openFiles: String? = "p1\ncNotes\nfcwd\nn/",
        commands: String? = idle,
        program: String? = nil
    ) -> BuildCacheInUseCheck.Result {
        BuildCacheInUseCheck.check(
            URL(fileURLWithPath: path, isDirectory: true),
            home: Self.home,
            openFiles: { openFiles },
            commands: { commands.map { Self.running($0, program: program) } }
        )
    }

    /// One command a line. Its program is the first word unless one is given.
    private static func running(_ text: String, program: String? = nil) -> [BuildCacheInUseCheck.RunningCommand] {
        text.split(whereSeparator: \.isNewline).map { line in
            .init(line: String(line), program: program ?? String(line.split(separator: " ")[0]))
        }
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
        let server = "node /Users/a/.npm/_npx/5f1c/node_modules/.bin/dev-server /Users/a/work"
        #expect(check("/Users/a/.npm/_npx", commands: server) == .inUse)
        // The download cache beside it is not what the server runs from.
        #expect(check("/Users/a/.npm/_cacache", commands: server) == .free)
    }

    @Test func aFolderWhoseNameOnlyStartsTheSameIsNotNamed() {
        #expect(check("/Users/a/.npm/_npx", commands: "/bin/cat /Users/a/.npm/_npx2/x") == .free)
        #expect(check("/Users/a/.npm/_npx", commands: "/bin/cat /Users/a/.npm/_npx2 /Users/a/.npm/_npx/x") == .inUse)
        #expect(check("/Users/a/.npm/_npx", commands: "du -sh /users/a/.NPM/_npx") == .inUse)
    }

    /// Browsers keep their caches open all day, so a scheduled clean would move
    /// little if those counted. Neither list is read for them.
    @Test func aCacheNoBuildToolKeepsIsNeverHeld() {
        let cache = "/Users/a/Library/Caches/com.google.Chrome"
        #expect(check(cache, openFiles: "p7\ncChrome\nf3\nn\(cache)/index", commands: "/bin/cat \(cache)/index") == .free)
        #expect(check(cache, openFiles: nil, commands: nil) == .free)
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
        // sccache's server stays up between builds.
        ("/Users/a/Library/Caches/Mozilla.sccache", "/opt/homebrew/bin/sccache"),
        ("/Users/a/.gradle/caches", "/usr/bin/java -Xmx512m -cp /x/launcher.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.9"),
        ("/Users/a/Library/Caches/Homebrew", "/bin/bash -p /opt/homebrew/bin/brew upgrade"),
        ("/Users/a/Library/Caches/pip", "/usr/bin/python3.12 -m pip install x"),
    ])
    func aRunningBuildToolKeepsItsCache(folder: String, command: String) {
        #expect(check(folder, commands: command) == .inUse)
    }

    /// A space in the program's path must not cut its name short.
    @Test(arguments: [
        ("/Users/a/.android/build-cache", "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java",
         " -Xmx2g -cp /x/launcher.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.9"),
        ("/Users/a/Library/Caches/go-build", "/Users/a/SDK Files/bin/go", " build ./..."),
        // npm renames its own process.
        ("/Users/a/.npm/_cacache", "npm install", ""),
    ])
    func aProgramPathWithASpaceIsReadWhole(folder: String, program: String, arguments: String) {
        #expect(check(folder, commands: program + arguments, program: program) == .inUse)
    }

    /// What the kernel returns for one process: the argument count, the path that
    /// was run, padding, the arguments, then the environment.
    private static func kernelArguments(path: String, _ arguments: [String], environment: String = "PATH=/usr/bin") -> [UInt8] {
        var bytes: [UInt8] = withUnsafeBytes(of: Int32(arguments.count)) { Array($0) }
        bytes += Array(path.utf8)
        bytes += [0, 0, 0, 0]
        for text in arguments + [environment] {
            bytes += Array(text.utf8)
            bytes.append(0)
        }
        return bytes
    }

    /// The program and its arguments come from one read, so a path with a space
    /// stays whole and an interpreter keeps the script that names the cache.
    @Test func theKernelsArgumentsAreReadApart() {
        let go = "/Users/a/SDK Files/bin/go"
        let build = BuildCacheInUseCheck.command(fromArguments: Self.kernelArguments(path: go, [go, "build", "./..."])[...])
        #expect(build == .init(line: "\(go) build ./...", program: go))

        let script = "/Users/a/.npm/_npx/5f1c/node_modules/.bin/dev-server"
        let server = BuildCacheInUseCheck.command(
            // The environment is not part of the command line.
            fromArguments: Self.kernelArguments(path: "/usr/local/bin/node", ["node", script], environment: "X=/Users/a/.npm")[...]
        )
        #expect(server == .init(line: "node \(script)", program: "node"))

        #expect(BuildCacheInUseCheck.command(fromArguments: []) == nil)
        #expect(BuildCacheInUseCheck.command(fromArguments: [1, 0, 0, 0]) == nil)
        #expect(BuildCacheInUseCheck.command(fromArguments: Self.kernelArguments(path: go, [])[...]) == nil)
        // npm renames itself over its own arguments, which leaves the rest empty.
        let npm = BuildCacheInUseCheck.command(fromArguments: Self.kernelArguments(path: "/usr/local/bin/node", ["npm install", "", ""])[...])
        #expect(npm.map(BuildCacheInUseCheck.programNames(of:)) == ["npm install", "npm"])
    }

    /// Without its arguments, an interpreter could be running anything, so the cache
    /// stays. Any other program is known by its own name.
    @Test func anInterpreterWithUnreadableArgumentsIsNeverFree() {
        func result(_ program: String) -> BuildCacheInUseCheck.Result {
            BuildCacheInUseCheck.check(
                URL(fileURLWithPath: "/Users/a/.npm/_npx", isDirectory: true),
                home: Self.home,
                openFiles: { "p1\ncNotes\nfcwd\nn/" },
                commands: { [.init(line: program, program: program, argumentsAreMissing: true)] }
            )
        }
        #expect(result("/usr/local/bin/node") == .unavailable)
        #expect(result("/opt/homebrew/bin/python3.12") == .unavailable)
        #expect(result("/Applications/Notes.app/Contents/MacOS/Notes") == .free)
    }

    /// The real list, with a real program in a folder whose name has a space.
    @Test func aRealProgramPathWithASpaceIsReadWhole() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("SDK Files \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("go")
        try fm.createSymbolicLink(at: tool, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))

        let process = Process()
        process.executableURL = tool
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }

        var found: BuildCacheInUseCheck.RunningCommand?
        for _ in 0..<20 where found == nil {
            found = await Task.detached { BuildCacheInUseCheck.liveCommands() }.value?
                .first { $0.program.contains(folder.lastPathComponent) }
            if found == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        let command = try #require(found)
        #expect(command.line == "\(command.program) 30")
        #expect(BuildCacheInUseCheck.programNames(of: command) == ["go"])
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

    /// A Safe Dev Tools cache with no row in the table is never checked, so a
    /// scheduled clean could move it in the middle of a build.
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
                    !BuildCacheInUseCheck.toolsKeepingACache(at: path.path, home: Self.home).isEmpty,
                    "\(definition.label): \(path.path) has no row in toolsByCacheFolder"
                )
            }
        }
    }

    /// Names the explanations know that no tool uses for a folder in
    /// `~/Library/Caches`, because they are folders in a project.
    private static let neverInLibraryCaches: Set<String> = [
        "node_modules", "pods", "venv", "target", "rust-target", "pycache", "storybook-static",
        "dist-newstyle", "elixir-build", "elixir-deps",
    ]

    /// App Caches lists every folder in `~/Library/Caches` the explanations know,
    /// so a Safe one that belongs to a package manager or a build needs a row too.
    @MainActor
    @Test func everyKnownToolFolderInLibraryCachesHasARow() throws {
        struct Entry: Decodable { let key: String; let tag: String; let kind: String?; let aliases: [String]? }
        let url = try #require(Bundle.main.url(forResource: "explanations", withExtension: "json"))
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        var names = entries
            .filter { $0.tag == "safe" && ["packages", "build"].contains($0.kind ?? "") }
            .flatMap { $0.aliases ?? [] }
            // Hidden and underscored names are folders in a project or a home folder.
            .filter { !$0.hasPrefix(".") && !$0.hasPrefix("_") }
            .filter { !Self.neverInLibraryCaches.contains($0.lowercased()) }
        #expect(names.count > 30)
        #expect(names.contains("Swift Package Cache"))
        // Filed under code editors, but the TypeScript compiler writes it.
        names.append("typescript")
        for name in names {
            let path = "\(Self.home)/Library/Caches/\(name)"
            #expect(
                !BuildCacheInUseCheck.toolsKeepingACache(at: path, home: Self.home).isEmpty,
                "\(path) has no row in toolsByCacheFolder"
            )
        }
    }

    /// An unreadable or empty list proves nothing, so the folder stays.
    @Test func aListThatCannotBeReadIsNeverFree() {
        #expect(check("/Users/a/.npm/_npx", openFiles: nil) == .unavailable)
        #expect(check("/Users/a/.npm/_npx", commands: nil) == .unavailable)
        #expect(check("/Users/a/.npm/_npx", commands: "") == .unavailable)
        #expect(BuildCacheInUseCheck.Result.unavailable.skipReason != nil)
        #expect(BuildCacheInUseCheck.Result.inUse.skipReason != nil)
        #expect(BuildCacheInUseCheck.Result.free.skipReason == nil)
    }

    /// The real process list and `lsof`: a process that has read its script and closed
    /// it, as Node does, still keeps the folder the script is in.
    @Test func aRealProcessRunningFromTheFolderKeepsIt() async throws {
        let fm = FileManager.default
        // Stands in for the home folder, so the folder counts as a build cache.
        let home = fm.temporaryDirectory.appendingPathComponent("BuildCacheInUseCheckTests-\(UUID().uuidString)", isDirectory: true)
        let folder = home.appendingPathComponent(".cache/act", isDirectory: true)
        let homePath = home.standardizedFileURL.path
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }

        // Only commands that name the folder are passed on, so a build tool the
        // user has running can't decide either answer.
        let spellings = OpenFileCheck.spellings(of: folder)
        let naming: BuildCacheInUseCheck.CommandLister = {
            guard let running = BuildCacheInUseCheck.liveCommands(), !running.isEmpty else { return nil }
            let idle = BuildCacheInUseCheck.RunningCommand(line: "/sbin/launchd", program: "/sbin/launchd")
            return [idle] + running.filter { BuildCacheInUseCheck.names($0.line, anyOf: spellings) }
        }
        let look: @Sendable () -> BuildCacheInUseCheck.Result = {
            BuildCacheInUseCheck.check(folder, home: homePath, commands: naming)
        }
        #expect(await Task.detached { look() }.value == .free)

        // A shell that waits for input: it never opens the path, which is only
        // on its command line.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read line", folder.appendingPathComponent("server.js").path]
        process.standardInput = Pipe()
        try process.run()
        defer { process.terminate() }

        var result = BuildCacheInUseCheck.Result.free
        for _ in 0..<20 where result == .free {
            result = await Task.detached { look() }.value
            if result == .free { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        #expect(result == .inUse)
        let program = BuildCacheInUseCheck.liveCommands()?.first { BuildCacheInUseCheck.names($0.line, anyOf: spellings) }?.program
        #expect(program == "/bin/sh")
    }
}
