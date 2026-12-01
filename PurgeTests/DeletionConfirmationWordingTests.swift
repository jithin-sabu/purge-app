import Foundation
import Testing
@testable import Purge

/// What the main confirm sheet says before a clean (#508). The sheet holds every
/// warning: a permanent note for what skips the Trash, and one caution note for
/// Check First picks, projects with changes not committed to git, and folders
/// with no lockfile. The last two were alerts after the sheet; now they are read
/// once, in the sheet. The Not Sure alert stays, and talks only about the Not
/// Sure folders, which always go to the Trash.
/// No test reaches the engine. The paths do not exist on disk.
@MainActor
@Suite("Deletion confirmation wording")
struct DeletionConfirmationWordingTests {
    private let home = FileManager.default.homeDirectoryForCurrentUser

    private func candidate(
        _ url: URL,
        title: String? = nil,
        level: SafetyLevel = .medium,
        reinstallSafety: ReinstallSafetyStatus = .notApplicable,
        gitStatus: GitWorktreeStatus = .unknown
    ) -> PurgeStore.DeletionCandidate {
        PurgeStore.DeletionCandidate(
            title: title ?? url.lastPathComponent,
            path: url,
            sizeBytes: 1,
            safetyInfo: SafetyInfo(level: level, headline: url.lastPathComponent, explanation: "", recoverySteps: "", reinstallCommand: nil),
            reinstallCommand: nil,
            subtitle: nil,
            reinstallSafety: reinstallSafety,
            gitStatus: gitStatus
        )
    }

