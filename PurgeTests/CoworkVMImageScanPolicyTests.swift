import Darwin
import Foundation
import Testing
@testable import Purge

/// Claude's Cowork VM disk (#468): only `rootfs.img` and its origin file, only
/// when the compressed cache can rebuild it, Claude is quit and nothing has it
/// open. Every test builds its own home in a temporary folder.
@Suite("Claude Cowork VM disk (#468)")
struct CoworkVMImageScanPolicyTests {
    typealias Policy = CoworkVMImageScanPolicy

    static let version = "37817e321a4a5cfd1b8a667aa82bff9a55fb8f3b"

    /// The offered row's text, which the held row reuses.
    static let offeredInfo = SafetyInfo(
        level: .medium,
        headline: "Claude Cowork VM Disk",
        explanation: "The disk of Claude's Cowork VM.",
        recoverySteps: "Claude rebuilds it.",
        reinstallCommand: nil
    )

    /// A home with a bundle laid out the way Claude 1.6 writes it.
    static func makeHome() throws -> URL {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("cowork-vm-\(UUID().uuidString)", isDirectory: true)
        let bundle = URL(fileURLWithPath: Policy.bundleFolder(home: home.path), isDirectory: true)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: bundle.appendingPathComponent(name))
        }
        try write("rootfs.img", "disk")
        try write("rootfs.img.zst", "compressed")
        try write(".rootfs.img.origin", version)
        try write(".rootfs.img.zst.origin", version)
        for name in ["vmlinuz", "initrd", "initrd-micro"] {
            try write(name, "boot")
            try write(".\(name).origin", version)
        }
        try write("efivars.fd", "vars")
        try write("sessiondata.img", "sessions")
        try write(".cowork-adopted", version)
        try write("machineIdentifier", "id")
        return home
    }

    static func bundle(_ home: URL) -> URL {
        URL(fileURLWithPath: Policy.bundleFolder(home: home.path), isDirectory: true)
    }

    static func image(_ home: URL) -> String { bundle(home).appendingPathComponent("rootfs.img").path }
    static func origin(_ home: URL) -> String { bundle(home).appendingPathComponent(".rootfs.img.origin").path }

    /// Claude quit, and an `lsof` listing with one unrelated open file.
    static func context(running: Bool = false, lsof: String? = "p1\ncFinder\nn/System/Library/foo\n") -> Policy.Context {
        Policy.Context(isClaudeRunning: { running }, openFiles: { lsof })
    }

    /// A listing in which the VM process has the image open.
    static func holding(_ home: URL) -> String {
        "p42\ncVirtualization\nn\(image(home))\n"
    }

    /// The scan's row, with nothing on the exclusion list.
    static func rows(_ home: URL, _ context: Policy.Context) -> [(label: String, paths: [URL])] {
        Policy.definitions(home: home.path, context: context, isExcluded: { _ in false })
    }

    static func offered(
        _ path: String,
        _ home: URL,
        _ context: Policy.Context = context(),
        _ check: NvmNodeVersionPolicy.Check = .scan
    ) -> Bool {
        Policy.isOffered(path, home: home.path, context: context, check: check)
    }

    // MARK: Offered

    @Test
    func imageAndOriginAreOfferedWhenTheCacheMatches() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for check in [NvmNodeVersionPolicy.Check.quick, .scan] {
            #expect(Self.offered(Self.image(home), home, Self.context(), check))
            #expect(Self.offered(Self.origin(home), home, Self.context(), check))
        }
        #expect(Self.offered(Self.image(home), home, Self.context(), .move))
    }

    @Test
    func theScanListsTheImageThenItsOrigin() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let rows = Self.rows(home, Self.context())
        #expect(rows.count == 1)
        #expect(rows.first?.label == Policy.label)
        #expect(rows.first?.paths.map(\.path) == [Self.image(home), Self.origin(home)])
    }

    /// The scanner drops excluded paths one by one. An exclusion on either file
    /// keeps the whole row out, so the image is never listed alone.
    @Test(arguments: ["rootfs.img", ".rootfs.img.origin"])
    func anExcludedFileKeepsTheRowOut(excluded: String) throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(Self.rows(home, Self.context()).count == 1)
        let rows = Policy.definitions(home: home.path, context: Self.context()) {
            $0.lastPathComponent == excluded
        }
        #expect(rows.isEmpty)
    }

    /// The origin can be refused while the image is offered, as when it has a
    /// second name. The scan then lists neither (review of #485).
    @Test(arguments: ["hard link", "link"])
    func theScanListsNothingWhenTheOriginIsRefused(kind: String) throws {
        let fm = FileManager.default
        let home = try Self.makeHome()
        defer { try? fm.removeItem(at: home) }
        let origin = URL(fileURLWithPath: Self.origin(home))
        switch kind {
        case "hard link":
            #expect(link(origin.path, home.appendingPathComponent("second-origin").path) == 0)
        default:
            let elsewhere = home.appendingPathComponent("origin-elsewhere")
            try fm.moveItem(at: origin, to: elsewhere)
            try fm.createSymbolicLink(at: origin, withDestinationURL: elsewhere)
        }
        #expect(!Self.offered(Self.origin(home), home, Self.context(), .quick))
        #expect(Self.rows(home, Self.context()).isEmpty)
    }

    @Test
    func versionsMayDifferOnlyInSurroundingWhitespace() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("\(Self.version)\n".utf8).write(to: URL(fileURLWithPath: Self.origin(home)))
        #expect(Self.offered(Self.image(home), home))
    }

    // MARK: Refused

    /// Each way the rebuild would not be local, or the files are not what Claude wrote.
    @Test(arguments: [
        "cache missing", "cache empty", "cache a folder", "cache a link",
        "cache origin missing", "cache origin differs", "cache origin empty",
        "image origin missing", "image origin empty", "image origin too big",
    ])
    func refusedWhenTheRebuildIsNotLocal(change: String) throws {
        let fm = FileManager.default
        let home = try Self.makeHome()
        defer { try? fm.removeItem(at: home) }
        let bundle = Self.bundle(home)
        let cache = bundle.appendingPathComponent("rootfs.img.zst")
        let cacheOrigin = bundle.appendingPathComponent(".rootfs.img.zst.origin")
        let imageOrigin = URL(fileURLWithPath: Self.origin(home))
        switch change {
        case "cache missing": try fm.removeItem(at: cache)
        case "cache empty": try Data().write(to: cache)
        case "cache a folder":
            try fm.removeItem(at: cache)
            try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        case "cache a link":
            let elsewhere = home.appendingPathComponent("elsewhere.zst")
            try Data("compressed".utf8).write(to: elsewhere)
            try fm.removeItem(at: cache)
            try fm.createSymbolicLink(at: cache, withDestinationURL: elsewhere)
        case "cache origin missing": try fm.removeItem(at: cacheOrigin)
        case "cache origin differs": try Data("0000000000000000000000000000000000000000".utf8).write(to: cacheOrigin)
        case "cache origin empty": try Data("\n".utf8).write(to: cacheOrigin)
        case "image origin missing": try fm.removeItem(at: imageOrigin)
        case "image origin empty": try Data().write(to: imageOrigin)
        case "image origin too big":
            let big = String(repeating: "a", count: Policy.originSizeLimit + 1)
            try Data(big.utf8).write(to: imageOrigin)
            try Data(big.utf8).write(to: cacheOrigin)
        default: Issue.record("unknown change \(change)")
        }
        for check in [NvmNodeVersionPolicy.Check.quick, .scan, .move] {
            #expect(!Self.offered(Self.image(home), home, Self.context(), check), "\(change) \(check)")
        }
        #expect(Self.rows(home, Self.context()).isEmpty)
    }

    @Test
    func refusedWhileClaudeRuns() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let running = Self.context(running: true)
        for check in [NvmNodeVersionPolicy.Check.quick, .scan, .move] {
            #expect(!Self.offered(Self.image(home), home, running, check))
            #expect(!Self.offered(Self.origin(home), home, running, check))
        }
        #expect(Self.rows(home, running).isEmpty)
    }

    @Test
    func refusedWhileAProcessHasTheImageOpen() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let busy = Self.context(lsof: Self.holding(home))
        #expect(!Self.offered(Self.image(home), home, busy, .scan))
        #expect(!Self.offered(Self.image(home), home, busy, .move))
        #expect(Self.rows(home, busy).isEmpty)
    }

    /// An empty answer is not proof that nothing is open.
    @Test
    func refusedWhenLsofCannotBeRead() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let unreadable = Self.context(lsof: nil)
        #expect(!Self.offered(Self.image(home), home, unreadable, .scan))
        #expect(!Self.offered(Self.image(home), home, unreadable, .move))
        #expect(Self.rows(home, unreadable).isEmpty)
    }

    /// The main-thread filter runs `.quick` on every scan flush, so it never
    /// waits for `lsof`.
    @Test
    func theQuickCheckNeverReadsLsof() throws {
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func add() { lock.lock(); value += 1; lock.unlock() }
            var calls: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let count = Count()
        let context = Policy.Context(isClaudeRunning: { false }, openFiles: { count.add(); return "" })
        #expect(Self.offered(Self.image(home), home, context, .quick))
        #expect(Self.offered(Self.origin(home), home, context, .quick))
        #expect(!Policy.refusesDeletion(URL(fileURLWithPath: Self.image(home)), home: home.path, context: context))
        #expect(count.calls == 0)
        _ = Self.rows(home, context)
        #expect(count.calls == 1, "the scan reads lsof once, for the image")
    }

    @Test(arguments: ["link", "hard link", "folder"])
    func refusedWhenTheImageIsNotOneRegularFile(kind: String) throws {
        let fm = FileManager.default
        let home = try Self.makeHome()
        defer { try? fm.removeItem(at: home) }
        let image = URL(fileURLWithPath: Self.image(home))
        switch kind {
        case "link":
            let elsewhere = home.appendingPathComponent("Documents/disk.img")
            try fm.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("disk".utf8).write(to: elsewhere)
            try fm.removeItem(at: image)
            try fm.createSymbolicLink(at: image, withDestinationURL: elsewhere)
        case "hard link":
            #expect(link(image.path, home.appendingPathComponent("second-name.img").path) == 0)
        case "folder":
            try fm.removeItem(at: image)
            try fm.createDirectory(at: image, withIntermediateDirectories: false)
        default:
            Issue.record("unknown kind \(kind)")
        }
        for check in [NvmNodeVersionPolicy.Check.quick, .scan, .move] {
            #expect(!Self.offered(image.path, home, Self.context(), check), "\(kind) \(check)")
            #expect(!Self.offered(Self.origin(home), home, Self.context(), check), "\(kind) \(check)")
        }
    }

    /// A link on the way would point the move somewhere else.
    @Test(arguments: ["Library/Application Support/Claude", "Library/Application Support/Claude/vm_bundles",
                      "Library/Application Support/Claude/vm_bundles/claudevm.bundle"])
    func refusedThroughALinkedFolder(linked: String) throws {
        let fm = FileManager.default
        let home = try Self.makeHome()
        defer { try? fm.removeItem(at: home) }
        let folder = home.appendingPathComponent(linked, isDirectory: true)
        let moved = home.appendingPathComponent("moved-\(UUID().uuidString)", isDirectory: true)
        try fm.moveItem(at: folder, to: moved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        for check in [NvmNodeVersionPolicy.Check.quick, .scan, .move] {
            #expect(!Self.offered(Self.image(home), home, Self.context(), check), "\(linked) \(check)")
            #expect(!Self.offered(Self.origin(home), home, Self.context(), check), "\(linked) \(check)")
        }
        // The scan's own reading refuses it too: neither offered nor held (#545).
        for context in [Self.context(), Self.context(running: true), Self.context(lsof: nil)] {
            #expect(Self.status(home, context) == .notListed, "\(linked)")
        }
    }

    // MARK: The origin file

    /// Right before its move the origin is refused while the image is still
    /// there, so a refused or failed image move leaves the pair as Claude wrote it.
    @Test
    func theOriginMovesOnlyAfterTheImage() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(!Self.offered(Self.origin(home), home, Self.context(), .move))
        try FileManager.default.removeItem(atPath: Self.image(home))
        #expect(Self.offered(Self.origin(home), home, Self.context(), .move))
        #expect(!Self.offered(Self.origin(home), home, Self.context(running: true), .move))
    }

    /// The order `FileDeleter.deleteItems` asks in: `isOfferedForCleanup` (the
    /// `.quick` check behind `refusesDeletion`) and then the move check, for the
    /// image and then for the origin, once the image is in the Trash. Review of
    /// #485 found the origin refused by the `.quick` check at that point.
    @Test
    func aCleanAsksForTheOriginAfterTheImageHasMoved() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let image = URL(fileURLWithPath: Self.image(home))
        let origin = URL(fileURLWithPath: Self.origin(home))
        let context = Self.context()
        #expect(!Policy.refusesDeletion(image, home: home.path, context: context))
        #expect(Policy.passesImmediateTrashBoundary(image, home: home.path, context: context))
        // The image's move failed: the origin stays with it.
        #expect(!Policy.passesImmediateTrashBoundary(origin, home: home.path, context: context))
        // The image moved.
        try FileManager.default.removeItem(at: image)
        #expect(!Policy.refusesDeletion(origin, home: home.path, context: context))
        #expect(Policy.passesImmediateTrashBoundary(origin, home: home.path, context: context))
        // Claude started, or its copy went, in between.
        #expect(Policy.refusesDeletion(origin, home: home.path, context: Self.context(running: true)))
        try FileManager.default.removeItem(at: Self.bundle(home).appendingPathComponent("rootfs.img.zst"))
        #expect(Policy.refusesDeletion(origin, home: home.path, context: context))
        // A scan with no image lists nothing, the origin included.
        #expect(Self.rows(home, context).isEmpty)
    }

    // MARK: Shape

    /// Session data, Claude's markers, the boot files, the compressed cache, the
    /// bundle itself, and the same names anywhere else.
    @Test(arguments: [
        "", "/..", "/sessiondata.img", "/sessiondata.img.bak", "/.cowork-adopted", "/machineIdentifier",
        "/efivars.fd", "/vmlinuz", "/initrd", "/initrd-micro", "/.vmlinuz.origin",
        "/rootfs.img.zst", "/.rootfs.img.zst.origin", "/rootfs.img.partial", "/rootfs.img/inner",
        "/ROOTFS.IMG", "/gvisorMacAddress", "/vmIP",
    ])
    func nothingElseInTheBundleIsAnEntry(suffix: String) {
        let home = "/Users/someone"
        let path = Policy.bundleFolder(home: home) + suffix
        #expect(Policy.entry(at: path, home: home) == nil, "\(suffix)")
        #expect(!Policy.isWhitelistedPath(path, home: home), "\(suffix)")
    }

    @Test(arguments: [
        "Library/Application Support/Claude/vm_bundles/rootfs.img",
        "Library/Application Support/Claude/vm_bundles/other.bundle/rootfs.img",
        "Library/Application Support/Claude/vm_bundles/claudevm.bundle/old/rootfs.img",
        "Library/Application Support/Claude/rootfs.img",
        "rootfs.img",
        "Library/Application Support/Claude-3p/vm_bundles/claudevm.bundle/rootfs.img",
    ])
    func theSameNamesElsewhereAreNotEntries(relative: String) {
        #expect(Policy.entry(at: "/Users/someone/\(relative)", home: "/Users/someone") == nil, "\(relative)")
    }

    @Test
    func onlyTheTwoFilesAreEntries() {
        let home = "/Users/someone"
        let bundle = Policy.bundleFolder(home: home)
        #expect(Policy.entry(at: "\(bundle)/rootfs.img", home: home) == .image)
        #expect(Policy.entry(at: "\(bundle)/.rootfs.img.origin", home: home) == .imageOrigin)
    }

    // MARK: Gates in the app

    /// `evaluate` allows the two files by shape, and nothing else in the bundle.
    @Test
    func evaluateAllowsOnlyTheTwoFiles() {
        let bundle = Policy.bundleFolder(home: DeletionSafetyPolicy.cachedHomePath)
        #expect(DeletionSafetyPolicy.evaluate(URL(fileURLWithPath: "\(bundle)/rootfs.img")) == .allow)
        #expect(DeletionSafetyPolicy.evaluate(URL(fileURLWithPath: "\(bundle)/.rootfs.img.origin")) == .allow)
        for name in ["", "/sessiondata.img", "/.cowork-adopted", "/rootfs.img.zst", "/.rootfs.img.zst.origin",
                     "/machineIdentifier", "/efivars.fd", "/vmlinuz", "/.."] {
            #expect(DeletionSafetyPolicy.evaluate(URL(fileURLWithPath: bundle + name)) != .allow, "\(name)")
        }
    }

    /// Paths in a throwaway home are not this rule's, so it leaves them to the others.
    @Test
    func theHooksLeaveOtherPathsAlone() {
        let other = URL(fileURLWithPath: "/Users/someone/Library/Caches/Homebrew")
        #expect(!Policy.refusesDeletion(other, home: "/Users/someone", context: Self.context(running: true)))
        #expect(Policy.passesImmediateTrashBoundary(other, home: "/Users/someone", context: Self.context(lsof: nil)))
    }

    @Test
    func theDefaultMoveCheckRunsTheCoworkRule() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let image = URL(fileURLWithPath: Self.image(home))
        #expect(FileDeleter.defaultImmediateMoveCheck(home: home.path, coworkVMImage: Self.context())(image))
        let running = FileDeleter.defaultImmediateMoveCheck(home: home.path, coworkVMImage: Self.context(running: true))
        #expect(!running(image), "refused while Claude runs")
        let busy = FileDeleter.defaultImmediateMoveCheck(home: home.path, coworkVMImage: Self.context(lsof: Self.holding(home)))
        #expect(!busy(image), "refused while the image is open")
        let unreadable = FileDeleter.defaultImmediateMoveCheck(home: home.path, coworkVMImage: Self.context(lsof: nil))
        #expect(!unreadable(image), "refused when lsof can't be read")
        #expect(unreadable(home.appendingPathComponent("Library/Caches/Homebrew")))
    }

    /// Claude rebuilds it on the next Cowork start, which takes time, and the
    /// row is only worth it when Cowork is rarely used. Clean Safe Items and
    /// scheduled cleans take only Safe rows.
    @Test
    func theRowIsNeverSafe() {
        #expect(DevScanner.automaticSafetyInfo(forDevToolLabel: Policy.label, primaryPath: nil).level == .medium)
        #expect(ExplanationDatabase.record(forKey: Policy.explanationKey)?.safetyLevel == .medium)
    }

    // MARK: Held while Claude is open

    static func status(_ home: URL, _ context: Policy.Context, excluded: String? = nil) -> Policy.Status {
        Policy.status(home: home.path, context: context) { $0.lastPathComponent == excluded }
    }

    @Test
    func theStatusNamesWhyTheDiskIsHeld() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(Self.status(home, Self.context()) == .offered)
        #expect(Self.status(home, Self.context(running: true)) == .held(.claudeRunning))
        #expect(Self.status(home, Self.context(lsof: Self.holding(home))) == .held(.inUse))
        #expect(Self.status(home, Self.context(lsof: nil)) == .held(.cannotCheck))
    }

    /// While Claude runs the answer is already known, so the scan skips `lsof`.
    @Test
    func aRunningClaudeIsHeldWithoutReadingLsof() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let context = Policy.Context(isClaudeRunning: { true }, openFiles: {
            Issue.record("lsof read while Claude runs")
            return ""
        })
        #expect(Self.status(home, context) == .held(.claudeRunning))
    }

    /// The held row is only for a disk Claude rebuilds locally. Anything the
    /// offered row would refuse for its files is not listed at all, Claude
    /// running or not.
    @Test(arguments: ["image missing", "cache missing", "cache origin differs", "image a link",
                      "image hard link", "origin missing", "excluded image", "excluded origin", "bundle missing"])
    func aDiskThatWouldNotBeOfferedIsNotHeldEither(change: String) throws {
        let fm = FileManager.default
        let home = try Self.makeHome()
        defer { try? fm.removeItem(at: home) }
        let bundle = Self.bundle(home)
        let image = URL(fileURLWithPath: Self.image(home))
        var excluded: String?
        switch change {
        case "image missing": try fm.removeItem(at: image)
        case "cache missing": try fm.removeItem(at: bundle.appendingPathComponent("rootfs.img.zst"))
        case "cache origin differs":
            try Data("0000000000000000000000000000000000000000".utf8)
                .write(to: bundle.appendingPathComponent(".rootfs.img.zst.origin"))
        case "image a link":
            let elsewhere = home.appendingPathComponent("disk.img")
            try fm.moveItem(at: image, to: elsewhere)
            try fm.createSymbolicLink(at: image, withDestinationURL: elsewhere)
        case "image hard link": #expect(link(image.path, home.appendingPathComponent("second.img").path) == 0)
        case "origin missing": try fm.removeItem(atPath: Self.origin(home))
        case "excluded image": excluded = "rootfs.img"
        case "excluded origin": excluded = ".rootfs.img.origin"
        case "bundle missing": try fm.removeItem(at: bundle)
        default: Issue.record("unknown change \(change)")
        }
        for context in [Self.context(), Self.context(running: true), Self.context(lsof: nil)] {
            let status = Self.status(home, context, excluded: excluded)
            #expect(status == .notListed, "\(change)")
            #expect(Policy.hold(for: status, home: home.path, offered: Self.offeredInfo) == nil, "\(change)")
        }
    }

    /// The scan's two readings agree with the checks the move makes: whenever the
    /// status offers the row, the image passes `.scan` and its origin `.quick`.
    @Test(arguments: [false, true])
    func anOfferedStatusPassesTheOfferChecks(running: Bool) throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let context = Self.context(running: running)
        let offered = Self.status(home, context) == .offered
        #expect(offered == !running)
        #expect(offered == Self.offered(Self.image(home), home, context, .scan))
        #expect(offered == Self.offered(Self.origin(home), home, context, .quick))
    }

    @Test(arguments: [Policy.HoldReason.claudeRunning, .inUse, .cannotCheck])
    func aHeldDiskIsListedWithNoPathToClean(reason: Policy.HoldReason) throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(Policy.definitions(for: .held(reason), home: home.path).isEmpty)
        let hold = try #require(Policy.hold(
            for: .held(reason),
            home: home.path,
            offered: Self.offeredInfo,
            size: { _ in 10_737_418_240 },
            modified: { _ in .distantPast }
        ))
        #expect(hold.image.path == Self.image(home))
        #expect(hold.sizeBytes == 10_737_418_240)
        #expect(hold.reason == reason)
        // The row reads the same as the offered one; only the badge and tooltip differ.
        #expect(hold.safetyInfo.level == .medium)
        #expect(hold.safetyInfo.headline == Self.offeredInfo.headline)
        #expect(hold.safetyInfo.explanation == Self.offeredInfo.explanation)
        #expect(hold.detail == Policy.detail(for: reason))
        #expect(!hold.caption.isEmpty)
        // Only a running Claude is told to quit: `.inUse` comes after Claude read as quit.
        #expect((hold.caption == "Quit Claude to clean") == (reason == .claudeRunning))
        #expect(hold.detail.contains("Quit Claude") == (reason == .claudeRunning))
    }

    @Test
    func anOfferedOrMissingDiskHasNoHeldRow() {
        #expect(Policy.hold(for: .offered, home: "/Users/someone", offered: Self.offeredInfo) == nil)
        #expect(Policy.hold(for: .notListed, home: "/Users/someone", offered: Self.offeredInfo) == nil)
    }

    /// Claude 18 adds a `warm` folder next to the bundle for its update deltas.
    @Test(arguments: [
        "Library/Application Support/Claude/vm_bundles/warm",
        "Library/Application Support/Claude/vm_bundles/warm/rootfs.img",
        "Library/Application Support/Claude/vm_bundles/warm/.rootfs.img.origin",
        "Library/Application Support/Claude/vm_bundles/claudevm.bundle/warm/rootfs.img",
    ])
    func claudesWarmFolderIsNeverAnEntry(relative: String) {
        #expect(Policy.entry(at: "/Users/someone/\(relative)", home: "/Users/someone") == nil, "\(relative)")
    }

    /// No alias or bundle id, so the row never joins the Safe "Claude AI App" row.
    @Test
    func theEntryClaimsNoClaudeName() {
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: "vm_bundles") == nil)
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: "rootfs.img") == nil)
        #expect(ExplanationDatabase.record(forKey: Policy.explanationKey)?.bundleIds?.isEmpty ?? true)
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: Policy.label)?.safetyLevel != .safe)
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: "claudevm.bundle") == nil)
    }
}

