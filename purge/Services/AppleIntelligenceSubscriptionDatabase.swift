import Foundation
import SQLite3

/// One subscription as the asset service keeps it: a name, the usage aliases
/// it sets, and any models it asks for by name (#387).
nonisolated struct AppleIntelligenceSavedSubscription: Equatable, Sendable, Codable {
    let name: String
    /// alias → value, such as `com.apple.Settings.AppleIntelligence` →
    /// `language_en`.
    let usageAliases: [String: String]
    /// asset set name → model specifier → "ENABLED".
    let assetSetUsages: [String: [String: String]]

    /// The models this subscription brings into `set`, as `table` resolves its
    /// aliases, plus any it names directly.
    func models(for set: String, table: AppleIntelligenceAliasTable) -> Set<String> {
        var models = Set((assetSetUsages[set] ?? [:]).filter { $0.value == "ENABLED" }.keys)
        for (alias, value) in usageAliases {
            models.formUnion(table.models(alias: alias, value: value, set: set))
        }
        return models
    }
}

/// Reads the asset service's subscriptions from
/// `/private/var/db/assetsubscriptiond/UAFAssetSubscriptions.db`, which every
/// account can read. Table `Subscriptions`: k0 the subscriber, k1 the name, k2
/// the `UAFAssetSetSubscription` as a keyed archive with `name`, `assetSets`
/// and `usageAliases`, k4 one row per user. Opened read only, and the archive
/// is read as a plain property list, so no private class is loaded here.
///
/// Apple's own `model-catalog` rows are what System Settings asked for, in the
/// Mac's language. Download Again copies the ones that feed a removed set.
nonisolated enum AppleIntelligenceSubscriptionDatabase {
    static let path = "/private/var/db/assetsubscriptiond/UAFAssetSubscriptions.db"

    /// Apple's own subscribers: `model-catalog`, which System Settings
    /// subscribes through, and Apple's `com.apple.` services. Another app's
    /// rows, and Purge's own, are never copied.
    static func isApples(_ subscriber: String) -> Bool {
        subscriber == "model-catalog" || subscriber.hasPrefix("com.apple.")
    }

    /// Apple's subscriptions, one per name, sorted by name. Empty when the
    /// file can't be read.
    static func read(path: String = path) -> [AppleIntelligenceSavedSubscription] {
        // mode=ro first; immutable=1 when the journal files can't be opened.
        for query in ["mode=ro", "immutable=1"] {
            if let rows = rows(path: path, query: query) { return subscriptions(from: rows) }
        }
        return []
    }

    /// Rows as (subscriber, archive), or nil when the database can't be read.
    static func rows(path: String, query: String) -> [(subscriber: String, archive: Data)]? {
        var handle: OpaquePointer?
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?" + query
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, "SELECT k0, k2 FROM Subscriptions", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        var rows: [(String, Data)] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { return nil }
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            let subscriber = String(cString: text)
            let count = Int(sqlite3_column_bytes(statement, 1))
            guard count > 0, let bytes = sqlite3_column_blob(statement, 1) else { continue }
            rows.append((subscriber, Data(bytes: bytes, count: count)))
        }
        return rows
    }

    static func subscriptions(from rows: [(subscriber: String, archive: Data)]) -> [AppleIntelligenceSavedSubscription] {
        var byName: [String: AppleIntelligenceSavedSubscription] = [:]
        // model-catalog's row wins a name another Apple service also uses.
        let ordered = rows.filter { isApples($0.subscriber) }.sorted {
            ($0.subscriber == "model-catalog" ? 0 : 1) < ($1.subscriber == "model-catalog" ? 0 : 1)
        }
        for row in ordered {
            guard let subscription = decode(row.archive), byName[subscription.name] == nil else { continue }
            byName[subscription.name] = subscription
        }
        return byName.keys.sorted().compactMap { byName[$0] }
    }

    /// One archived subscription, or nil when it isn't one.
    static func decode(_ archive: Data) -> AppleIntelligenceSavedSubscription? {
        guard let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil),
              let root = KeyedArchiveReader.root(of: plist) as? [String: Any],
              let name = root["name"] as? String, !name.isEmpty
        else { return nil }
        let aliases = (root["usageAliases"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        var usages: [String: [String: String]] = [:]
        for (set, models) in root["assetSets"] as? [String: Any] ?? [:] {
            let named = (models as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
            if !named.isEmpty { usages[set] = named }
        }
        return AppleIntelligenceSavedSubscription(name: name, usageAliases: aliases, assetSetUsages: usages)
    }
}
