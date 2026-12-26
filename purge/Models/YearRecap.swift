import Foundation

/// A year of cleaning, boiled down to what the recap (`2026.zip`) shows.
///
/// Computed from the ledger on demand and never stored: a finished year's file
/// no longer changes, so the same Mac always gets the same recap. Every figure
/// comes from data Purge already records. Nothing here reads the disk.
nonisolated struct YearRecap: Equatable {
    // MARK: Rules

    /// A year with fewer cleans or less cleared than this gets no recap: three
    /// cleans make a thin story.
    static let minimumCleanCount = 10
    static let minimumBytes: Int64 = 5_000_000_000
    /// An item counts as a repeat offender from this many separate cleans.
    static let minimumRepeatCount = 5
    static let minimumRepeatBytes: Int64 = 500_000_000
    /// The single biggest item is worth a screen from here.
    static let minimumBiggestItemBytes: Int64 = 3_000_000_000
    static let minimumUninstalledApps = 3
    /// The busiest-day screen needs a real habit, not noise.
    static let minimumCleansForBusiestDay = 20
    static let minimumBusiestDayShare = 0.25
    /// Named bands on the cover. The rest are folded into "Other caches".
    static let maximumNamedBands = 8
    static let minimumNamedBandShare = 0.02

    // MARK: Parts

    enum BandKind: String, Equatable {
        /// Apps removed with the uninstaller, and what went with them.
        case apps
        case largeFiles
        case leftovers
        /// Caches and developer rows too small for a band of their own.
        case otherCaches
        /// One named cache or tool, such as Xcode.
        case named
    }

    /// One band of the cover pattern: something the user cleared, and how much.
    struct Band: Equatable, Identifiable {
        let kind: BandKind
        /// The row name for `.named`; empty for the buckets, which the view names.
        let name: String
        let bytes: Int64
        /// Where a named band's largest entry was, for finding its app's
        /// icon. Never shown.
        var path: String?

        var id: String { kind == .named ? "named:\(name)" : kind.rawValue }
    }

    /// How many things the second share card names, and the fewest it takes
    /// to be worth offering.
    static let topItemCount = 5
    static let minimumTopItems = 3

    /// The biggest named things of the year, largest first, for the share card
    /// that lists them. The groups ("Apps", "Other caches" and the like) are
    /// left out: they are not one thing. The list is the five biggest however
    /// small the last of them is, so it can reach past the bands of the
    /// pattern. A user's own file is never named (`YearRecapGrouping`).
    var topItems: [Band] {
        Array(named.prefix(Self.topItemCount))
    }

    /// Whether there is enough to list for the second share card to exist.
    var offersTopCard: Bool { topItems.count >= Self.minimumTopItems }

    /// Something cleaned again and again.
    struct RepeatOffender: Equatable {
        let name: String
        /// Separate cleans it took part in.
        let times: Int
        let bytes: Int64
        /// Where it was, the largest of its entries, for finding its app's
        /// icon. Never shown.
        var path: String?
    }

    struct BiggestItem: Equatable {
        let name: String
        let bytes: Int64
        /// Where it was, for finding its app's icon. Never shown.
        var path: String?
    }

    struct UninstalledApps: Equatable {
        /// In the order they were removed.
        let names: [String]
        var count: Int { names.count }
    }

    struct BusiestDay: Equatable {
        /// 1 is Sunday, as in `Calendar`.
        let weekday: Int
        /// The hour most of that weekday's cleans started in, 0 to 23.
        let hour: Int
        /// Cleans per weekday, index 0 is Sunday.
        let cleansByWeekday: [Int]
        /// The most cleans made in one calendar day, and that day.
        let recordCount: Int
        let recordDate: Date

        var cleansOnWeekday: Int { cleansByWeekday[weekday - 1] }
    }

    // MARK: Values

    let year: Int
    /// Everything cleared this year. For 2026 it equals About's lifetime figure.
    let headlineBytes: Int64
    let cleanCount: Int
    let scheduledCleanCount: Int
    /// What the cover pattern is drawn from, largest first. Its total can be
    /// below `headlineBytes`: bytes moved before the itemised record have no names.
    let bands: [Band]
    /// Every named thing, largest first, one row for each app. The pattern
    /// gives a band to the biggest of these and folds the rest into "Other
    /// caches".
    var named: [Band] = []
    let freeloader: RepeatOffender?
    /// The runner-up repeat offender.
    let situationship: RepeatOffender?
    let biggestItem: BiggestItem?
    let uninstalledApps: UninstalledApps?
    let busiestDay: BusiestDay?

    var namedBytes: Int64 { bands.reduce(0) { $0 + $1.bytes } }

    /// The same recap led by another figure. Purge's first year is also its
    /// whole life so far, so that year leads with the lifetime counter About
    /// shows. The ledger's own sum can differ from it by a few percent, and two
    /// totals for the same thing would look like a mistake.
    func leading(with bytes: Int64) -> YearRecap {
        YearRecap(
            year: year, headlineBytes: bytes, cleanCount: cleanCount,
            scheduledCleanCount: scheduledCleanCount, bands: bands, named: named,
            freeloader: freeloader, situationship: situationship, biggestItem: biggestItem,
            uninstalledApps: uninstalledApps, busiestDay: busiestDay
        )
    }

    /// The year Purge 1.0 came out.
    static func firstYear(calendar userCalendar: Calendar = .current) -> Int {
        CleanupLedgerCalendar.gregorian(from: userCalendar)
            .component(.year, from: CleanupLedgerBaseline.firstReleaseDate)
    }

    /// Whether the year holds enough to show at all.
    var isEligible: Bool {
        cleanCount >= Self.minimumCleanCount && headlineBytes >= Self.minimumBytes && !bands.isEmpty
    }

    /// What the cover's rows are drawn from. Stable for a finished year.
    var patternSeed: UInt32 {
        let gigabytes = UInt64(max(0, namedBytes) / 1_000_000_000)
        return UInt32(truncatingIfNeeded: gigabytes &* 7919 &+ UInt64(cleanCount) &* 104_729)
    }

    // MARK: Compute

    static func compute(
        year: Int,
        sessions: [CleanupLedgerSession],
        baseline: CleanupLedgerBaseline? = nil,
        calendar userCalendar: Calendar = .current,
        names: YearRecapNames = YearRecapNames()
    ) -> YearRecap {
        let calendar = CleanupLedgerCalendar.gregorian(from: userCalendar)
        let totals = CleanupYearTotals.compute(
            year: year, sessions: sessions, baseline: baseline, calendar: calendar
        )
        let ordered = CleanupLedgerSession
            .onePerClean(sessions.filter { calendar.component(.year, from: $0.date) == year })
            .sorted { $0.date < $1.date }

        var bucketBytes: [BandKind: Int64] = [:]
        var rows: [YearRecapGrouping.Row: NamedRow] = [:]
        var repeatSessions: [YearRecapGrouping.Row: Int] = [:]
        var biggest: (row: YearRecapGrouping.Row, bytes: Int64, path: String)?
        // Something removed outright (a simulator, a runtime) can be recorded by
        // more than one clean. The same path at the same size is one removal.
        var seenDirectRemovals = Set<String>()

        for session in ordered {
            var rowsThisSession = Set<YearRecapGrouping.Row>()
            for item in session.items where isRealPath(item.path) {
                let label = names.nameToday(item.label)
                if !item.movedToTrash,
                   !seenDirectRemovals.insert("\(item.path)\u{0}\(item.bytes)").inserted {
                    continue
                }
                switch session.source {
                case .uninstall:
                    bucketBytes[.apps, default: 0] += item.bytes
                case .largeFiles:
                    // A Large Files row is named after the user's own file. It
                    // counts toward the total and is never shown by name.
                    bucketBytes[.largeFiles, default: 0] += item.bytes
                case .leftovers:
                    bucketBytes[.leftovers, default: 0] += item.bytes
                    let row = names.row(for: item)
                    if row != .unnamed, item.bytes > (biggest?.bytes ?? 0) {
                        biggest = (row, item.bytes, item.path)
                        rows[row, default: NamedRow()].note(label: label)
                    }
                case .clean, .retry, .commandLineTools:
                    let row = names.row(for: item, mayBeTheUsersFile: session.source == .retry)
                    guard row != .unnamed else {
                        // The user's own file, cleaned from the main list.
                        bucketBytes[.otherCaches, default: 0] += item.bytes
                        continue
                    }
                    rows[row, default: NamedRow()].add(item, label: label)
                    rowsThisSession.insert(row)
                    if item.bytes > (biggest?.bytes ?? 0) {
                        biggest = (row, item.bytes, item.path)
                    }
                }
            }
            for row in rowsThisSession {
                repeatSessions[row, default: 0] += 1
            }
        }

        // Two rows can end up with one name. They are one thing to the reader.
        var namedBytes: [String: Int64] = [:]
        var namedPath: [String: (path: String, bytes: Int64)] = [:]
        var namedTimes: [String: Int] = [:]
        for (row, entry) in rows where entry.bytes > 0 {
            let name = entry.name(for: row)
            namedBytes[name, default: 0] += entry.bytes
            namedTimes[name, default: 0] += repeatSessions[row] ?? 0
            // The shared updates row is many apps, so it has no one icon.
            if row != .updates, let largest = entry.largest, largest.bytes > (namedPath[name]?.bytes ?? -1) {
                namedPath[name] = largest
            }
        }
        let paths = namedPath.mapValues(\.path)
        let named = namedBytes
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { Band(kind: .named, name: $0.key, bytes: $0.value, path: paths[$0.key]) }
        let bands = makeBands(bucketBytes: bucketBytes, namedBytes: namedBytes, paths: paths)
        let offenders = namedTimes
            .compactMap { name, times -> RepeatOffender? in
                let bytes = namedBytes[name] ?? 0
                guard times >= minimumRepeatCount, bytes >= minimumRepeatBytes else { return nil }
                return RepeatOffender(name: name, times: times, bytes: bytes, path: paths[name])
            }
            .sorted {
                if $0.times != $1.times { return $0.times > $1.times }
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                return $0.name < $1.name
            }

        return YearRecap(
            year: year,
            headlineBytes: totals.headlineBytes,
            cleanCount: totals.cleanCount,
            scheduledCleanCount: totals.scheduledCleanCount,
            bands: bands,
            named: named,
            freeloader: offenders.first,
            situationship: offenders.dropFirst().first,
            biggestItem: biggest.flatMap { found -> BiggestItem? in
                guard found.bytes >= minimumBiggestItemBytes, let entry = rows[found.row] else { return nil }
                return BiggestItem(
                    name: entry.name(for: found.row), bytes: found.bytes,
                    path: found.row == .updates ? nil : found.path
                )
            },
            uninstalledApps: totals.uninstalledApps.count >= minimumUninstalledApps
                ? UninstalledApps(names: totals.uninstalledApps) : nil,
            busiestDay: findBusiestDay(ordered, calendar: calendar)
        )
    }

    /// The ledger's paths are home-relative or absolute. Anything else is a row
    /// that was never a file, such as the Apple Intelligence models line.
    private static func isRealPath(_ path: String) -> Bool {
        path.hasPrefix("~/") || path.hasPrefix("/")
    }

    /// What one row of the recap adds up from: every entry of one app.
    private struct NamedRow {
        var bytes: Int64 = 0
        var largest: (path: String, bytes: Int64)?
        /// The names its entries were recorded under, and the bytes of each.
        var labels: [String: Int64] = [:]

        mutating func add(_ item: CleanupLedgerItem, label: String) {
            bytes += item.bytes
            labels[label, default: 0] += item.bytes
            if item.bytes > (largest?.bytes ?? -1) {
                largest = (item.path, item.bytes)
            }
        }

        /// A name seen without its bytes, for something that is only ever the
        /// biggest single thing.
        mutating func note(label: String) {
            labels[label, default: 0] += 0
        }

        /// An app's row takes the shortest name its entries had: "Telegram"
        /// and not "Telegram Media Cache", "Dia" and not "Arc / Dia Browser".
        func name(for row: YearRecapGrouping.Row) -> String {
            switch row {
            case .updates: return YearRecapGrouping.updatesName
            case .own(let label): return label
            case .unnamed: return ""
            case .app:
                return labels.keys.min {
                    if $0.count != $1.count { return $0.count < $1.count }
                    let (first, second) = (labels[$0] ?? 0, labels[$1] ?? 0)
                    return first != second ? first > second : $0 < $1
                } ?? ""
            }
        }
    }

    private static func makeBands(
        bucketBytes: [BandKind: Int64], namedBytes: [String: Int64], paths: [String: String] = [:]
    ) -> [Band] {
        let total = bucketBytes.values.reduce(0, +) + namedBytes.values.reduce(0, +)
        guard total > 0 else { return [] }
        let floor = Int64((Double(total) * minimumNamedBandShare).rounded())
        let ranked = namedBytes
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var bands: [Band] = []
        var other = bucketBytes[.otherCaches] ?? 0
        for (index, entry) in ranked.enumerated() {
            if index < maximumNamedBands, entry.value >= floor, entry.value > 0 {
                bands.append(Band(kind: .named, name: entry.key, bytes: entry.value, path: paths[entry.key]))
            } else {
                other += entry.value
            }
        }
        for kind in [BandKind.apps, .largeFiles, .leftovers] {
            if let bytes = bucketBytes[kind], bytes > 0 {
                bands.append(Band(kind: kind, name: "", bytes: bytes))
            }
        }
        if other > 0 {
            bands.append(Band(kind: .otherCaches, name: "", bytes: other))
        }
        return bands.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }

    private static func findBusiestDay(_ sessions: [CleanupLedgerSession], calendar: Calendar) -> BusiestDay? {
        guard sessions.count >= minimumCleansForBusiestDay else { return nil }
        var byWeekday = Array(repeating: 0, count: 7)
        var hoursByWeekday = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        var byDay: [DateComponents: (count: Int, date: Date)] = [:]
        for session in sessions {
            let parts = calendar.dateComponents([.year, .month, .day, .weekday, .hour], from: session.date)
            guard let weekday = parts.weekday, let hour = parts.hour,
                  (1...7).contains(weekday), (0..<24).contains(hour) else { continue }
            byWeekday[weekday - 1] += 1
            hoursByWeekday[weekday - 1][hour] += 1
            let day = DateComponents(year: parts.year, month: parts.month, day: parts.day)
            byDay[day] = ((byDay[day]?.count ?? 0) + 1, byDay[day]?.date ?? session.date)
        }
        // Ties go to the earlier weekday and the earlier hour, so the answer is stable.
        guard let top = byWeekday.indices.max(by: { byWeekday[$0] < byWeekday[$1] || (byWeekday[$0] == byWeekday[$1] && $0 > $1) }),
              Double(byWeekday[top]) >= Double(sessions.count) * minimumBusiestDayShare,
              let record = byDay.values.max(by: { $0.count < $1.count || ($0.count == $1.count && $0.date > $1.date) })
        else { return nil }
        let hours = hoursByWeekday[top]
        let hour = hours.indices.max { hours[$0] < hours[$1] || (hours[$0] == hours[$1] && $0 > $1) } ?? 0
        return BusiestDay(
            weekday: top + 1,
            hour: hour,
            cleansByWeekday: byWeekday,
            recordCount: record.count,
            recordDate: record.date
        )
    }
}

