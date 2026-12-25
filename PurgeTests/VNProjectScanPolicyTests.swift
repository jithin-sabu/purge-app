import Foundation
import Testing
@testable import Purge

/// VN video editor projects (#591). A project is the user's own work, so these
/// check that Purge takes one numbered project folder at a time, only while VN is
/// closed, and never marks one Safe. Every folder is made in a temporary home.
@Suite("VN projects")
struct VNProjectScanPolicyTests {
    private typealias Policy = VNProjectScanPolicy

    private static let fm = FileManager.default
    /// 2026-12-13 07:45 UTC and 11:20 UTC, from a real project.
    private static let created = 1_797_147_948_180
    private static let edited = 1_797_160_826_858

    private static func makeHome() throws -> URL {
        let home = fm.temporaryDirectory.appendingPathComponent("vn-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        return home.standardizedFileURL
    }

    private static func drafts(_ home: URL) -> URL {
        home.appendingPathComponent(Policy.draftsRelative, isDirectory: true)
    }

    /// A project as VN writes it, or without `brief.json` when `brief` is nil.
    @discardableResult
    private static func makeProject(
        _ name: String, in home: URL,
        brief: String? = #"{"createTimeMs":\#(created),"lastModifiedTimeMs":\#(edited),"clipCount":4,"durationMs":300000}"#
    ) throws -> URL {
        let project = drafts(home).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent("Asset", isDirectory: true), withIntermediateDirectories: true)
        try Data("clip".utf8).write(to: project.appendingPathComponent("Asset/047b748d.MOV"))
        if let brief { try Data(brief.utf8).write(to: project.appendingPathComponent("brief.json")) }
        return project
    }

    private static func context(
        running: Bool = false, lsof: String? = "p1\ncNotes\nfcwd\nn/", excluded: Set<String> = []
    ) -> Policy.Context {
        Policy.Context(isVNRunning: { running }, openFiles: { lsof }, excludedPaths: { excluded })
    }

    private static func moves(_ url: URL, _ home: URL, _ context: Policy.Context = context()) -> Bool {
        Policy.passesImmediateTrashBoundary(url, home: home.path, context: context)
    }

    // MARK: What counts as a project

    @Test func onlyANumberedFolderDirectlyInDraftIsAProject() {
        let home = "/Users/someone"
        let drafts = Policy.draftsFolder(home: home)
        #expect(Policy.isProjectPath("\(drafts)/10", home: home))
        for path in [
            drafts, "\(drafts)/", "\(drafts)/config", "\(drafts)/10/Asset", "\(drafts)/10/Asset/a.MOV", "\(drafts)/10/brief.json",
            "\(drafts)/-1", "\(drafts)/1a", "\(drafts)/1 0", "\(drafts)/١٠", "\(drafts)/.10", "\(drafts)/..",
            "\(home)/Library/Containers/maccatalyst.com.frontrow.vlog",
            "\(home)/Library/Containers/maccatalyst.com.frontrow.vlog/Data/Documents",
            "\(home)/Library/Containers/maccatalyst.com.frontrow.vlog/Data/Documents/FRVideoEditor",
            "\(home)/Library/Containers/maccatalyst.com.frontrow.vlog/Data/Documents/FRVideoEditor/MaterialMacOS",
            "\(home)/Library/Containers/maccatalyst.com.frontrow.vlog/Data/Documents/FRVideoEditor/MaterialMacOS/Files/10",
            "\(home)/Library/Containers/com.other.app/Data/Documents/FRVideoEditor/Draft/10",
            "/Users/other/\(Policy.draftsRelative)/10",
        ] {
            #expect(!Policy.isProjectPath(path, home: home), "\(path)")
        }
    }

