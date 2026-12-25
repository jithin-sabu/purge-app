import Foundation
import Testing
@testable import Purge

private let now = Date()
private let longAgo = now.addingTimeInterval(-400 * 86_400)
private let cutoff = now.addingTimeInterval(-180 * 86_400)

@Suite("A project's age comes from the project, not its artifact folder")
struct ProjectActivityTests {
    private func activity(
        _ fixture: ActivityFixture, project: String = "", entryLimit: Int = ProjectActivityPolicy.walkEntryLimit
    ) -> ProjectActivityPolicy.Activity {
        let root = project.isEmpty ? fixture.root : fixture.url(project)
        return ProjectActivityPolicy.activity(
            since: cutoff,
            projectRoot: root,
            artifactPaths: [root.appendingPathComponent("node_modules")],
            access: .full,
            entryLimit: entryLimit
        )
    }

    private func isActive(_ fixture: ActivityFixture, project: String = "") -> Bool {
        activity(fixture, project: project) == .recent
    }

    @Test("an old node_modules in a project edited today is active")
    func recentSourceEditBeatsOldArtifact() throws {
        let fixture = try ActivityFixture(files: ["package.json", "src/deep/app.js"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "src/deep/app.js")
        #expect(isActive(fixture))
    }

    @Test("a project with nothing newer than the cutoff is not active")
    func everythingOld() throws {
        let fixture = try ActivityFixture(files: ["package.json", "src/app.js"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        #expect(!isActive(fixture))
    }

    @Test("changes inside an artifact folder are not walked")
    func artifactContentsAreSkipped() throws {
        let fixture = try ActivityFixture(files: ["package.json", "node_modules/pkg/index.js"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "node_modules/pkg/index.js")
        #expect(!isActive(fixture))
    }

    @Test("an edit in a folder that only shares an artifact's name counts")
    func sameNameFolderIsWalked() throws {
        let fixture = try ActivityFixture(files: ["package.json", "build/release.sh"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "build/release.sh")
        #expect(isActive(fixture))
    }

    @Test("a folder that is offered is still skipped, whatever its name")
    func offeredFolderIsSkipped() throws {
        let fixture = try ActivityFixture(files: ["build.gradle", "build/out/app.jar"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "build/out/app.jar")
        #expect(ProjectActivityPolicy.activity(
            since: cutoff,
            projectRoot: fixture.root,
            artifactPaths: [fixture.url("build")],
            access: .full
        ) == .none)
    }

    @Test("a sub-project's build output is skipped, even though the root does not offer it")
    func moduleBuildOutputIsSkipped() throws {
        let fixture = try ActivityFixture(
            files: ["settings.gradle", "build.gradle", "app/build.gradle", "app/build/intermediates/classes.jar"],
            folders: [".gradle"]
        )
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "app/build/intermediates/classes.jar")
        #expect(ProjectActivityPolicy.activity(
            since: cutoff,
            projectRoot: fixture.root,
            artifactPaths: [fixture.url(".gradle")],
            access: .full
        ) == .none)
    }

    /// The walk may skip only folders the old walk skipped too, all of them artifact
    /// names. A name outside the catalog would stop edits there counting as use.
    @Test("every folder skipped by name is a catalog artifact name")
    func neverEditedNamesAreArtifactNames() {
        let names = ProjectActivityPolicy.neverEditedFolderNames.subtracting([".git"])
        #expect(names.isSubset(of: ProjectArtifactCatalog.artifactFolderNames))
    }

    @Test("a dependency tree nested anywhere in the project is skipped")
    func nestedDependencyTreeIsSkipped() throws {
        let fixture = try ActivityFixture(files: ["package.json", "tools/.venv/lib/site.py", "ios/Pods/Pod/a.m"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "tools/.venv/lib/site.py")
        try fixture.setDate(now, of: "ios/Pods/Pod/a.m")
        #expect(activity(fixture) == .none)
    }

    @Test("a recent artifact folder date still counts, as it did before")
    func artifactFolderDateStillCounts() throws {
        let fixture = try ActivityFixture(files: ["package.json"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "node_modules")
        #expect(isActive(fixture))
    }

    @Test("a recent git index is activity even when no file changed")
    func recentGitIndex() throws {
        let fixture = try ActivityFixture(files: ["package.json", ".git/index", ".git/HEAD"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: ".git/index")
        #expect(isActive(fixture))
    }

    @Test("a linked worktree's git dir is read through its .git file")
    func linkedWorktreeGitDir() throws {
        let fixture = try ActivityFixture(
            files: ["project/package.json", "main/.git/worktrees/project/index"],
            folders: ["project/node_modules"]
        )
        defer { fixture.cleanUp() }
        try fixture.write("gitdir: \(fixture.url("main/.git/worktrees/project").path)\n", to: "project/.git")
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "main/.git/worktrees/project/index")
        #expect(isActive(fixture, project: "project"))
    }

    @Test("a link to a recent folder outside the project is not followed")
    func linksAreNotFollowed() throws {
        let fixture = try ActivityFixture(files: ["project/package.json", "elsewhere/new.txt"], folders: ["project/node_modules"])
        defer { fixture.cleanUp() }
        try FileManager.default.createSymbolicLink(
            at: fixture.url("project/linked"), withDestinationURL: fixture.url("elsewhere")
        )
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "elsewhere/new.txt")
        try fixture.setDate(now, of: "elsewhere")
        #expect(!isActive(fixture, project: "project"))
    }

    @Test("a walk that hits the entry limit is too big to check, not unused")
    func entryLimitIsTooBigToCheck() throws {
        let fixture = try ActivityFixture(files: ["package.json", "src/app.js"], folders: ["node_modules"])
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        #expect(activity(fixture) == .none)
        #expect(activity(fixture, entryLimit: 0) == .tooBigToCheck)
    }

    @Test("a repo at home is ignored, so a dotfiles repo cannot make every project look busy")
    func gitLookupStopsBelowHome() throws {
        let fixture = try ActivityFixture(files: [".git/index"], folders: ["project"])
        defer { fixture.cleanUp() }
        // The fixture root stands in for home.
        #expect(ProjectActivityPolicy.gitDirectory(
            forProject: fixture.url("project"), access: .full, home: fixture.root
        ) == nil)
        #expect(ProjectActivityPolicy.gitDirectory(
            forProject: fixture.url("project"), access: .full, home: fixture.root.deletingLastPathComponent()
        ) != nil)
    }
}

