import Foundation
import Testing
@testable import Purge

/// Command-line tools from the last scan (#578): shown at once on a reopen,
/// never tickable, and scanned first while their section is open.
@MainActor
@Suite("Command-line tools from the last scan")
struct CommandLineToolLastScanTests {
    private let fm = FileManager.default
    private let build = "test-build"

    // MARK: The saved row

    /// The file holds what the row shows. The manager's program, its arguments
    /// and its environment are never written, so none can be read back.
    @Test
    func aSavedRowKeepsNoCommand() throws {
        let tool = PackageManagerTool(
            manager: .npm,
            name: "typescript",
            locations: [URL(fileURLWithPath: "/opt/tools/lib/node_modules/typescript")],
            context: "Node 20.20.0",
            executable: URL(fileURLWithPath: "/opt/tools/bin/secret-npm"),
            arguments: ["uninstall", "-g", "secret-argument"],
            environment: ["SECRET_VARIABLE": "secret-value"],
            sizeBytes: 5_000
        )
        var snapshot = LastScanSnapshot(appBuild: build)
        snapshot.commandLineTools = .init(savedAt: Date(), rows: [SavedCommandLineTool(tool)])
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)

        #expect(json.contains("typescript"))
        #expect(!json.contains("secret"))
        #expect(!json.contains("SECRET"))
        let decoded = try JSONDecoder().decode(LastScanSnapshot.self, from: Data(json.utf8))
        #expect(decoded == snapshot)
        let row = try #require(decoded.commandLineTools?.rows.first?.restored)
        #expect(row.id == tool.id)
        #expect(row.packageManager == .npm)
        #expect(row.context == "Node 20.20.0")
        #expect(row.sizeBytes == 5_000)
    }

    @Test
    func aRowThisBuildCannotShowIsLeftOut() {
        var row = SavedCommandLineTool(standalone(URL(fileURLWithPath: "/opt/tools/.tool")))
        #expect(row.restored != nil)
        row.manager = "a-manager-from-another-build"
        #expect(row.restored == nil)
        row.manager = nil
        row.locations = []
        #expect(row.restored == nil)
    }

    @Test
    func aRemovedPathTakesItsSavedToolAlong() {
        let kept = URL(fileURLWithPath: "/opt/tools/.kept")
        let gone = URL(fileURLWithPath: "/opt/tools/.gone")
        var snapshot = LastScanSnapshot(appBuild: build)
        snapshot.commandLineTools = .init(savedAt: Date(), rows: [
            SavedCommandLineTool(standalone(kept)),
            SavedCommandLineTool(standalone(gone))
        ])
        snapshot.removeRows { $0.path == gone.path }
        #expect(snapshot.commandLineTools?.rows.map(\.locations) == [[kept]])
    }

    // MARK: The store

    /// Saved tools show before any scan, and nothing about them is live: no
    /// result for the step, nothing to tick, no removal to open.
    @Test
    func savedToolsShowAtOnceAndCannotBeTicked() async throws {
        let (fake, file, folder) = try setUp()
        defer { tearDown(fake, file) }
        let store = fake.makeStore(lastScanStore: LastScanStore(fileURL: file, appBuild: build))
        await store.loadLastScan()

        #expect(store.lastScanRows.commandLineTools.map(\.id) == [folder.path])
        #expect(store.lastScanRows.savedAt[.commandLineTools] != nil)
        #expect(store.commandLineTools.isEmpty)
        #expect(!store.hasSessionResults(for: .commandLineTools))

        store.toggleCommandLineToolSelected(id: folder.path)
        store.setAllCommandLineToolsSelected(true, ids: [folder.path])
        #expect(store.commandLineToolSelectedIDs.isEmpty)
        store.requestCommandLineToolRemoval()
        #expect(store.commandLineToolRemovalPlan == nil)
        #expect(!store.requestCommandLineToolRemoval(forToolID: folder.path))
        #expect(store.selectedCommandLineTools.isEmpty)
        #expect(store.selectedPackageManagerTools.isEmpty)
    }

    @Test
    func aScanThatFindsTheToolTakesItsSavedTwinsPlace() async throws {
        let (fake, file, folder) = try setUp()
        defer { tearDown(fake, file) }
        fake.commandLineTools = CommandLineToolScanResult(standalone: [standalone(folder, size: 7_000)], managed: [])
        let store = fake.makeStore(lastScanStore: LastScanStore(fileURL: file, appBuild: build))
        await store.loadLastScan()

        store.requestScanIfNeeded(.commandLineTools)
        #expect(await eventually { store.hasSessionResults(for: .commandLineTools) })
        #expect(store.lastScanRows.commandLineTools.isEmpty)
        #expect(store.commandLineTools.standalone.map(\.id) == [folder.path])

        // The finished list replaces the saved one in the file.
        #expect(await eventually { store.lastScanWriteCount > 0 && store.lastScanWriteTask == nil })
        store.lastScanStore?.flush()
        let written = try #require(LastScanStore(fileURL: file, appBuild: build).load())
        #expect(written.commandLineTools?.rows.map(\.sizeBytes) == [7_000])
    }

    @Test
    func aScanThatFindsNothingDropsTheSavedTool() async throws {
        let (fake, file, _) = try setUp()
        defer { tearDown(fake, file) }
        let store = fake.makeStore(lastScanStore: LastScanStore(fileURL: file, appBuild: build))
        await store.loadLastScan()

        store.requestScanIfNeeded(.commandLineTools)
        #expect(await eventually { store.hasSessionResults(for: .commandLineTools) })
        #expect(store.lastScanRows.commandLineTools.isEmpty)
        #expect(await eventually { store.lastScanWriteCount > 0 && store.lastScanWriteTask == nil })
        store.lastScanStore?.flush()
        let written = try #require(LastScanStore(fileURL: file, appBuild: build).load())
        #expect(written.commandLineTools?.rows.isEmpty == true)
    }

    // MARK: The queue

    @Test
    func theToolsScanRunsFirstWhileItsSectionIsOpen() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        let store = fake.makeStore()
        store.uninstallSection = .commandLineTools

        store.requestUninstallerScans()
        #expect(await eventually { !store.scanQueue.isRunning })
        #expect(fake.events.first == "commandLineTools")
        #expect(fake.events.count == 3)
    }

    @Test
    func theToolsScanRunsLastFromInstalledApps() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        let store = fake.makeStore()

        store.requestUninstallerScans()
        #expect(await eventually { !store.scanQueue.isRunning })
        #expect(fake.events.last == "commandLineTools")
        #expect(fake.events.count == 3)
    }

    // MARK: Helpers

    private func standalone(_ folder: URL, size: Int64 = 4_000) -> StandaloneCommandLineTool {
        StandaloneCommandLineTool(
            install: CommandLineToolInstall(
                name: "tool", folder: folder, shims: [], launchAgents: [], kept: [], source: .shim
            ),
            sizeBytes: size,
            settingsFiles: []
        )
    }

    /// A fake scan and a saved file with one script-installed tool in it.
    private func setUp() throws -> (FakeScans, URL, URL) {
        let root = fm.temporaryDirectory
            .appendingPathComponent("CommandLineToolLastScanTests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent(".tool", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(LastScanStore.fileName)
        var snapshot = LastScanSnapshot(appBuild: build)
        snapshot.commandLineTools = .init(
            savedAt: Date(timeIntervalSinceNow: -24 * 60 * 60),
            rows: [SavedCommandLineTool(standalone(folder.standardizedFileURL))]
        )
        try JSONEncoder().encode(snapshot).write(to: file)
        return (FakeScans(), file, folder.standardizedFileURL)
    }

    private func tearDown(_ fake: FakeScans, _ file: URL) {
        fake.cleanUp()
        try? fm.removeItem(at: file.deletingLastPathComponent())
    }
}
