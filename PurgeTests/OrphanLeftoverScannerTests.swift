import Foundation
import Testing
@testable import Purge

/// Runs the orphan scan on a temporary home with throwaway settings and a fixed
/// list of installed apps, so it never reads the user's Library, their Dev Tools
/// staleness setting, or this Mac's app folders (#171).
@Suite("Orphan leftover scanning")
struct OrphanLeftoverScannerTests {
    private let settings = ThrowawayDefaults()

    /// Enough apps for the scan to trust the list, none of them the leftover's owner.
    /// Walking the real app folders takes seconds per call and blocks a thread,
    /// which stalled every other test on CI's smaller runners.
    private static let installed = OrphanLeftoverScanPolicy.InstalledAppIndex(
        diskBundleIDs: ["com.vendor.one", "com.vendor.two", "org.example.three", "net.example.four", "io.example.five"],
        evidence: InstalledCodeEvidence()
    )

    /// A home holding one Application Support folder no installed app claims,
    /// with nothing inside changed for 200 days.
    private func homeWithOldLeftover() throws -> (home: URL, leftover: URL) {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        let leftover = home.appendingPathComponent(
            "Library/Application Support/com.purgetest.\(UUID().uuidString.prefix(8).lowercased())",
            isDirectory: true
        )
        try fm.createDirectory(at: leftover, withIntermediateDirectories: true)
        let file = leftover.appendingPathComponent("data.db")
        try Data([0x00]).write(to: file)
        let longAgo = Date().addingTimeInterval(-200 * 86_400)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: leftover.path)
        return (home, leftover)
    }

    private func scan(home: URL, ledger: LeftoverOwnerLedger = LeftoverOwnerLedger()) async -> [String] {
        await scanItems(home: home, ledger: ledger).map { $0.path.standardizedFileURL.path }
    }

    private func scanItems(
        home: URL,
        ledger: LeftoverOwnerLedger = LeftoverOwnerLedger(),
        catalog: AppDotFolderCatalog = .empty
    ) async -> [UninstallItem] {
        var items: [UninstallItem] = []
        let scanner = OrphanLeftoverScanner(
            home: home,
            defaults: settings.defaults,
            installedApps: { Self.installed },
            ledger: { _ in ledger },
            catalog: catalog,
            // Only the temporary home's, never this Mac's `/Library` jobs (#462).
            launchItemRoots: { home in
                OrphanLeftoverScanPolicy.launchItemRoots(home: home).filter { $0.url.path.hasPrefix(home.path) }
            }
        )
        for await item in scanner.orphanStream() {
            items.append(item)
        }
        return items
    }

    /// A human-named Application Support folder, untouched for 200 days.
    private func addHumanNamedLeftover(named name: String, to home: URL) throws -> URL {
        let fm = FileManager.default
        let folder = home.appendingPathComponent("Library/Application Support/\(name)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("state.db")
        try Data([0x01]).write(to: file)
        let longAgo = Date().addingTimeInterval(-200 * 86_400)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: folder.path)
        return folder
    }

    @Test
    func findsAnOldLeftoverInTheHomeItWasGiven() async throws {
        #expect(Self.installed.looksComplete)
        let (home, leftover) = try homeWithOldLeftover()
        defer { try? FileManager.default.removeItem(at: home) }
        settings.defaults.set(DevToolsStalenessOption.threeMonths.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)

        #expect(await scan(home: home) == [leftover.standardizedFileURL.path])
    }

    /// The ledger saw Antigravity match its folder while installed (#224). With
    /// the app gone the folder is offered, with the ledger as its evidence and the
    /// app's id on it for the confirm-time check. Without the ledger a human name
    /// attributes nothing.
    @Test
    func humanNamedFolderIsOfferedOnlyWithTheLedger() async throws {
        let (home, bundleIDLeftover) = try homeWithOldLeftover()
        defer { try? FileManager.default.removeItem(at: home) }
        settings.defaults.set(DevToolsStalenessOption.threeMonths.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)
        let folder = try addHumanNamedLeftover(named: "Antigravity", to: home)

        #expect(await scan(home: home) == [bundleIDLeftover.standardizedFileURL.path])

        var ledger = LeftoverOwnerLedger()
        ledger.record(bundleID: "com.google.antigravity", displayName: "Antigravity",
                      folders: ["~/Library/Application Support/Antigravity"])
        let items = await scanItems(home: home, ledger: ledger)
        let found = items.first { $0.path.standardizedFileURL.path == folder.standardizedFileURL.path }
        #expect(found?.matchReason == .ownerLedger)
        #expect(found?.ownerBundleIDs == ["com.google.antigravity"])
        #expect(found?.safetyInfo.headline == "Antigravity")
        #expect(found?.safetyInfo.level == .medium)
        #expect(found?.isSelected == false)
        #expect(items.count == 2)
    }

    /// `Application Support/Antigravity` with `Preferences/com.google.antigravity.plist`
    /// and the app gone is offered on the plist's evidence (#224). The plist
    /// itself is not offered: Preferences is left out of the scan by design.
    @Test
    func humanNamedFolderIsOfferedOnAPreferencesIdentifier() async throws {
        let (home, bundleIDLeftover) = try homeWithOldLeftover()
        defer { try? FileManager.default.removeItem(at: home) }
        settings.defaults.set(DevToolsStalenessOption.threeMonths.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)
        let folder = try addHumanNamedLeftover(named: "Antigravity", to: home)
        let preferences = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data().write(to: preferences.appendingPathComponent("com.google.antigravity.plist"))

        let items = await scanItems(home: home)
        #expect(items.map { $0.path.standardizedFileURL.path }.sorted()
            == [bundleIDLeftover.standardizedFileURL.path, folder.standardizedFileURL.path].sorted())
        let found = items.first { $0.path.standardizedFileURL.path == folder.standardizedFileURL.path }
        #expect(found?.matchReason == .libraryCrossEvidence)
        #expect(found?.ownerBundleIDs == ["com.google.antigravity"])
        #expect(found?.safetyInfo.headline == "Antigravity")
        #expect(found?.safetyInfo.level == .medium)
    }

    /// A catalog dot folder of a removed app is offered as home folder data, with
    /// the catalog as its evidence. Its shared parent is not (#224).
    @Test
    func catalogDotFolderIsOfferedAsHomeFolderData() async throws {
        let (home, bundleIDLeftover) = try homeWithOldLeftover()
        defer { try? FileManager.default.removeItem(at: home) }
        settings.defaults.set(DevToolsStalenessOption.threeMonths.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)
        let fm = FileManager.default
        let gemini = home.appendingPathComponent(".gemini", isDirectory: true)
        let antigravity = gemini.appendingPathComponent("antigravity", isDirectory: true)
        try fm.createDirectory(at: antigravity, withIntermediateDirectories: true)
        let file = antigravity.appendingPathComponent("brain.db")
        try Data([0x02]).write(to: file)
        let longAgo = Date().addingTimeInterval(-200 * 86_400)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path)
        try fm.setAttributes([.modificationDate: longAgo], ofItemAtPath: antigravity.path)
        try Data("cli".utf8).write(to: gemini.appendingPathComponent("settings.json"))
        let catalog = try AppDotFolderCatalog.parse(Data("""
        {"apps": [{"bundle_id": "com.google.antigravity", "display_name": "Antigravity",
                   "folders": ["~/.gemini/antigravity", "~/.antigravity"]}]}
        """.utf8))

        #expect(await scan(home: home) == [bundleIDLeftover.standardizedFileURL.path])

        let items = await scanItems(home: home, catalog: catalog)
        #expect(items.map { $0.path.standardizedFileURL.path }.sorted()
            == [bundleIDLeftover.standardizedFileURL.path, antigravity.standardizedFileURL.path].sorted())
        let found = items.first { $0.path.standardizedFileURL.path == antigravity.standardizedFileURL.path }
        #expect(found?.category == .homeFolderData)
        #expect(found?.matchReason == .dotFolderCatalog)
        #expect(found?.ownerBundleIDs == ["com.google.antigravity"])
        #expect(found?.safetyInfo.headline == "Antigravity")
        #expect(found?.safetyInfo.level == .medium)
        #expect(found?.isSelected == false)
    }

    /// Two years is longer than the leftover has sat untouched, so the scan keeps it.
    @Test
    func readsTheStalenessSettingFromTheDefaultsItWasGiven() async throws {
        let (home, _) = try homeWithOldLeftover()
        defer { try? FileManager.default.removeItem(at: home) }
        settings.defaults.set(DevToolsStalenessOption.twoYears.rawValue, forKey: DevToolsStalenessOption.userDefaultsKey)

        #expect(await scan(home: home).isEmpty)
    }
}