@Suite("A project someone is using right now is never listed")
struct ProjectInUseTests {
    private func inUse(_ root: URL, cwds: [String]) -> Bool {
        ProjectActivityPolicy.isInUse(
            projectRoot: root,
            live: .init(workingDirectories: Set(cwds)),
            access: .full
        )
    }

    @Test("a process working in the project or below it")
    func processInside() throws {
        let fixture = try ActivityFixture(folders: ["project/src"])
        defer { fixture.cleanUp() }
        let project = fixture.url("project")
        #expect(inUse(project, cwds: [project.path]))
        #expect(inUse(project, cwds: [fixture.url("project/src").path]))
        #expect(!inUse(project, cwds: []))
        #expect(!inUse(project, cwds: [fixture.root.path]))
    }

    @Test("a sibling whose name starts with the project's name does not count")
    func siblingPrefixIsNotInside() throws {
        let fixture = try ActivityFixture(folders: ["project", "project-2"])
        defer { fixture.cleanUp() }
        #expect(!inUse(fixture.url("project"), cwds: [fixture.url("project-2").path]))
    }

    @Test("a process in the project under another capitalisation counts (#175)")
    func otherCapitalisation() throws {
        let fixture = try ActivityFixture(folders: ["Project/src"])
        defer { fixture.cleanUp() }
        let project = fixture.url("Project")
        #expect(inUse(project, cwds: [fixture.url("project").path]))
        #expect(inUse(project, cwds: [fixture.url("PROJECT/src").path]))
        #expect(!inUse(project, cwds: [fixture.url("project-2").path]))
    }

    @Test("a project reached through a link matches a process in its real folder")
    func resolvedSpelling() throws {
        let fixture = try ActivityFixture(folders: ["real"])
        defer { fixture.cleanUp() }
        try FileManager.default.createSymbolicLink(at: fixture.url("link"), withDestinationURL: fixture.url("real"))
        let realPath = fixture.url("real").resolvingSymlinksInPath().path
        #expect(inUse(fixture.url("link"), cwds: [realPath]))
    }

