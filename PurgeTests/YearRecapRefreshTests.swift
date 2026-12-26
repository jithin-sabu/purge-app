import Combine
import Foundation
import Testing
@testable import Purge

/// The recaps are only read again when something they are read from changed.
/// Each test changes one thing and holds the kept recaps against those of a
/// store that never read before, which is what every refresh used to give.
@MainActor
@Suite("Year recap refresh")
struct YearRecapRefreshTests {
    private let throwaway = ThrowawayDefaults()
    private let folder = TemporaryLedgerFolder()

    private static let gigabyte: Int64 = 1_000_000_000

    private static func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeLedger(zone: String = "UTC") -> CleanupLedgerStore {
        CleanupLedgerStore(
            directory: folder.url, homePath: "/Users/me", calendar: Self.calendar(zone), resolveBundleID: { _ in nil }
        )
    }

    private func makeStore(
        _ ledger: CleanupLedgerStore,
        lifetime: @escaping () -> Int64 = { 0 },
        surroundings: @escaping () -> [String] = { ["UTC", "en"] }
    ) -> YearRecapStore {
        YearRecapStore(
            ledger: ledger, lifetimeBytes: lifetime, surroundings: surroundings,
            defaults: throwaway.defaults, isEnabled: true
        )
    }

    /// What a store that has nothing kept makes of the files as they are now.
    private func freshRecaps(lifetime: Int64 = 0, zone: String = "UTC") async -> [Int: YearRecap] {
        let store = makeStore(makeLedger(zone: zone), lifetime: { lifetime })
        await store.refresh()
        return store.recaps
    }

    private static func item(_ label: String, _ bytes: Int64, path: String? = nil, trashed: Bool = true) -> DeletedItem {
        DeletedItem(
            path: path ?? "/Users/me/Library/Caches/\(label)", sizeBytes: bytes, displayName: label, movedToTrash: trashed
        )
    }

    /// Records a clean the way a real one is.
    private static func clean(
        _ ledger: CleanupLedgerStore, on date: Date, source: CleanupSource = .clean, _ items: [DeletedItem]
    ) {
        ledger.record(
            DeletionReport(
                bytesMovedToTrash: items.filter(\.movedToTrash).reduce(0) { $0 + $1.sizeBytes },
                bytesRemovedDirectly: items.filter { !$0.movedToTrash }.reduce(0) { $0 + $1.sizeBytes },
                deletedItems: items,
                failedItems: [],
                skippedItems: [],
                capacityBefore: nil,
                capacityAfter: nil,
                timestamp: date
            ),
            id: UUID(), trigger: .manual, source: source
        )
    }

    /// Twelve cleans, enough for a recap.
    private static func fill(_ ledger: CleanupLedgerStore, year: Int = 2026) {
        for month in 1...12 {
            clean(ledger, on: date(year, month, 3), [
                item("Google Chrome", gigabyte),
                item("Xcode", 2 * gigabyte, path: "/Users/me/Library/Developer/Xcode/DerivedData"),
                item("Vendor \(month)", 300_000_000),
            ])
        }
    }

    // MARK: - Nothing new

