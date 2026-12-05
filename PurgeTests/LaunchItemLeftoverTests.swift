import Foundation
import Testing
@testable import Purge

/// Startup items and helper tools an app leaves (#462). A launch plist is paired
/// with an app by the program it starts and the owners it names, not only by its
/// file name, and the helper tool its daemon starts goes with it. Shared updaters
/// start a program outside every app, so they are never paired with one app.
@Suite("Startup items and helper tools after uninstall")
struct LaunchItemLeftoverTests {
    private let fm = FileManager.default
    private let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

    private func makeApp(
        name: String = "Zoom",
        bundlePath: String = "/Applications/zoom.us.app",
        bundleID: String? = "us.zoom.xos"
    ) -> InstalledApp {
        InstalledApp(
            name: name,
            bundleURL: URL(fileURLWithPath: bundlePath, isDirectory: true),
            bundleID: bundleID,
            bundleSizeBytes: 0,
            isRunning: false
        )
    }

    private func temporaryFolder() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("launch-items-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func writePlist(_ plist: [String: Any], to url: URL) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
        return url
    }

    private func eligible(_ path: String) -> Bool {
        AppUninstallScanPolicy.isEligibleForUninstallDeletion(URL(fileURLWithPath: path), home: home)
    }

    private func helperAllows(_ path: String) -> Bool {
        PurgeHelperConstants.isAllowedUninstallLocation(URL(fileURLWithPath: path), homeDirectory: home)
    }

    // MARK: Reading a plist