    @Test("a git lock means a git command is running in the project")
    func gitLock() throws {
        let fixture = try ActivityFixture(files: ["project/.git/HEAD"])
        defer { fixture.cleanUp() }
        let project = fixture.url("project")
        #expect(!inUse(project, cwds: []))
        try fixture.write("", to: "project/.git/index.lock")
        #expect(inUse(project, cwds: []))
    }
}

@Suite("Developer Projects lists only unused projects, end to end")
struct ProjectListingFilterTests {
    private func listed(
        _ fixture: ActivityFixture,
        staleDays: Int = DevToolsStalenessOption.sixMonths.rawValue,
        cwds: [String] = []
    ) -> Set<DeletableArtifactKind>? {
        let filter = DevScanner.ProjectListingFilter(
            staleDays: staleDays,
            now: now,
            live: .init(workingDirectories: Set(cwds))
        )
        let (group, _) = DevScanner.sizeProjectGroup(
            rootURL: fixture.root, types: [.node], access: .full, filter: filter
        )
        return group.map { Set($0.artifacts.map(\.kind)) }
    }

    private func nodeProject() throws -> ActivityFixture {
        let fixture = try ActivityFixture(
            files: ["package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js"]
        )
        try fixture.ageEverything(to: longAgo)
        return fixture
    }

    @Test("an unused project is listed")
    func unusedProjectListed() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        #expect(listed(fixture) == [.nodeModules])
    }

    @Test("a project edited recently is not listed, however old node_modules is")
    func recentlyEditedProjectHidden() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        try fixture.setDate(now, of: "src/app.js")
        #expect(listed(fixture) == nil)
    }

    @Test("an old project with a process working in it is not listed")
    func inUseProjectHidden() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        #expect(listed(fixture, cwds: [fixture.root.path]) == nil)
    }

    @Test("Show all lists recent projects but still hides ones in use")
    func showAll() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        try fixture.setDate(now, of: "src/app.js")
        let showAll = DevToolsStalenessOption.showAll.rawValue
        #expect(listed(fixture, staleDays: showAll) == [.nodeModules])
        #expect(listed(fixture, staleDays: showAll, cwds: [fixture.root.path]) == nil)
    }

    private func showAllArtifacts(_ fixture: ActivityFixture) -> [ProjectCacheArtifact] {
        let filter = DevScanner.ProjectListingFilter(
            staleDays: DevToolsStalenessOption.showAll.rawValue,
            now: now,
            live: .none
        )
        let (group, _) = DevScanner.sizeProjectGroup(
            rootURL: fixture.root, types: [.node], access: .full, filter: filter
        )
        return group?.artifacts ?? []
    }

    @Test("Show all marks a project worked on in the last 6 months Check First")
    func showAllRecentProjectIsCheckFirst() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        try fixture.setDate(now, of: "src/app.js")
        let artifacts = showAllArtifacts(fixture)
        #expect(!artifacts.isEmpty)
        #expect(artifacts.allSatisfy { $0.safetyInfo.level == .medium && $0.checkFirstReason == .usedRecently })
    }

    @Test("a project too big to check is listed as Check First, not hidden")
    func tooBigProjectIsCheckFirst() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        let filter = DevScanner.ProjectListingFilter(
            staleDays: DevToolsStalenessOption.sixMonths.rawValue,
            now: now,
            live: .none,
            activityEntryLimit: 0
        )
        let (group, _) = DevScanner.sizeProjectGroup(
            rootURL: fixture.root, types: [.node], access: .full, filter: filter
        )
        let artifacts = try #require(group?.artifacts)
        #expect(!artifacts.isEmpty)
        #expect(artifacts.allSatisfy { $0.safetyInfo.level == .medium && $0.checkFirstReason == .tooBigToCheck })
    }

    @Test("Show all keeps an old project Safe")
    func showAllOldProjectStaysSafe() throws {
        let fixture = try nodeProject()
        defer { fixture.cleanUp() }
        let artifacts = showAllArtifacts(fixture)
        #expect(!artifacts.isEmpty)
        #expect(artifacts.allSatisfy { $0.safetyInfo.level == .safe && $0.checkFirstReason == nil })
    }
}