// MARK: Startup items whose program is gone (#462)

extension OrphanLeftoverScannerTests {
    private func writeAgent(_ plist: [String: Any], named name: String, in home: URL) throws -> URL {
        let url = home.appendingPathComponent("Library/LaunchAgents/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        return url
    }

    @Test("A startup item whose program is gone is offered unticked, and nothing looser")
    func startupItemsWithMissingPrograms() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let tag = UUID().uuidString.prefix(8).lowercased()
        let gone = "/Applications/Purgetest-\(tag).app/Contents/MacOS/agent"

        let stale = try writeAgent(["Label": "com.purgetest.\(tag).agent", "Program": gone],
                                   named: "com.purgetest.\(tag).agent.plist", in: home)
        let hidden = try writeAgent(["Label": "com.purgetest.\(tag).hidden", "ProgramArguments": [gone, "--flag"]],
                                    named: ".com.purgetest.\(tag).hidden.plist", in: home)
        // Each of these stays.
        _ = try writeAgent(["Label": "com.purgetest.\(tag).present", "Program": "/usr/bin/true"],
                           named: "present.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).script", "ProgramArguments": ["/bin/bash", "/gone/\(tag)/run.sh"]],
                           named: "script.plist", in: home)
        _ = try writeAgent(["Label": "com.apple.purgetest.\(tag)", "Program": gone],
                           named: "apple.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).named", "Program": gone, "AssociatedBundleIdentifiers": ["com.apple.Safari"]],
                           named: "names-apple.plist", in: home)
        _ = try writeAgent(["Label": "com.vendor.one.helper", "Program": gone],
                           named: "owned.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).owner", "Program": gone, "AssociatedBundleIdentifiers": ["com.vendor.two"]],
                           named: "owner-installed.plist", in: home)
        _ = try writeAgent(["Label": "io.getpurge.\(tag)", "Program": gone],
                           named: "purge.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).relative", "Program": "bin/agent-\(tag)"],
                           named: "relative.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).volume", "Program": "/Volumes/Gone-\(tag)/agent"],
                           named: "volume.plist", in: home)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).noprogram"],
                           named: "noprogram.plist", in: home)
        // A broken link is something on disk, so it stays too.
        let linkTarget = home.appendingPathComponent("link-\(tag)")
        try fm.createSymbolicLink(at: linkTarget, withDestinationURL: URL(fileURLWithPath: "/gone/\(tag)"))
        _ = try writeAgent(["Label": "com.purgetest.\(tag).link", "Program": linkTarget.path],
                           named: "link.plist", in: home)

        let items = await scanItems(home: home)
        #expect(Set(items.map { $0.path.standardizedFileURL.path })
            == [stale.standardizedFileURL.path, hidden.standardizedFileURL.path])
        for item in items {
            #expect(item.matchReason == .missingProgram)
            #expect(item.category == .launchAgents)
            #expect(!item.isSelected)
            #expect(item.safetyInfo.level == .medium)
        }
        let found = items.first { $0.path.standardizedFileURL.path == stale.standardizedFileURL.path }
        #expect(found?.safetyInfo.headline == "com.purgetest.\(tag).agent")
        #expect(found?.ownerBundleIDs == ["com.purgetest.\(tag).agent"])
    }

    @Test("At confirm a startup item is read again and kept when its program is back")
    func startupItemRecheckedAtConfirm() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let program = home.appendingPathComponent("agent")
        let plist = try writeAgent(["Label": "com.purgetest.confirm", "Program": program.path],
                                   named: "com.purgetest.confirm.plist", in: home)

        func keeps(path: URL? = plist, present: Set<String> = [], installed: OrphanLeftoverScanPolicy.InstalledAppIndex = Self.installed) -> Bool {
            OrphanLeftoverScanPolicy.keepsAtConfirm(
                ownerBundleIDs: ["com.purgetest.confirm"],
                folderName: plist.lastPathComponent,
                category: .launchAgents,
                evidence: .missingProgram,
                installed: installed,
                presentOwners: present,
                path: path
            )
        }
        #expect(!keeps())
        #expect(keeps(path: nil))
        #expect(keeps(present: ["com.purgetest.confirm"]))
        let empty = OrphanLeftoverScanPolicy.InstalledAppIndex(diskBundleIDs: [], evidence: InstalledCodeEvidence())
        #expect(keeps(installed: empty))
        let owner = OrphanLeftoverScanPolicy.InstalledAppIndex(
            diskBundleIDs: Self.installed.diskBundleIDs.union(["com.purgetest"]),
            evidence: InstalledCodeEvidence()
        )
        #expect(keeps(installed: owner))

        try Data([0x01]).write(to: program)
        #expect(keeps())
    }
}

