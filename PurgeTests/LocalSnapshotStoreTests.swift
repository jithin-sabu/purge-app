import Foundation
import Testing
@testable import Purge

/// Remove reads the list again before it deletes, and deletes only what the
/// confirmation showed and the list still says may go (#178).
@MainActor
@Suite("Local snapshot removal")
struct LocalSnapshotStoreTests {
    private static let oldest = "2026-11-01-080000.local"
    private static let older = "2026-11-01-090000.local"
    private static let fromBackup = "2026-11-01-100000.backup"
    private static let newest = "2026-11-01-110000.local"

    /// A Mac's snapshots as `diskutil` would list and delete them.
    private final class FakeMac: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [SnapshotFixtures.Entry]
        private var mounted: Set<String> = []
        private var readable = true
        private var backingUp: Bool? = false
        private var stuck: Set<String> = []
        private var deleted: [String] = []
        private var afterEachDelete: (@Sendable (Int) -> Void)?
        private var available: [Int64]

        /// Snapshots named by their endings, taken in the order given.
        init(_ endings: [String], available: [Int64] = []) {
            entries = endings.enumerated().map { SnapshotFixtures.entry($1, order: $0 + 1) }
            self.available = available
        }

        /// The identifier of each snapshot a delete was asked for, in order.
        var deleteCalls: [String] { lock.withLock { deleted } }

        /// Runs after each delete, with how many have been asked for so far.
        func onDelete(_ action: @escaping @Sendable (Int) -> Void) { lock.withLock { afterEachDelete = action } }
        var names: [String] { lock.withLock { entries.map(\.name) } }

        func failReadings() { lock.withLock { readable = false } }
        func setBackingUp(_ value: Bool?) { lock.withLock { backingUp = value } }
        /// Time Machine dropping a snapshot on its own.
        func expire(_ ending: String) { lock.withLock { entries.removeAll { $0.name == SnapshotFixtures.prefix + ending } } }
        func mount(_ ending: String) { lock.withLock { _ = mounted.insert(SnapshotFixtures.prefix + ending) } }
        func refuse(_ ending: String) { lock.withLock { _ = stuck.insert(SnapshotFixtures.prefix + ending) } }
        /// The same name on a new snapshot, with its own identifier.
        func replace(_ ending: String, order: Int) {
            lock.withLock {
                entries.removeAll { $0.name == SnapshotFixtures.prefix + ending }
                entries.append(SnapshotFixtures.entry(ending, order: order))
            }
        }

        func rename(_ ending: String, to newEnding: String) {
            lock.withLock {
                guard let index = entries.firstIndex(where: { $0.name == SnapshotFixtures.prefix + ending }) else { return }
                entries[index].name = SnapshotFixtures.prefix + newEnding
            }
        }

        func read() -> LocalSnapshots? {
            lock.withLock {
                readable ? SnapshotFixtures.reading(entries, mounted: mounted) : nil
            }
        }

        func isBackingUp() -> Bool? { lock.withLock { backingUp } }

        func delete(_ snapshots: [LocalSnapshot]) {
            let (count, action) = lock.withLock { () -> (Int, (@Sendable (Int) -> Void)?) in
                deleted.append(contentsOf: snapshots.map(\.uuid))
                let uuids = Set(snapshots.map(\.uuid))
                entries.removeAll { uuids.contains($0.uuid) && !stuck.contains($0.name) }
                return (deleted.count, afterEachDelete)
            }
            action?(count)
        }

        /// Free space, one figure per reading; the last one repeats.
        func capacity() -> VolumeCapacity? {
            lock.withLock {
                guard let next = available.first else { return nil }
                if available.count > 1 { available.removeFirst() }
                return VolumeCapacity(totalBytes: 1_000_000_000_000, availableBytes: next)
            }
        }

        /// What a confirmation opened now would list for these endings.
        func planned(_ endings: [String]) -> [LocalSnapshot] {
            let names = Set(endings.map { SnapshotFixtures.prefix + $0 })
            return lock.withLock { SnapshotFixtures.reading(entries, mounted: mounted) }.all.filter { names.contains($0.name) }
        }