@Suite("A project worked on recently lists only its large build folders")
struct RecentBuildOutputTests {
    private func artifacts(
        _ fixture: ActivityFixture,
        types: [ProjectType],
        staleDays: Int = DevToolsStalenessOption.sixMonths.rawValue,
        minimumBytes: Int64 = 0,
        cwds: [String] = []
    ) -> [ProjectCacheArtifact]? {
        var filter = DevScanner.ProjectListingFilter(
            staleDays: staleDays,
            now: now,
            live: .init(workingDirectories: Set(cwds))
        )
        filter.recentBuildOutputMinimumBytes = minimumBytes
        return DevScanner.sizeProjectGroup(
            rootURL: fixture.root, types: types, access: .full, filter: filter
        ).0?.artifacts
    }

    /// Everything dated long ago, then `edited` dated now.
    private func project(_ files: [String], edited: String?) throws -> ActivityFixture {
        let fixture = try ActivityFixture(files: files)
        try fixture.ageEverything(to: longAgo)
        if let edited { try fixture.setDate(now, of: edited) }
        return fixture
    }

    private static let rust = ["Cargo.toml", "Cargo.lock", "src/main.rs", "target/debug/app"]
    private static let node = [
        "package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js",
        ".next/cache/page", ".turbo/cache/hash",
    ]

    @Test("a Rust project edited today offers its target as Check First")
    func recentRustTarget() throws {
        let fixture = try project(Self.rust, edited: "src/main.rs")
        defer { fixture.cleanUp() }
        let listed = try #require(artifacts(fixture, types: [.rust]))
        #expect(listed.map(\.kind) == [.target])
        #expect(listed.allSatisfy { $0.safetyInfo.level == .medium && $0.checkFirstReason == .recentBuildOutput })
    }

    @Test("a Node project edited today offers .next and .turbo but never node_modules")
    func recentNodeBuildFolders() throws {
        let fixture = try project(Self.node, edited: "src/app.js")
        defer { fixture.cleanUp() }
        let listed = try #require(artifacts(fixture, types: [.node]))
        #expect(Set(listed.map(\.kind)) == [.nextBuild, .turboCache])
        #expect(listed.allSatisfy { $0.checkFirstReason == .recentBuildOutput && $0.safetyInfo.level == .medium })
    }

    @Test("a recent project with only dependencies is still not listed")
    func recentDependenciesHidden() throws {
        let fixture = try project(
            ["package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js"],
            edited: "src/app.js"
        )
        defer { fixture.cleanUp() }
        #expect(artifacts(fixture, types: [.node]) == nil)
    }

    @Test("build folders under the size floor are not listed")
    func floor() throws {
        let fixture = try project(Self.rust, edited: "src/main.rs")
        defer { fixture.cleanUp() }
        try fixture.write(String(repeating: "x", count: 64 * 1024), to: "target/debug/app")
        try fixture.setDate(longAgo, of: "target/debug/app")
        #expect(artifacts(fixture, types: [.rust], minimumBytes: 1_000_000_000) == nil)
        #expect(artifacts(fixture, types: [.rust], minimumBytes: 1)?.map(\.kind) == [.target])
    }

    @Test("the default floor is 100 MB")
    func defaultFloor() {
        let filter = DevScanner.ProjectListingFilter(staleDays: 180, now: now, live: .none)
        #expect(filter.recentBuildOutputMinimumBytes == 100 * 1_000_000)
    }

    @Test("a recent project with a process working in it is still hidden")
    func inUseHidden() throws {
        let fixture = try project(Self.rust, edited: "src/main.rs")
        defer { fixture.cleanUp() }
        #expect(artifacts(fixture, types: [.rust], cwds: [fixture.root.path]) == nil)
    }

