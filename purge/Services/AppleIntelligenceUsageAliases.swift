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
    /// asset set name → the specifier a model's record has on disk → the
    /// model's name, only where the two differ. Aliases and subscriptions use
    /// the name: `com.apple.fm.code.generate_small_v3.base.generic` is
    /// recorded on disk as `com.apple.fm.code.generate_small_v3.base`. Read
    /// from `/System/Library/UnifiedAssetFramework/AssetSets`. On 27.0 they
    /// differ for 32 of Code generation's 33 models and 17 of Image
    /// generation's 38. The set's metadata asset maps to no name: it comes
    /// with the set, and macOS refuses it as a model name.
    var assetNames: [String: [String: [String]]]

    static let root = "/System/Library/UnifiedAssetFramework/UsageAliases"
    static let assetSetsRoot = "/System/Library/UnifiedAssetFramework/AssetSets"

    init(current: [String: [String: Models]] = [:], deprecated: [String: [String: Models]] = [:],
         assetNames: [String: [String: [String]]] = [:]) {
        self.current = current
        self.deprecated = deprecated
        self.assetNames = assetNames
    }

    /// The model names for `specifiers` read from records of `set`. A
    /// specifier the asset set doesn't map is its own name; the metadata
    /// asset has none. Nil when the set's plist wasn't read: then the names
    /// on disk can't be trusted as names macOS asks for.
    func modelNames(forRecorded specifiers: [String], in set: String) -> [String]? {
        guard let map = assetNames[set] else { return nil }
        return Array(Set(specifiers.flatMap { map[$0] ?? [$0] })).sorted()
    }

    /// The table for `root`, or nil when the folder can't be read: then
    /// Download Again falls back to the saved specifiers and to pared's copy.
    static func read(root: String = root, assetSetsRoot: String = assetSetsRoot,
                     fileManager: FileManager = .default) -> AppleIntelligenceAliasTable? {
        guard let enumerator = fileManager.enumerator(atPath: root) else { return nil }
        var table = AppleIntelligenceAliasTable(assetNames: readAssetNames(root: assetSetsRoot, fileManager: fileManager))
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

    /// Every asset set's recorded specifiers that differ from the model's
    /// name, with an empty map for a set read where none differ. Empty when
    /// the folder can't be read: then no names are saved.
    static func readAssetNames(root: String = assetSetsRoot, fileManager: FileManager = .default)
        -> [String: [String: [String]]] {
        guard let files = try? fileManager.contentsOfDirectory(atPath: root) else { return [:] }
        var out: [String: [String: [String]]] = [:]
        for file in files.sorted() where file.hasSuffix(".plist") {
            guard let data = fileManager.contents(atPath: root + "/" + file),
                  let parsed = parseAssetSet(data) else { continue }
            out[parsed.set] = parsed.names
        }
        return out
    }

    /// One asset set plist: its `AssetSetName`, and for each asset's
    /// `AutoAssetSpecifierTemplate`, the usage types a subscription asks for
    /// it by (`RequiredUsageTypes`, which on 27.0 is the `AssetName`), where
    /// they differ from the specifier. An asset with none, such as the set's
    /// metadata, maps to no names: it comes with the set, and macOS refuses
    /// it as a name. Nil when it isn't one.
    static func parseAssetSet(_ data: Data) -> (set: String, names: [String: [String]])? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let set = plist["AssetSetName"] as? String, !set.isEmpty,
              let assets = plist["Assets"] as? [[String: Any]]
        else { return nil }
        var names: [String: Set<String>] = [:]
        for asset in assets {
            for expansion in asset["Expansions"] as? [[String: Any]] ?? [] {
                guard let specifier = expansion["AutoAssetSpecifierTemplate"] as? String, !specifier.isEmpty else { continue }
                let usages = (expansion["RequiredUsageTypes"] as? [String] ?? []).filter { !$0.isEmpty }
                names[specifier, default: []].formUnion(usages)
            }
        }
        return (set, names.filter { $0.value != [$0.key] }.mapValues { $0.sorted() })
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
                                           deprecated: deprecated.filter { keep($0.value) },
                                           assetNames: assetNames.filter { sets.contains($0.key) })
    }
}