    /// The engine's own answer, for the real home: a project is allowed, and
    /// nothing around it or in it is.
    @Test func theSafetyPolicyAllowsTheProjectAndNothingAroundIt() {
        let home = DeletionSafetyPolicy.cachedHomePath
        let drafts = Policy.draftsFolder(home: home)
        func decision(_ path: String) -> DeletionSafetyDecision { DeletionSafetyPolicy.evaluate(URL(fileURLWithPath: path)) }
        #expect(decision("\(drafts)/10") == .allow)
        let editor = "\(home)/Library/Containers/\(Policy.bundleID)/Data/Documents/FRVideoEditor"
        for path in [drafts, "\(drafts)/config", "\(drafts)/10/Asset", editor, "\(editor)/MaterialMacOS", "\(editor)/MaterialMacOS/Files/A",
                     "\(home)/Library/Containers/\(Policy.bundleID)", "\(home)/Library/Containers/\(Policy.bundleID)/Data/Library/DB_PRD"] {
            #expect(decision(path) != .allow, "\(path)")
        }
    }

    @Test func aProjectIsCheckFirstAndNeverSafe() throws {
        let record = try #require(ExplanationDatabase.record(forKey: Policy.explanationKey))
        #expect(record.safetyLevel == .medium)
        // VN's own caches keep their own tier: the entry claims no bundle ID.
        #expect(record.bundleIds?.isEmpty == true)
    }

    // MARK: Finding them

    @Test func theScanListsEachProjectOnce() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        for name in ["11", "10", "2"] { try Self.makeProject(name, in: home) }
        try Self.makeProject("12", in: home, brief: nil)
        try Self.fm.createDirectory(at: Self.drafts(home).appendingPathComponent("Trash", isDirectory: true), withIntermediateDirectories: true)
        try Data().write(to: Self.drafts(home).appendingPathComponent("config"))
        try Data().write(to: Self.drafts(home).appendingPathComponent("99"))

