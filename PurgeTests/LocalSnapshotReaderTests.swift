import Foundation
import Testing
@testable import Purge

@Suite("Only Time Machine snapshots are counted")
struct LocalSnapshotReaderTests {
    /// `diskutil apfs listSnapshots -plist /System/Volumes/Data` on macOS 27.0 after
    /// `tmutil localsnapshot`, twice.
    private let twoOnTheDataVolume = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>Snapshots</key>
        	<array>
        		<dict>
        			<key>LimitingContainerShrink</key>
        			<true/>
        			<key>Purgeable</key>
        			<true/>
        			<key>RevertTo</key>
        			<false/>
        			<key>RootTo</key>
        			<false/>
        			<key>SnapshotName</key>
        			<string>com.apple.TimeMachine.2026-12-02-150353.local</string>
        			<key>SnapshotUUID</key>
        			<string>AC422A9D-14DA-4F58-88E6-7B6AF2AB16E0</string>
        			<key>SnapshotXID</key>
        			<integer>15380263</integer>
        		</dict>
        		<dict>
        			<key>LimitingContainerShrink</key>
        			<false/>
        			<key>Purgeable</key>
        			<true/>
        			<key>RevertTo</key>
        			<false/>
        			<key>RootTo</key>
        			<false/>
        			<key>SnapshotName</key>
        			<string>com.apple.TimeMachine.2026-12-02-150405.local</string>
        			<key>SnapshotUUID</key>
        			<string>187783DC-32B6-4A82-953E-608D081815D3</string>
        			<key>SnapshotXID</key>
        			<integer>15380286</integer>
        		</dict>
        	</array>
        </dict>
        </plist>
        """.utf8)

    /// The same command on a volume with no snapshots.
    private let none = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>Snapshots</key>
        	<array/>
        </dict>
        </plist>
        """.utf8)

    private func parse(_ entries: [SnapshotFixtures.Entry], mounted: [String] = []) -> LocalSnapshots? {
        LocalSnapshotReader.parse(plist: SnapshotFixtures.plist(entries), mountSources: mounted, timeZone: .gmt)
    }

    private func entry(_ ending: String, order: Int) -> SnapshotFixtures.Entry {
        SnapshotFixtures.entry(ending, order: order)
    }

    @Test func readsWhatDiskutilReports() throws {
        let snapshots = try #require(LocalSnapshotReader.parse(plist: twoOnTheDataVolume, mountSources: [], timeZone: .gmt))
        #expect(snapshots.all.map(\.name) == [
            "com.apple.TimeMachine.2026-12-02-150353.local",
            "com.apple.TimeMachine.2026-12-02-150405.local"
        ])
        #expect(snapshots.all.map(\.uuid) == [
            "AC422A9D-14DA-4F58-88E6-7B6AF2AB16E0",
            "187783DC-32B6-4A82-953E-608D081815D3"
        ])
        #expect(snapshots.all.map(\.xid) == [15_380_263, 15_380_286])
        #expect(snapshots.all.allSatisfy { $0.isPurgeable && !$0.isMounted })
        #expect(snapshots.oldest == date(2026, 12, 2, 15, 3, 53))
        #expect(snapshots.newest == date(2026, 12, 2, 15, 4, 5))
    }

    @Test func noSnapshotsIsAReadingOfNone() throws {
        let snapshots = try #require(LocalSnapshotReader.parse(plist: none, mountSources: []))
        #expect(snapshots.count == 0)
        #expect(snapshots.oldest == nil)
    }

    /// What `diskutil` prints for a volume that isn't APFS, with exit status 0. It is
    /// not a reading of no snapshots.
    @Test func outputThatIsNotTheListIsNoReading() {
        #expect(LocalSnapshotReader.parse(plist: Data("disk6s1 is not an APFS Volume\n".utf8), mountSources: []) == nil)
        #expect(LocalSnapshotReader.parse(plist: Data(), mountSources: []) == nil)
        let otherPlist = try! PropertyListSerialization.data(fromPropertyList: ["Volumes": [String]()], format: .xml, options: 0)
        #expect(LocalSnapshotReader.parse(plist: otherPlist, mountSources: []) == nil)
    }

    /// The snapshots macOS makes for updates, and ones other backup tools make, sit in
    /// the same list. `diskutil` would delete them if asked, so they are never read in.
    @Test func otherSnapshotsAreNotCounted() throws {
        let snapshots = try #require(parse([
            SnapshotFixtures.Entry(name: "com.apple.os.update-5203530F8BB20B9DABC5CE76A0FFE87CCC885EE69B8A5488C24B458A7555E3AB", uuid: SnapshotFixtures.uuid(1), xid: 1, purgeable: false),
            SnapshotFixtures.Entry(name: "com.apple.os.update-MSUPrepareUpdate", uuid: SnapshotFixtures.uuid(2), xid: 2, purgeable: false),
            SnapshotFixtures.Entry(name: "com.bombich.ccc.1A2B3C4D.2026-12-02-150353", uuid: SnapshotFixtures.uuid(3), xid: 3),
            SnapshotFixtures.Entry(name: "com.apple.TimeMachine", uuid: SnapshotFixtures.uuid(4), xid: 4),
            SnapshotFixtures.Entry(name: "x.com.apple.TimeMachine.2026-12-02-150353.local", uuid: SnapshotFixtures.uuid(5), xid: 5),
            entry("2026-12-02-150405.local", order: 6)
        ]))
        #expect(snapshots.all.map(\.name) == ["com.apple.TimeMachine.2026-12-02-150405.local"])
    }

    /// The snapshot kept from a backup ends in `.backup`; a stuck 140 GB one was
    /// reported with that name.
    @Test func backupSnapshotsCountToo() throws {
        let snapshots = try #require(parse([
            entry("2025-11-11-041945.backup", order: 1),
            entry("2025-11-12-100000.local", order: 2),
            entry("2025-11-12-110000", order: 3)
        ]))
        #expect(snapshots.count == 3)
        #expect(snapshots.all.map(\.isFromBackup) == [true, false, false])
    }

    @Test func unreadableNamesAreSkipped() throws {
        let snapshots = try #require(parse([
            entry("not-a-date.local", order: 1),
            entry("2026-10-06-112116.local", order: 2),
            entry("", order: 3),
            entry("2026-10-06-112116.local.extra", order: 4),
            entry("2026-10-06-112116.inprogress", order: 5),
            entry("2026-10-06-112116.", order: 6),
            entry("+026-10-06-112116.local", order: 7),
            entry("2026-10-06-112116/.local", order: 8)
        ]))
        #expect(snapshots.all.map(\.uuid) == [SnapshotFixtures.uuid(2)])
    }

    @Test func impossibleDatesAreSkipped() throws {
        let snapshots = try #require(parse([
            entry("2026-02-30-120000.local", order: 1),
            entry("2026-13-01-120000.local", order: 2),
            entry("2026-10-06-250000.local", order: 3),
            entry("2026-10-06-1200.local", order: 4)
        ]))
        #expect(snapshots.count == 0)
    }

    /// Without APFS's identifier there is nothing exact to delete by.
    @Test func anEntryWithoutAUsableIdentifierIsSkipped() throws {
        let snapshots = try #require(parse([
            SnapshotFixtures.Entry(name: SnapshotFixtures.prefix + "2026-10-06-100000.local", uuid: "", xid: 1),
            SnapshotFixtures.Entry(name: SnapshotFixtures.prefix + "2026-10-06-110000.local", uuid: "/System/Volumes/Data", xid: 2),
            SnapshotFixtures.Entry(name: SnapshotFixtures.prefix + "2026-10-06-120000.local", uuid: "-name", xid: 3),
            entry("2026-10-06-130000.local", order: 4)
        ]))
        #expect(snapshots.all.map(\.uuid) == [SnapshotFixtures.uuid(4)])
    }

    /// A snapshot macOS doesn't call purgeable, or says nothing about, is read as one
    /// to keep.
    @Test func aMissingPurgeableFlagIsReadAsNotPurgeable() throws {
        let snapshots = try #require(parse([
            SnapshotFixtures.entry("2026-10-06-100000.local", order: 1, purgeable: nil),
            SnapshotFixtures.entry("2026-10-06-110000.local", order: 2, purgeable: false),
            SnapshotFixtures.entry("2026-10-06-120000.local", order: 3, purgeable: true)
        ]))
        #expect(snapshots.all.map(\.isPurgeable) == [false, false, true])
    }

    /// The order is the order APFS made them in. A clock that went back, by hand or
    /// by flying west, gives a later snapshot an earlier name.
    @Test func theOrderIsTheOrderTakenNotTheNames() throws {
        let snapshots = try #require(parse([
            entry("2026-10-06-090000.local", order: 3),
            entry("2026-10-06-200000.local", order: 1),
            entry("2026-10-06-210000.local", order: 2)
        ]))
        #expect(snapshots.all.map(\.xid) == [15_380_001, 15_380_002, 15_380_003])
        #expect(snapshots.all.last?.name == SnapshotFixtures.prefix + "2026-10-06-090000.local")
    }

    /// The date is read in the time zone passed in, not one fixed when the app started.
    @Test func stampsAreReadInTheGivenTimeZone() {
        let utc = LocalSnapshotReader.date(fromStamp: "2026-10-06-120000", timeZone: TimeZone(identifier: "UTC")!)
        let kolkata = LocalSnapshotReader.date(fromStamp: "2026-10-06-120000", timeZone: TimeZone(identifier: "Asia/Kolkata")!)
        #expect(utc!.timeIntervalSince(kolkata!) == 5.5 * 3600)
    }

    @Test func aMountedSnapshotIsMarked() throws {
        let name = SnapshotFixtures.prefix + "2026-10-06-112116.local"
        let snapshots = try #require(parse(
            [entry("2026-10-06-112116.local", order: 1), entry("2026-10-06-122116.local", order: 2)],
            mounted: ["/dev/disk3s1s1", "devfs", "\(name)@/dev/disk3s5", "/dev/disk3s5"]
        ))
        #expect(snapshots.all.map(\.isMounted) == [true, false])
    }

    /// Only the whole name before the `@` counts: a longer name that starts the same
    /// is another snapshot.
    @Test func aMountOfALongerNameIsNotThisSnapshot() {
        let name = SnapshotFixtures.prefix + "2026-10-06-112116"
        #expect(LocalSnapshotReader.isMounted(name: name, mountSources: ["\(name)@/dev/disk3s5"]))
        #expect(!LocalSnapshotReader.isMounted(name: name, mountSources: ["\(name).local@/dev/disk3s5"]))
        #expect(!LocalSnapshotReader.isMounted(name: name, mountSources: [name, "/dev/disk3s5", ""]))
    }

    @Test func theMountTableOfThisMacCanBeRead() throws {
        let sources = try #require(LocalSnapshotReader.mountSources())
        #expect(sources.contains { $0.hasPrefix("/dev/disk") })
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))!
    }
}