// MARK: Startup items whose apps are gone (#462)

extension OrphanLeftoverScannerTests {
    @Test("A startup item naming only gone apps is offered, and kept while any named app is here")
    func startupItemsWhoseAppsAreGone() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let tag = UUID().uuidString.prefix(8).lowercased()
        let gone = "com.purgetest.\(tag).app"

        let offered = try writeAgent(["Label": "com.purgetest.\(tag).daemon", "Program": "/usr/bin/true",
                                      "AssociatedBundleIdentifiers": [gone]],
                                     named: "offered.plist", in: home)
        // One named app is still installed.
        _ = try writeAgent(["Label": "com.purgetest.\(tag).shared", "Program": "/usr/bin/true",
                            "AssociatedBundleIdentifiers": [gone, "com.vendor.one"]],
                           named: "shared.plist", in: home)
        // The program is inside a bundle an installed app owns.
        let ownedBundle = home.appendingPathComponent("Support/Owned.app", isDirectory: true)
        try fm.createDirectory(at: ownedBundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.vendor.two.updater"], format: .xml, options: 0)
            .write(to: ownedBundle.appendingPathComponent("Contents/Info.plist"))
        let ownedProgram = ownedBundle.appendingPathComponent("Contents/MacOS/updater")
        try Data([0x01]).write(to: ownedProgram)
        _ = try writeAgent(["Label": "com.purgetest.\(tag).inowned", "Program": ownedProgram.path,
                            "AssociatedBundleIdentifiers": [gone]],
                           named: "in-owned-bundle.plist", in: home)
        // The program is inside a bundle no installed app owns.
        let goneBundle = home.appendingPathComponent("Support/Gone.app", isDirectory: true)
        try fm.createDirectory(at: goneBundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.purgetest.\(tag).updater"], format: .xml, options: 0)
            .write(to: goneBundle.appendingPathComponent("Contents/Info.plist"))
        let goneProgram = goneBundle.appendingPathComponent("Contents/MacOS/updater")
        try Data([0x01]).write(to: goneProgram)
        let inGone = try writeAgent(["Label": "com.purgetest.\(tag).ingone", "Program": goneProgram.path,
                                     "AssociatedBundleIdentifiers": [gone]],
                                    named: "in-gone-bundle.plist", in: home)

        let items = await scanItems(home: home)
        #expect(Set(items.map { $0.path.standardizedFileURL.path })
            == [offered.standardizedFileURL.path, inGone.standardizedFileURL.path])
        for item in items {
            #expect(item.matchReason == .ownerAppsGone)
            #expect(!item.isSelected)
            #expect(item.safetyInfo.level == .medium)
        }

        // At confirm: kept once a named app is back.
        func keeps(_ installed: OrphanLeftoverScanPolicy.InstalledAppIndex) -> Bool {
            OrphanLeftoverScanPolicy.keepsAtConfirm(
                ownerBundleIDs: ["com.purgetest.\(tag).daemon", "offered", gone],
                folderName: offered.lastPathComponent,
                category: .launchAgents,
                evidence: .ownerAppsGone,
                installed: installed,
                presentOwners: [],
                path: offered
            )
        }
        #expect(!keeps(Self.installed))
        let back = OrphanLeftoverScanPolicy.InstalledAppIndex(
            diskBundleIDs: Self.installed.diskBundleIDs.union([gone]),
            evidence: InstalledCodeEvidence()
        )
        #expect(keeps(back))
    }