        #expect(Policy.projectFolders(home: home, access: .full).map(\.lastPathComponent) == ["2", "10", "11"])
        // Without Full Disk Access macOS would ask about VN's container.
        #expect(Policy.projectFolders(home: home, access: .limited).isEmpty)
    }

    @Test func aMacWithoutVNListsNothing() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        #expect(Policy.projectFolders(home: home, access: .full).isEmpty)
    }

    @Test func factsComeFromBriefJSON() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        let facts = try #require(Policy.facts(ofProject: project.path))
        #expect(facts.clips == 4)
        #expect(facts.edited == Date(timeIntervalSince1970: Double(Self.edited) / 1000))
        #expect(Policy.lastEdited(project, home: home.path) == facts.edited)
        #expect(Policy.lastEdited(project.appendingPathComponent("Asset"), home: home.path) == nil)
    }

    /// An odd field is left out and the project still shows. A file that isn't
    /// JSON is no proof of a project.
    @Test func oddFactsAreLeftOut() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let odd = try Self.makeProject("1", in: home, brief: #"{"createTimeMs":0,"lastModifiedTimeMs":"soon","clipCount":-3}"#)
        #expect(Policy.facts(ofProject: odd.path) == Policy.Facts())
        let text = try Self.makeProject("2", in: home, brief: "not json")
        #expect(Policy.facts(ofProject: text.path) == nil)
        let list = try Self.makeProject("3", in: home, brief: "[1]")
        #expect(Policy.facts(ofProject: list.path) == nil)
    }

    @Test func theTitleSaysTheLastEditAndTheClips() {
        let day = Date(timeIntervalSince1970: 1_797_160_826)
        let text = day.formatted(date: .abbreviated, time: .omitted)
        #expect(Policy.title(edited: day, clips: 4) == "VN Project, edited \(text) (4 clips)")
        #expect(Policy.title(edited: day, clips: 1) == "VN Project, edited \(text) (1 clip)")
        #expect(Policy.title(edited: day, clips: 0) == "VN Project, edited \(text)")
        #expect(Policy.title(edited: day, clips: nil) == "VN Project, edited \(text)")
    }

    /// History keeps only the path, and "10" alone would say nothing there.
    @Test func historyNamesTheProject() {
        let project = "\(Policy.draftsFolder(home: "/Users/a"))/10"
        #expect(Policy.historyTitle(path: project, home: "/Users/a") == "VN Project 10")
        #expect(Policy.historyTitle(path: "\(project)/Asset", home: "/Users/a") == nil)
        #expect(Policy.historyTitle(path: "/Users/a/Library/Caches/10", home: "/Users/a") == nil)
    }

    // MARK: Moving one

    @Test func aProjectMovesOnlyWhileNothingUsesIt() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        #expect(!Policy.refusesDeletion(project, home: home.path))
        #expect(Self.moves(project, home))
        #expect(!Self.moves(project, home, Self.context(running: true)))
        #expect(!Self.moves(project, home, Self.context(lsof: nil)))
        #expect(!Self.moves(project, home, Self.context(lsof: "p9\ncQuickTime\nf3\nn\(project.path)/Asset/047b748d.MOV")))
        #expect(Self.moves(project, home, Self.context(lsof: "p9\ncQuickTime\nf3\nn\(project.path)1/Asset/047b748d.MOV")))
        // The skipped row says why.
        #expect(Policy.moveRefusal(project, home: home.path, context: Self.context(running: true)) == BuildCacheInUseCheck.inUseReasonKey)
        #expect(Policy.moveRefusal(project, home: home.path, context: Self.context(lsof: nil)) == BuildCacheInUseCheck.unavailableReasonKey)
        // Any other path is for other rules to judge.
        #expect(Self.moves(home.appendingPathComponent("Library/Caches/x"), home, Self.context(running: true, lsof: nil)))
    }

    @Test func aFolderThatStoppedBeingAProjectStays() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        try Self.fm.removeItem(at: project.appendingPathComponent("brief.json"))
        #expect(Policy.refusesDeletion(project, home: home.path))
        #expect(!Self.moves(project, home))
    }

    @Test func anExclusionInsideKeepsTheWholeProject() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        let key = project.appendingPathComponent("Asset").resolvingSymlinksInPath().path
        #expect(!Self.moves(project, home, Self.context(excluded: [key])))
        #expect(Self.moves(project, home, Self.context(excluded: [project.path + "1/Asset"])))
    }

    @Test(arguments: ["", "/10", "/10/brief.json"])
    func aLinkKeepsIt(linked: String) throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        let link = URL(fileURLWithPath: Self.drafts(home).path + linked)
        let moved = home.appendingPathComponent("moved")
        try Self.fm.moveItem(at: link, to: moved)
        try Self.fm.createSymbolicLink(at: link, withDestinationURL: moved)
        #expect(Self.fm.fileExists(atPath: project.appendingPathComponent("brief.json").path))
        #expect(!Self.moves(project, home))
        #expect(Policy.projectFolders(home: home, access: .full).isEmpty)
    }

    /// The check every real clean runs includes this one.
    @Test func theRealMoveCheckAsksThisRule() throws {
        let home = try Self.makeHome()
        defer { try? Self.fm.removeItem(at: home) }
        let project = try Self.makeProject("10", in: home)
        let open = FileDeleter.defaultImmediateMoveCheck(home: home.path, vnProject: Self.context(running: true))
        let closed = FileDeleter.defaultImmediateMoveCheck(home: home.path, vnProject: Self.context())
        #expect(!open(project))
        #expect(closed(project))
    }

    // MARK: The confirm sheet

    private static func vn(pid: pid_t = 40, canQuit: Bool = true) -> BuildCacheInUseOwners.RunningApp {
        .init(pid: pid, name: "VN", bundlePath: "/Applications/VN.app", canBeAskedToQuit: canQuit, bundleID: Policy.bundleID)
    }

    /// With VN open the sheet offers Quit VN for each project, and for nothing else.
    @Test func theSheetOffersToQuitVN() async {
        let home = "/Users/a"
        let project = URL(fileURLWithPath: "\(Policy.draftsFolder(home: home))/10", isDirectory: true)
        let other = URL(fileURLWithPath: "\(home)/Library/Caches/com.example", isDirectory: true)
        func owners(_ apps: [BuildCacheInUseOwners.RunningApp]) async -> [String: [InUseOwner]] {
            await BuildCacheInUseOwners.owners(ofFolders: [project, other], apps: { apps }, home: home, openFiles: { nil }, commands: { nil })
        }
        #expect(await owners([Self.vn()]) == [project.path: [.app(name: "VN", pid: 40, bundlePath: "/Applications/VN.app")]])
        #expect(await owners([Self.vn(canQuit: false)]) == [project.path: [.tool(name: "VN")]])
        #expect(await owners([.init(pid: 1, name: "Notes", bundlePath: "/Applications/Notes.app", canBeAskedToQuit: true, bundleID: "com.apple.Notes")]).isEmpty)
    }
}

