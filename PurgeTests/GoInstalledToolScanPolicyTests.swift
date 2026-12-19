import Foundation
import Testing
@testable import Purge

/// Tools `go install` left (#578): one program file each, found in Go's bin
/// folder and offered only on Go's own word that it came from a released
/// module. Go is never run here: a fake answers for it.
@Suite("Go installed tool scan policy")
struct GoInstalledToolScanPolicyTests {
    private let fm = FileManager.default
    private typealias Policy = GoInstalledToolScanPolicy

    // MARK: Fixtures

    /// A home folder with Go's default bin folder and a Go program to ask.
    private func makeHome() throws -> (home: URL, bin: URL, prefix: URL) {
        let root = fm.temporaryDirectory
            .appendingPathComponent("GoInstalledToolScanPolicyTests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        let home = root.appendingPathComponent("home", isDirectory: true)
        let bin = home.appendingPathComponent("go/bin", isDirectory: true)
        let prefix = root.appendingPathComponent("homebrew", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try makeProgram(prefix.appendingPathComponent("bin/go"))
        return (home, bin, prefix)
    }

    private func cleanUp(_ home: URL) {
        try? fm.removeItem(at: home.deletingLastPathComponent())
    }

    private func makeProgram(_ url: URL, mode: Int = 0o755) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("program\n".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// What `go version -m` prints for a program `go install path@version` left.
    private func installed(_ file: URL, package: String = "golang.org/x/tools/gopls", version: String = "v0.15.3") -> String {
        """
        \(file.path): go1.22.1
        \tpath\t\(package)
        \tmod\t\(package)\t\(version)\th1:zbdOidFrPTc8Bx0YrN5QKgJ0zCjyGi0L27sKQ/bDG5o=
        \tdep\tgolang.org/x/mod\tv0.15.0\th1:SernR4v+D55NyBH2QiEQrlBAnj1ECL6AGrA5+dPaMY8=
        \tbuild\t-buildmode=exe

        """
    }

    /// What it prints for a program built from the user's own checkout.
    private func builtLocally(_ file: URL) -> String {
        """
        \(file.path): go1.22.1
        \tpath\texample.com/me/mytool
        \tmod\texample.com/me/mytool\t(devel)\t
        \tbuild\tvcs=git

        """
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [[String]] = []
        func record(_ batch: [URL]) { lock.withLock { files.append(batch.map(\.path)) } }
        var all: [[String]] { lock.withLock { files } }
    }

    private func context(
        prefix: URL,
        environment: [String: String] = [:],
        calls: Calls = Calls(),
        answer: @escaping @Sendable ([URL]) -> String?
    ) -> Policy.TestContext {
        Policy.TestContext(environment: environment, prefixes: [prefix]) { _, files, _ in
            calls.record(files)
            return answer(files)
        }
    }

    // MARK: The folder

    @Test
    func theBinFolderIsFoundTheWayGoFindsIt() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let env = ["GOENV": "off"]
        #expect(Policy.binFolder(environment: env, home: home)?.path == "/Users/someone/go/bin")
        #expect(Policy.binFolder(environment: env.merging(["GOPATH": "/Users/someone/gopath:/other"]) { $1 }, home: home)?.path
            == "/Users/someone/gopath/bin")
        #expect(Policy.binFolder(
            environment: env.merging(["GOPATH": "/Users/someone/gopath", "GOBIN": "/Users/someone/tools"]) { $1 },
            home: home
        )?.path == "/Users/someone/tools")
        // Go refuses a relative value, so Purge finds nothing.
        #expect(Policy.binFolder(environment: env.merging(["GOBIN": "tools"]) { $1 }, home: home) == nil)
        #expect(Policy.binFolder(environment: env.merging(["GOPATH": "gopath"]) { $1 }, home: home) == nil)
    }

    @Test
    func aBinFolderOutsideHomeOrBehindALinkOffersNothing() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let outside = home.deletingLastPathComponent().appendingPathComponent("outside/bin", isDirectory: true)
        try makeProgram(outside.appendingPathComponent("gopls"))
        let outsideTool = outside.appendingPathComponent("gopls")
        Policy.$testContext.withValue(context(prefix: prefix, environment: ["GOBIN": outside.path]) { _ in
            self.installed(outsideTool)
        }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [outsideTool], home: home).isEmpty)
        }

        // `~/go` is a link to another folder: the bin folder is not really there.
        let real = home.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.removeItem(at: home.appendingPathComponent("go"))
        try makeProgram(real.appendingPathComponent("bin/gopls"))
        try fm.createSymbolicLink(at: home.appendingPathComponent("go"), withDestinationURL: real)
        let linked = bin.appendingPathComponent("gopls")
        Policy.$testContext.withValue(context(prefix: prefix) { _ in self.installed(linked) }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [linked], home: home).isEmpty)
        }
    }

    @Test
    func aBinFolderInAProtectedFolderOffersNothing() throws {
        let (home, _, prefix) = try makeHome()
        defer { cleanUp(home) }
        let bin = home.appendingPathComponent("Documents/go/bin", isDirectory: true)
        let tool = bin.appendingPathComponent("gopls")
        try makeProgram(tool)
        let calls = Calls()
        Policy.$testContext.withValue(context(prefix: prefix, environment: ["GOBIN": bin.path], calls: calls) { _ in
            self.installed(tool)
        }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [tool], home: home).isEmpty)
        }
        #expect(calls.all.isEmpty)
    }

    /// `GOBIN` set to the home folder, Desktop or Downloads offers nothing,
    /// and Go is never asked about a file there.
    @Test
    func aBinFolderThatIsHomeDesktopOrDownloadsOffersNothing() throws {
        let (home, _, prefix) = try makeHome()
        defer { cleanUp(home) }
        for folder in [home, home.appendingPathComponent("Desktop"), home.appendingPathComponent("Downloads")] {
            let tool = folder.appendingPathComponent("gopls")
            try makeProgram(tool)
            let calls = Calls()
            Policy.$testContext.withValue(context(prefix: prefix, environment: ["GOBIN": folder.path], calls: calls) { _ in
                self.installed(tool)
            }) {
                #expect(Policy.installs(home: home).isEmpty, "\(folder.lastPathComponent)")
                #expect(Policy.eligiblePaths(among: [tool], home: home).isEmpty, "\(folder.lastPathComponent)")
            }
            #expect(calls.all.isEmpty, "\(folder.lastPathComponent)")
        }
    }

    /// The Go that vouches for the files is never one of them: with `GOROOT`
    /// set to `~/go`, Go's own `bin` is the folder being judged.
    @Test
    func aGoInsideTheFolderBeingJudgedIsNeverAsked() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        try makeProgram(bin.appendingPathComponent("go"))
        try fm.removeItem(at: prefix.appendingPathComponent("bin/go"))
        let calls = Calls()
        let goRoot = home.appendingPathComponent("go").path
        Policy.$testContext.withValue(context(prefix: prefix, environment: ["GOROOT": goRoot], calls: calls) { files in
            files.map { self.installed($0) }.joined()
        }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
        #expect(calls.all.isEmpty)
    }

    /// The same, when the Go on the list is a link to one in that folder.
    @Test
    func aLinkToAGoInsideTheFolderBeingJudgedIsNeverAsked() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        try makeProgram(bin.appendingPathComponent("go"))
        let listed = prefix.appendingPathComponent("bin/go")
        try fm.removeItem(at: listed)
        try fm.createSymbolicLink(at: listed, withDestinationURL: bin.appendingPathComponent("go"))
        let calls = Calls()
        Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { files in
            files.map { self.installed($0) }.joined()
        }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
        #expect(calls.all.isEmpty)
    }

    /// A file replaced while Go was reading it gets no row: what Go said
    /// may be about the old file.
    @Test
    func aFileReplacedWhileGoReadItGetsNoRow() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        let tools = Policy.$testContext.withValue(context(prefix: prefix) { files in
            try? FileManager.default.removeItem(at: gopls)
            try? Data("a newer program, longer than the first\n".utf8).write(to: gopls)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gopls.path)
            return files.map { self.installed($0) }.joined()
        }) {
            Policy.installs(home: home)
        }
        #expect(tools.isEmpty)
    }

    /// A folder excluded in Settings offers no Go tool, and an exclusion made
    /// after the scan stops the removal.
    @Test
    func anExcludedFolderOffersNoGoTool() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        let context = context(prefix: prefix) { files in files.map { self.installed($0) }.joined() }
        Policy.$testContext.withValue(context) {
            #expect(Policy.installs(home: home).map(\.name) == ["gopls"])
            #expect(Policy.eligiblePaths(among: [gopls], home: home) == [gopls.path])

            ExcludedPathsStore.write(path: bin, displayName: "Go tools")
            defer { ExcludedPathsStore.remove(path: bin) }
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
    }

    // MARK: What Go says

    @Test
    func onlyAReleasedModuleWithAChecksumCounts() {
        let gopls = URL(fileURLWithPath: "/Users/someone/go/bin/gopls")
        let mine = URL(fileURLWithPath: "/Users/someone/go/bin/mytool")
        let odd = URL(fileURLWithPath: "/Users/someone/go/bin/odd: go tool")
        let output = installed(gopls) + builtLocally(mine)
            + installed(odd, package: "example.com/odd", version: "v1.0.0")
            // A released version with no checksum, and one with no path line.
            + "/Users/someone/go/bin/nosum: go1.22.1\n\tpath\texample.com/a\n\tmod\texample.com/a\tv1.0.0\t\n"
            + "/Users/someone/go/bin/nopath: go1.22.1\n\tmod\texample.com/b\tv1.0.0\th1:abc=\n"
        let modules = Policy.parse(versionOutput: output)
        #expect(modules.keys.sorted() == [gopls.path, odd.path])
        #expect(modules[gopls.path] == Policy.Module(package: "golang.org/x/tools/gopls", version: "v0.15.3"))
        // Go's own programs name a package and no released module.
        let toolchain = "/Users/someone/go/bin/go: go1.22.1\n\tpath\tcmd/go\n\tbuild\t-buildmode=exe\n"
        #expect(Policy.parse(versionOutput: toolchain).isEmpty)
        #expect(Policy.parse(versionOutput: "").isEmpty)
        #expect(Policy.parse(versionOutput: "go version go1.22.1 darwin/arm64\n").isEmpty)
    }

    // MARK: Scan

    @Test
    func theScanOffersOnlyProgramsGoInstalled() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        let mine = bin.appendingPathComponent("mytool")
        try makeProgram(gopls)
        try makeProgram(mine)
        try makeProgram(bin.appendingPathComponent("notes.txt"), mode: 0o644)
        try makeProgram(bin.appendingPathComponent(".hidden"))
        try fm.createDirectory(at: bin.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: bin.appendingPathComponent("linked"), withDestinationURL: gopls)
        let twice = bin.appendingPathComponent("twice")
        try makeProgram(twice)
        try fm.linkItem(at: twice, to: home.appendingPathComponent("twice-other-name"))

        let calls = Calls()
        let tools = Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { files in
            // Go answers for every file it is handed, even ones it shouldn't be.
            files.map { $0.path == mine.path ? self.builtLocally($0) : self.installed($0) }.joined()
        }) {
            Policy.installs(home: home)
        }

        #expect(calls.all == [[gopls.path, mine.path]])
        #expect(tools.map(\.name) == ["gopls"])
        let tool = try #require(tools.first)
        #expect(tool.isGoInstall)
        #expect(tool.removalPaths == [gopls])
        #expect(tool.note == "golang.org/x/tools/gopls · v0.15.3")
        #expect(tool.launchAgents.isEmpty)
    }

    /// The scan sizes a tool by its one file.
    @Test
    func aToolsFileIsSized() throws {
        let (home, bin, _) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data(count: 256 * 1024).write(to: gopls)
        let sizes = FolderSizing.directorySizes(at: [gopls], split: .spread)
        #expect((sizes[gopls.standardizedFileURL.path] ?? 0) >= 256 * 1024)
    }

    @Test
    func withoutAGoProgramNothingIsOffered() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        try fm.removeItem(at: prefix.appendingPathComponent("bin/go"))
        let calls = Calls()
        Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { _ in self.installed(gopls) }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
        #expect(calls.all.isEmpty)
    }

    @Test
    func aGoThatCannotAnswerOffersNothing() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        Policy.$testContext.withValue(context(prefix: prefix) { _ in nil }) {
            #expect(Policy.installs(home: home).isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
    }

    // MARK: Gate

    @Test
    func theGateTakesOnlyTheToolsOwnFileAndAsksGoAgain() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        let other = home.appendingPathComponent("project/gopls")
        try makeProgram(other)
        let calls = Calls()
        Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { files in
            files.map { self.installed($0) }.joined()
        }) {
            // The bin folder, a folder above it and a file elsewhere are never the tool.
            #expect(Policy.eligiblePaths(among: [bin, home.appendingPathComponent("go"), other], home: home).isEmpty)
            #expect(calls.all.isEmpty)
            #expect(Policy.eligiblePaths(among: [gopls, other], home: home) == [gopls.path])
            #expect(calls.all == [[gopls.path]])
        }
    }

    @Test
    func aFileThatChangedSinceTheScanIsRefused() throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        // Rebuilt from a checkout since the scan: Go no longer vouches for it.
        Policy.$testContext.withValue(context(prefix: prefix) { files in
            files.map { self.builtLocally($0) }.joined()
        }) {
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
        // Replaced by a link to the user's own file.
        let mine = home.appendingPathComponent("project/mine")
        try makeProgram(mine)
        try fm.removeItem(at: gopls)
        try fm.createSymbolicLink(at: gopls, withDestinationURL: mine)
        let calls = Calls()
        Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { files in
            files.map { self.installed($0) }.joined()
        }) {
            #expect(Policy.eligiblePaths(among: [gopls], home: home).isEmpty)
        }
        #expect(calls.all.isEmpty)
    }

    // MARK: The delete engine

    @MainActor
    @Test
    func theDeleteEngineTrashesAToolAndSkipsItsNeighbours() async throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        let mine = bin.appendingPathComponent("mytool")
        try makeProgram(gopls)
        try makeProgram(mine)
        let trash = FakeTrash()
        let report = try await Policy.$testContext.withValue(context(prefix: prefix) { files in
            files.map { $0.path == mine.path ? self.builtLocally($0) : self.installed($0) }.joined()
        }) {
            try await FileDeleter(home: home, trash: trash.trash).deleteUserSelectedFiles(
                at: [gopls, mine, bin],
                goInstalledToolPaths: [gopls.path, mine.path, bin.path]
            )
        }
        #expect(trash.trashedPaths == [gopls.path])
        #expect(Set(report.skippedItems.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
            == [mine.path, bin.path])
    }

    /// The Go gate is reached only for a path the caller marked as a Go tool.
    @MainActor
    @Test
    func aPathNotMarkedAsAGoToolNeverPassesByTheGoGate() async throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        let trash = FakeTrash()
        let calls = Calls()
        let report = try await Policy.$testContext.withValue(context(prefix: prefix, calls: calls) { files in
            files.map { self.installed($0) }.joined()
        }) {
            try await FileDeleter(home: home, trash: trash.trash).deleteUserSelectedFiles(at: [gopls])
        }
        #expect(trash.trashedPaths.isEmpty)
        #expect(report.skippedItems.count == 1)
        #expect(calls.all.isEmpty)
    }

    /// A marked Go tool has no other gate. With `GOBIN` under Application
    /// Support the uninstaller's leftover gate would accept the path, so a
    /// file Go no longer vouches for must still be refused.
    @MainActor
    @Test
    func aGoToolGoRefusesIsNotTakenByAnotherGate() async throws {
        let (home, _, prefix) = try makeHome()
        defer { cleanUp(home) }
        let bin = home.appendingPathComponent("Library/Application Support/go-tools", isDirectory: true)
        let tool = bin.appendingPathComponent("gopls")
        try makeProgram(tool)
        #expect(AppUninstallScanPolicy.isEligibleForUninstallDeletion(tool, home: home))
        let trash = FakeTrash()
        let report = try await Policy.$testContext.withValue(
            context(prefix: prefix, environment: ["GOBIN": bin.path]) { files in
                files.map { self.builtLocally($0) }.joined()
            }
        ) {
            try await FileDeleter(home: home, trash: trash.trash)
                .deleteUserSelectedFiles(at: [tool], goInstalledToolPaths: [tool.path])
        }
        #expect(trash.trashedPaths.isEmpty)
        #expect(report.skippedItems.count == 1)
    }

    /// A program installed over the tool after the sheet opened is still one
    /// Go vouches for, but it is not the file the user ticked, so it stays.
    @MainActor
    @Test
    func aToolReplacedSinceTheSheetOpenedIsLeftAlone() async throws {
        let (home, bin, prefix) = try makeHome()
        defer { cleanUp(home) }
        let gopls = bin.appendingPathComponent("gopls")
        try makeProgram(gopls)
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let trash = FakeTrash()
        let store = fake.makeStore(fileDeleter: FileDeleter(home: home, trash: trash.trash))
        let context = context(prefix: prefix) { files in files.map { self.installed($0) }.joined() }

        let tool = try #require(Policy.$testContext.withValue(context) { Policy.installs(home: home) }.first)
        #expect(tool.goStamp == Policy.stamp(of: gopls))
        store.commandLineTools = CommandLineToolScanResult(
            standalone: [StandaloneCommandLineTool(install: tool, sizeBytes: 8, settingsFiles: [])], managed: []
        )
        store.toggleCommandLineToolSelected(id: tool.id)
        store.requestCommandLineToolRemoval()
        #expect(store.commandLineToolRemovalPlan != nil)

        // `go install` writes a new file over the old name.
        try fm.removeItem(at: gopls)
        try Data("a newer program\n".utf8).write(to: gopls)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gopls.path)
        await Policy.$testContext.withValue(context) { await store.confirmCommandLineToolRemoval() }

        #expect(trash.trashedPaths.isEmpty)
        #expect(fm.fileExists(atPath: gopls.path))
        #expect(store.commandLineTools.standalone.map(\.id) == [tool.id])
    }

    /// Go's env file behind a link that leaves home is not read either.
    @Test
    func goEnvFileBehindALinkOutOfHomeIsNotRead() throws {
        let (home, _, _) = try makeHome()
        defer { cleanUp(home) }
        let outside = home.deletingLastPathComponent().appendingPathComponent("outside-goenv")
        try Data("GOBIN=\(home.path)/elsewhere\n".utf8).write(to: outside)
        let link = home.appendingPathComponent("config/goenv")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(Policy.binFolder(environment: ["GOENV": link.path], home: home)?.path
            == home.appendingPathComponent("go/bin").path)
    }

    /// `GOENV` can name a file in Documents. It is not opened, so `GOBIN`
    /// written there is not seen and Go's default folder is used.
    @Test
    func goEnvFileInAProtectedFolderIsNotRead() throws {
        let (home, _, _) = try makeHome()
        defer { cleanUp(home) }
        let protected = home.appendingPathComponent("Documents/goenv")
        try fm.createDirectory(at: protected.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("GOBIN=\(home.path)/elsewhere\n".utf8).write(to: protected)
        #expect(Policy.binFolder(environment: ["GOENV": protected.path], home: home)?.path
            == home.appendingPathComponent("go/bin").path)
        let allowed = home.appendingPathComponent("config/goenv")
        try fm.createDirectory(at: allowed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("GOBIN=\(home.path)/elsewhere\n".utf8).write(to: allowed)
        #expect(Policy.binFolder(environment: ["GOENV": allowed.path], home: home)?.path
            == home.appendingPathComponent("elsewhere").path)
    }

    /// Clean Safe Items and scheduled cleans go through `evaluate`, which
    /// knows nothing of Go's bin folder.
    ///
    /// `evaluate` judges paths against the real home, and for a folder named
    /// `bin` it lists the folder above for .NET project files. So the Go
    /// folder here has a name no Mac has: nothing of the user's is listed,
    /// and the user's own `~/go` is never touched.
    @Test
    func theCacheGateRefusesGosBinFolder() {
        let parent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        for path in ["go/bin", "go/bin/gopls"] {
            #expect(DeletionSafetyPolicy.evaluate(parent.appendingPathComponent(path)) != .allow, "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: parent.path))
    }
}