    @Test("A startup item stays while its app's bundle is here, its program is on a drive, or an app extends its label")
    func startupItemsThatStay() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let tag = UUID().uuidString.prefix(8).lowercased()
        func offered(_ url: URL, _ installed: OrphanLeftoverScanPolicy.InstalledAppIndex = Self.installed) -> MatchReason? {
            OrphanLeftoverScanPolicy.orphanLaunchItem(at: url, installed: installed)?.reason
        }

        // The program moved inside an app that is still here.
        let bundle = home.appendingPathComponent("Apps/Kept-\(tag).app", isDirectory: true)
        try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let inKept = try writeAgent(["Label": "com.purgetest.\(tag).inkept",
                                     "Program": bundle.appendingPathComponent("Contents/Library/LoginItems/Agent.app/Contents/MacOS/Agent").path],
                                    named: "in-kept.plist", in: home)
        #expect(offered(inKept) == nil)
        try fm.removeItem(at: bundle)
        #expect(offered(inKept) == .missingProgram)

        // Names only gone apps, but its program is on a drive.
        let onDrive = try writeAgent(["Label": "com.purgetest.\(tag).drive", "Program": "/Volumes/Gone-\(tag)/agent",
                                      "AssociatedBundleIdentifiers": ["com.purgetest.\(tag).app"]],
                                     named: "on-drive.plist", in: home)
        #expect(offered(onDrive) == nil)

