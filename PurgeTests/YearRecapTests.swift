import UniformTypeIdentifiers
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Purge

@MainActor
@Suite("Year recap (2026.zip)")
struct YearRecapTests {
    // MARK: - Fixtures

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private static let english = Locale(identifier: "en_US")
    /// The way the language the tests run in is written, since a picture drawn
    /// off screen does not pick it up from the app.
    private static var direction: LayoutDirection {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale.Language(identifier: language).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }
    private static let gigabyte: Int64 = 1_000_000_000

    private static func date(_ month: Int, _ day: Int, hour: Int = 11, minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func item(_ label: String, _ bytes: Int64, path: String? = nil, trashed: Bool = true) -> CleanupLedgerItem {
        CleanupLedgerItem(path: path ?? "~/Library/Caches/\(label)", bytes: bytes, label: label, movedToTrash: trashed)
    }

    private static func session(
        _ date: Date,
        source: CleanupSource = .clean,
        trigger: CleanupTrigger = .manual,
        _ items: [CleanupLedgerItem]
    ) -> CleanupLedgerSession {
        CleanupLedgerSession(
            id: UUID(),
            date: date,
            trigger: trigger,
            source: source,
            bytesMovedToTrash: items.filter(\.movedToTrash).reduce(0) { $0 + $1.bytes },
            bytesRemovedDirectly: items.filter { !$0.movedToTrash }.reduce(0) { $0 + $1.bytes },
            bytesReclaimedOnVolume: nil,
            skippedForSafetyCount: 0,
            failedCount: 0,
            importedFromHistory: false,
            items: items
        )
    }

    /// The first `count` dates in 2026 that fall on `weekday` (1 is Sunday),
    /// from June on.
    private static func dates(weekday: Int, count: Int, hour: Int) -> [Date] {
        var found: [Date] = []
        var day = date(6, 1, hour: hour)
        while found.count < count {
            if utc.component(.weekday, from: day) == weekday { found.append(day) }
            day = utc.date(byAdding: .day, value: 1, to: day)!
        }
        return found
    }

    /// A heavy year: 152 cleans, most on Saturday mornings, with a clear
    /// freeloader, a runner-up, one big item and a run of uninstalls.
    private static func heavyYear() -> [CleanupLedgerSession] {
        var when: [Date] = []
        // Twenty cleans on one Saturday, 12 September, and 32 more Saturdays' worth.
        when += (0..<20).map { date(9, 12, hour: 11, minute: $0) }
        when += dates(weekday: 7, count: 17, hour: 11)
            .filter { utc.dateComponents([.month, .day], from: $0) != DateComponents(month: 9, day: 12) }
            .flatMap { [$0, $0.addingTimeInterval(600)] }
        for (weekday, count) in [(2, 14), (3, 11), (4, 15), (5, 21), (6, 29), (1, 10)] {
            let days = dates(weekday: weekday, count: count, hour: 15)
            when += days.enumerated().map { $1.addingTimeInterval(Double($0)) }
        }
        when.sort()

        var sessions: [CleanupLedgerSession] = []
        for (index, day) in when.prefix(148).enumerated() {
            var items: [CleanupLedgerItem] = [item("Cache \(index % 40)", 550_000_000)]
            if index < 31 { items.append(item("Xcode", 1_260_000_000, path: "~/Library/Developer/Xcode/DerivedData")) }
            if index >= 40, index < 62 { items.append(item("Cursor", 640_000_000)) }
            if index == 70 { items.append(item("Telegram", 15 * gigabyte)) }
            if index >= 71, index < 75 { items.append(item("Telegram", 3 * gigabyte)) }
            if index >= 80, index < 84 { items.append(item("Dia", 9_250_000_000)) }
            if index >= 90, index < 94 { items.append(item("Arc", 7_750_000_000)) }
            if index >= 100, index < 104 { items.append(item("Build files", 5_500_000_000)) }
            if index >= 110, index < 113 { items.append(item("ShipIt", 6 * gigabyte)) }
            sessions.append(session(day, items))
        }
        // Runtimes are removed outright, and the same one is recorded twice.
        let runtime = item("Runtimes", 18 * gigabyte, path: "/Library/Developer/CoreSimulator/Volumes/iOS_23A", trashed: false)
        sessions.append(session(when[148], [runtime]))
        sessions.append(session(when[149], [runtime]))
        sessions.append(session(when[150], source: .largeFiles, [
            item("holiday-2019.mov", 20 * gigabyte, path: "~/Movies/holiday-2019.mov"),
        ]))
        let appNames = ["Chrome", "Teams", "Loom", "ChatGPT", "Grammarly", "Android Studio"]
            + (7...61).map { "App \($0)" }
        sessions.append(session(when[151], source: .uninstall, appNames.map {
            item($0, 1_065_000_000, path: "/Applications/\($0).app")
        }))
        sessions.append(session(date(11, 2, hour: 9), source: .leftovers, [item("Sketch", 17 * gigabyte)]))
        return sessions
    }

    private static func heavyRecap() -> YearRecap {
        YearRecap.compute(year: 2026, sessions: heavyYear(), calendar: utc)
    }

    /// Just over the line: twelve cleans, one thing cleaned eight times.
    private static func lightYear() -> [CleanupLedgerSession] {
        (0..<12).map { index in
            var items = [item("Other \(index)", 750_000_000)]
            if index < 8 { items.append(item("Chrome", 750_000_000)) }
            return session(date(3 + index % 9, 1 + index, hour: 8 + index), items)
        }
    }

    // MARK: - Who gets a recap

    @Test
    func aThinYearGetsNoRecap() {
        let few = (0..<9).map { Self.session(Self.date(4, 1 + $0), [Self.item("Xcode", 2 * Self.gigabyte)]) }
        #expect(!YearRecap.compute(year: 2026, sessions: few, calendar: Self.utc).isEligible)

        let small = (0..<30).map { Self.session(Self.date(4, 1 + $0 % 28), [Self.item("Xcode", 100_000_000)]) }
        #expect(!YearRecap.compute(year: 2026, sessions: small, calendar: Self.utc).isEligible)

        #expect(YearRecap.compute(year: 2026, sessions: Self.lightYear(), calendar: Self.utc).isEligible)
    }

    @Test
    func theFileSitsInTheSidebarFromDecemberToJanuary() {
        func year(_ year: Int, _ month: Int, _ day: Int) -> Int? {
            let date = Self.utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
            return YearRecapSchedule.seasonalYear(on: date, calendar: Self.utc)
        }
        #expect(year(2026, 11, 30) == nil)
        #expect(year(2026, 12, 1) == 2026)
        #expect(year(2026, 12, 31) == 2026)
        #expect(year(2027, 1, 31) == 2026)
        #expect(year(2027, 2, 1) == nil)
    }

    @Test
    func aFileSentAwayFromTheSidebarStaysAwayAndStaysInHistory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YearRecapTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = try Self.lightYear().map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try lines.joined(separator: "\n").appending("\n")
            .write(to: directory.appendingPathComponent("2026.jsonl"), atomically: true, encoding: .utf8)

        let throwaway = ThrowawayDefaults()
        defer { throwaway.remove() }
        let ledger = CleanupLedgerStore(directory: directory, calendar: Self.utc)
        let december = Self.utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
        func makeStore() -> YearRecapStore {
            YearRecapStore(ledger: ledger, lifetimeBytes: { 0 }, defaults: throwaway.defaults, isEnabled: true)
        }

        let store = makeStore()
        await store.refresh()
        let recap = try #require(store.seasonalRecap(on: december, calendar: Self.utc))
        store.dismissFromSidebar(recap)
        #expect(store.seasonalRecap(on: december, calendar: Self.utc) == nil)
        #expect(store.allRecaps.map(\.year) == [2026])

        // It stays away after a relaunch.
        let relaunched = makeStore()
        await relaunched.refresh()
        #expect(relaunched.seasonalRecap(on: december, calendar: Self.utc) == nil)
        #expect(relaunched.allRecaps.map(\.year) == [2026])
    }