// MARK: - Screens

/// The fact screens between the cover and the share screen, in order. A screen
/// is left out when the year cannot support it, so a light user gets fewer.
/// Which row of the recap a cleaned thing belongs to.
///
/// The ledger records each entry under the name its row had on the day, so
/// one app turns up under several: "Telegram" and "Telegram Media Cache", or
/// "Dia" and "Arc / Dia Browser". The recap shows one row for each app.
nonisolated enum YearRecapGrouping {
    enum Row: Hashable {
        /// Everything of one app, by the brand its definitions share.
        case app(String)
        /// Every app's updater files. Their folders are named "ShipIt", which
        /// means nothing to the person reading.
        case updates
        /// Something that stands alone, under the name it was recorded with.
        case own(String)
        /// The user's own file. It counts, and is never named.
        case unnamed
    }

    static var updatesName: String { String(localized: "App updates") }

    private static let updaterSuffix = ".shipit"
    private static let updaterLabel = "shipit"
    private static let libraryFolder = "Library"
    /// The folders of a Library that hold one folder for each app. Something
    /// directly inside one of these belongs to an app, whatever it is called.
    private static let appFolders: Set<String> = [
        "Caches", "Application Support", "Containers", "Group Containers", "Logs", "Preferences",
        "Saved Application State", "WebKit", "HTTPStorages", "Cookies",
    ]
    /// The shortest folder name worth looking for inside a row's name.
    private static let shortestFolderName = 4

    /// A row's name in the language Purge is in today.
    ///
    /// The ledger keeps each entry under the name its row had on the day, in
    /// the language of the day. Someone who used Purge in Chinese for a month
    /// would otherwise meet "应用日志" in an English recap, and the same thing
    /// would be two rows.
    static func nameToday(_ label: String, bundle: Bundle = .main) -> String {
        // "Xcode Build Files in Acme" names the user's project. The recap
        // says what it is and leaves the project out.
        let english = carries(label, .buildFiles) ? buildFilesName : (englishByTranslation[label] ?? label)
        for table in translatedTables {
            let name = bundle.localizedString(forKey: english, value: english, table: table)
            if name != english { return name }
        }
        return english
    }

    /// The tables a row's name can come from, the definitions first.
    private static let translatedTables = ["Explanations", "Localizable"]
    private static let buildFilesName = "Xcode Build Files"

    /// Row names Purge builds round a folder of the user's.
    private enum UserNamed: String, CaseIterable {
        /// Before #530.
        case worktree = "Finished Worktree %@"
        case gitWorktree = "Git Worktree %@"
        case gitEntry = "Git's entry for %@"
        case buildFiles = "Xcode Build Files in %@"
    }

    private struct Translations {
        /// Every translation Purge ships, back to its English.
        var english: [String: String] = [:]
        /// What stands before and after the folder's name, in each language.
        var userNamed: [UserNamed: [(before: String, after: String)]] = [:]
    }

    private static let translations: Translations = {
        var found = Translations()
        func note(_ kind: UserNamed, _ format: String) {
            let parts = format.components(separatedBy: "%@")
            guard parts.count == 2 else { return }
            found.userNamed[kind, default: []].append((parts[0], parts[1]))
        }
        for kind in UserNamed.allCases { note(kind, kind.rawValue) }
        for localization in Bundle.main.localizations {
            for table in translatedTables {
                guard let path = Bundle.main.path(
                    forResource: table, ofType: "strings", inDirectory: nil, forLocalization: localization
                ), let strings = NSDictionary(contentsOfFile: path) as? [String: String] else { continue }
                for (key, value) in strings where value != key {
                    if let kind = UserNamed(rawValue: key) {
                        note(kind, value)
                    } else if found.english[value] == nil {
                        found.english[value] = key
                    }
                }
            }
        }
        return found
    }()

    private static var englishByTranslation: [String: String] { translations.english }

    private static func carries(_ label: String, _ kind: UserNamed) -> Bool {
        (translations.userNamed[kind] ?? []).contains { format in
            // Counting is the slow part, so only a name that fits is counted.
            label.hasPrefix(format.before) && label.hasSuffix(format.after)
                && label.count > format.before.count + format.after.count
        }
    }

    /// - Parameter mayBeTheUsersFile: The entry is a retry. A retry does not
    ///   record which list it came from, so it may be a Large File, and one
    ///   named after the very thing it removed is never shown by name.
    ///   - recorded: The name as the ledger has it, before it is put into
    ///     today's language. Whether a row is named after the thing it
    ///     removed is asked of this one: a file of the user's called "应用日志"
    ///     must not pass as "Application Logs".
    static func row(
        label: String, recorded: String? = nil, path: String, mayBeTheUsersFile: Bool = false
    ) -> Row {
        let recorded = recorded ?? label
        let components = (path as NSString).pathComponents
        let last = components.last ?? ""
        if label.lowercased() == updaterLabel || last.lowercased().hasSuffix(updaterSuffix) {
            return .updates
        }
        if mayBeTheUsersFile, recorded == last {
            return .unnamed
        }
        // Rows named after the user's own folder or branch.
        if carries(label, .worktree) || carries(label, .gitWorktree) || carries(label, .gitEntry) {
            return .unnamed
        }
        let library = components.firstIndex(of: libraryFolder)
        let inLibrary = library.map { Array(components[($0 + 1)...]) } ?? []
        // A row named after the very file or folder it removed is the user's
        // own: a film cleaned from the main list is recorded like this. Two
        // things make such a name Purge's to show: Purge has a definition for
        // it, or it is an app's own folder in the Library.
        let ownedByAnApp = inLibrary.count == 2 && appFolders.contains(inLibrary[0])
        if recorded == last, !ownedByAnApp {
            guard let key = ExplanationDatabase.definitionKey(forFolderName: recorded) else { return .unnamed }
            // Outside the Library a definition only vouches for a folder a
            // tool makes, such as `node_modules`. A file of the user's that is
            // called "Telegram" is not Telegram's.
            if library == nil, BrandIconMapping.appBrand(forDefinitionKey: key) != nil {
                return .unnamed
            }
        }
        // Outside the Library every folder on the way is one the user named.
        // A row whose name has one of them in it is naming the user's folder.
        // A hidden folder is a tool's own, and so is what it keeps inside: a
        // row such as "uv Python cpython-3.12" names the tool's folder.
        if library == nil {
            let words = Set((label + " " + recorded).split(separator: " ").map(String.init))
            let chosen = components.prefix { !$0.hasPrefix(".") }
            let namesAFolder = chosen.contains { folder in
                folder.count >= shortestFolderName
                    && ExplanationDatabase.definitionKey(forFolderName: folder) == nil
                    && (words.contains(folder)
                        || (folder.contains(" ") && (label.contains(folder) || recorded.contains(folder))))
            }
            if namesAFolder {
                return .unnamed
            }
        }
        // The app is looked for in the row's name, in what was removed, and
        // in the Library folders above it. A folder of the user's that
        // happens to be called "Code" or "docker" says nothing about an app.
        let folders = inLibrary.dropLast().reversed().filter { !BrandIconService.foldersNamingNoApp.contains($0) }
        for candidate in [last] + folders + [label] {
            guard let key = ExplanationDatabase.definitionKey(forFolderName: candidate) else { continue }
            if case .updater? = ExplanationDatabase.kind(forKey: key) {
                return .updates
            }
            if let brand = BrandIconMapping.appBrand(forDefinitionKey: key) {
                return .app(brand)
            }
        }
        return .own(label)
    }
}