@MainActor
@Suite("VN projects on the confirm sheet")
struct VNProjectSheetTests {
    private func pick(_ path: String) -> PurgeStore.DeletionCandidate {
        PurgeStore.DeletionCandidate(
            title: "VN Project", path: URL(fileURLWithPath: path), sizeBytes: 100,
            safetyInfo: SafetyInfo(level: .medium, headline: "VN Project", explanation: "", recoverySteps: "", reinstallCommand: nil),
            reinstallCommand: nil, subtitle: "VN Project", reinstallSafety: .notApplicable, gitStatus: .clean
        )
    }

    /// Clean Anyway can't move a project while VN is open, so it isn't offered for
    /// one. It still is when a build cache is in use too.
    @Test func cleanAnywayIsNotOfferedForAProjectAlone() {
        let home = DeletionSafetyPolicy.cachedHomePath
        let project = pick("\(VNProjectScanPolicy.draftsFolder(home: home))/10")
        let cache = pick("\(home)/Library/Developer/Xcode/DerivedData")
        let vn = InUseOwner.app(name: "VN", pid: 40, bundlePath: "/Applications/VN.app")
        func sheet(_ inUse: [String: [InUseOwner]]) -> DeletionConfirmSheet {
            DeletionConfirmSheet(candidates: [project, cache], permanentIDs: [], inUse: inUse, onCancel: {}, onConfirm: {})
        }
        #expect(!sheet([:]).offersCleanAnyway)
        #expect(!sheet([project.id: [vn]]).offersCleanAnyway)
        #expect(sheet([project.id: [vn], cache.id: [.build]]).offersCleanAnyway)
        #expect(DeletionConfirmSheet.rowNotes(for: project) == ["The clips in it may be your only copies"])
        #expect(DeletionConfirmSheet.rowNotes(for: cache).isEmpty)
        // Nothing can move while the only pick is a project VN has open.
        let alone = DeletionConfirmSheet(candidates: [project], permanentIDs: [], inUse: [project.id: [vn]], onCancel: {}, onConfirm: {})
        #expect(alone.sizeLine == String(localized: "Moving \(formatBytes(0)) to Trash"))
        #expect(alone.freeCandidates.isEmpty)
    }

    /// The sheet's second line is the folder's name, which is what it is called in the Trash.
    @Test func theSheetLineNamesTheFolder() {
        let location = CacheLocation(
            path: URL(fileURLWithPath: "/Users/a/\(VNProjectScanPolicy.draftsRelative)/10"), sizeBytes: 1,
            lastModified: Date(), folderName: VNProjectScanPolicy.folderName
        )
        #expect(PurgeStore.DeletionCandidate.cacheLocationLabel(location) == "Draft/10")
    }

    /// A project's card is as tall as any other: its title is one line and its
    /// explanation two, with no line under them, in every language.
    @Test(arguments: ExplanationFitTests.languages)
    func theTitleFitsOnOneLine(language: String) throws {
        let bundle = try ExplanationFitTests.bundle(for: language)
        let format = bundle.localizedString(forKey: "VN Project, edited %@ (%lld clips)", value: nil, table: nil)
        let locale = Locale(identifier: language)
        let day = Date(timeIntervalSince1970: 1_795_737_600)
            .formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
        let title = String(format: format, locale: locale, day, 128)
        #expect(title.contains("128") || language == "ar")
        let width = ExplanationFitTests.fittingSize(ExplanationFitTests.styled(title, AppStyle.Typography.headline, in: language)).width
        #expect(width <= ExplanationFitTests.columnWidth(.medium, in: bundle, language: language), "\(language): \(title)")
    }
}