    @Test("Show all still lists every folder of a recent project as used recently")
    func showAllUnchanged() throws {
        let fixture = try project(Self.node, edited: "src/app.js")
        defer { fixture.cleanUp() }
        let listed = try #require(artifacts(
            fixture, types: [.node], staleDays: DevToolsStalenessOption.showAll.rawValue
        ))
        #expect(Set(listed.map(\.kind)) == [.nodeModules, .nextBuild, .turboCache])
        #expect(listed.allSatisfy { $0.checkFirstReason == .usedRecently })
    }

    @Test("an old project keeps every folder Safe")
    func staleProjectUnchanged() throws {
        let fixture = try project(Self.rust, edited: nil)
        defer { fixture.cleanUp() }
        let listed = try #require(artifacts(fixture, types: [.rust], minimumBytes: .max))
        #expect(listed.map(\.kind) == [.target])
        #expect(listed.allSatisfy { $0.safetyInfo.level == .safe && $0.checkFirstReason == nil })
    }

    @Test("Turborepo v1's cache in node_modules is offered when node_modules is not")
    func turboV1Cache() throws {
        let files = ["package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js",
                     "node_modules/.cache/turbo/hash"]
        let fixture = try project(files, edited: "src/app.js")
        defer { fixture.cleanUp() }
        let listed = try #require(artifacts(fixture, types: [.node]))
        #expect(listed.map(\.kind) == [.turboCache])
        #expect(listed.map { $0.path.standardizedFileURL.path }
            == [fixture.url("node_modules/.cache/turbo").standardizedFileURL.path])
        #expect(DeletionSafetyPolicy.isOfferedForCleanup(fixture.url("node_modules/.cache/turbo")))

        // In an old project node_modules goes whole, so the cache is not a row of its own.
        try fixture.ageEverything(to: longAgo)
        #expect(artifacts(fixture, types: [.node])?.map(\.kind) == [.nodeModules])
    }

    @Test("a folder named turbo outside node_modules is not a Turborepo cache")
    func plainTurboFolderRefused() throws {
        let fixture = try project(["package.json", "turbo/hash", "packages/web/.cache/turbo/x"], edited: nil)
        defer { fixture.cleanUp() }
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(fixture.url("turbo")))
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(fixture.url("packages/web/.cache/turbo")))
    }

    @Test("Turborepo's cache needs package.json at the project root, three levels up")
    func turboV1CacheNeedsRootPackage() throws {
        let noPackage = try project(["src/app.js", "node_modules/.cache/turbo/hash"], edited: nil)
        defer { noPackage.cleanUp() }
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(noPackage.url("node_modules/.cache/turbo")))

        // package.json inside node_modules is not the project's.
        let insideNodeModules = try project(
            ["src/app.js", "node_modules/package.json", "node_modules/.cache/turbo/hash"], edited: nil
        )
        defer { insideNodeModules.cleanUp() }
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(insideNodeModules.url("node_modules/.cache/turbo")))
    }

    @Test("a linked node_modules never offers the caches inside it")
    func linkedNodeModulesOffersNothingInside() throws {
        let main = try project(
            ["package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js",
             "node_modules/.cache/turbo/hash", "node_modules/.vite/deps/x.js"],
            edited: nil
        )
        defer { main.cleanUp() }
        let worktree = try project(["package.json", "package-lock.json", "src/app.js"], edited: nil)
        defer { worktree.cleanUp() }
        try FileManager.default.createSymbolicLink(
            at: worktree.url("node_modules"), withDestinationURL: main.url("node_modules")
        )

        // The main checkout's own folders still pass.
        #expect(DeletionSafetyPolicy.isOfferedForCleanup(main.url("node_modules/.cache/turbo")))
        #expect(DeletionSafetyPolicy.isOfferedForCleanup(main.url("node_modules/.vite")))
        // Read through the worktree's link they are the main checkout's, so they are refused.
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(worktree.url("node_modules/.cache/turbo")))
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(worktree.url("node_modules/.vite")))

        // Neither the old project nor the recent one gets a row for them.
        let stale = artifacts(worktree, types: [.node]) ?? []
        #expect(!stale.contains { $0.kind == .turboCache || $0.kind == .viteCache })
        try worktree.setDate(now, of: "src/app.js")
        let recent = artifacts(worktree, types: [.node]) ?? []
        #expect(!recent.contains { $0.kind == .turboCache || $0.kind == .viteCache })
    }

    /// The offer check caches its verdict per path, so the link must be read
    /// again each time, whichever way it changed.
    @Test("a node_modules that stops or starts being a link is judged again")
    func linkChangeIsNotCached() throws {
        let main = try project(["package.json", "node_modules/.cache/turbo/hash"], edited: nil)
        defer { main.cleanUp() }
        let worktree = try project(["package.json", "src/app.js"], edited: nil)
        defer { worktree.cleanUp() }
        let fm = FileManager.default
        let cache = worktree.url("node_modules/.cache/turbo")

        try fm.createSymbolicLink(at: worktree.url("node_modules"), withDestinationURL: main.url("node_modules"))
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(cache))

        // Replaced with a real folder: its own cache is offered.
        try fm.removeItem(at: worktree.url("node_modules"))
        try worktree.write("", to: "node_modules/.cache/turbo/hash")
        #expect(DeletionSafetyPolicy.isOfferedForCleanup(cache))

        // A link again: refused, although the path passed a moment ago.
        try fm.removeItem(at: worktree.url("node_modules"))
        try fm.createSymbolicLink(at: worktree.url("node_modules"), withDestinationURL: main.url("node_modules"))
        #expect(!DeletionSafetyPolicy.isOfferedForCleanup(cache))
    }

    @Test("the project walk still enters folders named turbo")
    func walkEntersTurboFolders() {
        #expect(!ProjectArtifactCatalog.artifactFolderNames.contains("turbo"))
        #expect(ProjectArtifactCatalog.artifactFolderNames.contains(".vite"))
        #expect(ProjectArtifactCatalog.artifactFolderNames.contains(".turbo"))
        #expect(ProjectArtifactCatalog.artifactFolderNames.contains("node_modules"))
    }
}