/// Every name and row one reading of the ledger has asked for so far.
///
/// The same few hundred caches come back clean after clean, and working out a
/// name or a row looks it up in every language Purge ships. Kept for one reading
/// and then dropped, so no answer can outlive the language it was given in.
nonisolated final class YearRecapNames {
    private struct Entry: Hashable {
        let label: String
        let path: String
        let mayBeTheUsersFile: Bool
    }

    private var names: [String: String] = [:]
    private var rows: [Entry: YearRecapGrouping.Row] = [:]
    /// Names and rows worked out and not looked up again, for the tests.
    private(set) var workedOut = 0

    func nameToday(_ label: String) -> String {
        if let known = names[label] { return known }
        let name = YearRecapGrouping.nameToday(label)
        names[label] = name
        workedOut += 1
        return name
    }

    func row(for item: CleanupLedgerItem, mayBeTheUsersFile: Bool = false) -> YearRecapGrouping.Row {
        let entry = Entry(label: item.label, path: item.path, mayBeTheUsersFile: mayBeTheUsersFile)
        if let known = rows[entry] { return known }
        let row = YearRecapGrouping.row(
            label: nameToday(item.label), recorded: item.label, path: item.path,
            mayBeTheUsersFile: mayBeTheUsersFile
        )
        rows[entry] = row
        workedOut += 1
        return row
    }
}

