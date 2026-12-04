import Foundation

/// What Purge saved about one set right before removing it, so Download Again
/// can ask for what was on the Mac rather than for a fixed copy of Apple's
/// setup that goes stale between macOS versions (#387).
nonisolated struct AppleIntelligenceSetSnapshot: Equatable, Sendable, Codable {
    /// The macOS build it was read on, such as `26A428`. Model names change
    /// between builds (#305), so the saved names are only sent on this build.
    let osBuild: String
    let savedAt: Date
    /// The models of this set on disk: the newest record of each.
    let specifiers: [String]
    /// Apple's own subscriptions that brought in models of this set.
    let subscriptions: [AppleIntelligenceSavedSubscription]
}

/// Builds the subscription Download Again sends for each set (#387).
///
/// The target is the models to bring back: the saved names when the snapshot
/// was taken on this build, otherwise what Apple's own subscriptions and
/// pared's aliases for the set bring in. Then, fewest first:
///
/// 1. Apple's subscriptions that feed the set, saved and live: of each, only
///    the aliases that feed the set and the models it names in the set.
/// 2. Usage aliases from the Mac's alias table: language aliases with the Siri
///    language values (#179), then, from a snapshot, any other value that
///    names the saved models, such as Code generation's
///    `request-resources-key-codelm_small_v3`.
/// 3. From a snapshot, the saved models nothing above covers, by name.
/// 4. pared's copy in `AppleIntelligenceCatalog`, when the Mac gives nothing.
///
/// Without a snapshot from this build, pared's models by name are sent too,
/// as before. The worker checks every alias value and every model name with
/// `isValid:error:` and leaves out one macOS doesn't know (#385), since one
/// refused name fails the whole request. None of this changes what
/// Remove releases: only the five sets in the catalog, by name.
nonisolated enum AppleIntelligenceRecoveryPlanner {
    /// Where a part of the request came from, for the details and the log.
    enum Source: Equatable, Sendable {
        case appleSubscription(String)
        case alias(String)
        case savedModels(Int)
        case catalog
    }

    struct Request: Equatable, Sendable {
        let modelSet: AppleIntelligenceModelSet
        let usageAliasCandidates: [String: [String]]
        let assetSetUsages: [String: [String: String]]
        let sources: [Source]

        var name: String { modelSet.recovery.name }

        /// What the worker's `subscribe` and `validate` take for this set.
        var workerInput: [String: Any] {
            ["name": name, "usageAliasCandidates": usageAliasCandidates, "assetSetUsages": assetSetUsages]
        }
    }

    /// The running macOS build, such as `26A428`.
    static func currentBuild() -> String? {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return nil }
        let build = String(cString: buffer)
        return build.isEmpty ? nil : build
    }

    // MARK: Snapshot

    /// What to save for `reading` before it is removed: its models on disk
    /// and Apple's subscriptions that bring in any of the set's models.
    static func snapshot(
        of reading: AppleIntelligenceSetReading,
        subscriptions: [AppleIntelligenceSavedSubscription],
        table: AppleIntelligenceAliasTable?,
        osBuild: String,
        at date: Date
    ) -> AppleIntelligenceSetSnapshot {
        let feeding = table.map { table in
            subscriptions.filter { !$0.models(for: reading.set.name, table: table).isEmpty }
        } ?? subscriptions.filter { $0.assetSetUsages[reading.set.name] != nil }
        return AppleIntelligenceSetSnapshot(
            osBuild: osBuild, savedAt: date, specifiers: reading.specifiers.sorted(), subscriptions: feeding)
    }

    // MARK: Plan

    static func plan(
        for set: AppleIntelligenceModelSet,
        snapshot: AppleIntelligenceSetSnapshot?,
        live: [AppleIntelligenceSavedSubscription],
        table: AppleIntelligenceAliasTable?,
        osBuild: String?,
        languageValues: [String]
    ) -> Request {
        let fromSnapshot: AppleIntelligenceSetSnapshot? = {
            guard let snapshot, let osBuild, snapshot.osBuild == osBuild, !snapshot.specifiers.isEmpty else { return nil }
            return snapshot
        }()
        guard let table else {
            if let fromSnapshot { return byName(set, specifiers: fromSnapshot.specifiers) }
            return catalog(set, languageValues: languageValues)
        }

        // Saved rows first, then live ones Purge hadn't seen, each name once.
        // A row saved on another build keeps its aliases, which today's table
        // resolves, but not the model names it gives directly: those can have
        // changed since, like the saved specifiers.
        let sameBuild = osBuild != nil && snapshot?.osBuild == osBuild
        let saved = (snapshot?.subscriptions ?? []).map { row in
            sameBuild ? row : AppleIntelligenceSavedSubscription(name: row.name, usageAliases: row.usageAliases, assetSetUsages: [:])
        }
        var rows: [AppleIntelligenceSavedSubscription] = []
        for row in saved + live where !rows.contains(where: { $0.name == row.name }) {
            rows.append(row)
        }
        let rowOptions = rows.map { (row: $0, models: $0.models(for: set.name, table: table)) }.filter { !$0.models.isEmpty }

        let target: Set<String>
        if let fromSnapshot {
            target = Set(fromSnapshot.specifiers)
        } else {
            var models = rowOptions.reduce(into: Set<String>()) { $0.formUnion($1.models) }
            for (alias, values) in set.recovery.usageAliasCandidates(languageValues: languageValues) {
                if let value = values.first(where: { table.knows(alias: alias, value: $0) }) {
                    models.formUnion(table.models(alias: alias, value: value, set: set.name))
                }
            }
            target = models
        }

        var remaining = target
        var candidates: [String: [String]] = [:]
        var usages: [String: [String: String]] = [:]
        var sources: [Source] = []

        // 1. Apple's own subscriptions: the aliases of a row that feed this
        // set, and the models it names in this set. Nothing else from the
        // row, so one set's subscription never becomes the only holder of
        // another set's models when Download Again later unsubscribes it.
        // A row whose alias another chosen row sets to a different value is
        // skipped: a subscription holds one value per alias.
        var openRows = rowOptions
        while let index = bestIndex(openRows.map(\.models), remaining: remaining) {
            let pick = openRows.remove(at: index)
            let feeding = pick.row.usageAliases.filter { alias, value in
                !table.models(alias: alias, value: value, set: set.name).isEmpty
            }
            let clashes = feeding.contains { alias, value in
                candidates[alias].map { $0 != [value] } ?? false
            }
            guard !clashes else { continue }
            for (alias, value) in feeding { candidates[alias] = [value] }
            if let models = pick.row.assetSetUsages[set.name] {
                usages[set.name, default: [:]].merge(models) { first, _ in first }
            }
            remaining.subtract(pick.models)
            sources.append(.appleSubscription(pick.row.name))
        }

        // 2. Aliases from the table. A language alias takes the Siri language
        // values macOS knows, in order. Other values only cover saved models.
        var aliasOptions: [(alias: String, values: [String], models: Set<String>)] = []
        for alias in table.aliases(naming: set.name) where candidates[alias] == nil {
            let language = languageValues.filter { table.knows(alias: alias, value: $0) }
            if let first = language.first {
                let models = table.models(alias: alias, value: first, set: set.name)
                if !models.isEmpty { aliasOptions.append((alias, language, models)) }
            }
        }
        if fromSnapshot != nil {
            for alias in table.aliases(naming: set.name) where candidates[alias] == nil {
                for value in (table.current[alias] ?? [:]).keys.sorted() where !languageValues.contains(value) {
                    let models = table.models(alias: alias, value: value, set: set.name)
                    if !models.isEmpty { aliasOptions.append((alias, [value], models)) }
                }
            }
        }
        while let index = bestIndex(aliasOptions.map(\.models), remaining: remaining) {
            let pick = aliasOptions[index]
            candidates[pick.alias] = pick.values
            remaining.subtract(pick.models)
            sources.append(.alias(pick.alias))
            // One value per alias.
            aliasOptions.removeAll { $0.alias == pick.alias }
        }

        // 3. Saved models nothing covered, by name.
        if fromSnapshot != nil, !remaining.isEmpty {
            for model in remaining { usages[set.name, default: [:]][model] = "ENABLED" }
            sources.append(.savedModels(remaining.count))
        }

        // Without a snapshot from this build, pared's models by name go too,
        // as they did before #387.
        if fromSnapshot == nil {
            for (usageSet, models) in set.recovery.assetSetUsages {
                usages[usageSet, default: [:]].merge(models) { first, _ in first }
            }
        }

        guard !candidates.isEmpty || !usages.isEmpty else { return catalog(set, languageValues: languageValues) }
        if fromSnapshot == nil, !set.recovery.assetSetUsages.isEmpty { sources.append(.catalog) }
        return Request(modelSet: set, usageAliasCandidates: candidates, assetSetUsages: usages, sources: sources)
    }

    /// The option that brings in the most of `remaining`, the first on a tie,
    /// or nil when none brings in anything.
    static func bestIndex(_ options: [Set<String>], remaining: Set<String>) -> Int? {
        var best: (index: Int, gain: Int)?
        for (index, models) in options.enumerated() {
            let gain = models.intersection(remaining).count
            if gain > 0, gain > (best?.gain ?? 0) { best = (index, gain) }
        }
        return best?.index
    }

    /// pared's copy, as Download Again sent it before #387.
    static func catalog(_ set: AppleIntelligenceModelSet, languageValues: [String]) -> Request {
        Request(modelSet: set,
                usageAliasCandidates: set.recovery.usageAliasCandidates(languageValues: languageValues),
                assetSetUsages: set.recovery.assetSetUsages,
                sources: [.catalog])
    }

    /// The saved models by name, when the alias table can't be read.
    static func byName(_ set: AppleIntelligenceModelSet, specifiers: [String]) -> Request {
        Request(modelSet: set,
                usageAliasCandidates: [:],
                assetSetUsages: [set.name: Dictionary(uniqueKeysWithValues: specifiers.map { ($0, "ENABLED") })],
                sources: [.savedModels(specifiers.count)])
    }
}

extension AppleIntelligenceRecoveryPlanner.Source {
    /// One line for the details, in English like the rest of what macOS answers.
    var detail: String {
        switch self {
        case .appleSubscription(let name): return "Apple's subscription \(name)"
        case .alias(let alias): return "usage alias \(alias)"
        case .savedModels(let count): return "\(count) saved model names"
        case .catalog: return "Purge's built-in list"
        }
    }
}