@Suite("Remove never takes what Time Machine may still need")
struct LocalSnapshotRemovableTests {
    private func list(_ endings: [String], mounted: Set<String> = []) -> LocalSnapshots {
        SnapshotFixtures.reading(endings: endings, mounted: mounted)
    }

    private func endings(_ snapshots: [LocalSnapshot]) -> [String] {
        snapshots.map { String($0.name.dropFirst(SnapshotFixtures.prefix.count)) }
    }

    @Test func theNewestIsKept() {
        let snapshots = list(["2026-10-05-090000.local", "2026-10-06-080000.local", "2026-10-06-110000.local"])
        #expect(endings(snapshots.removable) == ["2026-10-05-090000.local", "2026-10-06-080000.local"])
        #expect(endings(snapshots.kept) == ["2026-10-06-110000.local"])
    }

    /// An old newest snapshot is also what a Mac that was asleep or off looks like, so
    /// age never makes it removable.
    @Test func anOldNewestIsStillKept() {
        let snapshots = list(["2026-08-01-090000.local", "2026-09-01-090000.local"])
        #expect(endings(snapshots.removable) == ["2026-08-01-090000.local"])
        #expect(snapshots.hasOneOlderThanADay(now: day(2026, 10, 6)))
    }

    /// With nothing left for Remove, an old snapshot Purge keeps is what Disk Utility
    /// is offered for: an old newest one, or one kept for a backup disk not seen since.
    @Test func anOldKeptSnapshotIsNoticed() {
        let oldBackup = list(["2026-09-01-090000.backup", "2026-10-06-110000.local"])
        #expect(oldBackup.removable.isEmpty)
        #expect(oldBackup.hasOneOlderThanADay(now: day(2026, 10, 6)))

        let allFresh = list(["2026-10-06-090000.backup", "2026-10-06-110000.local"])
        #expect(!allFresh.hasOneOlderThanADay(now: day(2026, 10, 6)))
        #expect(!LocalSnapshots(all: []).hasOneOlderThanADay(now: day(2026, 10, 6)))
    }