    @Test
    func comingBackToPurgeReadsNothingAgain() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        for _ in 0..<10 { await store.refresh() }
        #expect(ledger.recapReadCount == 1)
        #expect(store.recaps.keys.sorted() == [2026])
        #expect(await store.recaps == freshRecaps())
    }

    /// The sidebar and the Overview both ask at launch.
    @Test
    func twoRefreshesAtOnceReadOnce() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        async let sidebar: Void = store.refresh()
        async let overview: Void = store.refresh()
        _ = await (sidebar, overview)
        #expect(ledger.recapReadCount == 1)
        #expect(store.recaps.keys.sorted() == [2026])
    }

    /// The ledger is a permanent record. Reading it for a recap leaves every
    /// file as it was, down to the changed date, and makes none.
    @Test
    func refreshingNeverWritesToTheLedger() async throws {
        let ledger = makeLedger()
        Self.fill(ledger)
        ledger.clear(keepingTotal: 40 * Self.gigabyte, firstSeenAt: nil)
        Self.fill(ledger)
        // A torn last line, which a clean repairs and a read must leave alone.
        let handle = try FileHandle(forWritingTo: ledger.fileURL(forYear: 2026))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"torn".utf8))
        try handle.close()

        let before = try folder.everyFile()
        #expect(before.map(\.name) == ["2026.jsonl", "baseline.json"])
        let store = makeStore(ledger)
        for _ in 0..<3 { await store.refresh() }
        store.forget()
        await store.refresh()
        #expect(store.recaps[2026]?.cleanCount == 12)
        #expect(try folder.everyFile() == before)
    }

    // MARK: - Something new

    @Test
    func aCleanIsSeenAtOnce() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        await store.refresh()

        // A kind of thing the year had none of, and the biggest in it.
        Self.clean(ledger, on: Self.date(2026, 12, 4), [Self.item("Spotify", 9 * Self.gigabyte)])
        await store.refresh()
        #expect(store.recaps[2026]?.biggestItem?.name == "Spotify")
        #expect(store.recaps[2026]?.cleanCount == 13)

        // Apps removed, and something removed for good rather than trashed.
        Self.clean(ledger, on: Self.date(2026, 12, 5), source: .uninstall, ["Loom", "Teams", "Slack"].map {
            Self.item($0, Self.gigabyte, path: "/Applications/\($0).app")
        })
        Self.clean(ledger, on: Self.date(2026, 12, 6), [
            Self.item("iOS 26.5 Runtime", 20 * Self.gigabyte, path: "/Library/Developer/CoreSimulator/Volumes/iOS", trashed: false),
        ])
        await store.refresh()
        #expect(store.recaps[2026]?.uninstalledApps?.names == ["Loom", "Teams", "Slack"])
        #expect(store.recaps[2026]?.biggestItem?.name == "iOS 26.5 Runtime")
        #expect(await store.recaps == freshRecaps())
        #expect(ledger.recapReadCount == 3)
    }

    @Test
    func aCleanDuringAReadIsSeenByTheNext() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        let reading = Task { await store.refresh() }
        await Task.yield()
        Self.clean(ledger, on: Self.date(2026, 12, 4), [Self.item("Spotify", 9 * Self.gigabyte)])
        // The read under way does not hold the clean's line back.
        #expect(ledger.sessions(inYear: 2026).count == 13)
        await reading.value
        await store.refresh()
        #expect(store.recaps[2026]?.cleanCount == 13)
        #expect(await store.recaps == freshRecaps())
    }

    @Test
    func theFirstCleanEverAndANewYearAreSeen() async {
        let ledger = makeLedger()
        let store = makeStore(ledger, lifetime: { 100 * Self.gigabyte })
        // There is no ledger folder yet.
        await store.refresh()
        #expect(store.recaps.isEmpty)

        Self.fill(ledger)
        await store.refresh()
        #expect(store.recaps.keys.sorted() == [2026])
        #expect(store.recaps[2026]?.headlineBytes == 100 * Self.gigabyte)

        // What 2027 moved comes off the figure 2026 leads with.
        Self.fill(ledger, year: 2027)
        await store.refresh()
        #expect(store.recaps.keys.sorted() == [2026, 2027])
        #expect(store.recaps[2026]?.headlineBytes == 100 * Self.gigabyte - 39_600_000_000)
        #expect(await store.recaps == freshRecaps(lifetime: 100 * Self.gigabyte))
    }

    @Test
    func theLifetimeCounterIsAskedEveryTime() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        var lifetime = 50 * Self.gigabyte
        let store = makeStore(ledger, lifetime: { lifetime })
        await store.refresh()
        #expect(store.recaps[2026]?.headlineBytes == 50 * Self.gigabyte)
        lifetime = 70 * Self.gigabyte
        await store.refresh()
        #expect(store.recaps[2026]?.headlineBytes == 70 * Self.gigabyte)
        // The files did not change, so they were not read for it.
        #expect(ledger.recapReadCount == 1)
    }

    /// The counter and the ledger both move with a clean. One that lands during a
    /// read is in the counter by the end of it and not in what was read, and must
    /// not be counted as the first year's.
    @Test
    func aLaterYearsCleanDuringAReadLeavesTheFirstYearAlone() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        Self.fill(ledger, year: 2027)
        var lifetime = 100 * Self.gigabyte
        let store = makeStore(ledger, lifetime: { lifetime })
        var published: [Int64] = []
        let watching = store.$recaps.sink { if let year = $0[2026] { published.append(year.headlineBytes) } }
        defer { watching.cancel() }

        let reading = Task { await store.refresh() }
        while ledger.recapReadCount == 0 { await Task.yield() }
        Self.clean(ledger, on: Self.date(2027, 12, 4), [Self.item("Spotify", 9 * Self.gigabyte)])
        lifetime += 9 * Self.gigabyte
        await reading.value

        // On a busy Mac the read can be over before the clean lands.
        await store.refresh()
        #expect(Set(published) == [100 * Self.gigabyte - 39_600_000_000])
        #expect(await store.recaps == freshRecaps(lifetime: lifetime))
    }

    @Test
    func anotherLanguageOrTimeZoneReadsAgain() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        var surroundings = ["UTC", "en"]
        let store = makeStore(ledger, surroundings: { surroundings })
        await store.refresh()
        surroundings = ["Asia/Kolkata", "en"]
        await store.refresh()
        #expect(ledger.recapReadCount == 2)
        surroundings = ["Asia/Kolkata", "ru"]
        await store.refresh()
        #expect(ledger.recapReadCount == 3)
        await store.refresh()
        #expect(ledger.recapReadCount == 3)
    }

    /// A clean late on New Year's Eve belongs to the next year further east.
    @Test
    func eachTimeZoneCountsItsOwnYear() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        Self.clean(ledger, on: Self.date(2026, 12, 31, hour: 23), [Self.item("Spotify", 9 * Self.gigabyte)])
        for (zone, cleans) in [("UTC", 13), ("Asia/Kolkata", 12)] {
            let store = makeStore(makeLedger(zone: zone))
            await store.refresh()
            await store.refresh()
            #expect(store.recaps[2026]?.cleanCount == cleans, "\(zone)")
        }
    }

    // MARK: - Files changed behind Purge's back

    /// The size, the inode and the changed date each catch what the modified
    /// date alone would miss.
    @Test
    func aFileWithItsOldDateIsStillSeen() async throws {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        await store.refresh()
        let file = ledger.fileURL(forYear: 2026)
        let written = try folder.modified(file)

        // A clean in the same instant as the last one.
        Self.clean(ledger, on: Self.date(2026, 12, 4), [Self.item("Spotify", 9 * Self.gigabyte)])
        try folder.setModified(written, of: file)
        await store.refresh()
        #expect(store.recaps[2026]?.biggestItem?.name == "Spotify")

        // Another file of the same length put in its place.
        let content = try String(contentsOf: file, encoding: .utf8)
        try content.replacingOccurrences(of: "Spotify", with: "Discord").write(to: file, atomically: true, encoding: .utf8)
        try folder.setModified(written, of: file)
        await store.refresh()
        #expect(store.recaps[2026]?.biggestItem?.name == "Discord")

        // The same file written over, byte for byte as long.
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(content.replacingOccurrences(of: "Spotify", with: "Firefox").utf8))
        try handle.close()
        try folder.setModified(written, of: file)
        await store.refresh()
        #expect(store.recaps[2026]?.biggestItem?.name == "Firefox")
        #expect(await store.recaps == freshRecaps())
    }

    @Test
    func aLedgerReachedThroughALinkIsFollowed() async throws {
        let ledger = makeLedger()
        Self.fill(ledger)
        let file = ledger.fileURL(forYear: 2026)
        let elsewhere = folder.url.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        let store = makeStore(ledger)
        await store.refresh()
        #expect(store.recaps[2026]?.cleanCount == 12)
        Self.clean(ledger, on: Self.date(2026, 12, 4), [Self.item("Spotify", 9 * Self.gigabyte)])
        await store.refresh()
        #expect(store.recaps[2026]?.cleanCount == 13)
    }

    @Test
    func aRemovedFileTakesItsRecapWithIt() async throws {
        let ledger = makeLedger()
        Self.fill(ledger)
        Self.fill(ledger, year: 2027)
        let store = makeStore(ledger)
        await store.refresh()
        #expect(store.recaps.keys.sorted() == [2026, 2027])
        try FileManager.default.removeItem(at: ledger.fileURL(forYear: 2027))
        await store.refresh()
        #expect(store.recaps.keys.sorted() == [2026])
        try FileManager.default.removeItem(at: folder.url)
        await store.refresh()
        #expect(store.recaps.isEmpty)
    }

    /// A file that could not be read is not taken for an empty one the next time.
    @Test
    func aReadThatFailedIsNeverKept() async throws {
        let ledger = makeLedger()
        Self.fill(ledger)
        let file = ledger.fileURL(forYear: 2026)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let store = makeStore(ledger)
        await store.refresh()
        await store.refresh()
        #expect(store.recaps.isEmpty)
        #expect(ledger.recapReadCount == 2)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        await store.refresh()
        #expect(store.recaps[2026]?.cleanCount == 12)
    }

    /// `forget()` runs when history is cleared. Nothing kept brings the old
    /// recaps back, whatever is on disk.
    @Test
    func nothingIsKeptOnceTheRecapsAreForgotten() async {
        let ledger = makeLedger()
        Self.fill(ledger)
        let store = makeStore(ledger)
        await store.refresh()
        store.forget()
        await store.refresh()
        #expect(ledger.recapReadCount == 2)
        #expect(store.recaps.keys.sorted() == [2026])

        ledger.clear(keepingTotal: 40 * Self.gigabyte, firstSeenAt: nil)
        store.forget()
        await store.refresh()
        #expect(store.recaps.isEmpty)
        // The next year starts from the total the clear left behind.
        Self.fill(ledger)
        await store.refresh()
        #expect(await store.recaps == freshRecaps())
    }

    // MARK: - Working a year out

    /// A year of the same caches works each name out once, not once per clean.
    @Test
    func eachNameIsWorkedOutOnceHoweverManyCleans() {
        let items = (0..<40).map {
            CleanupLedgerItem(path: "~/Library/Caches/com.vendor.app\($0)", bytes: 50_000_000, label: "Vendor \($0)", movedToTrash: true)
        }
        func workedOut(cleans: Int) -> Int {
            let names = YearRecapNames()
            let sessions = (0..<cleans).map { Self.session(Self.date(2026, 1 + $0 % 12, 1 + $0 % 28), .clean, items) }
            let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.calendar(), names: names)
            #expect(recap.cleanCount == cleans)
            return names.workedOut
        }
        // A name and a row for each of the 40.
        #expect(workedOut(cleans: 1) == 80)
        #expect(workedOut(cleans: 60) == 80)
    }

    /// What is remembered is what asking each time would have said, for every
    /// mix of name, path and source, in the order they came.
    @Test(arguments: 0..<6)
    func aRememberedNameIsTheOneItWouldGetAgain(seed: Int) async throws {
        var random = SeededGenerator(state: UInt64(seed))
        let sessions = Self.generatedYear(&random)
        let names = YearRecapNames()
        for session in sessions {
            for item in session.items {
                let label = YearRecapGrouping.nameToday(item.label)
                #expect(names.nameToday(item.label) == label)
                for retry in [false, true] {
                    #expect(names.row(for: item, mayBeTheUsersFile: retry) == YearRecapGrouping.row(
                        label: label, recorded: item.label, path: item.path, mayBeTheUsersFile: retry
                    ), "\(item.label) at \(item.path)")
                }
            }
        }
        // Names left over from another year change nothing in this one.
        #expect(YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.calendar(), names: names)
            == YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.calendar()))
    }

    private static func session(_ date: Date, _ source: CleanupSource, _ items: [CleanupLedgerItem]) -> CleanupLedgerSession {
        CleanupLedgerSession(
            id: UUID(), date: date, trigger: .manual, source: source,
            bytesMovedToTrash: items.filter(\.movedToTrash).reduce(0) { $0 + $1.bytes },
            bytesRemovedDirectly: items.filter { !$0.movedToTrash }.reduce(0) { $0 + $1.bytes },
            bytesReclaimedOnVolume: nil, skippedForSafetyCount: 0, failedCount: 0,
            importedFromHistory: false, items: items
        )
    }

    private static func generatedYear(_ random: inout SeededGenerator) -> [CleanupLedgerSession] {
        let labels = [
            "Google Chrome", "Telegram", "Telegram Media Cache", "Arc / Dia Browser", "ShipIt", "node_modules",
            "应用日志", "Xcode 构建文件", "Xcode Build Files in Acme", "Finished Worktree acme", "已完成的工作树 acme",
            "Git's entry for acme", "holiday.mov", "Docker",
        ]
        let folders = ["~/Library/Caches/", "~/Library/Containers/", "~/Movies/", "~/Code/acme/", "~/.cache/", "/Library/Developer/"]
        return (0..<40).map { index in
            let items = (0..<12).map { _ -> CleanupLedgerItem in
                let label = labels.randomElement(using: &random)!
                // The same name turns up at its own path and at others'.
                let last = Bool.random(using: &random) ? label : labels.randomElement(using: &random)!
                return CleanupLedgerItem(
                    path: folders.randomElement(using: &random)! + last, bytes: .random(in: 1...5_000_000_000, using: &random),
                    label: label, movedToTrash: Int.random(in: 0..<6, using: &random) > 0
                )
            }
            return session(date(2026, 1 + index % 12, 1 + index % 28), CleanupSource.allCases.randomElement(using: &random)!, items)
        }
    }
}

/// The same numbers every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// A ledger folder of the test's own, not made until the first clean, and
/// deleted when the test ends.
private final class TemporaryLedgerFolder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("YearRecapRefreshTests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    struct File: Equatable {
        let name: String
        let content: Data
        let inode: UInt64
        let changedSeconds: Int
        let changedNanoseconds: Int
    }

    func everyFile() throws -> [File] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted().map { name in
            let file = url.appendingPathComponent(name)
            let content = try Data(contentsOf: file)
            var info = stat()
            guard stat(file.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            return File(
                name: name, content: content, inode: info.st_ino,
                changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec
            )
        }
    }

    /// The modified date to the nanosecond, which `Date` would round.
    func modified(_ file: URL) throws -> timespec {
        var info = stat()
        guard stat(file.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return info.st_mtimespec
    }

    func setModified(_ time: timespec, of file: URL) throws {
        let times = [time, time]
        guard utimensat(AT_FDCWD, file.path, times, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