        @MainActor func makeStore() -> LocalSnapshotStore {
            LocalSnapshotStore(
                read: { self.read() },
                backupIsRunning: { self.isBackingUp() },
                delete: { snapshots, _ in self.delete(snapshots) },
                readCapacity: { self.capacity() }
            )
        }
    }

    private func name(_ ending: String) -> String { SnapshotFixtures.prefix + ending }

    @Test func removesThePlannedSnapshotsStillListed() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.fromBackup, Self.newest])
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest, Self.older]))

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1), SnapshotFixtures.uuid(2)])
        #expect(store.lastRemoval?.outcome == .removed(count: 2, freedBytes: nil))
        #expect(store.snapshots?.all.map(\.name) == [name(Self.fromBackup), name(Self.newest)])
        #expect(!store.isRemoving)
    }

    /// The confirmation lists the plan's snapshots and Remove deletes that same plan,
    /// so what it names is exactly what goes: never the newest one or one kept from a
    /// backup (#331).
    @Test func theConfirmationListsExactlyWhatRemoveDeletes() async throws {
        let mac = FakeMac([Self.oldest, Self.older, Self.fromBackup, Self.newest])
        let store = mac.makeStore()
        await store.refresh()

        let plan = SnapshotRemovalPlan(snapshots: try #require(store.snapshots).removable)
        let listed = Set(plan.snapshots.map(\.name))
        #expect(listed == [name(Self.oldest), name(Self.older)])

        let before = Set(mac.names)
        await store.remove(plan.snapshots)
        let after = Set(mac.names)

        #expect(before.subtracting(after) == listed)
        #expect(Set(mac.deleteCalls) == Set(plan.snapshots.map(\.uuid)))
        #expect(after == [name(Self.fromBackup), name(Self.newest)])
    }

    /// Each snapshot goes by its own identifier, so one that shares a date with a
    /// snapshot the confirmation didn't show takes nothing else with it (#331).
    @Test func aSharedDateTakesOnlyTheSnapshotAskedFor() async {
        let twin = "2026-11-01-080000.backup"
        let mac = FakeMac([Self.oldest, twin, Self.older, Self.fromBackup, Self.newest])
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest, Self.older]))

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1), SnapshotFixtures.uuid(3)])
        #expect(mac.names == [name(twin), name(Self.fromBackup), name(Self.newest)])
    }

    /// The confirmation showed two, then Time Machine dropped the newer ones: the
    /// older of the two is now the newest and is kept.
    @Test func sparesOneThatBecameTheNewest() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.expire(Self.newest)
        await store.remove(confirmed)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1)])
        #expect(store.lastRemoval?.outcome == .removed(count: 1, freedBytes: nil))
    }

    /// Not the newest one from a backup, and not an older one either: each backup
    /// disk has its own.
    @Test func neverRemovesASnapshotKeptFromABackup() async {
        let olderBackup = "2026-10-20-100000.backup"
        let mac = FakeMac([olderBackup, Self.oldest, Self.fromBackup, Self.newest])
        let store = mac.makeStore()

        await store.remove(mac.planned([olderBackup, Self.oldest, Self.fromBackup]))

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(2)])
        #expect(mac.names == [name(olderBackup), name(Self.fromBackup), name(Self.newest)])
    }

    /// A snapshot that got mounted after the confirmation opened is being read now.
    @Test func sparesOneThatIsNowMounted() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.mount(Self.oldest)
        await store.remove(confirmed)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(2)])
        #expect(mac.names == [name(Self.oldest), name(Self.newest)])
    }

    /// The identifier must still carry the name the confirmation showed.
    @Test func sparesAnIdentifierThatNowHasAnotherName() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.rename(Self.oldest, to: "2026-11-01-083000.local")
        await store.remove(confirmed)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(2)])
    }

    @Test func doesNothingWhenThePlannedOnesHaveGone() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.fromBackup, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.expire(Self.oldest)
        mac.expire(Self.older)
        await store.remove(confirmed)

        #expect(mac.deleteCalls.isEmpty)
        #expect(store.lastRemoval == nil)
    }

    /// Without a fresh list nothing is deleted, and the row says nothing was removed.
    @Test func deletesNothingWhenTheListCantBeRead() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest])

        mac.failReadings()
        await store.remove(confirmed)

        #expect(mac.deleteCalls.isEmpty)
        #expect(store.lastRemoval?.outcome == .notChecked)
    }

    /// A backup reads from its snapshots while it runs, so nothing goes until it ends.
    @Test func deletesNothingWhileTimeMachineIsBackingUp() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.setBackingUp(true)
        await store.remove(confirmed)

        #expect(mac.deleteCalls.isEmpty)
        #expect(store.lastRemoval?.outcome == .backupRunning)
        #expect(mac.names.count == 3)

        // Once the backup is over the same confirmation works.
        mac.setBackingUp(false)
        await store.remove(confirmed)
        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1), SnapshotFixtures.uuid(2)])
    }

    /// A retry that finds nothing left to remove clears the earlier message. It would
    /// otherwise sit under a list with no Remove button.
    @Test func aRetryWithNothingToRemoveClearsTheEarlierMessage() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.setBackingUp(true)
        await store.remove(confirmed)
        #expect(store.currentRemovalOutcome == .backupRunning)

        // The backup is over, and both are now mounted: same names, nothing removable.
        mac.setBackingUp(false)
        mac.mount(Self.oldest)
        mac.mount(Self.older)
        await store.remove(confirmed)

        #expect(mac.deleteCalls.isEmpty)
        #expect(store.lastRemoval == nil)
        #expect(store.currentRemovalOutcome == nil)
        #expect(store.snapshots?.removable.isEmpty == true)
    }

    /// A backup that starts while snapshots are going stops the rest: the phase is
    /// asked before each delete, not once.
    @Test func stopsWhenABackupStartsPartway() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.fromBackup, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.onDelete { count in if count == 1 { mac.setBackingUp(true) } }
        await store.remove(confirmed)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1)])
        #expect(mac.names == [name(Self.older), name(Self.fromBackup), name(Self.newest)])
        #expect(store.lastRemoval?.outcome == .backupRunning)
    }

    /// The phase can't be read partway: the rest stay untried, and the row says what
    /// went and why it stopped. It is not a failure to remove.
    @Test func stopsWhenThePhaseCantBeReadPartway() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.onDelete { count in if count == 1 { mac.setBackingUp(nil) } }
        await store.remove(confirmed)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1)])
        #expect(store.lastRemoval?.outcome == .stoppedUnchecked(removed: 1))
    }

    /// The "backing up" message goes at the next refresh once the backup is over,
    /// even when the list is the same. While the backup runs it stays.
    @Test func aRefreshDropsTheBackupMessageOnceTheBackupIsOver() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        await store.refresh()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.setBackingUp(true)
        await store.remove(confirmed)
        await store.refresh()
        #expect(store.currentRemovalOutcome == .backupRunning)

        mac.setBackingUp(nil)
        await store.refresh()
        #expect(store.currentRemovalOutcome == .backupRunning)

        mac.setBackingUp(false)
        await store.refresh()
        #expect(store.currentRemovalOutcome == nil)
        #expect(store.snapshots?.removable.count == 2)
        #expect(mac.deleteCalls.isEmpty)
    }

    /// A refresh that is still asking the phase when a retry finishes must not drop
    /// the retry's outcome: it may only drop the "backing up" record it looked at.
    @Test func aSlowRefreshNeverDropsANewerOutcome() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let hold = Hold()
        let store = LocalSnapshotStore(
            read: { mac.read() },
            backupIsRunning: {
                // The held call is the refresh's: it answers "no backup" late.
                guard hold.takeIfArmed() else { return mac.isBackingUp() }
                while !hold.isReleased { try? await Task.sleep(for: .milliseconds(10)) }
                return false
            },
            delete: { snapshots, _ in mac.delete(snapshots) },
            readCapacity: { nil }
        )
        await store.refresh()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.setBackingUp(true)
        await store.remove(confirmed)
        #expect(store.currentRemovalOutcome == .backupRunning)

        hold.arm()
        let refreshing = Task { await store.refresh() }
        #expect(await eventually { hold.isTaken })

        mac.setBackingUp(false)
        await store.remove(confirmed)
        #expect(store.lastRemoval?.outcome == .removed(count: 2, freedBytes: nil))

        hold.release()
        await refreshing.value
        #expect(store.lastRemoval?.outcome == .removed(count: 2, freedBytes: nil))
        #expect(store.currentRemovalOutcome == .removed(count: 2, freedBytes: nil))
    }

    /// Holds one call until it is released.
    private final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var armed = false
        private var taken = false
        private var released = false

        var isTaken: Bool { lock.withLock { taken } }
        var isReleased: Bool { lock.withLock { released } }
        func arm() { lock.withLock { armed = true } }
        func release() { lock.withLock { released = true } }
        func takeIfArmed() -> Bool {
            lock.withLock {
                guard armed else { return false }
                armed = false
                taken = true
                return true
            }
        }
    }

    /// The outcome belongs to the list it saw, by identifier. A new snapshot that
    /// takes a removed one's name is a different list.
    @Test func theOutcomeGoesWhenASnapshotIsReplacedUnderTheSameName() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        mac.refuse(Self.older)
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest, Self.older]))
        #expect(store.currentRemovalOutcome == .someLeft(removed: 1, left: 1))

        mac.replace(Self.older, order: 50)
        await store.refresh()
        #expect(store.snapshots?.all.map(\.name).contains(name(Self.older)) == true)
        #expect(store.currentRemovalOutcome == nil)
    }

    /// When Purge can't tell whether a backup is running, it removes nothing.
    @Test func deletesNothingWhenTheBackupStateCantBeRead() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let store = mac.makeStore()
        let confirmed = mac.planned([Self.oldest, Self.older])

        mac.setBackingUp(nil)
        await store.remove(confirmed)

        #expect(mac.deleteCalls.isEmpty)
        #expect(store.lastRemoval?.outcome == .notChecked)
    }

    /// Judged by what the list shows afterwards, not by what was asked for.
    @Test func reportsASnapshotThatStayed() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        mac.refuse(Self.older)
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest, Self.older]))

        #expect(store.lastRemoval?.outcome == .someLeft(removed: 1, left: 1))
    }

    @Test func reportsWhenNoneWent() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        mac.refuse(Self.oldest)
        mac.refuse(Self.older)
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest, Self.older]))

        #expect(store.lastRemoval?.outcome == .noneRemoved)
    }

    /// The space is claimed once the free space settles above the noise floor.
    @Test func claimsTheSpaceOnceItSettles() async {
        let before: Int64 = 100_000_000_000
        let gain: Int64 = 4_000_000_000
        let mac = FakeMac([Self.oldest, Self.newest], available: [before, before + gain])
        let store = mac.makeStore()

        await store.remove(mac.planned([Self.oldest]))

        #expect(store.lastRemoval?.outcome == .removed(count: 1, freedBytes: gain))
    }

    /// While one removal waits on `diskutil`, a second click does nothing.
    @Test func aSecondRemoveWhileOneRunsDoesNothing() async {
        let mac = FakeMac([Self.oldest, Self.older, Self.newest])
        let gate = Gate()
        let store = LocalSnapshotStore(
            read: { mac.read() },
            backupIsRunning: { false },
            delete: { snapshots, _ in
                mac.delete(snapshots)
                while !gate.isOpen { try? await Task.sleep(for: .milliseconds(10)) }
            },
            readCapacity: { nil }
        )
        let first = mac.planned([Self.oldest])
        let second = mac.planned([Self.older])

        let running = Task { await store.remove(first) }
        #expect(await eventually { store.isRemoving && mac.deleteCalls.count == 1 })
        await store.remove(second)

        #expect(mac.deleteCalls == [SnapshotFixtures.uuid(1)])
        gate.open()
        await running.value
        #expect(!store.isRemoving)
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false

        var isOpen: Bool { lock.withLock { opened } }
        func open() { lock.withLock { opened = true } }
    }
}