    /// Noon that day, in the time zone the fixtures read names in.
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test func aSingleSnapshotIsNeverRemovable() {
        #expect(list(["2026-08-01-090000.backup"]).removable.isEmpty)
        #expect(list(["2026-08-01-090000.local"]).removable.isEmpty)
    }

    /// Time Machine keeps one snapshot for each backup disk until the next backup to
    /// that disk, and may compare against it. A Mac that backs up at home and at the
    /// office has two, and the office one can be weeks old.
    @Test func everySnapshotKeptFromABackupIsKept() {
        let snapshots = list([
            "2026-10-01-090000.backup", "2026-10-03-090000.backup",
            "2026-10-05-090000.local", "2026-10-06-110000.local"
        ])
        #expect(endings(snapshots.removable) == ["2026-10-05-090000.local"])
    }

    /// The newest is the last one taken. After the clock went back its name is not
    /// the latest, and it is still the one kept.
    @Test func theNewestIsTheLastTakenWhateverItsName() {
        let snapshots = list(["2026-10-06-200000.local", "2026-10-06-210000.local", "2026-10-06-090000.local"])
        #expect(endings(snapshots.kept) == ["2026-10-06-090000.local"])
        #expect(endings(snapshots.removable) == ["2026-10-06-200000.local", "2026-10-06-210000.local"])
    }

