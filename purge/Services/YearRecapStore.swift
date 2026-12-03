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
    private let defaults: UserDefaults
    private let isEnabled: Bool
    private var isRefreshing = false

    /// - Parameter isEnabled: `nil` reads the ledger unless Purge is hosting the
    ///   tests, which share the real user's files.
    ///   - lifetimeBytes: The lifetime counter About shows.
    init(
        ledger: CleanupLedgerStore,
        lifetimeBytes: @escaping () -> Int64 = {
            Int64(UserDefaults.standard.integer(forKey: PurgeStore.lifetimeMovedBytesKey))
        },
        defaults: UserDefaults = .standard,
        isEnabled: Bool? = nil
    ) {
        self.ledger = ledger
        self.lifetimeBytes = lifetimeBytes
        self.defaults = defaults
        self.dismissedYear = defaults.integer(forKey: Self.dismissedYearKey)
        self.isEnabled = isEnabled ?? !TestHost.isActive()
    }

    /// Reads every recorded year again. Cheap: a year is one small file.
    func refresh() async {
        guard isEnabled, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        var found: [Int: YearRecap] = [:]
        for year in ledger.recordedYears() {
            var recap = await ledger.yearRecap(year)
            let lifetime = lifetimeBytes()
            if year == YearRecap.firstYear(), lifetime > 0 {
                recap = recap.leading(with: lifetime)
            }
            if recap.isEligible {
                found[year] = recap
            }
        }
        if found != recaps {
            recaps = found
        }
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
