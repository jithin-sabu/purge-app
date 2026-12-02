import Foundation

/// One local Time Machine snapshot on the startup disk.
nonisolated struct LocalSnapshot: Equatable, Sendable {
    let name: String
    /// APFS's own identifier for this one snapshot. Remove deletes by it, so it takes
    /// this snapshot on this disk and nothing else.
    let uuid: String
    /// The APFS transaction the snapshot was made in. It only ever counts up, so it
    /// gives the order the snapshots were taken in whatever the clock said then.
    let xid: Int64
    /// When the name says it was taken. For showing only: the order comes from `xid`.
    let date: Date
    /// Whether macOS marks it as one it may delete by itself to make room.
    let isPurgeable: Bool
    /// Whether something has it mounted right now: a running backup, a restore in
    /// Time Machine, or another tool reading from it.
    let isMounted: Bool

    /// A snapshot Time Machine keeps from a backup to a backup disk, until the next
    /// backup to that disk. The hourly ones end in `.local`.
    var isFromBackup: Bool { name.hasSuffix(".backup") }
}

/// The local Time Machine snapshots on the startup disk. macOS counts them as System
/// Data and Finder never shows them.
nonisolated struct LocalSnapshots: Equatable, Sendable {
    /// In the order they were taken, oldest first.
    let all: [LocalSnapshot]

    init(all: [LocalSnapshot]) {
        self.all = all.sorted { $0.xid != $1.xid ? $0.xid < $1.xid : $0.name < $1.name }
    }

    var count: Int { all.count }
    var oldest: Date? { all.first?.date }
    var newest: Date? { all.last?.date }

    /// Snapshots Remove never deletes.
    ///
    /// - The newest one. Time Machine keeps it for the next backup.
    /// - Every one kept from a backup. Time Machine keeps one for each backup disk
    ///   until the next backup to that disk, and compares against it when its own
    ///   record of changes is damaged, so without it that backup can be far larger. A
    ///   Mac with two backup disks has two, and the older one can be weeks old.
    /// - One macOS does not mark purgeable. macOS deletes purgeable snapshots by
    ///   itself when it needs room, so Remove only does what macOS already may.
    /// - One that is mounted, since something is reading it right now.
    ///
    /// Neither age nor anything else in the list proves Time Machine is done with the
    /// newest: an old newest snapshot is also what a Mac that was asleep or off looks
    /// like.
    var kept: [LocalSnapshot] {
        let newestUUID = all.last?.uuid
        return all.filter {
            $0.uuid == newestUUID || $0.isFromBackup || !$0.isPurgeable || $0.isMounted
        }
    }

    /// What Remove deletes: everything not kept.
    var removable: [LocalSnapshot] {
        let keptUUIDs = Set(kept.map(\.uuid))
        return all.filter { !keptUUIDs.contains($0.uuid) }
    }

    /// Which of the snapshots a confirmation showed may still go, judged against this
    /// reading. A planned snapshot is a target only when this reading still lists the
    /// same snapshot, by identifier and name, and still says it is removable. The
    /// values returned are this reading's, never the caller's.
    func targets(of planned: [LocalSnapshot]) -> [LocalSnapshot] {
        let plannedNames = Dictionary(planned.map { ($0.uuid, $0.name) }, uniquingKeysWith: { first, _ in first })
        return removable.filter { plannedNames[$0.uuid] == $0.name }
    }

    /// Time Machine takes one an hour and drops each after a day, so a newest one older
    /// than that may be stuck. Only used to point at Disk Utility, never to delete. An
    /// old snapshot kept from a backup is not counted: Time Machine holds it on purpose
    /// for a backup disk it hasn't seen since.
    func newestIsOld(now: Date) -> Bool {
        guard let newest else { return false }
        return now.timeIntervalSince(newest) > 24 * 60 * 60
    }
}

