import Foundation

/// What Purge saved about one set right before removing it, so Download Again
/// can ask for what was on the Mac rather than for a fixed copy of Apple's
/// setup that goes stale between macOS versions (#387).
nonisolated struct AppleIntelligenceSetSnapshot: Equatable, Sendable, Codable {
    /// The macOS build it was read on, such as `26A428`. Model names change
    /// between builds (#305), so the saved names are only sent on this build.
    let osBuild: String
    let savedAt: Date
    /// The models of this set on disk, the newest record of each, by the
    /// names aliases and subscriptions use (`AppleIntelligenceAliasTable.modelNames`),
    /// which for many models differ from the specifier on disk.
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
/// 3. The models in the target nothing above covers, by name.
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
        case byName(Int)
        /// Saved models of a language the Siri language has since replaced:
        /// left out on purpose, since System Settings now asks for the
        /// models of today's language, and the worker sends that one.
        case otherLanguage(Int)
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

    /// What to save for `reading` before it is removed: its models on disk,
    /// by the names aliases and subscriptions use, and Apple's subscriptions
    /// that bring in any of the set's models. With no alias table, or no
    /// read of the set's asset plist, no names are saved: the names on disk
    /// aren't ones macOS takes, so Download Again goes by the rows, the
    /// aliases or pared's copy instead.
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
            osBuild: osBuild, savedAt: date,
            specifiers: table?.modelNames(forRecorded: reading.specifiers, in: reading.set.name) ?? [],
            subscriptions: feeding)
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

        // Each name once. On the snapshot's build the saved rows come first,
        // since they are what fed the set. On another build the live ones do,
        // and a saved row keeps only its aliases, which today's table
        // resolves: the model names it gives directly can have changed, like
        // the saved specifiers.
        let sameBuild = osBuild != nil && snapshot?.osBuild == osBuild
        let saved = (snapshot?.subscriptions ?? []).map { row in
            sameBuild ? row : AppleIntelligenceSavedSubscription(name: row.name, usageAliases: row.usageAliases, assetSetUsages: [:])
        }
        var rows: [AppleIntelligenceSavedSubscription] = []
        for row in (sameBuild ? saved + live : live + saved) where !rows.contains(where: { $0.name == row.name }) {
            rows.append(row)
        }

        // A row's language alias asks in the Siri language first (#179), then
        // in the row's own value, which may be from before the user changed it.
        func rowValues(_ alias: String, _ value: String) -> [String] {
            guard value.hasPrefix("language_") else { return [value] }
            var values = languageValues.filter { $0.hasPrefix("language_") && table.knows(alias: alias, value: $0) }
            if !values.contains(value) { values.append(value) }
            return values
        }
        // Picking and covering are apart. An alias is picked by the models
        // of every value it may be sent with, so a row saved in English is
        // still picked when today's Siri language comes first and names other
        // models. It covers only the models of the value it is sent with,
        // the first: the worker sends one value per alias. The saved models
        // of its other values are left out on purpose and counted.
        struct Part {
            var aliases: [String: [String]] = [:]
            /// What picking goes by.
            var reach = Set<String>()
            /// What the request asks for once the worker sends each alias's
            /// first value.
            var sent = Set<String>()
        }
        func models(_ alias: String, _ values: [String]) -> Set<String> {
            values.reduce(into: Set<String>()) { $0.formUnion(table.models(alias: alias, value: $1, set: set.name)) }
        }
        // What a row brings into this set: its aliases that feed the set and
        // the models it names in the set. Nothing else from the row, so one
        // set's subscription never becomes the only holder of another set's
        // models when Download Again later unsubscribes it.
        func part(of row: AppleIntelligenceSavedSubscription) -> Part {
            var part = Part()
            let named = Set((row.assetSetUsages[set.name] ?? [:]).filter { $0.value == "ENABLED" }.keys)
            part.reach = named
            part.sent = named
            for (alias, value) in row.usageAliases {
                let values = rowValues(alias, value)
                let reach = models(alias, values)
                guard !reach.isEmpty else { continue }
                part.aliases[alias] = values
                part.reach.formUnion(reach)
                part.sent.formUnion(table.models(alias: alias, value: values[0], set: set.name))
            }
            return part
        }
        let rowOptions = rows.map { (row: $0, part: part(of: $0)) }.filter { !$0.part.reach.isEmpty }

        let target: Set<String>
        if let fromSnapshot {
            target = Set(fromSnapshot.specifiers)
        } else {
            var models = rowOptions.reduce(into: Set<String>()) { $0.formUnion($1.part.sent) }
            for (alias, values) in set.recovery.usageAliasCandidates(languageValues: languageValues) {
                if let value = values.first(where: { table.knows(alias: alias, value: $0) }) {
                    models.formUnion(table.models(alias: alias, value: value, set: set.name))
                }
            }
            target = models
        }

        var remaining = target
        var otherLanguage = 0
        // Takes what a pick asks for off `remaining`, and the saved models
        // only its other language values name, which it leaves out on purpose.
        func cover(sent: Set<String>, reach: Set<String>) {
            remaining.subtract(sent)
            let replaced = remaining.intersection(reach.subtracting(sent))
            otherLanguage += replaced.count
            remaining.subtract(replaced)
        }
        var candidates: [String: [String]] = [:]
        var usages: [String: [String: String]] = [:]
        var sources: [Source] = []

        // 1. Apple's own subscriptions, the part of each that feeds this set.
        // A row whose alias another chosen row sets to other values is
        // skipped: a subscription holds one value per alias. What it alone
        // covered goes by name in step 3.
        var openRows = rowOptions
        while let index = bestIndex(openRows.map(\.part.reach), remaining: remaining) {
            let pick = openRows.remove(at: index)
            let clashes = pick.part.aliases.contains { alias, values in
                candidates[alias].map { $0 != values } ?? false
            }
            guard !clashes else { continue }
            for (alias, values) in pick.part.aliases { candidates[alias] = values }
            // Only what the row enables, which is all `part` counts as covered.
            if let models = pick.row.assetSetUsages[set.name] {
                usages[set.name, default: [:]].merge(models.filter { $0.value == "ENABLED" }) { first, _ in first }
            }
            cover(sent: pick.part.sent, reach: pick.part.reach)
            sources.append(.appleSubscription(pick.row.name))
        }

        // 2. Aliases from the table. A language alias takes the Siri language
        // values macOS knows, in order. Other values only cover saved models.
        var aliasOptions: [(alias: String, values: [String], reach: Set<String>, sent: Set<String>)] = []
        for alias in table.aliases(naming: set.name) where candidates[alias] == nil {
            let language = languageValues.filter { table.knows(alias: alias, value: $0) }
            let reach = models(alias, language)
            if let first = language.first, !reach.isEmpty {
                aliasOptions.append((alias, language, reach, table.models(alias: alias, value: first, set: set.name)))
            }
        }
        if fromSnapshot != nil {
            for alias in table.aliases(naming: set.name) where candidates[alias] == nil {
                for value in (table.current[alias] ?? [:]).keys.sorted()
                where !languageValues.contains(value) && !AppleIntelligenceAliasLanguage.isNeverSent(value) {
                    let named = table.models(alias: alias, value: value, set: set.name)
                    if !named.isEmpty { aliasOptions.append((alias, [value], named, named)) }
                }
            }
        }
        while let index = bestIndex(aliasOptions.map(\.reach), remaining: remaining) {
            let pick = aliasOptions[index]
            candidates[pick.alias] = pick.values
            cover(sent: pick.sent, reach: pick.reach)
            sources.append(.alias(pick.alias))
            // One value per alias.
            aliasOptions.removeAll { $0.alias == pick.alias }
        }

        // 3. Models in the target nothing above covered, by name. They are
        // today's names: saved ones only on the build they were read on, the
        // rest from today's table. The worker leaves out any macOS refuses.
        if !remaining.isEmpty {
            for model in remaining { usages[set.name, default: [:]][model] = "ENABLED" }
            sources.append(.byName(remaining.count))
        }
        if otherLanguage > 0 { sources.append(.otherLanguage(otherLanguage)) }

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
                sources: [.byName(specifiers.count)])
    }
}

extension AppleIntelligenceRecoveryPlanner.Source {
    /// One line for the details. English, like the rest of the details: they
    /// are for a bug report, beside what macOS answered.
    var detail: String {
        switch self {
        case .appleSubscription(let name): return "Apple's subscription \(name)"
        case .alias(let alias): return "usage alias \(alias)"
        case .byName(let count): return "\(count) models by name"
        case .otherLanguage(let count): return "\(count) models of an earlier Siri language left out"
        case .catalog: return "Purge's built-in list"
        }
    }
}