    /// macOS deletes purgeable snapshots by itself when it needs room. One it doesn't
    /// mark that way is not Purge's to remove either.
    @Test func aSnapshotMacOSDoesNotCallPurgeableIsKept() {
        let snapshots = SnapshotFixtures.reading([
            SnapshotFixtures.entry("2026-10-05-090000.local", order: 1, purgeable: false),
            SnapshotFixtures.entry("2026-10-05-100000.local", order: 2, purgeable: nil),
            SnapshotFixtures.entry("2026-10-05-110000.local", order: 3),
            SnapshotFixtures.entry("2026-10-06-110000.local", order: 4)
        ])
        #expect(endings(snapshots.removable) == ["2026-10-05-110000.local"])
    }

    /// A mounted snapshot is being read right now: by a backup, a restore in Time
    /// Machine, or another backup tool.
    @Test func aMountedSnapshotIsKept() {
        let snapshots = list(
            ["2026-10-05-090000.local", "2026-10-06-080000.local", "2026-10-06-110000.local"],
            mounted: [SnapshotFixtures.prefix + "2026-10-05-090000.local"]
        )
        #expect(endings(snapshots.removable) == ["2026-10-06-080000.local"])
    }

    /// Each snapshot is deleted by its own identifier, so one sharing the newest's
    /// date is judged by itself.
    @Test func aSnapshotSharingTheNewestDateIsJudgedByItself() {
        let snapshots = list(["2026-10-05-090000.local", "2026-10-06-110000", "2026-10-06-110000.local"])
        #expect(endings(snapshots.removable) == ["2026-10-05-090000.local", "2026-10-06-110000"])
    }

    @Test func noSnapshotsNothingToRemove() {
        #expect(LocalSnapshots(all: []).removable.isEmpty)
        #expect(LocalSnapshots(all: []).kept.isEmpty)
    }

    @Test func keptAndRemovableSplitTheList() {
        let snapshots = list(
            ["2026-10-01-090000.backup", "2026-10-05-090000.local", "2026-10-06-080000.local", "2026-10-06-110000.local"],
            mounted: [SnapshotFixtures.prefix + "2026-10-05-090000.local"]
        )
        #expect(Set(snapshots.kept.map(\.uuid)).isDisjoint(with: snapshots.removable.map(\.uuid)))
        #expect(snapshots.kept.count + snapshots.removable.count == snapshots.count)
    }
}

@Suite("Remove deletes only what a fresh reading still allows")
struct LocalSnapshotTargetTests {
    private let endings = ["2026-10-01-090000.backup", "2026-10-05-090000.local", "2026-10-06-080000.local", "2026-10-06-110000.local"]

    @Test func plannedSnapshotsStillRemovableAreTargets() {
        let reading = SnapshotFixtures.reading(endings: endings)
        #expect(reading.targets(of: reading.removable) == reading.removable)
        #expect(reading.targets(of: reading.all).map(\.uuid) == reading.removable.map(\.uuid))
    }