nonisolated enum YearRecapFact: Equatable, Identifiable {
    case total
    case freeloader(YearRecap.RepeatOffender)
    case biggestItem(YearRecap.BiggestItem)
    case situationship(YearRecap.RepeatOffender)
    case uninstalledApps(YearRecap.UninstalledApps)
    case busiestDay(YearRecap.BusiestDay)

    var id: String {
        switch self {
        case .total: "total"
        case .freeloader: "freeloader"
        case .biggestItem: "biggestItem"
        case .situationship: "situationship"
        case .uninstalledApps: "uninstalledApps"
        case .busiestDay: "busiestDay"
        }
    }

    /// The band this screen lights on the mosaic, by band id. `nil` lights all of
    /// them, and an empty list none.
    func litBandIDs(in recap: YearRecap) -> [String]? {
        switch self {
        case .total:
            return nil
        case .freeloader(let offender), .situationship(let offender):
            return [bandID(named: offender.name, in: recap)]
        case .biggestItem(let item):
            return [bandID(named: item.name, in: recap)]
        case .uninstalledApps:
            return [YearRecap.BandKind.apps.rawValue]
        case .busiestDay:
            return []
        }
    }

    /// The repeat offender a screen is about, when it is too small for a band
    /// of its own. The mosaic then marks out its part of "Other caches", so the
    /// screen does not light a block that is mostly other things.
    func carvedOffender(in recap: YearRecap) -> YearRecap.RepeatOffender? {
        switch self {
        case .freeloader(let offender), .situationship(let offender):
            recap.bands.contains { $0.id == "named:\(offender.name)" } ? nil : offender
        case .total, .biggestItem, .uninstalledApps, .busiestDay:
            nil
        }
    }

    /// A name too small for its own band sits inside "Other caches".
    private func bandID(named name: String, in recap: YearRecap) -> String {
        let id = "named:\(name)"
        return recap.bands.contains { $0.id == id } ? id : YearRecap.BandKind.otherCaches.rawValue
    }
}

