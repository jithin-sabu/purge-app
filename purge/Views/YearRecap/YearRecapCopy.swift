import Foundation

/// What one fact screen of the year recap says.
struct YearRecapFactText: Equatable {
    struct Figure: Equatable {
        let value: String
        let unit: String
    }

    /// The big number over the headline, on the screens that lead with one.
    var figure: Figure?
    /// `**` on each side marks the punchline, which is drawn in full ink and
    /// never breaks across lines.
    var headline: String
    var sub: String

    var plainHeadline: String { headline.replacingOccurrences(of: "**", with: "") }
}

/// Every line of the year recap. The lines are written per situation, never
/// per app: a name is dropped into a sentence that works for any name.
enum YearRecapCopy {
    /// The recap's name is a file name, the same in every language.
    static func title(year: Int) -> String { "\(year).zip" }

    static var tagline: String { String(localized: "A year of junk, compressed") }
    static var brand: String { "Purge" }
    /// Between the recap's name and Purge's, in the line under every screen.
    static var by: String { String(localized: "by") }
    static var address: String { "purgemac.com" }

    static func bandName(_ band: YearRecap.Band) -> String {
        switch band.kind {
        case .apps: String(localized: "Apps")
        case .largeFiles: String(localized: "Large files")
        case .leftovers: String(localized: "Leftovers")
        case .otherCaches: String(localized: "Other caches")
        case .named: band.name
        }
    }

    /// A size as a whole figure and its unit, rounded down: "627" and "GB".
    static func figure(_ bytes: Int64) -> YearRecapFactText.Figure {
        let units: [(threshold: Int64, suffix: String)] = [
            (1_000_000_000, String(localized: "GB")),
            (1_000_000, String(localized: "MB")),
        ]
        // From a terabyte up a whole number hides too much, so "1.4 TB".
        if bytes >= 1_000_000_000_000 {
            let text = formatBytesRoundedDown(bytes)
            if let space = text.lastIndex(where: { $0 == " " || $0 == "\u{00A0}" }) {
                return .init(value: String(text[..<space]), unit: String(text[text.index(after: space)...]))
            }
        }
        for unit in units where bytes >= unit.threshold {
            return .init(value: (bytes / unit.threshold).formatted(.number.grouping(.never)), unit: unit.suffix)
        }
        return .init(value: "0", unit: String(localized: "MB"))
    }

    static func size(_ bytes: Int64) -> String {
        let figure = figure(bytes)
        return "\(figure.value) \(figure.unit)"
    }

    // MARK: Fact screens