        // An installed app whose id extends the label owns the label.
        let child = try writeAgent(["Label": "com.purgetest.\(tag).agent", "Program": "/gone/\(tag)/agent"],
                                   named: "child.plist", in: home)
        #expect(offered(child) == .missingProgram)
        let withChild = OrphanLeftoverScanPolicy.InstalledAppIndex(
            diskBundleIDs: Self.installed.diskBundleIDs.union(["com.purgetest.\(tag).agent.app"]),
            evidence: InstalledCodeEvidence()
        )
        #expect(offered(child, withChild) == nil)
    }

    @Test("A helper tool is offered only when every job that starts it names only gone apps")
    func helperToolOfGoneApps() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("purgetest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let tools = root.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)
        let daemons = root.appendingPathComponent("LaunchDaemons", isDirectory: true)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        try fm.createDirectory(at: daemons, withIntermediateDirectories: true)
        let tag = UUID().uuidString.prefix(8).lowercased()
        let tool = tools.appendingPathComponent("com.purgetest.\(tag).daemon")
        try Data([0x01]).write(to: tool)

        func daemon(_ name: String, names ids: [String]) throws {
            let plist: [String: Any] = ["Label": name, "Program": tool.path, "AssociatedBundleIdentifiers": ids]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: daemons.appendingPathComponent("\(name).plist"))
        }
        func offered(_ url: URL = tool) -> OrphanLeftoverScanPolicy.OrphanLaunchItem? {
            OrphanLeftoverScanPolicy.orphanHelperTool(at: url, installed: Self.installed, jobRoots: [daemons])
        }

        // No job starts it: nothing says whose it is.
        #expect(offered() == nil)

        try daemon("com.purgetest.\(tag).daemon", names: ["com.purgetest.\(tag).app"])
        let found = try #require(offered())
        #expect(found.reason == .ownerAppsGone)
        #expect(found.ownerIDs.contains("com.purgetest.\(tag).app"))

        // A second job that starts it names an installed app.
        try daemon("com.purgetest.\(tag).other", names: ["com.vendor.one"])
        #expect(offered() == nil)
        try fm.removeItem(at: daemons.appendingPathComponent("com.purgetest.\(tag).other.plist"))
        #expect(offered() != nil)

        // A plist in the job folders that can't be read could start it for
        // an app that is still here, so the tool stays.
        let unreadable = daemons.appendingPathComponent("com.purgetest.\(tag).broken.plist")
        try Data("not a plist".utf8).write(to: unreadable)
        #expect(offered() == nil)
        try fm.removeItem(at: unreadable)
        #expect(offered() != nil)

        // A link in the tools folder is never a tool.
        let link = tools.appendingPathComponent("com.purgetest.\(tag).link")
        try fm.createSymbolicLink(at: link, withDestinationURL: tool)
        #expect(offered(link) == nil)
    }
}