@Suite("Consider stale after uses the 6 months Settings shows until the user changes it")
struct StalenessThresholdDefaultTests {
    @Test("no saved setting means 6 months, not Show all")
    func missingKeyIsSixMonths() {
        let suite = ThrowawayDefaults()
        defer { suite.remove() }
        #expect(DevToolsStalenessOption.currentThresholdDays(userDefaults: suite.defaults) == 180)
    }

    @Test("no saved setting keeps orphan leftovers at their 30-day buffer")
    func missingKeyKeepsOrphanBuffer() {
        let suite = ThrowawayDefaults()
        defer { suite.remove() }
        #expect(OrphanLeftoverScanPolicy.effectiveStaleDays(userDefaults: suite.defaults) == 30)
    }

    @Test("a saved Show all is still Show all")
    func savedShowAllIsKept() {
        let suite = ThrowawayDefaults()
        defer { suite.remove() }
        suite.defaults.set(DevToolsStalenessOption.showAll.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)
        #expect(DevToolsStalenessOption.currentThresholdDays(userDefaults: suite.defaults) == 0)
    }

    @Test("with no saved setting, a project edited today is not listed")
    func missingKeyHidesRecentProject() throws {
        let suite = ThrowawayDefaults()
        defer { suite.remove() }
        let fixture = try ActivityFixture(
            files: ["package.json", "package-lock.json", "src/app.js", "node_modules/pkg/index.js"]
        )
        defer { fixture.cleanUp() }
        try fixture.ageEverything(to: longAgo)
        try fixture.setDate(now, of: "src/app.js")
        let filter = DevScanner.ProjectListingFilter(
            staleDays: DevToolsStalenessOption.currentThresholdDays(userDefaults: suite.defaults),
            now: now,
            live: .none
        )
        let (group, _) = DevScanner.sizeProjectGroup(
            rootURL: fixture.root, types: [.node], access: .full, filter: filter
        )
        #expect(group == nil)
    }
}

@Suite("Process working directories cover every running process")
struct ProcessWorkingDirectoriesTests {
    /// `proc_listallpids` counts pids, not bytes. Read as bytes, the list held about
    /// 1 process in 16, so a project open in a terminal or editor went unseen.
    @Test
    func listReachesBothEndsOfThePidRange() throws {
        let pids = try #require(ProcessWorkingDirectories.allProcessIDs())
        #expect(pids.contains(1))
        #expect(pids.contains(getpid()))
    }

    @Test
    func childProcessWorkingDirectoryIsFound() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = folder
        try child.run()
        defer { child.terminate() }

        let resolved = folder.resolvingSymlinksInPath().path
        let directories = ProcessWorkingDirectories.allDirectories()
        #expect(directories.contains { $0 == resolved || $0 == "/private" + resolved })
    }
}
