import Foundation

/// What each usage alias asks for on this macOS, read from the plists under
/// `/System/Library/UnifiedAssetFramework/UsageAliases` (#387). Each file has
/// `UsageAliasName` and `UsageAliasValues`, which maps a value such as
/// `language_en` to the asset sets it brings in and the models in each:
/// `[value: [asset set name: [model specifier: "ENABLED"]]]`.
///
/// The keys are asset set names, not asset types. For four of Purge's sets the
/// two are the same; the core set is `com.apple.modelcatalog`.
///
/// On 27.0 the folder holds `<alias>.plist` with every value, and for some
/// aliases a `<alias>/<value>.plist` per value as well. Values a release
/// retired sit under `Deprecated/`, which macOS still accepts (#385). Every
/// plist under the root is read, so either layout works.
nonisolated struct AppleIntelligenceAliasTable: Equatable, Sendable, Codable {
    /// Models per asset set, sorted.
    typealias Models = [String: [String]]

    /// alias → value → models. Current values only.
    var current: [String: [String: Models]]
    /// alias → value → models, for values only `Deprecated/` still lists.
    var deprecated: [String: [String: Models]]

    static let root = "/System/Library/UnifiedAssetFramework/UsageAliases"

    init(current: [String: [String: Models]] = [:], deprecated: [String: [String: Models]] = [:]) {
        self.current = current
        self.deprecated = deprecated
    }

    /// The table for `root`, or nil when the folder can't be read: then
    /// Download Again falls back to the saved specifiers and to pared's copy.
    static func read(root: String = root, fileManager: FileManager = .default) -> AppleIntelligenceAliasTable? {
        guard let enumerator = fileManager.enumerator(atPath: root) else { return nil }
        var table = AppleIntelligenceAliasTable()
        var readAny = false
        while let relative = enumerator.nextObject() as? String {
            guard relative.hasSuffix(".plist"),
                  let data = fileManager.contents(atPath: root + "/" + relative) else { continue }
            let isDeprecated = relative.hasPrefix("Deprecated/")
            guard let parsed = parse(data) else { continue }
            readAny = true
            table.add(alias: parsed.alias, values: parsed.values, deprecated: isDeprecated)
        }
        return readAny ? table : nil
    }

    /// One alias plist, or nil when it isn't one.
    static func parse(_ data: Data) -> (alias: String, values: [String: Models])? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let alias = plist["UsageAliasName"] as? String, !alias.isEmpty,
              let values = plist["UsageAliasValues"] as? [String: Any]
        else { return nil }
        var out: [String: Models] = [:]
        for (value, sets) in values {
            guard let sets = sets as? [String: Any] else { continue }
            var models: Models = [:]
            for (set, specifiers) in sets {
                guard let specifiers = specifiers as? [String: Any] else { continue }
                let enabled = specifiers.filter { ($0.value as? String) == "ENABLED" }.map(\.key).sorted()
                if !enabled.isEmpty { models[set] = enabled }
            }
            out[value] = models
        }
        return (alias, out)
    }

    /// A value read twice keeps the union of its models. A deprecated copy of
    /// a current value is dropped: the current one is what macOS resolves.
    mutating func add(alias: String, values: [String: Models], deprecated isDeprecated: Bool) {
        for (value, models) in values {
            if isDeprecated {
                guard current[alias]?[value] == nil else { continue }
                deprecated[alias, default: [:]][value] = Self.union(deprecated[alias]?[value], models)
            } else {
                current[alias, default: [:]][value] = Self.union(current[alias]?[value], models)
                deprecated[alias]?[value] = nil
                if deprecated[alias]?.isEmpty == true { deprecated[alias] = nil }
            }
        }
    }

    private static func union(_ lhs: Models?, _ rhs: Models) -> Models {
        var out = lhs ?? [:]
        for (set, specifiers) in rhs {
            out[set] = Array(Set(out[set] ?? []).union(specifiers)).sorted()
        }
        return out
    }

    /// The models `alias` set to `value` brings into `set`, current or
    /// deprecated. Empty when the table doesn't know the pair.
    func models(alias: String, value: String, set: String) -> Set<String> {
        Set(current[alias]?[value]?[set] ?? deprecated[alias]?[value]?[set] ?? [])
    }

    /// Whether the table knows `value` for `alias` at all.
    func knows(alias: String, value: String) -> Bool {
        current[alias]?[value] != nil || deprecated[alias]?[value] != nil
    }

    /// Every alias with a current value that brings in models of `set`, sorted.
    func aliases(naming set: String) -> [String] {
        current.filter { $0.value.values.contains { !($0[set] ?? []).isEmpty } }.keys.sorted()
    }

    /// Only the aliases that name one of `sets`, so a report stays small.
    func restricted(to sets: [String]) -> AppleIntelligenceAliasTable {
        func keep(_ values: [String: Models]) -> Bool {
            values.values.contains { models in sets.contains { !(models[$0] ?? []).isEmpty } }
        }
        return AppleIntelligenceAliasTable(current: current.filter { keep($0.value) },
                                           deprecated: deprecated.filter { keep($0.value) })
    }
}
