import Combine
import Foundation

extension YearRecap: Identifiable {
    var id: Int { year }
}

/// Holds the year recaps (`2026.zip`) the ledger can support, and which one is open.
///
/// A recap is read from the ledger and never written anywhere. The sidebar shows
/// the current year's from 1 December to the end of January, and Cleaning
/// history keeps every year's after that.
final class YearRecapStore: ObservableObject {
    static let shared = YearRecapStore(ledger: .shared)

    /// Recaps with enough in them to show, by year.
    @Published private(set) var recaps: [Int: YearRecap] = [:]
    /// The recap on screen. Setting it opens the sheet.
    @Published var presented: YearRecap?
    /// The latest year whose file the user sent away from the sidebar. That
    /// year's recap stays in Cleaning history.
    @Published private(set) var dismissedYear: Int

    static let dismissedYearKey = "yearRecap.sidebarDismissedYear"

    private let ledger: CleanupLedgerStore
    private let lifetimeBytes: () -> Int64
    private let surroundings: () -> [String]
    private let defaults: UserDefaults
    private let isEnabled: Bool
    /// The last reading of the ledger, and the surroundings it was read in.
    /// Handed back to the ledger, which reads again only when a file changed.
    private var last: (reading: CleanupLedgerStore.RecapReading, surroundings: [String])?
    private var isRefreshing = false
    /// A refresh was asked for while one was running. The one running may
    /// have read a ledger that has since been cleared, so it does not publish
    /// what it found, and reads again.
    private var refreshAgain = false
    /// Goes up each time the recaps are forgotten. A pass that began before
    /// then read a ledger that is gone, and publishes nothing.
    private var generation = 0

    /// - Parameter isEnabled: `nil` reads the ledger unless Purge is hosting the
    ///   tests, which share the real user's files.
    ///   - lifetimeBytes: The lifetime counter About shows.
    ///   - surroundings: What a recap depends on besides the ledger. Purge
    ///     settles its language and the ledger's time zone when it opens, so
    ///     neither should change under it. If one does, the recaps are read again.
    init(
        ledger: CleanupLedgerStore,
        lifetimeBytes: @escaping () -> Int64 = {
            Int64(UserDefaults.standard.integer(forKey: PurgeStore.lifetimeMovedBytesKey))
        },
        surroundings: @escaping () -> [String] = {
            [Calendar.current.timeZone.identifier] + Bundle.main.preferredLocalizations
        },
        defaults: UserDefaults = .standard,
        isEnabled: Bool? = nil
    ) {
        self.ledger = ledger
        self.lifetimeBytes = lifetimeBytes
        self.surroundings = surroundings
        self.defaults = defaults
        self.dismissedYear = defaults.integer(forKey: Self.dismissedYearKey)
        self.isEnabled = isEnabled ?? !TestHost.isActive()
    }

    /// Drops every recap at once, for when the history they are read from is
    /// cleared. Nothing of the old history can be opened from then on, not
    /// even for the moment the next read takes.
    func forget() {
        generation += 1
        last = nil
        if !recaps.isEmpty {
            recaps = [:]
        }
        presented = nil
    }

    /// Brings the recaps up to date. Runs each time Purge comes to the front, so
    /// the ledger is only read again when one of its files has changed.
    func refresh() async {
        guard isEnabled else { return }
        guard !isRefreshing else {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            let started = generation
            let surroundings = surroundings()
            // Asked before the read, and again after it.
            let lifetime = lifetimeBytes()
            let reading = await ledger.recaps(
                since: last?.surroundings == surroundings ? last?.reading : nil
            )
            if generation == started { last = (reading, surroundings) }
            var read = reading.recaps
            // The first year leads with the lifetime counter About shows.
            // The counter goes on growing with every clean after that year,
            // so what later years added to it is taken back off. The figure
            // is then the same in December as it is the January after, and
            // a later clean changes neither it nor whether the year has a
            // recap at all. The counter counts what went to the Trash and
            // not what was removed outright, so only that is taken off. The
            // counter is no part of the reading, so it is asked every time.
            let first = YearRecap.firstYear()
            if let recap = read[first], lifetime > 0 {
                var since: Int64 = 0
                for year in read.keys where year > first {
                    since += reading.bytesMovedToTrash[year] ?? 0
                }
                read[first] = recap.leading(with: max(lifetime - since, recap.headlineBytes))
            }
            let found = read.filter { $0.value.isEligible }
            // A clean that finished during the read is in one of the two and not in
            // the other, and would show up in the wrong year.
            if generation != started || lifetimeBytes() != lifetime {
                refreshAgain = true
            }
            if refreshAgain { continue }
            if found != recaps {
                recaps = found
            }
        } while refreshAgain
    }

    /// The recap the sidebar offers on `date`, if there is one.
    func seasonalRecap(on date: Date = Date(), calendar: Calendar = .current) -> YearRecap? {
        guard let year = YearRecapSchedule.seasonalYear(on: date, calendar: calendar),
              year > dismissedYear else { return nil }
        return recaps[year]
    }

    /// Takes a year's file out of the sidebar for good. Next year's still shows.
    func dismissFromSidebar(_ recap: YearRecap) {
        guard recap.year > dismissedYear else { return }
        dismissedYear = recap.year
        defaults.set(recap.year, forKey: Self.dismissedYearKey)
    }

    /// Every recap, newest first, for Cleaning history.
    var allRecaps: [YearRecap] {
        recaps.values.sorted { $0.year > $1.year }
    }

    func open(_ recap: YearRecap) {
        presented = recap
    }
}
