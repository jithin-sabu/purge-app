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
}