    static func text(
        for fact: YearRecapFact,
        in recap: YearRecap,
        diskBytes: Int64,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> YearRecapFactText {
        switch fact {
        case .total:
            return YearRecapFactText(
                figure: figure(recap.headlineBytes),
                headline: String(localized: "gone, and you missed **none of it.**"),
                sub: totalSub(recap, diskBytes: diskBytes, locale: locale)
            )
        case .freeloader(let offender):
            return YearRecapFactText(
                headline: String(localized: "\(clean(offender.name)) lived here **rent-free.**"),
                sub: String(localized: "Evicted \(offender.times) times, and it moved back in every time. At this point it is on the lease.")
            )
        case .biggestItem(let item):
            return YearRecapFactText(
                figure: figure(item.bytes),
                headline: String(localized: "of \(clean(item.name)), gone in **one go.**"),
                sub: String(localized: "It was the single biggest thing you threw out all year.")
            )
        case .situationship(let offender):
            var sub = String(localized: "Cleared \(offender.times) times, and back every time.")
            if recap.scheduledCleanCount == 0 {
                sub += " " + String(localized: "You also did all \(recap.cleanCount) cleans by hand. There is a setting for that.")
            }
            return YearRecapFactText(
                headline: String(localized: "You and \(clean(offender.name)) are in a **situationship.**"),
                sub: sub
            )
        case .uninstalledApps(let apps):
            return YearRecapFactText(
                headline: String(localized: "\(apps.count) apps did not make it **to \(String(recap.year + 1)).**"),
                sub: String(localized: "It is not you. It is them.")
            )
        case .busiestDay(let day):
            return YearRecapFactText(
                headline: dayHeadline(day, calendar: calendar, locale: locale),
                sub: daySub(day, calendar: calendar, locale: locale)
            )
        }
    }

    /// "and 55 more.", after the names the apps screen strikes out.
    static func moreApps(_ count: Int) -> String {
        String(localized: "and \(count) more.")
    }

    private static func totalSub(_ recap: YearRecap, diskBytes: Int64, locale: Locale) -> String {
        let share = diskBytes > 0 ? Double(recap.headlineBytes) / Double(diskBytes) : 0
        if share >= 1 {
            return String(localized: "This Mac only holds \(size(diskBytes)). You threw out the whole disk, and then some. It grows back.")
        }
        if share >= 0.25 {
            let percent = share.formatted(.percent.precision(.fractionLength(0)).locale(locale))
            return String(localized: "That is \(percent) of this Mac's \(size(diskBytes)) disk. It grows back.")
        }
        return String(localized: "\(recap.cleanCount) cleans, start to finish. It grows back.")
    }

    private static func dayHeadline(_ day: YearRecap.BusiestDay, calendar: Calendar, locale: Locale) -> String {
        let weekday = weekdayName(day.weekday, calendar: calendar, locale: locale)
        // "9 AM" stays on one line: a time cut after its number reads wrong.
        var time = hourText(day.hour, calendar: calendar, locale: locale)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
            .replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
        // Chinese and Japanese write it with no space, as "午後7時", so a word
        // joiner between its characters does the same there.
        if time.unicodeScalars.contains(where: \.properties.isIdeographic) {
            time = time.map(String.init).joined(separator: "\u{2060}")
        }
        let isWeekend = day.weekday == 1 || day.weekday == 7
        switch day.hour {
        case 5..<9:
            return String(localized: "\(weekday), \(time). Before **coffee?**")
        case 9..<12:
            return isWeekend
                ? String(localized: "\(weekday), \(time). Other people have **brunch.**")
                : String(localized: "\(weekday), \(time). Procrastinating **already?**")
        case 12..<17:
            return String(localized: "\(weekday), \(time). A lunch break, **well spent.**")
        case 17..<22:
            return String(localized: "\(weekday), \(time). Other people have **plans.**")
        default:
            return String(localized: "\(weekday), \(time). Other people are **asleep.**")
        }
    }

    private static func daySub(_ day: YearRecap.BusiestDay, calendar: Calendar, locale: Locale) -> String {
        let weekday = weekdayName(day.weekday, calendar: calendar, locale: locale)
        var sub = String(localized: "\(day.cleansOnWeekday) of your cleans happened on a \(weekday).")
        if day.recordCount >= 3 {
            let date = day.recordDate.formatted(
                Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
            )
            sub += " " + String(localized: "Your record is \(day.recordCount) cleans in one day, on \(date). We are not asking.")
        }
        return sub
    }

    static func weekdayName(_ weekday: Int, calendar: Calendar, locale: Locale) -> String {
        var calendar = calendar
        calendar.locale = locale
        let symbols = calendar.standaloneWeekdaySymbols
        guard symbols.indices.contains(weekday - 1) else { return "" }
        return symbols[weekday - 1].capitalized(with: locale)
    }

    static func shortWeekdayName(_ weekday: Int, calendar: Calendar, locale: Locale) -> String {
        var calendar = calendar
        calendar.locale = locale
        let symbols = calendar.shortStandaloneWeekdaySymbols
        guard symbols.indices.contains(weekday - 1) else { return "" }
        return symbols[weekday - 1].uppercased(with: locale)
    }

    private static func hourText(_ hour: Int, calendar: Calendar, locale: Locale) -> String {
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour)) ?? Date()
        // The gap before "AM" is a narrow no-break space, which the pixel face
        // has no glyph for.
        return date.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour()
        )
        .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// A row name with the emphasis marker taken out, so a name can't cut a
    /// headline in two.
    private static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: "*", with: "")
    }

    // MARK: Thank-you

    /// The note before the share screen, in the year Purge came out.
    static var thanksHeadline: String { String(localized: "You were one of Purge's **first-year users.**") }
    static var thanksStory: String {
        String(localized: "Purge was not a finished product when it came out this year. You used it anyway with all the rough edges.")
    }
    static var thanksClosing: String {
        String(localized: "Thank you for trusting it with your Mac, and for staying. There will only ever be one first year!")
    }
    /// A name, signed the same in every language.
    static var signature: String { "Jithin" }

    // MARK: Share

    static func shareCaption(year: Int) -> String {
        String(localized: "of junk, cleared with Purge in \(String(year)).")
    }

    /// Under the total on the card that lists the biggest things.
    static func topCaption(year: Int) -> String {
        String(localized: "of junk, cleared with Purge in \(String(year)). The biggest:")
    }

    /// The names of the two cards, under their small pictures.
    static var totalCardName: String { String(localized: "Total") }
    static func topCardName(_ count: Int) -> String { String(localized: "Top \(count)") }

    /// The line X's compose page opens with. It never spells out the recap's
    /// file name: X turns "2026.zip" into a link to a website of that name.
    static func postText(_ recap: YearRecap) -> String {
        // The year by number: the recap can be posted the January after.
        String(localized: "Cleared \(size(recap.headlineBytes)) of junk off my Mac in \(String(recap.year)) with Purge.")
    }

    // MARK: Reading

    /// How long to leave `text` on screen so it can be read without hurry. It
    /// counts words the way the language does, so a sentence with no spaces
    /// between its words, as in Chinese, is still counted word by word.
    static func readingTime(_ text: String) -> Double {
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            words += 1
        }
        let time = AppStyle.Recap.readingLeadIn + Double(words) * AppStyle.Recap.readingPerWord
        return min(AppStyle.Recap.readingLongest, max(AppStyle.Recap.readingShortest, time))
    }

    // MARK: Wrapping

    /// Ties a sentence's last two words together, so the last line is never one
    /// word alone.
    static func gluingLastWords(_ text: String) -> String {
        guard let space = text.lastIndex(of: " "),
              text[..<space].contains(" ") else { return text }
        var glued = text
        glued.replaceSubrange(space...space, with: "\u{00A0}")
        return glued
    }
}