    // MARK: - What it shows

    @Test
    func theHeadlineIsEverythingClearedInTheYear() {
        let sessions = Self.heavyYear()
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(recap.headlineBytes == sessions.reduce(0) { $0 + $1.bytesCleared })
        #expect(recap.cleanCount == 153)
    }

    @Test
    func theFirstYearLeadsWithTheLifetimeFigureAboutShows() {
        let recap = Self.heavyRecap()
        let led = recap.leading(with: 725_344_029_334)
        #expect(led.headlineBytes == 725_344_029_334)
        #expect(YearRecapCopy.figure(led.headlineBytes).value == "725")
        // Only the lead changes.
        #expect(led.bands == recap.bands)
        #expect(led.facts == recap.facts)
        #expect(YearRecap.firstYear(calendar: Self.utc) == 2026)
    }

    @Test
    func aLargeFileIsCountedAndNeverNamed() {
        let recap = Self.heavyRecap()
        #expect(recap.bands.contains { $0.kind == .largeFiles && $0.bytes == 20 * Self.gigabyte })
        #expect(!recap.bands.contains { $0.name.contains("holiday") })
        // It is the biggest single item of the year, and still not the one shown.
        #expect(recap.biggestItem?.name == "Runtimes")
        #expect(recap.biggestItem?.bytes == 18 * Self.gigabyte)
    }

    @Test
    func aRowThatWasNeverAFileIsLeftOut() {
        var sessions = Self.lightYear()
        sessions.append(Self.session(Self.date(5, 5), [
            Self.item("Apple Intelligence", 40 * Self.gigabyte, path: "Apple Intelligence models"),
        ]))
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(!recap.bands.contains { $0.name == "Apple Intelligence" })
        #expect(recap.biggestItem == nil)
    }

    @Test
    func somethingRemovedOutrightCountsOnce() {
        let runtimes = Self.heavyRecap().bands.first { $0.name == "Runtimes" }
        #expect(runtimes?.bytes == 18 * Self.gigabyte)
    }

    @Test
    func bandsAreLargestFirstAndSmallNamesFoldIntoOtherCaches() {
        let recap = Self.heavyRecap()
        #expect(recap.bands.map(\.bytes) == recap.bands.map(\.bytes).sorted(by: >))
        #expect(recap.bands.filter { $0.kind == .named }.count <= YearRecap.maximumNamedBands)
        #expect(recap.bands.contains { $0.kind == .otherCaches })
        #expect(!recap.bands.contains { $0.name.hasPrefix("Cache ") })
        #expect(recap.bands.first { $0.kind == .apps }?.bytes == Int64(61) * 1_065_000_000)
        // Every band has a colour of its own.
        let fills = recap.bands.compactMap { band -> String? in
            guard let color = NSColor(recap.bandColor(band).fill).usingColorSpace(.sRGB) else { return nil }
            return String(format: "%.3f %.3f %.3f", color.redComponent, color.greenComponent, color.blueComponent)
        }
        #expect(fills.count == recap.bands.count)
        #expect(Set(fills).count == fills.count)
    }

    @Test
    func theMostRepeatedItemIsTheFreeloaderAndTheNextIsTheSituationship() {
        let recap = Self.heavyRecap()
        #expect(recap.freeloader?.name == "Xcode")
        #expect(recap.freeloader?.times == 31)
        #expect(recap.freeloader?.bytes == Int64(31) * 1_260_000_000)
        // It carries a path for finding its icon, which is never shown.
        #expect(recap.freeloader?.path?.isEmpty == false)
        #expect(recap.situationship?.name == "Cursor")
        #expect(recap.situationship?.times == 22)
    }

    @Test
    func uninstalledAppsKeepTheirOrder() {
        let apps = Self.heavyRecap().uninstalledApps
        #expect(apps?.count == 61)
        #expect(apps?.names.prefix(3) == ["Chrome", "Teams", "Loom"])
    }

    @Test
    func theBusiestDayIsTheWeekdayWithTheMostCleans() throws {
        let day = try #require(Self.heavyRecap().busiestDay)
        #expect(day.weekday == 7)
        #expect(day.hour == 11)
        #expect(day.cleansOnWeekday == 52)
        #expect(day.recordCount == 20)
        #expect(Self.utc.dateComponents([.month, .day], from: day.recordDate) == DateComponents(month: 9, day: 12))
    }