/// Reads and deletes local Time Machine snapshots on the startup disk with `diskutil`.
///
/// None of this needs a password or Full Disk Access, and none of it asks for a privacy
/// permission (measured for #105, and again on macOS 27.0 from a shell without Full
/// Disk Access). Nothing reports a snapshot's size, so Purge can say how many there
/// are but not how much they hold.
///
/// `tmutil deletelocalsnapshots <date>` is not used. Its manual says it deletes the
/// snapshots with that date "on all mounted disks", so it also takes snapshots on
/// other disks that Purge never listed, and the newest one there can carry a date
/// that is old here. `diskutil apfs deleteSnapshot -uuid` takes one snapshot on one
/// volume. It can delete any snapshot though, not only Time Machine's, so `delete`
/// and `isDeletable` are a deletion gate.
nonisolated enum LocalSnapshotReader {
    private static let diskutil = "/usr/sbin/diskutil"
    private static let tmutil = "/usr/bin/tmutil"
    /// The startup disk's Data volume. Time Machine's snapshots of the startup disk
    /// are all on it: the system volume is sealed and is not backed up.
    static let startupDataVolume = "/System/Volumes/Data"
    private static let timeMachinePrefix = "com.apple.TimeMachine."
    /// What follows the date in a name Time Machine gives a local snapshot.
    private static let knownSuffixes: Set<String> = ["", ".local", ".backup"]

    /// Nil when `diskutil` or the mount table could not be read, which must stay
    /// distinct from a reading of no snapshots.
    static func read() async -> LocalSnapshots? {
        guard let output = await ProcessRunner.runAsync(
            executablePath: diskutil,
            arguments: ["apfs", "listSnapshots", "-plist", startupDataVolume],
            timeout: 10
        ), output.succeeded, let mounted = mountSources() else { return nil }
        return parse(plist: output.stdout, mountSources: mounted)
    }

    /// Whether Time Machine is backing up right now, from `tmutil currentphase`. Nil
    /// when that could not be read.
    static func backupIsRunning() async -> Bool? {
        guard let output = await ProcessRunner.runAsync(
            executablePath: tmutil,
            arguments: ["currentphase"],
            timeout: 10
        ), output.succeeded else { return nil }
        return backupIsRunning(phase: output.stdoutText)
    }

    /// `BackupNotRunning` is the one answer that means no backup. Any other phase is
    /// a backup at some stage, and no answer is not known.
    static func backupIsRunning(phase: String) -> Bool? {
        let phase = phase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phase.isEmpty else { return nil }
        return phase != "BackupNotRunning"
    }

    /// Deletes the planned snapshots that `reading` still allows, each with
    /// `diskutil apfs deleteSnapshot <Data volume> -uuid`. One snapshot per call, on
    /// the startup disk only. This is the only place the command is built.
    ///
    /// It takes the reading and works out the targets itself, so a caller can't hand
    /// it a kept snapshot: what goes is `reading.targets(of:)`, and each of those
    /// passes `isDeletable` again. One that fails stays listed, and the follow-up
    /// reading reports it. `run` is what starts `diskutil`; tests pass their own.
    ///
    /// `-wait` because the manual says removal "proceeds in the background and might
    /// not be finished when this command exits" without it, and the follow-up reading
    /// would then count a snapshot on its way out as one that stayed. On macOS 27.0 a
    /// small snapshot took 0.56 s with it and 0.54 s without.
    static func delete(
        _ planned: [LocalSnapshot],
        from reading: LocalSnapshots,
        run: @Sendable (_ executablePath: String, _ arguments: [String]) async -> Void = { path, arguments in
            _ = await ProcessRunner.runAsync(executablePath: path, arguments: arguments, timeout: 60)
        }
    ) async {
        for snapshot in reading.targets(of: planned) where isDeletable(snapshot) {
            await run(diskutil, ["apfs", "deleteSnapshot", startupDataVolume, "-uuid", snapshot.uuid, "-wait"])
        }
    }

    /// The last check before `diskutil` is run for a snapshot, on the value alone.
    /// `diskutil` would delete any snapshot it is given, so the name must be Time
    /// Machine's and the identifier a UUID. A snapshot kept from a backup, one macOS
    /// does not mark purgeable, and a mounted one are refused here too, whatever list
    /// they came from. Only the newest can't be told from one value: `targets(of:)`
    /// holds that rule.
    static func isDeletable(_ snapshot: LocalSnapshot) -> Bool {
        date(fromName: snapshot.name, timeZone: .gmt) != nil
            && UUID(uuidString: snapshot.uuid) != nil
            && !snapshot.isFromBackup
            && snapshot.isPurgeable
            && !snapshot.isMounted
    }

    /// Reads `diskutil apfs listSnapshots -plist`. Nil when the output is not that
    /// list. Keeps only Time Machine snapshots: the volume can also hold snapshots
    /// other tools made, and the system volume holds the `com.apple.os.update-*`
    /// ones macOS makes for updates. An entry with a name Purge can't read, or with
    /// no identifier, is left out: it is neither shown nor deleted.
    static func parse(plist: Data, mountSources: [String], timeZone: TimeZone = .current) -> LocalSnapshots? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let entries = root["Snapshots"] as? [[String: Any]]
        else { return nil }
        let snapshots = entries.compactMap { entry -> LocalSnapshot? in
            guard let name = entry["SnapshotName"] as? String,
                  let uuid = entry["SnapshotUUID"] as? String, UUID(uuidString: uuid) != nil,
                  let xid = (entry["SnapshotXID"] as? NSNumber)?.int64Value,
                  let date = date(fromName: name, timeZone: timeZone)
            else { return nil }
            return LocalSnapshot(
                name: name,
                uuid: uuid,
                xid: xid,
                date: date,
                // No flag is read as not purgeable, so the snapshot is kept.
                isPurgeable: entry["Purgeable"] as? Bool ?? false,
                isMounted: isMounted(name: name, mountSources: mountSources)
            )
        }
        return LocalSnapshots(all: snapshots)
    }

    /// The date in a Time Machine snapshot's name, or nil when the name is not one:
    /// `com.apple.TimeMachine.2026-10-06-112116.local`, the same ending in `.backup`,
    /// or with nothing after the date. Any other ending is not a name Purge knows.
    static func date(fromName name: String, timeZone: TimeZone) -> Date? {
        guard name.hasPrefix(timeMachinePrefix) else { return nil }
        let rest = name.dropFirst(timeMachinePrefix.count)
        let stamp = rest.prefix { $0 != "." }
        guard knownSuffixes.contains(String(rest.dropFirst(stamp.count))) else { return nil }
        return date(fromStamp: String(stamp), timeZone: timeZone)
    }

    /// Reads `yyyy-MM-dd-HHmmss` in the given time zone. By hand rather than with a
    /// shared `DateFormatter`, so the time zone is the one in force at each reading.
    static func date(fromStamp stamp: String, timeZone: TimeZone) -> Date? {
        // Digits and dashes only: `Int` would also read a leading plus sign.
        guard stamp.utf8.allSatisfy({ ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: "-") })
        else { return nil }
        let parts = stamp.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2, parts[3].count == 6,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let time = Int(parts[3])
        else { return nil }
        let hour = time / 10_000, minute = time / 100 % 100, second = time % 100
        guard (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second < 60
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        // Rejects days a month doesn't have, which Calendar would roll over.
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == day
        else { return nil }
        return date
    }

    /// A mounted snapshot's entry in the mount table starts with its name, as in
    /// `com.apple.TimeMachine.2026-10-06-112116.local@/dev/disk3s5`.
    static func isMounted(name: String, mountSources: [String]) -> Bool {
        mountSources.contains { $0.hasPrefix(name + "@") }
    }

    /// What each mount in the mount table is mounted from. `MNT_NOWAIT` returns what
    /// the kernel already holds, without asking any file system. Nil when the table
    /// could not be read. `getfsstat` into a buffer of its own, since this runs off the
    /// main thread and `getmntinfo` shares one buffer across the process.
    static func mountSources() -> [String]? {
        // The kernel fills at most the room it is given, so a full buffer may have
        // left mounts out. Ask again with more room, and give up rather than take a
        // list that could be missing a mounted snapshot.
        for _ in 0..<4 {
            let count = getfsstat(nil, 0, MNT_NOWAIT)
            guard count > 0 else { return nil }
            // Room for mounts that appear between the two calls.
            let capacity = Int(count) + 8
            let entries = UnsafeMutablePointer<statfs>.allocate(capacity: capacity)
            defer { entries.deallocate() }
            let filled = Int(getfsstat(entries, Int32(MemoryLayout<statfs>.stride * capacity), MNT_NOWAIT))
            guard filled > 0 else { return nil }
            guard mountListIsComplete(filled: filled, capacity: capacity) else { continue }
            return (0..<filled).map { index in
                withUnsafePointer(to: &entries[index].f_mntfromname) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
                }
            }
        }
        return nil
    }

    /// Whether a mount-table read that filled `filled` of `capacity` slots is known
    /// to hold every mount. A full buffer is not.
    static func mountListIsComplete(filled: Int, capacity: Int) -> Bool {
        filled > 0 && filled < capacity
    }
}
