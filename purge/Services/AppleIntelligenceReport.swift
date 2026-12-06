import Foundation

/// What one macOS build has of Apple's private setup that Purge relies on for
/// the Apple Intelligence models (#387). Every break so far came from that
/// setup changing between versions (#179, #305, #385, #343), and was found by
/// a user. The row's Save Report button writes one of these. Its file goes in
/// `PurgeTests/Fixtures/AppleIntelligence/<macOS>-<build>.json`, where the
/// tests run the recovery planner against every version seen, and
/// `scripts/diff-ai-fingerprint.py` shows what changed from the one before.
///
/// It holds no personal data: Apple's alias table and subscriptions, the
/// names of the models on disk, and what the worker found. Nothing is sent to
/// the asset service to build it.
nonisolated struct AppleIntelligenceFingerprint: Codable, Equatable, Sendable {
    /// The alias table for Purge's five sets only, each model list stored
    /// once. On 27.0 the whole table is 1.9 MB as JSON; this is about 200 KB.
    struct Aliases: Codable, Equatable, Sendable {
        /// alias → value → asset set → index into `lists`.
        var current: [String: [String: [String: Int]]]
        var deprecated: [String: [String: [String: Int]]]
        var lists: [[String]]

        /// Walks the table in sorted order, so one table always gives the same file.
        init(_ table: AppleIntelligenceAliasTable, sets: [String]) {
            var lists: [[String]] = []
            var index: [[String]: Int] = [:]
            func slot(_ specifiers: [String]) -> Int {
                if let known = index[specifiers] { return known }
                lists.append(specifiers)
                index[specifiers] = lists.count - 1
                return lists.count - 1
            }
            func compact(_ part: [String: [String: AppleIntelligenceAliasTable.Models]]) -> [String: [String: [String: Int]]] {
                var out: [String: [String: [String: Int]]] = [:]
                for alias in part.keys.sorted() {
                    let values = part[alias] ?? [:]
                    for value in values.keys.sorted() {
                        let models = values[value] ?? [:]
                        for set in models.keys.sorted() where sets.contains(set) {
                            out[alias, default: [:]][value, default: [:]][set] = slot(models[set] ?? [])
                        }
                    }
                }
                return out
            }
            current = compact(table.current)
            deprecated = compact(table.deprecated)
            self.lists = lists
        }

        /// The table back, with only Purge's sets in it.
        var table: AppleIntelligenceAliasTable {
            func expand(_ part: [String: [String: [String: Int]]]) -> [String: [String: AppleIntelligenceAliasTable.Models]] {
                part.mapValues { values in
                    values.mapValues { models in
                        models.compactMapValues { $0 >= 0 && $0 < lists.count ? lists[$0] : nil }
                    }
                }
            }
            return AppleIntelligenceAliasTable(current: expand(current), deprecated: expand(deprecated))
        }
    }

    /// What the worker found, checking only: it sends nothing to the service.
    struct Worker: Codable, Equatable, Sendable {
        /// Asset set → the asset type `getAssetSet:` maps it to, or nil when
        /// this macOS doesn't know the set.
        var assetTypes: [String: String?]
        /// Each class and method Purge calls, and whether it is there.
        var interface: [String: Bool]
        /// Alias → the values `isValid:error:` accepts.
        var acceptedValues: [String: [String]]
        /// Why the worker gave nothing, when it didn't.
        var error: String?
        /// Why checking the alias values stopped, when it did. The other
        /// parts are still there.
        var probeError: String?
    }

    static let currentFormat = 1

    var format: Int
    /// Such as `27.0` or `27.2.1`.
    var macOS: String
    /// Such as `26A428`.
    var build: String
    var purgeVersion: String
    var aliases: Aliases
    /// Whether the alias plists could be read. False means `aliases` is empty
    /// because nothing was read, not because macOS has none. Nil in reports
    /// from before Purge recorded it, which were all read.
    var aliasTableRead: Bool?
    /// Apple's subscriptions that bring in models of Purge's sets.
    var subscriptions: [AppleIntelligenceSavedSubscription]
    /// Set name → the models on disk, for the sets that have any, by the
    /// specifier on disk.
    var modelsOnDisk: [String: [String]]
    /// Set name → specifier on disk → model name, where they differ. Nil in
    /// reports from before Purge read it.
    var assetNames: [String: [String: [String]]]?
    /// Every key in the asset records' descriptors.
    var recordKeys: [String]
    var worker: Worker

    var fileName: String { "\(macOS)-\(build).json" }

    /// The alias table with the name map, as Purge reads it on that build.
    var table: AppleIntelligenceAliasTable {
        var table = aliases.table
        table.assetNames = assetNames ?? [:]
        return table
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> AppleIntelligenceFingerprint {
        try JSONDecoder().decode(AppleIntelligenceFingerprint.self, from: data)
    }

    /// `27.0` for 27.0.0, `27.2.1` for 27.2.1.
    static func versionString(_ version: OperatingSystemVersion) -> String {
        let base = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion > 0 ? base + ".\(version.patchVersion)" : base
    }

    /// The aliases and values the worker is asked about: every one the table
    /// has for Purge's sets, and pared's, which a release may have removed.
    static func aliasesToCheck(_ table: AppleIntelligenceAliasTable?) -> [String: [String]] {
        var aliases: [String: Set<String>] = [:]
        for (alias, values) in (table?.current ?? [:]).merging(table?.deprecated ?? [:], uniquingKeysWith: { $0.merging($1) { a, _ in a } }) {
            aliases[alias, default: []].formUnion(values.keys)
        }
        for set in AppleIntelligenceCatalog.sets {
            for (alias, values) in set.recovery.usageAliasCandidates(languageValues: [AppleIntelligenceAliasLanguage.english]) {
                aliases[alias, default: []].formUnion(values)
            }
        }
        return aliases.mapValues { $0.sorted() }
    }

    /// The worker's `fingerprint` reply, or what went wrong.
    static func worker(from outcome: AppleIntelligenceWorker.Outcome) -> Worker {
        guard outcome.ok else {
            return Worker(assetTypes: [:], interface: [:], acceptedValues: [:], error: outcome.problem, probeError: nil)
        }
        var types: [String: String?] = [:]
        for (set, type) in outcome.result["assetTypes"] as? [String: Any] ?? [:] { types[set] = type as? String }
        return Worker(
            assetTypes: types,
            interface: outcome.result["interface"] as? [String: Bool] ?? [:],
            acceptedValues: outcome.result["acceptedValues"] as? [String: [String]] ?? [:],
            error: nil,
            probeError: outcome.result["probeError"] as? String)
    }
}
