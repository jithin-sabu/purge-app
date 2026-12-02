import Foundation
import Testing
@testable import Purge

/// The confirmation lists the snapshots to remove a day at a time: the day once,
/// then each time.
@Suite("Snapshots to remove are listed by day")
struct SnapshotDayGroupTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// Noon on 2 December 2026.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
    }

    private func groups(_ endings: [String]) -> [SnapshotDayGroup] {
        SnapshotDayGroup.groups(of: SnapshotFixtures.reading(endings: endings).all, now: now, calendar: calendar)
    }

    private func endings(_ group: SnapshotDayGroup) -> [String] {
        group.snapshots.map { String($0.name.dropFirst(SnapshotFixtures.prefix.count)) }
    }

    @Test func eachDayIsOneGroupOldestFirst() {
        let groups = groups([
            "2026-11-30-181200.local",
            "2026-12-01-140300.local", "2026-12-01-150400.local", "2026-12-01-180100.local",
            "2026-12-02-080200.local", "2026-12-02-090000.local", "2026-12-02-100100.local"
        ])
        #expect(groups.map(\.snapshots.count) == [1, 3, 3])
        #expect(groups[1].day == String(localized: "Yesterday"))
        #expect(groups[2].day == String(localized: "Today"))
        #expect(endings(groups[2]) == ["2026-12-02-080200.local", "2026-12-02-090000.local", "2026-12-02-100100.local"])
    }

    /// An older day gets a short date, not a name. The date is written the way the
    /// Mac's own language writes it, so the test formats it the same way: Arabic
    /// writes 30 as ٣٠.
    @Test func anOlderDayIsADate() {
        let day = groups(["2026-11-30-181200.local"])[0].day
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        let november30 = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        #expect(day == november30.formatted(style))
        #expect(day != String(localized: "Today"))
        #expect(day != String(localized: "Yesterday"))
    }

    /// The reading is in the order APFS made the snapshots. After the clock went
    /// back that is not the order of the times in their names, and the list still
    /// shows one group for each day with the times in order.
    @Test func aDayIsNeverSplitWhenTheClockWentBack() {
        let groups = groups([
            "2026-12-02-090000.local", "2026-12-01-180100.local",
            "2026-12-02-080200.local", "2026-12-01-140300.local"
        ])
        #expect(groups.map(\.day) == [String(localized: "Yesterday"), String(localized: "Today")])
        #expect(endings(groups[0]) == ["2026-12-01-140300.local", "2026-12-01-180100.local"])
        #expect(endings(groups[1]) == ["2026-12-02-080200.local", "2026-12-02-090000.local"])
    }

    /// Midnight in the calendar's time zone is where one day ends.
    @Test func midnightSplitsTheDays() {
        let groups = groups(["2026-12-01-235900.local", "2026-12-02-000100.local"])
        #expect(groups.map(\.day) == [String(localized: "Yesterday"), String(localized: "Today")])
    }

    /// Every snapshot handed in is listed once: grouping only arranges them.
    @Test func groupingKeepsEverySnapshot() {
        let all = SnapshotFixtures.reading(endings: [
            "2026-11-30-181200.local", "2026-12-01-140300.backup", "2026-12-01-140300.local",
            "2026-12-02-080200.local", "2026-12-02-090000.local"
        ]).all
        let grouped = SnapshotDayGroup.groups(of: all, now: now, calendar: calendar).flatMap(\.snapshots)
        #expect(grouped.count == all.count)
        #expect(Set(grouped.map(\.uuid)) == Set(all.map(\.uuid)))
    }

    @Test func noSnapshotsNoGroups() {
        #expect(SnapshotDayGroup.groups(of: [], now: now, calendar: calendar).isEmpty)
    }
}
