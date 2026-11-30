import Foundation
import Testing
@testable import Purge

/// The last Everything else walk, saved in `last-scan.json` so the page shows it
/// at once and walks again behind it. The file must never name anything in a
/// protected place, the figures must survive that, and the saved walk must never
/// count as this session's. Driven with `FakeScans` and temporary files, so
/// nothing here walks this Mac or touches the real saved scan.
@MainActor
@Suite("Everything else saved walk")
struct EverythingElseSavedWalkTests {
    private let gb: Int64 = 1_000_000_000
    private let build = "test-build"

    private func root(
        _ group: EverythingElseGroup,
        _ path: String,
        _ kind: EverythingElseMeasureRoot.Kind = .children
    ) -> EverythingElseMeasureRoot {
        EverythingElseMeasureRoot(group: group, url: URL(fileURLWithPath: path, isDirectory: true), kind: kind, isLockedWithoutAccess: false)
    }

    private func finishedWalk(home: String, bytes: Int64 = 30_000_000_000) -> (EverythingElseMeasurement, [EverythingElseMeasureRoot]) {
        let containers = root(.appData, "\(home)/Library/Containers")
        let library = root(.appData, "\(home)/Library", .childrenExcept(["containers", "caches"]))
        let dotFolders = root(.developer, home, .hiddenChildren)
        let photos = root(.mediaLibraries, "\(home)/Pictures/Photos Library.photoslibrary", .whole)
        let mail = EverythingElseMeasureRoot(
            group: .mailAndMessages,
            url: URL(fileURLWithPath: "\(home)/Library/Mail", isDirectory: true),
            kind: .whole,
            isLockedWithoutAccess: true
        )
        let missing = root(.otherApps, "/Users/Shared/Epic Games")
        // A Steam library the user put in Documents: its path is not fixed.
        let steam = root(.otherApps, "\(home)/Documents/SteamLibrary/steamapps/common")
        var measurement = EverythingElseMeasurement(access: .full)
        measurement.apply(.planned([containers, library, dotFolders, photos, mail, missing, steam]))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: containers, folders: [
            OverviewSizedItem(path: "\(home)/Library/Containers/com.example.secret", bytes: bytes),
            OverviewSizedItem(path: "\(home)/Library/Containers/com.example.small", bytes: 2 * gb)
        ], looseFileBytes: 1 * gb)))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: library, folders: [
            OverviewSizedItem(path: "\(home)/Library/Safari", bytes: 3 * gb),
            OverviewSizedItem(path: "\(home)/Library/Fonts", bytes: 4 * gb),
            OverviewSizedItem(path: "\(home)/Library/Mobile Documents", bytes: 10 * gb)
        ], looseFileBytes: 0)))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: steam, folders: [
            OverviewSizedItem(path: "\(home)/Documents/SteamLibrary/steamapps/common/Hades", bytes: 8 * gb)
        ], looseFileBytes: 0)))
        measurement.apply(.steamGames([
            SteamGame(appID: "1145360", name: "Hades", installPath: "\(home)/Documents/SteamLibrary/steamapps/common/Hades")
        ]))
        measurement.apply(.commandLineTools(["\(home)/.hermes": "hermes"]))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: dotFolders, folders: [
            OverviewSizedItem(path: "\(home)/.cache", bytes: 5 * gb)
        ], looseFileBytes: 0)))
        measurement.apply(.measured(EverythingElseMeasuredRoot(root: photos, totalBytes: 6 * gb)))
        measurement.apply(.skipped(mail, locked: true))
        measurement.apply(.skipped(missing, locked: false))
        measurement.apply(.macOS(14 * gb))
        measurement.isComplete = true
        measurement.completedAt = Date(timeIntervalSince1970: 1_800_000_000)
        return (measurement, [containers, library, dotFolders, photos])
    }

    // MARK: The saved form

    @Test func aSavedWalkReadsBackAsItWasMarkedSaved() throws {
        let (measurement, _) = finishedWalk(home: "/Users/alice")
        let saved = try #require(SavedEverythingElse(measurement))
        let decoded = try JSONDecoder().decode(SavedEverythingElse.self, from: JSONEncoder().encode(saved))

        var expected = measurement
        expected.isSaved = true
        #expect(decoded.measurement == expected)
        #expect(decoded.measurement.steamGames.count == 1)
        #expect(decoded.measurement.commandLineTools == ["/Users/alice/.hermes": "hermes"])
        #expect(!measurement.isSaved)
    }

    @Test func anUnfinishedWalkIsNeverSaved() {
        var measurement = EverythingElseMeasurement(access: .full)
        measurement.apply(.planned([root(.appData, "/Users/alice/Library/Containers")]))
        #expect(SavedEverythingElse(measurement) == nil)
    }

    /// Folders without their names add up to what they did with them, in a
    /// root claimed whole and in one that is not.
    @Test func unnamedFoldersKeepEveryGroupFigure() throws {
        let home = "/Users/alice"
        let (measurement, _) = finishedWalk(home: home)
        var saved = try #require(SavedEverythingElse(measurement))
        saved.unnameFolders { _ in true }
        #expect(saved.measuredRoots.allSatisfy { $0.folders.isEmpty })

        // A category already counts part of one container.
        let claimed = [OverviewSizedItem(path: "\(home)/Library/Containers/com.example.secret/Data/Library/Caches", bytes: 7 * gb)]
        let before = EverythingElseBreakdown(measurement: measurement, claimedFirst: claimed, everythingElseBytes: 500 * gb)
        let after = EverythingElseBreakdown(measurement: saved.measurement, claimedFirst: claimed, everythingElseBytes: 500 * gb)
        for group in EverythingElseGroup.measured {
            #expect(after[group]?.bytes == before[group]?.bytes, Comment(rawValue: group.rawValue))
        }
        #expect(after[.appData]?.bytes == (30 + 2 + 1 - 7 + 3 + 4 + 10) * gb)
        #expect(after[.appData]?.folders.isEmpty == true)
    }

    // MARK: The file

    @Test func theFileNamesNothingInAProtectedPlace() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appendingPathComponent("home", isDirectory: true)
        // The protected folders themselves are real folders here, as on a Mac.
        for relative in ["Library/Safari", "Library/Mobile Documents", "Library/Containers", "Documents"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(relative), withIntermediateDirectories: true)
        }
        let file = folder.appendingPathComponent(LastScanStore.fileName)
        let (measurement, _) = finishedWalk(home: home.path)
        let store = LastScanStore(fileURL: file, appBuild: build, home: home)

        store.saveEverythingElse(try #require(SavedEverythingElse(measurement)))
        store.flush()

        let text = try String(contentsOf: file, encoding: .utf8)
        // Nothing inside a protected folder is named, and a root inside one
        // goes with its hints.
        #expect(!text.contains("com.example.secret"))
        #expect(!text.contains("com.example.small"))
        #expect(!text.contains("SteamLibrary"))
        #expect(!text.contains("Hades"))
        // The protected folders themselves keep their names, the same on every Mac.
        #expect(text.contains("Library/Safari"))
        #expect(text.contains("Library/Mobile Documents"))
        #expect(text.contains("Fonts"))
        #expect(text.contains(".cache"))
        #expect(text.contains(".hermes"))

        let loaded = try #require(store.load()?.everythingElse?.measurement)
        #expect(loaded.isSaved)
        #expect(loaded.commandLineTools == ["\(home.path)/.hermes": "hermes"])
        let shown = EverythingElseBreakdown(measurement: loaded, claimedFirst: [], everythingElseBytes: 500 * gb)
        let walked = EverythingElseBreakdown(measurement: measurement, claimedFirst: [], everythingElseBytes: 500 * gb)
        #expect(shown[.appData]?.bytes == walked[.appData]?.bytes)
        #expect(shown.macOSBytes == 14 * gb)

        // A Large Files row in iCloud Drive is still taken out of App Data, as
        // on a live walk: the folder holding it kept its name.
        let iCloudFile = [OverviewSizedItem(path: "\(home.path)/Library/Mobile Documents/com~apple~CloudDocs/film.mov", bytes: 6 * gb)]
        let shownClaimed = EverythingElseBreakdown(measurement: loaded, claimedFirst: iCloudFile, everythingElseBytes: 500 * gb)
        let walkedClaimed = EverythingElseBreakdown(measurement: measurement, claimedFirst: iCloudFile, everythingElseBytes: 500 * gb)
        #expect(shownClaimed[.appData]?.bytes == walkedClaimed[.appData]?.bytes)
        #expect(shownClaimed[.appData]?.bytes == (walked[.appData]?.bytes ?? 0) - 6 * gb)
    }

    /// A clean forgets its folders: their bytes are in the Trash now, so the
    /// saved walk drops them rather than keeping them unnamed.
    @Test func aCleanedFolderLeavesTheSavedWalk() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(LastScanStore.fileName)
        let home = "/Users/alice"
        let (measurement, _) = finishedWalk(home: home)
        let store = LastScanStore(fileURL: file, appBuild: build, home: URL(fileURLWithPath: home, isDirectory: true))
        store.saveEverythingElse(try #require(SavedEverythingElse(measurement)))
        store.forget(paths: ["\(home)/.cache", "\(home)/.hermes"])
        store.flush()

        let saved = try #require(store.load()?.everythingElse)
        let dotFolders = try #require(saved.measuredRoots.first { $0.root.kind == .hiddenChildren })
        #expect(dotFolders.folders.isEmpty)
        #expect(dotFolders.unlistedBytes == 0)
        #expect(saved.commandLineTools?.isEmpty == true)
    }

    // MARK: In the store

    @Test func theSavedWalkShowsAtOnceAndANewOneReplacesIt() async throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent(LastScanStore.fileName)
        let fake = FakeScans()
        defer {
            fake.cleanUp()
            try? FileManager.default.removeItem(at: folder)
        }
        // A real home folder on disk: the containers folder must exist for the
        // file to name it, as it does on every Mac.
        let home = folder.appendingPathComponent("home", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: home + "/Library/Containers", withIntermediateDirectories: true)
        let (old, roots) = finishedWalk(home: home)
        try writeSnapshot(old, to: file)
        fake.hasAccess = true
        // The file's home is the fake one, so its containers count as protected.
        let lastScan = LastScanStore(fileURL: file, appBuild: build, home: URL(fileURLWithPath: home, isDirectory: true))
        let store = fake.makeStore(lastScanStore: lastScan)
        await store.loadLastScan()

        #expect(store.everythingElseMeasurement?.isSaved == true)
        #expect(store.everythingElsePhase == .ready)
        // Shown, but not this session's: opening the page still walks again.
        #expect(!store.hasSessionResults(for: .everythingElse))
        #expect(fake.everythingElseAccesses.isEmpty)

        let containers = roots[0]
        fake.holdsEverythingElse = true
        fake.everythingElseEvents = [
            .planned([containers]),
            .measured(EverythingElseMeasuredRoot(root: containers, folders: [
                OverviewSizedItem(path: "\(home)/Library/Containers/com.example.secret", bytes: 90 * gb)
            ], looseFileBytes: 0))
        ]
        store.showEverythingElsePage()
        #expect(await eventually { store.scanQueue.active == .everythingElse && store.everythingElseRefreshProgress?.finishedGroups == 1 })
        #expect(store.everythingElsePhase == .refreshing)
        // The saved map stays up, untouched, while the new walk runs.
        #expect(store.everythingElseMeasurement?.isSaved == true)
        #expect(store.everythingElseRefreshProgress == EverythingElseRefreshProgress(finishedGroups: 1, plannedGroups: 1))
        let during = store.everythingElseBreakdown(totalBytes: 1000 * gb, freeBytes: 500 * gb, trashBytes: 0)
        #expect(during?.isComplete == true)
        #expect(during?.macOSBytes == 14 * gb)

        fake.finishHeldEverythingElse()
        #expect(await eventually { isIdle(store) })
        #expect(store.everythingElsePhase == .ready)
        #expect(store.everythingElseRefreshProgress == nil)
        #expect(store.everythingElseRefreshLandedCount == 1)
        #expect(store.everythingElseMeasurement?.isSaved == false)
        #expect(store.hasSessionResults(for: .everythingElse))
        let after = store.everythingElseBreakdown(totalBytes: 1000 * gb, freeBytes: 500 * gb, trashBytes: 0)
        #expect(after?[.appData]?.bytes == 90 * gb)

        // The new walk replaced the saved one on disk.
        lastScan.flush()
        let reread = try #require(LastScanStore(fileURL: file, appBuild: build).load()?.everythingElse)
        #expect(reread.measuredRoots.count == 1)
        #expect(reread.measuredRoots.first?.unlistedBytes == 90 * gb)
    }

    @Test func stoppingTheNewWalkKeepsTheSavedMap() async throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent(LastScanStore.fileName)
        let fake = FakeScans()
        defer {
            fake.cleanUp()
            try? FileManager.default.removeItem(at: folder)
        }
        let (old, _) = finishedWalk(home: "/Users/alice")
        try writeSnapshot(old, to: file)
        fake.hasAccess = true
        let store = fake.makeStore(lastScanStore: LastScanStore(fileURL: file, appBuild: build))
        await store.loadLastScan()

        fake.holdsEverythingElse = true
        store.showEverythingElsePage()
        #expect(await eventually { store.scanQueue.active == .everythingElse })
        store.stopEverythingElse()
        #expect(await eventually { isIdle(store) })
        #expect(store.everythingElsePhase == .ready)
        #expect(store.everythingElseMeasurement?.isSaved == true)
        #expect(store.everythingElseRefreshLandedCount == 0)
    }

    /// A walk saved with Full Disk Access is not shown without it, and the
    /// other way round: the page walks with the access it has now.
    @Test func aWalkSavedWithOtherAccessIsNotShown() async throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent(LastScanStore.fileName)
        let fake = FakeScans()
        defer {
            fake.cleanUp()
            try? FileManager.default.removeItem(at: folder)
        }
        let (old, _) = finishedWalk(home: "/Users/alice")
        try writeSnapshot(old, to: file)
        fake.hasAccess = false
        let store = fake.makeStore(lastScanStore: LastScanStore(fileURL: file, appBuild: build))
        await store.loadLastScan()
        #expect(store.everythingElseMeasurement == nil)
        #expect(store.everythingElsePhase == .notMeasured)
    }

    /// The walk is handed what the other tabs sized this session, so it can
    /// count those folders without reading them again. Dev Tools hands its
    /// sizes over while its git check still runs: the check changes how safe
    /// a row is, not how big.
    @Test func theWalkIsHandedDevToolsSizesBeforeTheGitCheck() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        fake.holdsGitStatus = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let caches = home.appendingPathComponent(".gradle/caches", isDirectory: true)
        let tool = DevTool(
            definitionKey: "gradle",
            toolName: "Gradle",
            paths: [caches],
            sizeBytes: 63 * gb,
            pathSizeBytesByPath: [caches.standardizedFileURL.path: 63 * gb],
            isDetected: true,
            safetyInfo: SafetyInfo(level: .safe, headline: "Gradle", explanation: "", recoverySteps: "", reinstallCommand: nil)
        )
        fake.developerEvents = [
            .devToolFound(tool),
            .devToolSizeResolved(id: tool.id, pathSizeBytesByPath: tool.pathSizeBytesByPath, sizeBytes: tool.sizeBytes, lastModified: .distantPast)
        ]
        let store = fake.makeStore()
        // The scan waits on the held git check, so it runs on its own.
        let scan = Task { await store.scanDeveloper() }
        #expect(await eventually { store.devTools.count == 1 })
        // The git check is held, so the Overview still waits on Dev Tools.
        #expect(store.overviewPhase(for: .devTools) == .scanning)

        store.showEverythingElsePage()
        #expect(await eventually { isIdle(store) && fake.everythingElseKnownSizes.count == 1 })
        #expect(fake.everythingElseKnownSizes.first?[caches.path] == 63 * gb)
        fake.finishHeldGitStatus()
        await scan.value
    }

    /// A tool whose total is not split by folder carries it all on its first
    /// folder, which is not that folder's size, so the walk reads both.
    @Test func aToolWithoutPerFolderSizesIsWalked() {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = fake.makeStore()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let first = home.appendingPathComponent(".gradle/caches", isDirectory: true)
        let second = home.appendingPathComponent(".gradle/wrapper/dists", isDirectory: true)
        let split = home.appendingPathComponent(".m2/repository", isDirectory: true)
        let safety = SafetyInfo(level: .safe, headline: "t", explanation: "", recoverySteps: "", reinstallCommand: nil)
        store.devTools = [
            DevTool(definitionKey: "gradle", toolName: "Gradle", paths: [first, second], sizeBytes: 9 * gb,
                    pathSizeBytesByPath: [:], isDetected: true, safetyInfo: safety),
            DevTool(definitionKey: "maven", toolName: "Maven", paths: [split], sizeBytes: 2 * gb,
                    pathSizeBytesByPath: [split.standardizedFileURL.path: 2 * gb], isDetected: true, safetyInfo: safety)
        ]
        let sizes = store.sizesMeasuredByOtherTabs()
        #expect(sizes[first.path] == nil)
        #expect(sizes[second.path] == nil)
        #expect(sizes[split.path] == 2 * gb)
    }

    // MARK: Helpers

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverythingElseSavedWalkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeSnapshot(_ measurement: EverythingElseMeasurement, to file: URL) throws {
        var snapshot = LastScanSnapshot(appBuild: build)
        snapshot.everythingElse = try #require(SavedEverythingElse(measurement))
        try JSONEncoder().encode(snapshot).write(to: file)
    }

    private func isIdle(_ store: PurgeStore) -> Bool {
        store.scanQueueTask == nil && !store.scanQueue.isRunning && !store.isScanningAll && !store.isMeasuringEverythingElse
    }
}