    @Test("A plist gives its label, program and owners, from either program key")
    func readsTheJob() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }

        let first = try writePlist([
            "Label": "us.zoom.updater",
            "ProgramArguments": ["/Applications/zoom.us.app/Contents/MacOS/ZoomUpdater", "--check"],
            "AssociatedBundleIdentifiers": ["US.Zoom.XOS"]
        ], to: folder.appendingPathComponent("a.plist"))
        let job = try #require(LaunchJobPlist.read(at: first))
        #expect(job.label == "us.zoom.updater")
        #expect(job.program == "/Applications/zoom.us.app/Contents/MacOS/ZoomUpdater")
        #expect(job.associatedBundleIDs == ["us.zoom.xos"])

        let second = try writePlist([
            "Label": "com.vendor.helper",
            "Program": "/Library/PrivilegedHelperTools/com.vendor.helper",
            "ProgramArguments": ["/ignored"],
            "AssociatedBundleIdentifiers": "com.vendor.App"
        ], to: folder.appendingPathComponent("b.plist"))
        let helper = try #require(LaunchJobPlist.read(at: second))
        #expect(helper.program == "/Library/PrivilegedHelperTools/com.vendor.helper")
        #expect(helper.associatedBundleIDs == ["com.vendor.app"])
    }

    @Test("A link, a folder, a file that isn't a plist, or another extension is not read")
    func readsOnlyRegularPlists() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let real = try writePlist(["Label": "x", "Program": "/bin/true"], to: folder.appendingPathComponent("real.plist"))

        let link = folder.appendingPathComponent("link.plist")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(LaunchJobPlist.read(at: link) == nil)

        let directory = folder.appendingPathComponent("dir.plist", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(LaunchJobPlist.read(at: directory) == nil)

        let text = folder.appendingPathComponent("text.plist")
        try Data("not a plist".utf8).write(to: text)
        #expect(LaunchJobPlist.read(at: text) == nil)

        let other = folder.appendingPathComponent("real.txt")
        try fm.copyItem(at: real, to: other)
        #expect(LaunchJobPlist.read(at: other) == nil)

        #expect(LaunchJobPlist.read(at: real) != nil)
    }

    // MARK: Pairing a job with an app

    @Test("A job is the app's when its program is inside the app or it names the app")
    func jobPairsByProgramOrOwner() {
        let zoom = makeApp()
        let inside = LaunchJobPlist(label: "us.zoom.updater", program: "/Applications/zoom.us.app/Contents/Library/LaunchAgents/ZoomUpdater.app/Contents/MacOS/ZoomUpdater")
        #expect(AppUninstallScanPolicy.jobBelongs(inside, to: zoom))

        // Compared without case, as the startup disk compares names.
        let otherCase = LaunchJobPlist(label: "x", program: "/Applications/Zoom.US.app/Contents/MacOS/x")
        #expect(AppUninstallScanPolicy.jobBelongs(otherCase, to: zoom))

        let named = LaunchJobPlist(label: "us.zoom.ZoomDaemon", program: "/Library/PrivilegedHelperTools/us.zoom.ZoomDaemon", associatedBundleIDs: ["us.zoom.xos"])
        #expect(AppUninstallScanPolicy.jobBelongs(named, to: zoom))
    }

    @Test("A sibling folder, a shared updater, or a path given as an argument never pairs")
    func jobDoesNotPairLoosely() {
        let zoom = makeApp()
        // A folder whose name only starts like the bundle.
        let sibling = LaunchJobPlist(label: "x", program: "/Applications/zoom.us.app2/Contents/MacOS/x")
        #expect(!AppUninstallScanPolicy.jobBelongs(sibling, to: zoom))
        // The bundle path itself is not a program inside it.
        let bundleItself = LaunchJobPlist(label: "x", program: "/Applications/zoom.us.app")
        #expect(!AppUninstallScanPolicy.jobBelongs(bundleItself, to: zoom))
        // A relative program names no file.
        let relative = LaunchJobPlist(label: "x", program: "Applications/zoom.us.app/Contents/MacOS/x")
        #expect(!AppUninstallScanPolicy.jobBelongs(relative, to: zoom))

        // Microsoft AutoUpdate starts a program outside every Office app.
        let word = makeApp(name: "Microsoft Word", bundlePath: "/Applications/Microsoft Word.app", bundleID: "com.microsoft.Word")
        let autoUpdate = LaunchJobPlist(
            label: "com.microsoft.update.agent",
            program: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app/Contents/MacOS/Microsoft Update Assistant.app/Contents/MacOS/Microsoft Update Assistant"
        )
        #expect(!AppUninstallScanPolicy.jobBelongs(autoUpdate, to: word))
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: "com.microsoft.update.agent.plist", category: .launchAgents, app: word) == nil)

        // Only the program counts, never what it is handed.
        let script = LaunchJobPlist(label: "x", program: "/bin/bash")
        #expect(!AppUninstallScanPolicy.jobBelongs(script, to: zoom))

        // A bundle path that is not an app pairs nothing by program, so a
        // made-up removal record can't claim every job under `/usr`.
        let notAnApp = makeApp(name: "usr", bundlePath: "/usr", bundleID: "com.example.none")
        #expect(!AppUninstallScanPolicy.jobBelongs(LaunchJobPlist(label: "x", program: "/usr/bin/true"), to: notAnApp))

        // An app with no bundle id pairs only by program.
        let nameless = makeApp(bundleID: nil)
        let owned = LaunchJobPlist(label: "x", program: "/bin/true", associatedBundleIDs: [""])
        #expect(!AppUninstallScanPolicy.jobBelongs(owned, to: nameless))
    }

    @Test("The plist match is only read in the launch roots")
    func launchJobMatchOnlyInLaunchRoots() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let plist = try writePlist([
            "Label": "us.zoom.updater",
            "Program": "/Applications/zoom.us.app/Contents/MacOS/ZoomUpdater"
        ], to: folder.appendingPathComponent("us.zoom.updater.plist"))
        let zoom = makeApp()
        #expect(AppUninstallScanPolicy.launchJobMatch(at: plist, category: .launchAgents, app: zoom) == .launchJob)
        #expect(AppUninstallScanPolicy.launchJobMatch(at: plist, category: .launchDaemons, app: zoom) == .launchJob)
        #expect(AppUninstallScanPolicy.launchJobMatch(at: plist, category: .preferences, app: zoom) == nil)
        #expect(AppUninstallScanPolicy.launchJobMatch(at: plist, category: .applicationSupport, app: zoom) == nil)
    }

    // MARK: The scan

    @Test("The scan offers the agents an app starts or is named in, and nothing else")
    func scanPairsAgentsByContent() async throws {
        let root = try temporaryFolder()
        defer { try? fm.removeItem(at: root) }
        let testHome = root.appendingPathComponent("home", isDirectory: true)
        let agents = testHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let bundle = root.appendingPathComponent("Applications/Widget.app", isDirectory: true)
        try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let bundleID = "com.example.widget-\(UUID().uuidString.prefix(8).lowercased())"
        let app = InstalledApp(name: "Widget", bundleURL: bundle, bundleID: bundleID, bundleSizeBytes: 0, isRunning: false)

        let started = try writePlist([
            "Label": "com.othername.updater",
            "ProgramArguments": [bundle.appendingPathComponent("Contents/MacOS/Updater").path]
        ], to: agents.appendingPathComponent("com.othername.updater.plist"))
        let named = try writePlist([
            "Label": "com.othername.sync",
            "Program": "/usr/bin/true",
            "AssociatedBundleIdentifiers": [bundleID]
        ], to: agents.appendingPathComponent("com.othername.sync.plist"))
        let hidden = try writePlist(["Label": "\(bundleID).helper", "Program": "/usr/bin/true"],
                                    to: agents.appendingPathComponent(".\(bundleID).helper.plist"))
        let shared = try writePlist([
            "Label": "com.othername.shared",
            "Program": root.appendingPathComponent("Updater.app/Contents/MacOS/Updater").path
        ], to: agents.appendingPathComponent("com.othername.shared.plist"))
        let script = try writePlist([
            "Label": "com.othername.script",
            "ProgramArguments": ["/bin/bash", bundle.appendingPathComponent("Contents/run.sh").path]
        ], to: agents.appendingPathComponent("com.othername.script.plist"))

        let scanner = AppUninstallScanner(home: testHome, homebrewPrefixes: [])
        var items: [UninstallItem] = []
        for await item in scanner.leftoverStream(for: app, knownBundleBytes: 0) { items.append(item) }
        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.standardizedFileURL.path, $0) })

        let startedItem = try #require(byPath[started.standardizedFileURL.path])
        #expect(startedItem.matchReason == .launchJob)
        #expect(startedItem.category == .launchAgents)
        #expect(startedItem.isSelected)
        #expect(startedItem.safetyInfo.level == .safe)

        // Named as the owner, with its program outside the app: Check First.
        let namedItem = try #require(byPath[named.standardizedFileURL.path])
        #expect(namedItem.matchReason == .launchJobListing)
        #expect(!namedItem.isSelected)
        #expect(namedItem.safetyInfo.level == .medium)
        #expect(byPath[hidden.standardizedFileURL.path]?.matchReason == .bundleID)
        #expect(byPath[shared.standardizedFileURL.path] == nil)
        #expect(byPath[script.standardizedFileURL.path] == nil)
    }

    // MARK: Helper tools

    @Test("A helper tool is the program a matched job starts, directly in the tools folder")
    func helperToolFromItsJob() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let tools = folder.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)

        let direct = try writePlist(["Label": "us.zoom.ZoomDaemon", "Program": tools.appendingPathComponent("us.zoom.ZoomDaemon").path],
                                    to: folder.appendingPathComponent("a.plist"))
        #expect(AppUninstallScanPolicy.helperTool(startedBy: direct, root: tools)?.lastPathComponent == "us.zoom.ZoomDaemon")

        let nested = try writePlist(["Label": "x", "Program": tools.appendingPathComponent("sub/tool").path],
                                    to: folder.appendingPathComponent("b.plist"))
        #expect(AppUninstallScanPolicy.helperTool(startedBy: nested, root: tools) == nil)

        let elsewhere = try writePlist(["Label": "x", "Program": "/usr/local/bin/tool"],
                                       to: folder.appendingPathComponent("c.plist"))
        #expect(AppUninstallScanPolicy.helperTool(startedBy: elsewhere, root: tools) == nil)
        #expect(AppUninstallScanPolicy.helperTool(startedBy: folder.appendingPathComponent("missing.plist"), root: tools) == nil)
    }

    @Test("The tools folder is a leftover root with the shared-folder rule")
    func helperToolsRootIsNarrow() {
        let roots = AppUninstallScanPolicy.leftoverSearchRoots(home: home)
        #expect(roots.contains { $0.url.path == "/Library/PrivilegedHelperTools" && $0.category == .helperTools })
        #expect(AppUninstallScanPolicy.leftoverCategory(for: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/us.zoom.ZoomDaemon"), home: home) == .helperTools)

        let cases: [(String, Bool)] = [
            ("/Library/PrivilegedHelperTools/us.zoom.ZoomDaemon", true),
            ("/Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper", true),
            ("/Library/PrivilegedHelperTools", false),
            ("/Library/PrivilegedHelperTools/com.apple.helper", false),
            ("/Library/PrivilegedHelperTools/.com.vendor.helper", false),
            ("/Library/PrivilegedHelperTools/helper", false),
            ("/Library/PrivilegedHelperTools/Vendor Helper", false),
            ("/Library/PrivilegedHelperTools/com.vendor.helper/inner", false)
        ]
        for (path, allowed) in cases {
            #expect(eligible(path) == allowed, "gate: \(path)")
            #expect(helperAllows(path) == allowed, "helper: \(path)")
        }
    }

    @Test("A tool matches by the app's id or the id as a prefix, never by name, and is Check First")
    func helperToolNameMatch() {
        let app = makeApp(name: "Vendor", bundlePath: "/Applications/Vendor.app", bundleID: "com.vendor.App")
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: "com.vendor.App", category: .helperTools, app: app) == .helperTool)
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: "com.vendor.App.helper", category: .helperTools, app: app) == .helperTool)
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: ".com.vendor.App.helper", category: .helperTools, app: app) == nil)
        // A kept product of the same developer can use a tool named this way,
        // so it is never Safe or ticked.
        #expect(!MatchReason.helperTool.isHighConfidence)
        let url = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.vendor.App.UpdaterDaemon")
        #expect(AppUninstallScanPolicy.safetyInfo(for: .helperTool, category: .helperTools, url: url, appName: "Vendor").level == .medium)
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: "com.vendor.AppHelper", category: .helperTools, app: app) == nil)
        #expect(AppUninstallScanPolicy.matchReason(forLeftoverName: "Vendor", category: .helperTools, app: app) == nil)
        let root = AppUninstallScanPolicy.leftoverSearchRoots(home: home).first { $0.category == .helperTools }!
        #expect(!AppUninstallScanPolicy.offers(.appName, in: root))
    }

    // MARK: Kept apps

    @Test("A kept app the job starts a program in, or names, keeps the plist")
    func keptAppClaimsByContent() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let removing = makeApp(name: "Office A", bundlePath: "/Applications/A.app", bundleID: "com.vendor.a")
        let kept = makeApp(name: "Office B", bundlePath: "/Applications/B.app", bundleID: "com.vendor.b")

        // Names both: kept while B stays.
        let both = try writePlist([
            "Label": "com.vendor.updater",
            "Program": "/Library/Application Support/Vendor/Updater.app/Contents/MacOS/Updater",
            "AssociatedBundleIdentifiers": ["com.vendor.a", "com.vendor.b"]
        ], to: folder.appendingPathComponent("com.vendor.updater.plist"))
        func claimant(_ url: URL, among apps: [InstalledApp]) -> InstalledApp? {
            AppUninstallScanPolicy.claimant(
                forLeftoverName: url.lastPathComponent,
                category: .launchAgents,
                ownerID: removing.id,
                among: apps,
                appGroupClaims: AppGroupClaims(),
                path: url
            )
        }
        #expect(AppUninstallScanPolicy.launchJobMatch(at: both, category: .launchAgents, app: removing) == .launchJobListing)
        #expect(claimant(both, among: [removing, kept])?.id == kept.id)
        #expect(claimant(both, among: [removing]) == nil)

        // Starts a program inside the kept app.
        let inKept = try writePlist(["Label": "x", "Program": "/Applications/B.app/Contents/MacOS/agent"],
                                    to: folder.appendingPathComponent("x.plist"))
        #expect(claimant(inKept, among: [kept])?.id == kept.id)

        // Without the path only the name is read, as before.
        #expect(AppUninstallScanPolicy.claimant(
            forLeftoverName: both.lastPathComponent, category: .launchAgents, ownerID: removing.id,
            among: [kept], appGroupClaims: AppGroupClaims()
        ) == nil)
    }

    @Test("A kept app keeps a helper tool through a /Library job that starts it, read off the main actor")
    func keptAppClaimsHelperToolThroughItsJob() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let daemons = folder.appendingPathComponent("LaunchDaemons", isDirectory: true)
        // The removed app's id is a prefix of the tool's name, and the tool is
        // the kept product's.
        let removing = makeApp(name: "Vendor", bundlePath: "/Applications/Vendor.app", bundleID: "com.vendor.app")
        let kept = makeApp(name: "Vendor 2", bundlePath: "/Applications/Vendor 2.app", bundleID: "com.vendor.app2")
        let tool = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.vendor.app.UpdaterDaemon")
        try writePlist([
            "Label": "com.vendor.app.UpdaterDaemon",
            "Program": tool.path,
            "AssociatedBundleIdentifiers": ["com.vendor.app2"]
        ], to: daemons.appendingPathComponent("com.vendor.app.UpdaterDaemon.plist"))
        let row = UninstallItem(
            path: tool,
            sizeBytes: 0,
            category: .helperTools,
            safetyInfo: AppUninstallScanPolicy.safetyInfo(for: .helperTool, category: .helperTools, url: tool, appName: "Vendor"),
            matchReason: .helperTool,
            isSelected: false
        )
        let claims = AppGroupClaims.gather(
            for: [kept], leftovers: [row], readSignature: { _ in nil }, remembered: [], launchRoots: [daemons]
        )
        #expect(claims.launchEvidence[tool.standardizedFileURL.path]?.starters.count == 1)
        // What was read is what counts, even once the folder is gone.
        try fm.removeItem(at: daemons)
        func claimant(_ apps: [InstalledApp]) -> InstalledApp? {
            AppUninstallScanPolicy.claimant(
                forLeftoverName: tool.lastPathComponent,
                category: .helperTools,
                ownerID: removing.id,
                among: apps,
                appGroupClaims: claims,
                path: tool
            )
        }
        #expect(claimant([removing, kept])?.id == kept.id)
        #expect(claimant([removing]) == nil)
    }

    @Test("A helper tool is one file, never a folder or a link named like one")
    func helperToolMustBeARegularFile() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let root = "/Library/PrivilegedHelperTools"
        let file = folder.appendingPathComponent("com.vendor.helper")
        try Data([0x01]).write(to: file)
        let directory = folder.appendingPathComponent("com.vendor.folder", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("com.vendor.link")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(PurgeHelperConstants.isAllowedSharedSystemLeftoverEntry(file, inRootAt: root))
        #expect(!PurgeHelperConstants.isAllowedSharedSystemLeftoverEntry(directory, inRootAt: root))
        #expect(!PurgeHelperConstants.isAllowedSharedSystemLeftoverEntry(link, inRootAt: root))
        // Other shared folders still take a folder.
        #expect(PurgeHelperConstants.isAllowedSharedSystemLeftoverEntry(directory, inRootAt: "/Library/Caches"))
    }

    @Test("A program that is there, on this Mac's own disk, is present; a drive's never is")
    func programPresence() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        #expect(LaunchJobPlist(label: "x", program: "/usr/bin/true").programIsPresent)
        #expect(!LaunchJobPlist(label: "x", program: "/Volumes/Gone-\(UUID().uuidString)/agent").programIsPresent)
        // The startup disk finds `/volumes` too, so it is a drive as well.
        #expect(!LaunchJobPlist(label: "x", program: "/volumes/Gone-\(UUID().uuidString)/agent").programIsMissing)
        #expect(!LaunchJobPlist(label: "x", program: "/volumes/Gone-\(UUID().uuidString)/agent").programIsPresent)
        #expect(!LaunchJobPlist(label: "x", program: "true").programIsPresent)
        #expect(!LaunchJobPlist(label: "x", program: folder.appendingPathComponent("none").path).programIsPresent)

        // A folder on the way that links to an unplugged drive: not missing.
        let drive = folder.appendingPathComponent("drive")
        try fm.createSymbolicLink(atPath: drive.path, withDestinationPath: "/Volumes/Gone-\(UUID().uuidString)")
        #expect(!LaunchJobPlist(label: "x", program: drive.appendingPathComponent("bin/agent").path).programIsMissing)
        #expect(LaunchJobPlist(label: "x", program: folder.appendingPathComponent("bin/agent").path).programIsMissing)

        let job = LaunchJobPlist(label: "x", program: "/Applications/Outer.app/Contents/Helpers/Inner.app/Contents/MacOS/x")
        #expect(job.enclosingAppBundle?.path == "/Applications/Outer.app")
        #expect(LaunchJobPlist(label: "x", program: "/usr/bin/true").enclosingAppBundle == nil)
    }

    @Test("The removed-app review ticks a matched agent at home and leaves /Library ones for the user")
    func reviewTicksOnlyHomeLaunchJobs() {
        let app = makeApp()
        func item(_ path: String, _ category: UninstallCategory) -> UninstallItem {
            UninstallItem(
                path: URL(fileURLWithPath: path),
                sizeBytes: 0,
                category: category,
                safetyInfo: SafetyInfo(level: .safe, headline: "", explanation: "", recoverySteps: "", reinstallCommand: nil),
                matchReason: .launchJob,
                isSelected: true
            )
        }
        let items = [
            item("/Users/example/Library/LaunchAgents/us.zoom.updater.plist", .launchAgents),
            item("/Library/LaunchDaemons/us.zoom.ZoomDaemon.plist", .launchDaemons),
            item("/Library/PrivilegedHelperTools/us.zoom.ZoomDaemon", .helperTools)
        ]
        // Read evidence handed in, so nothing reads this Mac's /Library.
        var claims = AppGroupClaims()
        for row in items { claims.launchEvidence[row.path.standardizedFileURL.path] = AppUninstallScanPolicy.LaunchEvidence() }
        let reviewed = RemovedAppReviewFiltering.reviewItems(
            from: items,
            owner: app,
            survivors: [],
            appGroupClaims: claims,
            home: home
        )
        #expect(reviewed.map(\.isSelected) == [true, false, false])
    }
}