    @Test func nothingPlannedNothingTargeted() {
        #expect(SnapshotFixtures.reading(endings: endings).targets(of: []).isEmpty)
    }

    @Test func aPlannedSnapshotThatHasGoneIsNotATarget() {
        let before = SnapshotFixtures.reading(endings: endings)
        let after = LocalSnapshots(all: before.all.filter { $0.uuid != SnapshotFixtures.uuid(2) })
        #expect(after.targets(of: before.removable).map(\.uuid) == [SnapshotFixtures.uuid(3)])
    }

    /// The identifier and the name are both checked. An identifier that now carries
    /// another name is not the snapshot the confirmation showed.
    @Test func anIdentifierUnderAnotherNameIsNotATarget() {
        let before = SnapshotFixtures.reading(endings: endings)
        var changed = endings
        changed[1] = "2026-10-05-093000.local"
        let after = SnapshotFixtures.reading(endings: changed)
        #expect(after.targets(of: before.removable).map(\.uuid) == [SnapshotFixtures.uuid(3)])
    }

    /// What the fresh reading says about a snapshot wins over what the confirmation
    /// was built from.
    @Test func theFreshReadingDecides() {
        let before = SnapshotFixtures.reading(endings: endings)
        let mountedNow = SnapshotFixtures.reading(endings: endings, mounted: [SnapshotFixtures.prefix + endings[1]])
        let targets = mountedNow.targets(of: before.removable)
        #expect(targets.map(\.uuid) == [SnapshotFixtures.uuid(3)])

        let notPurgeableNow = SnapshotFixtures.reading([
            SnapshotFixtures.entry(endings[0], order: 1),
            SnapshotFixtures.entry(endings[1], order: 2),
            SnapshotFixtures.entry(endings[2], order: 3, purgeable: false),
            SnapshotFixtures.entry(endings[3], order: 4)
        ])
        #expect(notPurgeableNow.targets(of: before.removable).map(\.uuid) == [SnapshotFixtures.uuid(2)])
    }
}

@Suite("Only an exact Time Machine snapshot reaches diskutil")
struct LocalSnapshotDeleteGateTests {
    private func snapshot(name: String, uuid: String) -> LocalSnapshot {
        LocalSnapshot(name: name, uuid: uuid, xid: 1, date: Date(timeIntervalSince1970: 0), isPurgeable: true, isMounted: false)
    }

    @Test func aTimeMachineSnapshotWithAUUIDIsDeletable() {
        let good = snapshot(name: SnapshotFixtures.prefix + "2026-10-06-112116.local", uuid: SnapshotFixtures.uuid(1))
        #expect(LocalSnapshotReader.isDeletable(good))
    }

    /// `diskutil` deletes any snapshot it is handed, so a name that isn't Time
    /// Machine's never gets that far, whatever built the value.
    @Test func anyOtherNameIsRefused() {
        for name in [
            "com.apple.os.update-MSUPrepareUpdate",
            "com.bombich.ccc.1A2B3C4D.2026-12-02-150353",
            "com.apple.TimeMachine.2026-10-06-112116.local.extra",
            "com.apple.TimeMachine.not-a-date.local",
            ""
        ] {
            #expect(!LocalSnapshotReader.isDeletable(snapshot(name: name, uuid: SnapshotFixtures.uuid(1))), "\(name)")
        }
    }

    @Test func anIdentifierThatIsNotAUUIDIsRefused() {
        let name = SnapshotFixtures.prefix + "2026-10-06-112116.local"
        for uuid in ["", "/", "/System/Volumes/Data", "-name", "2026-10-06-112116", "not-a-uuid"] {
            #expect(!LocalSnapshotReader.isDeletable(snapshot(name: name, uuid: uuid)), "\(uuid)")
        }
    }