    private func unusedPath(_ relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative, isDirectory: true)
            .appendingPathComponent("PurgeConfirmWordingTests-\(UUID().uuidString)", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: url.path))
        return url
    }

    private func unusedDevicePath() throws -> URL {
        let url = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: url.path))
        return url
    }

    /// Opens the Not Sure alert. Any `.unknown` pick stops the flow there.
    private func notSureMessage(_ store: PurgeStore, _ picks: [PurgeStore.DeletionCandidate]) throws -> String {
        store.presentDeletionSheet(candidates: picks)
        store.userConfirmedDeletionFromPrimarySheet()
        try #require(store.showHighRiskDeletionSecondConfirm)
        let message = store.highRiskDeletionSecondConfirmMessage
        store.cancelHighRiskDeletionSecondStep()
        return message
    }

    @Test func notSureAlertSaysTheTrash() throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()

        let message = try notSureMessage(store, [candidate(try unusedPath("Library/Caches"), level: .unknown)])

        #expect(message.contains("so you can put them back"))
    }

    /// The simulator is named in the sheet's permanent note. The alert, which is
    /// about the Not Sure folders, doesn't repeat it.
    @Test func notSureAlertLeavesASimulatorToTheSheet() throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        let device = candidate(try unusedDevicePath(), title: "iPhone 16 Pro")
        let picks = [candidate(try unusedPath("Library/Caches"), level: .unknown), device]

        let message = try notSureMessage(store, picks)
        let permanentIDs = store.permanentlyDeletedCandidateIDs(in: picks)

        #expect(!message.contains("simctl"))
        #expect(permanentIDs == [device.id])
        let points = DeletionConfirmSheet.permanentPoints(picks.filter { permanentIDs.contains($0.id) })
        #expect(points.map(\.names) == ["iPhone 16 Pro"])
        #expect(points.map(\.outcome) == ["Can't be put back"])
    }

    @Test func oneCheckFirstPickIsNamed() throws {
        let points = DeletionConfirmSheet.cautionPoints(trash: [candidate(try unusedPath("Developer"), title: "node_modules in site")])

        #expect(points.map(\.names) == ["node_modules in site"])
        #expect(points.map(\.sentence) == ["node_modules in site may hold something you'd miss. If you're unsure, cancel and untick it."])
    }

    @Test func checkFirstNamesTwoThenCounts() throws {
        let picks = try ["one", "two", "three", "four"].map { candidate(try unusedPath("Developer"), title: $0) }

        let points = DeletionConfirmSheet.cautionPoints(trash: picks)

        #expect(points.map(\.names) == ["one, two and 2 more"])
        #expect(points.map(\.outcome) == ["May hold something you'd miss. If you're unsure about one, cancel and untick it."])
    }

    /// The unsaved-git alert's warning, now a line in the caution note, naming
    /// the project: the folder the git check found the changes in.
    @Test func uncommittedChangesNameTheProject() throws {
        let project = try unusedPath("Developer")
        let folder = project.appendingPathComponent("node_modules", isDirectory: true)
        let pick = candidate(folder, level: .safe, gitStatus: .dirty)

        let points = DeletionConfirmSheet.cautionPoints(trash: [pick])

        #expect(points.map(\.names) == [project.lastPathComponent])
        #expect(points.map(\.sentence) == ["Changes in \(project.lastPathComponent) aren't committed to git. Back up your work first."])
        #expect(DeletionConfirmSheet.rowNotes(for: pick) == ["Changes not committed to git"])
    }

    /// The missing-lockfile alert's warning, now a line in the caution note.
    @Test func missingLockfileIsNamed() throws {
        let pick = candidate(try unusedPath("Developer"), title: "node_modules in site", level: .safe, reinstallSafety: .missingLockfile)

        let points = DeletionConfirmSheet.cautionPoints(trash: [pick])

        #expect(points.map(\.sentence) == ["No lockfile found for node_modules in site, so reinstalling may get slightly different versions."])
        #expect(DeletionConfirmSheet.rowNotes(for: pick) == ["No lockfile"])
    }

    /// The Not Sure layout has its own header for what to check, so the note
    /// keeps only the git and lockfile points there.
    @Test func notSureLayoutLeavesOutCheckFirst() throws {
        let picks = [
            candidate(try unusedPath("Developer"), title: "worktree"),
            candidate(try unusedPath("Developer"), title: "node_modules in site", level: .safe, reinstallSafety: .missingLockfile),
        ]

        let points = DeletionConfirmSheet.cautionPoints(trash: picks, includesCheckFirst: false)

        #expect(points.map(\.names) == ["node_modules in site"])
    }

    @Test func safeOnlyHasNoNotes() throws {
        let points = DeletionConfirmSheet.cautionPoints(trash: [candidate(try unusedPath("Library/Caches"), level: .safe)])

        #expect(points.isEmpty)
    }

    /// Two locations of one grouped cache row share a title. The note names it
    /// once, so it takes the singular wording (#508 review).
    @Test func aRepeatedNameTakesTheSingular() throws {
        let picks = try [candidate(try unusedPath("Library/Caches"), title: "Chrome"), candidate(try unusedPath("Library/Caches"), title: "Chrome")]

        let points = DeletionConfirmSheet.cautionPoints(trash: picks)

        #expect(points.map(\.sentence) == ["Chrome may hold something you'd miss. If you're unsure, cancel and untick it."])
    }

    /// Return confirms only a plain clean: never with a permanent pick, and not
    /// with a pick that has changes not committed to git or no lockfile, which
    /// took a second click in an alert before (#508).
    @Test func returnConfirmsOnlyAPlainClean() throws {
        let plain = candidate(try unusedPath("Library/Caches"), level: .safe, gitStatus: .clean)
        let dirty = candidate(try unusedPath("Developer"), level: .safe, gitStatus: .dirty)
        let noLockfile = candidate(try unusedPath("Developer"), level: .safe, reinstallSafety: .missingLockfile, gitStatus: .clean)
        let device = candidate(try unusedDevicePath())

        #expect(DeletionConfirmSheet.returnConfirms(permanent: [], trash: [plain]))
        #expect(!DeletionConfirmSheet.returnConfirms(permanent: [device], trash: [plain]))
        #expect(!DeletionConfirmSheet.returnConfirms(permanent: [], trash: [plain, dirty]))
        #expect(!DeletionConfirmSheet.returnConfirms(permanent: [], trash: [noLockfile]))
    }

    /// A package manager deletes permanently, so Return doesn't confirm that sheet.
    @Test func returnDoesNotConfirmAPackageManagerRemoval() {
        let folder = home.appendingPathComponent(".local/share/PurgeConfirmWordingTests-\(UUID().uuidString)", isDirectory: true)
        let managed = PackageManagerTool(
            manager: .npm, name: "eslint", locations: [folder], context: nil,
            executable: URL(fileURLWithPath: "/opt/homebrew/bin/npm"), arguments: ["uninstall", "-g", "eslint"], environment: [:]
        )

        #expect(CommandLineToolReviewSheet.returnConfirms(for: CommandLineToolRemovalPlan(tools: [], managed: [])))
        #expect(!CommandLineToolReviewSheet.returnConfirms(for: CommandLineToolRemovalPlan(tools: [], managed: [managed])))
    }

    /// A cache row keeps the worst git answer of its locations, but each sheet
    /// candidate reads its own location's answer, so a clean location under a
    /// dirty row gets no git note and names no project (#508 review).
    @Test func eachCacheLocationKeepsItsOwnGitStatus() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        let store = scans.makeStore()
        let root = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
            .appendingPathComponent("Library/Caches/com.purge.test.gitlocations-\(UUID().uuidString).ShipIt", isDirectory: true)
        let dirty = root.appendingPathComponent("Dirty", isDirectory: true)
        let clean = root.appendingPathComponent("Clean", isDirectory: true)
        let locations = [dirty, clean].map {
            CacheLocation(path: $0, sizeBytes: 1_000, lastModified: .distantPast, folderName: root.lastPathComponent)
        }
        store.cacheItems = [CacheItem(
            definitionKey: root.lastPathComponent, locations: locations, appName: "Test",
            safetyInfo: SafetyInfo(level: .safe, headline: "Test", explanation: "", recoverySteps: "", reinstallCommand: nil),
            gitStatus: .clean
        )]
        scans.gitAnswers[dirty.standardizedFileURL.path] = .dirty
        scans.gitAnswers[clean.standardizedFileURL.path] = .clean

        _ = await store.rescanBeforeSafeCleanup()
        let item = try #require(store.cacheItems.first)
        let byPath = Dictionary(uniqueKeysWithValues: store.cacheDeletionCandidates(item).map { ($0.path.standardizedFileURL.path, $0.gitStatus) })

        #expect(item.gitStatus == .dirty)
        #expect(byPath[dirty.standardizedFileURL.path] == .dirty)
        #expect(byPath[clean.standardizedFileURL.path] == .clean)
    }
}