/// Stopping an app's startup items before they move (#462), and the note the
/// completion screen shows afterwards.
@Suite("Stopping startup items before the move")
struct StartupItemCleanupTests {
    private let fm = FileManager.default

    private func makeHome() throws -> URL {
        let home = fm.temporaryDirectory.appendingPathComponent("startup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/LaunchAgents"), withIntermediateDirectories: true)
        return home
    }

    private func writePlist(_ plist: [String: Any], to url: URL) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        return url
    }

    @Test("Only a labelled plist in the user's own launchd folders is a job Purge stops")
    func userDomainJobsOnly() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        let agent = try writePlist(["Label": "com.vendor.agent", "Program": "/usr/bin/true"],
                                   to: agents.appendingPathComponent("com.vendor.agent.plist"))
        let unlabelled = try writePlist(["Program": "/usr/bin/true"], to: agents.appendingPathComponent("com.vendor.none.plist"))
        let elsewhere = try writePlist(["Label": "com.vendor.elsewhere", "Program": "/usr/bin/true"],
                                       to: home.appendingPathComponent("Library/Preferences/com.vendor.elsewhere.plist"))
        let daemon = URL(fileURLWithPath: "/Library/LaunchDaemons/com.vendor.daemon.plist")
        let apple = try writePlist(["Label": "com.apple.Finder", "Program": "/usr/bin/true"],
                                   to: agents.appendingPathComponent("com.vendor.apple.plist"))
        let purge = try writePlist(["Label": "io.getpurge.watch", "Program": "/usr/bin/true"],
                                   to: agents.appendingPathComponent("com.vendor.purge.plist"))

        let jobs = StartupItemCleanup.userDomainJobs(among: [agent, unlabelled, elsewhere, daemon, apple, purge], home: home)
        #expect(jobs == [LaunchAgentJob(label: "com.vendor.agent", plist: agent.standardizedFileURL)])
        #expect(StartupItemCleanup.userDomainRoots(home: home).contains("/Library/LaunchAgents"))
        #expect(!StartupItemCleanup.userDomainRoots(home: home).contains("/Library/LaunchDaemons"))
    }

    @Test("Only the jobs launchd stopped are kept to start again")
    func stopKeepsStoppedJobs() {
        let jobs = ["a", "b", "c"].map { LaunchAgentJob(label: $0, plist: URL(fileURLWithPath: "/tmp/\($0).plist")) }
        let stopped = StartupItemCleanup.stop(jobs) { job in
            switch job.label {
            case "a": return .stopped
            case "b": return .notLoaded
            default: return .failed("no")
            }
        }
        #expect(stopped.map(\.label) == ["a"])
    }

    @Test("A stopped job starts again only when its plist did not move")
    func restartsOnlyUnmovedJobs() throws {
        let home = try makeHome()
        defer { try? fm.removeItem(at: home) }
        let stayed = try writePlist(["Label": "stayed"], to: home.appendingPathComponent("Library/LaunchAgents/stayed.plist"))
        let moved = home.appendingPathComponent("Library/LaunchAgents/moved.plist")
        let refused = try writePlist(["Label": "refused"], to: home.appendingPathComponent("Library/LaunchAgents/refused.plist"))

        final class Started: @unchecked Sendable {
            private let lock = NSLock()
            private var names: [String] = []
            func append(_ name: String) { lock.lock(); names.append(name); lock.unlock() }
            var all: [String] { lock.lock(); defer { lock.unlock() }; return names }
        }
        let started = Started()
        let notStarted = StartupItemCleanup.restartUnmoved(
            [
                LaunchAgentJob(label: "stayed", plist: stayed),
                LaunchAgentJob(label: "moved", plist: moved),
                LaunchAgentJob(label: "refused", plist: refused)
            ],
            starter: { plist in
                started.append(plist.lastPathComponent)
                return plist.lastPathComponent != "refused.plist"
            }
        )
        #expect(started.all == ["stayed.plist", "refused.plist"])
        #expect(notStarted == ["refused"])
    }

    @Test("The note shows after a startup item or helper tool moved, and not otherwise")
    func noteOnlyForStartupItems() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        #expect(StartupItemCleanup.includesStartupItems(["/Users/example/Library/LaunchAgents/com.v.plist"], home: home))
        #expect(StartupItemCleanup.includesStartupItems(["/Library/LaunchDaemons/com.v.plist"], home: home))
        #expect(StartupItemCleanup.includesStartupItems(["/Library/PrivilegedHelperTools/com.v.helper"], home: home))
        #expect(!StartupItemCleanup.includesStartupItems(
            ["/Users/example/Library/Caches/com.v", "/Applications/V.app"], home: home
        ))
    }

    @Test("The completion screen asks for a restart once, for the stronger reason")
    @MainActor
    func restartReasonKeepsTheStrongerOne() {
        let session = DeletionSession(totalBytes: 0, totalItems: 0)
        #expect(session.startupRestart == nil)
        session.noteStartupRestart(.startPaused)
        #expect(session.startupRestart == .startPaused)
        session.noteStartupRestart(.finishRemoving)
        session.noteStartupRestart(.startPaused)
        #expect(session.startupRestart == .finishRemoving)
        #expect(session.notes.isEmpty)
        #expect(!StartupItemCleanup.RestartReason.finishRemoving.line.isEmpty)
        #expect(StartupItemCleanup.RestartReason.startPaused.line != StartupItemCleanup.RestartReason.finishRemoving.line)
    }
}