    @Test
    func aLightYearShowsOnlyWhatItCanSupport() {
        let recap = YearRecap.compute(year: 2026, sessions: Self.lightYear(), calendar: Self.utc)
        #expect(recap.facts.map(\.id) == ["total", "freeloader"])
        #expect(Self.heavyRecap().facts.map(\.id) == [
            "total", "freeloader", "biggestItem", "situationship", "uninstalledApps", "busiestDay",
        ])
    }

    @Test
    func aFactLightsItsOwnBand() {
        let recap = Self.heavyRecap()
        #expect(YearRecapFact.total.litBandIDs(in: recap) == nil)
        #expect(YearRecapFact.freeloader(recap.freeloader!).litBandIDs(in: recap) == ["named:Xcode"])
        #expect(YearRecapFact.uninstalledApps(recap.uninstalledApps!).litBandIDs(in: recap) == ["apps"])
        // A name with no band of its own sits inside Other caches.
        let small = YearRecap.RepeatOffender(name: "Cache 3", times: 9, bytes: 600_000_000)
        #expect(YearRecapFact.freeloader(small).litBandIDs(in: recap) == ["otherCaches"])
    }

    // MARK: - Pattern

    @Test
    func theSameYearAlwaysDrawsTheSamePattern() {
        let recap = Self.heavyRecap()
        let first = YearRecapPattern(seed: recap.patternSeed)
        #expect(first == YearRecapPattern(seed: recap.patternSeed))
        #expect(first != YearRecapPattern(seed: recap.patternSeed &+ 1))
        #expect((5...8).contains(first.rows.count))
        #expect(abs(first.rows.reduce(0) { $0 + $1.height } - 1) < 0.000_001)
        #expect(first.rows.first?.shift == 0)
        // The card's lower rows are the cover's, under a top row of its own.
        let card = YearRecapPattern(seed: recap.patternSeed, firstRowHeight: 40, shiftScale: 2)
        #expect(card.rows.count == first.rows.count)
        #expect(zip(card.rows, first.rows).dropFirst().allSatisfy { abs($0.shift - $1.shift * 2) < 0.000_001 })
    }

    @Test
    func aPointInARowFindsItsBandEvenWhenTheRowHasSlid() {
        let bands = [
            YearRecap.Band(kind: .apps, name: "", bytes: 60),
            YearRecap.Band(kind: .named, name: "Xcode", bytes: 40),
        ]
        #expect(YearRecapPattern.bandIndex(atX: 0.1, shift: 0, bands: bands) == 0)
        #expect(YearRecapPattern.bandIndex(atX: 0.7, shift: 0, bands: bands) == 1)
        // Slid right by 30%: the second band wraps round to the left edge.
        #expect(YearRecapPattern.bandIndex(atX: 0.1, shift: 0.3, bands: bands) == 1)
        #expect(YearRecapPattern.bandIndex(atX: 0.4, shift: 0.3, bands: bands) == 0)
        #expect(YearRecapPattern.bandIndex(atX: 0.5, shift: -0.2, bands: bands) == 1)
        #expect(YearRecapPattern.bandIndex(atX: 0.5, shift: 0, bands: []) == nil)
    }

    // MARK: - Words

    @Test
    func aSizeIsAWholeFigureRoundedDown() {
        #expect(YearRecapCopy.figure(627_900_000_000).value == "627")
        #expect(YearRecapCopy.figure(15_000_000_000).value == "15")
        #expect(YearRecapCopy.figure(750_000_000).value == "750")
    }

    @Test
    func theLastTwoWordsOfASentenceStayTogether() {
        #expect(YearRecapCopy.gluingLastWords("It grows back.") == "It grows\u{00A0}back.")
        #expect(YearRecapCopy.gluingLastWords("Done") == "Done")
        #expect(YearRecapCopy.gluingLastWords("Two words") == "Two words")
    }

    @Test
    func thePunchlineNeverBreaksAndTheLastLineIsNeverAStub() {
        let font = NSFont.systemFont(ofSize: 54, weight: .semibold)
        let small = NSFont.systemFont(ofSize: 44, weight: .semibold)
        let names = ["Arc", "Xcode", "Chrome", "Microsoft Teams", "Final Cut Pro", "Visual Studio Code",
                     "JetBrains Toolbox", "Adobe Creative Cloud", "Google Chrome Canary"]
        let templates = [
            "%@ lived here **rent-free.**",
            "You and %@ are in a **situationship.**",
            "of %@, gone in **one go.**",
            "Saturday, 11 AM. Other people have **brunch.**",
        ]
        for name in names {
            for template in templates {
                let marked = template.replacingOccurrences(of: "%@", with: name)
                let result = YearRecapLineBreaker.lines(
                    marked, font: font, tracking: -1.6, smallFont: small, smallTracking: -1.3,
                    width: 423, maxLines: AppStyle.Recap.headlineMaxLines
                )
                let lines = result.lines.map { $0.map(\.text).joined() }
                #expect(!lines.isEmpty, "\(marked)")
                // The punchline is on one line.
                #expect(result.lines.filter { $0.contains(where: \.isPunchline) }.count == 1, "\(marked): \(lines)")
                // Nothing is lost or repeated.
                let plain = YearRecapLineBreaker.pieces(marked).map(\.text).joined()
                #expect(lines.joined(separator: " ").replacingOccurrences(of: " ", with: "")
                    == plain.replacingOccurrences(of: " ", with: ""), "\(marked)")
                // The last line is at least a third of the widest.
                if lines.count > 1 {
                    let used = result.usesSmallSize ? small : font
                    let widths = lines.map { ($0 as NSString).size(withAttributes: [.font: used]).width }
                    #expect(widths.last! >= widths.max()! * 0.34, "\(marked): \(lines)")
                }
            }
        }
    }

    /// Japanese writes no spaces and mixes kana with Chinese characters. Unicode
    /// counts only the characters as ideographs, so a punchline or a line made
    /// of kana has to be handled by name.
    @Test
    func japaneseBreaksBetweenKanaAndKeepsThePunchlineWhole() {
        let font = NSFont.systemFont(ofSize: 54, weight: .semibold)
        for punchline in ["一度に一掃。", "コーヒーより先に？", "ありがとう。"] {
            let marked = "ひとつのとてもおおきなファイルを**\(punchline)**"
            let lines = YearRecapLineBreaker.balanced(
                YearRecapLineBreaker.pieces(marked), font: font, tracking: 0, width: 520
            )
            #expect(lines.count > 1, "\(marked)")
            #expect(lines.filter { $0.contains(where: \.isPunchline) }.count == 1, "\(marked): \(lines)")
            // Evened out, which stops working when kana counts as an unbreakable word.
            let widths = lines.map { line in
                (line.map(\.text).joined() as NSString).size(withAttributes: [.font: font]).width
            }
            #expect(widths.last! >= widths.max()! * 0.34, "\(marked): \(lines)")
        }
    }

    /// One joined phrase once made the whole sentence count as a single word, so
    /// every Japanese or Chinese headline of two lines was set at the small size.
    @Test
    func aJoinedPhraseDoesNotShrinkTheWholeHeadline() {
        let font = NSFont.systemFont(ofSize: 54, weight: .semibold)
        let small = NSFont.systemFont(ofSize: 40, weight: .semibold)
        func usesSmallSize(_ marked: String, maxLines: Int = 3) -> Bool {
            YearRecapLineBreaker.lines(
                marked, font: font, tracking: 0, smallFont: small, smallTracking: 0, width: 520, maxLines: maxLines
            ).usesSmallSize
        }
        #expect(!usesSmallSize("ひとつの大きなファイルを**一度に一掃。**"))
        #expect(!usesSmallSize("キャッシュはいつでも戻ってきます。"))
        #expect(!usesSmallSize("一个很大的文件夹被**一次清空。**"))
        // Still small when the punchline itself, or a Latin word, is too wide.
        #expect(usesSmallSize("ファイルを**ひとつの大きなファイルを一度に一掃。**"))
        #expect(usesSmallSize("これはProcrastinatinglyLongWordです。"))
    }

    /// "午後7時" has no space to hold it together, so it could break after the 7.
    @Test
    func aJapaneseTimeStaysOnOneLine() throws {
        let recap = Self.heavyRecap()
        let fact = try #require(recap.facts.first { if case .busiestDay = $0 { true } else { false } })
        func headline(_ locale: Locale) -> String {
            YearRecapCopy.text(for: fact, in: recap, diskBytes: 0, calendar: Self.utc, locale: locale).headline
        }
        let hour = try #require(headline(Locale(identifier: "ja_JP")).components(separatedBy: ", ").dropFirst().first?
            .components(separatedBy: ".").first)
        #expect(hour.contains("時"))
        // A joiner between every two characters, so no line can end inside it.
        let plain = hour.replacingOccurrences(of: "\u{2060}", with: "")
        #expect(hour == plain.map(String.init).joined(separator: "\u{2060}"))
        #expect(!headline(Self.english).contains("\u{2060}"))
    }

    /// "キャッシュ" once broke into "キ" and "ャッシュ".
    @Test
    func noJapaneseLineStartsWithASmallKana() {
        let font = NSFont.systemFont(ofSize: 54, weight: .semibold)
        for width in stride(from: CGFloat(240), through: 480, by: 20) {
            let lines = YearRecapLineBreaker.balanced(
                YearRecapLineBreaker.pieces("Clangモジュールキャッシュとは**腐れ縁。**"), font: font, tracking: 0, width: width
            ).map { $0.map(\.text).joined().replacingOccurrences(of: "\u{2060}", with: "") }
            #expect(lines.allSatisfy { !"ャッュー".contains($0.first!) }, "\(width): \(lines)")
        }
    }

    @Test
    func aHeadlineTypesInWithoutMovingItsLines() {
        let lines: [[YearRecapLineBreaker.Piece]] = [
            [.init(text: "Xcode lived", isPunchline: false)],
            [.init(text: "here ", isPunchline: false), .init(text: "rent-free.", isPunchline: true)],
        ]
        func text(_ reveal: Double, shown: Bool) -> String {
            YearRecapHeadline.splitting(lines, shownCharacters: reveal)
                .flatMap { $0 }.filter { $0.isShown == shown }.map(\.text).joined()
        }
        #expect(text(0, shown: true).isEmpty)
        #expect(text(1, shown: false).isEmpty)
        #expect(text(1, shown: true) == "Xcode livedhere rent-free.")
        // Half way: the first half is shown and the rest is still set, unseen.
        #expect(text(0.5, shown: true) == "Xcode livedhe")
        #expect(text(0.5, shown: false) == "re rent-free.")
        // Every line keeps all of its characters at every step.
        for step in 0...10 {
            let split = YearRecapHeadline.splitting(lines, shownCharacters: Double(step) / 10)
            #expect(split.map { $0.map(\.text).joined() } == ["Xcode lived", "here rent-free."])
        }
    }

    @Test
    func aHeadlineTooLongForFourLinesDropsASize() {
        let font = NSFont.systemFont(ofSize: 54, weight: .semibold)
        let small = NSFont.systemFont(ofSize: 30, weight: .semibold)
        let long = "You and the Extremely Long Application Name Helper Renderer are in a **situationship.**"
        let result = YearRecapLineBreaker.lines(
            long, font: font, tracking: 0, smallFont: small, smallTracking: 0, width: 423, maxLines: 4
        )
        #expect(result.usesSmallSize)
        let short = YearRecapLineBreaker.lines(
            "Arc lived here **rent-free.**", font: font, tracking: 0, smallFont: small, smallTracking: 0,
            width: 423, maxLines: 4
        )
        #expect(!short.usesSmallSize)
    }

    @Test
    func evenLinesNeverCutAWordInTwo() {
        AppFonts.register()
        let metrics = AppStyle.Recap.Metrics(width: AppStyle.Recap.sheetWidth)
        let font = AppFonts.pixelNSFont(size: metrics.headline.size, localization: nil)
        let lines = YearRecapLineBreaker.balanced(
            YearRecapLineBreaker.pieces("Wednesday, 9 AM. Procrastinating **already?**"),
            font: font, tracking: metrics.headline.tracking, width: metrics.textWidth
        )
        #expect(lines.map { $0.map(\.text).joined() }.contains { $0.contains("Procrastinating") })
    }

    @Test
    func everyFactHasItsWords() {
        let recap = Self.heavyRecap()
        for fact in recap.facts {
            let text = YearRecapCopy.text(
                for: fact, in: recap, diskBytes: 494_400_000_000, calendar: Self.utc, locale: Self.english
            )
            #expect(text.headline.components(separatedBy: "**").count == 3, "\(fact.id)")
            #expect(!text.sub.isEmpty, "\(fact.id)")
        }
        let total = YearRecapCopy.text(for: .total, in: recap, diskBytes: 494_400_000_000, locale: Self.english)
        #expect(total.figure?.unit == "GB")
        #expect(total.sub.contains("494"))
    }

    // MARK: - Pictures

    @Test
    func anOffenderWithoutABandIsMarkedOutInsideOtherCaches() throws {
        let recap = Self.heavyRecap()
        // One with a band of its own lights that band and nothing is marked out.
        let banded = try #require(recap.situationship)
        #expect(recap.bands.contains { $0.kind == .named && $0.name == banded.name })
        #expect(YearRecapFact.situationship(banded).carvedOffender(in: recap) == nil)
        let small = YearRecap.RepeatOffender(name: "Tiny", times: 9, bytes: 600_000_000)
        #expect(YearRecapFact.situationship(small).carvedOffender(in: recap) == small)
        #expect(YearRecapFact.freeloader(small).carvedOffender(in: recap) == small)
        #expect(YearRecapFact.total.carvedOffender(in: recap) == nil)
    }

    @Test
    func theFirstCountNeverGoesBackwardsAndEndsOnTheTotal() {
        for total in [0.0, 3, 12, 60, 725, 1900] {
            let pacing = YearRecapCountPacing(total: total)
            var previous = 0.0
            for step in 0...600 {
                let value = pacing.value(at: pacing.duration * Double(step) / 600)
                #expect(value >= previous, "\(total) at \(step)")
                #expect(value <= total)
                previous = value
            }
            #expect(previous == total)
        }
        // The last five numbers come one at a time, each waiting longer.
        let pacing = YearRecapCountPacing(total: 725)
        let beats = AppStyle.Recap.coverCountBeats
        #expect(beats == beats.sorted())
        var time = pacing.duration
        for (back, beat) in beats.reversed().enumerated() {
            #expect(pacing.value(at: time - beat / 2) == 725 - Double(back + 1))
            time -= beat
        }
        // A small total starts fast: it is halfway in the first fifth of its time.
        let small = YearRecapCountPacing(total: 15)
        #expect(small.value(at: small.duration * 0.2) >= 7)
        #expect(small.duration < 2.5)
        // The slowing starts at 360, about midway.
        #expect(abs(pacing.value(at: AppStyle.Recap.coverCountSteadyDuration) - 360) < 0.001)
    }

    @Test
    func theMosaicFillsLargestFirstAndEndsFull() {
        let recap = Self.heavyRecap()
        let schedule = YearRecapFillSchedule(recap: recap, pacing: YearRecapCountPacing(total: 725))
        #expect(schedule.fills(at: 0).values.allSatisfy { $0 == 0 })
        #expect(schedule.fills(at: schedule.duration).values.allSatisfy { $0 == 1 })
        // Never emptier later, and a larger band is never behind a smaller one.
        var previous = schedule.fills(at: 0)
        for step in 1...200 {
            let fills = schedule.fills(at: schedule.duration * Double(step) / 200)
            for band in recap.bands {
                #expect((fills[band.id] ?? 0) >= (previous[band.id] ?? 0))
            }
            for (larger, smaller) in zip(recap.bands, recap.bands.dropFirst()) {
                #expect((fills[larger.id] ?? 0) >= (fills[smaller.id] ?? 0))
            }
            previous = fills
        }
        #expect(YearRecapFillSchedule.eased(0) == 0)
        #expect(YearRecapFillSchedule.eased(1) == 1)
        #expect(YearRecapFillSchedule.eased(0.25) < 0.25)
        #expect(YearRecapFillSchedule.eased(0.75) > 0.75)
    }

    @Test
    func theCoverLabelRetypesFromOneNameToTheNext() {
        let retyped = YearRecapCoverTip.retyped
        #expect(retyped("Arc", "Dia", 0) == "Arc")
        #expect(retyped("Arc", "Dia", 0.5) == "")
        #expect(retyped("Arc", "Dia", 1) == "Dia")
        // What the two names share is never deleted.
        for step in 0...20 {
            #expect(retyped("Xcode", "Xcode Build Files", Double(step) / 20).hasPrefix("Xcode"))
        }
        // Deleting first, then typing: the old name's letters, then the new one's.
        #expect(retyped("Telegram", "Apps", 0.25) == "Teleg")
        #expect(retyped("Telegram", "Apps", 0.75) == "A")
        #expect(retyped("Same", "Same", 0.3) == "Same")
    }

    @Test
    func aScreenWaitsLongerTheMoreThereIsToRead() {
        let short = YearRecapCopy.readingTime("Gone for good.")
        let long = YearRecapCopy.readingTime("It was the single biggest thing you threw out all year.")
        #expect(short == AppStyle.Recap.readingShortest)
        #expect(long > short)
        #expect(abs(long - (AppStyle.Recap.readingLeadIn + 11 * AppStyle.Recap.readingPerWord)) < 0.001)
        // Never longer than the longest, however much there is.
        #expect(YearRecapCopy.readingTime(String(repeating: "word ", count: 200)) == AppStyle.Recap.readingLongest)
        // Chinese has no spaces, and is still counted word by word.
        #expect(YearRecapCopy.readingTime("谢谢你放心把 Mac 交给它，也谢谢你一直都在。第一年，只此一次。") > AppStyle.Recap.readingShortest)
    }

    @Test
    func thePostCarriesItsTextAndPurgesWebsite() throws {
        let url = try #require(YearRecapShareImage.postURL(text: "Cleared 725 GB of junk off my Mac in 2026 with Purge."))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "x.com")
        // The website is in the text, two empty lines below the sentence.
        #expect(items.first { $0.name == "text" }?.value
            == "Cleared 725 GB of junk off my Mac in 2026 with Purge.\n\n\nhttps://purgemac.com")
        #expect(items.count == 1)
    }

    @Test
    func entriesOfOneAppShareARow() {
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), [
                Self.item("Telegram", Self.gigabyte, path: "~/Library/Caches/ru.keepcoder.Telegram"),
                Self.item("Telegram Media Cache", 4 * Self.gigabyte, path: "~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/appstore/postbox/media"),
                Self.item("Arc / Dia Browser", 3 * Self.gigabyte, path: "~/Library/Caches/company.thebrowser.dia"),
                Self.item("Dia", 2 * Self.gigabyte, path: "~/Library/Caches/company.thebrowser.dia/Cache"),
                Self.item("npm Package Cache", Self.gigabyte, path: "~/.npm/_cacache"),
                Self.item("node_modules", Self.gigabyte, path: "~/Developer/site/node_modules"),
            ])
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        // One row for each app, under the shortest of its names, with all of its bytes.
        #expect(recap.named.map(\.name) == ["Dia", "Telegram", "node_modules", "npm Package Cache"])
        #expect(recap.named.first?.bytes == Int64(12 * 5) * Self.gigabyte)
        #expect(recap.named.dropFirst().first?.bytes == Int64(12 * 5) * Self.gigabyte)
        // A clean that took two entries of one app counts once for that app.
        #expect(recap.freeloader?.times == 12)
    }

    @Test
    func aNameRecordedInAnotherLanguageIsShownInTodays() {
        #expect(YearRecapGrouping.nameToday("应用日志") == "Application Logs")
        #expect(YearRecapGrouping.nameToday("Xcode 构建文件") == "Xcode Build Files")
        #expect(YearRecapGrouping.nameToday("Telegram") == "Telegram")
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), [
                Self.item(index.isMultiple(of: 2) ? "应用日志" : "Application Logs", Self.gigabyte, path: "~/Library/Logs"),
            ])
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(recap.named.map(\.name) == ["Application Logs"])
        #expect(recap.freeloader?.name == "Application Logs")
        #expect(recap.freeloader?.times == 12)
    }

    @Test
    func updaterFoldersAreOneRowWithAPlainName() {
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), [
                Self.item("ShipIt", 2 * Self.gigabyte, path: "~/Library/Caches/com.todesktop.230313mzl4w4u92.ShipIt"),
                Self.item("Claude App Updater", Self.gigabyte, path: "~/Library/Caches/com.anthropic.claudefordesktop.ShipIt"),
                Self.item("com.figma.Desktop.ShipIt", Self.gigabyte, path: "~/Library/Caches/com.figma.Desktop.ShipIt"),
                Self.item("Xcode", 3 * Self.gigabyte, path: "~/Library/Developer/Xcode/DerivedData"),
            ])
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(recap.named.map(\.name) == [YearRecapGrouping.updatesName, "Xcode"])
        #expect(recap.named.first?.bytes == Int64(12 * 4) * Self.gigabyte)
        // It is many apps, so it borrows no one app's icon.
        #expect(recap.named.first?.path == nil)
        #expect(!recap.named.contains { $0.name.localizedCaseInsensitiveContains("ShipIt") })
        // The scanner names a folder it has no entry for the same plain way.
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: "com.figma.Desktop.ShipIt")?.displayName
            == ExplanationDatabase.matchBundledDatabase(folderName: "ShipIt")?.displayName)
        #expect(ExplanationDatabase.matchBundledDatabase(folderName: "com.anthropic.claudefordesktop.ShipIt")?.displayName
            != ExplanationDatabase.matchBundledDatabase(folderName: "ShipIt")?.displayName)
    }

    @Test
    func aFileOfTheUsersCleanedFromTheMainListIsNeverNamed() {
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), [
                Self.item("Xcode", Self.gigabyte, path: "~/Library/Developer/Xcode/DerivedData"),
                Self.item("holiday-\(index).mov", 30 * Self.gigabyte, path: "~/Movies/holiday-\(index).mov"),
            ])
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(recap.named.map(\.name) == ["Xcode"])
        #expect(recap.biggestItem?.name.contains("holiday") != true)
        // Its bytes still count.
        #expect(recap.bands.first { $0.kind == .otherCaches }?.bytes == Int64(12 * 30) * Self.gigabyte)
    }

    @Test
    func aNameTheUserChoseIsNeverShown() {
        let big = 40 * Self.gigabyte
        let own: [CleanupLedgerItem] = [
            // Rows Purge names after the user's folder or branch.
            Self.item("Finished Worktree secret-acquisition", big, path: "~/code/acme-worktrees/secret-acquisition"),
            Self.item("Git Worktree secret-acquisition", big, path: "~/code/acme-worktrees/secret-acquisition"),
            Self.item("Git 工作树 secret-acquisition", big, path: "~/code/acme-worktrees/secret-acquisition"),
            Self.item("Git's entry for secret-acquisition", big, path: "~/code/acme/.git/worktrees/secret-acquisition"),
            Self.item("已完成的工作树 secret-acquisition", big, path: "~/code/acme-worktrees/secret-acquisition"),
            // The user's own files, in folders that share a name with an app.
            Self.item("Recording.wav", big, path: "~/Music/Recording.wav"),
            Self.item("demo.mov", big, path: "~/Code/demo.mov"),
            Self.item("film.mp4", big, path: "~/Movies/Telegram/film.mp4"),
            // A file of the user's whose own name is an app's.
            Self.item("Telegram", big, path: "~/Movies/Telegram"),
            // And in the Library, where only an app's own folder is Purge's to name.
            Self.item("Private-Invoice.pdf", big, path: "~/Library/Receipts/Private-Invoice.pdf"),
            Self.item("secret.db", big, path: "~/Library/Application Support/Lasso/secret.db"),
            // A row that carries a folder of the user's in its name.
            Self.item("Build output of acme-payroll", big, path: "~/work/acme-payroll/out"),
        ]
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), own + [
                Self.item("Xcode Build Files in Acme Payroll", Self.gigabyte, path: "~/code/wt/payroll/DerivedData"),
                Self.item("Lasso", Self.gigabyte, path: "~/Library/Caches/Lasso"),
                Self.item("node_modules", Self.gigabyte, path: "~/projects/docker/node_modules"),
                // A tool's own folder name, inside its hidden folder, is not the user's.
                Self.item("uv Python cpython-3.12-macos", Self.gigabyte, path: "~/.local/share/uv/python/cpython-3.12-macos"),
            ])
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        // The project's name is left out of the build files row, and a folder
        // called "docker" does not make its contents Docker's.
        #expect(Set(recap.named.map(\.name)) == ["Xcode Build Files", "Lasso", "node_modules", "uv Python cpython-3.12-macos"])
        let shown = recap.named.map(\.name) + recap.bands.map(\.name)
            + [recap.freeloader?.name, recap.situationship?.name, recap.biggestItem?.name].compactMap { $0 }
        for word in ["secret", "acme", "Acme", "Recording", "demo", "film", "Invoice", "payroll", "Telegram"] {
            #expect(!shown.contains { $0.contains(word) }, "\(word)")
        }
        // All of it still counts, with the four small named rows beside it.
        #expect(recap.bands.first { $0.kind == .otherCaches }?.bytes == Int64(12 * own.count) * big + 48 * Self.gigabyte)
    }

    @Test
    func clearingHistoryTakesTheRecapsWithItAtOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YearRecapTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = try Self.lightYear().map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try lines.joined(separator: "\n").appending("\n")
            .write(to: directory.appendingPathComponent("2026.jsonl"), atomically: true, encoding: .utf8)
        let throwaway = ThrowawayDefaults()
        defer { throwaway.remove() }
        let ledger = CleanupLedgerStore(directory: directory, calendar: Self.utc)
        let store = YearRecapStore(ledger: ledger, lifetimeBytes: { 0 }, defaults: throwaway.defaults, isEnabled: true)
        await store.refresh()
        let recap = try #require(store.recaps[2026])
        store.open(recap)

        // A read is under way when the history is cleared.
        let reading = Task { await store.refresh() }
        await Task.yield()
        ledger.clear(keepingTotal: 0, firstSeenAt: nil)
        store.forget()
        // Gone straight away, and the open one is closed.
        #expect(store.recaps.isEmpty)
        #expect(store.presented == nil)
        // The read that was under way does not bring it back.
        await reading.value
        #expect(store.recaps.isEmpty)
        await store.refresh()
        #expect(store.recaps.isEmpty)
    }

    @Test
    func aRetriedItemNamedAfterItselfIsNeverShown() {
        // A retry does not say which list it came from, so this could be a
        // Large File of the user's that happens to be called "node_modules".
        var sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), [
                Self.item("Xcode", Self.gigabyte, path: "~/Library/Developer/Xcode/DerivedData"),
            ])
        }
        sessions.append(Self.session(Self.date(6, 6), source: .retry, [
            Self.item("node_modules", 15 * Self.gigabyte, path: "~/Movies/node_modules"),
            // A file whose name is a translation of one of Purge's own row names.
            Self.item("应用日志", 15 * Self.gigabyte, path: "~/Movies/应用日志"),
            Self.item("Xcode Build Files", Self.gigabyte, path: "~/Library/Developer/Xcode/DerivedData"),
        ]))
        // The same file from the main list is the user's too.
        sessions.append(Self.session(Self.date(6, 7), [Self.item("应用日志", Self.gigabyte, path: "~/Movies/应用日志")]))
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        // The retried cache keeps its name: it was not named after what it removed.
        #expect(recap.named.map(\.name) == ["Xcode"])
        #expect(recap.named.first?.bytes == 13 * Self.gigabyte)
        #expect(recap.biggestItem?.name != "node_modules")
        #expect(recap.biggestItem?.name != "Application Logs")
        #expect(recap.bands.first { $0.kind == .otherCaches }?.bytes == 31 * Self.gigabyte)
    }

    @Test
    func laterYearsNeverChangeTheFirstYearsTotal() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YearRecapTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func write(_ sessions: [CleanupLedgerSession], year: Int) throws {
            let lines = try sessions.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            try lines.joined(separator: "\n").appending("\n")
                .write(to: directory.appendingPathComponent("\(year).jsonl"), atomically: true, encoding: .utf8)
        }
        // Ten cleans of 490 MB: 4.9 GB on the record, under the 5 GB a recap needs.
        let first = (0..<10).map { Self.session(Self.date(2 + $0, 3), [Self.item("Chrome", 490_000_000)]) }
        try write(first, year: 2026)
        let throwaway = ThrowawayDefaults()
        defer { throwaway.remove() }
        let ledger = CleanupLedgerStore(directory: directory, calendar: Self.utc)
        func recap(lifetime: Int64) async -> YearRecap? {
            let store = YearRecapStore(ledger: ledger, lifetimeBytes: { lifetime }, defaults: throwaway.defaults, isEnabled: true)
            await store.refresh()
            return store.recaps[2026]
        }
        // The lifetime counter says 5.1 GB, so the year has a recap, led by that figure.
        #expect(await recap(lifetime: 5_100_000_000)?.headlineBytes == 5_100_000_000)

        // 2027 adds 3 GB to the counter and to its own year's record.
        let nextYear = try #require(Self.utc.date(from: DateComponents(year: 2027, month: 3, day: 4, hour: 12)))
        try write([Self.session(nextYear, [Self.item("Chrome", 3 * Self.gigabyte)])], year: 2027)
        // 2026 still has its recap, with the figure it had in December.
        #expect(await recap(lifetime: 8_100_000_000)?.headlineBytes == 5_100_000_000)

        // Something removed outright in 2027 is on that year's record but never
        // reached the counter, so it takes nothing off 2026.
        let removed = Self.session(nextYear.addingTimeInterval(3600), [
            Self.item("iOS 26.5 Runtime", 300_000_000, path: "/Library/Developer/CoreSimulator/Volumes/iOS_23F77", trashed: false),
        ])
        try write([Self.session(nextYear, [Self.item("Chrome", 3 * Self.gigabyte)]), removed], year: 2027)
        #expect(await recap(lifetime: 8_100_000_000)?.headlineBytes == 5_100_000_000)

        // A year that was under the line in December stays under it.
        #expect(await recap(lifetime: 4_900_000_000 + 3 * Self.gigabyte) == nil)
    }

    @Test
    func theTopListIsFiveHoweverSmallTheLastOnes() {
        let sizes: [(String, Int64)] = [("Xcode", 400), ("Slack", 300), ("Discord", 3), ("Spotify", 2), ("Notion", 1), ("Zoom", 1)]
        let sessions = (0..<12).map { index in
            Self.session(Self.date(1 + index % 9, 1 + index), sizes.map { Self.item($0.0, $0.1 * Self.gigabyte) })
        }
        let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
        #expect(recap.topItems.map(\.name) == ["Xcode", "Slack", "Discord", "Spotify", "Notion"])
        // Each row has a colour of its own, a band in the pattern or not.
        #expect(Set(recap.topItems.map { recap.bandColor($0).fill.description }).count == 5)
    }

    @Test
    func theSecondCardNamesOnlyTheBiggestNamedThings() {
        let recap = Self.heavyRecap()
        let top = recap.topItems
        #expect(top.count == YearRecap.topItemCount)
        #expect(recap.offersTopCard)
        // Named things only, largest first. The groups are never in the list.
        #expect(top.allSatisfy { $0.kind == .named })
        #expect(top.map(\.bytes) == top.map(\.bytes).sorted(by: >))
        // A large file is the user's own file name, and never on the card.
        #expect(!top.contains { $0.name.contains("holiday") })
        // Too few named things, and the card is not offered at all.
        let light = YearRecap.compute(year: 2026, sessions: Self.lightYear(), calendar: Self.utc)
        #expect(light.offersTopCard == (light.topItems.count >= YearRecap.minimumTopItems))
    }

    @Test
    func theStampPeelsWithThePointerAndTravelsRoundItsRim() {
        // Flat on the rim, and from there the lifted corner's tip stays
        // under the pointer: the fold is as far in as puts it there.
        #expect(YearRecapStampFold.peel(pointerInward: 0) == 0)
        let follow = AppStyle.Recap.stampPeelFollowUntil
        for step in 1...10 {
            let inward = follow * Double(step) / 10
            let fold = YearRecapStampFold(peel: YearRecapStampFold.peel(pointerInward: inward), angle: 0)
            let tipInward = (1 - fold.reach) + fold.flapDepth
            #expect(abs(tipInward - inward) < 0.0001)
        }
        // Past that it lies back down, and is flat before the middle.
        #expect(YearRecapStampFold.peel(pointerInward: follow) == 1)
        #expect(YearRecapStampFold.peel(pointerInward: AppStyle.Recap.stampPeelFlatBy) == 0)
        #expect(YearRecapStampFold.peel(pointerInward: 1) == 0)

        // Crossing the middle, the far edge is half a turn away, never a
        // jump: the angle moves by at most half a turn, the short way round.
        let right = YearRecapStampFold.angle(toward: CGPoint(x: 1, y: 0), from: 0)
        let left = YearRecapStampFold.angle(toward: CGPoint(x: -1, y: 0.01), from: right)
        #expect(abs(left - right) <= .pi + 0.0001)
        // Circling the stamp, the angle carries on past a full turn and is
        // never wound back to where it started.
        var angle = 0.0
        for step in 1...16 {
            let around = Double(step) / 8 * .pi
            angle = YearRecapStampFold.angle(toward: CGPoint(x: cos(around), y: sin(around)), from: angle)
        }
        #expect(abs(angle - 2 * .pi) < 0.0001)
    }

    @Test
    func theSystemsBlankAppIconCountsAsNoIcon() {
        // What macOS draws for an app it cannot find an icon for.
        #expect(BrandIconService.isPlaceholder(NSWorkspace.shared.icon(for: .applicationBundle)))
        // A real app's icon is not that. Finder is on every Mac.
        let finder = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        #expect(!BrandIconService.isPlaceholder(finder))
        // An app that is not there at all gets no icon, not a placeholder.
        #expect(BrandIconService.shared.recapAppIcon(name: "No Such App 4127", path: "~/Library/Caches/zz.none.such4127") == nil)
    }

    @Test
    func thanksOnlyInTheFirstYear() {
        let first = Self.heavyRecap()
        #expect(first.year == YearRecap.firstYear())
        #expect(YearRecapView.showsThanks(for: first))
        #expect(YearRecapView.screenCount(for: first) == first.facts.count + 3)
        let later = YearRecap.compute(year: 2027, sessions: [], calendar: Self.utc)
        #expect(!YearRecapView.showsThanks(for: later))
        #expect(YearRecapView.screenCount(for: later) == later.facts.count + 2)
    }

    /// Draws every screen and the shared card, so the layout can be looked at.
    /// Runs only when `PURGE_RECAP_SNAPSHOT_DIR` names a folder:
    /// `TEST_RUNNER_PURGE_RECAP_SNAPSHOT_DIR=/tmp/recap xcodebuild ... test`.
    /// Years at the edges of what a recap can be, for looking at.
    private static func edgeYears() -> [(String, [CleanupLedgerSession], Int64)] {
        func days(_ count: Int) -> [Date] { (0..<count).map { date(1 + $0 % 11, 1 + $0 % 27, hour: 9 + $0 % 8) } }
        // Just over the line, and one cache every time: no fact has enough to go on.
        let bare = days(10).map { session($0, [item("Safari", 520_000_000, path: "~/Library/Caches/com.apple.Safari")]) }
        // Nothing but uninstalls.
        let appsOnly = days(12).enumerated().map { index, day in
            session(day, source: .uninstall, [item("App \(index)", 2 * gigabyte, path: "/Applications/App \(index).app")])
        }
        // Nothing but the user's own large files.
        let filesOnly = days(12).enumerated().map { index, day in
            session(day, source: .largeFiles, [item("film-\(index).mov", 9 * gigabyte, path: "~/Movies/film-\(index).mov")])
        }
        // Long names everywhere, and uninstalled apps with long names too.
        var long = days(30).enumerated().map { index, day in
            session(day, [
                item("Microsoft Teams Classic (work or school)", 3 * gigabyte, path: "~/Library/Caches/com.microsoft.teams"),
                item("Unused Android System Images", 2 * gigabyte, path: "~/Library/Android/sdk/system-images"),
                item("Adobe Creative Cloud Media Cache Files", index < 14 ? gigabyte : 0, path: "~/Library/Application Support/Adobe/Common/Media Cache Files"),
                item("JetBrains IntelliJ IDEA Ultimate Caches", gigabyte / 2, path: "~/Library/Caches/JetBrains/IntelliJIdea2026.1"),
                item("Core Apple Intelligence models", gigabyte / 4, path: "/System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels"),
            ])
        }
        long.append(session(date(12, 1), source: .uninstall, [
            "Microsoft Remote Desktop Beta", "Adobe Photoshop 2026", "Final Cut Pro Trial", "Logitech G HUB", "Wondershare Filmora 14",
        ].map { item($0, gigabyte, path: "/Applications/\($0).app") }))
        // Terabytes, and exactly two named things: no second card.
        let huge = days(40).map { session($0, [
            item("Xcode", 180 * gigabyte, path: "~/Library/Developer/Xcode/DerivedData"),
            item("Docker", 140 * gigabyte, path: "~/Library/Containers/com.docker.docker"),
        ]) }
        return [
            ("edge-bare", bare, 245_000_000_000), ("edge-apps", appsOnly, 245_000_000_000),
            ("edge-files", filesOnly, 494_400_000_000), ("edge-long", long, 494_400_000_000),
            ("edge-huge", huge, 8_000_000_000_000),
        ]
    }

    /// Where the two tests below save their images, or nil to skip them.
    nonisolated static let snapshotFolder = ProcessInfo.processInfo.environment["PURGE_RECAP_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0) }

    @Test(.enabled(if: YearRecapTests.snapshotFolder != nil, "Draws only when PURGE_RECAP_SNAPSHOT_DIR is set"))
    func drawsTheEdgeCases() throws {
        AppFonts.register()
        let folder = try #require(Self.snapshotFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, sessions, disk) in Self.edgeYears() {
            let recap = YearRecap.compute(year: 2026, sessions: sessions, calendar: Self.utc)
            for screen in 0..<YearRecapView.screenCount(for: recap) {
                let renderer = ImageRenderer(content: YearRecapView(recap: recap, diskBytes: disk, startingAt: screen) {}.environment(\.layoutDirection, Self.direction))
                renderer.scale = 1
                let image = try #require(renderer.nsImage)
                if let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-\(screen).png"))
                }
            }
            for kind in [YearRecapShareCardKind.total, .top] where kind == .total || recap.offersTopCard {
                if let image = YearRecapShareImage.render(recap, kind: kind), let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-card-\(kind == .total ? "total" : "top").png"))
                }
            }
        }
    }

    private static func snapshotRecaps() -> [(name: String, recap: YearRecap, disk: Int64)] {
        [
            ("heavy", heavyRecap(), Int64(494_400_000_000)),
            ("light", YearRecap.compute(year: 2026, sessions: lightYear(), calendar: utc), Int64(245_000_000_000)),
        ]
    }

    /// One screen for each way a screen is drawn. The heavy year has a fact of
    /// every kind, the cover, the thank-you, and a share screen offering both
    /// cards, so all of its screens count. The light year's share screen offers
    /// only one card, which is the one path the heavy year can't reach. Its
    /// other screens draw through the same code as the heavy year's.
    static let screensToDraw: [(recap: String, screen: Int)] = {
        let heavy = YearRecapView.screenCount(for: heavyRecap())
        let light = YearRecapView.screenCount(for: YearRecap.compute(year: 2026, sessions: lightYear(), calendar: utc))
        return (0..<heavy).map { ("heavy", $0) } + [("light", light - 1)]
    }()

    @Test(.tags(.goodTest), arguments: screensToDraw)
    func drawsEachKindOfScreen(recap name: String, screen: Int) throws {
        AppFonts.register()
        let (_, recap, disk) = try #require(Self.snapshotRecaps().first { $0.name == name })
        let renderer = ImageRenderer(content: YearRecapView(recap: recap, diskBytes: disk, startingAt: screen) {}.environment(\.layoutDirection, Self.direction))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        #expect(image.size.width == AppStyle.Recap.sheetWidth)
    }

    @Test(.tags(.goodTest))
    func theShareCardsDrawAtExportSize() throws {
        AppFonts.register()
        let recap = Self.heavyRecap()
        #expect(recap.offersTopCard)
        _ = try #require(YearRecapShareImage.render(recap, kind: .top))
        let card = try #require(YearRecapShareImage.render(recap))
        // 1080 by 1350 pixels, drawn at 2x so the figures match the screen's.
        let pixels = card.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        #expect(pixels == AppStyle.Recap.exportSize)
    }

    /// Every screen of both years and the in-between states, saved for review
    /// when `PURGE_RECAP_SNAPSHOT_DIR` is set. Without it this draws nothing.
    @Test(.enabled(if: YearRecapTests.snapshotFolder != nil, "Draws only when PURGE_RECAP_SNAPSHOT_DIR is set"))
    func savesEveryScreenForReview() throws {
        AppFonts.register()
        let folder = try #require(Self.snapshotFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, recap, disk) in Self.snapshotRecaps() {
            for screen in 0..<YearRecapView.screenCount(for: recap) {
                let renderer = ImageRenderer(content: YearRecapView(recap: recap, diskBytes: disk, startingAt: screen) {}.environment(\.layoutDirection, Self.direction))
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                if let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-\(screen).png"))
                }
            }
            // The row in Overview and in Cleaning history, as dark mode shows it.
            let row = ImageRenderer(content:
                YearRecapFileRow(recap: recap) {}
                    .frame(width: 560)
                    .background(AppColors.surfaceCard)
                    .environment(\.colorScheme, .dark)
            )
            row.scale = 2
            if let image = row.nsImage, let data = YearRecapShareImage.pngData(image) {
                try data.write(to: folder.appendingPathComponent("\(name)-row.png"))
            }
            // A repeat offender with no band of its own, marked out inside "Other caches".
            let metrics = AppStyle.Recap.Metrics(width: AppStyle.Recap.sheetWidth)
            let carved = ImageRenderer(content:
                YearRecapMosaic(
                    recap: recap, litBandIDs: [YearRecap.BandKind.otherCaches.rawValue],
                    carved: YearRecap.RepeatOffender(name: "Claude AI App", times: 30, bytes: 2_400_000_000),
                    metrics: metrics
                )
                .frame(width: metrics.artworkWidth, height: metrics.height - metrics.artworkTop - metrics.outerInset)
                .background(AppColors.Recap.paper)
            )
            carved.scale = 2
            if let image = carved.nsImage, let data = YearRecapShareImage.pngData(image) {
                try data.write(to: folder.appendingPathComponent("\(name)-carved.png"))
            }
            // A fact's words part of the way through deleting themselves.
            let leaving = ImageRenderer(content: YearRecapView(recap: recap, diskBytes: disk, startingAt: 1, wordsLeaving: 0.3) {})
            leaving.scale = 2
            if let image = leaving.nsImage, let data = YearRecapShareImage.pngData(image) {
                try data.write(to: folder.appendingPathComponent("\(name)-leaving.png"))
            }
            // The day graph with the light part-way along the busiest row.
            if let day = recap.busiestDay {
                let shining = ImageRenderer(content:
                    YearRecapDayGraph(day: day, metrics: metrics, calendar: Self.utc, locale: Self.english, shine: 0.55)
                        .frame(width: metrics.artworkWidth, height: metrics.height - metrics.artworkTop - metrics.outerInset)
                        .background(AppColors.Recap.paper)
                )
                shining.scale = 2
                if let image = shining.nsImage, let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-shine.png"))
                }
            }
            // The stamp with its edge peeled up, as under the pointer.
            let peeled = ImageRenderer(content:
                HStack(spacing: 30) {
                    YearRecapStamp(size: 300, shadowRadius: 10, shadowOffset: 6, peel: 1)
                    YearRecapStamp(size: 300, shadowRadius: 10, shadowOffset: 6, peel: 1, angle: -2.6)
                    YearRecapStamp(size: 126, shadowRadius: 4, shadowOffset: 3, peel: 1, angle: 1.4)
                    YearRecapStamp(size: 300, shadowRadius: 10, shadowOffset: 6, gloss: 1, light: UnitPoint(x: 0.3, y: 0.32))
                }
                    .padding(40)
                    .background(AppColors.Recap.otherCaches.fill)
            )
            peeled.scale = 2
            if let image = peeled.nsImage, let data = YearRecapShareImage.pngData(image) {
                try data.write(to: folder.appendingPathComponent("\(name)-stamp-peel.png"))
            }
            // The on-screen card at each end and half-way between. At the ends
            // it has to match the two cards that are shared.
            for (step, progress) in [(0, 0.0), (1, 0.5), (2, 1.0)] {
                let morph = ImageRenderer(content: YearRecapMorphCard(recap: recap, width: 540, progress: progress))
                morph.scale = 1
                if let image = morph.nsImage, let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-morph-\(step).png"))
                }
            }
            // The second card, and the share screen with it chosen.
            if recap.offersTopCard {
                let top = try #require(YearRecapShareImage.render(recap, kind: .top))
                if let data = YearRecapShareImage.pngData(top) {
                    try data.write(to: folder.appendingPathComponent("\(name)-card-top.png"))
                }
                let screen = ImageRenderer(content:
                    YearRecapShareScreen(recap: recap, metrics: metrics, startingWith: .top)
                        .background(AppColors.Recap.paper)
                )
                screen.scale = 2
                if let image = screen.nsImage, let data = YearRecapShareImage.pngData(image) {
                    try data.write(to: folder.appendingPathComponent("\(name)-share-top.png"))
                }
            }
            // The mosaic part of the way through filling up.
            let schedule = YearRecapFillSchedule(recap: recap, pacing: YearRecapCountPacing(total: 725))
            let filling = ImageRenderer(content:
                YearRecapMosaic(
                    recap: recap, litBandIDs: nil,
                    fills: schedule.fills(at: schedule.duration * 0.3), metrics: metrics
                )
                .frame(width: metrics.artworkWidth, height: metrics.height - metrics.artworkTop - metrics.outerInset)
                .background(AppColors.Recap.paper)
            )
            filling.scale = 2
            if let image = filling.nsImage, let data = YearRecapShareImage.pngData(image) {
                try data.write(to: folder.appendingPathComponent("\(name)-filling.png"))
            }
            let card = try #require(YearRecapShareImage.render(recap))
            if let data = YearRecapShareImage.pngData(card) {
                try data.write(to: folder.appendingPathComponent("\(name)-card.png"))
            }
        }
    }
}