extension YearRecap {
    var facts: [YearRecapFact] {
        var facts: [YearRecapFact] = [.total]
        if let freeloader { facts.append(.freeloader(freeloader)) }
        if let biggestItem { facts.append(.biggestItem(biggestItem)) }
        if let situationship { facts.append(.situationship(situationship)) }
        if let uninstalledApps { facts.append(.uninstalledApps(uninstalledApps)) }
        if let busiestDay { facts.append(.busiestDay(busiestDay)) }
        return facts
    }
}

// MARK: - Pattern

/// The cover artwork: stripes whose widths are the user's shares, cut into rows
/// that slide sideways. Row count, heights and slides come from a seed made of
/// the year's totals, so the same year always draws the same pattern.
nonisolated struct YearRecapPattern: Equatable {
    struct Row: Equatable {
        /// Share of the pattern's height, 0 to 1.
        let height: Double
        /// How far the stripes slide, as a share of the pattern's width.
        /// Negative slides left. The stripes wrap around.
        let shift: Double
    }

    let rows: [Row]

    /// - Parameters:
    ///   - firstRowHeight: The top row's height on the same scale as the lower
    ///     rows (each 5 to 12). `nil` lets the seed pick it, as the cover does.
    ///   - shiftScale: Stretches the slides. The share card is narrower than the
    ///     cover, so it slides further to look the same.
    init(seed: UInt32, firstRowHeight: Double? = nil, shiftScale: Double = 1) {
        var state = seed
        func next() -> Double {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Double(state) / 4_294_967_296
        }
        let lowerRows = 4 + Int(next() * 4)
        // The seed's second draw is the top row's height. It is drawn even when
        // a fixed height is given, so the lower rows match the cover's.
        let drawnFirst = 40 + next() * 16
        var heights = [firstRowHeight ?? drawnFirst]
        var shifts = [0.0]
        for _ in 0..<lowerRows {
            heights.append(5 + next() * 7)
            let direction = next() < 0.5 ? -1.0 : 1.0
            shifts.append(direction * (2 + next() * 10) / 100 * shiftScale)
        }
        let total = heights.reduce(0, +)
        rows = zip(heights, shifts).map { Row(height: $0 / total, shift: $1) }
    }

    /// The band under a point in a row. `x` is a share of the pattern's width.
    static func bandIndex(atX x: Double, shift: Double, bands: [YearRecap.Band]) -> Int? {
        let total = bands.reduce(0) { $0 + Double($1.bytes) }
        guard total > 0 else { return nil }
        var position = (x - shift).truncatingRemainder(dividingBy: 1)
        if position < 0 { position += 1 }
        var edge = 0.0
        for (index, band) in bands.enumerated() {
            edge += Double(band.bytes) / total
            if position < edge { return index }
        }
        return bands.indices.last
    }
}

// MARK: - When it shows

nonisolated enum YearRecapSchedule {
    /// The recap for `year` sits in the sidebar from 1 December of that year to
    /// the end of January. After that it stays in Cleaning history.
    static func seasonalYear(on date: Date, calendar userCalendar: Calendar = .current) -> Int? {
        let calendar = CleanupLedgerCalendar.gregorian(from: userCalendar)
        let parts = calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month else { return nil }
        if month == 12 { return year }
        if month == 1 { return year - 1 }
        return nil
    }
}
