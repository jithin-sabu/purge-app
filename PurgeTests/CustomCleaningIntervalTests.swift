import Foundation
import Testing
@testable import Purge

@Suite("Custom cleaning interval")
@MainActor
struct CustomCleaningIntervalTests {
    /// Each test gets its own defaults suite so the persistent domain starts genuinely empty.
    private let suite = ThrowawayDefaults()

    private func makeStore() -> ScheduledCleaningPreferenceStore {
        ScheduledCleaningPreferenceStore(userDefaults: suite.defaults)
    }

    @Test("Unit seconds", arguments: [
        (CustomCleaningIntervalUnit.day, TimeInterval(86_400)),
        (CustomCleaningIntervalUnit.week, TimeInterval(604_800)),
        (CustomCleaningIntervalUnit.month, TimeInterval(2_592_000)),
    ])
    func unitSeconds(unit: CustomCleaningIntervalUnit, expected: TimeInterval) {
        #expect(unit.seconds == expected)
    }

    @Test("Interval phrase singular and plural")
    func intervalPhrase() {
        #expect(CustomCleaningIntervalUnit.day.everyPhrase(amount: 1) == "Every day")
        #expect(CustomCleaningIntervalUnit.week.everyPhrase(amount: 2) == "Every 2 weeks")
        #expect(CustomCleaningIntervalUnit.month.everyPhrase(amount: 3) == "Every 3 months")
    }

    /// The test host runs in English, so this reads the zh-Hans table directly.
    /// Beta 1 built the phrase as 每 plus the unit and showed 每 月 (#110).
    @Test("Chinese interval phrases read as one word")
    func chineseIntervalPhrase() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let zh = try #require(Bundle(path: path))
        func text(_ key: String) -> String { zh.localizedString(forKey: key, value: nil, table: nil) }

        #expect(text("Every day") == "每天")
        #expect(text("Every week") == "每周")
        #expect(text("Every month") == "每月")
        #expect(String(format: text("Every %lld days"), 2) == "每 2 天")
        #expect(String(format: text("Every %lld weeks"), 2) == "每 2 周")
        #expect(String(format: text("Every %lld months"), 2) == "每 2 个月")
    }

    /// The test host runs in English, so this reads the ja table directly.
    @Test("Japanese interval phrases put the number first")
    func japaneseIntervalPhrase() throws {
        let path = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj"))
        let ja = try #require(Bundle(path: path))
        func text(_ key: String) -> String { ja.localizedString(forKey: key, value: nil, table: nil) }

        #expect(text("Every day") == "毎日")
        #expect(text("Every week") == "毎週")
        #expect(text("Every month") == "毎月")
        #expect(String(format: text("Every %lld days"), 2) == "2日ごと")
        #expect(String(format: text("Every %lld weeks"), 2) == "2週間ごと")
        #expect(String(format: text("Every %lld months"), 2) == "2か月ごと")
    }

    /// The test host runs in English, so this reads the ru table directly. The
    /// first Russian build put the number in front of "дни" and showed
    /// "Каждые 2 дни". Russian changes both words with the number.
    @Test("Russian interval phrases agree with the number")
    func russianIntervalPhrase() throws {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let ru = try #require(Bundle(path: path))
        let locale = Locale(identifier: "ru")
        func text(_ value: String.LocalizationValue) -> String {
            String(localized: value, bundle: ru, locale: locale)
        }

        #expect(text("Every \(2) days") == "Каждые 2 дня")
        #expect(text("Every \(5) days") == "Каждые 5 дней")
        #expect(text("Every \(21) days") == "Каждый 21 день")
        #expect(text("Every \(2) weeks") == "Каждые 2 недели")
        #expect(text("Every \(5) weeks") == "Каждые 5 недель")
        #expect(text("Every \(21) weeks") == "Каждую 21 неделю")
        #expect(text("Every \(2) months") == "Каждые 2 месяца")
        #expect(text("Every \(6) months") == "Каждые 6 месяцев")
        #expect(text("Every \(11) months") == "Каждые 11 месяцев")
    }

    @Test("Preset intervals are unchanged", arguments: [
        (ScheduledCleaningFrequency.weekly, TimeInterval(7 * 86_400)),
        (ScheduledCleaningFrequency.monthly, TimeInterval(30 * 86_400)),
        (ScheduledCleaningFrequency.quarterly, TimeInterval(90 * 86_400)),
    ])
    func presetIntervals(frequency: ScheduledCleaningFrequency, expected: TimeInterval) {
        let store = makeStore()

        store.frequency = frequency
        #expect(store.effectiveRepeatIntervalSeconds == expected)
    }

    @Test("Custom interval is amount times unit")
    func customInterval() {
        let store = makeStore()

        store.frequency = .custom
        store.customIntervalAmount = 14
        store.customIntervalUnit = .day
        #expect(store.effectiveRepeatIntervalSeconds == 14 * 86_400)

        store.customIntervalAmount = 1
        store.customIntervalUnit = .month
        #expect(store.effectiveRepeatIntervalSeconds == 2_592_000)
    }

    @Test("Custom amount is clamped to 1...365")
    func amountClamping() {
        let store = makeStore()

        store.frequency = .custom
        store.customIntervalUnit = .day
        store.customIntervalAmount = 0
        #expect(store.customIntervalAmount == 1)

        store.customIntervalAmount = 1_000
        #expect(store.customIntervalAmount == ScheduledCleaningPreferenceStore.customIntervalAmountLimit)
        #expect(store.effectiveRepeatIntervalSeconds == TimeInterval(365 * 86_400))
    }

    @Test("Custom interval persists to defaults")
    func customIntervalPersists() {
        let store = makeStore()
        let defaults = suite.defaults

        store.customIntervalAmount = 45
        store.customIntervalUnit = .day

        #expect(defaults.integer(forKey: "scheduledClean.customInterval.amount") == 45)
        #expect(defaults.string(forKey: "scheduledClean.customInterval.unit") == "day")

        let reloaded = ScheduledCleaningPreferenceStore(userDefaults: defaults)
        #expect(reloaded.customIntervalAmount == 45)
        #expect(reloaded.customIntervalUnit == .day)
    }

    @Test("Custom frequency decodes from its raw value")
    func customFrequencyDecodes() {
        #expect(ScheduledCleaningFrequency(rawValue: "custom") == .custom)
        #expect(ScheduledCleaningFrequency.custom.displayName == "Custom")
    }

    @Test("Unknown legacy frequency falls back to monthly")
    func unknownFrequencyFallsBack() {
        let defaults = suite.defaults

        defaults.set("not-a-frequency", forKey: "scheduledClean.frequency")
        let reloaded = ScheduledCleaningPreferenceStore(userDefaults: defaults)
        #expect(reloaded.frequency == .monthly)
    }
}