/// The held Cowork disk in the store (#545): listed while Claude is open, never
/// selected, never counted as recoverable, and gone after a scan that doesn't
/// hold it. Scans are fakes; nothing on disk is read.
@MainActor
@Suite("Claude Cowork VM disk held in Dev Tools (#545)")
struct CoworkVMImageHoldStoreTests {
    private static let hold = CoworkVMImageScanPolicy.Hold(
        image: URL(fileURLWithPath: "/Users/someone/Library/Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img"),
        sizeBytes: 10_737_418_240,
        lastModified: .distantPast,
        reason: .claudeRunning,
        safetyInfo: SafetyInfo(
            level: .medium,
            headline: "Claude Cowork VM Disk",
            explanation: "The disk of Claude's Cowork VM.",
            recoverySteps: "",
            reinstallCommand: nil
        )
    )

    @Test
    func aHeldDiskIsListedButNeverOffered() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        fake.developerEvents = [.coworkVMImageHeld(Self.hold)]
        let store = fake.makeStore()
        await store.scanDeveloper()
        #expect(await eventually { store.coworkVMImageHold == Self.hold })

        #expect(store.hasLiveDevToolsRows, "a scan that found only the held disk is not empty")
        #expect(store.devTools.isEmpty, "the held disk is not a dev tool a clean could take")
        #expect(store.scanSelection.devToolIDs.isEmpty)
        #expect(store.safeCleanupSummary.devToolBytes == 0)
        #expect(store.manualSafeCleanupCandidates().isEmpty)
    }

    @Test
    func theNextScanDropsTheHeldDisk() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        fake.developerEvents = [.coworkVMImageHeld(Self.hold)]
        let store = fake.makeStore()
        await store.scanDeveloper()
        #expect(await eventually { store.coworkVMImageHold != nil })

        // Claude quit: the next scan offers the disk, or lists nothing, and holds nothing.
        fake.developerEvents = []
        await store.scanDeveloper()
        #expect(await eventually { store.coworkVMImageHold == nil })
    }

    /// A hold under a throwaway folder, so an exclusion of it never touches a
    /// real Claude folder in the shared exclusion list.
    private static func hold(in folder: URL) -> CoworkVMImageScanPolicy.Hold {
        CoworkVMImageScanPolicy.Hold(
            image: folder.appendingPathComponent("claudevm.bundle/rootfs.img"),
            sizeBytes: hold.sizeBytes,
            lastModified: hold.lastModified,
            reason: hold.reason,
            safetyInfo: hold.safetyInfo
        )
    }

    private static func throwawayFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cowork-hold-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test
    func excludingTheFolderDropsTheHeldDisk() async throws {
        let folder = try Self.throwawayFolder()
        defer {
            _ = ExcludedPathsStore.remove(path: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        let hold = Self.hold(in: folder)
        fake.developerEvents = [.coworkVMImageHeld(hold)]
        let store = fake.makeStore()
        await store.scanDeveloper()
        #expect(await eventually { store.coworkVMImageHold == hold })

        store.excludeFoldersFromScans([folder])
        #expect(store.coworkVMImageHold == nil)
    }

    @Test(arguments: ["claudevm.bundle", "claudevm.bundle/.rootfs.img.origin"])
    func aHeldDiskAlreadyExcludedIsNotShown(excluded: String) async throws {
        let folder = try Self.throwawayFolder()
        let excludedURL = folder.appendingPathComponent(excluded)
        // Written straight to the list, as if Settings added it after the scan
        // read the exclusions and before its event arrived.
        _ = ExcludedPathsStore.write(path: excludedURL, displayName: "Excluded")
        defer {
            _ = ExcludedPathsStore.remove(path: excludedURL)
            try? FileManager.default.removeItem(at: folder)
        }
        let fake = FakeScans()
        defer { fake.cleanUp() }
        fake.hasAccess = true
        fake.developerEvents = [.coworkVMImageHeld(Self.hold(in: folder))]
        let store = fake.makeStore()
        await store.scanDeveloper()
        #expect(store.coworkVMImageHold == nil)
        #expect(!store.hasLiveDevToolsRows)
    }
}