    /// One snapshot, by identifier, on the startup disk's Data volume.
    @Test func theCommandNamesOneSnapshotOnTheStartupDisk() {
        #expect(LocalSnapshotReader.deleteArguments(uuid: SnapshotFixtures.uuid(7)) == [
            "apfs", "deleteSnapshot", "/System/Volumes/Data", "-uuid", SnapshotFixtures.uuid(7)
        ])
    }

    @Test func onlyBackupNotRunningMeansNoBackup() {
        #expect(LocalSnapshotReader.backupIsRunning(phase: "BackupNotRunning\n") == false)
        for phase in ["Starting", "ThinningPreBackup", "FindingChanges", "Copying", "Finishing", "ThinningPostBackup", "SomethingNew"] {
            #expect(LocalSnapshotReader.backupIsRunning(phase: phase + "\n") == true, "\(phase)")
        }
        #expect(LocalSnapshotReader.backupIsRunning(phase: "") == nil)
        #expect(LocalSnapshotReader.backupIsRunning(phase: " \n") == nil)
    }

    /// The commands that delete by date on every mounted disk, delete a whole
    /// volume's snapshots, or let Time Machine pick, appear nowhere in the app. The
    /// one that deletes a snapshot appears only in the reader, behind its gate.
    @Test func noOtherCodeDeletesSnapshots() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var readerSawDelete = false
        for folder in ["purge", "PurgeHelper", "PurgeWatch", "PurgeAssetWorker"] {
            let base = root.appendingPathComponent(folder, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let source = try String(contentsOf: url, encoding: .utf8)
                let isReader = url.lastPathComponent == "LocalSnapshotReader.swift"
                for (number, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//") else { continue }
                    for word in ["deletelocalsnapshots", "thinlocalsnapshots"] where code.contains(word) {
                        Issue.record("\(url.lastPathComponent):\(number + 1) uses \(word)")
                    }
                    // The command word as an argument, under either name `diskutil` takes.
                    for word in ["\"deleteSnapshot\"", "\"deleteVolumeSnapshot\""] where code.contains(word) {
                        if isReader { readerSawDelete = true } else {
                            Issue.record("\(url.lastPathComponent):\(number + 1) deletes a snapshot outside the reader")
                        }
                    }
                }
            }
        }
        #expect(readerSawDelete)
    }
}

@Suite("Removing snapshots is judged by what is left")
struct SnapshotRemovalOutcomeTests {
    private let all = SnapshotFixtures.reading(endings: [
        "2026-10-01-090000.local", "2026-10-02-090000.local", "2026-10-06-090000.local", "2026-10-06-100000.local"
    ]).all
    private var a: LocalSnapshot { all[0] }
    private var b: LocalSnapshot { all[1] }
    private var c: LocalSnapshot { all[2] }

    @Test func targetsGoneReportsTheFreedSpace() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a, b], after: LocalSnapshots(all: [c]), freedBytes: 5_000_000_000)
        #expect(outcome == .removed(count: 2, freedBytes: 5_000_000_000))
    }

    @Test func noSettledGainClaimsNoAmount() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a], after: LocalSnapshots(all: [c]), freedBytes: nil)
        #expect(outcome == .removed(count: 1, freedBytes: nil))
    }

    @Test func someStillListedSaysHowMany() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a, b], after: LocalSnapshots(all: [b, c]), freedBytes: nil)
        #expect(outcome == .someLeft(removed: 1, left: 1))
    }

    @Test func nothingRemovedIsNoneRemoved() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a, b], after: LocalSnapshots(all: [a, b, c]), freedBytes: nil)
        #expect(outcome == .noneRemoved)
    }

    /// A failed reading afterwards says nothing about what went, so it isn't reported
    /// as a failure to remove.
    @Test func anUnreadableListIsUnverified() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a], after: nil, freedBytes: 5_000_000_000)
        #expect(outcome == .unverified)
    }

    /// macOS took a new snapshot while the old ones went: the targets still count as
    /// removed, and the new one doesn't count against them.
    @Test func aNewSnapshotMidwayDoesNotCount() {
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a, b], after: LocalSnapshots(all: [c, all[3]]), freedBytes: nil)
        #expect(outcome == .removed(count: 2, freedBytes: nil))
    }

    /// Judged by identifier: a new snapshot that reuses a removed one's name is not
    /// the one that was targeted.
    @Test func aNewSnapshotWithARemovedNameDoesNotCount() {
        let reused = LocalSnapshot(name: a.name, uuid: SnapshotFixtures.uuid(99), xid: 99, date: a.date, isPurgeable: true, isMounted: false)
        let outcome = SnapshotRemovalOutcome.judge(targeted: [a], after: LocalSnapshots(all: [c, reused]), freedBytes: nil)
        #expect(outcome == .removed(count: 1, freedBytes: nil))
    }
}
